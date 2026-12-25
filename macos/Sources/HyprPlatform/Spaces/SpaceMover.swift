import CoreGraphics
import Foundation

public enum SpaceMoveResult: Equatable, Sendable {
    case moved
    case alreadyThere
    /// `available` is nil when native Spaces are unavailable (count unknown).
    case noSuchSpace(requested: Int, available: Int?)
    case refusedFullscreen
    case noGrabPoint
    case timedOut
    /// The Space switched but the window stayed on its old Space: the app never turned the
    /// synthetic mouse-down into a window drag.
    case leftBehind
    /// A Space transition is still animating; a ⌥N now would be silently dropped. Retry later.
    case transitionInFlight
    case failed(AXBackendError)
}

/// Throws a window to Desktop N. On the window's own display, hold it (by the Dock, or else by its
/// titlebar), post the native "Switch to Desktop N" shortcut (⌥N by default), wait for the Space change
/// to land, release. A Desktop of another display is shown there and the window moved onto it.
///
/// `move` blocks for ~1.5 s, several seconds when the Dock leaves a window behind; call it on its own queue.
public final class SpaceMover {
    public struct Configuration: Sendable {
        /// Below the window's top edge (6–10 pt band).
        public var titlebarOffset: CGFloat = 8
        /// Offset of the "just right of the traffic lights" candidate.
        public var trafficLightsOffset: CGFloat = 80
        /// Pause between mouse-down and the key press (allows custom-titlebar apps to initialize drag).
        public var pressDelay: TimeInterval = 0.04
        /// How long to wait for the window server to show the window following the drag before
        /// pressing ⌥N anyway. Apps that drag their own titlebar (GPUI: Herdr) call
        /// `performWindowDragWithEvent:` late, and only motion after that call moves the window.
        /// Motion already queued is lost, so a quick burst can leave the window behind.
        public var engageTimeout: TimeInterval = 0.3
        /// Poll interval for the window's bounds while waiting for the drag to take hold.
        public var engagePollInterval: TimeInterval = 0.01
        /// Re-post a small drag this often until the window follows (Herdr: ~60 ms, one nudge).
        public var engageNudgeInterval: TimeInterval = 0.02
        public var pollInterval: TimeInterval = 0.01
        /// How long to wait for the active Space to become the target.
        public var switchTimeout: TimeInterval = 1.0
        /// Extra wait after the Space changed before releasing (animation still running).
        public var settle: TimeInterval = 0.12
        /// When no candidate at `titlebarOffset` is usable (e.g. the titlebar is all tab buttons,
        /// as in Ghostty with native tabs), also try the thin band at `thinBandOffset` below the
        /// top edge, where the window itself is hit. Needs live validation: a mouse-down this
        /// close to the edge could start a resize in some apps.
        public var thinBandFallback = true
        public var thinBandOffset: CGFloat = 3
        /// When primary candidates (at titlebarOffset and thinBandOffset) fail (e.g. apps with tabs,
        /// centered search bars / command palettes, or custom toolbars), sample a finer grid across
        /// the titlebar band to find an acceptable grab area.
        public var fineGridFallback = true
        public var fineGridYOffsets: [CGFloat] = [1, 2, 4, 8, 14, 20]
        /// Whether to dynamically inspect and target safe titlebar gaps between and around traffic light buttons.
        public var trafficLightsFallback = true
        /// What to do if physical Shift is still held (the user is still on ⌥⇧N) before ⌥N.
        public var shiftRelease: ShiftReleasePolicy = .waitUpTo(0.04)
        public var shiftPollInterval: TimeInterval = 0.01
        /// Pause after the Dock takes hold of a window, before ⌥N.
        public var carryPressDelay: TimeInterval = 0.03
        /// Pause around the switch back after a failed carry; a ⌥N during a transition is dropped.
        public var returnDelay: TimeInterval = 0.4
        public init() {}
    }

    public enum ShiftReleasePolicy: Equatable, Sendable {
        /// Wait (at most this long) for physical Shift to be released, then post anyway.
        case waitUpTo(TimeInterval)
        /// Post ⌥N right away.
        case postImmediately
    }

    /// What happened with physical Shift before the last ⌥N (logged as well).
    public enum ShiftOutcome: Equatable, Sendable {
        case notHeld
        case released(afterSeconds: TimeInterval)
        case postedWhileHeld
    }

