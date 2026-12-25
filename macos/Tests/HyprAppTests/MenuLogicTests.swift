import CoreGraphics
import Foundation
import Testing
import HyprKit
import HyprPlatform
@testable import HyprApp

struct MenuLogicTests {
    @Test func settingsPersistInTheStateStore() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("hm-settings-\(UUID().uuidString)/state.json")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let s = AppSettings(store: AppStateStore(path: url))
        #expect(s.paused == false)
        #expect(s.osdPopupOverride == nil)
        #expect(s.osdEnabled(configDefault: false) == false)
        s.paused = true
        s.osdPopupOverride = true
        let again = AppSettings(store: AppStateStore(path: url))
        #expect(again.paused)
        #expect(again.osdPopupOverride == true)
        #expect(again.osdEnabled(configDefault: false)) // override beats the config default
        again.osdPopupOverride = nil
        #expect(AppSettings(store: AppStateStore(path: url)).osdPopupOverride == nil)
    }

    private func temporarySettings() -> (AppSettings, URL) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("hm-settings-\(UUID().uuidString)")
        return (AppSettings(store: AppStateStore(path: dir.appendingPathComponent("state.json"))), dir)
    }

    @Test func onlyTheUsersOwnPauseIsRemembered() {
        let (s, dir) = temporarySettings()
        defer { try? FileManager.default.removeItem(at: dir) }
        s.rememberPause(.user)
        #expect(s.paused)
        s.rememberPause(nil) // resumed with the hotkey
        #expect(!s.paused)
        s.rememberPause(.stageManager)
        #expect(!s.paused)
    }

    @Test func osdToggleGoesBackToFollowingTheConfig() {
        let (s, dir) = temporarySettings()
        defer { try? FileManager.default.removeItem(at: dir) }
        s.toggleOSD(configDefault: true)
        #expect(s.osdPopupOverride == false)
        s.toggleOSD(configDefault: true)
        #expect(s.osdPopupOverride == nil)
    }

    @Test func pauseRowSaysWhy() {
        #expect(StatusMenu.pauseText(started: false, reason: nil) == "Waiting for Accessibility")
        #expect(StatusMenu.pauseText(started: true, reason: .user) == "Paused by you")
        #expect(StatusMenu.pauseText(started: true, reason: .stageManager) == "Paused: Stage Manager is on")
        #expect(StatusMenu.pauseText(started: true, reason: nil) == nil)
    }

    @Test func focusedRowSaysWhetherAndWhyItFloats() {
        func text(_ app: String?, _ reason: FloatReason?) -> String? {
            StatusMenu.focusedText(FocusedWindowStatus(app: app, floating: reason))
        }
        #expect(StatusMenu.focusedText(nil) == nil)
        #expect(text("Safari", nil) == "Safari: tiled")
        #expect(text(nil, nil) == "Window: tiled")
        #expect(text("Notes", .user) == "Notes: floating (your choice)")
        #expect(text("Notes", .small) == "Notes: floating (small window)")
        #expect(text("Notes", .appRule) == "Notes: floating (app rule)")
        #expect(text("Notes", .titleRule) == "Notes: floating (title rule)")
        #expect(text("Notes", .fights) == "Notes: floating (kept moving away)")
        #expect(text("Notes", .notTileable) == "Notes: floating (dialog or fixed size)")
    }

    @Test func failedMovesAlwaysSayWhy() {
        final class Spy: NoticePosting {
            var bodies: [String] = []
            func post(title: String, body: String, id: String, action: NotificationAction?) { bodies.append(body) }
        }
        let spy = Spy()
        let presenter = NoticePresenter(notifier: spy, osd: OSDNotifier(), osdEnabled: { true })
        presenter.present(.throwFailed(requested: 2, reason: "throw reason"))
        presenter.present(.desktopMoveFailed(requested: 3, reason: "move reason"))
        #expect(spy.bodies == ["throw reason", "move reason"])
    }

    @Test func desktopsAreCreatedOnlyOnceAndOnlyWithTheMarker() throws {
        let marker = FileManager.default.temporaryDirectory.appendingPathComponent("hm-marker-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: marker) }
        var runs = 0
        func launch() {
            SpaceCreator.createDesktopsIfRequested(marker: marker) {
                #expect(!FileManager.default.fileExists(atPath: marker.path)) // deleted first
                runs += 1
            }
        }
        launch()
        #expect(runs == 0)
        try Data().write(to: marker)
        launch()
        launch()
        #expect(runs == 1)
    }

    @Test func doctorReportLeavesOutLiveStateWhenTheAppIsNotRunning() {
        var report = DoctorReport(
            version: "1.2.3", macOS: "Version 27.0", architecture: "arm64", tiling: "Paused by you",
            snapshot: SystemSnapshot(accessibility: true, inputMonitoring: false, stageManagerOff: true,
                                     switchShortcutMatches: true),
            displays: 2, desktops: 7, launchAtLogin: "off", configPath: "/tmp/init.lua", configProblem: nil,
            dockCarry: true, desktopMoving: false)
        #expect(report.text == """
        hyprMac 1.2.3
        macOS Version 27.0, arm64
        Tiling: Paused by you
        ✓ Accessibility
        ✗ Input Monitoring
        ✓ Stage Manager off
        ✓ Displays have separate Spaces
        ✓ Desktop switch shortcuts (⌥1–⌥9)
        Displays: 2
        Desktops: 7
        Launch at login: off
        Config: /tmp/init.lua
        Config loads: yes
        Dock carry: available
        Desktop moving: unavailable

        """)
        report.tiling = nil
        report.desktops = nil
        report.configProblem = "init.lua:3: bad"
        #expect(report.text.contains("Tiling: unknown, the app isn't running\n✓ Stage Manager off\n"))
        #expect(!report.text.contains("Accessibility"))
        #expect(report.text.contains("Desktops: unavailable"))
        #expect(report.text.contains("Config loads: no, init.lua:3: bad"))
    }

    @Test func diagnosticsRows() {
        let partial = SystemSnapshot(accessibility: true, inputMonitoring: false, stageManagerOff: true,
                                     switchShortcutMatches: false, displaysHaveSeparateSpaces: false,
                                     missingSwitchDigits: [1, 2, 3, 4])
        let rows = Diagnostics.rows(partial)
        #expect(rows.map(\.text) == [
            "✓ Accessibility",
            "✗ Input Monitoring",
            "✓ Stage Manager off",
            "✗ Displays have separate Spaces",
            "✗ Set Desktop shortcuts (⌥1–⌥4)",
            "Disable special characters…",
        ])
        #expect(rows.map(\.action) == [
            .accessibility,
            .inputMonitoring,
            .stageManager,
            .separateSpaces,
            .keyboardShortcuts,
            .inputSources,
        ])
        #expect(rows.last?.ok == nil)

        let allGood = SystemSnapshot(accessibility: true, inputMonitoring: true, stageManagerOff: true,
                                     switchShortcutMatches: true)
        let okRows = Diagnostics.rows(allGood)
        #expect(okRows.map(\.text) == [
            "✓ Accessibility",
            "✓ Input Monitoring",
            "✓ Stage Manager off",
            "✓ Displays have separate Spaces",
            "✓ Desktop switch shortcuts (⌥1–⌥9)",
            "Disable special characters…",
        ])

        let unpopulatedFalse = SystemSnapshot(accessibility: true, inputMonitoring: true, stageManagerOff: true,
                                              switchShortcutMatches: false)
        #expect(Diagnostics.rows(unpopulatedFalse)[4] ==
                DiagnosticRow(title: "Set Desktop shortcuts (⌥1–⌥9)", ok: false, action: .keyboardShortcuts))

        let requested = SystemSnapshot(accessibility: true, inputMonitoring: false, stageManagerOff: true,
                                       switchShortcutMatches: true, inputMonitoringRequested: true)
        #expect(Diagnostics.rows(requested)[1] ==
                DiagnosticRow(title: "Input Monitoring (relaunch to apply)", ok: false, action: .inputMonitoring))
    }

    @Test func formatDigitRangesCompactsMissingDigits() {
        #expect(Diagnostics.formatDigitRanges([1, 2, 3, 4], modifiers: .option) == "⌥1–⌥4")
        #expect(Diagnostics.formatDigitRanges([1, 3, 4, 5], modifiers: .option) == "⌥1, ⌥3–⌥5")
        #expect(Diagnostics.formatDigitRanges([1, 3, 4, 5, 9], modifiers: .option) == "⌥1, ⌥3–⌥5, ⌥9")
        #expect(Diagnostics.formatDigitRanges([2], modifiers: .option) == "⌥2")
        #expect(Diagnostics.formatDigitRanges([5, 3, 4, 3, 1], modifiers: [.control, .option]) == "⌃⌥1, ⌃⌥3–⌃⌥5")
        #expect(Diagnostics.formatDigitRanges([], modifiers: .option) == "")
    }

    @Test func systemSnapshotComputesMissingDigitsAndSeparateSpaces() {
        final class StubSystemState: SystemStateQuery {
            var isStageManagerEnabled: Bool
            var displaysHaveSeparateSpaces: Bool
            var isRectangleRunning: Bool = false
            init(stageManager: Bool, separateSpaces: Bool) {
                self.isStageManagerEnabled = stageManager
                self.displaysHaveSeparateSpaces = separateSpaces
            }
        }
        let native = FakeNativeSwitchShortcuts([
            1: KeyModifiers.option.cgFlags,
            2: KeyModifiers.control.cgFlags,
            5: KeyModifiers.option.cgFlags,
            9: KeyModifiers.option.cgFlags,
        ])
        let state = StubSystemState(stageManager: true, separateSpaces: false)
        let snap = SystemSnapshot.current(keys: .defaults, systemState: state, native: native,
                                          spaceKeyObserverRunning: true, inputMonitoringRequested: true)
        #expect(snap.inputMonitoring == true)
        #expect(snap.inputMonitoringRequested == true)
        #expect(snap.stageManagerOff == false)
        #expect(snap.displaysHaveSeparateSpaces == false)
        #expect(snap.switchShortcutMatches == true)
        #expect(snap.missingSwitchDigits == [2, 3, 4, 6, 7, 8])
        #expect(snap.switchModifiers == .option)
    }

    @Test func switchShortcutMatchUsesNativeModifiers() {
        let native = FakeNativeSwitchShortcuts([1: KeyModifiers.option.cgFlags])
        #expect(native.matches([.option]))
        #expect(!native.matches([.control]))
        #expect(!FakeNativeSwitchShortcuts().matches([.option]))
    }

    @Test func osdDisplayPicksWindowDisplayThenMouse() {
        // Primary 1000x800 at origin, a second display to its right. AppKit coordinates (bottom-left).
        let screens = [CGRect(x: 0, y: 0, width: 1000, height: 800), CGRect(x: 1000, y: 0, width: 1000, height: 800)]
        let mouseOnFirst = CGPoint(x: 10, y: 10)
        // AX frame (top-left origin) on the second display.
        #expect(OSDDisplay.screenIndex(axFrame: CGRect(x: 1200, y: 100, width: 300, height: 200),
                                       screenFrames: screens, primaryHeight: 800, mouse: mouseOnFirst) == 1)
        // Centre off every display: largest overlap wins.
        #expect(OSDDisplay.screenIndex(axFrame: CGRect(x: 900, y: 100, width: 300, height: 200),
                                       screenFrames: screens, primaryHeight: 800, mouse: CGPoint(x: 1500, y: 10)) == 1)
        // No window: mouse display.
        #expect(OSDDisplay.screenIndex(axFrame: nil, screenFrames: screens, primaryHeight: 800,
                                       mouse: CGPoint(x: 1500, y: 10)) == 1)
        #expect(OSDDisplay.screenIndex(axFrame: nil, screenFrames: screens, primaryHeight: 800, mouse: mouseOnFirst) == 0)
        // Bottom-left vs top-left: a window at the AX top of the primary is on the primary.
        #expect(OSDDisplay.screenIndex(axFrame: CGRect(x: 10, y: 10, width: 100, height: 100),
                                       screenFrames: screens, primaryHeight: 800, mouse: CGPoint(x: 1500, y: 10)) == 0)
    }

    @Test func notificationActionsRoundTripAndMapToPanes() {
        let all: [NotificationAction] = [
            .accessibility, .inputMonitoring, .keyboardShortcuts,
            .inputSources, .stageManager, .separateSpaces, .config,
        ]
        for a in all {
            #expect(NotificationAction(userInfo: [NotificationAction.userInfoKey: a.rawValue]) == a)
            #expect(NotificationAction(rawValue: a.rawValue) == a)
        }
        #expect(NotificationAction.accessibility.settingsURL?.absoluteString ==
                "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
        #expect(NotificationAction.inputMonitoring.settingsURL?.absoluteString ==
                "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent")
        #expect(NotificationAction.keyboardShortcuts.settingsURL?.absoluteString ==
                "x-apple.systempreferences:com.apple.Keyboard-Settings.extension?Shortcuts")
        #expect(NotificationAction.inputSources.settingsURL?.absoluteString ==
                "x-apple.systempreferences:com.apple.Keyboard-Settings.extension?InputSources")
        #expect(NotificationAction.stageManager.settingsURL?.absoluteString ==
                "x-apple.systempreferences:com.apple.Desktop-Settings.extension?StageManager")
        #expect(NotificationAction.separateSpaces.settingsURL?.absoluteString ==
                "x-apple.systempreferences:com.apple.Desktop-Settings.extension?MissionControl")
        #expect(NotificationAction.config.settingsURL == nil)
        #expect(NotificationAction(userInfo: ["action": "bogus"]) == nil)
    }

    @Test func loginItemParsesAndCallsLaunchctl() throws {
        let out = "disabled services = {\n\t\"com.other\" => enabled\n\t\"dev.codesmith28.hyprmac\" => disabled\n}\n"
        #expect(LoginItem.isDisabled(printDisabledOutput: out, label: "dev.codesmith28.hyprmac"))
        #expect(!LoginItem.isDisabled(printDisabledOutput: out, label: "com.other"))
        #expect(!LoginItem.isDisabled(printDisabledOutput: "", label: "dev.codesmith28.hyprmac"))

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("hm-login-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let plist = dir.appendingPathComponent("a.plist")
        var calls: [[String]] = []
        let item = LoginItem(plist: plist, uid: 501) { args in calls.append(args); return (0, out) }
        #expect(!item.isAvailable)
        #expect(!item.setEnabled(false)) // no agent: nothing to toggle
        #expect(calls.isEmpty)
        try Data().write(to: plist)
        #expect(item.isAvailable)
        #expect(!item.isEnabled)
        #expect(item.setEnabled(true))
        #expect(calls.last == ["enable", "gui/501/dev.codesmith28.hyprmac"])
        #expect(item.setEnabled(false))
        #expect(calls.last == ["disable", "gui/501/dev.codesmith28.hyprmac"])
    }

    @Test func logCommandText() {
        #expect(AppDelegate.logCommand == "log stream --level info --predicate 'subsystem == \"dev.codesmith28.hyprmac\"'")
    }
}
