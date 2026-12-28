import CoreGraphics
import HyprPlatform
import Testing
@testable import HyprKit

private func ref(_ id: CGWindowID) -> Ref { Ref(pid: 1, windowID: id) }

private func win(_ id: CGWindowID, _ x: CGFloat = 0, _ y: CGFloat = 0, _ w: CGFloat = 1,
                 _ h: CGFloat = 1) -> SwitcherSnapshot.Window {
    SwitcherSnapshot.Window(ref: ref(id), app: "A", title: "\(id)", frame: CGRect(x: x, y: y, width: w, height: h))
}

/// Desktop `n` has SpaceID `n`; `recent` defaults to the windows in order.
private func state(_ desktops: [[SwitcherSnapshot.Window]], recent: [CGWindowID]? = nil,
                   focused: CGWindowID? = nil, current: SpaceID = 1) -> SwitcherState {
    let all = desktops.enumerated().map {
        SwitcherSnapshot.Desktop(id: SpaceID($0.offset + 1), number: $0.offset + 1, aspect: 1.6, windows: $0.element)
    }
    let order = recent?.map(ref) ?? desktops.flatMap { $0 }.map(\.ref)
    return SwitcherState(SwitcherSnapshot(display: 1, desktops: all, recent: order, currentDesktop: current,
                                          focused: focused.map(ref)))
}

/// Left half plus two stacked on the right.
private let three = [win(1, 0, 0, 0.5, 1), win(2, 0.5, 0, 0.5, 0.5), win(3, 0.5, 0.5, 0.5, 0.5)]

private func after(_ s: SwitcherState, _ commands: SwitcherCommand...) -> SwitcherSelection? {
    var s = s
    for c in commands { s.apply(c) }
    return s.selection
}

@Suite struct SwitcherStateTests {
    @Test func cyclingFollowsRecencyAndWraps() {
        let s = state([[win(1), win(2), win(3)]], recent: [2, 3, 1], focused: 2)
        #expect(s.selection == .window(ref(2)))
        #expect(after(s, .cycle(1)) == .window(ref(3)))
        #expect(after(s, .cycle(-1)) == .window(ref(1)))
        #expect(after(s, .cycle(1), .cycle(1), .cycle(1)) == .window(ref(2)))
    }

    @Test func nothingFocusedStartsAtTheMostRecent() {
        let s = state([[win(1), win(2)]], recent: [2, 1])
        #expect(s.selection == .desktop(1))
        #expect(after(s, .cycle(1)) == .window(ref(2)))
        #expect(after(s, .cycle(-1)) == .window(ref(1)))
    }

    @Test func withoutWindowsCyclingStepsDesktops() {
        let s = state([[], [], []], current: 2)
        #expect(after(s, .cycle(1)) == .desktop(3))
        #expect(after(s, .cycle(-1), .cycle(-1)) == .desktop(3))
    }

    @Test func jumps() {
        let s = state([[win(1)], [win(2), win(3)], []], focused: 1)
        #expect(after(s, .desktop(2)) == .window(ref(2)))
        #expect(after(s, .desktop(2), .window(2)) == .window(ref(3)))
        #expect(after(s, .desktop(2), .window(3)) == .window(ref(2)))
        #expect(after(s, .desktop(3)) == .desktop(3))
        #expect(after(s, .desktop(9)) == .window(ref(1)))
        // An empty Desktop keeps the place in the recent list.
        #expect(after(s, .desktop(2), .desktop(3), .cycle(1)) == .window(ref(3)))
        #expect(after(s, .last) == .window(ref(3)))
        #expect(after(s, .last, .first) == .window(ref(1)))
    }

    @Test func arrowsInsideADesktop() {
        let s = state([three], focused: 1)
        #expect(after(s, .move(.right)) == .window(ref(2)))
        #expect(after(s, .move(.right), .move(.down)) == .window(ref(3)))
        #expect(after(s, .move(.right), .move(.down), .move(.up)) == .window(ref(2)))
        #expect(after(s, .move(.right), .move(.left)) == .window(ref(1)))
        // Nothing further that way: wraps inside the Desktop.
        #expect(after(s, .move(.right), .move(.up)) == .window(ref(3)))
        #expect(after(s, .move(.right), .move(.down), .move(.down)) == .window(ref(2)))
    }