    let ax: AXBackend
    private let spaces: SpaceProvider
    private let displays: DisplayProvider
    private let poster: EventPoster
    private let clock: TimeSource
    private let transitions: SpaceTransitionGuard?
    let windowServer: WindowServerQuery?
    private let nativeShortcuts: NativeSwitchShortcuts?
    private let carrier: WindowCarrier?
    private let flagsLock = NSLock()
    private var fallbackFlags: CGEventFlags = .maskAlternate
    /// The Dock once left a window behind: drag by the titlebar until relaunch.
    private var carrierRejected = false
    public var configuration: Configuration
    /// Shift handling of the most recent throw that reached the key press.
    public private(set) var lastShiftOutcome: ShiftOutcome?

    public init(ax: AXBackend, spaces: SpaceProvider, displays: DisplayProvider, poster: EventPoster,
                clock: TimeSource = SystemTimeSource(), transitions: SpaceTransitionGuard? = nil,
                windowServer: WindowServerQuery? = nil, nativeShortcuts: NativeSwitchShortcuts? = nil,
                carrier: WindowCarrier? = nil, configuration: Configuration = Configuration()) {
        self.windowServer = windowServer
        self.nativeShortcuts = nativeShortcuts
        self.carrier = carrier
        self.ax = ax
        self.spaces = spaces
        self.displays = displays
        self.poster = poster
        self.clock = clock
        self.transitions = transitions
        self.configuration = configuration
    }

    /// Modifiers to post when the native shortcut can't be read (the configured `keys.switch`).
    public var fallbackSwitchFlags: CGEventFlags {
        get { flagsLock.lock(); defer { flagsLock.unlock() }; return fallbackFlags }
        set { flagsLock.lock(); fallbackFlags = newValue; flagsLock.unlock() }
    }

    /// The modifiers of the ACTUAL native "Switch to Desktop N" shortcut (symbolichotkeys), or
    /// `fallbackSwitchFlags` when it isn't readable / enabled.
    public func switchFlags(forDesktop n: Int) -> CGEventFlags {
        nativeShortcuts?.enabledModifiers()[n] ?? fallbackSwitchFlags
    }

    /// Physical Shift still down (the user is still on ⌥⇧N) may stop macOS from recognising
    /// the synthetic ⌥N as "Switch to Desktop N". Wait per `shiftRelease`, and log the outcome.
    private func waitForShiftRelease(posting flags: CGEventFlags) -> ShiftOutcome {
        guard !flags.contains(.maskShift) else { return .notHeld } // a ⇧ shortcut needs no release
        guard poster.physicalModifierFlags().contains(.maskShift) else { return .notHeld }
        let start = clock.now()
        if case .waitUpTo(let limit) = configuration.shiftRelease {
            while clock.now() - start < limit {
                clock.sleep(configuration.shiftPollInterval)
                if !poster.physicalModifierFlags().contains(.maskShift) {
                    let waited = clock.now() - start
                    Log.mover.info("shift released after \(Int(waited * 1000)) ms; posting ⌥N")
                    return .released(afterSeconds: waited)
                }
            }
        }
        Log.mover.notice("posting ⌥N while physical Shift is still held")
        return .postedWhileHeld
    }

    /// Waits until the window server shows the window following the drag, nudging the pointer
    /// meanwhile so there is fresh motion after the app starts its window drag. Returns whether
    /// it took hold; on timeout the throw goes ahead as before (logged).
    @discardableResult
    func waitForDragToTakeHold(_ window: WindowRef, from before: CGRect, grab: CGPoint, dragPoint: CGPoint) -> Bool {
        guard let ws = windowServer else { return false }
        let start = clock.now()
        var lastNudge = start
        var nudges = 0
        while clock.now() - start < configuration.engageTimeout {
            clock.sleep(configuration.engagePollInterval)
            if let now = ws.bounds(of: window.windowID), now.origin != before.origin {
                if nudges > 0 {
                    let ms = Int((clock.now() - start) * 1000)
                    Log.mover.info("drag took hold after \(ms) ms, \(nudges) nudge(s)")
                }
                return true
            }
            if clock.now() - lastNudge >= configuration.engageNudgeInterval {
                nudges += 1
                // Alternate 2 pt further and back, so every nudge is real motion.
                let jitter: CGFloat = nudges % 2 == 1 ? (dragPoint.x >= grab.x ? 2 : -2) : 0
                poster.post(.leftMouseDragged(CGPoint(x: dragPoint.x + jitter, y: dragPoint.y)))
                lastNudge = clock.now()
            }
        }
        let limit = Int(configuration.engageTimeout * 1000)
        Log.mover.notice("drag never took hold of \(window.description) within \(limit) ms; throwing anyway")
        return false
    }

