import CoreGraphics
import Foundation
import HyprPlatform
import Testing
@testable import HyprKit

private func lua(_ body: String) -> String { "config = { \(body) }\n" }

private func stateFile() -> URL {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("hyprmac-fixes-\(UUID().uuidString)")
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir.appendingPathComponent("state.json")
}

/// Reorders a FakeDesktop's Spaces by rebuilding the list with the same ids.
private final class RebuildingReorderer: DesktopReordering {
    let desk: FakeDesktop
    var isAvailable: Bool { true }
    init(_ desk: FakeDesktop) { self.desk = desk }
    func move(space: SpaceID, display: DisplayID, to position: Int) -> Bool {
        var ids = desk.spaces.spaces(display: display).map(\.id)
        ids.removeAll { $0 == space }
        ids.insert(space, at: position)
        for id in ids { desk.removeSpace(id) }
        for id in ids { desk.addSpace(display: display, id: id) }
        return true
    }
}

@Suite struct SavedStateTests {
    @Test func closingDialogsAndAutomaticFloatsSaveNothing() {
        let store = AppStateStore(path: stateFile())
        let h = Harness(appStateStore: store); h.start()
        let tiled = h.open(1)
        let dialog = h.open(2, resizable: false)
        let small = h.open(3, frame: rect(500, 500, 300, 200))
        h.send(.userDragBegan(.zero))
        h.desk.setFrame(small, rect(600, 400, 300, 200))
        h.send(.window(.moved, pid: 100, window: small))
        h.send(.userDragEnded(.zero))
        h.desk.focus(small); h.settle()
        h.hotkeys.pressCenterWindow(); h.settle()
        for w in [tiled, dialog, small] { h.desk.closeWindow(w); h.settle() }
        #expect(store.states.isEmpty)
    }

    @Test func oldWindowEntriesAreDroppedOnceAndSettingsKept() throws {
        let url = stateFile()
        let setting = "dev.codesmith28.hyprmac.setting.paused"
        let old: [String: SavedAppState] = [setting: SavedAppState(state: .tiled),
                                            "com.example.editor": SavedAppState(state: .floating)]
        try JSONEncoder().encode(old).write(to: url)
        let store = AppStateStore(path: url)
        #expect(Array(store.states.keys) == [setting])
        store.save(bundleID: "com.example.editor", state: .floating)
        #expect(AppStateStore(path: url).states.count == 2) // marked: nothing is dropped again
        store.forgetWindowStates()
        #expect(Array(AppStateStore(path: url).states.keys) == [setting])
    }

    @Test func undecodableStateFileIsSetAside() throws {
        let url = stateFile()
        try "not json {".write(to: url, atomically: true, encoding: .utf8)
        #expect(AppStateStore(path: url).states.isEmpty)
        #expect(try String(contentsOf: url.appendingPathExtension("bad"), encoding: .utf8) == "not json {")
    }
}

@Suite struct PauseAndZoomTests {
    @Test func dragsWhilePausedMoveNothingAndCountNoFights() {
        let h = Harness(); h.start()
        let a = h.open(1), b = h.open(2)
        h.c.setPaused(true, reason: nil); h.settle()
        let dropped = rect(800, 37, 704, 851), resized = rect(12, 37, 904, 851)
        for frame in [dropped, resized] {
            h.send(.userDragBegan(.zero))
            h.desk.setFrame(a, frame)
            h.send(.window(.moved, pid: 100, window: a))
            h.send(.userDragEnded(.zero))
            #expect(h.frame(a) == frame && h.frame(b) == rightHalf)
        }
        h.desk.clock.advance(by: 2)
        for i in 0..<3 {
            h.desk.setFrame(a, rect(CGFloat(100 + 50 * i), 100, 704, 851))
            h.send(.window(.moved, pid: 100, window: a))
        }
        #expect(h.c.testFightCount(h.id(a)!) == 0)
    }

