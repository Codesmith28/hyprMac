import AppKit
import CoreGraphics
import Foundation
import HyprPlatform

/// Native window navigation and positioning:
/// - Directional focus in the BSP tree (⌥⇧H/J/K/L, ⌥⇧←/↓/↑/→)
/// - Directional window move/swap in the BSP tree (⌥⇧⌘H/J/K/L, ⌥⇧⌘←/↓/↑/→)
/// - Center window (⌥⇧C)
/// - Toggle native fullscreen (⌥⇧⌘F)
extension Coordinator {

    public func focus(direction: Direction) {
        queue.async { [self] in focusNow(direction: direction) }
    }

    public func move(direction: Direction) {
        queue.async { [self] in moveNow(direction: direction) }
    }

    public func centerFocusedWindow() {
        queue.async { [self] in centerFocusedWindowNow() }
    }

    public func toggleFocusedFullscreen() {
        queue.async { [self] in toggleFocusedFullscreenNow() }
    }

    // MARK: - Internal implementations on serial `queue`

    /// Toggles native macOS fullscreen of the focused window. Tiling is untouched: the fullscreen
    /// handling in `Coordinator+Fullscreen` returns the window to its tile when it leaves fullscreen.
    func toggleFocusedFullscreenNow() {
        dispatchPrecondition(condition: .onQueue(queue))
        guard running, !dragging, !throwInFlight else { return }
        guard let (_, window) = resolveFocusedWindow() else {
            logger.notice("toggle_fullscreen: no focused window")
            return
        }
        do {
            let target = !(try deps.ax.bool(.fullscreen, of: window))
            try deps.ax.setBool(.fullscreen, target, of: window)
            EventLog.shared.emit("toggle_fullscreen", ["window": Int(window.windowID), "state": target ? "fullscreen" : "windowed"])
        } catch {
            logger.error("toggle_fullscreen failed: \(String(describing: error), privacy: .public)")
        }
    }

    func focusNow(direction: Direction) {
        dispatchPrecondition(condition: .onQueue(queue))
        guard actionsAllowed() else { return }
        guard let (pid, window) = resolveFocusedWindow(),
              !isIgnored(pid: pid),
              let id = idByRef[window] else { return }
        guard let currentFrame = lastTargets[id] ?? (try? deps.ax.frame(of: window)) else { return }
        let sid = spaceID(of: id, near: currentFrame)

        var found = findCandidate(from: id, currentFrame: currentFrame, space: sid, direction: direction)
        if found == nil, let current = deps.displays.display(for: currentFrame),
           let next = display(beyond: direction, from: current) {
            found = tile(enteredFrom: currentFrame, direction: direction, on: next)
        }
        guard let targetId = found, let targetRef = ref(for: targetId) else { return }

        _ = try? deps.ax.raise(targetRef)
        activate(pid: targetRef.pid)
        if let targetFrame = lastTargets[targetId] ?? (try? deps.ax.frame(of: targetRef)) {
            warpCursor(to: targetFrame)
        }
        EventLog.shared.emit("focus_direction", ["window": Int(targetRef.windowID), "direction": direction.rawValue])
    }

    func moveNow(direction: Direction) {
        dispatchPrecondition(condition: .onQueue(queue))
        guard actionsAllowed() else { return }
        guard let (pid, window) = resolveFocusedWindow(),
              !isIgnored(pid: pid),
              let id = idByRef[window],
              lastStates[id] == .tiled else { return }
        guard let currentFrame = lastTargets[id] else { return }
        let sid = spaceID(of: id, near: currentFrame)

        if let targetId = findCandidate(from: id, currentFrame: currentFrame, space: sid, direction: direction) {
            guard let plan = try? engine.swap(window: id, with: targetId) else { return }
            activity += 1
            apply(plan)
            EventLog.shared.emit("move_direction", ["window": Int(window.windowID), "target": Int(targetId), "direction": direction.rawValue])
        } else if let current = deps.displays.display(for: currentFrame),
                  let next = display(beyond: direction, from: current) {
            send(window, id: id, state: .tiled, frame: currentFrame, to: next)
            EventLog.shared.emit("move_direction", ["window": Int(window.windowID), "display": Int(next.id), "direction": direction.rawValue])
        } else {
            return
        }

        // Keep focus on the moved window
        _ = try? deps.ax.raise(window)
        activate(pid: window.pid)
    }

