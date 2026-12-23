import AppKit
import ApplicationServices
import HyprKit
import HyprPlatform
import os

let log = Logger(subsystem: "dev.codesmith28.hyprmac", category: "app")

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, TilingControllerDelegate {
    private let options: AppOptions
    private var controller: TilingController?
    private let notifier = Notifier()
    private let osdNotifier = OSDNotifier()
    private lazy var noticePresenter = NoticePresenter(notifier: notifier, osd: osdNotifier,
                                                       osdEnabled: { [weak self] in self?.osdEnabled ?? false })
    private var signalSources: [DispatchSourceSignal] = []
    private var permissionTimer: Timer?
    private var services: BackgroundServices?
    private var statusMenu: StatusMenu!
    /// Shared with the coordinator so both write the same state.json.
    private let stateStore = AppStateStore()
    private lazy var settings = AppSettings(store: stateStore)
    private let login = LoginItem()
    /// Set when tiling starts after a permission wait: shows a one-time "Tiling started" OSD.
    private var announceStart = false
    /// Set once the user opens Input Monitoring in this process; macOS caches ListenEvent per process until relaunch.
    private var requestedInputMonitoring = false
    private lazy var cheatsheet = CheatsheetController(
        entries: { [weak self] in CheatsheetCatalog.entries(for: self?.cheatsheetBindings ?? .defaults) },
        extras: { [weak self] in CheatsheetCatalog.extras(for: self?.cheatsheetBindings ?? .defaults) })
    /// Registered apart from the tiling hotkeys, so it works while paused or before Accessibility is granted.
    private lazy var shortcutsHotkey = ShortcutsHotkey { [weak self] in self?.cheatsheet.toggle() }

    init(options: AppOptions) { self.options = options }

    func applicationDidFinishLaunching(_ notification: Notification) {
        EventLog.shared.emit("started", ["version": Engine.version])
        statusMenu = StatusMenu(target: self)
        shortcutsHotkey.start(KeyBindings.defaults.showShortcuts)
        installSignalHandlers()
        notifier.requestAuthorization()
        notifier.onAction = { [weak self] in self?.perform($0) }
        if AXIsProcessTrusted() {
            startTiling()
        } else {
            EventLog.shared.emit("paused", ["reason": "accessibility"])
            // Under the E2E harness (--event-log) a modal alert would block the
            // run; the event above is the report.
            if options.eventLogPath == nil { Onboarding.showAccessibilityPrompt() }
            waitForPermission()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        shortcutsHotkey.stop()
        services?.stop()
        controller?.stop()
        EventLog.shared.emit("stopped")
    }

    // MARK: - lifecycle

    private func waitForPermission() {
        statusMenu.setDimmed(true)
        permissionTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] t in
            guard AXIsProcessTrusted() else { return }
            t.invalidate()
            self?.statusMenu.setDimmed(false)
            self?.announceStart = true
            self?.startTiling()
        }
    }

    private func startTiling() {
        let configPath = configURL
        let c = Coordinator.live(configPath: configPath, appStateStore: stateStore)
        c.delegate = self
        controller = c
        c.start()
        if options.eventLogPath == nil {
            SpaceCreator.ensureMinimumDesktops()
        }
        if settings.paused { c.setPaused(true, reason: "user") }
        services?.stop()
        services = BackgroundServices(controller: c, configPath: configPath)
        services?.start()
        refreshMenu()
        if announceStart {
            announceStart = false
            // The config loads on the coordinator queue; give it a moment so `osd_popup = false` is honoured.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                guard let self, self.osdEnabled else { return }
                self.osdNotifier.showNotice("Tiling started", symbol: "square.split.2x2")
            }
        }
    }

    /// SIGHUP reloads the config; SIGTERM/SIGINT quit cleanly (tiling stopped,
    /// observers and hotkeys released) instead of dying mid-write.
    private func installSignalHandlers() {
        func on(_ sig: Int32, _ handler: @escaping () -> Void) {
            signal(sig, SIG_IGN)
            let src = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            src.setEventHandler(handler: handler)
            src.resume()
            signalSources.append(src)
        }
        on(SIGHUP) { [weak self] in self?.controller?.reloadConfig() }
        on(SIGTERM) { NSApp.terminate(nil) }
        on(SIGINT) { NSApp.terminate(nil) }
    }

    // MARK: - menu

    /// Status rows, login state and the Input Monitoring item are re-read every time the menu opens.
    func menuNeedsUpdate(_ menu: NSMenu) { refreshMenu() }

    private func refreshMenu() {
        let spaceKeysRunning = controller?.isSpaceKeyObserverRunning ?? false
        if CGPreflightListenEventAccess(), !spaceKeysRunning {
            controller?.retrySpaceKeyObserver()
        }
        statusMenu.update(controllerPaused: controller?.isPaused, osdEnabled: osdEnabled, login: login,
                          snapshot: SystemSnapshot.current(keys: keyBindings,
                                                           spaceKeyObserverRunning: spaceKeysRunning,
                                                           inputMonitoringRequested: requestedInputMonitoring))
    }

    private var configURL: URL { options.configPath.map { URL(fileURLWithPath: $0) } ?? ConfigStore.defaultPath }

    private var keyBindings: KeyBindings { controller?.keyBindings ?? .defaults }

    /// What the cheatsheet shows: the running config, or — before tiling has started (no Accessibility
    /// yet) — `init.lua` read straight from disk, so it never shows defaults that don't match the file.
    private var cheatsheetBindings: KeyBindings {
        if let controller { return controller.keyBindings }
        let store = ConfigStore(path: configURL)
        store.load()
        return store.current.keys
    }

    /// The menu's OSD choice, else the config's `osd_popup` (true before tiling has started).
    private var osdEnabled: Bool { settings.osdEnabled(configDefault: controller?.osdPopup ?? true) }

    @objc func togglePause() {
        guard let c = controller else { return }
        let paused = !c.isPaused
        c.setPaused(paused, reason: "user")
        settings.paused = paused
        refreshMenu()
    }
    @objc func retile() { controller?.retileAll() }
    @objc func flipSplit() { controller?.rotateFocusedSplit() }
    @objc func reloadConfig() { controller?.reloadConfig() }
    @objc func quit() { NSApp.terminate(nil) }
    @objc func showShortcuts() { cheatsheet.show() }

    @objc func toggleOSD() {
        settings.osdPopupOverride = !osdEnabled
        refreshMenu()
    }

    @objc func toggleLogin() {
        if !login.setEnabled(!login.isEnabled) { log.error("launch-at-login toggle failed") }
        refreshMenu()
    }

    @objc func copyLogCommand() {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(AppDelegate.logCommand, forType: .string)
    }
    static let logCommand = "log stream --level info --predicate 'subsystem == \"dev.codesmith28.hyprmac\"'"

    @objc func grantInputMonitoring() {
        requestedInputMonitoring = true
        _ = CGRequestListenEventAccess()
        refreshMenu()
        perform(.inputMonitoring)
    }

    @objc func openDiagnosticAction(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let action = NotificationAction(rawValue: raw) else { return }
        if action == .inputMonitoring {
            requestedInputMonitoring = true
            _ = CGRequestListenEventAccess()
            refreshMenu()
        }
        perform(action)
    }

    /// Relaunches the app bundle after this process exits (so `SingleInstanceLock` is released first).
    /// Needed because macOS caches Input Monitoring (`ListenEvent`) for the lifetime of a process.
    @objc func relaunchApp() {
        let pid = ProcessInfo.processInfo.processIdentifier
        let bundlePath = Bundle.main.bundleURL.path
        guard bundlePath.hasSuffix(".app") else {
            log.error("relaunch unavailable for non-bundle path: \(bundlePath, privacy: .public)")
            return
        }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/sh")
        proc.arguments = [
            "-c",
            "i=0; while kill -0 \"$1\" 2>/dev/null && [ $i -lt 50 ]; do sleep 0.1; i=$((i+1)); done; /usr/bin/open \"$2\"",
            "sh",
            String(pid),
            bundlePath,
        ]
        do {
            try proc.run()
            NSApp.terminate(nil)
        } catch {
            log.error("relaunch failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    @objc func revealConfig() {
        if let url = ensureConfig() { NSWorkspace.shared.activateFileViewerSelecting([url]) }
    }

    /// What a notification click opens: a Settings pane, or the config file.
    private func perform(_ action: NotificationAction) {
        if let url = action.settingsURL { NSWorkspace.shared.open(url) }
        else if let url = ensureConfig() { NSWorkspace.shared.open(url) }
    }

    @objc func openConfig() {
        if let url = ensureConfig() { NSWorkspace.shared.open(url) }
    }

    /// The config file, created from the bundled example if missing.
    private func ensureConfig() -> URL? {
        let example = Bundle.main.url(forResource: "init.lua", withExtension: "example")
        do {
            return try ConfigStore(path: configURL).ensureExists(example: example)
        } catch {
            notifier.post(title: "Couldn't create configuration", body: error.localizedDescription)
            return nil
        }
    }

    // MARK: - TilingControllerDelegate

    // The coordinator may call these synchronously from inside its own serial
    // queue (start() runs queue.sync on main and its onMain runs inline there).
    // Calling back into it (isPaused, stop()) from that stack is a re-entrant
    // dispatch_sync and traps, so always handle them on the next main-loop turn.

    func tilingStateChanged(_ controller: TilingController) {
        DispatchQueue.main.async { [weak self] in self?.refreshMenu() }
    }

    func tiling(_ controller: TilingController, didPost notice: TilingNotice) {
        DispatchQueue.main.async { [weak self] in self?.handle(notice, from: controller) }
    }

    private func handle(_ notice: TilingNotice, from controller: TilingController) {
        noticePresenter.present(notice)
        if case .permissionLost = notice {
            controller.stop()
            waitForPermission()
        }
        refreshMenu()
    }
}