    @Test func draggingTheZoomedWindowSnapsBackAndKeepsTheSplits() {
        let h = Harness(); h.start()
        let a = h.open(1), b = h.open(2)
        h.desk.focus(a); h.settle()
        h.hotkeys.pressAction(.toggleZoom); h.settle()
        for frame in [rect(12, 37, 1416, 600), rect(300, 200, 1416, 851)] {
            h.send(.userDragBegan(.zero))
            h.desk.setFrame(a, frame)
            h.send(.window(.resized, pid: 100, window: a))
            h.send(.userDragEnded(.zero))
            #expect(h.frame(a) == root)
        }
        h.hotkeys.pressAction(.toggleZoom); h.settle()
        #expect(h.frame(a) == leftHalf && h.frame(b) == rightHalf)
    }
}

@Suite struct FightRuleTests {
    /// Three self-made frame changes of `w`, each distinct.
    private func selfResize(_ h: Harness, _ w: Ref) {
        for i in 0..<3 {
            h.desk.setFrame(w, rect(724, 37, CGFloat(400 + 60 * i), 700))
            h.send(.window(.resized, pid: 100, window: w))
        }
    }

    @Test func aWindowSlightlyShortOfItsTileIsNotAFightAndDoesNotLoop() {
        let h = Harness(); h.start()
        h.open(1); let b = h.open(2)
        let plans = h.c.testPlanCount()
        let short = rect(724, 37, 696, 840)
        for _ in 0..<3 {
            h.desk.setFrame(b, short)
            h.send(.window(.resized, pid: 100, window: b))
            h.c.geometryExecutor(h.c.executor, didReport: .mismatch(b, target: rightHalf, actual: short))
            h.settle()
        }
        #expect(h.c.testFightCount(h.id(b)!) == 0)
        #expect(h.c.testPlanCount() == plans)
    }

    @Test func nothingDuringAThrowCounts() {
        let h = Harness(); h.start()
        h.open(1); let b = h.open(2)
        h.c.queue.sync { h.c.throwInFlight = true }
        for i in 0..<3 {
            h.desk.setFrame(b, rect(724, 37, CGFloat(400 + 60 * i), 700))
            h.c.queue.sync { h.c.handle(.window(.resized, pid: 100, window: b)) }
        }
        #expect(h.c.testFightCount(h.id(b)!) == 0)
        h.c.queue.sync { h.c.throwInFlight = false }
    }

    @Test func leavingFullscreenIsNotAFightButLaterFightsCount() {
        let h = Harness(); h.start()
        h.open(1); let b = h.open(2)
        h.desk.setFullscreen(b, true); h.settle()
        h.desk.setFullscreen(b, false); h.settle()
        selfResize(h, b)
        #expect(h.c.testUncooperative().isEmpty)
        h.desk.clock.advance(by: 2)
        selfResize(h, b)
        #expect(h.c.testUncooperative() == [h.id(b)!])
    }
}

@Suite struct CrossDisplayTests {
    private func twoDisplays(_ frame: CGRect) -> (Harness, SpaceID) {
        let h = Harness()
        let ids = h.desk.addDisplay(2, frame: frame, visibleFrame: frame)
        h.start()
        return (h, ids[0])
    }

    @Test(arguments: [(rect(1440, 0, 1440, 900), Direction.right), (rect(0, 900, 1440, 900), Direction.down)])
    func focusCrossesToTheNearestTileAndBack(frame: CGRect, out: Direction) {
        let back: Direction = out == .right ? .left : .up
        let (h, other) = twoDisplays(frame)
        let a = h.open(1)
        let c = h.open(2, frame: rect(frame.minX + 100, frame.minY + 100, 600, 500), space: other)
        h.desk.focus(a); h.settle()
        h.hotkeys.pressFocus(out); h.settle()
        #expect((try? h.desk.ax.bool(.focused, of: c)) == true)
        h.hotkeys.pressFocus(back); h.settle()
        #expect((try? h.desk.ax.bool(.focused, of: a)) == true)
        h.hotkeys.pressFocus(back); h.settle() // no display further that way
        #expect((try? h.desk.ax.bool(.focused, of: a)) == true)
    }

    @Test(arguments: [(rect(1440, 0, 1440, 900), Direction.right), (rect(0, 900, 1440, 900), Direction.down)])
    func moveCrossesIntoTheOtherTree(frame: CGRect, out: Direction) {
        let (h, other) = twoDisplays(frame)
        let a = h.open(1)
        h.open(2, frame: rect(frame.minX + 100, frame.minY + 100, 600, 500), space: other)
        h.desk.focus(a); h.settle()
        h.hotkeys.pressMove(out); h.settle()
        #expect(h.tiled(h.s1) == 0 && h.tiled(other) == 2)
        #expect(frame.contains(h.frame(a)!))
    }