    func centerFocusedWindowNow() {
        dispatchPrecondition(condition: .onQueue(queue))
        guard actionsAllowed() else { return }
        guard let (pid, window) = resolveFocusedWindow(),
              !isIgnored(pid: pid),
              let id = idByRef[window],
              let state = lastStates[id] else { return }
        if (try? deps.ax.bool(.fullscreen, of: window)) == true || (try? deps.ax.bool(.minimized, of: window)) == true {
            return
        }
        activity += 1
        switch state {
        case .tiled:
            floatOverride[id] = true
            let frame = calculateCenteredFrame(for: window, id: id, isAlreadyFloating: false)
            reconcileNow()
            if let frame {
                firstSeenFrame[id] = frame
                executor.place(window, frame: frame)
                saveAppState(for: window, .floating, frame: frame)
            }
            let app = appDisplayName(for: window)
            EventLog.shared.emit("center_window", ["window": Int(window.windowID), "state": "floating"])
            notify(.windowStateToggled(app: app, state: .floating))
            notify(.windowCentered(app: app))
        case .floating:
            guard let frame = calculateCenteredFrame(for: window, id: id, isAlreadyFloating: true) else { return }
            firstSeenFrame[id] = frame
            executor.place(window, frame: frame)
            // Centering an automatically floated window is not a choice about the app.
            if floatOverride[id] == true { saveAppState(for: window, .floating, frame: frame) }
            let app = appDisplayName(for: window)
            EventLog.shared.emit("center_window", ["window": Int(window.windowID), "state": "floating"])
            notify(.windowCentered(app: app))
        case .minimized, .fullscreen, .hidden:
            return
        }
    }

    func calculateCenteredFrame(for window: HyprPlatform.WindowRef, id: UInt64, isAlreadyFloating: Bool = false) -> CGRect? {
        let currentFrame = try? deps.ax.frame(of: window)
        let size: CGSize
        if isAlreadyFloating, let current = currentFrame?.size, current.width > 0, current.height > 0 {
            // When already floating, strictly preserve its exact current dimensions so its internal shape/layout never distorts
            size = current
        } else if let bundle = bundleID(for: window), let saved = appStateStore.savedState(for: bundle)?.frame?.size, saved.width > 0, saved.height > 0 {
            size = saved
        } else if let original = firstSeenFrame[id]?.size, original.width > 0, original.height > 0 {
            size = original
        } else if let current = currentFrame?.size, current.width > 0, current.height > 0 {
            size = current
        } else {
            size = CGSize(width: 800, height: 600)
        }
        return centered(size: size, on: currentFrame)
    }

    /// `size` clamped to, and centred in, the usable area of the display holding `current`
    /// (the main display when `current` is unknown).
    func centered(size: CGSize, on current: CGRect?) -> CGRect? {
        let displays = deps.displays.displays()
        let display = current.flatMap { deps.displays.display(for: $0) }
            ?? displays.first(where: { $0.isMain }) ?? displays.first
        guard let usable = display?.visibleFrame, usable.width > 0, usable.height > 0 else { return nil }
        let w = min(size.width, usable.width), h = min(size.height, usable.height)
        let x = min(max(usable.midX - w / 2, usable.minX), usable.maxX - w)
        let y = min(max(usable.midY - h / 2, usable.minY), usable.maxY - h)
        return CGRect(x: x, y: y, width: w, height: h)
    }

    /// The engine Space of a window, else the active Space of the display holding `frame`, else 0.
    private func spaceID(of id: UInt64, near frame: CGRect) -> UInt64 {
        engine.space(of: id)
            ?? deps.displays.display(for: frame).flatMap { deps.spaces.activeSpace(display: $0.id) }
            ?? 0
    }

    /// Puts the cursor in the middle of `frame`.
    func warpCursor(to frame: CGRect) {
        hoverGate.noteWarp(now: deps.clock.now()) // focus_follows_mouse must not react to our own warp
        deps.poster.post(.warpCursor(CGPoint(x: frame.midX, y: frame.midY)))
    }

    /// Brings the app to the front (`activate()` needs macOS 14).
    func activate(pid: pid_t) {
        guard let app = NSRunningApplication(processIdentifier: pid) else { return }
        if #available(macOS 14.0, *) { app.activate() } else { app.activate(options: .activateIgnoringOtherApps) }
    }

    func ref(for id: UInt64) -> HyprPlatform.WindowRef? {
        idByRef.first(where: { $0.value == id })?.key
    }

    // MARK: - Crossing displays

