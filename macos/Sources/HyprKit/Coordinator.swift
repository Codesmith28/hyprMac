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

    /// Everything the coordinator touches on the system, so tests can pass fakes.
    public struct Dependencies {
        public var ax: AXBackend
        public var windowServer: WindowServerQuery
        public var spaces: SpaceProvider
        public var displays: DisplayProvider
        public var apps: AppProvider
        public var systemState: SystemStateQuery
        public var poster: EventPoster
        public var hotkeys: ThrowHotkeys
        public var spaceKeys: SpaceKeyObserving
        /// Reads the native "Switch to Desktop N" shortcuts; nil = assume `keys.switch`.
        public var nativeShortcuts: NativeSwitchShortcuts?
        /// Cursor-position source for `focus_follows_mouse`; nil = feature unavailable.
        public var mouseMonitor: MouseMoveMonitoring?
        public var clock: TimeSource
        /// Builds the platform event source; nil means "no live events" (tests drive `handle`).
        public var makeEvents: ((DispatchQueue, @escaping (PlatformEvent) -> Void) -> PlatformEvents)?
        /// Runs `block` on the main thread (tests run inline). Production must always hop
        /// asynchronously: delegate callbacks are delivered through it and may call back into
        /// the coordinator (e.g. read `isPaused`).
        public var onMain: (@escaping () -> Void) -> Void

        public init(ax: AXBackend, windowServer: WindowServerQuery, spaces: SpaceProvider,
                    displays: DisplayProvider, apps: AppProvider, systemState: SystemStateQuery,
                    poster: EventPoster, hotkeys: ThrowHotkeys, spaceKeys: SpaceKeyObserving,
                    nativeShortcuts: NativeSwitchShortcuts? = nil, mouseMonitor: MouseMoveMonitoring? = nil,
                    clock: TimeSource,
                    makeEvents: ((DispatchQueue, @escaping (PlatformEvent) -> Void) -> PlatformEvents)?,
                    onMain: @escaping (@escaping () -> Void) -> Void) {
            self.ax = ax; self.windowServer = windowServer; self.spaces = spaces
            self.displays = displays; self.apps = apps; self.systemState = systemState
            self.poster = poster; self.hotkeys = hotkeys; self.spaceKeys = spaceKeys
            self.nativeShortcuts = nativeShortcuts; self.mouseMonitor = mouseMonitor
            self.clock = clock; self.makeEvents = makeEvents; self.onMain = onMain
        }
    }

    public struct Tuning {
        /// Coalescing window for bursts of events.
        public var debounce: TimeInterval = 0.03
        /// Delay after the user releases the mouse before snapping windows back.
        public var dragSettle: TimeInterval = 0.12
        /// A window that resizes itself away from its tile this many times within
        /// `fightWindow` seconds is treated as floating (prevents feedback loops).
        public var fightLimit = 3
        public var fightWindow: TimeInterval = 10
        /// Moved/resized notifications arriving this long after a drag ended (AX lags behind
        /// the mouse) are the user's drag, not the app fighting its tile.
        public var dragGrace: TimeInterval = 0.5
        /// How often a throw that hit a still-animating Space transition is retried.
        public var throwRetries = 3
        public init() {}
    }

    // MARK: state (queue-confined)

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
    var stateRestored: Set<UInt64> = []
    let identity = WindowIdentityMap()
    let discovery: WindowDiscovery
    let executor: GeometryExecutor
    let mover: SpaceMover
    let transitions = SpaceTransitionGuard(settle: 0.25)
    private var events: PlatformEvents?

    var userPaused = false
    var stageManagerPaused = false
    var running = false
    var dragging = false
    /// Windows that got non-echo moved/resized events during the current drag (Coordinator+Resize.swift).
    var dragTouched: Set<HyprPlatform.WindowRef> = []
    var throwInFlight = false
    /// A throw requested while another was in flight; runs when that one finishes.
    var pendingThrow: Int?
    var idsByPid: [pid_t: Set<UInt64>] = [:]
    var fights = FightTracker()
    /// Small-window float decision per window id, made once from the first-seen size (sticky).
    var floatDecided: [UInt64: Bool] = [:]
    /// `rules.float_title` decision per window id (Coordinator+Float.swift), sticky.
    var titleFloatDecided: [UInt64: Bool] = [:]
    // focus_follows_mouse (Coordinator+Hover.swift)
    var hoverGate = HoverFocusGate()
    var mouseMonitorRunning = false
    var pins = PinTracker() // rules.desktop (Coordinator+Pin.swift)
    var currentConfig: Config { configStore.current }
    var lastTargets: [UInt64: CGRect] = [:]
    var lastStates: [UInt64: Engine.TileState] = [:]
    /// When each tracked window first went missing from its Space's snapshot with no Space of its own
    /// (Coordinator+Fullscreen.swift).
    var limboSince: [UInt64: TimeInterval] = [:]
    var unresolvedRetries = 0
    var warnedRectangle = false
    var warnedSeparateSpaces = false
    // Toggle floating ↔ tiling (logic in Coordinator+Toggle.swift).
    /// Per-window explicit choice (true = floating, false = tiled); beats every automatic float decision.
    var floatOverride: [UInt64: Bool] = [:]
    /// The frame each window had when first reconciled, before any tiling.
    var firstSeenFrame: [UInt64: CGRect] = [:]
    /// Windows the platform's eligibility rules float (never overridden).
    var platformFloating: Set<UInt64> = []
    /// Engine id per ref, as assigned during reconcile. Event handlers look ids up here instead
    /// of calling `identity.engineID(for:)`, which would re-assign generations for stale refs
    /// (a late report about a relaunched app's old window).
    var idByRef: [HyprPlatform.WindowRef: UInt64] = [:]
    /// Tracked focused window ref on the active Space, used as a fallback when AX focusedApplication/Window fails.
    var trackedFocusedRef: WindowRef?
    private var lastDragEnd: TimeInterval?
    private var reconcileGeneration = 0
    /// Timers scheduled on `queue` that haven't fired yet (for `testSettle`).
    private var outstandingTimers = 0
    /// Bumped by every state-changing step (for `testSettle`).
    var activity = 0
    var planCount = 0
    /// Engine Space ids shown on some display as of the last reconcile.
    var activeSpaces: Set<UInt64> = []

    /// Lock-protected mirror of `userPaused || stageManagerPaused`, so `isPaused` never waits for
    /// the coordinator queue (which may be busy with slow AX work) and is safe from any thread.
    private let mirrorLock = NSLock()
    private var pausedMirror = false
    func updatePausedMirror() {
        mirrorLock.lock(); pausedMirror = userPaused || stageManagerPaused; mirrorLock.unlock()
    }

    public var isPaused: Bool { mirrorLock.lock(); defer { mirrorLock.unlock() }; return pausedMirror }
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
                                windowServer: deps.windowServer, nativeShortcuts: deps.nativeShortcuts)
        executor.delegate = self
    }

    /// Production wiring.
    public static func live(configPath: URL, statePath: URL = AppStateStore.defaultPath,
                            appStateStore: AppStateStore? = nil) -> Coordinator {
        let deps = Dependencies(
            ax: SystemAXBackend(), windowServer: SystemWindowServerQuery(),
            spaces: SkyLightSpaceProvider(), displays: SystemDisplayProvider(), apps: SystemAppProvider(),
            systemState: SystemStateReader(), poster: SystemEventPoster(), hotkeys: HotkeyCenter(),
            spaceKeys: SpaceKeyObserver(), nativeShortcuts: SystemNativeSwitchShortcuts(),
            mouseMonitor: SystemMouseMoveMonitor(),
            clock: SystemTimeSource(),
            makeEvents: { queue, handler in PlatformEvents(queue: queue, handler: handler) },
            onMain: { block in DispatchQueue.main.async(execute: block) })
        return Coordinator(deps: deps, configStore: ConfigStore(path: configPath), appStateStore: appStateStore ?? AppStateStore(path: statePath))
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
        scheduleReconcile(after: 0)
    }

    public func stop() {
        let teardown = { [self] in
            deps.hotkeys.stop()
            deps.spaceKeys.stop()
            events?.stop()
            deps.mouseMonitor?.stop()
        }
        // At quit an async hop may never run; on the main thread tear down right away.
        if Thread.isMainThread { teardown() } else { deps.onMain(teardown) }
        queue.async { [self] in
            running = false
            reconcileGeneration += 1 // invalidates scheduled reconciles
        }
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
                if let window { trackedFocusedRef = window }
                scheduleReconcile(after: tuning.debounce)
            case .destroyed:
                if let window {
                    if trackedFocusedRef == window { trackedFocusedRef = nil }
                    purge(window)
                } // C7: a closed minimized/hidden window leaves no ghost
                scheduleReconcile(after: tuning.debounce)
            case .moved, .resized:
                guard let window else { return }
                if dragging { dragTouched.insert(window); return } // the user is moving it; settle on mouse-up
                if let frame = try? deps.ax.frame(of: window),
                   executor.echo.isEcho(window, observedFrame: frame, now: deps.clock.now()) {
                    return // our own write
                }
                if let id = idByRef[window], lastStates[id] == .floating || floatOverride[id] == true {
                    if let frame = try? deps.ax.frame(of: window), frame.width > 0, frame.height > 0 {
                        firstSeenFrame[id] = frame
                        saveAppState(for: window, .floating, frame: frame)
                    }
                    return
                }
                if let end = lastDragEnd, deps.clock.now() - end <= tuning.dragGrace {
                    // Late notification from the user's drag: adopt a resize, else snap back; no fight.
                    adoptUserResizes([window])
                } else {
                    noteFight(window)
                }
                scheduleReconcile(after: tuning.debounce)
            default:
                scheduleReconcile(after: tuning.debounce)
            }
        case let .appTerminated(pid):
            for id in idsByPid.removeValue(forKey: pid) ?? [] { forgetEngineWindow(id) }
            idByRef = idByRef.filter { $0.key.pid != pid }
            pins.forget(pid: pid)
            executor.forget(pid: pid)
            scheduleReconcile(after: tuning.debounce)
        case .activeSpaceChanged:
            transitions.noteTransition(at: deps.clock.now())
            checkSystemState()
            scheduleReconcile(after: tuning.debounce)
        case .screenParametersChanged:
            checkSeparateSpaces()
            scheduleReconcile(after: 0.15) // displays settle a little after the notification
        case .userDragBegan:
            dragging = true
        case .userDragEnded:
            dragging = false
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

    /// Drops every trace of a window that is known to be destroyed (C4, C7).
    private func purge(_ ref: HyprPlatform.WindowRef) {
        if let id = idByRef[ref], let bundle = bundleID(for: ref) {
            let lastState = lastStates[id]
            let existing = appStateStore.savedState(for: bundle)
            let currentFrame = existing?.frame ?? firstSeenFrame[id] ?? lastTargets[id]
            if let f = currentFrame, f.width > 0, f.height > 0 {
                let st: SavedAppState.State = (lastState == .floating || floatOverride[id] == true) ? .floating : (lastState == .fullscreen ? .fullscreen : .tiled)
                appStateStore.save(bundleID: bundle, state: SavedAppState(state: st, frame: f))
            }
        }
        executor.forget(ref)
        guard let id = idByRef.removeValue(forKey: ref) else { return }
        idsByPid[ref.pid]?.remove(id)
        forgetEngineWindow(id)
    }

    func forgetEngineWindow(_ id: UInt64) {
        engine.forget(window: id)
        identity.forget(engineID: id)
        forgetToggleState(id)
        stateRestored.remove(id)
        fights.forget(id)
        titleFloatDecided[id] = nil
        lastTargets[id] = nil
        lastStates[id] = nil
        limboSince[id] = nil
    }

    private func noteFight(_ window: HyprPlatform.WindowRef) {
        guard let id = idByRef[window], lastTargets[id] != nil else { return } // never tiled by us: not a fight
        if fights.note(id, now: deps.clock.now(), limit: tuning.fightLimit, window: tuning.fightWindow) {
            logger.notice("window \(window.description) keeps resizing itself; floating it")
            EventLog.shared.emit("floated", ["window": Int(window.windowID), "reason": "fights"])
        }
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
                if let space = engine.space(of: id), activeSpaces.contains(space),
                   let plan = try? engine.relayout(space: space) {
                    apply(plan)
                }
            case let .windowGone(ref):
                purge(ref) // C7
                scheduleReconcile(after: tuning.debounce)
            case let .mismatch(ref, _, _):
                // The app put itself somewhere else (snapped back, clamped). Count it as a fight
                // and re-plan; after `fightLimit` the window floats, which ends the loop.
                guard let id = idByRef[ref], !fights.isUncooperative(id) else { return }
                noteFight(ref)
                scheduleReconcile(after: tuning.debounce)
            case .landed, .failed:
                break
            }
        }
    }

    // Test hooks
    func testStartWithoutInput() { queue.sync { running = true; applyConfig(reload: false); checkSystemState() } }
    func testUncooperative() -> Set<UInt64> { queue.sync { fights.uncooperative } }
    /// The engine id last assigned to `ref` (nil if never reconciled). Doesn't touch generations.
    func testEngineID(_ ref: HyprPlatform.WindowRef) -> UInt64? { queue.sync { idByRef[ref] } }
    func testTiledCount(space: UInt64) -> Int { queue.sync { engine.tiledCount(space: space) } }
    func testSpaceOf(_ id: UInt64) -> UInt64? { queue.sync { engine.space(of: id) } }
    func testPlanCount() -> Int { queue.sync { planCount } }
    func testTrackedStateCount() -> (states: Int, targets: Int, ids: Int) {
        queue.sync { (lastStates.count, lastTargets.count, idByRef.count) }
    }
    func testFightCount(_ id: UInt64) -> Int { queue.sync { fights.count(id) } }
    func testFloatOverride() -> [UInt64: Bool] { queue.sync { floatOverride } }
    func testFirstSeenFrame(_ id: UInt64) -> CGRect? { queue.sync { firstSeenFrame[id] } }
    func testStateRestored() -> Set<UInt64> { queue.sync { stateRestored } }
    func testActiveSpaces() -> Set<UInt64> { queue.sync { activeSpaces } }
    func testDump(space: UInt64) -> String { queue.sync { engine.debugDump(space: space) } }
    func testWaitForExecutor() -> Bool { executor.waitUntilIdle(timeout: 5) }

    /// Waits until nothing is left to do: no scheduled reconcile or retry, no throw in flight,
    /// the executor idle, and no state change during one full pass.
    func testSettle(timeout: TimeInterval = 10) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            let before = queue.sync { activity }
            moverQueue.sync {}
            guard executor.waitUntilIdle(timeout: max(0.1, deadline.timeIntervalSinceNow)) else { return false }
            let quiet = queue.sync { outstandingTimers == 0 && !throwInFlight && activity == before }
            if quiet, executor.waitUntilIdle(timeout: 1), queue.sync(execute: { activity == before }) {
                deliveryQueue.sync {} // delegate callbacks posted so far have run (inline onMain)
                return true
            }
            Thread.sleep(forTimeInterval: 0.005)
        }
        return false
    }
}