    @Test func oneReconcileScansEachAppOnce() {
        let (h, _) = twoDisplays(rect(1440, 0, 1440, 900))
        h.open(1)
        h.desk.clearAXCalls()
        h.c.queue.sync { h.c.reconcileNow() }
        #expect(h.desk.axCalls.filter { $0 == .windows(100) }.count == 1)
    }

    @Test func desktopNumbersRunAcrossDisplays() {
        let h = Harness()
        h.desk.addDisplay(2, frame: rect(1440, 0, 1440, 900), userSpaces: 2)
        h.start()
        h.spaceKeys.key(22, flags: .maskAlternate) // ⌥6 of 5
        h.spaceKeys.key(23, flags: .maskAlternate) // ⌥5 exists, on the second display
        h.settle()
        #expect(h.recorder.notices == [.missingSpace(requested: 6, count: 5), .spaceSwitched(toSpace: 5)])
    }

    @Test func pinRuleAcceptsADesktopOfAnotherDisplay() {
        let h = Harness(config: lua("rules = { desktop = { ['com.example.editor'] = 4 } }"))
        let other = h.desk.addDisplay(2, frame: rect(1440, 0, 1440, 900))[0]
        h.start()
        h.desk.clock.advance(by: 2)
        let a = h.open(1)
        #expect(h.desk.space(of: a) == other)
    }

    @Test func aWindowTheEngineDroppedIsNoLongerACandidate() {
        let h = Harness(); h.start()
        let a = h.open(1), b = h.open(2)
        h.desk.moveWindow(b, toSpace: h.s2)
        h.reconcile()
        h.desk.focus(a); h.settle()
        h.hotkeys.pressFocus(.right); h.settle()
        #expect(h.desk.spaces.activeSpace(display: 1) == h.s1)
        #expect((try? h.desk.ax.bool(.focused, of: a)) == true)
    }
}

@Suite struct MoveDesktopTests {
    @Test func pressingFourOnDesktopTwoKeepsTheLayout() {
        let h = Harness(spaces: 5, reorderer: { RebuildingReorderer($0) }); h.start()
        h.desk.setActiveSpace(h.s2, display: 1); h.settle()
        let a = h.open(1), b = h.open(2)
        h.desk.focus(b); h.settle()
        h.hotkeys.pressAction(.rotateSplit); h.settle()
        let before = [h.frame(a), h.frame(b)]
        h.hotkeys.pressMoveDesktop(4); h.settle()
        let ids = h.spaceIDs
        #expect(h.desk.spaces.spaces(display: 1).map(\.id) == [ids[0], ids[2], ids[3], ids[1], ids[4]])
        #expect(h.recorder.notices == [.desktopMoved(from: 2, to: 4)])
        #expect([h.frame(a), h.frame(b)] == before)
    }

    @Test func withoutAReordererTheFailureIsReported() {
        let h = Harness(); h.start()
        h.open(1)
        h.hotkeys.pressMoveDesktop(2); h.settle()
        #expect(h.recorder.notices.contains { if case .desktopMoveFailed(2, _) = $0 { return true }; return false })
    }

    @Test func moveDesktopModifiersComeFromTheExtras() throws {
        let json = #"{"keys":{"throw":"alt+shift","toggle_float":"alt+shift+f","switch":"alt","move_desktop":"ctrl+cmd"},"rules":{"ignore":[],"float":[]}}"#
        #expect(try #require(Config.parseExtras(json: json)).keys.moveDesktopModifiers == [.control, .command])
        let unbound = json.replacingOccurrences(of: #","move_desktop":"ctrl+cmd""#, with: "")
        #expect(try #require(Config.parseExtras(json: unbound)).keys.moveDesktopModifiers.isEmpty)
    }
}

@Suite struct KitStatusTests {
    @Test func focusedWindowSaysWhyItFloats() {
        let h = Harness(config: lua("rules = { float_title = { '^About' } }")); h.start()
        h.open(1)
        #expect(h.c.focusedWindow == FocusedWindowStatus(app: "com.example.editor", floating: nil))
        h.hotkeys.pressToggleFloat(); h.settle()
        #expect(h.c.focusedWindow?.floating == .user)
        h.open(2, resizable: false)
        #expect(h.c.focusedWindow?.floating == .notTileable)
        h.open(3, frame: rect(500, 500, 300, 200))
        #expect(h.c.focusedWindow?.floating == .user) // the app's remembered choice wins over its size
        h.desk.addApp(pid: 200, bundleID: "com.example.other")
        h.open(4, pid: 200, frame: rect(500, 500, 300, 200))
        #expect(h.c.focusedWindow?.floating == .small)
    }

