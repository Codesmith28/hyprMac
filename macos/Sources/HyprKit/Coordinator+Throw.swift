import AppKit
import CoreGraphics
import Foundation
import HyprPlatform

/// ⌥⇧N: throw the focused window to Desktop N with the drag trick (see `SpaceMover`), plus the
/// ⌥N observer that warns about missing Desktops and the focused-window lookup the hotkeys share.
extension Coordinator {

    /// ⌥N observed (the native shortcut performs the switch). Warn when Desktop N doesn't exist.
    func spaceKeyPressed(_ n: Int) {
        queue.async { [self] in
            let displays = deps.displays.displays().map(\.id)
            guard let count = deps.spaces.desktopCount(displays: displays) else { return }
            if n > count {
                EventLog.shared.emit("missing_space", ["n": n, "count": count])
                notify(.missingSpace(requested: n, count: count))
            } else if let target = deps.spaces.desktop(n, displays: displays),
                      target.id != deps.spaces.activeSpace(display: target.display) {
                // macOS is about to animate; a throw posted during the animation would be dropped.
                transitions.noteTransition(at: deps.clock.now())
                notify(.spaceSwitched(toSpace: n))
            }
        }
    }

    /// Resolves the focused window to move, falling back from AX focused application to
    /// frontmost application and the coordinator's tracked focus ref.
    func resolveFocusedWindow() -> (pid: pid_t, window: WindowRef)? {
        // 1. Standard AX focused application + window
        if let pid = try? deps.ax.focusedApplication(), let w = focusedOrFirstWindow(pid: pid) {
            return (pid, w)
        }
        // 2. Fallback to NSWorkspace frontmostApplication
        if let frontmost = NSWorkspace.shared.frontmostApplication {
            let pid = frontmost.processIdentifier
            if let w = focusedOrFirstWindow(pid: pid) { return (pid, w) }
        }
        // 3. Fallback to Coordinator's tracked focused window ref in the active Space
        if let tracked = trackedFocusedRef,
           let id = idByRef[tracked],
           let space = engine.space(of: id),
           activeSpaces.contains(space) {
            return (tracked.pid, tracked)
        }
        return nil
    }

    /// The app's focused window, else its first window that isn't minimized. Remembers the result.
    private func focusedOrFirstWindow(pid: pid_t) -> WindowRef? {
        let found = (try? deps.ax.focusedWindow(pid: pid))
            ?? (try? deps.ax.windows(pid: pid))?.first(where: { (try? deps.ax.bool(.minimized, of: $0)) != true })
        if let found { trackedFocusedRef = found }
        return found
    }

    /// Throws the focused window, or `thrown` when the press was meant for a window already in flight.
    func throwFocusedWindow(toSpace n: Int, attempt: Int = 0, thrown: WindowRef? = nil) {
        queue.async { [self] in
            // A press while another throw runs is queued (last one wins), never lost: real E2E
            // (throw-rapid) showed a second ⌥⇧N 200 ms after the first vanished without any event.
            guard !throwInFlight else { pendingThrow = n; return }
            guard let (pid, window) = thrown.map({ ($0.pid, $0) }) ?? resolveFocusedWindow() else {
                EventLog.shared.emit("throw", ["n": n, "result": "noFocusedWindow"])
                return
            }
            guard !isIgnored(pid: pid), !isIgnoredByTitle(window) else { // rules.ignore / ignore_title: never moved
                EventLog.shared.emit("throw", ["n": n, "result": "ignoredApp"])
                return
            }
            activity += 1
            throwInFlight = true
            let sourceSpace = idByRef[window].flatMap { engine.space(of: $0) }
            let fromDesktop = userDesktopIndex(of: sourceSpace)
            moverQueue.async { [self] in
                let result = mover.move(window, toSpace: n)
                queue.async { [self] in
                    finishThrow(result, window: window, toSpace: n, sourceSpace: sourceSpace,
                                fromDesktop: fromDesktop, attempt: attempt)
                }
            }
        }
    }

    /// On `queue`, after the mover returned.
    private func finishThrow(_ result: SpaceMoveResult, window: WindowRef, toSpace n: Int,
                             sourceSpace: UInt64?, fromDesktop: Int?, attempt: Int) {
        activity += 1
        throwInFlight = false
        hoverGate.noteWarp(now: deps.clock.now()) // the mover restored the cursor
        EventLog.shared.emit("throw", ["n": n, "result": Self.name(result)])
        switch result {
        case .moved:
            settleAfterMove(window, from: sourceSpace)
            notify(.windowThrown(app: appDisplayName(for: window), fromSpace: fromDesktop, toSpace: n))
        case .alreadyThere:
            break
        case .transitionInFlight:
            // A ⌥N now would be silently dropped: retry once the animation settled.
            if attempt < tuning.throwRetries {
                schedule(after: transitionWait()) { [weak self] in self?.throwFocusedWindow(toSpace: n, attempt: attempt + 1) }
            }
        case let .noSuchSpace(_, available):
            if let available {
                EventLog.shared.emit("missing_space", ["n": n, "count": available])
                notify(.missingSpace(requested: n, count: available))
            }
        case .refusedFullscreen:
            notify(.throwFailed(requested: n, reason: "Fullscreen windows can't be moved."))
        case .noGrabPoint:
            notify(.throwFailed(requested: n, reason: "This window has no titlebar area to grab."))
        case .timedOut:
            notify(.throwFailed(requested: n, reason: "macOS didn't switch to Desktop \(n). Check that “Switch to Desktop \(n)” (\(currentConfig.keys.switchModifiers.symbols)\(n)) is enabled in System Settings → Keyboard → Keyboard Shortcuts → Mission Control."))
        case .leftBehind:
            notify(.throwFailed(requested: n, reason: "macOS switched to Desktop \(n), but \(appDisplayName(for: window) ?? "the window") stayed behind. Try again, or drag it there in Mission Control."))
        case let .failed(e):
            notify(.throwFailed(requested: n, reason: "The app didn't let hyprMac move its window (Accessibility error: \(e)). Try again."))
        }
        scheduleReconcile(after: tuning.debounce)
        drainPendingThrow(of: window)
    }

