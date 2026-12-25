import CoreGraphics
import Foundation
import Testing
@testable import HyprPlatform

@Suite struct SpaceMoverTests {
    let frame = rect(100, 100, 800, 600)

    func setup(spaces: Int = 3) -> (FakeDesktop, WindowRef, SpaceMover) {
        let desk = makeDesk(spaces: spaces)
        let w = desk.addWindow(pid: 100, id: 1, frame: frame)
        desk.focus(w)
        desk.poster.setCursor(CGPoint(x: 1000, y: 800))
        let mover = SpaceMover(ax: desk.ax, spaces: desk.spaces, displays: desk.displays, poster: desk.poster, clock: desk.clock)
        return (desk, w, mover)
    }

    @Test func grabCandidates() {
        let pts = SpaceMover.grabCandidates(for: frame)
        #expect(pts == [CGPoint(x: 300, y: 108), CGPoint(x: 500, y: 108), CGPoint(x: 700, y: 108), CGPoint(x: 180, y: 108)])
        // Traffic-lights candidate is clamped inside narrow windows.
        #expect(SpaceMover.grabCandidates(for: rect(0, 0, 60, 60)).last == CGPoint(x: 59, y: 8))
    }

    @Test func grabAcceptance() {
        let w = WindowRef(pid: 1, windowID: 1), other = WindowRef(pid: 1, windowID: 2)
        #expect(SpaceMover.isAcceptableGrab(AXHit(role: "AXWindow", pid: 1, window: w, isWindowItself: true), for: w))
        #expect(SpaceMover.isAcceptableGrab(AXHit(role: "AXGroup", pid: 1, window: w), for: w))
        #expect(SpaceMover.isAcceptableGrab(AXHit(role: "AXUnknown", pid: 1, window: w), for: w))
        #expect(SpaceMover.isAcceptableGrab(AXHit(role: "AXToolbar", pid: 1, window: w), for: w))
        #expect(SpaceMover.isAcceptableGrab(AXHit(role: "AXTabGroup", pid: 1, window: w), for: w))
        #expect(SpaceMover.isAcceptableGrab(AXHit(role: "AXStaticText", pid: 1, window: w), for: w))
        #expect(SpaceMover.isAcceptableGrab(AXHit(role: "AXGenericElement", pid: 1, window: w), for: w))
        #expect(SpaceMover.isAcceptableGrab(AXHit(role: "AXImage", pid: 1, window: w), for: w))
        #expect(SpaceMover.isAcceptableGrab(AXHit(role: "AXHeading", pid: 1, window: w), for: w))
        #expect(SpaceMover.isAcceptableGrab(AXHit(role: "AXSplitGroup", pid: 1, window: w), for: w))
        #expect(!SpaceMover.isAcceptableGrab(AXHit(role: "AXGroup", pid: 1, window: other), for: w))
        #expect(!SpaceMover.isAcceptableGrab(AXHit(role: "AXGroup", pid: 1, window: nil), for: w))
        #expect(!SpaceMover.isAcceptableGrab(nil, for: w))
    }

    @Test(arguments: ["AXButton", "AXRadioButton", "AXTab", "AXTextField", "AXSearchField", "AXPopUpButton", "AXMenuButton", "AXComboBox", "AXSlider", "AXCheckBox"])
    func controlsRejected(_ role: String) {
        let w = WindowRef(pid: 1, windowID: 1)
        #expect(!SpaceMover.isAcceptableGrab(AXHit(role: role, pid: 1, window: w), for: w))
    }

