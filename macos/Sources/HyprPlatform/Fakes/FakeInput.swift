import CoreGraphics
import Foundation

public final class FakeMouseMonitor: MouseMonitoring {
    private var handler: ((PlatformEvent) -> Void)?
    public init() {}
    public func start(_ handler: @escaping (PlatformEvent) -> Void) { self.handler = handler }
    public func stop() { handler = nil }
    public var isRunning: Bool { handler != nil }
    public func simulate(_ event: PlatformEvent) { handler?(event) }
}

public final class FakeThrowHotkeys: ThrowHotkeys {
    private var onThrow: ((Int) -> Void)?
    public var failingDigits: [Int] = []
    public var onToggleFloat: (() -> Void)?
    public var onCenterWindow: (() -> Void)?
    public var onToggleFullscreen: (() -> Void)?
    public var onFocusDirection: ((Direction) -> Void)?
    public var onMoveDirection: ((Direction) -> Void)?
    public var onAction: ((KeyAction) -> Void)?
    public var onMoveDesktop: ((Int) -> Void)?
    public var failedShortcuts: [String] = []
    public var toggleFloatFailed = false
    /// The bindings of the last `start` (nil while stopped).
    public private(set) var bindings: KeyBindings?
    /// How many times `start` ran (a reload registers again).
    public private(set) var startCount = 0
    public init() {}
    /// What the real `HotkeyCenter` would have registered for the current bindings.
    public var registrations: [(id: UInt32, keyCode: UInt32, modifiers: UInt32)] {
        bindings.map { HotkeyCenter.registrations(for: $0) } ?? []
    }
    @discardableResult
    public func start(bindings: KeyBindings, onThrow: @escaping (Int) -> Void) -> [Int] {
        self.bindings = bindings; startCount += 1; self.onThrow = onThrow; return failingDigits
    }
    public func stop() { onThrow = nil; bindings = nil }
    public func press(_ n: Int) { onThrow?(n) }
    /// Simulates ⌥⇧F.
    public func pressToggleFloat() { onToggleFloat?() }
    public func pressCenterWindow() { onCenterWindow?() }
    public func pressToggleFullscreen() { onToggleFullscreen?() }
    public func pressFocus(_ direction: Direction) { onFocusDirection?(direction) }
    public func pressMove(_ direction: Direction) { onMoveDirection?(direction) }
    public func pressMoveDesktop(_ n: Int) { onMoveDesktop?(n) }
    public func pressAction(_ action: KeyAction) { onAction?(action) }
}

public final class FakeSpaceKeyObserver: SpaceKeyObserving {
    private var onSwitch: ((Int) -> Void)?
    public var permitted = true
    /// The modifiers of the last `start` (what the tap filters for).
    public private(set) var modifiers: CGEventFlags = .maskAlternate
    public private(set) var startCount = 0
    public var isRunning: Bool { onSwitch != nil }
    public init() {}
    @discardableResult
    public func start(modifiers: CGEventFlags, onSwitch: @escaping (Int) -> Void) -> Bool {
        startCount += 1
        guard permitted else { return false }
        self.modifiers = modifiers
        self.onSwitch = onSwitch
        return true
    }
    public func stop() { onSwitch = nil }
    /// Feeds a raw key through the real filter.
    public func key(_ code: CGKeyCode, flags: CGEventFlags, isAutorepeat: Bool = false, userData: Int64 = 0) {
        if let n = SpaceKeyFilter.digit(keyCode: code, flags: flags, modifiers: modifiers, isAutorepeat: isAutorepeat,
                                       sourceUserData: userData) {
            onSwitch?(n)
        }
    }
}

/// `EventPoster` over a `FakeDesktop` that also models the native drag trick: a left
/// mouse-down on a draggable titlebar spot grabs the window; a posted ⌥N switches to user
/// Space N of the cursor's display after `switchLatency` (unless a transition is animating,
/// in which case the key is silently dropped) and carries the grabbed window along.
public final class FakeEventPoster: EventPoster {
    let desk: FakeDesktop
    /// Called after every post (outside the lock). Stored on the desk.
    public var onPost: ((SyntheticEvent) -> Void)? {
        get { desk.locked { desk.posterOnPost } }
        set { desk.locked { desk.posterOnPost = newValue } }
    }
    init(_ desk: FakeDesktop) { self.desk = desk }

