import CoreGraphics

/// Direction in 2D space for BSP tree focus and window movement.
public enum Direction: String, CaseIterable, Sendable {
    case left, down, up, right
}

/// Opt-in actions (`config.keys.<rawValue>`): unbound by default except `rotate_split` (⌥⇧R); order = hotkey id order.
public enum KeyAction: String, CaseIterable, Sendable {
    case resizeLeft = "resize_left", resizeDown = "resize_down", resizeUp = "resize_up", resizeRight = "resize_right"
    case equalize
    case rotateSplit = "rotate_split"
    case toggleZoom = "toggle_zoom"
    case moveDisplayNext = "move_display_next", moveDisplayPrev = "move_display_prev"
    case togglePause = "toggle_pause"
}

/// The configurable shortcuts (`config.keys`).
public struct KeyBindings: Equatable, Sendable {
    /// Modifiers + digit 1–9: throw the focused window to that Desktop.
    public var throwModifiers: KeyModifiers
    /// Modifiers + `toggle_float`'s key: float / tile the focused window.
    public var toggleFloat: KeySpec
    /// Modifiers hyprMac listens for with 1–9 (the native "Switch to Desktop N" shortcut).
    public var switchModifiers: KeyModifiers

    /// Modifiers + digit 1–9: move the whole current Desktop to that position (default ⌃⌥⇧; empty = unbound).
    public var moveDesktopModifiers: KeyModifiers = [.control, .option, .shift]

    /// Opens the window switcher (default ⌥Tab); with ⇧ it goes backwards. Nil = unbound.
    public var windowSwitcher: KeySpec? = KeySpec(modifiers: .option, key: "tab")

    /// Prefix for native navigation and window operations (default: opt + shift).
    public var prefix: KeyModifiers
    /// Center the window (default: pref + c, i.e. ⌥⇧C).
    public var centerWindow: KeySpec
    /// Toggle native macOS fullscreen for the focused window (default: pref + cmd + f, i.e. ⌥⇧⌘F).
    public var toggleFullscreen: KeySpec
    /// Move focus in the BSP tree (pref + h/j/k/l and pref + arrow keys, i.e. ⌥⇧H/J/K/L, ⌥⇧←/↓/↑/→).
    public var focusKeys: [(direction: Direction, spec: KeySpec)]
    /// Move windows in the BSP tree (pref + cmd + h/j/k/l and pref + cmd + arrow keys, i.e. ⌥⇧⌘H/J/K/L, ⌥⇧⌘←/↓/↑/→).
    public var moveKeys: [(direction: Direction, spec: KeySpec)]
    /// Opt-in actions that have a shortcut: `rotate_split` (prefix + R) by default, plus whatever the user bound
    /// (`keys.resize_left`, `keys.toggle_zoom`, …).
    public var actionKeys: [KeyAction: KeySpec] = [:]
    /// Hotkey ids not to register because their chord clashes with a macOS shortcut (`ShortcutConflicts`).
    public var suppressedIDs: Set<UInt32> = []

    public init(
        throwModifiers: KeyModifiers,
        toggleFloat: KeySpec,
        switchModifiers: KeyModifiers,
        prefix: KeyModifiers = [.option, .shift],
        centerWindow: KeySpec? = nil,
        toggleFullscreen: KeySpec? = nil,
        focusKeys: [(direction: Direction, spec: KeySpec)]? = nil,
        moveKeys: [(direction: Direction, spec: KeySpec)]? = nil
    ) {
        self.throwModifiers = throwModifiers
        self.toggleFloat = toggleFloat
        self.switchModifiers = switchModifiers
        self.prefix = prefix
        self.centerWindow = centerWindow ?? KeySpec(modifiers: prefix, key: "c")!
        self.actionKeys = [.rotateSplit: KeySpec(modifiers: prefix, key: "r")!]
        let moveMods = prefix.contains(.shift) ? prefix.union(.command) : prefix.union(.shift)
        self.toggleFullscreen = toggleFullscreen ?? KeySpec(modifiers: moveMods, key: "f")!
        self.focusKeys = focusKeys ?? Self.directionKeys(prefix)
        self.moveKeys = moveKeys ?? Self.directionKeys(moveMods)
    }

    /// hjkl and the arrow keys with `modifiers`, in left/down/up/right order.
    private static func directionKeys(_ modifiers: KeyModifiers) -> [(direction: Direction, spec: KeySpec)] {
        [(.left, "h", "left"), (.down, "j", "down"), (.up, "k", "up"), (.right, "l", "right")].flatMap { dir, vim, arrow in
            [(dir, KeySpec(modifiers: modifiers, key: vim)!), (dir, KeySpec(modifiers: modifiers, key: arrow)!)]
        }
    }

    public static func == (a: KeyBindings, b: KeyBindings) -> Bool {
        a.throwModifiers == b.throwModifiers
            && a.toggleFloat == b.toggleFloat
            && a.switchModifiers == b.switchModifiers
            && a.moveDesktopModifiers == b.moveDesktopModifiers
            && a.windowSwitcher == b.windowSwitcher
            && a.prefix == b.prefix
            && a.centerWindow == b.centerWindow
            && a.toggleFullscreen == b.toggleFullscreen
            && Self.sameKeys(a.focusKeys, b.focusKeys)
            && Self.sameKeys(a.moveKeys, b.moveKeys)
            && a.actionKeys == b.actionKeys
            && a.suppressedIDs == b.suppressedIDs
    }

    private static func sameKeys(_ a: [(direction: Direction, spec: KeySpec)],
                                 _ b: [(direction: Direction, spec: KeySpec)]) -> Bool {
        a.count == b.count && zip(a, b).allSatisfy { $0.direction == $1.direction && $0.spec == $1.spec }
    }

    /// The default shortcuts: throw ⌥⇧1–9, float ⌥⇧F, switch ⌥1–9, and the prefix-based ones described per field.
    public static let defaults = KeyBindings(
        throwModifiers: [.option, .shift],
        toggleFloat: KeySpec(modifiers: [.option, .shift], key: "f")!,
        switchModifiers: [.option])

    /// Opens the shortcuts cheatsheet: prefix + `/` (⌥⇧/, the key labelled "?"). Not configurable.
    public var showShortcuts: KeySpec { KeySpec(modifiers: prefix, key: "slash")! }

    /// From the canonical strings of `hm_config_load_extras`.
    public init?(throw t: String, toggleFloat f: String, switch s: String) {
        guard let t = KeyModifiers(parsing: t), let f = KeySpec(parsing: f), let s = KeyModifiers(parsing: s) else { return nil }
        self.init(throwModifiers: t, toggleFloat: f, switchModifiers: s)
    }
}
