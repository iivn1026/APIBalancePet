import Foundation

/// Day/month keys in the local calendar ("yyyy-MM-dd" / "yyyy-MM"), plus the couple of date operations the
/// analysis needs. Everything is computed against the calendar the caller passes in, never a hidden clock.
public enum CalendarDays {
    public static let dayFormat = "yyyy-MM-dd"

    public static func formatter(_ calendar: Calendar) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = dayFormat
        return formatter
    }

    /// The local calendar day a moment falls on.
    public static func day(of date: Date, calendar: Calendar = .current) -> String {
        formatter(calendar).string(from: date)
    }

    /// The local calendar month ("yyyy-MM").
    public static func month(of date: Date, calendar: Calendar = .current) -> String {
        String(day(of: date, calendar: calendar).prefix(7))
    }

    /// Midnight at the start of a local day.
    public static func start(ofDay key: String, calendar: Calendar = .current) -> Date? {
        guard let date = formatter(calendar).date(from: key) else { return nil }
        return calendar.startOfDay(for: date)
    }

    public static func adding(days: Int, to key: String, calendar: Calendar = .current) -> String? {
        guard let start = start(ofDay: key, calendar: calendar),
              let moved = calendar.date(byAdding: .day, value: days, to: start) else { return nil }
        return day(of: moved, calendar: calendar)
    }

    public static func start(ofMonth month: String, calendar: Calendar = .current) -> Date? {
        start(ofDay: month + "-01", calendar: calendar)
    }

    /// The months from the one containing `from` to the one containing `to`, inclusive.
    public static func months(from: Date, to: Date, calendar: Calendar = .current) -> [String] {
        var result: [String] = []
        var cursor = calendar.dateInterval(of: .month, for: from)?.start ?? calendar.startOfDay(for: from)
        let end = calendar.dateInterval(of: .month, for: to)?.start ?? calendar.startOfDay(for: to)
        var guardCount = 0
        while cursor <= end, guardCount < 4000 {
            result.append(month(of: cursor, calendar: calendar))
            guard let next = calendar.date(byAdding: .month, value: 1, to: cursor) else { break }
            cursor = next
            guardCount += 1
        }
        return result
    }
}

/// Who a balance reading came from: the account and its data source (provider + host + effective path). Entries
/// carry this identity; histories and notification receipts are keyed by it, so renaming an account or editing
/// display-only settings keeps them, while changing the address, API path or provider starts a separate record that
/// cannot inherit the old estimates or alerts. Re-entering a key for the same endpoint keeps the same source.
public struct LedgerIdentity: Hashable, Codable, Sendable {
    public init(accountID: String, source: String) {
        self.accountID = accountID.uppercased()
        self.source = source
    }

    public var accountID: String
    /// provider + host + effective path
    public var source: String

    /// Stable string used in UI state dictionaries.
    public var uid: String { "\(accountID)|\(source)" }

    /// True when both describe the same account and data source.
    public func sameSource(as other: LedgerIdentity) -> Bool {
        accountID == other.accountID && source == other.source
    }
}

/// One stored ledger: an identity plus the currency it is kept in. Different accounts, sources or currencies never
/// share a record.
public struct LedgerKey: Hashable, Codable, Sendable {
    public init(accountID: String, source: String, currency: String) {
        self.identity = LedgerIdentity(accountID: accountID, source: source)
        self.currency = currency.uppercased()
    }

    public init(identity: LedgerIdentity, currency: String) {
        self.identity = identity
        self.currency = currency.uppercased()
    }

    public var identity: LedgerIdentity
    public var currency: String

    public var accountID: String { identity.accountID }
    public var source: String { identity.source }
}

/// One accepted balance reading worth remembering: when it was fetched, the usable amount and what kind of
/// balance it was. Nothing else from the snapshot (no models, no key, no account name) is kept here.
public struct BalanceObservation: Codable, Equatable, Sendable {
    public init(fetchedAt: Date, amount: Decimal, unit: String, kind: BalanceKind) {
        self.fetchedAt = fetchedAt
        self.amount = amount
        self.unit = unit
        self.kind = kind
    }

    public var fetchedAt: Date
    public var amount: Decimal
    public var unit: String
    public var kind: BalanceKind