    @Test func arrowsCrossDesktopsAtTheSameHeight() {
        let next = [win(4, 0, 0, 0.5, 0.5), win(5, 0, 0.5, 0.5, 0.5), win(6, 0.5, 0, 0.5, 1)]
        let s = state([three, next, []], focused: 3)
        #expect(after(s, .move(.right)) == .window(ref(5)))
        #expect(after(s, .desktop(2), .window(3), .move(.right)) == .desktop(3))
        #expect(after(s, .desktop(3), .move(.right)) == .window(ref(1)))
        #expect(after(s, .desktop(3), .move(.left)) == .window(ref(4)))
    }

    /// Going to a Desktop never picks a stowed window; Tab, its number and down / up do.
    @Test func stowedWindowsAreReachedOnPurpose() {
        let shelved = SwitcherSnapshot.Window(ref: ref(4), app: "A", title: "4", frame: CGRect(x: 0, y: 1, width: 0.25, height: 0.2),
                                              stowed: .minimized)
        let s = state([[shelved], [win(1, 0, 0, 0.5, 1), win(2, 0.5, 0, 0.5, 1),
                                   SwitcherSnapshot.Window(ref: ref(3), app: "A", title: "3", frame: shelved.frame, stowed: .hidden)]],
                      recent: [1, 2, 3, 4], focused: 1, current: 2)
        #expect(after(s, .desktop(1)) == .desktop(1))
        #expect(after(s, .desktop(1), .window(1)) == .window(ref(4)))
        #expect(after(s, .cycle(-1)) == .window(ref(4)))
        #expect(after(s, .move(.down)) == .window(ref(3)))
        #expect(after(s, .move(.down), .move(.up)) == .window(ref(1)))
        #expect(after(s, .move(.right)) == .window(ref(2)))
        #expect(after(s, .move(.right), .move(.right)) == .desktop(1))
    }

    @Test func arrowsWalkTheRowsOfTheShelf() {
        let shelved = zip(CGWindowID(2)..., SwitcherSnapshot.shelfFrames(6, showing: 1)).map {
            SwitcherSnapshot.Window(ref: ref($0), app: "A", title: "", frame: $1, stowed: .minimized)
        }
        let s = state([[win(1)] + shelved], focused: 1) // 2 3 4 5 over 6 7
        #expect(after(s, .window(3), .move(.right)) == .window(ref(4)))
        #expect(after(s, .window(3), .move(.down)) == .window(ref(7)))
        #expect(after(s, .window(3), .move(.down), .move(.up)) == .window(ref(3)))
        #expect(after(s, .window(3), .move(.up)) == .window(ref(1)))
    }

    @Test(arguments: [7, 8])
    func upAndDownChangeRows(_ count: Int) {
        let s = state((1...count).map { [win(CGWindowID($0))] }, focused: 1)
        #expect(s.rows.map(\.count) == [4, count - 4])
        #expect(after(s, .move(.down)) == .window(ref(5)))
        #expect(after(s, .move(.down), .move(.up)) == .window(ref(1)))
        #expect(after(s, .desktop(4), .move(.down)) == .window(ref(CGWindowID(count))))
        #expect(after(s, .move(.up)) == .window(ref(1)))
    }

    @Test func keyCodes() throws {
        let trigger = try #require(KeySpec(parsing: "alt+tab"))
        func command(_ code: CGKeyCode, _ mods: KeyModifiers = .option) -> SwitcherCommand? {
            SwitcherCommand(keyCode: code, modifiers: mods, trigger: trigger)
        }
        #expect(command(48) == .cycle(1))
        #expect(command(48, [.option, .shift]) == .cycle(-1))
        #expect(command(0) == .desktop(1))
        #expect(command(41) == .desktop(10))
        #expect(command(19) == .window(2))
        #expect([123, 124, 125, 126].map { command($0) } == [.move(.left), .move(.right), .move(.down), .move(.up)])
        #expect(command(115) == .first && command(119) == .last)
        #expect([36, 49, 76].allSatisfy { command($0) == .commit })
        #expect(command(53) == .cancel)
        #expect(command(12) == nil)
    }
}
