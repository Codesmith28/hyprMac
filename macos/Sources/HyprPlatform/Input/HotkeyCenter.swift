import Carbon.HIToolbox
import Foundation

/// Global `<throw modifiers>`+1–9 ("throw window to Space N") and the toggle-float shortcut.
public protocol ThrowHotkeys: AnyObject {
    /// "Toggle floating ↔ tiling for the focused window" (⌥⇧F by default). Set before `start`.
    var onToggleFloat: (() -> Void)? { get set }
    /// Center the window (⌃⌥C by default). Set before `start`.
    var onCenterWindow: (() -> Void)? { get set }
    /// Toggle native fullscreen of the focused window (⌥⇧⌘F by default). Set before `start`.
    var onToggleFullscreen: (() -> Void)? { get set }
    /// Change focus in the BSP tree in the given direction. Set before `start`.
    var onFocusDirection: ((Direction) -> Void)? { get set }
    /// Move window in the BSP tree in the given direction. Set before `start`.
    var onMoveDirection: ((Direction) -> Void)? { get set }
    /// An unbound-by-default action fired (resize, equalize, rotate, zoom, display move, pause). Set before `start`.
    var onAction: ((KeyAction) -> Void)? { get set }
    /// `moveDesktopModifiers` + 1–9: move the current Desktop to position N. Set before `start`.
    var onMoveDesktop: ((Int) -> Void)? { get set }
    /// Open or cycle the window switcher (⌥Tab; with ⇧ backwards). Set before `start`.
    var onWindowSwitcher: ((_ backwards: Bool) -> Void)? { get set }
    /// Every other shortcut that could not be registered, as shown to the user ("focus_left ⌥⇧H").
    var failedShortcuts: [String] { get }
    /// True when the toggle-float shortcut could not be registered (taken by another app).
    var toggleFloatFailed: Bool { get }
    /// (Re-)registers the hotkeys for `bindings`, dropping the previous registrations first;
    /// returns the digits that failed to register (taken by another app).
    @discardableResult
    func start(bindings: KeyBindings, onThrow: @escaping (Int) -> Void) -> [Int]
    func stop()
}

public extension ThrowHotkeys {
    /// Registers the default shortcuts (⌥⇧1–9, ⌥⇧F, ⌃⌥C, etc.).
    @discardableResult
    func start(onThrow: @escaping (Int) -> Void) -> [Int] { start(bindings: .defaults, onThrow: onThrow) }
}

/// Carbon `RegisterEventHotKey` implementation. Start/stop on the main thread.
public final class HotkeyCenter: ThrowHotkeys {
    /// Default throw modifiers: `optionKey | shiftKey`.
    public static let modifiers = KeyBindings.defaults.throwModifiers.carbon
    public static let signature: OSType = 0x4859_5052 // "HYPR"

    private var refs: [EventHotKeyRef] = []
    private var handler: EventHandlerRef?
    private var onThrow: ((Int) -> Void)?
    public var onToggleFloat: (() -> Void)?
    public var onCenterWindow: (() -> Void)?
    public var onToggleFullscreen: (() -> Void)?
    public var onFocusDirection: ((Direction) -> Void)?
    public var onMoveDirection: ((Direction) -> Void)?
    public var onAction: ((KeyAction) -> Void)?
    public var onMoveDesktop: ((Int) -> Void)?
    public var onWindowSwitcher: ((_ backwards: Bool) -> Void)?
    public private(set) var failedShortcuts: [String] = []
    public private(set) var toggleFloatFailed = false
    public private(set) var currentBindings: KeyBindings?