    /// The local calendar day the reading belongs to.
    public var day: String { CalendarDays.day(of: fetchedAt) }
}

/// A confirmed actual spend for one natural local day, as reported by the provider for that day.
public struct ActualDay: Codable, Equatable, Sendable {
    public init(day: String, actualCost: Decimal, models: [ModelUsage] = [], tokens: Int? = nil,
                windowStart: String? = nil, windowEnd: String? = nil) {
        self.day = day
        self.actualCost = actualCost
        self.models = models
        self.tokens = tokens
        self.windowStart = windowStart ?? day
        self.windowEnd = windowEnd ?? day
    }

    public var day: String
    public var actualCost: Decimal
    public var models: [ModelUsage]
    public var tokens: Int?
    /// Range the confirmed total covers; a complete day has start == end == day.
    public var windowStart: String
    public var windowEnd: String

    public var isCompleteDay: Bool { windowStart == day && windowEnd == day }
}

/// A confirmed total for a rolling window (24h / 7d / 30d) ending on a local day. It is never a natural-day
/// figure and never summed across samples; it is only used to know that a period has a confirmed total.
public struct WindowTotal: Codable, Equatable, Sendable {
    public init(period: UsagePeriod, start: String, end: String, total: Decimal, fetchedAt: Date, models: [ModelUsage] = []) {
        self.period = period
        self.start = start
        self.end = end
        self.total = total
        self.fetchedAt = fetchedAt
        self.models = models
    }

    public var period: UsagePeriod
    public var start: String
    public var end: String
    public var total: Decimal
    public var fetchedAt: Date
    public var models: [ModelUsage]
}

/// Everything kept for one account + source + currency. Only analysis fields: no credentials.
public struct LedgerRecord: Codable, Equatable, Sendable {
    public var key: LedgerKey
    /// Balance kinds observed for this currency, so deductions never compare a wallet with a subscription.
    public var observations: [BalanceObservation]
    /// Latest confirmed natural-day totals keyed by day ("yyyy-MM-dd"). A later total for the same day replaces it.
    public var actualDays: [String: ActualDay]
    /// Latest confirmed rolling-window totals, at most one per period.
    public var windowTotals: [String: WindowTotal]

    public init(key: LedgerKey, observations: [BalanceObservation] = [], actualDays: [String: ActualDay] = [:],
                windowTotals: [String: WindowTotal] = [:]) {
        self.key = key
        self.observations = observations
        self.actualDays = actualDays
        self.windowTotals = windowTotals
    }

    public var isEmpty: Bool { observations.isEmpty && actualDays.isEmpty && windowTotals.isEmpty }
}

// MARK: - Cost analysis

/// What is known about one calendar day's spending.
public struct DayCost: Equatable, Sendable {
    public init(day: String, actual: Decimal?, estimated: Decimal?, notAttributed: Decimal, hasData: Bool,
                actualModels: [ModelUsage] = [], estimatedSample: Bool = false) {
        self.day = day
        self.actual = actual
        self.estimated = estimated
        self.notAttributed = notAttributed
        self.hasData = hasData
        self.actualModels = actualModels
        self.estimatedSample = estimatedSample
    }

    public var day: String
    /// Confirmed natural-day actual spend, when the provider reported one.
    public var actual: Decimal?
    /// Spend estimated from decreasing balance snapshots; only exists when there is no confirmed actual for the day.
    public var estimated: Decimal?
    /// A decreasing interval that crosses midnight (or spans two days) and cannot be attributed to one day.
    public var notAttributed: Decimal
    /// False when the day has no confirmed total and no comparable snapshots: a gap, not a zero.
    public var hasData: Bool
    /// Model rows from the confirmed actual, if the provider gave them.
    public var actualModels: [ModelUsage]
    /// True when the estimate comes from a decrease measured across several snapshots of a day that began before the first.
    public var estimatedSample: Bool

    /// The figure used for "spent on this day": actual when known, otherwise the estimate.
    public var selected: (amount: Decimal, kind: SpendSource)? {
        if let actual { return (actual, .actual) }
        if let estimated, estimated > 0 { return (estimated, .estimated) }
        return nil
    }

