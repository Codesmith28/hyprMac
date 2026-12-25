import CoreGraphics
import Foundation
import HyprKit
import HyprPlatform

/// The plain-text report behind `--doctor`, SIGUSR1 and "Copy Diagnostics".
struct DoctorReport {
    var version: String
    var macOS: String
    var architecture: String
    /// "Running" or why it isn't; nil when the app isn't running, so there is no live state to report.
    var tiling: String?
    var snapshot: SystemSnapshot
    var displays: Int
    var desktops: Int?
    var launchAtLogin: String
    var configPath: String
    /// nil when the config loads.
    var configProblem: String?
    var dockCarry: Bool
    var desktopMoving: Bool

    var text: String {
        // Permissions read by a process started from a terminal are the terminal's, not hyprMac's.
        let live: [NotificationAction] = [.accessibility, .inputMonitoring]
        let rows = Diagnostics.rows(snapshot).filter { row in
            guard row.ok != nil else { return false }
            return tiling != nil || !live.contains { $0 == row.action }
        }
        var lines = [
            "hyprMac \(version)",
            "macOS \(macOS), \(architecture)",
            "Tiling: \(tiling ?? "unknown, the app isn't running")",
        ]
        lines += rows.map(\.text)
        lines += [
            "Displays: \(displays)",
            "Desktops: \(desktops.map(String.init) ?? "unavailable")",
            "Launch at login: \(launchAtLogin)",
            "Config: \(configPath)",
            "Config loads: \(configProblem.map { "no, \($0)" } ?? "yes")",
            "Dock carry: \(dockCarry ? "available" : "unavailable")",
            "Desktop moving: \(desktopMoving ? "available" : "unavailable")",
        ]
        return lines.joined(separator: "\n") + "\n"
    }

    static var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
    }

    /// Live values. `appRunning` is false for `hyprMac --doctor`, which has no controller to ask.
    static func current(configURL: URL, appRunning: Bool, controller: TilingController? = nil,
                        inputMonitoringRequested: Bool = false) -> DoctorReport {
        let store = ConfigStore(path: configURL)
        var problem: String?
        if case let .failedKeptPrevious(message, _) = store.load() { problem = message }
        let snapshot = SystemSnapshot.current(keys: controller?.keyBindings ?? store.current.keys,
                                              spaceKeyObserverRunning: controller?.isSpaceKeyObserverRunning ?? false,
                                              inputMonitoringRequested: inputMonitoringRequested)
        let displays = SystemDisplayProvider().displays()
        let login = LoginItem()
        #if arch(arm64)
        let architecture = "arm64"
        #else
        let architecture = "x86_64"
        #endif
        let tiling = StatusMenu.pauseText(started: controller != nil, reason: controller?.pauseReason) ?? "Running"
        return DoctorReport(
            version: appVersion,
            macOS: ProcessInfo.processInfo.operatingSystemVersionString,
            architecture: architecture,
            tiling: appRunning ? tiling : nil,
            snapshot: snapshot,
            displays: displays.count,
            desktops: SkyLightSpaceProvider().desktopCount(displays: displays.map(\.id)),
            launchAtLogin: login.isAvailable ? (login.isEnabled ? "on" : "off") : "no LaunchAgent installed",
            configPath: configURL.path,
            configProblem: problem,
            dockCarry: DockWindowCarrier().isAvailable,
            desktopMoving: SkyLightDesktopReorderer().isAvailable)
    }
}
