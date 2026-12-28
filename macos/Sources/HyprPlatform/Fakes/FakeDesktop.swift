import CoreGraphics
import Foundation

/// An in-memory macOS desktop: displays, Spaces, apps and windows, with injectable quirks.
///
/// The facades (`ax`, `windowServer`, `spaces`, `displays`, `apps`, `poster`) implement the
/// platform protocols over this shared state, so they stay coherent (e.g. a throw via the
/// poster really moves the window to another Space). Thread-safe; AX delays (hung app,
/// enhanced UI) sleep for real *outside* the lock so per-pid isolation can be measured.
public final class FakeDesktop: @unchecked Sendable {
    struct Display {
        var info: DisplayInfo
        var spaces: [SpaceInfo]
        var active: SpaceID
    }

    struct App {
        var info: AppInfo
        var enhancedUI = false
        var hung = false
        var hangDuration: TimeInterval = 5
        /// Like the real backend's process-wide default (0.25 s).
        var messagingTimeout: Float = 0.25
        var euiSlowDelay: TimeInterval = 0.03
        var euiInaccuracy: CGFloat = 13
    }

    struct Window {
        var ref: WindowRef
        var role: String
        var subrole: String?
        var title: String?
        var frame: CGRect
        var minimized = false
        var fullscreen = false
        var resizable: Bool
        var hasCloseButton: Bool
        var space: SpaceID
        var layer: Int
        var alpha: Double
        var tabGroup: Int?
        var selectedTab = true
        var quirks: FakeWindowQuirks
        var beforeFullscreen: (space: SpaceID, frame: CGRect)?
        /// Mid fullscreen animation: AX doesn't list the window and the window server has no Space for it.
        var inTransition = false
    }

    public let clock: FakeClock
    /// Used for AX delays (hung apps, enhanced UI). Defaults to a real sleep.
    public var sleeper: (TimeInterval) -> Void
    /// Receives `PlatformEvent`s for mutations (window created, AX moves, space changes, ...).
    public var eventHandler: ((PlatformEvent) -> Void)?

    let lock = NSRecursiveLock()
    var displayList: [Display] = []
    var appTable: [pid_t: App] = [:]
    var windowTable: [WindowRef: Window] = [:]
    /// Front to back.
    var zOrder: [WindowRef] = []
    var focusedPid: pid_t?
    var focusedRef: WindowRef?
    var callLog: [FakeAXCall] = []
    var nextSpaceID: SpaceID = 1
    var nextTabGroup = 1
    var pendingEvents: [PlatformEvent] = []
    var emitted: [PlatformEvent] = []
    var depth = 0

    // Input / native Space switching.
    var cursor = CGPoint.zero
    var grabbed: WindowRef?
    var mouseIsDown = false
    /// Drag events since the mouse-down, and whether the grabbed window follows the pointer yet.
    var dragEvents = 0
    var dragEngaged = false
    var postedEvents: [SyntheticEvent] = []
    var pendingSwitch: (display: DisplayID, target: SpaceID, at: TimeInterval, carry: WindowRef?)?
    var transitionEnd: TimeInterval = -.infinity
    var droppedSwitchCount = 0
    var forgottenPidList: [pid_t] = []
    /// The window the Dock is holding (`carrier`).
    var carried: CGWindowID?
    var carrierLog: [String] = []
    var reorderLog: [Int] = []
    /// Physically held modifiers, released at `heldModifiersReleaseAt` (fake clock), if set.
    var heldModifiers: CGEventFlags = []
    var heldModifiersReleaseAt: TimeInterval?

    /// Simulate missing SkyLight symbols (synthetic Spaces, no window→Space info).
    public var spacesUnavailable = false
    /// Posted ⌥N switches Spaces (after `switchLatency`). Off = the switch never happens.
    public var nativeSwitchEnabled = true
    /// The modifiers of the native "Switch to Desktop N" shortcut (⌥ by default; ⌃ = `.maskControl`).
    public var nativeSwitchFlags: CGEventFlags = .maskAlternate
    public var switchLatency: TimeInterval = 0.35
    /// A ⌥N posted while a transition is animating is silently dropped (verified on 27.2).
    public var transitionDuration: TimeInterval = 0.5
    /// `CoreDockSendDragWindowMessage` is there.
    public var carrierAvailable = true
    /// The Dock accepts the message and leaves the window behind.
    public var dockIgnoresCarry = false
    /// This macOS can reorder Spaces.
    public var reorderAvailable = true
    /// The reorder request is sent and nothing happens.
    public var reorderIgnored = false