    /// Worst-case spend for budgets: actual or estimate plus any unattributed decrease that ended on this day.
    public var budgetSpend: (amount: Decimal, kind: SpendSource)? {
        let base = actual ?? estimated
        guard base != nil || notAttributed > 0 else { return nil }
        let amount = (base ?? 0) + notAttributed
        if notAttributed > 0 { return (amount, .mixed) }
        return (amount, actual != nil ? .actual : .estimated)
    }

    /// True when the day's whole spend is accounted for: a confirmed actual, or an estimate whose intervals all lie
    /// inside the day. A day that starts with an unattributed drop from the previous night, or had a balance rise
    /// (something was added we cannot see), is incomplete and not used for projections.
    public var isComplete: Bool {
        if actual != nil { return true }
        return notAttributed == 0 && !estimatedSample && estimated != nil && hasData
    }
}

public enum SpendSource: String, Equatable, Sendable {
    case actual
    case estimated
    /// Mostly estimated with an unattributed decrease from the previous day added.
    case mixed
}

public struct CostAnalysis: Equatable, Sendable {
    public var days: [String: DayCost]
    /// Days on which the balance rose above the previous snapshot (never called a top-up or income).
    public var increaseEvents: Int
    /// Observations skipped: unlimited subscriptions or non-finite amounts.
    public var ignoredObservations: Int

    public func day(_ key: String) -> DayCost {
        days[key] ?? DayCost(day: key, actual: nil, estimated: nil, notAttributed: 0, hasData: false)
    }
}

public enum CostAnalyzer {
    /// Computes day costs for one record (one account, one source, one currency).
    ///
    /// Evidence priority: a confirmed natural-day total always wins and the estimates for that day are dropped.
    /// Otherwise decreases between adjacent snapshots of the same balance kind on the same local day are summed
    /// as an estimate; an increase resets the baseline and is only counted as a balance increase. A decrease whose
    /// two snapshots fall on different days is not attributed to either day.
    public static func analyze(_ record: LedgerRecord) -> CostAnalysis {
        var days: [String: DayCost] = [:]
        var increases = 0
        var ignored = 0

        // Deterministic order: by time, then by amount for snapshots sharing a timestamp.
        let ordered = record.observations.enumerated().sorted { a, b in
            if a.element.fetchedAt != b.element.fetchedAt { return a.element.fetchedAt < b.element.fetchedAt }
            return a.offset < b.offset
        }.map(\.element)

        // One record is one account + source + currency + credential. A reading in another currency does not belong to it and is
        // ignored; readings of the same currency but a different balance kind form parallel chains and are never
        // compared with each other.
        var lastBy = [String: BalanceObservation]()
        // Estimated spend per day and balance kind; kinds are added only after each chain has been attributed on its own,
        // so a wallet estimate and a subscription estimate are each complete for that kind and never mix with the other's
        // readings. Unattributed decreases are tracked per day too.
        var estimates: [String: [BalanceKind: Decimal]] = [:]
        var unattributed: [String: Decimal] = [:]
        var sampled: Set<String> = []
        for observation in ordered {
            guard observation.amount.isFinite, observation.amount >= 0,
                  observation.unit.uppercased() == record.key.currency.uppercased() else { ignored += 1; continue }
            let chain = observation.kind.rawValue
            let previous = lastBy[chain]
            lastBy[chain] = observation
            guard let last = previous else { continue }
            let day = observation.day
            if observation.fetchedAt == last.fetchedAt {
                // Two samples at the same instant: no time passed, so no spend is implied. The lower one is the baseline.
                if observation.amount < last.amount { lastBy[chain] = observation }
                continue
            }
            let change = observation.amount - last.amount
            if change > 0 {
                // A rise is only ever "balance increased": not income, and it resets the baseline to this snapshot.
                increases += 1
                sampled.insert(day)
            } else if change < 0 {
                let spend = -change
                if last.day == day, last.fetchedAt < observation.fetchedAt {
                    estimates[day, default: [:]][observation.kind, default: 0] += spend
                } else {
                    // The interval crosses midnight: the decrease belongs to no single day.
                    unattributed[day, default: 0] += spend
                    sampled.insert(day)
                }
            } else if last.day == day {
                // An unchanged balance says nothing was spent between the two readings.
                estimates[day, default: [:]][observation.kind, default: 0] += 0
            } else {
                sampled.insert(day)
            }
        }
        for (day, kinds) in estimates {
            let total = kinds.values.reduce(Decimal.zero, +)
            var entry = days[day] ?? DayCost(day: day, actual: nil, estimated: nil, notAttributed: 0, hasData: false)
            entry.estimated = (entry.estimated ?? 0) + total
            entry.hasData = true
            entry.estimatedSample = sampled.contains(day)
            days[day] = entry
        }
        for (day, amount) in unattributed {
            var entry = days[day] ?? DayCost(day: day, actual: nil, estimated: nil, notAttributed: 0, hasData: false)
            entry.notAttributed += amount
            entry.estimatedSample = true
            days[day] = entry
        }
        // A rise observed on a day that also had an estimate marks that estimate as sampled across a hidden change.
        for day in sampled {
            if var entry = days[day] { entry.estimatedSample = true; days[day] = entry }
        }

        // Confirmed actuals override estimates for the same day; estimates are not kept or summed alongside.
        for (day, actual) in record.actualDays {
            guard actual.actualCost.isFinite, actual.actualCost >= 0 else { continue }
            var entry = days[day] ?? DayCost(day: day, actual: nil, estimated: nil, notAttributed: 0, hasData: false)
            if actual.isCompleteDay {
                entry.actual = actual.actualCost
                entry.estimated = nil
                entry.estimatedSample = false
                entry.actualModels = actual.models
                entry.hasData = true
            }
            days[day] = entry
        }
        return CostAnalysis(days: days, increaseEvents: increases, ignoredObservations: ignored)
    }
}

