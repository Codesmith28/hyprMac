import Foundation
import HyprPlatform

/// Windows by last focus, newest first: the order ⌥Tab walks. macOS keeps no such list across Spaces.
struct FocusHistory {
    private(set) var refs: [WindowRef] = []
    private var settling: (on: WindowRef, until: TimeInterval)?

    mutating func note(_ ref: WindowRef, now: TimeInterval) {
        if let settling, now < settling.until, ref != settling.on { return }
        guard refs.first != ref else { return }
        refs.removeAll { $0 == ref }
        refs.insert(ref, at: 0)
    }

    /// Until `until`, only `ref` counts as focused. Showing a Desktop makes macOS focus its frontmost window
    /// first; without this ⌥Tab would go back to that one instead of the window the user came from.
    mutating func settle(on ref: WindowRef, until: TimeInterval) { settling = (ref, until) }

    mutating func forget(where gone: (WindowRef) -> Bool) { refs.removeAll(where: gone) }
}
