/// Keycap glyphs for key names.
enum ShortcutList {
    static func keyGlyph(_ key: String) -> String {
        glyphs[key] ?? key.uppercased()
    }

    private static let glyphs: [String: String] = [
        "left": "←", "right": "→", "up": "↑", "down": "↓",
        "space": "Space", "tab": "⇥", "return": "↩", "escape": "⎋",
        "grave": "`", "minus": "-", "equal": "=", "comma": ",", "period": ".", "slash": "/",
    ]
}
