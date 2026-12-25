import AppKit
import ApplicationServices
import HyprPlatform
import os

/// Best-effort helper that, on a fresh install only, brings the main display up to a minimum number of
/// Desktops by opening Mission Control and pressing its "add Desktop" button via Accessibility.
/// Does not use private mutating APIs.
enum SpaceCreator {
    static let defaultDesktopCount = 5
    private static let log = Logger(subsystem: "dev.codesmith28.hyprmac", category: "spaces")

    /// The installer creates this empty file on a fresh install only.
    static var defaultMarker: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("hyprMac/create-desktops")
    }

    /// The marker is deleted before creating, so a failure never re-opens Mission Control at every login.
    static func createDesktopsIfRequested(marker: URL = SpaceCreator.defaultMarker,
                                          create: () -> Void = { SpaceCreator.ensureMinimumDesktops() }) {
        guard (try? FileManager.default.removeItem(at: marker)) != nil else { return }
        create()
    }

    static func ensureMinimumDesktops() {
        let provider = SkyLightSpaceProvider()
        let display = CGMainDisplayID()
        // Only the main display's own Desktops count (Desktop numbers are global across displays).
        guard let current = provider.spaceCount(display: display), current < defaultDesktopCount else { return }
        log.info("Creating desktops via Mission Control (have \(current), target \(defaultDesktopCount))")

        DispatchQueue.global(qos: .utility).async {
            let url = URL(fileURLWithPath: "/System/Applications/Mission Control.app")
            let config = NSWorkspace.OpenConfiguration()
            config.activates = false
            NSWorkspace.shared.openApplication(at: url, configuration: config)

            var count = current
            while count < defaultDesktopCount {
                // Re-queried on every try: the tree may be half built right after opening.
                let pressed: Bool? = poll {
                    guard let button = addButton(display: display),
                          AXUIElementPerformAction(button, kAXPressAction as CFString) == .success else { return nil }
                    return true
                }
                guard pressed != nil,
                      let now: Int = poll({ provider.spaceCount(display: display).flatMap { $0 > count ? $0 : nil } })
                else { break }
                count = now
            }

            // Escape only when Mission Control is up, so it never reaches the frontmost app.
            if !missionControlDisplays().isEmpty,
               let src = CGEventSource(stateID: .hidSystemState),
               let down = CGEvent(keyboardEventSource: src, virtualKey: 53, keyDown: true),
               let up = CGEvent(keyboardEventSource: src, virtualKey: 53, keyDown: false) {
                down.post(tap: .cghidEventTap)
                up.post(tap: .cghidEventTap)
            }

            log.info("Automatic desktop creation finished (\(count)/\(defaultDesktopCount))")
        }
    }

    private static func poll<T>(_ probe: () -> T?) -> T? {
        let end = Date().addingTimeInterval(3)
        repeat {
            if let value = probe() { return value }
            Thread.sleep(forTimeInterval: 0.1)
        } while Date() < end
        return nil
    }

    /// Mission Control's per-display groups; empty when it isn't open. Up to macOS 26 they sit in the
    /// Dock's "mc" group, on macOS 27 directly under WindowManager.
    private static func missionControlDisplays() -> [AXUIElement] {
        if let dock = application("com.apple.dock"),
           let mc = children(dock).first(where: { identifier($0) == "mc" }) {
            let found = children(mc).filter { identifier($0) == "mc.display" }
            if !found.isEmpty { return found }
        }
        guard let windowManager = application("com.apple.WindowManager") else { return [] }
        return children(windowManager).filter { identifier($0) == "mc.display" }
    }

    private static func addButton(display: CGDirectDisplayID) -> AXUIElement? {
        let displays = missionControlDisplays()
        let match = displays.first { (attribute($0, "AXDisplayID") as? NSNumber)?.uint32Value == display }
        guard let root = match ?? (displays.count == 1 ? displays.first : nil),
              let spaces = children(root).first(where: { identifier($0) == "mc.spaces" }) else { return nil }
        return children(spaces).first { identifier($0) == "mc.spaces.add" }
    }

    private static func application(_ bundleID: String) -> AXUIElement? {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first
            .map { AXUIElementCreateApplication($0.processIdentifier) }
    }

    private static func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value
    }

    private static func identifier(_ element: AXUIElement) -> String? {
        attribute(element, kAXIdentifierAttribute as String) as? String
    }

    private static func children(_ element: AXUIElement) -> [AXUIElement] {
        attribute(element, kAXChildrenAttribute as String) as? [AXUIElement] ?? []
    }
}
