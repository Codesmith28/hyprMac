import CoreGraphics
import Foundation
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
            case .window(let ref): window = ref; ids = deps.spaces.spaces(of: ref.windowID)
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

    private func focusPicked(_ window: WindowRef, retries: Int = 5) {
        let raised = (try? deps.ax.raise(window)) != nil
        if !raised, retries > 0 { // AX lists the windows of a Desktop a moment after it comes up
            return schedule(after: 0.1) { [weak self] in self?.focusPicked(window, retries: retries - 1) }
        }
        activity += 1
        activate(pid: window.pid)
        if raised {
            focusHistory.settle(on: window, until: deps.clock.now() + 0.5)
            trackedFocusedRef = window
            updateFocusedMirror()
            if let frame = try? deps.ax.frame(of: window) { warpCursor(to: frame) }
        }
        EventLog.shared.emit("focus_switcher", ["window": Int(window.windowID), "raised": raised])
    }

    // MARK: - snapshot (on `queue`)

    /// A window the switcher lists.
    private struct Listed {
        let ref: WindowRef
        let space: SpaceID
        let bounds: CGRect
        let title: String
        let isOnscreen: Bool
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
        let recent = recentWindows(apps: apps, showing: showing)
        // The history decides, not AX: while a switch settles, AX may still name the window it passed.
        let focused = recent.first { $0.ref == focusHistory.refs.first && showing.contains($0.space) }?.ref

        var desktops: [SwitcherSnapshot.Desktop] = []
        for (space, area) in allSpaces(on: displays) {
            let windows = readingOrder(recent.filter { $0.space == space.id }, in: area).map { listed, frame in
                SwitcherSnapshot.Window(ref: listed.ref, app: Self.printable(apps[listed.ref.pid]?.name ?? "Window"),
                                        title: Self.printable(listed.title), frame: frame)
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
    private func recentWindows(apps: [pid_t: AppInfo], showing: Set<SpaceID>) -> [Listed] {
        var silent = Set<pid_t>()
        var found: [Listed] = []
        for w in deps.windowServer.allWindows() where w.layer == 0 && w.alpha > 0 {
            guard let app = apps[w.pid], !app.isHidden, let space = visibleSpace(of: w, showing: showing) else { continue }
            // On a visible Desktop, off screen means a background tab or a closed window.
            guard w.isOnscreen || !showing.contains(space),
                  let title = switcherTitle(of: w, app: app, isShowing: showing.contains(space), silent: &silent) else { continue }
            found.append(Listed(ref: WindowRef(pid: w.pid, windowID: w.id), space: space, bounds: w.bounds,
                                title: title, isOnscreen: w.isOnscreen))
        }
        let rank = Dictionary(uniqueKeysWithValues: focusHistory.refs.enumerated().map { ($1, $0) })
        func order(_ i: Int) -> (Int, Int, Int) { (rank[found[i].ref] ?? .max, found[i].isOnscreen ? 0 : 1, i) }
        let ordered = found.indices.sorted { order($0) < order($1) }.map { found[$0] }
        // Native tabs on a hidden Desktop: windows of one app with one frame. Keep the last used.
        return ordered.enumerated().filter { i, w in
            w.isOnscreen || !ordered[..<i].contains {
                $0.ref.pid == w.ref.pid && $0.space == w.space && $0.bounds.isApproximately(w.bounds, tolerance: 0.5)
            }
        }.map(\.element)
    }

    /// The Space a window is on, the visible one if it is on several. Nil for minimized and closed windows.
    private func visibleSpace(of window: OnscreenWindow, showing: Set<SpaceID>) -> SpaceID? {
        guard deps.spaces.isNativeSpacesAvailable else {
            guard window.isOnscreen, let display = deps.displays.display(for: window.bounds) else { return nil }
            return deps.spaces.activeSpace(display: display.id)
        }
        let ids = deps.spaces.spaces(of: window.id)
        return ids.first(where: showing.contains) ?? ids.first
    }

    /// The window's title, "" when unknown; nil when it doesn't belong in the switcher (dialogs, popovers, minimized…).
    /// `silent` collects apps that don't answer, so each costs one timeout.
    private func switcherTitle(of window: OnscreenWindow, app: AppInfo, isShowing: Bool, silent: inout Set<pid_t>) -> String? {
        let ref = WindowRef(pid: window.pid, windowID: window.id)
        if !silent.contains(ref.pid) {
            do {
                let facts = try deps.ax.facts(of: ref)
                let state = WindowEligibility.evaluate(facts, onscreen: nil, app: app).state
                return Self.canPick(state.map(Self.tileState)) ? facts.title ?? "" : nil
            } catch AXBackendError.cannotComplete {
                silent.insert(ref.pid)
            } catch AXBackendError.invalidUIElement {
                return nil // closed
            } catch {}
        }
        if let state = idByRef[ref].flatMap({ lastStates[$0] }) { return Self.canPick(state) ? "" : nil }
        // shortcut: AX can't describe a window whose Desktop hasn't been shown since launch, so go by size;
        // an app's invisible helper window of that size would be listed too.
        return !isShowing && window.bounds.width >= 100 && window.bounds.height >= 100 ? "" : nil
    }

    private static func canPick(_ state: Engine.TileState?) -> Bool {
        state == .tiled || state == .floating || state == .fullscreen
    }

    /// Tiled windows first, so floating ones are drawn over them; each group left to right, then top to bottom.
    /// Frames are fractions of `area`.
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
        return windows.sorted { order($0) < order($1) }.map { ($0, frame($0)) }
    }

    /// Titles come from other apps: without control and text-direction characters they can't garble the panel.
    static func printable(_ text: String) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.filter {
            let category = $0.properties.generalCategory
            return category != .control && (category != .format || $0 == "\u{200D}") // keeps joined emoji
        }))
    }
}
