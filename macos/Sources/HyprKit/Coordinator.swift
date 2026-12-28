import AppKit
import CoreGraphics
import Foundation
import HyprPlatform
import os

typealias WindowRef = HyprPlatform.WindowRef

/// The event coordinator: platform events → (debounced) reconcile → engine → executor.
///
/// All mutable state is confined to `queue` (one serial queue). Platform callbacks hop onto it;
/// the drag-trick mover runs on its own queue because it blocks for up to ~1.5 s.
public final class Coordinator: TilingController, GeometryExecutorDelegate {

    // MARK: collaborators

    public weak var delegate: TilingControllerDelegate?
    public let queue = DispatchQueue(label: "dev.codesmith28.hyprmac.coordinator")
    let moverQueue = DispatchQueue(label: "dev.codesmith28.hyprmac.mover")
    /// Delegate callbacks leave `queue` through here, so a delegate may synchronously call back
    /// into the coordinator (`isPaused` does `queue.sync`) without re-entering `queue`.
    let deliveryQueue = DispatchQueue(label: "dev.codesmith28.hyprmac.delivery")
    let deps: Dependencies
    let tuning: Tuning
    let logger = Logger(subsystem: "dev.codesmith28.hyprmac", category: "coordinator")

    let engine: Engine
    let configStore: ConfigStore
    public var appStateStore: AppStateStore
    let identity = WindowIdentityMap()
    let discovery: WindowDiscovery
    let executor: GeometryExecutor
    let mover: SpaceMover
    let desktopMover: DesktopMover
    let transitions = SpaceTransitionGuard(settle: 0.25)
    private var events: PlatformEvents?
    var currentConfig: Config { configStore.current }

    // MARK: run state (queue-confined)

    var userPaused = false
    var stageManagerPaused = false
    var running = false
    var dragging = false
    /// Windows that got non-echo moved/resized events during the current drag (Coordinator+Resize.swift).
    var dragTouched: Set<HyprPlatform.WindowRef> = []
    private var lastDragEnd: TimeInterval?
    /// Where the current or last drag began and ended; `dragStart` is nil once a drop was adopted.
    var dragStart: CGPoint?
    var dragEnd = CGPoint.zero
    private var dropPreview: CGRect? {
        didSet { if dropPreview != oldValue { dropPreviewChanged(dropPreview) } }
    }
    var throwInFlight = false
    /// A throw requested while another was in flight; runs when that one finishes.
    var pendingThrow: Int?
    var unresolvedRetries = 0
    var warnedRectangle = false
    var warnedSeparateSpaces = false
    private var reconcileGeneration = 0
    /// Timers scheduled on `queue` that haven't fired yet (for `testSettle`).
    var outstandingTimers = 0
    /// Bumped by every state-changing step (for `testSettle`).
    var activity = 0
    var planCount = 0

    // MARK: window tracking (queue-confined)

    /// Engine id per ref, as assigned during reconcile. Event handlers look ids up here instead
    /// of calling `identity.engineID(for:)`, which would re-assign generations for stale refs
    /// (a late report about a relaunched app's old window).
    var idByRef: [HyprPlatform.WindowRef: UInt64] = [:]
    var idsByPid: [pid_t: Set<UInt64>] = [:]
    var lastTargets: [UInt64: CGRect] = [:]
    var lastStates: [UInt64: Engine.TileState] = [:]
    /// Tracked focused window ref on the active Space, used as a fallback when AX focusedApplication/Window fails.
    var trackedFocusedRef: WindowRef? {
        didSet { if let trackedFocusedRef { focusHistory.note(trackedFocusedRef, now: deps.clock.now()) } }
    }
    /// Tiles whose window just closed, kept until the next reconcile (Coordinator+Tabs.swift).
    var closing: Set<HyprPlatform.WindowRef> = []
    /// Coordinator+Switcher.swift
    var focusHistory = FocusHistory()
    /// Engine Space ids shown on some display as of the last reconcile.
    var activeSpaces: Set<UInt64> = []
    /// Which scan last listed each window, and last asked each app while a Space was showing (Coordinator+Switcher.swift).
    var scanCount = 0
    var listedAt: [HyprPlatform.WindowRef: Int] = [:]
    var scannedAt: [SpaceID: [pid_t: Int]] = [:]
    /// When each tracked window first went missing from its Space's snapshot with no Space of its own
    /// (Coordinator+Fullscreen.swift).
    var limboSince: [UInt64: TimeInterval] = [:]
    var stateRestored: Set<UInt64> = []