    @Test func movesWithExactEventSequence() throws {
        let (desk, w, mover) = setup()
        let target = try #require(desk.spaces.userSpace(index: 2, display: 1))
        #expect(mover.move(w, toSpace: 2) == .moved)
        let grab = CGPoint(x: 300, y: 108)
        let dragPoint = CGPoint(x: 312, y: 108)
        #expect(desk.posted == [
            .mouseMove(grab), .leftMouseDown(grab),
            .leftMouseDragged(dragPoint),
            .leftMouseDragged(grab),
            .keyDown(19, .maskAlternate), .keyUp(19, .maskAlternate),
            .leftMouseUp(grab), .warpCursor(CGPoint(x: 1000, y: 800)),
        ])
        #expect(desk.space(of: w) == target.id)
        #expect(desk.spaces.activeSpace(display: 1) == target.id)
        #expect(desk.cursorPosition == CGPoint(x: 1000, y: 800))
        let sleeps = desk.clock.sleeps
        #expect(sleeps.first == mover.configuration.pressDelay)
        #expect(sleeps.last == mover.configuration.settle) // settle before mouse-up
        #expect(sleeps.dropFirst().dropLast().allSatisfy { $0 == mover.configuration.pollInterval })
    }

    @Test func noSuchSpaceReportsCount() {
        let (desk, w, mover) = setup(spaces: 3)
        #expect(mover.move(w, toSpace: 5) == .noSuchSpace(requested: 5, available: 3))
        #expect(desk.posted.isEmpty)
    }

    @Test func noSuchSpaceWithoutSkyLightHasUnknownCount() {
        let (desk, w, mover) = setup(spaces: 3)
        desk.spacesUnavailable = true
        #expect(mover.move(w, toSpace: 2) == .noSuchSpace(requested: 2, available: nil))
        #expect(mover.move(w, toSpace: 1) == .alreadyThere)
    }

    @Test func alreadyThere() {
        let (desk, w, mover) = setup()
        #expect(mover.move(w, toSpace: 1) == .alreadyThere)
        #expect(desk.posted.isEmpty)
    }

    @Test func refusesFullscreenWindow() {
        let (desk, w, mover) = setup()
        desk.setFullscreen(w, true)
        #expect(mover.move(w, toSpace: 2) == .refusedFullscreen)
        #expect(desk.posted.isEmpty)
    }

    @Test func noGrabPointWhenTitlebarIsAllControls() {
        let (desk, w, mover) = setup()
        desk.updateQuirks(w) { $0.titlebarRegions = [FakeTitlebarRegion(from: 0, to: 1, role: "AXRadioButton")] }
        #expect(mover.move(w, toSpace: 2) == .noGrabPoint)
        #expect(desk.posted.isEmpty)
        // Primary candidates + fine-grid candidates are all checked and rejected.
        let calls = desk.axCalls.filter { if case .elementAt = $0 { return true }; return false }.count
        #expect(calls > 8)
    }

    /// Quirk 15: the first candidate hits a tab button, the next one hits the titlebar.
    @Test func skipsTabButtonAndUsesTitlebar() {
        let (desk, w, mover) = setup()
        desk.updateQuirks(w) { $0.titlebarRegions = [FakeTitlebarRegion(from: 0.2, to: 0.3, role: "AXRadioButton")] }
        #expect(mover.move(w, toSpace: 3) == .moved)
        #expect(desk.posted[1] == .leftMouseDown(CGPoint(x: 500, y: 108)))
    }

    /// Spike S7/S8: Chrome's tab strip is AXGroup at 25/50/75 %, but traffic lights + 80 is an AXButton.
    @Test func chromeLikeTitlebar() {
        let (desk, w, mover) = setup()
        var calls: [CGPoint] = []
        desk.ax.hitTestOverride = { p in
            calls.append(p)
            return p.x == 180 ? AXHit(role: "AXButton", pid: 100, window: w) : AXHit(role: "AXGroup", pid: 100, window: w)
        }
        #expect(mover.findGrabPoint(for: w, frame: frame) == CGPoint(x: 300, y: 108))
        #expect(!SpaceMover.isAcceptableGrab(desk.ax.hitTestOverride!(CGPoint(x: 180, y: 108)), for: w))
    }

    @Test func overlappingWindowAtGrabPointIsRejected() {
        let (desk, w, mover) = setup()
        // A window in front covers the left half of the titlebar.
        desk.addWindow(pid: 100, id: 2, frame: rect(0, 50, 550, 300))
        #expect(mover.findGrabPoint(for: w, frame: frame) == CGPoint(x: 700, y: 108))
    }

    @Test func timeoutStillReleasesMouseAndRestoresCursor() throws {
        let (desk, w, mover) = setup()
        desk.nativeSwitchEnabled = false
        let grab = try #require(mover.findGrabPoint(for: w, frame: frame))
        let start = desk.clock.now()
        #expect(mover.move(w, toSpace: 2) == .timedOut)
        #expect(desk.clock.now() - start >= 1.0)
        #expect(desk.posted.suffix(2) == [.leftMouseUp(grab), .warpCursor(CGPoint(x: 1000, y: 800))])
        #expect(desk.cursorPosition == CGPoint(x: 1000, y: 800))
        #expect(desk.space(of: w) == desk.spaces.userSpace(index: 1, display: 1)?.id)
    }

    /// Spike S10: a ⌥N during a running transition is dropped → the mover times out (and cleans up).
    @Test func switchDroppedDuringTransitionTimesOut() {
        let (desk, w, mover) = setup()
        desk.poster.post(.keyDown(20, .maskAlternate)) // someone switched to Space 3 just now
        desk.clock.advance(by: 0.4)                    // switch landed, animation still running
        #expect(desk.spaces.activeSpace(display: 1) == desk.spaces.userSpace(index: 3, display: 1)?.id)
        _ = desk.ax // window is on Space 1, which isn't visible anymore; put it on 3 for the hit test
        desk.moveWindow(w, toSpace: desk.spaces.userSpace(index: 3, display: 1)!.id)
        #expect(mover.move(w, toSpace: 2) == .timedOut)
        #expect(desk.droppedSwitches == 1)
        #expect(desk.posted.last == .warpCursor(CGPoint(x: 1000, y: 800)))
    }

    @Test func transitionGuardRefusesEarly() {
        let desk = makeDesk()
        let w = desk.addWindow(pid: 100, id: 1, frame: frame)
        let guardian = SpaceTransitionGuard(settle: 0.5)
        guardian.noteTransition(at: desk.clock.now())
        let mover = SpaceMover(ax: desk.ax, spaces: desk.spaces, displays: desk.displays, poster: desk.poster,
                               clock: desk.clock, transitions: guardian)
        #expect(mover.move(w, toSpace: 2) == .transitionInFlight)
        #expect(desk.posted.isEmpty)
        desk.clock.advance(by: 0.6)
        #expect(mover.move(w, toSpace: 2) == .moved)
        #expect(!guardian.canSwitch(now: desk.clock.now())) // the throw itself started a transition
    }

    /// Spike S4: index N maps to the N-th user Space, not to the raw id.
    @Test func nonContiguousSpaceIds() {
        let desk = FakeDesktop()
        desk.addDisplay(1, frame: mainFrame, visibleFrame: mainVisible, isMain: true, userSpaces: 1) // id 1
        desk.addSpace(display: 1, id: 5)
        desk.addSpace(display: 1, id: 20, kind: .fullscreen)
        desk.addSpace(display: 1, id: 8)
        desk.addApp(pid: 100, bundleID: "x")
        let w = desk.addWindow(pid: 100, id: 1, frame: frame)
        let mover = SpaceMover(ax: desk.ax, spaces: desk.spaces, displays: desk.displays, poster: desk.poster, clock: desk.clock)
        #expect(mover.move(w, toSpace: 3) == .moved)
        #expect(desk.space(of: w) == 8)
        #expect(desk.posted.contains(.keyDown(20, .maskAlternate)))
    }

    @Test func goneWindowFails() {
        let (desk, w, mover) = setup()
        desk.closeWindow(w)
        #expect(mover.move(w, toSpace: 2) == .failed(.invalidUIElement))
        #expect(desk.posted.isEmpty)
    }

    /// Quirk 14: throws on a secondary display at negative coordinates use that display's Spaces.
    @Test func throwOnSecondaryDisplay() {
        let desk = makeDesk(spaces: 2)
        let ids = desk.addDisplay(2, frame: rect(-1920, -180, 1920, 1080), userSpaces: 2)
        let w = desk.addWindow(pid: 100, id: 1, frame: rect(-1800, -100, 800, 600))
        desk.poster.setCursor(CGPoint(x: -100, y: 0))
        let mover = SpaceMover(ax: desk.ax, spaces: desk.spaces, displays: desk.displays, poster: desk.poster, clock: desk.clock)
        #expect(mover.move(w, toSpace: 4) == .moved) // Desktops 3 and 4 are on display 2
        #expect(desk.space(of: w) == ids[1])
        #expect(desk.spaces.activeSpace(display: 1) == desk.spaces.userSpace(index: 1, display: 1)?.id)
        #expect(desk.cursorPosition == CGPoint(x: -100, y: 0))
    }

    @Test func throwWindowWithUnifiedToolbar() {
        let (desk, w, mover) = setup()
        desk.updateQuirks(w) { $0.titlebarRegions = [FakeTitlebarRegion(from: 0, to: 1, role: "AXToolbar")] }
        #expect(mover.move(w, toSpace: 2) == .moved)
        #expect(desk.space(of: w) == desk.spaces.userSpace(index: 2, display: 1)?.id)
    }

    @Test func throwWindowWithTitleText() {
        let (desk, w, mover) = setup()
        desk.updateQuirks(w) { $0.titlebarRegions = [FakeTitlebarRegion(from: 0.2, to: 0.8, role: "AXStaticText")] }
        #expect(mover.move(w, toSpace: 2) == .moved)
        #expect(desk.space(of: w) == desk.spaces.userSpace(index: 2, display: 1)?.id)
    }

    @Test func throwWindowWithElectronGenericElement() {
        let (desk, w, mover) = setup()
        desk.updateQuirks(w) { $0.titlebarRegions = [FakeTitlebarRegion(from: 0, to: 1, role: "AXGenericElement")] }
        #expect(mover.move(w, toSpace: 2) == .moved)
        #expect(desk.space(of: w) == desk.spaces.userSpace(index: 2, display: 1)?.id)
    }

    @Test func fineGridCandidatesIncludeTrafficLightsAndRightMargins() {
        let cfg = SpaceMover.Configuration()
        #expect(cfg.fineGridYOffsets == [1, 2, 4, 8, 14, 20])
        let (_, _, sm) = setup()
        let candidates = sm.fineGridCandidates(for: frame)
        let minY = frame.minY
        func has(_ x: CGFloat, _ y: CGFloat) -> Bool { candidates.contains { $0.x == x && $0.y == y } }
        // Check near traffic lights (80 + 10 = 90 -> 190; 80 + 25 = 105 -> 205)
        #expect(has(190, minY + 1))
        #expect(has(205, minY + 2))
        // Check near right edge (maxX = 900 - 16 = 884; 884 - 80 = 804; 884 - 40 = 844)
        #expect(has(804, minY + 1))
        #expect(has(844, minY + 1))
    }

    @Test func browserWindowWithTabsCoveringAllStandardPointsThrowsViaThinTopStrip() {
        let (desk, w, mover) = setup()
        // Tabs span top 3 to 28 across full width (like Chrome / Brave / Safari)
        desk.updateQuirks(w) {
            $0.titlebarRegions = [FakeTitlebarRegion(from: 0, to: 1, top: 3, bottom: 28, role: "AXRadioButton")]
        }
        let grab = mover.findGrabPoint(for: w, frame: frame)
        #expect(grab != nil)
        #expect(grab?.y == frame.minY + 1) // grabbed via 1 pt strip above tabs
        #expect(mover.move(w, toSpace: 2) == .moved)
        #expect(desk.space(of: w) == desk.spaces.userSpace(index: 2, display: 1)?.id)
        #expect(desk.posted.contains(.leftMouseDragged(CGPoint(x: grab!.x + 12, y: grab!.y))))
        #expect(desk.posted.contains(.leftMouseDragged(grab!)))
    }

    @Test func stuckMouseButtonIsReleasedAsFailSafe() {
        let (desk, w, mover) = setup()
        // Hook into onPost: if leftMouseUp(grab) is posted, keep mouseIsDown = true to simulate
        // WindowServer dropping the mouse up or getting desynced
        var simulateDrop = true
        desk.poster.onPost = { event in
            if case .leftMouseUp = event, simulateDrop {
                desk.locked { desk.mouseIsDown = true }
                simulateDrop = false
            }
        }
        #expect(mover.move(w, toSpace: 2) == .moved)
        // ensureMouseUp() detects poster.isButtonHeld(.left) and posts emergency release at saved cursor
        #expect(desk.posted.suffix(2) == [.warpCursor(CGPoint(x: 1000, y: 800)), .leftMouseUp(CGPoint(x: 1000, y: 800))])
    }

    @Test func windowFailingToTravelWithSpaceSwitchReportsLeftBehind() {
        let (desk, w, mover) = setup()
        // Override spaces provider for this window so it appears to stay on Space 1
        desk.spaces.spacesOverride = { wid in
            if wid == w.windowID { return [desk.spaces.userSpace(index: 1, display: 1)!.id] }
            return nil
        }
        #expect(mover.move(w, toSpace: 2) == .leftBehind)
        // Mouse is still cleanly released
        #expect(desk.posted.suffix(2) == [.leftMouseUp(CGPoint(x: 300, y: 108)), .warpCursor(CGPoint(x: 1000, y: 800))])
    }
}