    /// The nearest display past `display`'s edge in `direction`, preferring one level with it. No wrap.
    private func display(beyond direction: Direction, from display: DisplayInfo) -> DisplayInfo? {
        let a = display.frame
        return deps.displays.displays().compactMap { other -> (display: DisplayInfo, rank: (Int, CGFloat, CGFloat))? in
            let b = other.frame
            let overlapX = min(a.maxX, b.maxX) - max(a.minX, b.minX)
            let overlapY = min(a.maxY, b.maxY) - max(a.minY, b.minY)
            let gap: CGFloat, overlap: CGFloat
            switch direction {
            case .left: gap = a.minX - b.maxX; overlap = overlapY
            case .right: gap = b.minX - a.maxX; overlap = overlapY
            case .up: gap = a.minY - b.maxY; overlap = overlapX
            case .down: gap = b.minY - a.maxY; overlap = overlapX
            }
            guard other.id != display.id, gap >= -1 else { return nil }
            return (other, (overlap > 0 ? 0 : 1, gap, hypot(b.midX - a.midX, b.midY - a.midY)))
        }.min { $0.rank < $1.rank }?.display
    }

    /// The tile on `display`'s active Space nearest the edge crossed going `direction` (the zoomed one, if any).
    private func tile(enteredFrom frame: CGRect, direction: Direction, on display: DisplayInfo) -> UInt64? {
        guard let space = engineSpace(of: display) else { return nil }
        if let zoomed = engine.zoomedWindow(space: space) { return zoomed }
        func rank(_ r: CGRect) -> (CGFloat, CGFloat) {
            switch direction {
            case .left: return (-r.maxX, abs(r.midY - frame.midY))
            case .right: return (r.minX, abs(r.midY - frame.midY))
            case .up: return (-r.maxY, abs(r.midX - frame.midX))
            case .down: return (r.minY, abs(r.midX - frame.midX))
            }
        }
        return lastTargets.filter { lastStates[$0.key] == .tiled && engine.space(of: $0.key) == space }
            .min { rank($0.value) < rank($1.value) }?.key
    }

    // MARK: - 2D Directional Candidate Matching

    func findCandidate(from sourceId: UInt64, currentFrame: CGRect, space: UInt64, direction: Direction) -> UInt64? {
        struct Candidate {
            let id: UInt64
            let frame: CGRect
            let primaryDistance: CGFloat
            let perpendicularOverlap: CGFloat
            let centerDistance: CGFloat
        }

        var candidates: [Candidate] = []

        for (otherId, targetFrame) in lastTargets where otherId != sourceId {
            guard lastStates[otherId] == .tiled else { continue }
            // A window the engine dropped (sent away, newly ignored) keeps a stale target.
            if space != 0, engine.space(of: otherId) != space { continue }

            let valid: Bool
            let primaryDistance: CGFloat
            let overlap: CGFloat

            switch direction {
            case .left:
                valid = targetFrame.maxX <= currentFrame.minX + 2 || targetFrame.midX < currentFrame.midX - 2
                primaryDistance = max(0, currentFrame.minX - targetFrame.maxX)
                overlap = max(0, min(currentFrame.maxY, targetFrame.maxY) - max(currentFrame.minY, targetFrame.minY))
            case .right:
                valid = targetFrame.minX >= currentFrame.maxX - 2 || targetFrame.midX > currentFrame.midX + 2
                primaryDistance = max(0, targetFrame.minX - currentFrame.maxX)
                overlap = max(0, min(currentFrame.maxY, targetFrame.maxY) - max(currentFrame.minY, targetFrame.minY))
            case .up:
                valid = targetFrame.maxY <= currentFrame.minY + 2 || targetFrame.midY < currentFrame.midY - 2
                primaryDistance = max(0, currentFrame.minY - targetFrame.maxY)
                overlap = max(0, min(currentFrame.maxX, targetFrame.maxX) - max(currentFrame.minX, targetFrame.minX))
            case .down:
                valid = targetFrame.minY >= currentFrame.maxY - 2 || targetFrame.midY > currentFrame.midY + 2
                primaryDistance = max(0, targetFrame.minY - currentFrame.maxY)
                overlap = max(0, min(currentFrame.maxX, targetFrame.maxX) - max(currentFrame.minX, targetFrame.minX))
            }

            if valid {
                let cDist = hypot(targetFrame.midX - currentFrame.midX, targetFrame.midY - currentFrame.midY)
                candidates.append(Candidate(id: otherId, frame: targetFrame, primaryDistance: primaryDistance,
                                            perpendicularOverlap: overlap, centerDistance: cDist))
            }
        }

        guard !candidates.isEmpty else { return nil }

        // Prefer overlapping candidates first; sort by smallest primary distance, then largest overlap.
        let overlapping = candidates.filter { $0.perpendicularOverlap > 0 }
        if let best = overlapping.min(by: { a, b in
            if abs(a.primaryDistance - b.primaryDistance) > 1 {
                return a.primaryDistance < b.primaryDistance
            }
            return a.perpendicularOverlap > b.perpendicularOverlap
        }) {
            return best.id
        }

        // If no overlapping candidate, pick closest by center-to-center Euclidean distance
        return candidates.min(by: { $0.centerDistance < $1.centerDistance })?.id
    }
}
