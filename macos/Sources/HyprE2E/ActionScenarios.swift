import AppKit

// Keyboard actions, throws and Desktop moves. Posts synthetic input, so it is only run under
// supervision. Each scenario puts back what it changed with `defer`, so a failure does too.

extension Catalog {
    private static let keyH: CGKeyCode = 4, keyJ: CGKeyCode = 38, keyK: CGKeyCode = 40, keyL: CGKeyCode = 37
    private static let keyC: CGKeyCode = 8, keyR: CGKeyCode = 15, keyY: CGKeyCode = 16, keyU: CGKeyCode = 32
    private static let keyZ: CGKeyCode = 6, keyP: CGKeyCode = 35, keyM: CGKeyCode = 46

    private static let optShift: CGEventFlags = [.maskAlternate, .maskShift]
    private static let optShiftCmd: CGEventFlags = [.maskAlternate, .maskShift, .maskCommand]
    private static let ctrlAlt: CGEventFlags = [.maskControl, .maskAlternate]

    static let focusLeftRight = Scenario(name: "focus-left-right",
                                         summary: "⌥⇧L / ⌥⇧H move focus between two tiles") { ctx in
        let cursor = Keys.cursor
        defer { CGWarpMouseCursorPosition(cursor) } // hyprMac warps it onto the focused window
        try ctx.startHypr()
        let f = try ctx.launchFixture(2)
        let r = try (0..<2).map(f.ref)
        try ctx.expectOracle(r, "2 windows")
        try f.focusAndWait(0)
        for (key, target) in [(keyL, r[1]), (keyH, r[0])] {
            let ev = try ctx.press(key, optShift, expect: "focus_direction")
            guard ev.int("window") == Int(target.id) else {
                throw HarnessError("focus went to the wrong window; expected #\(target.id)", details: [ev.raw])
            }
            try ctx.expectFocus(target)
        }
    }

    static let moveSwap = Scenario(name: "move-swap",
                                   summary: "⌥⇧⌘L swaps the two tiles; ⌥⇧⌘H swaps them back") { ctx in
        try ctx.startHypr()
        let f = try ctx.launchFixture(2)
        let r = try (0..<2).map(f.ref)
        try ctx.expectOracle(r, "2 windows")
        try f.focusAndWait(0)
        try ctx.press(keyL, optShiftCmd, expect: "move_direction")
        try ctx.expect(r, variants: ctx.oracle(2).map { [$0[1], $0[0]] }, "tiles swapped")
        try ctx.press(keyH, optShiftCmd, expect: "move_direction")
        try ctx.expectOracle(r, "tiles swapped back")
    }

    static let centerWindow = Scenario(name: "center-window",
                                       summary: "⌥⇧C floats and centres a tile; ⌥⇧F returns it") { ctx in
        try ctx.startHypr()
        let f = try ctx.launchFixture(3, ["--size", "640x420"])
        let r = try (0..<3).map(f.ref)
        let orig = try f.requireOriginalFrame(1)
        try ctx.expectOracle(r, "3 windows")
        try f.focusAndWait(1)
        let ev = try ctx.press(keyC, optShift, expect: "center_window")
        guard ev.string("state") == "floating" else { throw HarnessError("not floating after ⌥⇧C", details: [ev.raw]) }
        let usable = ctx.screen.visible
        let want = CGRect(x: usable.midX - orig.width / 2, y: usable.midY - orig.height / 2,
                          width: orig.width, height: orig.height)
        try ctx.expect([r[1]], variants: [[want]], "window 1 centred at its original size")
        try ctx.expectOracle([r[0], r[2]], "the other two tile as 2")
        try f.focusAndWait(1)
        try ctx.press(keyF, optShift, expect: "toggle_float")
        try ctx.expectOracle(r, "3 tiles again")
    }

    static let fullscreenHotkey = Scenario(name: "fullscreen-hotkey",
                                           summary: "⌥⇧⌘F enters and leaves fullscreen; the window returns to its tile",
                                           spaces: 1) { ctx in
        try ctx.startHypr()
        let f = try ctx.launchFixture(3)
        let r = try (0..<3).map(f.ref)
        try ctx.expectOracle(r, "3 windows")
        let home = ctx.spaceHome()
        var fullscreen = false
        defer {
            if fullscreen { _ = try? f.command("fullscreen 1"); pump(2) }
            home.restore()
        }
        try f.focusAndWait(1)
        for state in ["entered", "exited"] {
            let c = f.cursor
            try ctx.press(keyF, optShiftCmd, expect: "toggle_fullscreen")
            fullscreen = true
            guard f.waitFor("fullscreen", after: c, timeout: 10, where: { $0["state"] as? String == state }) != nil else {
                throw HarnessError("window 1 never \(state) fullscreen")
            }
            fullscreen = state == "entered"
            Spaces.waitSettled()
        }
        if let space = home.space, !Spaces.waitActive(space, timeout: 5) {
            throw HarnessError("did not return to the original Space after leaving fullscreen")
        }
        try ctx.expectOracle(r, "3 tiles after leaving fullscreen")
    }

