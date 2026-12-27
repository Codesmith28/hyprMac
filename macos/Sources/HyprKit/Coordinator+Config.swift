import Foundation
import HyprPlatform

/// Config loading, system-state checks (Stage Manager, Rectangle, separate Spaces) and how the
/// coordinator talks to its delegate.
extension Coordinator {

    func applyConfig(reload: Bool) {
        switch configStore.load() {
        case let .loaded(c), let .missingUsedDefaults(c):
            do {
                try engine.setConfig(c)
                applyRules(c.rules)
                logUnknownDisplays(deps.displays.displays())
                updateMouseMonitor()
                bindInput(c.keys)
                EventLog.shared.emit("config_loaded", ["inner": c.innerGap, "outer": c.outerGap])
                if reload { notify(.configLoaded) }
            } catch {
                EventLog.shared.emit("config_error", ["message": "engine rejected config"])
            }
        case let .failedKeptPrevious(message, kept):
            // A failed first load still needs working shortcuts (the previous = default config).
            if !reload { applyRules(kept.rules); bindInput(kept.keys) }
            logger.error("config error: \(message, privacy: .public)")
            EventLog.shared.emit("config_error", ["message": message])
            notify(.configError(message))
        }
    }

    func checkSystemState() {
        let sm = deps.systemState.isStageManagerEnabled
        if sm != stageManagerPaused {
            stageManagerPaused = sm
            updatePausedMirror()
            if sm {
                EventLog.shared.emit("paused", ["reason": "stage_manager"])
                notify(.stageManagerEnabled)
            }
            stateChanged()
        }
        if !warnedRectangle, deps.systemState.isRectangleRunning {
            warnedRectangle = true
            notify(.conflictingApp(name: "Rectangle"))
        }
        checkSeparateSpaces()
    }

    /// Once per run: several displays but "Displays have separate Spaces" is off.
    func checkSeparateSpaces() {
        guard !warnedSeparateSpaces,
              SeparateSpaces.shouldWarn(displaysHaveSeparateSpaces: deps.systemState.displaysHaveSeparateSpaces,
                                        displayCount: deps.displays.displays().count) else { return }
        warnedSeparateSpaces = true
        EventLog.shared.emit("separate_spaces_off")
        notify(.separateSpacesOff)
    }

    /// Never calls the delegate from `queue` (or from inside a `queue.sync`): the callback is
    /// handed to `deliveryQueue` and from there to `onMain`.
    func notify(_ notice: TilingNotice) {
        deliver { [weak self] in
            guard let self else { return }
            self.delegate?.tiling(self, didPost: notice)
        }
    }

    func stateChanged() {
        deliver { [weak self] in
            guard let self else { return }
            self.delegate?.tilingStateChanged(self)
        }
    }

    func dropPreviewChanged(_ frame: CGRect?) {
        deliver { [weak self] in
            guard let self else { return }
            self.delegate?.tiling(self, didPreviewDrop: frame)
        }
    }

    private func deliver(_ block: @escaping () -> Void) {
        let onMain = deps.onMain
        deliveryQueue.async { onMain(block) }
    }

    /// `config.displays` / `config.smart_gaps` → engine. Called before every reconcile pass, so a
    /// reload, a renamed or unplugged display and a new display all take effect on the next plan.
    func syncGaps(displays: [DisplayInfo]) {
        engine.setSmartGaps(currentConfig.smartGaps)
        for d in displays {
            let o = currentConfig.displays[d.name]
            engine.setDisplayGaps(display: d.id, inner: o?.inner, outer: o?.outer)
        }
    }

    /// Logs `config.displays` names that match no connected display (they are ignored).
    func logUnknownDisplays(_ displays: [DisplayInfo]) {
        let known = Set(displays.map(\.name))
        let unknown = currentConfig.displays.keys.filter { !known.contains($0) }.sorted()
        guard !unknown.isEmpty else { return }
        logger.notice("config.displays: no connected display named \(unknown.joined(separator: ", "), privacy: .public); ignored. Connected: \(known.sorted().joined(separator: ", "), privacy: .public)")
        EventLog.shared.emit("displays_unknown", ["names": unknown, "connected": known.sorted()])
    }
}
