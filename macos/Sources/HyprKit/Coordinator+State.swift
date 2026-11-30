import AppKit
import CoreGraphics
import Foundation
import HyprPlatform

/// Application state persistence (floating / tiled / fullscreen) across app close/reopen.
extension Coordinator {

    /// Retrieves the bundle ID for a window ref.
    func bundleID(for ref: HyprPlatform.WindowRef) -> String? {
        deps.apps.application(pid: ref.pid)?.bundleID
            ?? deps.apps.runningApplications().first(where: { $0.pid == ref.pid })?.bundleID
    }

    /// Retrieves the bundle ID for an engine ID.
    func bundleID(for id: UInt64) -> String? {
        guard let ref = identity.ref(forEngineID: id) else { return nil }
        return bundleID(for: ref)
    }

    /// Retrieves the display name (or bundle ID) for a window ref.
    func appDisplayName(for ref: HyprPlatform.WindowRef) -> String? {
        if let name = deps.apps.application(pid: ref.pid)?.name, !name.isEmpty {
            return name
        }
        if let name = NSRunningApplication(processIdentifier: ref.pid)?.localizedName, !name.isEmpty {
            return name
        }
        return bundleID(for: ref)
    }

    /// Retrieves the display name (or bundle ID) for an engine ID.
    func appDisplayName(for id: UInt64) -> String? {
        guard let ref = identity.ref(forEngineID: id) else { return nil }
        return appDisplayName(for: ref)
    }

    /// Persists the window's state for its app; a no-op when the app has no bundle id.
    func saveAppState(for ref: HyprPlatform.WindowRef, _ state: SavedAppState.State, frame: CGRect?) {
        guard let bundle = bundleID(for: ref) else { return }
        appStateStore.save(bundleID: bundle, state: state, frame: frame)
    }

    /// Restores saved state for an app when first evaluated:
    /// - If `.floating`: apply `floatOverride[id] = true` and use the saved frame if available.
    /// - If `.tiled`: apply `floatOverride[id] = false`.
    func restoreSavedStateIfNeeded(id: UInt64, ref: HyprPlatform.WindowRef? = nil,
                                   platform: WindowState, frame: CGRect) {
        guard !stateRestored.contains(id) else { return }
        stateRestored.insert(id)

        guard let windowRef = ref ?? identity.ref(forEngineID: id),
              let bundle = bundleID(for: windowRef) else { return }

        if let saved = appStateStore.savedState(for: bundle) {
            switch saved.state {
            case .floating, .tiled:
                floatOverride[id] = saved.state == .floating
                if let savedFrame = saved.frame, savedFrame.width > 0, savedFrame.height > 0 {
                    firstSeenFrame[id] = savedFrame
                    if saved.state == .floating { executor.place(windowRef, frame: savedFrame) }
                }
            case .fullscreen:
                break
            }
        } else if platform == .floating, frame.width > 0, frame.height > 0 {
            // Natively floating window without prior saved state: save initial dimensions
            firstSeenFrame[id] = frame
            appStateStore.save(bundleID: bundle, state: .floating, frame: frame)
        }
    }

    /// Tracks fullscreen transitions and updates `appStateStore` accordingly.
    func noteWindowStateChanged(id: UInt64, oldState: Engine.TileState?, newState: Engine.TileState, frame: CGRect?) {
        guard let bundle = bundleID(for: id) else { return }
        let toSave: SavedAppState.State
        switch (oldState == .fullscreen, newState) {
        case (false, .fullscreen): toSave = .fullscreen
        case (true, .floating): toSave = .floating // left fullscreen
        case (true, .tiled): toSave = .tiled
        default: return
        }
        appStateStore.save(bundleID: bundle, state: toSave, frame: firstSeenFrame[id] ?? frame)
    }
}