    /// Hotkey id of ⌥⇧F (digits use their own number 1–9).
    public static let toggleFloatID: UInt32 = 100
    /// Hotkey id of Center Window (⌥⇧C).
    public static let centerWindowID: UInt32 = 200
    /// Hotkey id of Toggle Fullscreen (⌥⇧⌘F).
    public static let toggleFullscreenID: UInt32 = 201
    /// Hotkey ids of the window switcher (⌥Tab) and of its backwards chord (⌥⇧Tab).
    public static let windowSwitcherID: UInt32 = 202
    public static let windowSwitcherBackID: UInt32 = 203
    /// Base ID for focus direction shortcuts.
    public static let focusBaseID: UInt32 = 210
    /// Base ID for move direction shortcuts.
    public static let moveBaseID: UInt32 = 230

    /// Base ID for the unbound-by-default actions (`KeyAction.allCases` order).
    public static let actionBaseID: UInt32 = 250

    /// Base ID for "move this Desktop to position N" (id = base + N).
    public static let moveDesktopBaseID: UInt32 = 300

    public static func hotkeyID(for action: KeyAction) -> UInt32 {
        actionBaseID + UInt32(KeyAction.allCases.firstIndex(of: action) ?? 0)
    }

    /// Every configurable chord (the throw digits excluded), labeled by its `keys.<name>`.
    /// Pure data, so tests and the macOS-shortcut conflict check can use it.
    public static func namedChords(for bindings: KeyBindings) -> [(id: UInt32, name: String, spec: KeySpec)] {
        var list: [(id: UInt32, name: String, spec: KeySpec)] = []
        list.append((toggleFloatID, "toggle_float", bindings.toggleFloat))
        list.append((centerWindowID, "center_window", bindings.centerWindow))
        list.append((toggleFullscreenID, "toggle_fullscreen", bindings.toggleFullscreen))
        if let spec = bindings.windowSwitcher {
            list.append((windowSwitcherID, "window_switcher", spec))
            var back = spec
            back.modifiers.insert(.shift) // the core rejects a configured ⇧, so this never duplicates
            list.append((windowSwitcherBackID, "window_switcher (backwards)", back))
        }
        for (i, item) in bindings.focusKeys.enumerated() {
            list.append((focusBaseID + UInt32(i), "focus_\(item.direction.rawValue)", item.spec))
        }
        for (i, item) in bindings.moveKeys.enumerated() {
            list.append((moveBaseID + UInt32(i), "move_\(item.direction.rawValue)", item.spec))
        }
        for action in KeyAction.allCases {
            if let spec = bindings.actionKeys[action] { list.append((hotkeyID(for: action), action.rawValue, spec)) }
        }
        return list
    }

    /// Every registration for `bindings`, in order: (hotkey id, virtual key code, Carbon modifiers).
    /// Chords in `bindings.suppressedIDs` are left out. Pure data, so tests can check it.
    public static func registrations(for bindings: KeyBindings) -> [(id: UInt32, keyCode: UInt32, modifiers: UInt32)] {
        var list: [(id: UInt32, keyCode: UInt32, modifiers: UInt32)] = []
        for n in 1...9 {
            if let kc = DigitKeys.keyCode(forDigit: n) {
                list.append((UInt32(n), UInt32(kc), bindings.throwModifiers.carbon))
            }
        }
        for c in namedChords(for: bindings) where !bindings.suppressedIDs.contains(c.id) {
            list.append((c.id, c.spec.keyCode, c.spec.modifiers.carbon))
        }
        // Empty means unbound: bare digits must never be registered.
        for n in 1...9 where !bindings.moveDesktopModifiers.isEmpty {
            if let kc = DigitKeys.keyCode(forDigit: n) {
                list.append((moveDesktopBaseID + UInt32(n), UInt32(kc), bindings.moveDesktopModifiers.carbon))
            }
        }
        return list
    }

    /// The default registrations: (hotkey id, virtual key code).
    public static var registrationTable: [(id: UInt32, keyCode: UInt32)] {
        registrations(for: .defaults).map { ($0.id, $0.keyCode) }
    }

    public init() {}

