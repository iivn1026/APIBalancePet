import APIBalancePetCore
import XCTest

final class RefreshScheduleTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    func testChangingIntervalReplacesDeadlineAndWakeOnlyRunsOnce() {
        var schedule = RefreshSchedule()
        schedule.reset(at: now, intervalSeconds: 60)
        schedule.reset(at: now.addingTimeInterval(30), intervalSeconds: 300)
        XCTAssertFalse(schedule.takeDue(at: now.addingTimeInterval(60)))
        XCTAssertTrue(schedule.takeDue(at: now.addingTimeInterval(330)))
        let wake = now.addingTimeInterval(8 * 3600)
        XCTAssertTrue(schedule.takeDue(at: wake))
        XCTAssertFalse(schedule.takeDue(at: wake))
        schedule.reset(at: wake, intervalSeconds: 1)
        XCTAssertEqual(schedule.deadline, wake.addingTimeInterval(60))
        schedule.reset(at: wake, intervalSeconds: 100_000)
        XCTAssertEqual(schedule.deadline, wake.addingTimeInterval(86_400))
    }

    func testFirstFailureZeroBalanceRepeatedFailuresAndRecovery() {
        var state = BalanceRefreshState()
        XCTAssertTrue(state.begin(at: now))
        XCTAssertFalse(state.begin(at: now.addingTimeInterval(1)))
        state.complete(.failure(.network), at: now, interval: 60)
        XCTAssertNil(state.snapshot)
        XCTAssertNotNil(state.error)
        XCTAssertFalse(state.isStale)
        let zero = BalanceSnapshot(amount: 0, unit: "CNY", kind: .wallet, unlimited: false, models: [], fetchedAt: now)
        state.complete(.success(zero), at: now, interval: 60)
        XCTAssertEqual(state.snapshot?.amount, 0)
        XCTAssertFalse(state.isStale)
        state.expire(at: now.addingTimeInterval(60), interval: 60)
        XCTAssertTrue(state.isStale)
        for seconds in [61.0, 62.0] {
            let attempt = now.addingTimeInterval(seconds)
            XCTAssertTrue(state.begin(at: attempt))
            state.complete(.failure(.network), at: attempt, interval: 60)
            XCTAssertEqual(state.lastAttempt, attempt)
            XCTAssertEqual(state.lastSuccess, now)
            XCTAssertEqual(state.snapshot?.amount, 0)
            XCTAssertTrue(state.isStale)
        }
        let later = now.addingTimeInterval(90)
        let fresh = BalanceSnapshot(amount: 42, unit: "CNY", kind: .wallet, unlimited: false, models: [], fetchedAt: later)
        state.complete(.success(fresh), at: later.addingTimeInterval(2), interval: 60)
        XCTAssertEqual(state.lastSuccess, later.addingTimeInterval(2))
        XCTAssertEqual(state.snapshot?.fetchedAt, later)
        XCTAssertFalse(state.isStale)
        XCTAssertNil(state.error)
    }

    func testCancellationRetiresOnlyOneAccountAndRejectsLateWriteback() {
        var tracker = RefreshTracker()
        let a = UUID(), b = UUID()
        let old = tracker.begin(a), other = tracker.begin(b)
        var state = BalanceRefreshState()
        state.begin(at: now)
        state.cancel()
        tracker.begin(a)
        XCTAssertFalse(state.isLoading)
        XCTAssertFalse(tracker.accepts(a, token: old))
        XCTAssertTrue(tracker.accepts(b, token: other))
    }
}
