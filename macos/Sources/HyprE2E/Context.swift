import AppKit

/// Per-scenario state: the hyprMac instance, fixtures, scratch dir and helpers.
final class Context {
    let name: String
    let options: Options
    let session: Session
    let workDir: URL
    let deadline: Date
    var hypr: HyprApp?
    var fixtures: [Fixture] = []
    var notes: [String] = []
    var gaps = Gaps.defaults
    private var screenCache: (frame: CGRect, visible: CGRect)?

    init(name: String, options: Options, session: Session, workDir: URL) {
        self.name = name
        self.options = options
        self.session = session
        self.workDir = workDir
        deadline = Date() + options.timeout
    }

    func checkTime() throws {
        if Date() > deadline { throw HarnessError("scenario exceeded --timeout \(fmt(options.timeout)) s") }
    }

    func remaining(_ want: Double) -> Double { max(0.5, min(want, deadline.timeIntervalSinceNow)) }

    // MARK: processes

    @discardableResult
    func startHypr(_ gaps: Gaps = .defaults, extraConfig: String = "") throws -> HyprApp {
        self.gaps = gaps
        let h = try HyprApp(app: options.app!, workDir: workDir, gaps: gaps, extraConfig: extraConfig)
        hypr = h
        try h.waitStarted(expect: gaps, timeout: remaining(10))
        return h
    }

    var hyprApp: HyprApp {
        get throws {
            guard let h = hypr else { throw HarnessError("internal: hyprMac not started") }
            return h
        }
    }

    var log: EventLog { get throws { try hyprApp.log } }

    /// The first `plan_applied` after `cursor`: hyprMac reacted to the fixture's windows.
    @discardableResult
    func firstPlanApplied(after cursor: Int) throws -> EventLog.Event {
        let log = try self.log
        guard let first = log.waitFor("plan_applied", after: cursor, timeout: 5) else {
            throw HarnessError("hyprMac never logged plan_applied for the fixture", details: log.tail())
        }
        return first
    }

    /// The `plan_applied` events in the 3 s after the first one following `cursor`, and when that window ends.
    func planBurst(after cursor: Int) throws -> (plans: [EventLog.Event], windowEnd: Date) {
        let log = try self.log
        let windowEnd = try firstPlanApplied(after: cursor).at + 3
        while Date() < windowEnd { pump(0.05); log.poll() }
        return (log.since(cursor).filter { $0.name == "plan_applied" && $0.at <= windowEnd }, windowEnd)
    }

    /// Launch a fixture with N windows opened one at a time, wait for ready.
    @discardableResult
    func launchFixture(_ windows: Int, _ extra: [String] = [], label: String = "A",
                       readyTimeout: Double = 15) throws -> Fixture {
        try checkTime()
        let args = ["--windows", "\(windows)", "--stagger", "\(options.stagger)",
                    "--title", "e2e \(name) \(label)"] + extra
        let f = try Fixture(executable: options.fixture!, args: args, label: label,
                            stderrTo: workDir.appendingPathComponent("fixture-\(label).err.log"))
        fixtures.append(f)
        try f.waitReady(timeout: remaining(readyTimeout))
        if screenCache == nil, let r = f.originalFrame(0) {
            screenCache = Screens.screen(containing: CGPoint(x: r.midX, y: r.midY))
        }
        return f
    }

    var screen: (frame: CGRect, visible: CGRect) {
        screenCache ?? Screens.screen(containing: nil)
    }

    func oracle(_ count: Int, _ gaps: Gaps? = nil) -> [[CGRect]] {
        Oracle.variants(count: count, usable: screen.visible, gaps: gaps ?? self.gaps)
    }

    // MARK: expectations

    /// Expect `refs` to be laid out exactly as the oracle's dwindle layout.
    @discardableResult
    func expectOracle(_ refs: [WindowRef], gaps: Gaps? = nil, _ what: String,
                      timeout: Double = 5) throws -> LayoutResult {
        try expect(refs, variants: oracle(refs.count, gaps), what, timeout: timeout)
    }

    @discardableResult
    func expect(_ refs: [WindowRef], variants: [[CGRect]], _ what: String,
                timeout: Double = 5) throws -> LayoutResult {
        try checkTime()
        let r = Layout.wait(refs, variants: variants, timeout: remaining(timeout))
        if !r.ok {
            var details = r.table(title: "\(what) — usable \(fmtRect(screen.visible)), \(gaps), ±\(fmt(Layout.tolerance)) pt")
            if let h = hypr { details += ["event log tail:"] + h.log.tail(6).map { "  " + $0 } }
            throw HarnessError("layout mismatch: \(what)", details: details)
        }
        return r
    }

    /// Wait until `check` reports no problems for frames stable 300 ms.
    @discardableResult
    func expectFrames(_ refs: [WindowRef], _ what: String, timeout: Double = 5,
                      check: ([Measurement]) -> [String]) throws -> [Measurement] {
        let deadline = Date() + remaining(timeout)
        var last: [Measurement] = []
        var since = Date()
        while true {
            let now = Frames.measure(refs)
            if now != last { last = now; since = Date() }
            let problems = check(now)
            if problems.isEmpty && Date().timeIntervalSince(since) >= 0.3 { return now }
            if Date() >= deadline {
                var details = [what] + problems
                for (ref, m) in zip(refs, now) { details.append("\(ref.label) #\(ref.id): \(fmtRect(m.best)) [\(m.source)]") }
                throw HarnessError("\(what): \(problems.first ?? "frames never settled")", details: details)
            }
            pump(0.05)
        }
    }

    func note(_ s: String) { notes.append(s) }

    /// Remember the active Space now; `restore()` returns to it (use with `defer`, so a
    /// failing Space scenario never leaves the user on another Desktop).
    func spaceHome() -> SpaceHome { SpaceHome(context: self) }

    // MARK: cleanup

    func cleanup() {
        let pids = Set(fixtures.map(\.pid))
        for f in fixtures { f.quit() }
        hypr?.stop()
        // Nothing of ours may be left on screen.
        let leftovers = (CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] ?? [])
            .filter { pids.contains(($0[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value ?? -1) }
        if !leftovers.isEmpty { note("warning: \(leftovers.count) fixture window(s) still listed after quit") }
        if let orig = session.originalSpace, let idx = session.originalSpaceIndex,
           Spaces.activeSpace() != orig {
            Spaces.waitSettled()
            if Spaces.activeSpace() != orig {
                note("returned to the original Space \(idx) after the scenario")
                _ = Keys.switchToSpace(idx)
            }
        }
    }
}

/// The Space a scenario started on.
struct SpaceHome {
    let space: UInt64?
    let index: Int?
    unowned let context: Context

    init(context: Context) {
        self.context = context
        space = Spaces.activeSpace()
        index = space.flatMap { Spaces.index(of: $0) }
    }

    func restore() {
        guard let space, let index, Spaces.activeSpace() != space else { return }
        Spaces.waitSettled()
        if Spaces.activeSpace() != space && !Keys.switchToSpace(index) {
            context.note("warning: could not return to Space \(index) after the scenario")
        }
    }
}