    @Test func pauseReasonPrefersTheUser() {
        let h = Harness(); h.start()
        #expect(h.c.pauseReason == nil)
        h.system.isStageManagerEnabled = true
        h.send(.activeSpaceChanged)
        #expect(h.c.pauseReason == .stageManager)
        let changes = h.recorder.stateChanges
        h.c.setPaused(true, reason: nil); h.settle()
        #expect(h.c.pauseReason == .user && h.recorder.stateChanges > changes)
    }

    @Test func aPressDuringAPinRunsAfterIt() {
        let h = Harness(config: lua("rules = { desktop = { ['com.example.editor'] = 2 } }")); h.start()
        h.desk.clock.advance(by: 2)
        var pressed = false
        h.desk.poster.onPost = { [weak c = h.c] e in
            if case .keyDown = e, !pressed { pressed = true; c?.throwFocusedWindow(toSpace: 3) }
        }
        // Not `open`: settling with the clock stopped would use up the queued throw's retries.
        let a = h.desk.addWindow(pid: 100, id: 1, frame: rect(200, 200, 400, 300))
        h.desk.focus(a)
        for _ in 0..<100 where h.desk.space(of: a) != h.s3 {
            if !h.recorder.notices.isEmpty { h.desk.clock.advance(by: 1) } // the pin is done
            Thread.sleep(forTimeInterval: 0.05)
        }
        h.settle()
        #expect(h.desk.space(of: a) == h.s3)
    }

    @Test func stopWaitsForTheMover() {
        let h = Harness(); h.start()
        let done = DispatchSemaphore(value: 0)
        h.c.moverQueue.async { Thread.sleep(forTimeInterval: 0.3); done.signal() }
        h.c.stop()
        #expect(done.wait(timeout: .now()) == .success)
    }

    @Test func unregisteredShortcutsAreReported() {
        let h = Harness()
        h.hotkeys.failedShortcuts = ["focus_left ⌥⇧H"]
        h.start()
        #expect(h.recorder.notices == [.hotkeysUnavailable("focus_left ⌥⇧H")])
    }

    @Test func goneAppsAndWindowsAreForgotten() {
        let h = Harness(); h.start()
        h.open(1); let b = h.open(2)
        h.desk.setFullscreenTransition(b, true)
        h.c.queue.sync { h.c.reconcileNow() } // no settle: it looks again until the clock passes the grace
        h.desk.clock.advance(by: 3)
        h.reconcile()
        #expect(h.c.testTrackedStateCount().ids == 1)
        h.desk.terminate(pid: 100); h.settle()
        #expect(h.desk.forgottenPids == [100])
    }

    @Test func retileAllForgetsLearnedMinimumSizes() {
        let h = Harness(); h.start()
        let a = h.open(1)
        var q = FakeWindowQuirks(); q.minSize = CGSize(width: 900, height: 0)
        let b = h.open(2, quirks: q)
        #expect(h.frame(b)?.width == 900)
        h.desk.updateQuirks(b) { $0.minSize = nil }
        h.c.retileAll(); h.settle()
        #expect(h.frame(a) == leftHalf && h.frame(b) == rightHalf)
    }

    @Test func versionAndDoctorFlagsParse() {
        let o = AppOptions(arguments: ["hyprMac", "--version", "--doctor"])
        #expect(o.showVersion && o.doctor)
        #expect(!AppOptions(arguments: ["hyprMac"]).showVersion && !AppOptions(arguments: ["hyprMac"]).doctor)
    }
}
