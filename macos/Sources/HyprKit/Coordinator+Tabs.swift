import CoreGraphics
import Foundation
import HyprPlatform

/// Native tabs (Ghostty, Finder, Terminal…). macOS makes every tab its own window and shows only the selected
/// one, so opening, switching or closing a tab swaps one window for another in the same place. The new one takes
/// over the engine id, and with it the tile, the float state and everything else kept per id: nothing re-tiles.
extension Coordinator {
    /// How much a tab's size may differ from its tile: a tab bar that appears can make the window taller.
    private static let tabSizeSlack: CGFloat = 64

    /// Hands tiles over to the tabs now showing in them, then drops the windows that really closed. On `queue`.
    func followTabs(_ snaps: [DiscoverySnapshot]) {
        let listed = Set(snaps.flatMap { $0.windows.map(\.ref) + $0.unresolved })
        for snap in snaps {
            for w in snap.windows where idByRef[w.ref] == nil && !w.state.isGhost {
                guard let id = tileLeft(to: w, in: snap, listed: listed),
                      let old = identity.ref(forEngineID: id) else { continue }
                identity.rebind(engineID: id, to: w.ref)
                idByRef[old] = nil
                idByRef[w.ref] = id
                executor.forget(old)
                focusHistory.forget { $0 == old }
                pins.handled.insert(w.ref) // a tab is no new window for rules.desktop
                closing.remove(old)
                if trackedFocusedRef == old { trackedFocusedRef = w.ref }
                EventLog.shared.emit("tab_followed", ["from": Int(old.windowID), "to": Int(w.ref.windowID)])
            }
        }
        for ref in closing { purge(ref) }
        closing.removeAll()
    }

    /// A closed window whose tile the next tab may take over at the coming reconcile.
    func mayHandOver(_ window: HyprPlatform.WindowRef) -> Bool {
        guard actionsAllowed(), let id = idByRef[window], let space = engine.space(of: id) else { return false }
        return activeSpaces.contains(space) && (lastStates[id] == .tiled || lastStates[id] == .floating)
    }

    /// The id of a window of the same app that just went off screen, or closed, where `new` now is.
    private func tileLeft(to new: DiscoveredWindow, in snap: DiscoverySnapshot,
                          listed: Set<HyprPlatform.WindowRef>) -> UInt64? {
        let candidates = (idsByPid[new.ref.pid] ?? []).filter { id in
            guard let old = identity.ref(forEngineID: id), !listed.contains(old), engine.space(of: id) == snap.space,
                  lastStates[id] == .tiled || lastStates[id] == .floating else { return false }
            return isSamePlace(new.frame, asWindow: old, id: id)
        }
        guard !candidates.isEmpty else { return nil }
        let onscreen = Set(deps.windowServer.onscreenWindows().map(\.id))
        let space = deps.spaces.activeSpace(display: snap.display)
        return candidates.first { id in
            guard let old = identity.ref(forEngineID: id), !onscreen.contains(old.windowID) else { return false }
            let on = deps.spaces.spaces(of: old.windowID)
            return on.isEmpty || on.contains(space) // else it was moved to another Desktop
        }
    }

    private func isSamePlace(_ frame: CGRect, asWindow old: HyprPlatform.WindowRef, id: UInt64) -> Bool {
        let places = [lastStates[id] == .tiled ? lastTargets[id] : nil, try? deps.ax.frame(of: old)]
        return places.compactMap { $0 }.contains { place in
            abs(frame.minX - place.minX) <= Self.resizeTolerance && abs(frame.minY - place.minY) <= Self.resizeTolerance
                && abs(frame.width - place.width) <= Self.tabSizeSlack
                && abs(frame.height - place.height) <= Self.tabSizeSlack
        }
    }
}
