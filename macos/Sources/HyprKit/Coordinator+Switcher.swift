import AppKit
import HyprPlatform

/// The window switcher (⌥Tab): lists the windows of every Desktop and focuses the picked one.
/// It moves no windows, so it works while tiling is paused and includes apps in `rules.ignore`.
extension Coordinator {

    public func takeSwitcherSnapshot(_ done: @escaping (SwitcherSnapshot?) -> Void) {
        queue.async { [self] in
            if running, throwInFlight { // e.g. ⌥Tab again while the last one still switches Desktops: wait for it
                return schedule(after: 0.05) { [weak self] in self?.takeSwitcherSnapshot(done) }
            }
            let snapshot = running ? switcherSnapshot() : nil
            deps.onMain { done(snapshot) }
        }
    }

    public func focus(_ selection: SwitcherSelection) {
        queue.async { [self] in
            guard running, !throwInFlight else { return }
            activity += 1
            let window: WindowRef?
            let ids: [SpaceID]
            switch selection {
            case .window(let ref): window = ref; ids = homeSpaces(of: ref)
            case .desktop(let id): window = nil; ids = [id]
            }
            if let window { focusHistory.settle(on: window, until: deps.clock.now() + 3) } // the switch takes up to ~1.5 s

            let displays = deps.displays.displays().map(\.id)
            let showing = ids.contains { id in displays.contains { deps.spaces.activeSpace(display: $0) == id } }
            // No "Switch to Desktop N" shortcut for a fullscreen Space or past 9: activating the app switches there.
            guard !showing, let n = ids.compactMap({ deps.spaces.space(id: $0, displays: displays)?.index }).first, n <= 9 else {
                if let window { focusPicked(window) }
                return
            }
            throwInFlight = true // throws and layout passes wait until the Desktop is showing
            moverQueue.async { [self] in
                let shown = mover.show(desktop: n)
                queue.async { [self] in
                    activity += 1
                    throwInFlight = false
                    if !shown { logger.error("window switcher: macOS didn't switch to Desktop \(n)") }
                    if let window { focusPicked(window) }
                    scheduleReconcile(after: tuning.debounce)
                    drainPendingThrow()
                }
            }
        }
    }

    /// Raises and activates `window`: the switcher's pick, or one just `thrown` (the cursor then stays put).
    func focusPicked(_ window: WindowRef, thrown: Bool = false, retries: Int = 5) {
        if deps.apps.application(pid: window.pid)?.isHidden == true {
            NSRunningApplication(processIdentifier: window.pid)?.unhide()
        }
        if (try? deps.ax.bool(.minimized, of: window)) == true { try? deps.ax.setBool(.minimized, false, of: window) }
        let raised = (try? deps.ax.raise(window)) != nil
        if !raised, retries > 0 { // AX lists the windows of a Desktop a moment after it comes up
            return schedule(after: 0.1) { [weak self] in self?.focusPicked(window, thrown: thrown, retries: retries - 1) }
        }
        activity += 1
        activate(pid: window.pid)
        if raised {
            focusHistory.settle(on: window, until: deps.clock.now() + 0.5)
            trackedFocusedRef = window
            updateFocusedMirror()
            if !thrown, let frame = try? deps.ax.frame(of: window) { warpCursor(to: frame) }
        }
        EventLog.shared.emit(thrown ? "focus_throw" : "focus_switcher", ["window": Int(window.windowID), "raised": raised])
    }

    // MARK: - snapshot (on `queue`)

    /// A window the switcher lists.
    private struct Listed {
        let ref: WindowRef
        let space: SpaceID
        let bounds: CGRect
        let title: String
        let stowed: SwitcherSnapshot.Stowed?
        let isOnscreen: Bool
    }

    /// What Accessibility said while taking one snapshot.
    private struct Answers {
        /// Apps that don't answer, so each costs one timeout.
        var silent = Set<pid_t>()
        var windows: [pid_t: Set<WindowRef>] = [:]
    }

    /// Internal for tests.
    func switcherSnapshot() -> SwitcherSnapshot? {
        dispatchPrecondition(condition: .onQueue(queue))
        guard let display = currentDisplay() else { return nil }
        _ = resolveFocusedWindow() // brings the focus history up to date
        let displays = deps.displays.displays()
        let showing = Set(displays.map { deps.spaces.activeSpace(display: $0.id) })
        let apps = Dictionary(deps.apps.runningApplications().filter { $0.activationPolicy == .regular }.map { ($0.pid, $0) },
                              uniquingKeysWith: { first, _ in first })
        let spaces = allSpaces(on: displays)
        let recent = recentWindows(apps: apps, known: Set(spaces.map(\.space.id)), showing: showing)
        // The history decides, not AX: while a switch settles, AX may still name the window it passed.
        let focused = recent.first { $0.ref == focusHistory.refs.first && $0.stowed == nil && showing.contains($0.space) }?.ref

        var desktops: [SwitcherSnapshot.Desktop] = []
        for (space, area) in spaces {
            let windows = readingOrder(recent.filter { $0.space == space.id }, in: area).map { listed, frame in
                SwitcherSnapshot.Window(ref: listed.ref, app: Self.printable(apps[listed.ref.pid]?.name ?? "Window"),
                                        title: Self.printable(listed.title), frame: frame, stowed: listed.stowed)
            }
            desktops.append(SwitcherSnapshot.Desktop(id: space.id, number: space.index,
                                                     aspect: area.height > 0 ? area.width / area.height : 1.6, windows: windows))
        }
        return SwitcherSnapshot(display: display, desktops: desktops, recent: recent.map(\.ref),
                                currentDesktop: deps.spaces.activeSpace(display: display),
                                focused: focused)
    }

