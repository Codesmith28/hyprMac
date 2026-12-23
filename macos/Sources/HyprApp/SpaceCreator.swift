import AppKit
import ApplicationServices
import HyprPlatform
import os

/// Best-effort helper that ensures a minimum number of user Spaces (desktops) exist
/// on startup by opening Mission Control and pressing the Dock's "add desktop" button
/// via Accessibility. Does not use private mutating APIs.
enum SpaceCreator {
    static let defaultDesktopCount = 5
    private static let log = Logger(subsystem: "dev.codesmith28.hyprmac", category: "spaces")

    static func ensureMinimumDesktops(_ targetCount: Int = defaultDesktopCount) {
        let provider = SkyLightSpaceProvider()
        guard provider.isNativeSpacesAvailable else { return }
        let mainDisplay = CGMainDisplayID()
        guard let current = provider.spaceCount(display: mainDisplay), current < targetCount else { return }
        let needed = targetCount - current
        log.info("Creating \(needed) desktop(s) via Mission Control (have \(current), target \(targetCount))")

        DispatchQueue.global(qos: .utility).async {
            guard let dockApp = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first else {
                log.debug("Dock process not found; skipping automatic desktop creation")
                return
            }

            let mcURL = URL(fileURLWithPath: "/System/Applications/Mission Control.app")
            guard FileManager.default.fileExists(atPath: mcURL.path) else {
                log.debug("Mission Control.app not found; skipping automatic desktop creation")
                return
            }

            let config = NSWorkspace.OpenConfiguration()
            config.activates = false
            NSWorkspace.shared.openApplication(at: mcURL, configuration: config)
            Thread.sleep(forTimeInterval: 0.7)

            let dockElement = AXUIElementCreateApplication(dockApp.processIdentifier)
            var created = 0
            for _ in 0..<needed {
                guard let addButton = findAddDesktopButton(in: dockElement) else {
                    log.debug("Could not locate Mission Control add-desktop button after creating \(created)")
                    break
                }
                let result = AXUIElementPerformAction(addButton, kAXPressAction as CFString)
                if result == .success {
                    created += 1
                    Thread.sleep(forTimeInterval: 0.35)
                } else {
                    log.debug("AXPress on add-desktop button failed: \(result.rawValue)")
                    break
                }
            }

            // Dismiss Mission Control by pressing Escape.
            if let src = CGEventSource(stateID: .hidSystemState),
               let down = CGEvent(keyboardEventSource: src, virtualKey: 53, keyDown: true),
               let up = CGEvent(keyboardEventSource: src, virtualKey: 53, keyDown: false) {
                down.post(tap: .cghidEventTap)
                up.post(tap: .cghidEventTap)
            }

            log.info("Automatic desktop creation finished (created \(created)/\(needed))")
        }
    }

    private static func findAddDesktopButton(in root: AXUIElement, depth: Int = 0) -> AXUIElement? {
        guard depth < 6 else { return nil }
        var roleValue: CFTypeRef?
        AXUIElementCopyAttributeValue(root, kAXRoleAttribute as CFString, &roleValue)
        let role = roleValue as? String

        if role == (kAXButtonRole as String) {
            var descValue: CFTypeRef?
            AXUIElementCopyAttributeValue(root, kAXDescriptionAttribute as CFString, &descValue)
            var titleValue: CFTypeRef?
            AXUIElementCopyAttributeValue(root, kAXTitleAttribute as CFString, &titleValue)
            var idValue: CFTypeRef?
            AXUIElementCopyAttributeValue(root, kAXIdentifierAttribute as CFString, &idValue)

            let desc = (descValue as? String ?? "").lowercased()
            let title = (titleValue as? String ?? "").lowercased()
            let ident = (idValue as? String ?? "").lowercased()
            if desc.contains("add desktop") || title.contains("add desktop") || ident.contains("add desktop") {
                return root
            }
        }

        var childrenValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(root, kAXChildrenAttribute as CFString, &childrenValue) == .success,
              let children = childrenValue as? [AXUIElement] else {
            return nil
        }

        for child in children {
            if let found = findAddDesktopButton(in: child, depth: depth + 1) {
                return found
            }
        }
        return nil
    }
}