    // MARK: per-feature state

    var fights = FightTracker()
    /// Small-window float decision per window id, made once from the first-seen size (sticky).
    var floatDecided: [UInt64: Bool] = [:]
    /// Why each floating window floats, as of the last reconcile (Coordinator+Float.swift).
    var floatReasons: [UInt64: FloatReason] = [:]
    var fullscreenExitedAt: [UInt64: TimeInterval] = [:]
    /// Leaving fullscreen animates for about this long; its resizes are not fights.
    static let fullscreenExitGrace: TimeInterval = 1.5
    /// How far short of its tile a window at the tile's origin may stay (size increments, max size).
    static let sizeSlack: CGFloat = 40
    /// `rules.float_title` decision per window id (Coordinator+Float.swift), sticky.
    var titleFloatDecided: [UInt64: Bool] = [:]
    /// Toggle floating ↔ tiling (Coordinator+Toggle.swift): per-window explicit choice
    /// (true = floating, false = tiled); beats every automatic float decision.
    var floatOverride: [UInt64: Bool] = [:]
    /// The frame each window had when first reconciled, before any tiling.
    var firstSeenFrame: [UInt64: CGRect] = [:]
    /// Windows the platform's eligibility rules float (never overridden).
    var platformFloating: Set<UInt64> = []
    /// focus_follows_mouse (Coordinator+Hover.swift)
    var hoverGate = HoverFocusGate()
    var mouseMonitorRunning = false
    /// rules.desktop (Coordinator+Pin.swift)
    var pins = PinTracker()

    var paused: Bool { userPaused || stageManagerPaused }

    /// Lock-protected mirrors, so `isPaused`, `pauseReason` and `focusedWindow` never wait for the
    /// coordinator queue (which may be busy with slow AX work) and are safe from any thread.
    private let mirrorLock = NSLock()
    private var pausedMirror: PauseReason?
    private var focusedMirror: FocusedWindowStatus?
    private var spaceKeysRunningMirror = false
    func updatePausedMirror() {
        let reason: PauseReason? = userPaused ? .user : stageManagerPaused ? .stageManager : nil
        mirrorLock.lock(); pausedMirror = reason; mirrorLock.unlock()
    }
    func updateSpaceKeysRunningMirror(_ running: Bool) {
        mirrorLock.lock(); spaceKeysRunningMirror = running; mirrorLock.unlock()
    }
    /// The tracked focused window, if it is tiled or floating. On `queue`.
    func updateFocusedMirror() {
        var status: FocusedWindowStatus?
        if let ref = trackedFocusedRef, let id = idByRef[ref], let state = lastStates[id],
           state == .tiled || state == .floating {
            status = FocusedWindowStatus(app: appDisplayName(for: ref),
                                         floating: state == .floating ? floatReasons[id] : nil)
        }
        mirrorLock.lock(); focusedMirror = status; mirrorLock.unlock()
    }

    public var isPaused: Bool { pauseReason != nil }
    public var pauseReason: PauseReason? { mirrorLock.lock(); defer { mirrorLock.unlock() }; return pausedMirror }
    public var focusedWindow: FocusedWindowStatus? { mirrorLock.lock(); defer { mirrorLock.unlock() }; return focusedMirror }
    public func forgetSavedWindowStates() {
        queue.async { [self] in appStateStore.forgetWindowStates() }
    }
    public var isSpaceKeyObserverRunning: Bool { mirrorLock.lock(); defer { mirrorLock.unlock() }; return spaceKeysRunningMirror }
    public var osdPopup: Bool { configStore.current.osdPopup }
    public var keyBindings: KeyBindings { configStore.current.keys }