    /// Runs the ⌥⇧N that arrived while a throw, pin or Desktop move was in flight. After a throw it
    /// moves the same `window`: macOS may not report it as focused yet. On `queue`.
    func drainPendingThrow(of window: WindowRef? = nil) {
        guard let next = pendingThrow else { return }
        pendingThrow = nil
        schedule(after: transitionWait()) { [weak self] in self?.throwFocusedWindow(toSpace: next, thrown: window) }
    }

    /// Move Desktop hotkey: the Desktop shown on the focused window's display takes position `n`.
    /// Shares `throwInFlight`, so it never overlaps a throw or pin.
    func moveCurrentDesktop(to n: Int) {
        queue.async { [self] in
            guard actionsAllowed(), let display = currentDisplay() else { return }
            activity += 1
            throwInFlight = true
            moverQueue.async { [self] in
                let result = desktopMover.move(desktopOn: display, to: n)
                queue.async { [self] in finishDesktopMove(result, to: n) }
            }
        }
    }

    private func finishDesktopMove(_ result: DesktopMoveResult, to n: Int) {
        activity += 1
        throwInFlight = false
        EventLog.shared.emit("move_desktop", ["n": n, "result": String(describing: result)])
        func fail(_ reason: String) { notify(.desktopMoveFailed(requested: n, reason: reason)) }
        switch result {
        case let .moved(from):
            notify(.desktopMoved(from: from, to: n))
        case .alreadyThere:
            break
        case let .noSuchDesktop(available):
            if let available { notify(.missingSpace(requested: n, count: available)) }
            else { fail("hyprMac can't read the Desktops on this version of macOS.") }
        case .onAnotherDisplay:
            fail("Desktop \(n) is on another display. A Desktop can only move within its own display.")
        case .unsupported:
            fail("Desktops can't be reordered while a fullscreen app is showing, or before macOS 27.")
        case .notConfirmed:
            fail("macOS didn't reorder the Desktops. Try again, or drag them in Mission Control.")
        }
        scheduleReconcile(after: tuning.debounce)
        drainPendingThrow()
    }

    /// After a successful move: tile the window into the target Space now, then close the hole it
    /// left in the source Space (no longer visible, so no reconcile would reach it), then focus it:
    /// macOS focuses the window that was in front on the target Desktop. Shared by throws and
    /// `rules.desktop` pins.
    func settleAfterMove(_ window: WindowRef, from sourceSpace: UInt64?) {
        reconcileNow()
        if !paused, let src = sourceSpace, let id = idByRef[window], engine.space(of: id) != src,
           let plan = try? engine.relayout(space: src) {
            apply(plan)
        }
        focusPicked(window, thrown: true)
    }

    private func transitionWait() -> TimeInterval {
        max(0.05, transitions.remaining(now: deps.clock.now()))
    }

    /// The Desktop number of the Space the window came from, for the notice text. Falls back to the
    /// main display's active Space when the window's Space isn't known.
    private func userDesktopIndex(of sourceSpace: UInt64?) -> Int? {
        let displays = deps.displays.displays()
        let ids = displays.map(\.id)
        if let src = sourceSpace, let i = deps.spaces.space(id: src, displays: ids)?.index { return i }
        guard let main = displays.first(where: { $0.isMain }) ?? displays.first else { return nil }
        return deps.spaces.space(id: deps.spaces.activeSpace(display: main.id), displays: ids)?.index
    }

    func currentDisplay() -> DisplayID? {
        if let pid = try? deps.ax.focusedApplication(), let w = try? deps.ax.focusedWindow(pid: pid),
           let frame = try? deps.ax.frame(of: w), let d = deps.displays.display(for: frame) {
            return d.id
        }
        if let tracked = trackedFocusedRef,
           let frame = try? deps.ax.frame(of: tracked),
           let d = deps.displays.display(for: frame) {
            return d.id
        }
        return deps.displays.displays().first(where: { $0.isMain })?.id ?? deps.displays.displays().first?.id
    }

    static func name(_ r: SpaceMoveResult) -> String {
        switch r {
        case .moved: return "moved"
        case .alreadyThere: return "alreadyThere"
        case .noSuchSpace: return "noSuchSpace"
        case .refusedFullscreen: return "refusedFullscreen"
        case .noGrabPoint: return "noGrabPoint"
        case .timedOut: return "timedOut"
        case .leftBehind: return "leftBehind"
        case .transitionInFlight: return "transitionInFlight"
        case .failed: return "failed"
        }
    }
}