/// Desktop numbers run across displays: display 1 has 1 and 2, display 2 has 3 and 4.
@Suite struct CrossDisplayThrowTests {
    let frame = rect(100, 100, 800, 600)

    func setup(frame: CGRect) -> (FakeDesktop, [SpaceID], WindowRef, SpaceMover) {
        let desk = makeDesk(spaces: 2)
        let ids = desk.addDisplay(2, frame: rect(1440, 0, 1920, 1080), userSpaces: 2)
        let w = desk.addWindow(pid: 100, id: 1, frame: frame)
        let mover = SpaceMover(ax: desk.ax, spaces: desk.spaces, displays: desk.displays, poster: desk.poster,
                               clock: desk.clock, carrier: desk.carrier)
        return (desk, ids, w, mover)
    }

    @Test func showingDesktopNeedsNoShortcut() {
        let (desk, ids, w, mover) = setup(frame: frame)
        #expect(mover.move(w, toSpace: 3) == .moved)
        #expect(desk.posted.isEmpty)
        #expect(desk.carrierCalls.isEmpty)
        #expect(desk.space(of: w) == ids[0])
        #expect(desk.frame(of: w) == rect(2000, 252.5, 800, 600))
    }

    @Test func hiddenDesktopIsShownFirst() {
        let (desk, ids, w, mover) = setup(frame: frame)
        #expect(mover.move(w, toSpace: 4) == .moved)
        #expect(desk.posted == [.keyDown(21, .maskAlternate), .keyUp(21, .maskAlternate)])
        #expect(desk.spaces.activeSpace(display: 2) == ids[1])
        #expect(desk.space(of: w) == ids[1])
    }

