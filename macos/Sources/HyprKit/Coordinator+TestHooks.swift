import CoreGraphics
import Foundation
import HyprPlatform

/// Synchronous accessors and waits for tests. Internal: only reachable via `@testable import`.
extension Coordinator {
    func testUncooperative() -> Set<UInt64> { queue.sync { fights.uncooperative } }
    /// The engine id last assigned to `ref` (nil if never reconciled). Doesn't touch generations.
    func testEngineID(_ ref: HyprPlatform.WindowRef) -> UInt64? { queue.sync { idByRef[ref] } }
    func testTiledCount(space: UInt64) -> Int { queue.sync { engine.tiledCount(space: space) } }
    func testSpaceOf(_ id: UInt64) -> UInt64? { queue.sync { engine.space(of: id) } }
    func testPlanCount() -> Int { queue.sync { planCount } }
    func testTrackedStateCount() -> (states: Int, targets: Int, ids: Int) {
        queue.sync { (lastStates.count, lastTargets.count, idByRef.count) }
    }
    func testFightCount(_ id: UInt64) -> Int { queue.sync { fights.count(id) } }
    func testFloatOverride() -> [UInt64: Bool] { queue.sync { floatOverride } }
    func testFirstSeenFrame(_ id: UInt64) -> CGRect? { queue.sync { firstSeenFrame[id] } }
    func testActiveSpaces() -> Set<UInt64> { queue.sync { activeSpaces } }

    /// Waits until nothing is left to do: no scheduled reconcile or retry, no throw in flight,
    /// the executor idle, and no state change during one full pass.
    func testSettle(timeout: TimeInterval = 10) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            let before = queue.sync { activity }
            moverQueue.sync {}
            guard executor.waitUntilIdle(timeout: max(0.1, deadline.timeIntervalSinceNow)) else { return false }
            let quiet = queue.sync { outstandingTimers == 0 && !throwInFlight && activity == before }
            if quiet, executor.waitUntilIdle(timeout: 1), queue.sync(execute: { activity == before }) {
                deliveryQueue.sync {} // delegate callbacks posted so far have run (inline onMain)
                return true
            }
            Thread.sleep(forTimeInterval: 0.005)
        }
        return false
    }
    func testMouseMoved(_ p: CGPoint) { queue.sync { handleMouseMoved(p) } }
    func testHoverCheck() { queue.sync { hoverCheck() } }
}