    /// Every Space once, in Mission Control order, with its display's usable area.
    private func allSpaces(on displays: [DisplayInfo]) -> [(space: SpaceInfo, area: CGRect)] {
        func firstDesktop(_ display: DisplayInfo) -> Int {
            deps.spaces.spaces(display: display.id).compactMap(\.index).first ?? .max
        }
        var seen = Set<SpaceID>() // with "separate Spaces" off, every display lists the same ones
        var out: [(space: SpaceInfo, area: CGRect)] = []
        for display in displays.sorted(by: { firstDesktop($0) < firstDesktop($1) }) {
            for space in deps.spaces.spaces(display: display.id) where seen.insert(space.id).inserted {
                out.append((space, display.visibleFrame))
            }
        }
        return out
    }

    /// Every window that can be picked, most recently focused first; the never focused ones follow, front to back.
    /// Stowed windows come last, so a quick ⌥Tab doesn't bring back the window just put away.
    private func recentWindows(apps: [pid_t: AppInfo], known: Set<SpaceID>, showing: Set<SpaceID>) -> [Listed] {
        var answers = Answers()
        var found: [Listed] = []
        for w in deps.windowServer.allWindows() where w.layer == 0 && w.alpha > 0 {
            guard let app = apps[w.pid] else { continue }
            let ref = WindowRef(pid: w.pid, windowID: w.id)
            let current = currentSpace(of: w, known: known, showing: showing)
            let isElsewhere = current.map { !showing.contains($0) } ?? false
            let lastScan = isElsewhere ? current.flatMap { scannedAt[$0]?[w.pid] } : nil
            // Its Desktop was showing after it was last listed: closed or put away, though it may still answer.
            if let lastScan, lastScan > listedAt[ref] ?? 0 { continue }
            // Accessibility never had the chance to name it: scans skip ignored apps and Desktops not shown yet.
            let isUnseen = isElsewhere && lastScan == nil
            // Off screen here, or without a Space: stowed, or a background tab, a helper or closed. AX lists the first.
            if !w.isOnscreen, !isElsewhere, !isListed(ref, &answers) { continue }
            guard let (title, stowed) = describe(w, app: app, isUnseen: isUnseen, &answers),
                  stowed != nil || isElsewhere || (w.isOnscreen && current != nil),
                  let space = current ?? homeSpaces(of: ref).first(where: known.contains) ?? spaceShowing(at: w.bounds)
            else { continue }
            found.append(Listed(ref: ref, space: space, bounds: w.bounds, title: title, stowed: stowed, isOnscreen: w.isOnscreen))
            if isElsewhere { // tells a closed window that is still listed from an open one
                let facts = "\(app.name ?? "?") \(w.id) on Space \(space), \(w.bounds), \(stowed?.rawValue ?? "open"), "
                    + "last listed in scan \(listedAt[ref] ?? 0), its Desktop last scanned in \(lastScan ?? 0)"
                logger.info("switcher lists \(facts, privacy: .public)")
            }
        }
        let rank = Dictionary(uniqueKeysWithValues: focusHistory.refs.enumerated().map { ($1, $0) })
        func order(_ i: Int) -> (Int, Int, Int, Int) {
            (found[i].stowed == nil ? 0 : 1, rank[found[i].ref] ?? .max, found[i].isOnscreen ? 0 : 1, i)
        }
        let ordered = found.indices.sorted { order($0) < order($1) }.map { found[$0] }
        // Native tabs that aren't on screen: windows of one app with one frame. Keep the last used.
        return ordered.enumerated().filter { i, w in
            w.isOnscreen || w.stowed == .minimized || !ordered[..<i].contains {
                $0.ref.pid == w.ref.pid && $0.space == w.space && $0.bounds.isApproximately(w.bounds, tolerance: 0.5)
            }
        }.map(\.element)
    }

    /// After each scan. Accessibility lists only the windows on the Desktops showing, and none that were closed,
    /// even if they still answer (apps that keep running hide theirs) and still have a Space.
    func noteListedWindows(_ snaps: [DiscoverySnapshot]) {
        scanCount += 1
        for ref in discovery.listed.values.joined() { listedAt[ref] = scanCount }
        // Not if the Desktop changed during the scan: the lists may be the next one's.
        for snap in snaps where deps.spaces.activeSpace(display: snap.display) == snap.space {
            for pid in discovery.listed.keys { scannedAt[snap.space, default: [:]][pid] = scanCount }
        }
    }