    static let rotateSplit = Scenario(name: "rotate-split",
                                      summary: "⌥⇧R stacks two side-by-side tiles; again puts them back") { ctx in
        try ctx.startHypr()
        let f = try ctx.launchFixture(2)
        let r = try (0..<2).map(f.ref)
        try ctx.expectOracle(r, "2 windows")
        let root = ctx.screen.visible.insetBy(dx: ctx.gaps.outer, dy: ctx.gaps.outer)
        let h = (root.height - ctx.gaps.inner) / 2
        let stacked = [CGRect(x: root.minX, y: root.minY, width: root.width, height: h),
                       CGRect(x: root.minX, y: root.minY + h + ctx.gaps.inner, width: root.width, height: h)]
        try f.focusAndWait(0)
        try ctx.press(keyR, optShift, expect: "rotate_split")
        try ctx.expect(r, variants: [stacked], "stacked")
        try ctx.press(keyR, optShift, expect: "rotate_split")
        try ctx.expectOracle(r, "side by side again")
    }

    static let pauseHotkey = Scenario(name: "pause-hotkey",
                                      summary: "toggle_pause by hotkey: a dragged window stays put until resumed") { ctx in
        try ctx.startHypr(extraConfig: "keys = { toggle_pause = \"ctrl+alt+p\" },")
        let log = try ctx.log
        let f = try ctx.launchFixture(2)
        let r = try (0..<2).map(f.ref)
        try ctx.expectOracle(r, "2 windows")
        guard let a = Frames.measure([r[0]])[0].best, let b = Frames.measure([r[1]])[0].best else {
            throw HarnessError("windows not measurable")
        }
        // The pause outlives the run (state.json), so a failure must not leave it on.
        var paused = false
        defer { if paused { Keys.post(keyP, flags: ctrlAlt); pump(1) } }
        let ev = try ctx.press(keyP, ctrlAlt, expect: "paused")
        paused = true
        guard ev.string("reason") == "user" else { throw HarnessError("paused for the wrong reason", details: [ev.raw]) }
        let c = log.cursor
        let start = CGPoint(x: a.midX, y: a.minY + 8)
        let delta = CGPoint(x: b.midX - a.midX, y: 60) // onto the other tile: a running hyprMac would re-tile
        mouseDrag(from: start, to: CGPoint(x: start.x + delta.x, y: start.y + delta.y))
        pump(1.5)
        try ctx.expect(r, variants: [[a.offsetBy(dx: delta.x, dy: delta.y), b]], "windows stay where dropped")
        if log.since(c).contains(where: { $0.name == "plan_applied" }) {
            throw HarnessError("hyprMac wrote a layout while paused", details: log.tail())
        }
        Keys.post(keyP, flags: ctrlAlt) // resuming logs nothing; the retile is the proof
        paused = false
        try ctx.expectOracle(r, "tiled again after resume")
    }

    static let resizeZoom = Scenario(name: "resize-zoom",
                                     summary: "bound resize_right/left move the split; toggle_zoom fills and restores") { ctx in
        try ctx.startHypr(extraConfig: "keys = { resize_right = \"ctrl+alt+y\", resize_left = \"ctrl+alt+u\","
                          + " toggle_zoom = \"ctrl+alt+z\" },")
        let f = try ctx.launchFixture(2)
        let r = try (0..<2).map(f.ref)
        let tiles = try ctx.expectOracle(r, "2 windows").expected
        try f.focusAndWait(0)
        try ctx.press(keyY, ctrlAlt, expect: "resize_step")
        let wider = Oracle.Rounding.allCases.map { // resize_step defaults to 5 %
            Oracle.dwindle(count: 2, usable: ctx.screen.visible, gaps: ctx.gaps, ratio: 0.55, rounding: $0)
        }
        try ctx.expect(r, variants: wider, "split at 55 %")
        try ctx.press(keyU, ctrlAlt, expect: "resize_step")
        try ctx.expectOracle(r, "split back at 50 %")
        let root = ctx.screen.visible.insetBy(dx: ctx.gaps.outer, dy: ctx.gaps.outer)
        try ctx.press(keyZ, ctrlAlt, expect: "toggle_zoom")
        try ctx.expect(r, variants: [[root, tiles[1]]], "window 0 zoomed, window 1 untouched")
        try ctx.press(keyZ, ctrlAlt, expect: "toggle_zoom")
        try ctx.expectOracle(r, "tiles restored")
    }

