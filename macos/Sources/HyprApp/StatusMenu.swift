import AppKit
import HyprKit

/// The menu-bar icon and its menu. Actions are `@objc` methods on `AppDelegate`; this type only builds
/// the items and keeps their titles and states in step with what the delegate tells it.
final class StatusMenu {
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private weak var target: AppDelegate?
    private let pausedRow: NSMenuItem
    private let focusedRow: NSMenuItem
    private let pauseItem: NSMenuItem
    private let osdItem: NSMenuItem
    private let loginItem: NSMenuItem
    private let statusParent: NSMenuItem
    private let grantInputItem: NSMenuItem
    private let statusSubmenu = NSMenu(title: "Status")

    init(target: AppDelegate) {
        self.target = target
        func item(_ title: String, _ action: Selector?) -> NSMenuItem {
            NSMenuItem(title: title, action: action, keyEquivalent: "")
        }
        let title = item("hyprMac \(DoctorReport.appVersion)", nil)
        title.isEnabled = false
        pausedRow = item("", nil)
        focusedRow = item("", nil)
        for row in [pausedRow, focusedRow] {
            row.isEnabled = false
            row.isHidden = true
        }
        pauseItem = item("Pause Tiling", #selector(AppDelegate.togglePause))
        osdItem = item("OSD Popups", #selector(AppDelegate.toggleOSD))
        loginItem = item("Launch at Login", #selector(AppDelegate.toggleLogin))
        statusParent = item("Status", nil)
        statusSubmenu.autoenablesItems = false
        statusParent.submenu = statusSubmenu
        grantInputItem = item("Grant Input Monitoring…", #selector(AppDelegate.grantInputMonitoring))

        let menu = NSMenu()
        // No key equivalents: an accessory app's menu can never receive them.
        for entry in [
            title, pausedRow, focusedRow, .separator(),
            pauseItem,
            item("Retile All Windows", #selector(AppDelegate.retile)),
            item("Flip Split of Focused Window", #selector(AppDelegate.flipSplit)),
            item("Forget Saved Window States", #selector(AppDelegate.forgetWindowStates)),
            .separator(),
            osdItem, loginItem,
            .separator(),
            item("Open Configuration…", #selector(AppDelegate.openConfig)),
            item("Reveal Configuration in Finder", #selector(AppDelegate.revealConfig)),
            item("Reload Configuration", #selector(AppDelegate.reloadConfig)),
            item("Keyboard Shortcuts…", #selector(AppDelegate.showShortcuts)),
            item("Copy Diagnostics", #selector(AppDelegate.copyDiagnostics)),
            .separator(),
            statusParent, grantInputItem,
            .separator(),
            item("Quit hyprMac", #selector(AppDelegate.quit)),
        ] {
            entry.target = target
            menu.addItem(entry)
        }
        menu.delegate = target
        statusItem.menu = menu
        setIcon("square.split.2x2")
    }

    /// Why nothing is being tiled; nil while it runs.
    static func pauseText(started: Bool, reason: PauseReason?) -> String? {
        guard started else { return "Waiting for Accessibility" }
        switch reason {
        case .user: return "Paused by you"
        case .stageManager: return "Paused: Stage Manager is on"
        case nil: return nil
        }
    }

    /// "Safari: tiled" / "Safari: floating (small window)".
    static func focusedText(_ status: FocusedWindowStatus?) -> String? {
        guard let status else { return nil }
        let app = status.app ?? "Window"
        guard let reason = status.floating else { return "\(app): tiled" }
        let why = switch reason {
        case .user: "your choice"
        case .small: "small window"
        case .appRule: "app rule"
        case .titleRule: "title rule"
        case .fights: "kept moving away"
        case .notTileable: "dialog or fixed size"
        }
        return "\(app): floating (\(why))"
    }

    /// Dimmed while tiling is paused or waiting for Accessibility.
    func setDimmed(_ dimmed: Bool) { statusItem.button?.appearsDisabled = dimmed }

    /// `controllerPaused` is nil before tiling has started: the icon then shows "paused" but the menu
    /// still offers "Pause Tiling".
    func update(controllerPaused: Bool?, osdEnabled: Bool, login: LoginItem,
                pauseText: String?, focusedText: String?, snapshot: SystemSnapshot) {
        for (row, text) in [(pausedRow, pauseText), (focusedRow, focusedText)] {
            row.title = text ?? ""
            row.isHidden = text == nil
        }
        pauseItem.title = (controllerPaused ?? false) ? "Resume Tiling" : "Pause Tiling"
        let paused = controllerPaused ?? true
        setDimmed(paused)
        // A different symbol while paused, so the state is visible even when the icon isn't dimmed.
        setIcon(paused ? "pause.rectangle" : "square.split.2x2")
        osdItem.state = osdEnabled ? .on : .off
        loginItem.isEnabled = login.isAvailable
        loginItem.state = login.isAvailable && login.isEnabled ? .on : .off

        let rows = Diagnostics.rows(snapshot)
        let issues = rows.filter { $0.ok == false }.count
        statusParent.title = issues == 0 ? "Status" : "Status (\(issues))"
        statusSubmenu.removeAllItems()
        for row in rows {
            let item = NSMenuItem(title: row.text, action: nil, keyEquivalent: "")
            if let action = row.action {
                item.isEnabled = true
                item.target = target
                item.action = #selector(AppDelegate.openDiagnosticAction(_:))
                item.representedObject = action.rawValue
            } else {
                item.isEnabled = false
            }
            statusSubmenu.addItem(item)
        }
        grantInputItem.isHidden = snapshot.inputMonitoring
        if snapshot.inputMonitoringRequested {
            grantInputItem.title = "Relaunch hyprMac for Input Monitoring"
            grantInputItem.action = #selector(AppDelegate.relaunchApp)
        } else {
            grantInputItem.title = "Grant Input Monitoring…"
            grantInputItem.action = #selector(AppDelegate.grantInputMonitoring)
        }
    }

    private func setIcon(_ symbol: String) {
        guard let button = statusItem.button else { return }
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: "hyprMac")
            ?? NSImage(systemSymbolName: "square.split.2x2", accessibilityDescription: "hyprMac")
        // The default symbol size looks small next to other menu bar icons.
        button.image = button.image?.withSymbolConfiguration(.init(pointSize: 16, weight: .regular))
        button.image?.isTemplate = true
    }
}
