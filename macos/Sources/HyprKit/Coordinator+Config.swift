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

    private func deliver(_ block: @escaping () -> Void) {
        let onMain = deps.onMain
        deliveryQueue.async { onMain(block) }
    }
}
