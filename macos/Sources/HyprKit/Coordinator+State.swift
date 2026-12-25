import AppKit
import CoreGraphics
import Foundation
import HyprPlatform

/// Application state persistence (the user's floating / tiled choices) across app close/reopen.
extension Coordinator {

    func bundleID(for ref: HyprPlatform.WindowRef) -> String? {
        deps.apps.application(pid: ref.pid)?.bundleID
            ?? deps.apps.runningApplications().first(where: { $0.pid == ref.pid })?.bundleID
    }

    /// The app's display name for notices, falling back to its bundle id.
    func appDisplayName(for ref: HyprPlatform.WindowRef) -> String? {
        if let name = deps.apps.application(pid: ref.pid)?.name, !name.isEmpty {
            return name
        }
        if let name = NSRunningApplication(processIdentifier: ref.pid)?.localizedName, !name.isEmpty {
            return name
        }
        return bundleID(for: ref)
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
                                   platform: WindowState) {
        guard !stateRestored.contains(id) else { return }
        stateRestored.insert(id)

        guard let windowRef = ref ?? identity.ref(forEngineID: id),
              let bundle = bundleID(for: windowRef) else { return }

        // Dialogs and panels share the app's bundle id; a saved choice is not about them.
        if platform != .floating, let saved = appStateStore.savedState(for: bundle) {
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
        }
    }
}