    public func cursorLocation() -> CGPoint { desk.locked { desk.cursor } }

    public func physicalModifierFlags() -> CGEventFlags {
        desk.locked {
            if let at = desk.heldModifiersReleaseAt, desk.clock.now() >= at { return [] }
            return desk.heldModifiers
        }
    }

    public func isButtonHeld(_ button: CGMouseButton = .left) -> Bool {
        desk.locked { button == .left && desk.mouseIsDown }
    }

    public func setCursor(_ p: CGPoint) { desk.locked { desk.cursor = p } }

    public func post(_ event: SyntheticEvent) {
        desk.locked {
            desk.postedEvents.append(event)
            switch event {
            case .mouseMove(let p), .warpCursor(let p):
                desk.cursor = p
            case .leftMouseDown(let p):
                desk.cursor = p
                desk.mouseIsDown = true
                desk.dragEvents = 0
                desk.dragEngaged = false
                if let hit = desk.hitTest(p), let w = hit.window, SpaceMover.isAcceptableGrab(hit, for: w) {
                    desk.grabbed = w
                }
            case .leftMouseDragged(let p):
                let previous = desk.cursor
                desk.cursor = p
                if desk.mouseIsDown && desk.grabbed == nil,
                   let hit = desk.hitTest(p), let w = hit.window, SpaceMover.isAcceptableGrab(hit, for: w) {
                    desk.grabbed = w
                }
                if desk.mouseIsDown, let g = desk.grabbed, var w = desk.windowTable[g] {
                    desk.dragEvents += 1
                    if desk.dragEvents > w.quirks.dragLag {
                        desk.dragEngaged = true
                        w.frame.origin.x += p.x - previous.x
                        w.frame.origin.y += p.y - previous.y
                        desk.windowTable[g] = w
                    }
                }
            case .leftMouseUp(let p):
                desk.cursor = p
                desk.mouseIsDown = false
                desk.grabbed = nil
                desk.dragEngaged = false
            case .keyDown(let code, let flags):
                requestNativeSwitch(keyCode: code, flags: flags)
            case .keyUp:
                break
            }
        }
        desk.locked { desk.posterOnPost }?(event)
    }

    /// A posted ⌥N (lock held): schedules the Space switch, or drops it while a transition animates.
    private func requestNativeSwitch(keyCode code: CGKeyCode, flags: CGEventFlags) {
        guard desk.nativeSwitchEnabled,
              flags.intersection(SpaceKeyFilter.relevantModifiers) == desk.nativeSwitchFlags,
              let n = DigitKeys.digit(forKeyCode: code),
              let info = DisplayGeometry.display(containing: desk.cursor, in: desk.displayList.map(\.info)),
              let d = desk.displayList.first(where: { $0.info.id == info.id }),
              let target = d.spaces.first(where: { $0.kind == .user && $0.index == n }),
              target.id != d.active else { return }
        let now = desk.clock.now()
        if now < desk.transitionEnd || desk.pendingSwitch != nil {
            desk.droppedSwitchCount += 1
            return
        }
        desk.pendingSwitch = (info.id, target.id, now + desk.switchLatency, desk.mouseIsDown && desk.dragEngaged ? desk.grabbed : nil)
        desk.transitionEnd = now + desk.transitionDuration
    }
}

public final class FakeNativeSwitchShortcuts: NativeSwitchShortcuts {
    public var shortcuts: [Int: CGEventFlags]
    public var chords: [SystemChord]
    public init(_ shortcuts: [Int: CGEventFlags] = [:], chords: [SystemChord] = []) {
        self.shortcuts = shortcuts; self.chords = chords
    }
    public func enabledModifiers() -> [Int: CGEventFlags] { shortcuts }
    public func enabledChords() -> [SystemChord] { chords }
}

/// Test double: `move(to:)` plays a mouse-moved event.
public final class FakeMouseMoveMonitor: MouseMoveMonitoring {
    public private(set) var running = false
    public private(set) var startCount = 0
    private var handler: ((CGPoint) -> Void)?
    public init() {}
    public func start(_ handler: @escaping (CGPoint) -> Void) -> Bool {
        running = true; startCount += 1; self.handler = handler; return true
    }
    public func stop() { running = false; handler = nil }
    public func move(to p: CGPoint) { handler?(p) }
}