    @Test func oversizedWindowIsShrunkToTheOtherDisplay() {
        let (desk, _, w, mover) = setup(frame: rect(1500, 0, 2000, 1200))
        #expect(mover.move(w, toSpace: 1) == .moved)
        #expect(desk.frame(of: w) == mainVisible)
    }

    @Test func failedSwitchLeavesTheWindowAlone() {
        let (desk, _, w, mover) = setup(frame: frame)
        desk.nativeSwitchEnabled = false
        #expect(mover.move(w, toSpace: 4) == .timedOut)
        #expect(desk.frame(of: w) == frame)
    }

    @Test func showSwitchesWithoutMovingAnything() {
        let (desk, ids, w, mover) = setup(frame: frame)
        #expect(mover.show(desktop: 4))
        #expect(desk.spaces.activeSpace(display: 2) == ids[1])
        #expect(desk.frame(of: w) == frame)
        #expect(mover.show(desktop: 4)) // already showing: no key
        #expect(desk.posted == [.keyDown(21, .maskAlternate), .keyUp(21, .maskAlternate)])
        #expect(!mover.show(desktop: 5))
        desk.nativeSwitchEnabled = false
        #expect(!mover.show(desktop: 2))
    }

    @Test func missingDesktopReportsTheGlobalCount() {
        let (_, _, w, mover) = setup(frame: frame)
        #expect(mover.move(w, toSpace: 5) == .noSuchSpace(requested: 5, available: 4))
    }
}

