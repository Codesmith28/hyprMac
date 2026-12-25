import Testing
@testable import HyprApp

struct ShortcutListTests {
    @Test func keyGlyphsNameSpecialKeysAndUppercaseTheRest() {
        #expect(ShortcutList.keyGlyph("left") == "←")
        #expect(ShortcutList.keyGlyph("space") == "Space")
        #expect(ShortcutList.keyGlyph("slash") == "/")
        #expect(ShortcutList.keyGlyph("f") == "F")
    }
}
