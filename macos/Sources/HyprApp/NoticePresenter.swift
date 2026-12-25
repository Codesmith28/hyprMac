import HyprKit
import os

protocol NoticePosting {
    func post(title: String, body: String, id: String, action: NotificationAction?)
}

extension NoticePosting {
    func post(title: String, body: String, id: String) { post(title: title, body: body, id: id, action: nil) }
}

extension Notifier: NoticePosting {}

/// Decides how each `TilingNotice` reaches the user: an OSD popup when the user has them on,
/// otherwise (or for anything that needs a click action) a system notification.
struct NoticePresenter {
    let notifier: NoticePosting
    let osd: OSDNotifier
    let osdEnabled: () -> Bool

    func present(_ notice: TilingNotice) {
        switch notice {
        case let .missingSpace(n, count):
            if osdEnabled() { osd.showNotice("Desktop \(n) doesn't exist"); return }
            notifier.post(title: "Desktop \(n) doesn't exist",
                          body: count == 1 ? "You have 1 desktop. Add more in Mission Control."
                                           : "You have \(count) desktops. Add more in Mission Control.",
                          id: "missing-space")
        case let .throwFailed(n, reason):
            // The popup is too short for the reason, so the notification is always posted.
            if osdEnabled() { osd.showNotice("Couldn't move to Desktop \(n)") }
            notifier.post(title: "Couldn't move window to Desktop \(n)", body: reason, id: "throw")
        case let .configError(msg):
            notifier.post(title: "Configuration error — kept previous settings", body: msg, id: "config", action: .config)
        case .configLoaded:
            break
        case .stageManagerEnabled:
            notifier.post(title: "Tiling paused: Stage Manager is on",
                          body: "Turn off Stage Manager in Control Center to resume tiling.",
                          id: "stage-manager", action: .stageManager)
        case let .conflictingApp(name):
            notifier.post(title: "\(name) is running",
                          body: "\(name) may move windows too. Quit it if windows jump around.", id: "conflict-\(name)")
        case .separateSpacesOff:
            notifier.post(title: "Turn on “Displays have separate Spaces”",
                          body: "Several displays are connected but this is off, so tiling and Desktop numbers are unreliable. Turn it on in System Settings ▸ Desktop & Dock ▸ Mission Control, then log out and back in.",
                          id: "separate-spaces", action: .separateSpaces)
        case let .hotkeysUnavailable(what):
            notifier.post(title: "Some shortcuts are unavailable",
                          body: "\(what) — another app may be using them. Change them in init.lua (keys).",
                          id: "hotkeys", action: .config)
        case let .switchShortcutMismatch(configured, native):
            let body = native.isEmpty
                ? "No “Switch to Desktop N” shortcut is enabled in System Settings ▸ Keyboard ▸ Keyboard Shortcuts ▸ Mission Control."
                : "keys.switch is \(configured), but macOS switches Desktops with \(native.joined(separator: " / ")). Make them match."
            notifier.post(title: "Desktop switch shortcut mismatch", body: body, id: "switch-shortcut",
                          action: .keyboardShortcuts)
        case .permissionLost:
            notifier.post(title: "Accessibility permission was removed",
                          body: "hyprMac paused. Re-enable it in System Settings ▸ Privacy & Security ▸ Accessibility.",
                          id: "permission", action: .accessibility)
        case let .windowStateToggled(app, state):
            showOSD { $0.show(app: app, state: state) }
        case let .windowCentered(app):
            showOSD { $0.showCentered(app: app) }
        case let .spaceSwitched(toSpace):
            showOSD { $0.showSpaceSwitch(toSpace: toSpace) }
        case let .desktopMoved(from, to):
            showOSD { $0.showNotice("Desktop \(from) is now Desktop \(to)", symbol: "rectangle.stack") }
        case let .desktopMoveFailed(n, reason):
            if osdEnabled() { osd.showNotice("Couldn't move this Desktop") }
            notifier.post(title: "Couldn't move this Desktop to position \(n)", body: reason, id: "move-desktop")
        case let .windowThrown(app, fromSpace, toSpace):
            showOSD { $0.showSpaceThrow(app: app, fromSpace: fromSpace, toSpace: toSpace) }
        }
    }

    /// Confirmations with no notification fallback: silent when OSD popups are off.
    private func showOSD(_ show: (OSDNotifier) -> Void) {
        guard osdEnabled() else {
            log.info("osd suppressed because osdEnabled=false")
            return
        }
        show(osd)
    }
}