@Suite struct DockCarryTests {
    let frame = rect(100, 100, 800, 600)

    func setup() -> (FakeDesktop, WindowRef, SpaceMover) {
        let desk = makeDesk(spaces: 3)
        let w = desk.addWindow(pid: 100, id: 1, frame: frame)
        desk.focus(w)
        desk.poster.setCursor(CGPoint(x: 1000, y: 800))
        let mover = SpaceMover(ax: desk.ax, spaces: desk.spaces, displays: desk.displays, poster: desk.poster,
                               clock: desk.clock, carrier: desk.carrier)
        return (desk, w, mover)
    }

    func usesMouse(_ desk: FakeDesktop) -> Bool {
        desk.posted.contains { if case .keyDown = $0 { return false }; if case .keyUp = $0 { return false }; return true }
    }

    @Test func movesWithoutTouchingTheMouse() {
        let (desk, w, mover) = setup()
        #expect(mover.move(w, toSpace: 2) == .moved)
        #expect(desk.space(of: w) == desk.spaces.userSpace(index: 2, display: 1)?.id)
        #expect(desk.posted == [.keyDown(19, .maskAlternate), .keyUp(19, .maskAlternate)])
        #expect(desk.carrierCalls == ["end 0", "begin 1", "end 1"])
        #expect(desk.cursorPosition == CGPoint(x: 1000, y: 800))
    }

    @Test func ignoringDockFallsBackToTheDragUntilRelaunch() {
        let (desk, w, mover) = setup()
        desk.dockIgnoresCarry = true
        #expect(mover.move(w, toSpace: 2) == .moved)
        #expect(desk.space(of: w) == desk.spaces.userSpace(index: 2, display: 1)?.id)
        let keys = desk.posted.compactMap { e -> CGKeyCode? in if case .keyDown(let k, _) = e { return k }; return nil }
        #expect(keys == [19, 18, 19]) // carry, back, drag
        #expect(usesMouse(desk))
        desk.clock.advance(by: 1)
        #expect(mover.move(w, toSpace: 1) == .moved)
        #expect(desk.carrierCalls == ["end 0", "begin 1", "end 1"])
    }

