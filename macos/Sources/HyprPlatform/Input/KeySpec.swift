import Carbon.HIToolbox
import CoreGraphics

/// Modifier keys of a shortcut. Pure value type: names ↔ Carbon masks ↔ `CGEventFlags`.
public struct KeyModifiers: OptionSet, Hashable, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    public static let control = KeyModifiers(rawValue: 1)
    public static let option = KeyModifiers(rawValue: 2)
    public static let shift = KeyModifiers(rawValue: 4)
    public static let command = KeyModifiers(rawValue: 8)

    /// Parses `"alt+shift"` (case-insensitive; alt/opt/option, shift, ctrl/control, cmd/command).
    /// Nil for an empty text, an unknown name or a duplicate.
    public init?(parsing text: String) {
        var mods: KeyModifiers = []
        for part in text.lowercased().split(separator: "+", omittingEmptySubsequences: false) {
            guard let m = Self.byName[String(part)], !mods.contains(m) else { return nil }
            mods.insert(m)
        }
        guard !mods.isEmpty else { return nil }
        self = mods
    }

    private static let byName: [String: KeyModifiers] = [
        "alt": .option, "opt": .option, "option": .option, "shift": .shift,
        "ctrl": .control, "control": .control, "cmd": .command, "command": .command,
    ]

    /// One row per modifier, in "⌃⌥⇧⌘" order.
    private static let table: [(modifier: KeyModifiers, carbon: Int, cg: CGEventFlags, symbol: String)] = [
        (.control, controlKey, .maskControl, "⌃"), (.option, optionKey, .maskAlternate, "⌥"),
        (.shift, shiftKey, .maskShift, "⇧"), (.command, cmdKey, .maskCommand, "⌘"),
    ]

    /// `RegisterEventHotKey` modifier mask.
    public var carbon: UInt32 {
        UInt32(Self.table.filter { contains($0.modifier) }.reduce(0) { $0 | $1.carbon })
    }

    public var cgFlags: CGEventFlags {
        Self.table.filter { contains($0.modifier) }.reduce(into: CGEventFlags()) { $0.insert($1.cg) }
    }

    public init(cgFlags f: CGEventFlags) {
        self = Self.table.filter { f.contains($0.cg) }.reduce(into: KeyModifiers()) { $0.insert($1.modifier) }
    }

    /// "⌃⌥⇧⌘" order, for messages.
    public var symbols: String {
        Self.table.filter { contains($0.modifier) }.map(\.symbol).joined()
    }
}

/// A shortcut: modifiers plus one key (`toggle_float`).
public struct KeySpec: Equatable, Sendable {
    public var modifiers: KeyModifiers
    /// Canonical lower-case name (`"f"`, `"space"`, `"f5"` …).
    public var key: String
    public var keyCode: UInt32

    public init?(modifiers: KeyModifiers, key: String) {
        guard !modifiers.isEmpty, let code = Self.keyCodes[key.lowercased()] else { return nil }
        self.modifiers = modifiers
        self.key = key.lowercased()
        self.keyCode = code
    }

    /// Parses `"alt+shift+f"` (exactly one key, at least one modifier).
    public init?(parsing text: String) {
        let parts = text.lowercased().split(separator: "+", omittingEmptySubsequences: false).map(String.init)
        guard parts.count >= 2, let key = parts.last,
              let mods = KeyModifiers(parsing: parts.dropLast().joined(separator: "+")) else { return nil }
        self.init(modifiers: mods, key: key)
    }

    /// "⌥⇧F".
    public var display: String { modifiers.symbols + key.uppercased() }

    /// ANSI virtual key codes of every key name the config grammar accepts.
    public static let keyCodes: [String: UInt32] = [
        "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11, "q": 12,
        "w": 13, "e": 14, "r": 15, "y": 16, "t": 17, "o": 31, "u": 32, "i": 34, "p": 35, "l": 37, "j": 38,
        "k": 40, "n": 45, "m": 46,
        "1": 18, "2": 19, "3": 20, "4": 21, "5": 23, "6": 22, "7": 26, "8": 28, "9": 25, "0": 29,
        "f1": 122, "f2": 120, "f3": 99, "f4": 118, "f5": 96, "f6": 97, "f7": 98, "f8": 100, "f9": 101,
        "f10": 109, "f11": 103, "f12": 111,
        "space": 49, "tab": 48, "return": 36, "escape": 53, "grave": 50, "minus": 27, "equal": 24,
        "comma": 43, "period": 47, "slash": 44,
        "left": 123, "right": 124, "down": 125, "up": 126,
    ]
}
