import CoreGraphics
import Foundation
import HyprPlatform
import Testing
@testable import HyprKit

/// The coordinator's side of the window switcher: what it lists and how the pick gets focus.
@Suite struct SwitcherTests {
    private func snapshot(_ h: Harness) throws -> SwitcherSnapshot {
        try #require(h.c.queue.sync { h.c.switcherSnapshot() })
    }
    private func focused(_ h: Harness) -> Ref? { try? h.desk.ax.focusedWindow(pid: 100) }

    @Test func listsEveryDesktopByRecentFocus() throws {
        let h = Harness(); h.start()
        let a = h.open(1), b = h.open(2)
        let far = h.open(3, space: h.s2, focus: false)
        h.desk.focus(a); h.settle()

        let s = try snapshot(h)
        #expect(s.desktops.map(\.number) == [1, 2, 3])
        #expect(s.desktops.map { $0.windows.map(\.ref) } == [[a, b], [far], []])
        #expect(s.recent == [a, b, far])
        #expect(s.focused == a)
        #expect(s.currentDesktop == h.s1)
        let frame = try #require(s.desktops[0].windows.last?.frame) // `rightHalf` of the usable area
        #expect(frame.isApproximately(rect(724 / 1440, 12 / 875, 704 / 1440, 851 / 875), tolerance: 0.001))
    }

    @Test func listsStowedWindowsLastAndOneOfTwoTabs() throws {
        let h = Harness(); h.start()
        let a = h.open(1), b = h.open(2)
        h.desk.setMinimized(b, true)
        h.desk.addApp(pid: 200, bundleID: "com.example.hidden")
        let c = h.open(3, pid: 200, focus: false)
        h.desk.setAppHidden(pid: 200, true)
        // Two tabs of one window on a Desktop that isn't showing.
        let tab = h.open(4, space: h.s2, focus: false)
        let last = h.open(5, space: h.s2, focus: false)
        h.settle()
        let s = try snapshot(h)
        #expect(s.desktops[0].windows.map(\.ref) == [a, b, c])
        #expect(s.desktops[0].windows.map(\.stowed) == [nil, .minimized, .hidden])
        #expect(s.desktops[0].windows.map { $0.frame.minY >= 1 } == [false, true, true])
        #expect(s.recent.first == a && s.recent.suffix(2) == [b, c])
        #expect(s.desktops[1].windows.count == 1)
        #expect([tab, last].contains(s.desktops[1].windows[0].ref))
    }

    @Test func manyStowedWindowsWrapIntoRows() throws {
        let h = Harness(); h.start()
        h.open(1)
        for id in 2...6 { h.desk.setMinimized(h.open(CGWindowID(id)), true) }
        h.settle()
        let desktop = try snapshot(h).desktops[0]
        #expect(desktop.showingCount == 1)
        #expect(desktop.windows.map(\.shelfRow) == [nil, 0, 0, 0, 0, 1])
        #expect(desktop.shelfRows == 2)
        #expect(SwitcherSnapshot.shelfFrames(5, showing: 2).allSatisfy { $0.minY == 1 }) // a wider card fits more
    }

    /// The window server keeps listing some closed windows, on the Desktop they were on.
    @Test func closedWindowsAreNotListedOnceTheirDesktopWasShown() throws {
        let h = Harness(); h.start()
        let a = h.open(1)
        var quirks = FakeWindowQuirks()
        quirks.unknownToAX = true
        let ghost = h.open(2, frame: rect(200, 200, 120, 600), space: h.s2, focus: false, quirks: quirks)
        #expect(try snapshot(h).recent == [a, ghost]) // could be a real window: its Desktop was never shown
        h.c.focus(.desktop(h.s2)); h.settle()
        h.c.focus(.desktop(h.s1)); h.settle()
        #expect(try snapshot(h).recent == [a])
    }

    /// Teams and LocalSend only hide their window when it is closed: it still answers, with its last tile's frame.
    @Test func windowsPutAwayOnCloseAreNotListed() throws {
        let h = Harness(); h.start()
        let a = h.open(1)
        h.c.focus(.desktop(h.s2)); h.settle()
        let b = h.open(2)
        h.c.focus(.desktop(h.s1)); h.settle()
        #expect(try Set(snapshot(h).recent) == [a, b])
        h.c.focus(.desktop(h.s2)); h.settle()
        h.desk.updateQuirks(b) { $0.orderedOut = true }
        h.reconcile()
        h.c.focus(.desktop(h.s1)); h.settle()
        #expect(try snapshot(h).recent == [a])
    }