    @Test func timeoutReleasesTheCarrierAndDoesNotRetry() {
        let (desk, w, mover) = setup()
        desk.nativeSwitchEnabled = false
        #expect(mover.move(w, toSpace: 2) == .timedOut)
        #expect(desk.carrierCalls == ["end 0", "begin 1", "end 1"])
        #expect(desk.posted == [.keyDown(19, .maskAlternate), .keyUp(19, .maskAlternate)])
    }

    @Test func windowWithoutATitlebarMoves() {
        let (desk, w, mover) = setup()
        desk.updateQuirks(w) { $0.titlebarRegions = [FakeTitlebarRegion(from: 0, to: 1, role: "AXRadioButton")] }
        #expect(mover.move(w, toSpace: 2) == .moved)
        #expect(desk.space(of: w) == desk.spaces.userSpace(index: 2, display: 1)?.id)
    }

    @Test func missingCarrierUsesTheDrag() {
        let (desk, w, mover) = setup()
        desk.carrierAvailable = false
        #expect(mover.move(w, toSpace: 2) == .moved)
        #expect(desk.carrierCalls.isEmpty)
        #expect(usesMouse(desk))
    }
}

@Suite struct FakeDesktopTests {
    @Test func tabsShareFrameWhenOneMoves() throws {
        let desk = makeDesk()
        let tabs = desk.addTabs(pid: 100, ids: [1, 2], frame: rect(0, 25, 500, 500))
        try desk.ax.setPosition(CGPoint(x: 50, y: 60), of: tabs[0])
        #expect(desk.frame(of: tabs[1])?.origin == CGPoint(x: 50, y: 60))
        #expect(desk.isOnscreen(tabs[0]) && !desk.isOnscreen(tabs[1]))
    }

    @Test func hungAppCallsBlockForMessagingTimeout() {
        let desk = makeDesk()
        let w = desk.addWindow(pid: 100, id: 1, frame: rect(0, 25, 500, 500))
        desk.setHung(pid: 100, true, duration: 30)
        desk.ax.setMessagingTimeout(pid: 100, seconds: 0.05)
        let start = Date()
        #expect(throws: AXBackendError.cannotComplete) { try desk.ax.frame(of: w) }
        let t = Date().timeIntervalSince(start)
        #expect(t >= 0.04 && t < 0.5)
    }

    @Test func minimizeViaAXAndFocus() throws {
        let desk = makeDesk()
        let a = desk.addWindow(pid: 100, id: 1, frame: rect(0, 25, 500, 500))
        let b = desk.addWindow(pid: 100, id: 2, frame: rect(0, 25, 500, 500))
        try desk.ax.setBool(.focused, true, of: a)
        #expect(try desk.ax.focusedApplication() == 100)
        #expect(try desk.ax.focusedWindow(pid: 100) == a)
        #expect(try desk.ax.bool(.main, of: a))
        try desk.ax.setBool(.minimized, true, of: b)
        #expect(try desk.ax.bool(.minimized, of: b))
        #expect(desk.spaces.spaces(of: 2).isEmpty) // minimized: no Space info
        #expect(desk.spaces.spaces(of: 1) == [desk.spaces.activeSpace(display: 1)])
    }

    @Test func raiseSetsMainAndFocused() throws {
        let desk = makeDesk()
        _ = desk.addWindow(pid: 100, id: 1, frame: rect(0, 25, 500, 500))
        let b = desk.addWindow(pid: 100, id: 2, frame: rect(0, 25, 500, 500))
        try desk.ax.raise(b)
        #expect(try desk.ax.focusedWindow(pid: 100) == b)
        #expect(try desk.ax.bool(.main, of: b))
        #expect(try desk.ax.bool(.focused, of: b))
        #expect(desk.axCalls.contains(.raise(b)))
    }

    @Test func goneAppAndWindowRaiseInvalidElement() {
        let desk = makeDesk()
        let w = desk.addWindow(pid: 100, id: 1, frame: rect(0, 25, 500, 500))
        desk.terminate(pid: 100)
        #expect(throws: AXBackendError.invalidUIElement) { try desk.ax.frame(of: w) }
        #expect(desk.apps.application(pid: 100) == nil)
    }
}