    public func move(_ window: WindowRef, toSpace n: Int) -> SpaceMoveResult {
        let frame: CGRect
        do { frame = try ax.frame(of: window) } catch let e as AXBackendError { return .failed(e) } catch { return .failed(.other(-1)) }
        guard let display = displays.display(for: frame) else { return .failed(.noValue) }

        // Own display first: with "separate Spaces" off every display lists the same Desktops.
        let all = displays.displays().map(\.id)
        guard let target = spaces.userSpace(index: n, display: display.id) ?? spaces.desktop(n, displays: all),
              let key = DigitKeys.keyCode(forDigit: n) else {
            return .noSuchSpace(requested: n, available: spaces.desktopCount(displays: all))
        }
        let here = target.display == display.id
        let showing = spaces.activeSpace(display: target.display) == target.id
        if here && showing { return .alreadyThere }
        if (try? ax.bool(.fullscreen, of: window)) == true { return .refusedFullscreen }
        if !showing, let g = transitions, !g.canSwitch(now: clock.now()) { return .transitionInFlight }

        if !here {
            return moveAcross(window, frame: frame, to: target, showing: showing, desktop: n, key: key)
        }
        if let carrier, carrier.isAvailable, !isCarrierRejected,
           let result = carry(window, with: carrier, to: target, desktop: n, key: key) {
            return result
        }
        return drag(window, to: target, desktop: n, key: key)
    }

    /// Shows Desktop `n` on its display with the native shortcut. False when it doesn't exist or never came up.
    public func show(desktop n: Int) -> Bool {
        guard let target = spaces.desktop(n, displays: displays.displays().map(\.id)),
              let key = DigitKeys.keyCode(forDigit: n) else { return false }
        if spaces.activeSpace(display: target.display) == target.id { return true }
        if let transitions { clock.sleep(transitions.remaining(now: clock.now())) } // a ⌥N during one is dropped
        pressSwitch(n, key: key)
        guard awaitSwitch(to: target.id, on: target.display) else { return false }
        clock.sleep(configuration.settle)
        return true
    }

    private var isCarrierRejected: Bool {
        get { flagsLock.lock(); defer { flagsLock.unlock() }; return carrierRejected }
        set { flagsLock.lock(); carrierRejected = newValue; flagsLock.unlock() }
    }

    /// Show the Desktop on its display, then move the window there by Accessibility.
    private func moveAcross(_ window: WindowRef, frame: CGRect, to target: SpaceInfo, showing: Bool,
                            desktop n: Int, key: CGKeyCode) -> SpaceMoveResult {
        if !showing {
            pressSwitch(n, key: key)
            guard awaitSwitch(to: target.id, on: target.display) else { return .timedOut }
            clock.sleep(configuration.settle)
        }
        guard let area = displays.display(id: target.display)?.visibleFrame else { return .failed(.noValue) }
        let size = CGSize(width: min(frame.width, area.width), height: min(frame.height, area.height))
        let origin = CGPoint(x: area.midX - size.width / 2, y: area.midY - size.height / 2)
        do {
            // size → position → size: a size set on the old display may be clamped to it.
            if size != frame.size { try ax.setSize(size, of: window) }
            try ax.setPosition(origin, of: window)
            if size != frame.size { try ax.setSize(size, of: window) }
        } catch let e as AXBackendError { return .failed(e) } catch { return .failed(.other(-1)) }
        let deadline = clock.now() + configuration.switchTimeout
        while !isWindow(window, on: target) {
            if clock.now() >= deadline { return .leftBehind }
            clock.sleep(configuration.pollInterval)
        }
        return .moved
    }