    /// Accessibility stops listing a window that moves to a Desktop that isn't showing; it is still there.
    @Test func aWindowMovedToADesktopShownBeforeIsListed() throws {
        let h = Harness(); h.start()
        let a = h.open(1), b = h.open(2)
        h.c.focus(.desktop(h.s2)); h.settle()
        h.c.focus(.desktop(h.s1)); h.settle()
        h.desk.moveWindow(b, toSpace: h.s2)
        h.desk.updateQuirks(b) { $0.orderedOut = true }
        h.reconcile()
        #expect(try Set(snapshot(h).recent) == [a, b])
    }

    /// Ignored apps are never moved, but ⌥Tab must still reach them; and nothing here depends on tiling.
    @Test func worksWhilePausedAndForIgnoredApps() throws {
        let h = Harness(config: "config = { rules = { ignore = { 'com.example.other' } } }\n"); h.start()
        let a = h.open(1)
        h.desk.addApp(pid: 200, bundleID: "com.example.other")
        let other = h.open(2, pid: 200, focus: false)
        h.c.setPaused(true, reason: nil); h.settle()
        let listed = try snapshot(h).recent
        #expect(Set(listed) == [a, other])
        h.c.focus(.window(other)); h.settle()
        #expect((try? h.desk.ax.bool(.focused, of: other)) == true)
        #expect(try snapshot(h).recent == [other, a])
    }

    @Test func goesToAnotherDesktopAndBack() throws {
        let h = Harness(); h.start()
        let a = h.open(1)
        let far = h.open(2, space: h.s2, focus: false)
        h.c.focus(.window(far)); h.settle()
        #expect(h.desk.activeSpaceRaw(display: 1) == h.s2)
        #expect(focused(h) == far)
        #expect(h.desk.posted.contains(.keyDown(19, .maskAlternate)))
        #expect(try snapshot(h).recent == [far, a])
        h.c.focus(.window(a)); h.settle()
        #expect(h.desk.activeSpaceRaw(display: 1) == h.s1)
        #expect(focused(h) == a)
    }

    /// macOS names no Space for a minimized window; its tile's Desktop is remembered.
    @Test func bringsBackAMinimizedWindowOnItsDesktop() throws {
        let h = Harness(); h.start()
        h.open(1)
        let b = h.open(2)
        h.desk.setMinimized(b, true); h.settle()
        h.c.focus(.desktop(h.s2)); h.settle()
        #expect(try snapshot(h).desktops.map { $0.windows.contains { $0.ref == b } } == [true, false, false])
        h.c.focus(.window(b)); h.settle()
        #expect(h.desk.activeSpaceRaw(display: 1) == h.s1)
        #expect((try? h.desk.ax.bool(.minimized, of: b)) == false)
        #expect(focused(h) == b)
    }

    @Test func showsAnEmptyDesktop() {
        let h = Harness(); h.start()
        h.open(1)
        h.c.focus(.desktop(h.s3)); h.settle()
        #expect(h.desk.activeSpaceRaw(display: 1) == h.s3)
    }

    @Test func shortcutReachesTheDelegate() {
        let h = Harness(); h.start()
        h.hotkeys.pressWindowSwitcher()
        h.hotkeys.pressWindowSwitcher(backwards: true)
        #expect(h.recorder.switcherPresses == [false, true])
    }

    /// Showing a Desktop focuses its frontmost window for a moment; that must not count as a visit.
    @Test func historySkipsFocusOnTheWay() {
        let from = Ref(pid: 1, windowID: 1), passing = Ref(pid: 1, windowID: 2), target = Ref(pid: 1, windowID: 3)
        var history = FocusHistory()
        history.note(from, now: 0)
        history.settle(on: target, until: 5)
        history.note(passing, now: 1)
        history.note(target, now: 2)
        #expect(history.refs == [target, from])
        history.note(passing, now: 6)
        #expect(history.refs == [passing, target, from])
        history.forget { $0 == target }
        #expect(history.refs == [passing, from])
    }

    @Test func titlesLoseControlAndDirectionCharacters() {
        #expect(Coordinator.printable("a\u{202E}b\n\u{200B}c 👩‍💻") == "abc 👩‍💻")
    }
}