    public init(clock: FakeClock = FakeClock(), sleeper: @escaping (TimeInterval) -> Void = { Thread.sleep(forTimeInterval: $0) }) {
        self.clock = clock
        self.sleeper = sleeper
    }

    // MARK: facades

    // Facades hold the desk strongly; the desk builds them on demand (no retain cycle).
    // Their settable state (`trusted`, `hitTestOverride`, `onPost`) lives on the desk.
    public var ax: FakeAXBackend { FakeAXBackend(self) }
    public var windowServer: FakeWindowServer { FakeWindowServer(self) }
    public var spaces: FakeSpaceProvider { FakeSpaceProvider(self) }
    public var displays: FakeDisplayProvider { FakeDisplayProvider(self) }
    public var apps: FakeAppProvider { FakeAppProvider(self) }
    public var poster: FakeEventPoster { FakeEventPoster(self) }

    public var carrier: FakeWindowCarrier { FakeWindowCarrier(self) }
    public var reorderer: FakeDesktopReorderer { FakeDesktopReorderer(self) }

    var axTrusted = true
    var axHitTestOverride: ((CGPoint) -> AXHit?)?
    var axFocusedApplicationOverride: (() -> pid_t?)?
    var axFocusedWindowOverride: ((pid_t) -> WindowRef?)?
    var posterOnPost: ((SyntheticEvent) -> Void)?
    var spacesOfWindowOverride: ((CGWindowID) -> [SpaceID]?)?

    // MARK: locking / events