    @discardableResult
    public func start(bindings: KeyBindings, onThrow: @escaping (Int) -> Void) -> [Int] {
        stop()
        self.onThrow = onThrow
        self.currentBindings = bindings
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let me = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(GetApplicationEventTarget(), { _, event, refcon in
            guard let event, let refcon else { return OSStatus(eventNotHandledErr) }
            var id = EventHotKeyID()
            let st = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                       nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
            guard st == noErr, id.signature == HotkeyCenter.signature else { return OSStatus(eventNotHandledErr) }
            Unmanaged<HotkeyCenter>.fromOpaque(refcon).takeUnretainedValue().dispatch(id: id.id)
            return noErr
        }, 1, &spec, me, &handler)

        var failed: [Int] = []
        failedShortcuts = []
        toggleFloatFailed = false
        for (id, code, modifiers) in Self.registrations(for: bindings) {
            var ref: EventHotKeyRef?
            let st = RegisterEventHotKey(code, modifiers, EventHotKeyID(signature: Self.signature, id: id),
                                         GetApplicationEventTarget(), 0, &ref)
            if st == noErr, let ref { refs.append(ref) }
            else if id == Self.toggleFloatID { toggleFloatFailed = true }
            else if id <= 9 { failed.append(Int(id)) }
            else { failedShortcuts.append(Self.label(for: id, in: bindings)) }
        }
        if !failed.isEmpty { Log.input.error("hotkeys \(bindings.throwModifiers.symbols)\(failed) failed to register") }
        if !failedShortcuts.isEmpty { Log.input.error("hotkeys failed to register: \(self.failedShortcuts)") }
        if toggleFloatFailed { Log.input.error("hotkey \(bindings.toggleFloat.display) failed to register") }
        return failed
    }

    /// "focus_left ⌥⇧H", for a registration other than a throw digit.
    static func label(for id: UInt32, in bindings: KeyBindings) -> String {
        if id > moveDesktopBaseID, id <= moveDesktopBaseID + 9 {
            return "move_desktop \(bindings.moveDesktopModifiers.symbols)\(id - moveDesktopBaseID)"
        }
        guard let chord = namedChords(for: bindings).first(where: { $0.id == id }) else { return "hotkey \(id)" }
        return "\(chord.name) \(chord.spec.display)"
    }

    /// Routes a pressed hotkey id to its callback; digits 1-9 are the throw.
    func dispatch(id: UInt32) {
        func index(of base: UInt32, count: Int) -> Int? {
            id >= base && id < base + UInt32(count) ? Int(id - base) : nil
        }
        if id == Self.toggleFloatID {
            onToggleFloat?()
        } else if id == Self.centerWindowID {
            onCenterWindow?()
        } else if id == Self.toggleFullscreenID {
            onToggleFullscreen?()
        } else if id == Self.windowSwitcherID || id == Self.windowSwitcherBackID {
            onWindowSwitcher?(id == Self.windowSwitcherBackID)
        } else if let i = index(of: Self.focusBaseID, count: currentBindings?.focusKeys.count ?? 0) {
            if let direction = currentBindings?.focusKeys[i].direction { onFocusDirection?(direction) }
        } else if let i = index(of: Self.moveBaseID, count: currentBindings?.moveKeys.count ?? 0) {
            if let direction = currentBindings?.moveKeys[i].direction { onMoveDirection?(direction) }
        } else if let i = index(of: Self.actionBaseID, count: KeyAction.allCases.count) {
            onAction?(KeyAction.allCases[i])
        } else if let i = index(of: Self.moveDesktopBaseID + 1, count: 9) {
            onMoveDesktop?(i + 1)
        } else {
            onThrow?(Int(id))
        }
    }

    public func stop() {
        for r in refs { UnregisterEventHotKey(r) }
        refs.removeAll()
        if let h = handler { RemoveEventHandler(h) }
        handler = nil
        onThrow = nil
    }

    deinit { stop() }
}
