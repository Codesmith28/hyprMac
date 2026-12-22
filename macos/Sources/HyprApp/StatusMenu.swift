import AppKit

/// The menu-bar icon and its menu. Actions are `@objc` methods on `AppDelegate`; this type only builds
/// the items and keeps their titles and states in step with what the delegate tells it.
final class StatusMenu {
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private weak var target: AppDelegate?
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
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
        let title = item("hyprMac \(version)", nil)
        title.isEnabled = false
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
            title, .separator(),
            pauseItem,
            item("Retile All Windows", #selector(AppDelegate.retile)),
            item("Flip Split of Focused Window", #selector(AppDelegate.flipSplit)),
            .separator(),
            osdItem, loginItem,
            .separator(),
            item("Open Configuration…", #selector(AppDelegate.openConfig)),
            item("Reveal Configuration in Finder", #selector(AppDelegate.revealConfig)),
            item("Reload Configuration", #selector(AppDelegate.reloadConfig)),
            item("Keyboard Shortcuts…", #selector(AppDelegate.showShortcuts)),
            item("Copy Log Command", #selector(AppDelegate.copyLogCommand)),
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

    /// Dimmed while tiling is paused or waiting for Accessibility.
    func setDimmed(_ dimmed: Bool) { statusItem.button?.appearsDisabled = dimmed }

    /// `controllerPaused` is nil before tiling has started: the icon then shows "paused" but the menu
    /// still offers "Pause Tiling".
    func update(controllerPaused: Bool?, osdEnabled: Bool, login: LoginItem, snapshot: SystemSnapshot) {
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
        button.image?.isTemplate = true
    }
}