    static let throwAndBack = Scenario(name: "throw-and-back",
                                       summary: "⌥⇧2 then ⌥⇧1: the window returns to its tile", spaces: 2) { ctx in
        let home = ctx.spaceHome()
        defer { home.restore() }
        let spaces = try ctx.onSpace1()
        try ctx.startHypr()
        let f = try ctx.launchFixture(2)
        let r = try (0..<2).map(f.ref)
        try ctx.expectOracle(r, "2 windows on Desktop 1")
        try f.focusAndWait(1)
        for (n, space) in [(2, spaces[1]), (1, spaces[0])] {
            let ev = try ctx.throwAndWait(n: n) { Keys.option(n, shift: true) }
            guard ev.string("result") == "moved", Spaces.waitActive(space, timeout: 5) else {
                throw HarnessError("throw to Desktop \(n) did not move and follow", details: [ev.raw])
            }
        }
        try ctx.expectOracle(r, "both windows tiled on Desktop 1 again")
    }

    static let throwNoTitlebar = Scenario(name: "throw-no-titlebar",
                                          summary: "a window with nothing to grab is still thrown (Dock carry)",
                                          spaces: 2) { ctx in
        let home = ctx.spaceHome()
        defer { home.restore() }
        let spaces = try ctx.onSpace1()
        try ctx.startHypr()
        let f = try ctx.launchFixture(1, ["--titlebar", "hidden"])
        let w = try f.ref(0)
        let alone = try ctx.expectOracle([w], "window alone on Desktop 1")
        let hits = GrabProbe.hits(window: w.id, frame: alone.actual[0].best ?? .zero)
        ctx.note("titlebar hits: \(hits.map(\.description).joined(separator: ", "))"
                 + " (an (own window) AXWindow hit means the drag fallback would also pass)")
        try f.focusAndWait(0)
        Spaces.waitSettled()
        let cursor = Keys.cursor
        let ev = try ctx.throwAndWait(n: 2) { Keys.option(2, shift: true) }
        guard ev.string("result") == "moved" else {
            throw HarnessError("throw reported \(ev.string("result") ?? "nil"); expected moved", details: [ev.raw])
        }
        guard Spaces.waitActive(spaces[1], timeout: 5) else { throw HarnessError("Desktop 2 never became active") }
        try ctx.expect([w], variants: ctx.oracle(1), "thrown window fills Desktop 2")
        if abs(Keys.cursor.x - cursor.x) > 1 || abs(Keys.cursor.y - cursor.y) > 1 {
            throw HarnessError("cursor moved from \(cursor) to \(Keys.cursor)")
        }
        guard Keys.switchToSpace(1) else { throw HarnessError("⌥1 did not return to Desktop 1") }
    }

