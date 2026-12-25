import CoreGraphics
import Foundation
import HyprPlatform

/// Configurable shortcuts (`config.keys`) and app rules (`config.rules`).
extension Coordinator {

    /// (Re-)registers the throw / toggle-float hotkeys and the switch-key tap for `keys`, applies the
    /// switch modifiers to the throw's native-shortcut fallback, and warns when `keys.switch` doesn't
    /// match the user's native shortcut. Called from `applyConfig` (start and every successful reload)
    /// on `queue`; the registration itself runs on the main thread.
    func bindInput(_ keys: KeyBindings) {
        dispatchPrecondition(condition: .onQueue(queue))
        guard running else { return }
        mover.fallbackSwitchFlags = keys.switchModifiers.cgFlags
        // A chord macOS already owns is not registered; the user is told instead (never crash, never touch settings).
        let conflicts = ShortcutConflicts.find(in: keys, system: deps.nativeShortcuts?.enabledChords() ?? [])
        var effective = keys
        effective.suppressedIDs = Set(conflicts.map(\.id))
        for c in conflicts {
            logger.error("\(c.message, privacy: .public)")
            EventLog.shared.emit("shortcut_conflict", ["action": c.action, "chord": c.chord, "macos": c.system])
        }
        deps.onMain { [self] in
            deps.hotkeys.onAction = { [weak self] action in self?.perform(action) }
            deps.hotkeys.onToggleFloat = { [weak self] in self?.toggleFocusedFloat() }
            deps.hotkeys.onCenterWindow = { [weak self] in self?.centerFocusedWindow() }
            deps.hotkeys.onToggleFullscreen = { [weak self] in self?.toggleFocusedFullscreen() }
            deps.hotkeys.onFocusDirection = { [weak self] dir in self?.focus(direction: dir) }
            deps.hotkeys.onMoveDirection = { [weak self] dir in self?.move(direction: dir) }
            deps.hotkeys.onMoveDesktop = { [weak self] n in self?.moveCurrentDesktop(to: n) }
            deps.hotkeys.onWindowSwitcher = { [weak self] backwards in
                guard let self, let trigger = keys.windowSwitcher else { return }
                delegate?.tiling(self, didPressSwitcher: trigger, backwards: backwards)
            }
            let failed = deps.hotkeys.start(bindings: effective) { [weak self] n in self?.throwFocusedWindow(toSpace: n) }
            var unavailable: [String] = []
            if !failed.isEmpty {
                logger.error("\(keys.throwModifiers.symbols) hotkeys unavailable for digits \(failed)")
                unavailable.append("\(keys.throwModifiers.symbols)\(failed.map(String.init).joined(separator: "/"))")
            }
            if deps.hotkeys.toggleFloatFailed {
                logger.error("\(keys.toggleFloat.display) hotkey unavailable")
                unavailable.append(keys.toggleFloat.display)
            }
            unavailable.append(contentsOf: deps.hotkeys.failedShortcuts)
            let spaceKeysOK = deps.spaceKeys.start(modifiers: keys.switchModifiers.cgFlags,
                                                   onSwitch: { [weak self] n in self?.spaceKeyPressed(n) })
            updateSpaceKeysRunningMirror(spaceKeysOK)
            if !spaceKeysOK {
                logger.error("space key observer unavailable; missing-space notices disabled")
            }
            unavailable.append(contentsOf: conflicts.map(\.message))
            if !unavailable.isEmpty { notify(.hotkeysUnavailable(unavailable.joined(separator: ", "))) }
        }
        checkSwitchShortcut(keys.switchModifiers)
    }

    public func retrySpaceKeyObserver() {
        queue.async { [self] in
            guard running else { return }
            let mods = currentConfig.keys.switchModifiers.cgFlags
            deps.onMain { [self] in
                guard !deps.spaceKeys.isRunning else {
                    updateSpaceKeysRunningMirror(true)
                    return
                }
                let ok = deps.spaceKeys.start(modifiers: mods,
                                              onSwitch: { [weak self] n in self?.spaceKeyPressed(n) })
                updateSpaceKeysRunningMirror(ok)
                if ok {
                    logger.info("space key observer started")
                    stateChanged()
                }
            }
        }
    }

    /// The throw posts the native shortcut's real modifiers, but the missing-Desktop notice listens
    /// for `keys.switch`: tell the user when no enabled "Switch to Desktop N" shortcut uses them.
    private func checkSwitchShortcut(_ configured: KeyModifiers) {
        guard let shortcuts = deps.nativeShortcuts else { return }
        let native = shortcuts.enabledModifiers().values
        guard !native.contains(configured.cgFlags) else { return }
        let names = Set(native.map { KeyModifiers(cgFlags: $0).symbols }).sorted()
        EventLog.shared.emit("switch_shortcut_mismatch", ["configured": configured.symbols, "native": names])
        notify(.switchShortcutMismatch(configured: configured.symbols, native: names))
    }

    /// `rules.ignore` hides apps from discovery (never tiled, never moved). `rules.float` is applied
    /// in `reconcileNow` through `ruleFloatPids()`, as an automatic decision the ⌥⇧F override beats
    /// (unlike the built-in float list, which ⌥⇧F never overrides).
    func applyRules(_ rules: AppRules) {
        discovery.configuration.ignoreBundleIDs = Set(rules.ignore)
        let titles = TitleMatcher(rules.ignoreTitle)
        if titles != discovery.configuration.ignoreTitles { discovery.resetTitleDecisions() }
        discovery.configuration.ignoreTitles = titles
        if !titles.rejected.isEmpty || !rules.floatTitle.isEmpty && !rules.floatTitleMatcher.rejected.isEmpty {
            logger.error("rules: title pattern(s) the system regex engine rejected: \((titles.rejected + rules.floatTitleMatcher.rejected).joined(separator: ", "), privacy: .public)")
        }
    }

    /// Running apps whose bundle id is in `rules.float`.
    func ruleFloatPids() -> Set<pid_t> {
        let float = Set(currentConfig.rules.float)
        guard !float.isEmpty else { return [] }
        return Set(deps.apps.runningApplications().compactMap { app in
            app.bundleID.flatMap { float.contains($0) ? app.pid : nil }
        })
    }

    /// True when `pid` belongs to an app in `rules.ignore` (hotkeys never act on it).
    func isIgnored(pid: pid_t) -> Bool {
        let ignore = discovery.configuration.ignoreBundleIDs
        guard !ignore.isEmpty, let app = deps.apps.runningApplications().first(where: { $0.pid == pid }),
              let bundle = app.bundleID else { return false }
        return ignore.contains(bundle)
    }

    /// True when `window`'s current title matches `rules.ignore_title` (hotkeys never move it).
    func isIgnoredByTitle(_ window: HyprPlatform.WindowRef) -> Bool {
        let matcher = discovery.configuration.ignoreTitles
        guard !matcher.isEmpty, let title = (try? deps.ax.facts(of: window))?.title, !title.isEmpty else { return false }
        return matcher.matches(title)
    }
}
