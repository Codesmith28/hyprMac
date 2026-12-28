import CoreGraphics
import Foundation
import HyprPlatform

/// Reconcile: snapshot each display's active Space, hand it to the engine, apply the plan.
extension Coordinator {

    /// Reconcile every display's active Space. Internal for tests.
    func reconcileNow() {
        dispatchPrecondition(condition: .onQueue(queue))
        guard running else { return }
        if !deps.ax.isTrusted(prompt: false) {
            running = false
            notify(.permissionLost)
            return
        }
        checkSystemState()
        if paused { scannedAt.removeAll() } // nothing is scanned while paused, so what it says goes stale
        guard actionsAllowed() else { return updateFocusedMirror() }
        activity += 1

        // C3: with "Displays have separate Spaces" off, every display reports the same Space id.
        // The engine keys trees by Space id, so give each display its own synthetic id then.
        let displays = deps.displays.displays()
        var activeCount: [UInt64: Int] = [:]
        for d in displays { activeCount[deps.spaces.activeSpace(display: d.id), default: 0] += 1 }
        activeSpaces.removeAll()
        syncGaps(displays: displays)
        ensurePinBaseline()
        var snaps = discovery.snapshots(displays: displays.map(\.id))
        noteListedWindows(snaps)
        for i in snaps.indices where activeCount[snaps[i].space, default: 0] > 1 {
            snaps[i].space = Self.perDisplaySpaceID(space: snaps[i].space, display: snaps[i].display)
        }
        followTabs(snaps)
        let cursor = deps.poster.cursorLocation()
        for snap in snaps {
            activeSpaces.insert(snap.space)
            var (entries, seen) = windowEntries(for: snap, display: snap.display)
            keepUnansweredWindows(snap, seen: &seen, entries: &entries)
            keepLimboGhosts(space: snap.space, display: snap.display, seen: &seen, entries: &entries)
            if snap.unresolved.isEmpty && snap.unresponsivePids.isEmpty { unresolvedRetries = 0 } else { retryUnresolved() }
            if let f = snap.focused { trackedFocusedRef = f }
            let focused = snap.focused.flatMap { idByRef[$0] }
            // New windows split this tile. A zoomed window covers the others.
            let underCursor = engine.zoomedWindow(space: snap.space) ?? tiledWindow(at: cursor, space: snap.space)
            do {
                let plan = try engine.reconcile(display: snap.display, space: snap.space, usable: snap.usable,
                                                focused: focused, underCursor: underCursor, windows: entries)
                apply(plan)
            } catch {
                logger.error("reconcile failed for space \(snap.space): \(String(describing: error))")
            }
        }
        startPendingPin()
        updateFocusedMirror()
    }

    /// The engine entries for the windows discovery saw, plus the ids covered. Decides each window's
    /// state: platform eligibility, then the automatic floats, then the ⌥⇧F override.
    private func windowEntries(for snap: DiscoverySnapshot, display: DisplayID) -> ([Engine.WindowEntry], Set<UInt64>) {
        var entries: [Engine.WindowEntry] = []
        entries.reserveCapacity(snap.windows.count)
        var seen = Set<UInt64>()
        let ruleFloat = ruleFloatPids()
        for w in snap.windows {
            let id = identity.engineID(for: w.ref)
            idByRef[w.ref] = id
            // A ghost (minimized/hidden/fullscreen) with no Space of its own must not be
            // pulled into this Space when the engine already holds it elsewhere.
            if w.membership == .inferred, let owner = engine.space(of: id), owner != snap.space { continue }
            idsByPid[w.ref.pid, default: []].insert(id)
            restoreSavedStateIfNeeded(id: id, ref: w.ref, platform: w.state)
            var state = Self.tileState(w.state)
            if state == .tiled, fights.isUncooperative(id) { state = .floating }
            if state == .tiled, floatsAsSmall(id: id, frame: w.frame) { state = .floating }
            if state == .tiled, ruleFloat.contains(w.ref.pid) { state = .floating } // rules.float
            if state == .tiled, floatsByTitle(id: id, title: w.title) { state = .floating } // rules.float_title
            // The ⌥⇧F override (Coordinator+Toggle) wins over size and fight floating.
            state = resolveFloatOverride(id: id, platform: w.state, frame: w.frame, current: state)
            considerPin(ref: w.ref, state: state, platform: w.state, display: display)
            let oldState = lastStates[id]
            lastStates[id] = state
            floatReasons[id] = state == .floating ? floatReason(id: id, platform: w.state, ruleFloat: ruleFloat.contains(w.ref.pid)) : nil
            if oldState == .fullscreen, state == .tiled {
                fullscreenExitedAt[id] = deps.clock.now()
                schedule(after: Self.fullscreenExitGrace) { [weak self] in self?.reconcileNow() }
            }
            seen.insert(id)
            entries.append(Engine.WindowEntry(id: id, state: engineState(id: id, state: state, platform: w.state),
                                              frame: Self.sanitized(w.frame), minSize: w.minSize ?? .zero))
        }
        return (entries, seen)
    }

