import Foundation
import HyprPlatform

/// What a `Coordinator` is built from: the system seams, the timing knobs, and the production wiring.
extension Coordinator {

    /// Everything the coordinator touches on the system, so tests can pass fakes.
    public struct Dependencies {
        public var ax: AXBackend
        public var windowServer: WindowServerQuery
        public var spaces: SpaceProvider
        public var displays: DisplayProvider
        public var apps: AppProvider
        public var systemState: SystemStateQuery
        public var poster: EventPoster
        public var hotkeys: ThrowHotkeys
        public var spaceKeys: SpaceKeyObserving
        /// Reads the native "Switch to Desktop N" shortcuts; nil = assume `keys.switch`.
        public var nativeShortcuts: NativeSwitchShortcuts?
        /// Cursor-position source for `focus_follows_mouse`; nil = feature unavailable.
        public var mouseMonitor: MouseMoveMonitoring?
        /// Has the Dock carry a thrown window; nil = titlebar drag only.
        public var carrier: WindowCarrier?
        /// Reorders Desktops; nil = feature unavailable.
        public var reorderer: DesktopReordering?
        public var clock: TimeSource
        /// Builds the platform event source; nil means "no live events" (tests drive `handle`).
        public var makeEvents: ((DispatchQueue, @escaping (PlatformEvent) -> Void) -> PlatformEvents)?
        /// Runs `block` on the main thread (tests run inline). Production must always hop
        /// asynchronously: delegate callbacks are delivered through it and may call back into
        /// the coordinator (e.g. read `isPaused`).
        public var onMain: (@escaping () -> Void) -> Void

        public init(ax: AXBackend, windowServer: WindowServerQuery, spaces: SpaceProvider,
                    displays: DisplayProvider, apps: AppProvider, systemState: SystemStateQuery,
                    poster: EventPoster, hotkeys: ThrowHotkeys, spaceKeys: SpaceKeyObserving,
                    nativeShortcuts: NativeSwitchShortcuts? = nil, mouseMonitor: MouseMoveMonitoring? = nil,
                    carrier: WindowCarrier? = nil, reorderer: DesktopReordering? = nil,
                    clock: TimeSource,
                    makeEvents: ((DispatchQueue, @escaping (PlatformEvent) -> Void) -> PlatformEvents)?,
                    onMain: @escaping (@escaping () -> Void) -> Void) {
            self.ax = ax; self.windowServer = windowServer; self.spaces = spaces
            self.displays = displays; self.apps = apps; self.systemState = systemState
            self.poster = poster; self.hotkeys = hotkeys; self.spaceKeys = spaceKeys
            self.nativeShortcuts = nativeShortcuts; self.mouseMonitor = mouseMonitor
            self.carrier = carrier; self.reorderer = reorderer
            self.clock = clock; self.makeEvents = makeEvents; self.onMain = onMain
        }
    }

    public struct Tuning {
        /// Coalescing window for bursts of events.
        public var debounce: TimeInterval = 0.03
        /// Delay after the user releases the mouse before snapping windows back.
        public var dragSettle: TimeInterval = 0.12
        /// A window that resizes itself away from its tile this many times within
        /// `fightWindow` seconds is treated as floating (prevents feedback loops).
        public var fightLimit = 3
        public var fightWindow: TimeInterval = 10
        /// Moved/resized notifications arriving this long after a drag ended (AX lags behind
        /// the mouse) are the user's drag, not the app fighting its tile.
        public var dragGrace: TimeInterval = 0.5
        /// How often a throw that hit a still-animating Space transition is retried.
        public var throwRetries = 3
        public init() {}
    }

    /// Production wiring.
    public static func live(configPath: URL, statePath: URL = AppStateStore.defaultPath,
                            appStateStore: AppStateStore? = nil) -> Coordinator {
        let deps = Dependencies(
            ax: SystemAXBackend(), windowServer: SystemWindowServerQuery(),
            spaces: SkyLightSpaceProvider(), displays: SystemDisplayProvider(), apps: SystemAppProvider(),
            systemState: SystemStateReader(), poster: SystemEventPoster(), hotkeys: HotkeyCenter(),
            spaceKeys: SpaceKeyObserver(), nativeShortcuts: SystemNativeSwitchShortcuts(),
            mouseMonitor: SystemMouseMoveMonitor(),
            carrier: DockWindowCarrier(), reorderer: SkyLightDesktopReorderer(),
            clock: SystemTimeSource(),
            makeEvents: { queue, handler in PlatformEvents(queue: queue, handler: handler) },
            onMain: { block in DispatchQueue.main.async(execute: block) })
        return Coordinator(deps: deps, configStore: ConfigStore(path: configPath), appStateStore: appStateStore ?? AppStateStore(path: statePath))
    }
}
