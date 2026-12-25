import AppKit
import Foundation

/// Source of every `PlatformEvent`: AX observers (via `AXObserverHub`), NSWorkspace
/// notifications, screen-parameter changes and the mouse monitor. Events are delivered
/// through one callback on the caller's queue.
public final class PlatformEvents {
    private let queue: DispatchQueue
    private let handler: (PlatformEvent) -> Void
    private let apps: AppProvider
    private let mouse: MouseMonitoring
    private let ownBundleID: String?
    private var tokens: [NSObjectProtocol] = []
    public private(set) var hub: AXObserverHub!

    public init(queue: DispatchQueue, registrar: AXObserverRegistrar = SystemAXObserverRegistrar.shared,
                scheduler: DelayScheduler = DispatchDelayScheduler(),
                apps: AppProvider = SystemAppProvider(), mouse: MouseMonitoring = SystemMouseMonitor(),
                ownBundleID: String? = WindowEligibility.ownBundleID,
                handler: @escaping (PlatformEvent) -> Void) {
        self.queue = queue
        self.handler = handler
        self.apps = apps
        self.mouse = mouse
        self.ownBundleID = ownBundleID
        self.hub = AXObserverHub(registrar: registrar, scheduler: scheduler) { [weak self] e in self?.deliver(e) }
    }

    private func deliver(_ event: PlatformEvent) {
        queue.async { [handler] in handler(event) }
    }

    private func shouldObserve(_ app: AppInfo) -> Bool {
        app.activationPolicy == .regular && (ownBundleID == nil || app.bundleID != ownBundleID)
    }

    /// An app that wasn't ready, or not yet `.regular`, at launch gets another try.
    func observeIfNeeded(pid: pid_t) {
        if let app = apps.application(pid: pid), shouldObserve(app) { hub.observe(pid: pid) }
    }

    /// Call on the main thread.
    public func start() {
        for app in apps.runningApplications() where shouldObserve(app) { hub.observe(pid: app.pid) }

        let ws = NSWorkspace.shared.notificationCenter
        func pid(_ n: Notification) -> pid_t? {
            (n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.processIdentifier
        }
        func observe(_ name: Notification.Name, _ body: @escaping (PlatformEvents, Notification) -> Void) {
            tokens.append(ws.addObserver(forName: name, object: nil, queue: nil) { [weak self] n in
                if let self { body(self, n) }
            })
        }
        observe(NSWorkspace.didLaunchApplicationNotification) { me, n in
            guard let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  let info = SystemAppProvider.info(app) else { return }
            if me.shouldObserve(info) { me.hub.observe(pid: info.pid) }
            me.deliver(.appLaunched(info.pid, bundleID: info.bundleID))
        }
        observe(NSWorkspace.didTerminateApplicationNotification) { me, n in
            guard let p = pid(n) else { return }
            me.hub.stopObserving(pid: p)
            me.deliver(.appTerminated(p))
        }
        observe(NSWorkspace.didHideApplicationNotification) { me, n in
            if let p = pid(n) { me.deliver(.appHidden(p)) }
        }
        observe(NSWorkspace.didUnhideApplicationNotification) { me, n in
            if let p = pid(n) { me.observeIfNeeded(pid: p); me.deliver(.appShown(p)) }
        }
        observe(NSWorkspace.didActivateApplicationNotification) { me, n in
            if let p = pid(n) { me.observeIfNeeded(pid: p); me.deliver(.appActivated(p)) }
        }
        observe(NSWorkspace.activeSpaceDidChangeNotification) { me, _ in
            me.hub.rewatchAll() // windows on the new Space weren't listed at registration
            me.deliver(.activeSpaceChanged)
        }
        tokens.append(NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: nil) { [weak self] _ in
            self?.deliver(.screenParametersChanged)
        })
        mouse.start { [weak self] e in self?.deliver(e) }
    }

    public func stop() {
        for t in tokens {
            NSWorkspace.shared.notificationCenter.removeObserver(t)
            NotificationCenter.default.removeObserver(t)
        }
        tokens.removeAll()
        mouse.stop()
        for p in hub.observedPids { hub.stopObserving(pid: p) }
    }
}