    static let moveDesktop = Scenario(name: "move-desktop",
                                      summary: "⌃⌥⇧3 moves Desktop 1 to position 3; ⌃⌥⇧1 moves it back",
                                      spaces: 2) { ctx in
        if ProcessInfo.processInfo.operatingSystemVersion.majorVersion < 27 {
            throw SkipScenario(reason: "moving Desktops needs macOS 27")
        }
        if NSScreen.screens.count > 1 { throw SkipScenario(reason: "written for one display") }
        let original = Spaces.userSpaces
        guard original.count >= 3 else { throw SkipScenario(reason: "needs 3 Desktops, found \(original.count)") }
        let home = ctx.spaceHome()
        defer { home.restore() }
        try ctx.onSpace1()
        try ctx.startHypr()
        let log = try ctx.log
        let f = try ctx.launchFixture(2)
        let r = try (0..<2).map(f.ref)
        try ctx.expectOracle(r, "2 windows on Desktop 1")
        try f.focusAndWait(1)

        func press(_ n: Int) {
            guard let key = Keys.digit[n] else { return }
            Spaces.waitSettled()
            Keys.post(key, flags: [.maskControl, .maskAlternate, .maskShift])
        }
        func order(is want: [UInt64]) -> Bool {
            let deadline = Date() + 5
            while Date() < deadline && Spaces.userSpaces != want { pump(0.05) }
            return Spaces.userSpaces == want
        }
        // Runs while hyprMac is still up: put every displaced Desktop back, leftmost first.
        defer {
            for (i, space) in original.enumerated().prefix(9) where Spaces.userSpaces != original {
                if Spaces.userSpaces.firstIndex(of: space) == i { continue }
                guard let now = Spaces.index(of: space), Keys.switchToSpace(now) else { break }
                press(i + 1)
                pump(1.5)
            }
            if Spaces.userSpaces != original {
                ctx.note("warning: Desktop order not restored; fix it in Mission Control")
            }
        }

        var moved = original
        moved.insert(moved.remove(at: 0), at: 2)
        press(3)
        guard order(is: moved) else {
            throw HarnessError("Desktop order is \(Spaces.userSpaces); expected \(moved)", details: log.tail())
        }
        try ctx.expectOracle(r, "layout survives the move")
        press(1)
        guard order(is: original) else {
            throw HarnessError("Desktop order is \(Spaces.userSpaces); expected \(original)", details: log.tail())
        }
        try ctx.expectOracle(r, "layout survives the move back")
    }

    static let windowSwitcher = Scenario(name: "window-switcher",
                                         summary: "a quick ⌥Tab goes to the previous window, again back") { ctx in
        let cursor = Keys.cursor
        defer { CGWarpMouseCursorPosition(cursor) }
        try ctx.startHypr()
        let f = try ctx.launchFixture(2)
        let r = try (0..<2).map(f.ref)
        try ctx.expectOracle(r, "2 windows")
        try f.focusAndWait(0)
        try f.focusAndWait(1)
        for target in [r[0], r[1]] {
            try ctx.checkTime()
            Keys.optionTab()
            try ctx.expectFocus(target)
            pump(0.3) // let hyprMac record the focus before the next tap
        }
    }

    static let focusAcrossDisplays = Scenario(name: "focus-across-displays",
                                              summary: "⌥⇧H/J/K/L reaches a tile on the neighbouring display") { ctx in
        if NSScreen.screens.count < 2 { throw SkipScenario(reason: "single display") }
        let cursor = Keys.cursor
        defer { CGWarpMouseCursorPosition(cursor) }
        try ctx.startHypr(extraConfig: "keys = { move_display_next = \"ctrl+alt+m\" },")
        let f = try ctx.launchFixture(2)
        let r = try (0..<2).map(f.ref)
        try ctx.expectOracle(r, "2 windows on one display")
        try f.focusAndWait(1)
        try ctx.press(keyM, ctrlAlt, expect: "move_display")
        let m = Layout.settle(r)
        guard let a = m[0].best, let b = m[1].best else { throw HarnessError("windows not measurable") }
        let dx = b.midX - a.midX, dy = b.midY - a.midY
        let there: CGKeyCode, back: CGKeyCode
        if abs(dx) >= abs(dy) {
            (there, back) = dx > 0 ? (keyL, keyH) : (keyH, keyL)
        } else {
            (there, back) = dy > 0 ? (keyJ, keyK) : (keyK, keyJ)
        }
        try f.focusAndWait(0)
        for (key, target) in [(there, r[1]), (back, r[0])] {
            try ctx.press(key, optShift, expect: "focus_direction")
            try ctx.expectFocus(target)
        }
    }
}

extension Context {
    /// Post a shortcut and return the `event` hyprMac logs for it.
    @discardableResult
    func press(_ key: CGKeyCode, _ flags: CGEventFlags, expect event: String) throws -> EventLog.Event {
        try checkTime()
        let log = try self.log
        let c = log.cursor
        Keys.post(key, flags: flags)
        guard let ev = log.waitFor(event, after: c, timeout: remaining(5)) else {
            throw HarnessError("the shortcut produced no \(event) event (hotkey taken or not registered?)",
                               details: log.tail())
        }
        return ev
    }

    func expectFocus(_ w: WindowRef) throws {
        let deadline = Date() + remaining(3)
        while AXFocus.focusedWindowID() != w.id {
            if Date() >= deadline { throw HarnessError("window #\(w.id) never got focus") }
            pump(0.05)
        }
    }
}
