import ApplicationServices
import CoreGraphics
import HyprKit
import HyprPlatform

/// What the Status submenu reports. Gathering is separate from presenting so the presentation is testable.
struct SystemSnapshot: Equatable {
    var accessibility: Bool
    var inputMonitoring: Bool
    var stageManagerOff: Bool
    var switchShortcutMatches: Bool
    var displaysHaveSeparateSpaces: Bool = true
    var missingSwitchDigits: [Int] = []
    var switchModifiers: KeyModifiers = .option
    var inputMonitoringRequested: Bool = false

    /// Live values. Reuses the platform's system-state and native-shortcut readers.
    static func current(keys: KeyBindings,
                        systemState: SystemStateQuery = SystemStateReader(),
                        native: NativeSwitchShortcuts = SystemNativeSwitchShortcuts(),
                        spaceKeyObserverRunning: Bool = false,
                        inputMonitoringRequested: Bool = false) -> SystemSnapshot {
        let enabled = native.enabledModifiers()
        let targetFlags = keys.switchModifiers.cgFlags
        let missing = keys.switchModifiers.isEmpty
            ? []
            : (1...9).filter { enabled[$0] != targetFlags }
        return SystemSnapshot(accessibility: AXIsProcessTrusted(),
                              inputMonitoring: CGPreflightListenEventAccess() || spaceKeyObserverRunning,
                              stageManagerOff: !systemState.isStageManagerEnabled,
                              switchShortcutMatches: enabled.values.contains(targetFlags),
                              displaysHaveSeparateSpaces: systemState.displaysHaveSeparateSpaces,
                              missingSwitchDigits: missing,
                              switchModifiers: keys.switchModifiers,
                              inputMonitoringRequested: inputMonitoringRequested)
    }
}

struct DiagnosticRow: Equatable {
    let title: String
    /// `nil` for informational action rows that shouldn't show ✓ / ✗.
    let ok: Bool?
    let action: NotificationAction?

    init(title: String, ok: Bool? = nil, action: NotificationAction? = nil) {
        self.title = title
        self.ok = ok
        self.action = action
    }

    /// "✓ Accessibility" / "✗ Accessibility" / "Disable special characters…".
    var text: String {
        guard let ok else { return title }
        return (ok ? "✓ " : "✗ ") + title
    }
}

enum Diagnostics {
    static func rows(_ s: SystemSnapshot) -> [DiagnosticRow] {
        let inputTitle = !s.inputMonitoring && s.inputMonitoringRequested
            ? "Input Monitoring (relaunch to apply)"
            : "Input Monitoring"
        return [
            DiagnosticRow(title: "Accessibility", ok: s.accessibility, action: .accessibility),
            DiagnosticRow(title: inputTitle, ok: s.inputMonitoring, action: .inputMonitoring),
            DiagnosticRow(title: "Stage Manager off", ok: s.stageManagerOff, action: .stageManager),
            DiagnosticRow(title: "Displays have separate Spaces", ok: s.displaysHaveSeparateSpaces, action: .separateSpaces),
            switchShortcutRow(s),
            DiagnosticRow(title: "Disable special characters…", ok: nil, action: .inputSources),
        ]
    }

    private static func switchShortcutRow(_ s: SystemSnapshot) -> DiagnosticRow {
        let prefix = s.switchModifiers.symbols
        let allRange = "\(prefix)1–\(prefix)9"
        if !s.missingSwitchDigits.isEmpty {
            let missing = formatDigitRanges(s.missingSwitchDigits, modifiers: s.switchModifiers)
            return DiagnosticRow(title: "Set Desktop shortcuts (\(missing))", ok: false, action: .keyboardShortcuts)
        }
        if s.switchShortcutMatches {
            let title = s.switchModifiers.isEmpty
                ? "Desktop switch shortcut matches keys.switch"
                : "Desktop switch shortcuts (\(allRange))"
            return DiagnosticRow(title: title, ok: true, action: .keyboardShortcuts)
        }
        let title = s.switchModifiers.isEmpty
            ? "Desktop switch shortcut matches keys.switch"
            : "Set Desktop shortcuts (\(allRange))"
        return DiagnosticRow(title: title, ok: false, action: .keyboardShortcuts)
    }

    /// Formats digit indices as compact ranges prefixed with the switch modifier symbol
    /// (e.g. `[1, 2, 3, 4]` → `"⌥1–⌥4"`, `[1, 3, 4, 5, 9]` → `"⌥1, ⌥3–⌥5, ⌥9"`).
    /// Returns an empty string when `digits` is empty.
    static func formatDigitRanges(_ digits: [Int], modifiers: KeyModifiers = .option) -> String {
        let prefix = modifiers.symbols
        let sorted = Array(Set(digits)).sorted()
        guard let first = sorted.first else { return "" }
        var ranges: [String] = []
        var start = first
        var end = first
        for digit in sorted.dropFirst() {
            if digit == end + 1 {
                end = digit
            } else {
                ranges.append(start == end ? "\(prefix)\(start)" : "\(prefix)\(start)–\(prefix)\(end)")
                start = digit
                end = digit
            }
        }
        ranges.append(start == end ? "\(prefix)\(start)" : "\(prefix)\(start)–\(prefix)\(end)")
        return ranges.joined(separator: ", ")
    }
}