    public init(deps: Dependencies, configStore: ConfigStore, appStateStore: AppStateStore = AppStateStore(),
                tuning: Tuning = Tuning()) {
        self.deps = deps
        self.tuning = tuning
        self.configStore = configStore
        self.appStateStore = appStateStore
        self.engine = Engine()
        self.discovery = WindowDiscovery(ax: deps.ax, windowServer: deps.windowServer, spaces: deps.spaces,
                                         displays: deps.displays, apps: deps.apps)
        self.executor = GeometryExecutor(ax: deps.ax, clock: deps.clock)
        self.mover = SpaceMover(ax: deps.ax, spaces: deps.spaces, displays: deps.displays,
                                poster: deps.poster, clock: deps.clock, transitions: transitions,
                                windowServer: deps.windowServer, nativeShortcuts: deps.nativeShortcuts,
                                carrier: deps.carrier)
        self.desktopMover = DesktopMover(spaces: deps.spaces, displays: deps.displays,
                                         reorderer: deps.reorderer, clock: deps.clock)
        executor.delegate = self
    }

    // MARK: TilingController

    public func start() {
        // Never block the caller (main) on the coordinator queue: it may be busy with slow AX.
        queue.async { [self] in
            guard !running else { return }
            running = true
            applyConfig(reload: false)
            checkSystemState()
        }
        if let make = deps.makeEvents {
            let ev = make(queue) { [weak self] e in self?.handle(e) }
            events = ev
            deps.onMain { ev.start() }
        }
        queue.async { [self] in scheduleReconcile(after: 0) } // its counters belong to `queue`
    }

    public func stop() {
        let teardown = { [self] in
            deps.hotkeys.stop()
            deps.spaceKeys.stop()
            updateSpaceKeysRunningMirror(false)
            events?.stop()
            deps.mouseMonitor?.stop()
        }
        // At quit an async hop may never run; on the main thread tear down right away.
        if Thread.isMainThread { teardown() } else { deps.onMain(teardown) }
        queue.async { [self] in
            running = false
            reconcileGeneration += 1 // invalidates scheduled reconciles
        }
        // Quitting mid-throw would leave the synthetic mouse button down.
        let moverIdle = DispatchSemaphore(value: 0)
        moverQueue.async { moverIdle.signal() }
        _ = moverIdle.wait(timeout: .now() + 2)
    }

    public func setPaused(_ paused: Bool, reason: String?) {
        queue.async { [self] in
            userPaused = paused
            updatePausedMirror()
            if paused { EventLog.shared.emit("paused", ["reason": reason ?? "user"]) }
            stateChanged()
            if !paused { scheduleReconcile(after: 0) }
        }
    }

    public func retileAll() {
        queue.async { [self] in
            engine.clearZoom() // a retile starts from the plain tree layout
            fights.reset()
            engine.resetMinSizes()
            scheduleReconcile(after: 0)
        }
    }

    public func reloadConfig() {
        queue.async { [self] in
            applyConfig(reload: true)
            scheduleReconcile(after: 0)
        }
    }

    // MARK: events

