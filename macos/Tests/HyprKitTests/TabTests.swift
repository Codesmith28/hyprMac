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

    /// Tabs opened, switched and closed in fullscreen: whichever is left returns to the tile.
    @Test func tabsInFullscreenReturnToTheTile() {
        let (h, terminal, other) = terminalAndOther()
        let third = h.open(4)
        let before = [terminal, other, third].map { h.frame($0) }
        let id = h.id(terminal)
        h.desk.setFullscreen(terminal, true); h.settle()
        let fullscreen = h.desk.spaces.activeSpace(display: 1)

        let tab = h.desk.openTab(in: terminal, id: 3); h.settle()
        #expect(h.id(tab) == id && h.id(terminal) == nil)
        let last = h.desk.openTab(in: tab, id: 5); h.settle()
        h.desk.setActiveSpace(h.s1, display: 1); h.settle() // the Desktop's snapshot lists background tabs too
        h.desk.setActiveSpace(fullscreen, display: 1); h.settle()
        #expect(h.id(last) == id)
        h.desk.selectTab(terminal); h.settle()
        #expect(h.id(terminal) == id)
        h.desk.closeWindow(terminal); h.settle()
        h.desk.selectTab(tab); h.settle()
        #expect(h.id(tab) == id)

        h.desk.setFullscreen(tab, false); h.settle()
        #expect([tab, other, third].map { h.frame($0) } == before)
    }

    /// While the window enters fullscreen, only its background tab is listed on the old Desktop.
    @Test func aWindowWithTabsEntersAndLeavesFullscreen() {
        let (h, terminal, other) = terminalAndOther()
        let tab = h.desk.openTab(in: terminal, id: 3); h.settle()
        let id = h.id(tab)
        h.desk.setFullscreenTransition(tab, true)
        h.c.queue.sync { h.c.reconcileNow() }
        h.desk.setFullscreen(tab, true); h.settle()
        #expect(h.id(tab) == id)
        h.desk.setFullscreen(tab, false); h.settle()
        #expect(h.frame(tab) == leftHalf && h.frame(other) == rightHalf)
    }

    /// Two fullscreen windows of one app are on Spaces of their own; neither takes the other's tile.
    @Test func separateFullscreenWindowsKeepTheirOwnTiles() {
        let (h, terminal, other) = terminalAndOther()
        let second = h.open(3, pid: 200)
        let before = [terminal, other, second].map { h.frame($0) }
        h.desk.setFullscreen(terminal, true); h.settle()
        h.desk.setActiveSpace(h.s1, display: 1); h.settle()
        h.desk.setFullscreen(second, true); h.settle()
        #expect(h.id(terminal) != nil && h.id(second) != nil && h.id(terminal) != h.id(second))
        h.desk.setFullscreen(second, false); h.settle()
        h.desk.setFullscreen(terminal, false); h.settle()
        #expect([terminal, other, second].map { h.frame($0) } == before)
    }

    /// Another window of the app is not a tab, even right on top of the first.
    @Test func aSecondWindowStillGetsItsOwnTile() {
        let (h, terminal, _) = terminalAndOther()
        let second = h.open(3, pid: 200, frame: leftHalf)
        #expect(h.id(second) != h.id(terminal) && h.id(terminal) != nil)
        #expect(h.tiled(h.s1) == 3)
    }
}
