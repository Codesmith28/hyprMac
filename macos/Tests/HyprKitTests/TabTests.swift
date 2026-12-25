import CoreGraphics
import HyprPlatform
import Testing
@testable import HyprKit

/// Native tabs are separate windows to macOS; the tile must not notice when the selected one changes.
@Suite struct TabTests {
    /// A terminal on the left, another app on the right.
    private func terminalAndOther() -> (Harness, terminal: Ref, other: Ref) {
        let h = Harness(); h.start()
        h.desk.addApp(pid: 200, bundleID: "com.example.terminal")
        let terminal = h.open(1, pid: 200)
        let other = h.open(2)
        return (h, terminal, other)
    }

    @Test func openingSwitchingAndClosingTabsKeepsTheTile() {
        let (h, terminal, other) = terminalAndOther()
        #expect(h.frame(terminal) == leftHalf && h.frame(other) == rightHalf)
        let id = h.id(terminal)

        let tab = h.desk.openTab(in: terminal, id: 3); h.settle()
        #expect(h.frame(tab) == leftHalf && h.frame(other) == rightHalf)
        #expect(h.id(tab) == id && h.id(terminal) == nil)

        h.desk.selectTab(terminal); h.settle()
        #expect(h.frame(terminal) == leftHalf && h.frame(other) == rightHalf)
        #expect(h.id(terminal) == id)

        h.desk.closeWindow(terminal); h.settle()
        #expect(h.frame(tab) == leftHalf && h.frame(other) == rightHalf)
        #expect(h.id(tab) == id)
        #expect((try? h.desk.ax.bool(.focused, of: tab)) == true)

        h.desk.closeWindow(tab); h.settle()
        #expect(h.frame(other) == root)
        #expect(h.tiled(h.s1) == 1)
    }

    @Test func aTabOfAFloatingWindowFloats() {
        let (h, terminal, other) = terminalAndOther()
        h.desk.focus(terminal); h.settle()
        h.hotkeys.pressToggleFloat(); h.settle()
        #expect(h.frame(other) == root)
        let floating = h.frame(terminal)
        let tab = h.desk.openTab(in: terminal, id: 3); h.settle()
        #expect(h.frame(tab) == floating && h.frame(other) == root)
    }

    /// Another window of the app is not a tab, even right on top of the first.
    @Test func aSecondWindowStillGetsItsOwnTile() {
        let (h, terminal, _) = terminalAndOther()
        let second = h.open(3, pid: 200, frame: leftHalf)
        #expect(h.id(second) != h.id(terminal) && h.id(terminal) != nil)
        #expect(h.tiled(h.s1) == 3)
    }
}