// MARK: - Projection

public enum DaysEstimate: Equatable, Sendable {
    /// Balance ÷ average daily spend, rounded down. Whole days; 0 means less than one day is left.
    case days(Int)
    case unlimited
    case insufficientSample
    case notApplicable

    public var text: String {
        switch self {
        case .days(0): "<1 天"
        case .days(let n): "约 \(n) 天"
        case .unlimited: "不限额"
        case .insufficientSample: "样本不足"
        case .notApplicable: "不适用"
        }
    }
}

public struct Runway: Equatable, Sendable {
    public init(estimate: DaysEstimate, average: Decimal?, sampleDays: Int) {
        self.estimate = estimate
        self.average = average
        self.sampleDays = sampleDays
    }

    public var estimate: DaysEstimate
    /// Average spend per day over the sample (nil when no sample).
    public var average: Decimal?
    /// How many of the last seven finished days had usable spend data.
    public var sampleDays: Int
}

public enum Projection {
    /// Estimated days of use left from the balance in `record`.
    ///
    /// Uses the seven finished natural days before `now`'s day (today is excluded because it is unfinished).
    /// Needs at least three days with complete, comparable spend: a confirmed actual, or an estimate made only of
    /// same-day intervals none of which crosses midnight. A day with no data is a gap and does not count as zero.
    /// Average = sum of usable days ÷ 7; needs average > 0 and a finite balance. Result = balance ÷ average, floored.
    public static func runway(record: LedgerRecord, now: Date, calendar: Calendar = .current) -> Runway {
        let today = CalendarDays.day(of: now, calendar: calendar)
        guard let balance = latestBalance(record, on: today, calendar: calendar) else {
            return Runway(estimate: record.observations.contains(where: { $0.amount < 0 }) ? .notApplicable : .insufficientSample, average: nil, sampleDays: 0)
        }
        let analysis = CostAnalyzer.analyze(record)
        let sample = finishedWindow(before: today, calendar: calendar)
        // A finished day is either complete (its spend is known whole), incomplete (readings exist, but a drop crossed
        // midnight or a rise hid part of the day), or a gap (nothing was observed or the day was before this record
        // started). Only complete days are usable; gaps and incomplete days never count as zero spend.
        var usable: [Decimal] = []
        var gaps = 0
        for day in sample {
            guard let cost = analysis.days[day] else { gaps += 1; continue }
            if cost.isComplete, let amount = cost.actual ?? cost.estimated {
                usable.append(amount)
            }
        }
        let complete = usable.count
        guard complete >= 3 else {
            return Runway(estimate: .insufficientSample, average: nil, sampleDays: complete)
        }
        let seven = Decimal(7)
        let total = usable.reduce(Decimal.zero, +)
        let average: Decimal = total / seven
        guard balance.isFinite else { return Runway(estimate: .notApplicable, average: average, sampleDays: complete) }
        guard total > 0 else {
            // Nothing was spent on any usable day: no average exists to divide the balance by.
            return Runway(estimate: .insufficientSample, average: average, sampleDays: complete)
        }
        // balance ÷ (total ÷ 7) = (balance × 7) ÷ total. Multiply first, then divide once.
        var numerator = balance * seven
        var quotient = Decimal()
        var divisor = total
        NSDecimalDivide(&quotient, &numerator, &divisor, .bankers)
        guard !quotient.isNaN else { return Runway(estimate: .notApplicable, average: average, sampleDays: complete) }
        let truncated = NSDecimalNumber(decimal: quotient).rounding(accordingToBehavior:
            NSDecimalNumberHandler(roundingMode: .down, scale: 0, raiseOnExactness: false, raiseOnOverflow: false,
                                   raiseOnUnderflow: false, raiseOnDivideByZero: false)).decimalValue
        let value = NSDecimalNumber(decimal: truncated).intValue
        return Runway(estimate: .days(max(0, value)), average: average, sampleDays: complete)
    }

