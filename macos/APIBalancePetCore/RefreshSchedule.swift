import Foundation

/// A wall-clock deadline independent of timer ticks, including wakes and interval edits.
public struct RefreshSchedule: Sendable {
    public private(set) var deadline = Date.distantFuture
    private var interval: TimeInterval = 300

    public init() {}

    public mutating func reset(at now: Date, intervalSeconds: Int) {
        interval = TimeInterval(min(86_400, max(60, intervalSeconds)))
        deadline = now.addingTimeInterval(interval)
    }

    public mutating func takeDue(at now: Date) -> Bool {
        guard now >= deadline else { return false }
        deadline = now.addingTimeInterval(interval)
        return true
    }
}

/// Presentation state for one account. Only successful responses replace the retained amount.
public struct BalanceRefreshState: Sendable {
    public private(set) var snapshot: BalanceSnapshot?
    public private(set) var error: String?
    public private(set) var isLoading = false
    public private(set) var isStale = false
    public private(set) var lastAttempt: Date?
    public private(set) var lastSuccess: Date?

    public init(snapshot: BalanceSnapshot? = nil, error: String? = nil, lastAttempt: Date? = nil) {
        self.snapshot = snapshot
        lastSuccess = snapshot?.fetchedAt
        self.error = error
        self.lastAttempt = lastAttempt
        isStale = snapshot != nil && error != nil
    }

    @discardableResult
    public mutating func begin(at now: Date) -> Bool {
        guard !isLoading else { return false }
        lastAttempt = now
        isLoading = true
        return true
    }

    public mutating func cancel() { isLoading = false }

    public mutating func complete(_ result: Result<BalanceSnapshot, BalanceError>, at now: Date, interval: Int) {
        isLoading = false
        switch result {
        case .success(let updated):
            snapshot = updated
            lastSuccess = now
            error = nil
        case .failure(let failure):
            error = failure.message
        }
        expire(at: now, interval: interval)
    }

    public mutating func expire(at now: Date, interval: Int) {
        isStale = snapshot.map { error != nil || now.timeIntervalSince($0.fetchedAt) >= Double(interval) } ?? false
    }
}