    @discardableResult
    func locked<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock()
        depth += 1
        defer {
            depth -= 1
            let outermost = depth == 0
            lock.unlock()
            if outermost { flush() }
        }
        return try body()
    }

    func emit(_ e: PlatformEvent) { pendingEvents.append(e) }

    private func flush() {
        lock.lock()
        let events = pendingEvents
        pendingEvents.removeAll()
        emitted.append(contentsOf: events)
        let handler = eventHandler
        lock.unlock()
        for e in events { handler?(e) }
    }

    // MARK: building the world

    /// Adds a display with `userSpaces` user Spaces; the first is active. Returns the Space ids.
    @discardableResult
    public func addDisplay(_ id: DisplayID, frame: CGRect, visibleFrame: CGRect? = nil, isMain: Bool = false,
                           userSpaces: Int = 1, name: String = "") -> [SpaceID] {
        locked {
            let vf = visibleFrame ?? CGRect(x: frame.minX, y: frame.minY + 25, width: frame.width, height: frame.height - 25)
            var list: [SpaceInfo] = []
            for _ in 1...max(1, userSpaces) {
                list.append(SpaceInfo(id: nextSpaceID, display: id, kind: .user, index: nil))
                nextSpaceID += 1
            }
            displayList.append(Display(info: DisplayInfo(id: id, frame: frame, visibleFrame: vf, isMain: isMain, name: name),
                                       spaces: list, active: list[0].id))
            reindex()
            return list.map(\.id)
        }
    }

    /// Inserts a raw Space (e.g. to model non-contiguous ids). Returns its id.
    @discardableResult
    public func addSpace(display: DisplayID, id: SpaceID? = nil, kind: SpaceKind = .user) -> SpaceID {
        locked {
            guard let d = displayList.firstIndex(where: { $0.info.id == display }) else { return 0 }
            let sid = id ?? nextSpaceID
            nextSpaceID = max(nextSpaceID, sid + 1)
            displayList[d].spaces.append(SpaceInfo(id: sid, display: display, kind: kind, index: nil))
            reindex()
            return sid
        }
    }

    public func removeSpace(_ id: SpaceID) {
        locked {
            for d in displayList.indices { displayList[d].spaces.removeAll { $0.id == id } }
            reindex()
        }
    }

    /// Desktop numbers run across all displays, in the order they were added.
    func reindex() {
        var n = 0
        for d in displayList.indices {
            for i in displayList[d].spaces.indices {
                let isUser = displayList[d].spaces[i].kind == .user
                if isUser { n += 1 }
                displayList[d].spaces[i].index = isUser ? n : nil
            }
        }
    }

    public func addApp(pid: pid_t, bundleID: String?, name: String? = nil, policy: ActivationPolicy = .regular) {
        locked {
            appTable[pid] = App(info: AppInfo(pid: pid, bundleID: bundleID, name: name, activationPolicy: policy))
            emit(.appLaunched(pid, bundleID: bundleID))
        }
    }

    /// Adds a window at the front. `space` defaults to the active Space of the display under the frame.
    @discardableResult
    public func addWindow(pid: pid_t, id: CGWindowID, frame: CGRect, role: String = "AXWindow",
                          subrole: String? = "AXStandardWindow", title: String? = nil, space: SpaceID? = nil,
                          resizable: Bool = true, hasCloseButton: Bool = true, layer: Int = 0, alpha: Double = 1,
                          quirks: FakeWindowQuirks = FakeWindowQuirks()) -> WindowRef {
        locked {
            let ref = WindowRef(pid: pid, windowID: id)
            let sid = space ?? displayFor(frame).map(\.active) ?? 0
            windowTable[ref] = Window(ref: ref, role: role, subrole: subrole, title: title, frame: frame,
                                      resizable: resizable, hasCloseButton: hasCloseButton, space: sid,
                                      layer: layer, alpha: alpha, quirks: quirks)
            zOrder.insert(ref, at: 0)
            emit(.window(.created, pid: pid, window: ref))
            return ref
        }
    }

    /// Native tabs: several AX windows with one frame; only `selected` is on screen.
    @discardableResult
    public func addTabs(pid: pid_t, ids: [CGWindowID], frame: CGRect, selected: Int = 0) -> [WindowRef] {
        let group = locked { () -> Int in nextTabGroup += 1; return nextTabGroup }
        let refs = ids.map { addWindow(pid: pid, id: $0, frame: frame) }
        locked {
            for (i, r) in refs.enumerated() {
                windowTable[r]?.tabGroup = group
                windowTable[r]?.selectedTab = i == selected
            }
        }
        return refs
    }

    /// ⌘T: a new window joins `ref`'s tab group, selected and focused.
    @discardableResult
    public func openTab(in ref: WindowRef, id: CGWindowID) -> WindowRef {
        locked {
            guard let host = windowTable[ref] else { return ref }
            if host.tabGroup == nil { nextTabGroup += 1; windowTable[ref]!.tabGroup = nextTabGroup }
            let tab = addWindow(pid: ref.pid, id: id, frame: host.frame, space: host.space)
            windowTable[tab]!.tabGroup = windowTable[ref]!.tabGroup
            windowTable[tab]!.fullscreen = host.fullscreen
            windowTable[tab]!.beforeFullscreen = host.beforeFullscreen
            selectTab(tab)
            return tab
        }
    }

    public func selectTab(_ ref: WindowRef) {
        locked {
            guard let group = windowTable[ref]?.tabGroup else { return }
            for (r, w) in windowTable where w.tabGroup == group { windowTable[r]!.selectedTab = r == ref }
            focus(ref)
        }
    }

    // MARK: mutations

    public func updateQuirks(_ ref: WindowRef, _ change: (inout FakeWindowQuirks) -> Void) {
        locked { if var w = windowTable[ref] { change(&w.quirks); windowTable[ref] = w } }
    }

    /// Hung app: every AX call blocks for min(`duration`, messaging timeout) then fails `cannotComplete`.
    public func setHung(pid: pid_t, _ hung: Bool, duration: TimeInterval = 5) {
        locked { appTable[pid]?.hung = hung; appTable[pid]?.hangDuration = duration }
    }

    /// `AXEnhancedUserInterface` on: size sets take `slowDelay` and land `inaccuracy` pt short.
    public func setEnhancedUI(pid: pid_t, _ on: Bool, slowDelay: TimeInterval = 0.03, inaccuracy: CGFloat = 13) {
        locked {
            appTable[pid]?.enhancedUI = on
            appTable[pid]?.euiSlowDelay = slowDelay
            appTable[pid]?.euiInaccuracy = inaccuracy
        }
    }

    public func setMinimized(_ ref: WindowRef, _ value: Bool) {
        locked {
            guard windowTable[ref] != nil, windowTable[ref]!.minimized != value else { return }
            windowTable[ref]!.minimized = value
            emit(.window(value ? .miniaturized : .deminiaturized, pid: ref.pid, window: ref))
        }
    }

    public func setAppHidden(pid: pid_t, _ hidden: Bool) {
        locked {
            guard appTable[pid] != nil else { return }
            appTable[pid]!.info.isHidden = hidden
            emit(hidden ? .appHidden(pid) : .appShown(pid))
        }
    }

    /// Native fullscreen: the window moves to a new fullscreen Space (after its own) that becomes
    /// active; subrole stays standard and `AXFullScreen` reads true. Exiting reverses it.
    public func setFullscreen(_ ref: WindowRef, _ on: Bool) {
        locked {
            guard var w = windowTable[ref], w.fullscreen != on,
                  let d = displayList.firstIndex(where: { $0.spaces.contains { $0.id == w.space } }) else { return }
            if on {
                let fs = nextSpaceID
                nextSpaceID += 1
                let pos = (displayList[d].spaces.firstIndex { $0.id == w.space } ?? 0) + 1
                displayList[d].spaces.insert(SpaceInfo(id: fs, display: displayList[d].info.id, kind: .fullscreen, index: nil), at: pos)
                w.beforeFullscreen = (w.space, w.frame)
                w.space = fs
                w.frame = displayList[d].info.frame
                w.fullscreen = true
                displayList[d].active = fs
            } else if let before = w.beforeFullscreen {
                let fs = w.space
                displayList[d].spaces.removeAll { $0.id == fs }
                w.space = before.space
                w.frame = before.frame
                w.fullscreen = false
                w.beforeFullscreen = nil
                displayList[d].active = before.space
            }
            w.inTransition = false
            windowTable[ref] = w
            for (r, tab) in windowTable where r != ref && w.tabGroup != nil && tab.tabGroup == w.tabGroup {
                windowTable[r]!.space = w.space
                windowTable[r]!.frame = w.frame
                windowTable[r]!.fullscreen = w.fullscreen
                windowTable[r]!.beforeFullscreen = w.beforeFullscreen
            }
            emit(.window(.resized, pid: ref.pid, window: ref))
            emit(.activeSpaceChanged)
        }
    }

    /// Real macOS, just before a window reports fullscreen: it drops out of its app's AX window list and
    /// belongs to no Space. `setFullscreen(_, true)` (or another call with `false`) ends it.
    public func setFullscreenTransition(_ ref: WindowRef, _ on: Bool) {
        locked { windowTable[ref]?.inTransition = on }
    }

    public func closeWindow(_ ref: WindowRef) {
        locked {
            guard let closed = windowTable.removeValue(forKey: ref) else { return }
            zOrder.removeAll { $0 == ref }
            if focusedRef == ref { focusedRef = nil }
            if closed.selectedTab, let group = closed.tabGroup,
               let next = zOrder.first(where: { windowTable[$0]?.tabGroup == group }) { selectTab(next) }
            emit(.window(.destroyed, pid: ref.pid, window: ref))
        }
    }

    public func terminate(pid: pid_t) {
        locked {
            appTable[pid] = nil
            for r in windowTable.keys where r.pid == pid { windowTable[r] = nil }
            zOrder.removeAll { $0.pid == pid }
            if focusedPid == pid { focusedPid = nil; focusedRef = nil }
            emit(.appTerminated(pid))
        }
    }

    /// Terminates `pid` and relaunches it as `newPid` with the SAME `CGWindowID`s and frames.
    @discardableResult
    public func relaunch(pid: pid_t, as newPid: pid_t) -> [WindowRef] {
        let (app, wins) = locked { () -> (App?, [Window]) in
            (appTable[pid], zOrder.filter { $0.pid == pid }.compactMap { windowTable[$0] })
        }
        terminate(pid: pid)
        guard let app else { return [] }
        addApp(pid: newPid, bundleID: app.info.bundleID, policy: app.info.activationPolicy)
        return wins.reversed().map {
            addWindow(pid: newPid, id: $0.ref.windowID, frame: $0.frame, role: $0.role, subrole: $0.subrole,
                      space: $0.space, resizable: $0.resizable, hasCloseButton: $0.hasCloseButton,
                      quirks: $0.quirks)
        }.reversed()
    }

    public func focus(_ ref: WindowRef) {
        locked {
            guard windowTable[ref] != nil else { return }
            focusedPid = ref.pid
            focusedRef = ref
            zOrder.removeAll { $0 == ref }
            zOrder.insert(ref, at: 0)
            emit(.appActivated(ref.pid))
            emit(.window(.focused, pid: ref.pid, window: ref))
        }
    }

    public func setActiveSpace(_ space: SpaceID, display: DisplayID) {
        locked {
            guard let d = displayList.firstIndex(where: { $0.info.id == display }) else { return }
            displayList[d].active = space
            emit(.activeSpaceChanged)
        }
    }

    public func moveWindow(_ ref: WindowRef, toSpace space: SpaceID) {
        locked { windowTable[ref]?.space = space }
    }

    public func setFrame(_ ref: WindowRef, _ frame: CGRect) {
        locked { windowTable[ref]?.frame = frame }
    }

    // MARK: inspection

    public func frame(of ref: WindowRef) -> CGRect? { locked { windowTable[ref]?.frame } }
    public func space(of ref: WindowRef) -> SpaceID? { locked { windowTable[ref]?.space } }
    public func isOnscreen(_ ref: WindowRef) -> Bool { locked { windowTable[ref].map(onscreen) ?? false } }
    public func enhancedUI(pid: pid_t) -> Bool { locked { appTable[pid]?.enhancedUI ?? false } }
    public func messagingTimeout(pid: pid_t) -> Float? { locked { appTable[pid]?.messagingTimeout } }
    public func activeSpaceRaw(display: DisplayID) -> SpaceID? {
        locked { resolvePendingSwitch(); return displayList.first { $0.info.id == display }?.active }
    }
    public var cursorPosition: CGPoint { locked { cursor } }
    public var axCalls: [FakeAXCall] { locked { callLog } }
    public func axCalls(for ref: WindowRef) -> [FakeAXCall] {
        locked { callLog.filter { $0.target == ref || ($0.pid == ref.pid && $0.target == nil) } }
    }
    public func clearAXCalls() { locked { callLog.removeAll() } }
    public var events: [PlatformEvent] { locked { emitted } }
    public func clearEvents() { locked { emitted.removeAll() } }
    public var posted: [SyntheticEvent] { locked { postedEvents } }
    public var droppedSwitches: Int { locked { droppedSwitchCount } }
    /// Calls to `carrier`, e.g. "begin 1", "end 1".
    public var carrierCalls: [String] { locked { carrierLog } }
    /// Positions requested from `reorderer`.
    public var reorderRequests: [Int] { locked { reorderLog } }
    /// Pids passed to `ax.forget(pid:)`.
    public var forgottenPids: [pid_t] { locked { forgottenPidList } }

    /// The user physically holds `flags` until the fake clock reaches `releaseAt` (forever if nil).
    public func holdModifiers(_ flags: CGEventFlags, releaseAt: TimeInterval? = nil) {
        locked { heldModifiers = flags; heldModifiersReleaseAt = releaseAt }
    }

    // MARK: internals (call with lock held)

    func displayFor(_ rect: CGRect) -> Display? {
        guard let info = DisplayGeometry.display(for: rect, in: displayList.map(\.info)) else { return nil }
        return displayList.first { $0.info.id == info.id }
    }

    func displayOwning(space: SpaceID) -> Display? {
        displayList.first { $0.spaces.contains { $0.id == space } }
    }

    func onscreen(_ w: Window) -> Bool {
        guard !w.minimized, !w.quirks.orderedOut, appTable[w.ref.pid]?.info.isHidden == false, w.selectedTab,
              let d = displayOwning(space: w.space) else { return false }
        return d.active == w.space
    }

    func resolvePendingSwitch() {
        guard let p = pendingSwitch, clock.now() >= p.at,
              let d = displayList.firstIndex(where: { $0.info.id == p.display }) else { return }
        pendingSwitch = nil
        displayList[d].active = p.target
        if let r = p.carry { windowTable[r]?.space = p.target }
        emit(.activeSpaceChanged)
    }

    /// Default AX hit-test model: the frontmost on-screen window under the point. Its top 28 pt are the
    /// titlebar: `titlebarRegions` hit as their role, elsewhere the window itself. Below is content.
    func hitTest(_ point: CGPoint) -> AXHit? {
        guard let ref = zOrder.first(where: { r in
            guard let w = windowTable[r] else { return false }
            return onscreen(w) && w.frame.contains(point)
        }), let w = windowTable[ref] else { return nil }
        if point.y - w.frame.minY < 28 {
            let f = (point.x - w.frame.minX) / max(w.frame.width, 1)
            let dy = point.y - w.frame.minY
            if let region = w.quirks.titlebarRegions.first(where: {
                f >= $0.from && f < $0.to && dy >= $0.top && dy < $0.bottom
            }) {
                return AXHit(role: region.role, pid: ref.pid, window: region.resolvesWindow ? ref : nil)
            }
            return AXHit(role: "AXWindow", subrole: w.subrole, pid: ref.pid, window: ref, isWindowItself: true)
        }
        return AXHit(role: "AXScrollArea", pid: ref.pid, window: ref)
    }
}
