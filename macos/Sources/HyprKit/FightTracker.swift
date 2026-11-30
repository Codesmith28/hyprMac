import Foundation

/// Detects windows that keep resizing themselves away from their tile. After `limit` such "fights"
/// within `window` seconds the window is uncooperative and floats, which ends the feedback loop.
struct FightTracker {
    private var times: [UInt64: [TimeInterval]] = [:]
    private(set) var uncooperative: Set<UInt64> = []

    func isUncooperative(_ id: UInt64) -> Bool { uncooperative.contains(id) }
    func count(_ id: UInt64) -> Int { times[id]?.count ?? 0 }

    /// Records a fight at `now`; true when this one made the window uncooperative.
    mutating func note(_ id: UInt64, now: TimeInterval, limit: Int, window: TimeInterval) -> Bool {
        var list = (times[id] ?? []).filter { now - $0 <= window }
        list.append(now)
        times[id] = list
        guard list.count >= limit, !uncooperative.contains(id) else { return false }
        uncooperative.insert(id)
        return true
    }

    mutating func forget(_ id: UInt64) {
        times[id] = nil
        uncooperative.remove(id)
    }

    mutating func reset() {
        times.removeAll()
        uncooperative.removeAll()
    }
}