    /// The Space a window is on, the visible one if it is on several. Nil for minimized and closed windows.
    private func currentSpace(of window: OnscreenWindow, known: Set<SpaceID>, showing: Set<SpaceID>) -> SpaceID? {
        guard deps.spaces.isNativeSpacesAvailable else { return window.isOnscreen ? spaceShowing(at: window.bounds) : nil }
        let ids = deps.spaces.spaces(of: window.id)
        return ids.first(where: showing.contains) ?? ids.first(where: known.contains)
    }

    /// The Spaces a window is on. macOS names none for a minimized window: then the one that keeps its tile.
    private func homeSpaces(of window: WindowRef) -> [SpaceID] {
        let ids = deps.spaces.spaces(of: window.windowID)
        return ids.isEmpty ? idByRef[window].flatMap { engine.space(of: $0) }.map { [$0] } ?? [] : ids
    }

    /// The Desktop showing where `bounds` are: where macOS puts a minimized window back.
    private func spaceShowing(at bounds: CGRect) -> SpaceID? {
        deps.displays.display(for: bounds).map { deps.spaces.activeSpace(display: $0.id) }
    }

    /// Whether AX lists the window; also true when its app doesn't answer. Asks each app once.
    private func isListed(_ window: WindowRef, _ answers: inout Answers) -> Bool {
        if answers.windows[window.pid] == nil, !answers.silent.contains(window.pid) {
            do {
                answers.windows[window.pid] = Set(try deps.ax.windows(pid: window.pid))
            } catch AXBackendError.cannotComplete {
                answers.silent.insert(window.pid)
            } catch {
                answers.windows[window.pid] = []
            }
        }
        return answers.windows[window.pid]?.contains(window) ?? true
    }

    /// The window's title ("" when unknown) and whether it is stowed; nil when it doesn't belong in the switcher
    /// (dialogs, popovers, closed windows…). `isUnseen`: Accessibility can't be expected to know it.
    private func describe(_ window: OnscreenWindow, app: AppInfo, isUnseen: Bool,
                          _ answers: inout Answers) -> (title: String, stowed: SwitcherSnapshot.Stowed?)? {
        let ref = WindowRef(pid: window.pid, windowID: window.id)
        let whenShowing: SwitcherSnapshot.Stowed? = app.isHidden ? .hidden : nil
        if !answers.silent.contains(ref.pid) {
            do {
                let facts = try deps.ax.facts(of: ref)
                guard let state = WindowEligibility.evaluate(facts, onscreen: nil, app: app).state else { return nil }
                return (facts.title ?? "", state == .minimized ? .minimized : whenShowing)
            } catch AXBackendError.cannotComplete {
                answers.silent.insert(ref.pid)
            } catch AXBackendError.invalidUIElement {
                return nil // closed
            } catch AXBackendError.unknownWindow where !isUnseen {
                return nil // closed earlier, or a helper: the window server can keep listing those
            } catch {}
        }
        if let state = idByRef[ref].flatMap({ lastStates[$0] }) { return ("", state == .minimized ? .minimized : whenShowing) }
        // shortcut: AX can't describe a window whose Desktop hasn't been shown since launch, so go by size;
        // an app's invisible helper window of that size would be listed too.
        return isUnseen && window.bounds.width >= 100 && window.bounds.height >= 100 ? ("", whenShowing) : nil
    }

    /// Tiled windows first, so floating ones are drawn over them; each group left to right, then top to bottom.
    /// Stowed ones follow on the shelf. Frames are fractions of `area`.
    private func readingOrder(_ windows: [Listed], in area: CGRect) -> [(Listed, CGRect)] {
        guard area.width > 0, area.height > 0 else { return [] }
        func frame(_ w: Listed) -> CGRect {
            CGRect(x: (w.bounds.minX - area.minX) / area.width, y: (w.bounds.minY - area.minY) / area.height,
                   width: w.bounds.width / area.width, height: w.bounds.height / area.height)
        }
        // Columns are 1/40 of the screen wide, so a few points don't decide.
        func order(_ w: Listed) -> (Int, CGFloat, CGFloat) {
            let isTiled = idByRef[w.ref].flatMap { lastStates[$0] } == .tiled
            return (isTiled ? 0 : 1, (frame(w).minX * 40).rounded(), frame(w).minY)
        }
        let showing = windows.filter { $0.stowed == nil }.sorted { order($0) < order($1) }
        let stowed = windows.filter { $0.stowed != nil }
        return showing.map { ($0, frame($0)) }
            + zip(stowed, SwitcherSnapshot.shelfFrames(stowed.count, showing: showing.count))
    }

    /// Titles come from other apps: without control and text-direction characters they can't garble the panel.
    static func printable(_ text: String) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.filter {
            let category = $0.properties.generalCategory
            return category != .control && (category != .format || $0 == "\u{200D}") // keeps joined emoji
        }))
    }
}
