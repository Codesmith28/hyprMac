import AppKit

struct Scenario {
    let name: String
    let summary: String
    /// 0: no Space requirement; 1: needs the Spaces API; 2: needs >= 2 user Spaces.
    var spaces = 0
    let body: (Context) throws -> Void
}

enum Outcome {
    case pass
    case fail(String, [String])
    case skip(String)
}

enum Runner {
    static func run(_ scenarios: [Scenario], options: Options, session: Session) -> Int32 {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("hyprmac-e2e-\(getpid())", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        let userSpaces = Spaces.displays().first?.userSpaces.count ?? 0 // where Desktop 1, 2 live

        print("TAP version 13")
        print("1..\(scenarios.count)")
        print("# logs: \(base.path)")
        var passed = 0, failed = 0, skipped = 0
        var stopped = false
        let t0 = Date()

        for (i, s) in scenarios.enumerated() {
            let n = i + 1
            if stopped {
                print("ok \(n) - \(s.name) # SKIP not run: stopped after a failure (use --keep-going)")
                skipped += 1
                continue
            }
            if s.spaces >= 1 && !Spaces.available {
                print("ok \(n) - \(s.name) # SKIP the Spaces API (CGSCopyManagedDisplaySpaces) is unavailable")
                skipped += 1
                continue
            }
            if s.spaces >= 2 && userSpaces < 2 {
                print("ok \(n) - \(s.name) # SKIP needs >= 2 user Spaces, found \(userSpaces)")
                skipped += 1
                continue
            }
            let dir = base.appendingPathComponent(s.name, isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let ctx = Context(name: s.name, options: options, session: session, workDir: dir)
            // New windows split the tile under the cursor; the oracle expects it on none: park it in the menu bar.
            let cursor = Keys.cursor, usable = Screens.screen(containing: nil).visible
            CGWarpMouseCursorPosition(CGPoint(x: usable.midX, y: usable.minY - 3))
            defer { CGWarpMouseCursorPosition(cursor) }
            let start = Date()
            var outcome: Outcome
            do {
                try s.body(ctx)
                outcome = .pass
            } catch let e as PreflightAbort {
                ctx.cleanup()
                print("not ok \(n) - \(s.name)")
                print("Bail out! preflight: \(e.description)")
                print("#   logs: \(dir.path)")
                return 2
            } catch let e as SkipScenario {
                outcome = .skip(e.reason)
            } catch let e as HarnessError {
                outcome = .fail(e.description, e.details)
            } catch {
                outcome = .fail("\(error)", [])
            }
            ctx.cleanup()
            let secs = String(format: "%.1fs", Date().timeIntervalSince(start))
            switch outcome {
            case .pass:
                passed += 1
                print("ok \(n) - \(s.name) (\(secs))")
            case .skip(let why):
                skipped += 1
                print("ok \(n) - \(s.name) # SKIP \(why)")
            case .fail(let msg, let details):
                failed += 1
                print("not ok \(n) - \(s.name) (\(secs))")
                print("#   \(msg)")
                details.forEach { print("#     \($0)") }
                print("#   logs: \(dir.path)")
                if !options.keepGoing { stopped = true }
            }
            ctx.notes.forEach { print("#   \($0)") }
            fflush(stdout)
        }
        print(String(format: "# summary: %d passed, %d failed, %d skipped of %d (%.1fs)",
                     passed, failed, skipped, scenarios.count, Date().timeIntervalSince(t0)))
        return failed == 0 ? 0 : 1
    }
}