    static func hasReadingsOn(_ record: LedgerRecord, day: String) -> Bool {
        let current = record.observations.filter { $0.amount.isFinite && $0.amount >= 0 }.max { $0.fetchedAt < $1.fetchedAt }?.kind
        return record.observations.contains { $0.amount.isFinite && $0.amount >= 0 && $0.day == day && $0.kind == current }
    }

    /// The seven natural days before the day of `now`, oldest first.
    public static func finishedWindow(before today: String, calendar: Calendar = .current) -> [String] {
        (-7...(-1)).compactMap { CalendarDays.adding(days: $0, to: today, calendar: calendar) }
    }

    /// The most recent usable balance on a given day (or before it when `onDay` is nil), for the latest kind seen.
    static func latestBalance(_ record: LedgerRecord, on day: String?, calendar: Calendar) -> Decimal? {
        let candidates = record.observations.filter { $0.amount.isFinite && $0.amount >= 0 && (day == nil || $0.day == day) }
        return candidates.max { $0.fetchedAt < $1.fetchedAt }?.amount
    }
}

// MARK: - Budgets

public enum BudgetTier: Int, Comparable, Codable, CaseIterable, Sendable {
    case warning = 80
    case exceeded = 100

    public static func < (lhs: BudgetTier, rhs: BudgetTier) -> Bool { lhs.rawValue < rhs.rawValue }

    public var title: String { self == .warning ? "接近预算" : "超出预算" }

    /// The highest tier reached by `spend` of `budget`, if any.
    public static func reached(spend: Decimal, budget: Decimal) -> BudgetTier? {
        guard budget > 0 else { return nil }
        // Compare spend × 100 with tier × budget to avoid rounding the percentage.
        if spend * 100 >= budget * 100 { return .exceeded }
        if spend * 100 >= budget * 80 { return .warning }
        return nil
    }
}

/// Which period a budget counts, keyed by the local calendar: "2027-03-01" for a day, "2027-03" for a month.
public enum BudgetPeriod: String, Codable, CaseIterable, Sendable {
    case day
    case month

    public var title: String { self == .day ? "日预算" : "月预算" }

    public func key(for date: Date, calendar: Calendar = .current) -> String {
        switch self {
        case .day: CalendarDays.day(of: date, calendar: calendar)
        case .month: CalendarDays.month(of: date, calendar: calendar)
        }
    }
}

/// A notification that was already delivered. Stored in settings so it survives restarts; it is bound to the
/// account, the data source and the period, not to the credential.
public struct AlertReceipt: Codable, Equatable, Sendable {
    public init(identity: LedgerIdentity, currency: String, period: BudgetPeriod, periodKey: String, tier: BudgetTier) {
        self.identity = identity
        self.currency = currency
        self.period = period
        self.periodKey = periodKey
        self.tier = tier
    }

    public var identity: LedgerIdentity
    public var currency: String
    public var period: BudgetPeriod
    public var periodKey: String
    public var tier: BudgetTier