    /// Entry point for every platform event (on `queue`). Internal for tests.
    func handle(_ event: PlatformEvent) {
        dispatchPrecondition(condition: .onQueue(queue))
        switch event {
        case let .window(kind, pid, window):
            switch kind {
            case .created:
                notePinFresh(pid: pid, window: window)
                scheduleReconcile(after: tuning.debounce)
            case .focused:
                if let window { trackedFocusedRef = window; updateFocusedMirror() }
                scheduleReconcile(after: tuning.debounce)
            case .destroyed:
                if let window {
                    if trackedFocusedRef == window { trackedFocusedRef = nil }
                    if mayHandOver(window) {
                        closing.insert(window)
                    } else {
                        purge(window) // C7: a closed minimized/hidden window leaves no ghost
                    }
                }
                scheduleReconcile(after: tuning.debounce)
            case .moved, .resized:
                guard let window else { return }
                noteWindowGeometryChanged(window)
            default:
                scheduleReconcile(after: tuning.debounce)
            }
        case let .appTerminated(pid):
            for id in idsByPid.removeValue(forKey: pid) ?? [] { forgetEngineWindow(id) }
            idByRef = idByRef.filter { $0.key.pid != pid }
            focusHistory.forget { $0.pid == pid }
            listedAt = listedAt.filter { $0.key.pid != pid }
            pins.forget(pid: pid)
            executor.forget(pid: pid)
            deps.ax.forget(pid: pid)
            scheduleReconcile(after: tuning.debounce)
        case .activeSpaceChanged:
            // A window carried to another Desktop mid-drag is placed there by the reconcile, not dropped here.
            if dragging { dragStart = nil; dropPreview = nil }
            transitions.noteTransition(at: deps.clock.now())
            checkSystemState()
            scheduleReconcile(after: tuning.debounce)
        case .screenParametersChanged:
            checkSeparateSpaces()
            scheduleReconcile(after: 0.15) // displays settle a little after the notification
        case let .userDragBegan(point):
            dragging = true
            dragStart = point
        case let .userDragMoved(point):
            dropPreview = dragging ? previewDrop(at: point) : nil
        case let .userDragEnded(point):
            dragging = false
            dropPreview = nil
            dragEnd = point
            lastDragEnd = deps.clock.now()
            let touched = dragTouched
            dragTouched.removeAll()
            adoptUserResizes(touched)
            scheduleReconcile(after: tuning.dragSettle)
        case .appLaunched(let pid, _):
            notePinFresh(pid: pid, window: nil)
            scheduleReconcile(after: tuning.debounce)
        case .appHidden, .appShown, .appActivated, .observerRegistrationFailed:
            scheduleReconcile(after: tuning.debounce)
        }
    }

    /// A window moved or resized without us having just written it (on `queue`).
    private func noteWindowGeometryChanged(_ window: HyprPlatform.WindowRef) {
        if dragging { dragTouched.insert(window); return } // the user is moving it; settle on mouse-up
        let writeEpoch = executor.echo.writeEpoch(window)
        let frame = try? deps.ax.frame(of: window)
        if let frame,
           executor.echo.isEcho(window, observedFrame: frame, now: deps.clock.now())
            || executor.echo.writeEpoch(window) != writeEpoch {
            return // our own write (or overlapped one while reading the frame)
        }
        if let id = idByRef[window], lastStates[id] == .floating || floatOverride[id] == true {
            if let frame, frame.width > 0, frame.height > 0 {
                firstSeenFrame[id] = frame
                if floatOverride[id] == true { saveAppState(for: window, .floating, frame: frame) }
            }
            return
        }
        // Paused: nothing moves. A throw or pin moves windows itself and reconciles when done.
        guard !paused, !throwInFlight else { return }
        if let end = lastDragEnd, deps.clock.now() - end <= tuning.dragGrace {
            // Late notification from the user's drag: adopt a resize or drop, else snap back; no fight.
            adoptUserResizes([window])
        } else if let id = idByRef[window], lastStates[id] == .tiled, let target = lastTargets[id], let frame {
            guard strays(frame, from: target) else { return } // rewriting it would loop
            noteFight(window)
        }
        scheduleReconcile(after: tuning.debounce)
    }

    /// False for a window at its tile's origin that is at most `sizeSlack` short of it.
    private func strays(_ frame: CGRect, from target: CGRect) -> Bool {
        let t = Self.resizeTolerance
        return abs(frame.minX - target.minX) > t || abs(frame.minY - target.minY) > t
            || frame.width - target.width > t || frame.height - target.height > t
            || target.width - frame.width > Self.sizeSlack || target.height - frame.height > Self.sizeSlack
    }

