import CoreGraphics
import Foundation
import Testing
@testable import HyprPlatform

@Suite struct DesktopMoverTests {
    /// Desktops 1-5 on one display, showing Desktop `on`.
    func setup(on: Int = 2) -> (FakeDesktop, [SpaceID], DesktopMover) {
        let desk = makeDesk(spaces: 5)
        let ids = desk.spaces.spaces(display: 1).map(\.id)
        desk.setActiveSpace(ids[on - 1], display: 1)
        let mover = DesktopMover(spaces: desk.spaces, displays: desk.displays, reorderer: desk.reorderer,
                                 clock: desk.clock)
        return (desk, ids, mover)
    }

    func order(_ desk: FakeDesktop) -> [SpaceID] { desk.spaces.spaces(display: 1).map(\.id) }

    @Test func movingRightShiftsTheOthersLeft() {
        let (desk, ids, mover) = setup()
        #expect(mover.move(desktopOn: 1, to: 4) == .moved(from: 2))
        #expect(order(desk) == [ids[0], ids[2], ids[3], ids[1], ids[4]])
        #expect(desk.reorderRequests == [3])
    }

    @Test func movingLeftShiftsTheOthersRight() {
        let (desk, ids, mover) = setup(on: 4)
        #expect(mover.move(desktopOn: 1, to: 2) == .moved(from: 4))
        #expect(order(desk) == [ids[0], ids[3], ids[1], ids[2], ids[4]])
    }

    @Test func fullscreenSpacesKeepTheirPlaceInTheList() {
        let (desk, ids, mover) = setup(on: 1)
        for id in ids.dropFirst(3) { desk.removeSpace(id) }
        let full = desk.addSpace(display: 1, id: 50, kind: .fullscreen)
        #expect(mover.move(desktopOn: 1, to: 3) == .moved(from: 1))
        #expect(order(desk) == [ids[1], ids[2], ids[0], full])
        desk.setActiveSpace(full, display: 1)
        #expect(mover.move(desktopOn: 1, to: 1) == .unsupported)
    }

    @Test func refusals() {
        let (desk, _, mover) = setup()
        #expect(mover.move(desktopOn: 1, to: 2) == .alreadyThere)
        #expect(mover.move(desktopOn: 1, to: 9) == .noSuchDesktop(available: 5))
        desk.addDisplay(2, frame: rect(1440, 0, 1920, 1080))
        #expect(mover.move(desktopOn: 1, to: 6) == .onAnotherDisplay)
        desk.reorderAvailable = false
        #expect(mover.move(desktopOn: 1, to: 4) == .unsupported)
        let none = DesktopMover(spaces: desk.spaces, displays: desk.displays, reorderer: nil, clock: desk.clock)
        #expect(none.move(desktopOn: 1, to: 4) == .unsupported)
        #expect(desk.reorderRequests.isEmpty)
    }

    @Test func unchangedOrderIsNotConfirmedAndLaterPressesStillTry() {
        let (desk, _, mover) = setup()
        desk.reorderIgnored = true
        let start = desk.clock.now()
        #expect(mover.move(desktopOn: 1, to: 4) == .notConfirmed)
        #expect(desk.clock.now() - start >= 1)
        desk.reorderIgnored = false
        #expect(mover.move(desktopOn: 1, to: 4) == .moved(from: 2))
    }
}