    /// Windows discovery couldn't read this round keep their last state instead of being deleted
    /// from the tree.
    private func keepUnansweredWindows(_ snap: DiscoverySnapshot, seen: inout Set<UInt64>,
                                       entries: inout [Engine.WindowEntry]) {
        // AX calls failed for these windows; try again shortly.
        for ref in snap.unresolved {
            guard let id = idByRef[ref], !seen.contains(id), engine.space(of: id) == snap.space,
                  let state = lastStates[id] else { continue }
            seen.insert(id)
            entries.append(Engine.WindowEntry(id: id, state: state))
        }
        // An app that didn't answer at all (hung, busy) keeps every window it had here.
        for pid in snap.unresponsivePids {
            for id in idsByPid[pid] ?? [] where !seen.contains(id) && engine.space(of: id) == snap.space {
                guard let state = lastStates[id] else { continue }
                seen.insert(id)
                entries.append(Engine.WindowEntry(id: id, state: state))
            }
        }
    }

    /// Bounded re-reconcile for windows that weren't AX-ready (late windows, busy apps).
    private func retryUnresolved() {
        guard unresolvedRetries < 4 else { return }
        unresolvedRetries += 1
        let delay = [0.1, 0.25, 0.5, 1.0][unresolvedRetries - 1]
        schedule(after: delay) { [weak self] in self?.reconcileNow() }
    }

    func apply(_ plan: Engine.Plan) {
        activity += 1
        planCount += 1
        var placements: [(HyprPlatform.WindowRef, CGRect)] = []
        for p in plan.placements {
            guard let ref = identity.ref(forEngineID: p.id) else { continue }
            lastTargets[p.id] = p.frame
            placements.append((ref, p.frame))
        }
        executor.apply(revision: plan.revision, placements: placements)
        EventLog.shared.emit("plan_applied", ["space": plan.space, "revision": plan.revision,
                                              "count": placements.count])
    }

    static func tileState(_ s: WindowState) -> Engine.TileState {
        switch s {
        case .tiled: return .tiled
        case .floating: return .floating
        case .minimized: return .minimized
        case .fullscreen: return .fullscreen
        case .hidden: return .hidden
        }
    }

    /// Synthetic Space id for one display when several displays share a native Space id.
    /// The top two bits are set, so it collides neither with native ids nor with
    /// `SyntheticSpaces` (top bit only). Deterministic.
    static func perDisplaySpaceID(space: UInt64, display: UInt32) -> UInt64 {
        var x = space &* 0x9E37_79B9_7F4A_7C15 ^ (UInt64(display) &* 0xBF58_476D_1CE4_E5B9)
        x ^= x >> 31
        return 0xC000_0000_0000_0000 | (x & 0x3FFF_FFFF_FFFF_FFFF)
    }

    /// The engine rejects non-finite rects; AX occasionally reports garbage for closing windows.
    static func sanitized(_ r: CGRect) -> CGRect {
        let vals = [r.origin.x, r.origin.y, r.width, r.height]
        return vals.allSatisfy({ $0.isFinite }) ? r : .zero
    }
}