    /// Drops every trace of a window that is known to be destroyed (C4, C7).
    func purge(_ ref: HyprPlatform.WindowRef) {
        executor.forget(ref)
        focusHistory.forget { $0 == ref }
        listedAt[ref] = nil
        guard let id = idByRef.removeValue(forKey: ref) else { return }
        idsByPid[ref.pid]?.remove(id)
        forgetEngineWindow(id)
    }

    func forgetEngineWindow(_ id: UInt64) {
        if let ref = identity.ref(forEngineID: id) {
            idByRef[ref] = nil
            idsByPid[ref.pid]?.remove(id)
        }
        engine.forget(window: id)
        identity.forget(engineID: id)
        forgetToggleState(id)
        stateRestored.remove(id)
        fights.forget(id)
        titleFloatDecided[id] = nil
        floatDecided[id] = nil
        floatReasons[id] = nil
        fullscreenExitedAt[id] = nil
        lastTargets[id] = nil
        lastStates[id] = nil
        limboSince[id] = nil
    }

    /// Counts a tiled window moving away from its tile; false when this one doesn't count.
    @discardableResult
    private func noteFight(_ window: HyprPlatform.WindowRef) -> Bool {
        guard !paused, !throwInFlight, let id = idByRef[window], lastStates[id] == .tiled, lastTargets[id] != nil,
              deps.clock.now() - (fullscreenExitedAt[id] ?? -.infinity) > Self.fullscreenExitGrace,
              (try? deps.ax.bool(.fullscreen, of: window)) != true else { return false }
        if fights.note(id, now: deps.clock.now(), limit: tuning.fightLimit, window: tuning.fightWindow) {
            logger.notice("window \(window.description) keeps resizing itself; floating it")
            EventLog.shared.emit("floated", ["window": Int(window.windowID), "reason": "fights"])
        }
        return true
    }

    /// Hotkey actions and hover focus act only while tiling is live and nothing is mid-flight.
    func actionsAllowed() -> Bool {
        running && !userPaused && !stageManagerPaused && !dragging && !throwInFlight
    }

    // MARK: reconcile

    func scheduleReconcile(after delay: TimeInterval) {
        reconcileGeneration += 1
        let gen = reconcileGeneration
        schedule(after: delay) { [weak self] in
            guard let self, gen == self.reconcileGeneration else { return } // superseded
            self.reconcileNow()
        }
    }

    /// `asyncAfter` on `queue`, counted so tests can wait for quiescence.
    func schedule(after delay: TimeInterval, _ work: @escaping () -> Void) {
        outstandingTimers += 1
        queue.asyncAfter(deadline: .now() + delay) { [weak self] in
            self?.outstandingTimers -= 1
            work()
        }
    }

    // MARK: GeometryExecutorDelegate (called on the executor's delegate queue)

    public func geometryExecutor(_ executor: GeometryExecutor, didReport event: ExecutorEvent) {
        queue.async { [self] in
            activity += 1
            switch event {
            case let .minSizeDiscovered(ref, size):
                guard let id = idByRef[ref] else { return }
                // C2: an unchanged (e.g. unsatisfiable) minimum yields the same plan; re-applying
                // it would loop write → read-back → report forever.
                guard (try? engine.reportMinSizeChanged(window: id, size: size)) == true else { return }
                // C6: only re-plan a visible Space; others pick the minimum up on their next reconcile.
                if !paused, let space = engine.space(of: id), activeSpaces.contains(space),
                   let plan = try? engine.relayout(space: space) {
                    apply(plan)
                }
            case let .windowGone(ref):
                purge(ref) // C7
                scheduleReconcile(after: tuning.debounce)
            case let .mismatch(ref, target, actual):
                // The app put itself somewhere else (snapped back, clamped). Count it as a fight
                // and re-plan; after `fightLimit` the window floats, which ends the loop.
                guard let id = idByRef[ref], !fights.isUncooperative(id), strays(actual, from: target),
                      noteFight(ref) else { return }
                scheduleReconcile(after: tuning.debounce)
            case .landed, .failed:
                break
            }
        }
    }
}
