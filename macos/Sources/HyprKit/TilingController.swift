import Foundation
import HyprPlatform

/// What the app shell needs from the tiling machinery. Implemented by `Coordinator`.
public protocol TilingController: AnyObject {
    var isPaused: Bool { get }
    /// Why tiling is paused; nil while it runs. `.user` wins when both apply.
    var pauseReason: PauseReason? { get }
    /// The focused window as of the last layout pass, for the menu. Never waits for the coordinator.
    var focusedWindow: FocusedWindowStatus? { get }
    var osdPopup: Bool { get }
    /// Whether the Input Monitoring event tap for native Desktop switch keys is active.
    var isSpaceKeyObserverRunning: Bool { get }
    /// The live shortcuts (from the loaded config).
    var keyBindings: KeyBindings { get }
    var delegate: TilingControllerDelegate? { get set }
    func start()
    func stop()
    func setPaused(_ paused: Bool, reason: String?)
    /// Same as the menu item: pause when running, resume when paused (`keys.toggle_pause`).
    func togglePause()
    func retileAll()
    /// Flips the focused tile's split between side by side and stacked (`keys.rotate_split`, menu).
    func rotateFocusedSplit()
    func reloadConfig()
    /// Forgets every remembered floating / tiled choice and window frame.
    func forgetSavedWindowStates()
    /// Re-attempts starting the native Desktop switch key observer (e.g. after Input Monitoring becomes available).
    func retrySpaceKeyObserver()
    /// Takes the window switcher's snapshot; `done` runs on the main thread. Nil when switching isn't possible right now.
    func takeSwitcherSnapshot(_ done: @escaping (SwitcherSnapshot?) -> Void)
    /// Focuses what the user picked in the window switcher, showing its Desktop first.
    func focus(_ selection: SwitcherSelection)
}

public enum PauseReason: String, Equatable, Sendable {
    case user
    case stageManager
}

/// Why a window floats, for the menu.
public enum FloatReason: Equatable, Sendable {
    /// ⌥⇧F, or a choice remembered from an earlier window of the app.
    case user
    case small
    case appRule
    case titleRule
    /// It kept moving away from its tile.
    case fights
    /// Dialogs, panels, windows that can't be resized.
    case notTileable
}

public struct FocusedWindowStatus: Equatable, Sendable {
    public var app: String?
    /// nil when the window is tiled.
    public var floating: FloatReason?
    public init(app: String?, floating: FloatReason?) { self.app = app; self.floating = floating }
}

/// The target floating state when a window's state is toggled.
public enum WindowToggleState: String, Equatable, Sendable, CustomStringConvertible {
    case floating
    case tiled

    public var description: String { rawValue }
}

/// User-visible notices the shell turns into notifications / menu state.
public enum TilingNotice: Equatable {
    case missingSpace(requested: Int, count: Int)
    case throwFailed(requested: Int, reason: String)
    case configError(String)
    case configLoaded
    case stageManagerEnabled
    case conflictingApp(name: String)
    /// More than one display is connected but "Displays have separate Spaces" is off.
    case separateSpacesOff
    case permissionLost
    /// Some configured shortcuts could not be registered (another app owns them).
    case hotkeysUnavailable(String)
    /// `keys.switch` doesn't match any enabled native "Switch to Desktop N" shortcut.
    case switchShortcutMismatch(configured: String, native: [String])
    /// Active application window state toggled between floating and tiled.
    case windowStateToggled(app: String?, state: WindowToggleState)
    /// Focused window centered on the active display.
    case windowCentered(app: String?)
    /// Switched to Desktop / Workspace N.
    case spaceSwitched(toSpace: Int)
    /// Focused window thrown to Desktop / Workspace N.
    case windowThrown(app: String?, fromSpace: Int?, toSpace: Int)
    /// The whole Desktop moved from one position to another.
    case desktopMoved(from: Int, to: Int)
    case desktopMoveFailed(requested: Int, reason: String)
}

public protocol TilingControllerDelegate: AnyObject {
    func tiling(_ controller: TilingController, didPost notice: TilingNotice)
    func tilingStateChanged(_ controller: TilingController)
    /// Where the window being dragged would land (top-left coordinates); nil when it would snap back or the
    /// drag ended.
    func tiling(_ controller: TilingController, didPreviewDrop frame: CGRect?)
    /// The window switcher shortcut was pressed. On the main thread.
    func tiling(_ controller: TilingController, didPressSwitcher trigger: KeySpec, backwards: Bool)
}