    /// Account, source, currency, period, period key and tier: all must match for a receipt to silence. The
    /// credential is deliberately not part of it: re-entering a key for the same endpoint must not re-fire alerts
    /// for the same period, while a different address or API path (a different source) starts a fresh key space.
    public var dedupeKey: String {
        "\(identity.accountID)|\(identity.source)|\(currency.uppercased())|\(period.rawValue)|\(periodKey)|\(tier.rawValue)"
    }

    /// True when this receipt was recorded for a different identity (old source/key) and must not match.
    public func matches(_ other: LedgerIdentity, currency: String) -> Bool {
        identity.accountID == other.accountID && identity.source == other.source && currency.uppercased() == self.currency.uppercased()
    }
}

public enum BudgetEvaluator {
    public struct Hit: Equatable, Sendable {
        public var period: BudgetPeriod
        public var tier: BudgetTier
        public var budget: Decimal
        public var spend: Decimal
        public var kind: SpendSource
        public var key: String
    }

    /// Decides which budget alert a fresh, successful reading triggers.
    ///
    /// Day and month are checked against their own limit and their own receipts. A refresh delivers at most one
    /// alert: the highest tier reached in this evaluation. When both periods reach the same tier, the month (the
    /// longer period, which contains the day) is reported. Tiers already delivered for the account, source, currency
    /// and period key are skipped; a budget that is disabled or not a positive amount is ignored.
    public static func all(identity: LedgerIdentity, currency: String, enabled: Bool, now: Date, calendar: Calendar = .current,
                           delivered: Set<String>, limits: (BudgetPeriod) -> Decimal?,
                           spend: (BudgetPeriod) -> (amount: Decimal, kind: SpendSource, hasData: Bool)?) -> [Hit] {
        guard enabled else { return [] }
        var hits: [Hit] = []
        for period in BudgetPeriod.allCases {
            guard let budget = limits(period), budget > 0, budget.isFinite else { continue }
            guard let spent = spend(period), spent.hasData, spent.amount >= 0, spent.amount.isFinite,
                  let tier = BudgetTier.reached(spend: spent.amount, budget: budget) else { continue }
            let key = period.key(for: now, calendar: calendar)
            let receipt = AlertReceipt(identity: identity, currency: currency, period: period, periodKey: key, tier: tier)
            if delivered.contains(receipt.dedupeKey) { continue }
            hits.append(Hit(period: period, tier: tier, budget: budget, spend: spent.amount, kind: spent.kind, key: key))
        }
        guard hits.count > 1 else { return hits }
        // Highest tier wins; on a tie the later entry (month) wins.
        var best = hits[0]
        for hit in hits.dropFirst() where hit.tier >= best.tier { best = hit }
        return [best]
    }
}

/// Spend of one account + currency that budgets are measured against.
public struct BudgetSpend: Equatable, Sendable {
    public var amount: Decimal?
    public var kind: SpendSource?
    /// False when the period has no usable data at all (a gap must not read as zero spend, and no tier is reached).
    public var hasData: Bool
}

public extension LedgerRecord {
    /// Spend on one day: confirmed actual when it exists, otherwise the estimate, plus unattributed decreases.
    func daySpend(_ day: String) -> BudgetSpend {
        let cost = CostAnalyzer.analyze(self).day(day)
        guard let spend = cost.budgetSpend else { return BudgetSpend(amount: nil, kind: nil, hasData: false) }
        return BudgetSpend(amount: spend.amount, kind: spend.kind, hasData: true)
    }

    /// Spend in the local month up to and including `day`: sums every day of the month that carries spend.
    func monthSpend(of day: String) -> BudgetSpend {
        let analysis = CostAnalyzer.analyze(self)
        let prefix = String(day.prefix(7))
        let days = analysis.days.filter { $0.key.hasPrefix(prefix) && $0.key <= day }.sorted { $0.key < $1.key }
        var total = Decimal.zero
        var kinds = Set<SpendSource>()
        var any = false
        for (_, cost) in days {
            if let spend = cost.budgetSpend { total += spend.amount; kinds.insert(spend.kind); any = true }
        }
        guard any else { return BudgetSpend(amount: nil, kind: nil, hasData: false) }
        let kind: SpendSource = kinds == [.actual] ? .actual : kinds == [.estimated] ? .estimated : .mixed
        return BudgetSpend(amount: total, kind: kind, hasData: true)
    }
}