    /// The Dock holds the window while the Desktop switches (idea from y3owk1n/mimi, MIT).
    /// Nil: the window stayed behind and its Desktop is showing again, so drag it instead.
    private func carry(_ window: WindowRef, with carrier: WindowCarrier, to target: SpaceInfo,
                       desktop n: Int, key: CGKeyCode) -> SpaceMoveResult? {
        let source = spaces.activeSpace(display: target.display)
        do {
            carrier.end(0) // releases whatever a crashed run left held
            carrier.begin(window.windowID)
            defer { carrier.end(window.windowID) }
            clock.sleep(configuration.carryPressDelay)
            pressSwitch(n, key: key)
            guard awaitSwitch(to: target.id, on: target.display) else { return .timedOut }
        }
        clock.sleep(configuration.settle)
        if isWindow(window, on: target) { return .moved }

        Log.mover.error("the Dock left \(window.description) behind; using the titlebar drag from now on")
        isCarrierRejected = true
        guard let back = spaces.spaces(display: target.display).first(where: { $0.id == source })?.index,
              let backKey = DigitKeys.keyCode(forDigit: back) else { return .leftBehind }
        for _ in 0..<3 {
            clock.sleep(configuration.returnDelay)
            pressSwitch(back, key: backKey)
            if awaitSwitch(to: source, on: target.display) {
                clock.sleep(configuration.returnDelay)
                return nil
            }
        }
        return .leftBehind
    }

    /// The titlebar drag. Mouse-up and cursor restore always happen.
    private func drag(_ window: WindowRef, to target: SpaceInfo, desktop n: Int, key: CGKeyCode) -> SpaceMoveResult {
        let frame: CGRect
        do { frame = try ax.frame(of: window) } catch let e as AXBackendError { return .failed(e) } catch { return .failed(.other(-1)) }
        guard let grab = findGrabPoint(for: window, frame: frame) else { return .noGrabPoint }

        let saved = poster.cursorLocation()
        holdWindow(window, frame: frame, grab: grab)
        defer { releaseMouse(grab: grab, restoringCursorTo: saved) }

        clock.sleep(configuration.pressDelay)
        pressSwitch(n, key: key)
        guard awaitSwitch(to: target.id, on: target.display) else { return .timedOut }
        clock.sleep(configuration.settle)
        if !isWindow(window, on: target) {
            Log.mover.error("throw: window \(window.description) failed to travel with space switch")
            return .leftBehind
        }
        return .moved
    }

    private func pressSwitch(_ n: Int, key: CGKeyCode) {
        let flags = switchFlags(forDesktop: n)
        lastShiftOutcome = waitForShiftRelease(posting: flags)
        poster.post(.keyDown(key, flags))
        poster.post(.keyUp(key, flags))
        transitions?.noteTransition(at: clock.now())
    }

    private func awaitSwitch(to space: SpaceID, on display: DisplayID) -> Bool {
        let deadline = clock.now() + configuration.switchTimeout
        while spaces.activeSpace(display: display) != space {
            if clock.now() >= deadline {
                Log.mover.error("switch to space \(space) timed out")
                return false
            }
            clock.sleep(configuration.pollInterval)
        }
        transitions?.noteTransition(at: clock.now())
        return true
    }

    /// By the window's Space; by its display when macOS doesn't say.
    private func isWindow(_ window: WindowRef, on target: SpaceInfo) -> Bool {
        let ids = spaces.isNativeSpacesAvailable ? spaces.spaces(of: window.windowID) : []
        if !ids.isEmpty { return ids.contains(target.id) }
        guard let frame = try? ax.frame(of: window) else { return true }
        return displays.display(for: frame)?.id == target.display
    }

    /// Mouse-down on `grab`, then a drag that the window follows (waiting for it to take hold when
    /// the window server can tell), then back to `grab` with the button still down.
    private func holdWindow(_ window: WindowRef, frame: CGRect, grab: CGPoint) {
        poster.post(.mouseMove(grab))
        poster.post(.leftMouseDown(grab))
        let maxDelta: CGFloat = 12
        let dragDelta: CGFloat = (grab.x + maxDelta < frame.maxX - 6) ? maxDelta : -maxDelta
        let dragPoint = CGPoint(x: grab.x + dragDelta, y: grab.y)
        let before = windowServer?.bounds(of: window.windowID)
        poster.post(.leftMouseDragged(dragPoint))
        if let before { waitForDragToTakeHold(window, from: before, grab: grab, dragPoint: dragPoint) }
        poster.post(.leftMouseDragged(grab))
    }

    private func releaseMouse(grab: CGPoint, restoringCursorTo saved: CGPoint) {
        poster.post(.leftMouseUp(grab))
        let curr = poster.cursorLocation()
        if curr != grab {
            poster.post(.leftMouseUp(curr))
        }
        poster.post(.warpCursor(saved))
        if poster.isButtonHeld(.left) {
            poster.post(.leftMouseUp(saved))
        }
    }
}
