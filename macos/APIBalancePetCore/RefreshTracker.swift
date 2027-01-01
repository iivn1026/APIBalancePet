import Foundation

/// Tracks the newest refresh request of every account. Answers arrive out of order: a refresh of one
/// account must never invalidate the answer another account is still waiting for, so each account has
/// its own counter and only the newest answer for that account is applied.
public struct RefreshTracker: Equatable, Sendable {
    private var latest: [UUID: Int] = [:]

    public init() {}

    /// Issues a new request number for the account.
    @discardableResult
    public mutating func begin(_ account: UUID) -> Int {
        let next = (latest[account] ?? 0) + 1
        latest[account] = next
        return next
    }

    /// True when `token` is still the newest request issued for the account.
    public func accepts(_ account: UUID, token: Int) -> Bool {
        latest[account] == token
    }
}
