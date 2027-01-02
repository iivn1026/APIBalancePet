import Foundation

// MARK: - Settings

/// Daily and monthly budgets for one account, in the account's own currency unit. Both are off by default and only
/// positive amounts are valid. Receipts live here (inside settings.json) so they survive restarts and follow the
/// account when it is re-keyed.
public struct BudgetSettings: Codable, Equatable, Sendable {
    public init(enabled: Bool = false, daily: Decimal? = nil, monthly: Decimal? = nil, alertReceipts: [AlertReceipt] = [],
                currency: String? = nil) {
        self.enabled = enabled
        self.daily = daily
        self.monthly = monthly
        self.alertReceipts = alertReceipts
        self.currency = currency
    }

    public var enabled: Bool
    /// Positive amount or nil when no daily budget is set.
    public var daily: Decimal?
    /// Positive amount or nil when no monthly budget is set.
    public var monthly: Decimal?
    public var alertReceipts: [AlertReceipt]
    /// Account balance unit these budgets were entered in ("USD", "CNY", …). Nil until a balance has been seen.
    /// The budgets apply only while the account's unit matches; a different unit shows them as not applicable.
    public var currency: String? = nil

    public func limit(for period: BudgetPeriod) -> Decimal? {
        guard enabled else { return nil }
        let value = period == .day ? daily : monthly
        guard let value, value > 0, value.isFinite else { return nil }
        return value
    }

    private enum CodingKeys: String, CodingKey { case enabled, daily, monthly, alertReceipts, currency }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        enabled = (try? container.decode(Bool.self, forKey: .enabled)) ?? false
        let day = try? container.decodeIfPresent(Decimal.self, forKey: .daily)
        let month = try? container.decodeIfPresent(Decimal.self, forKey: .monthly)
        // Values are kept as stored; only positive finite limits are ever used (see `limit(for:)` and validation).
        daily = day
        monthly = month
        alertReceipts = (try? container.decodeIfPresent([AlertReceipt].self, forKey: .alertReceipts)) ?? []
        currency = (try? container.decodeIfPresent(String.self, forKey: .currency)).flatMap { $0 }
    }

    /// The same budget without any receipts (for drafts and comparisons); the currency is kept.
    public var clearedReceipts: BudgetSettings {
        BudgetSettings(enabled: enabled, daily: daily, monthly: monthly, currency: currency)
    }

    /// The budgets in force for an account whose balance is reported in `unit`. Budgets entered for another
    /// currency do not apply (nil), so a budget of "100" in USD never measures a CNY balance.
    public func applied(toUnit unit: String) -> BudgetSettings? {
        guard let currency = currency?.trimmingCharacters(in: .whitespaces), !currency.isEmpty else { return nil }
        guard currency.uppercased() == unit.trimmingCharacters(in: .whitespaces).uppercased() else { return nil }
        return self
    }

    /// Validation message, or nil when valid. Disabled budgets ignore whatever amounts are present.
    public var validationError: String? {
        validationErrors.first
    }

    /// Every problem with the budgets while enabled; a disabled budget ignores whatever amounts are present.
    public var validationErrors: [String] {
        guard enabled else { return [] }
        var problems: [String] = []
        if let daily, !(daily > 0 && daily.isFinite) { problems.append("日预算需为正数。") }
        if let monthly, !(monthly > 0 && monthly.isFinite) { problems.append("月预算需为正数。") }
        return problems
    }
}

// MARK: - Notifications

public enum NotificationAuthorization: String, Sendable, Equatable {
    case notDetermined
    case authorized
    case denied
}

/// What the app hands to the platform's notification centre. Implemented for real by the system notifier on each
/// platform and by a fake receiver in tests.
public protocol NotificationDelivering: AnyObject {
    /// Permission state; the app requests authorization when a budget is enabled.
    var authorization: NotificationAuthorization { get async }
    func requestAuthorization() async -> NotificationAuthorization
    /// Posts one alert; returns true when the system accepted it (only then does the app record a receipt).
    func deliver(_ alert: BudgetEvent) async -> Bool
    /// Called after each alert was accepted by the system, so the receiver's own persisted receipts stay in sync.
    func recordDelivery(_ receipt: AlertReceipt)
}

public extension NotificationDelivering {
    func recordDelivery(_ receipt: AlertReceipt) {}
}

public struct NotificationContent: Equatable, Sendable {
    public var title: String
    public var body: String
}

/// A budget alert produced by an evaluation, with whether the system notification was actually delivered.
public struct BudgetEvent: Equatable, Sendable {
    public var identity: LedgerIdentity
    public var accountID: String
    public var accountName: String
    public var currency: String
    public var period: BudgetPeriod
    public var periodKey: String
    public var tier: BudgetTier
    public var budget: Decimal
    public var spend: Decimal
    public var source: SpendSource
    public var systemDelivered: Bool
    /// Set when the amount is an estimate or includes unattributed decreases.
    public var isEstimate: Bool { source != .actual }
}

public enum BudgetMonitor {
    /// Evaluates the budgets of one account + currency against its record and delivers notifications for tiers that
    /// were not delivered yet. Called only for fresh, successful readings; stale or failed refreshes never alert.
    /// `alreadyDelivered` adds receipts known from elsewhere (the account's saved budget settings).
    public static func consider(record: LedgerRecord, accountName: String, settings: BudgetSettings, now: Date,
                                calendar: Calendar = .current, stale: Bool = false, failed: Bool = false,
                                notifier: NotificationDelivering?, alreadyDelivered: Set<String> = []) async -> [BudgetEvent] {
        guard !stale, !failed, settings.enabled else { return [] }
        let identity = record.key.identity
        let currency = record.key.currency
        // Budgets are entered in the account's unit; they only apply while the balance is still reported in it.
        guard let settings = settings.applied(toUnit: currency) else { return [] }
        // Receipts saved with the account's budget settings are the record of what was already delivered.
        let delivered = Set(settings.alertReceipts.map(\.dedupeKey)).union(alreadyDelivered)
        let day = BudgetPeriod.day.key(for: now, calendar: calendar)
        let daySpend = record.daySpend(day)
        let monthSpend = record.monthSpend(of: day)
        let alerts = BudgetEvaluator.all(identity: identity, currency: currency, enabled: settings.enabled, now: now,
                                         calendar: calendar, delivered: delivered,
                                         limits: { settings.limit(for: $0) }) { wanted in
            let spent = wanted == .day ? daySpend : monthSpend
            guard spent.hasData, let amount = spent.amount, let kind = spent.kind else { return nil }
            return (amount: amount, kind: kind, hasData: true)
        }
        var events: [BudgetEvent] = []
        for alert in alerts {
            // The crossing is reported to the app even when the system notification cannot be shown; the flag records
            // whether the system accepted it (only then does the app store a receipt).
            let event = BudgetEvent(identity: identity, accountID: identity.accountID, accountName: accountName, currency: currency,
                                    period: alert.period, periodKey: alert.key, tier: alert.tier, budget: alert.budget, spend: alert.spend,
                                    source: alert.kind, systemDelivered: false)
            events.append(await deliverIfAuthorized(event, notifier: notifier))
        }
        return events
    }

    static func deliverIfAuthorized(_ event: BudgetEvent, notifier: NotificationDelivering?) async -> BudgetEvent {
        var delivered = event
        guard let notifier else { return delivered }
        if await notifier.authorization == .notDetermined { _ = await notifier.requestAuthorization() }
        if await notifier.authorization == .authorized {
            delivered.systemDelivered = await notifier.deliver(event)
            if delivered.systemDelivered {
                notifier.recordDelivery(AlertReceipt(identity: event.identity, currency: event.currency, period: event.period,
                                                     periodKey: event.periodKey, tier: event.tier))
            }
        }
        return delivered
    }

    /// Text handed to the notification centre. Estimates say so explicitly; confirmed actuals do not.
    public static func notificationContent(for event: BudgetEvent, name: String) -> NotificationContent {
        let amount = AmountFormat.bare(event.spend) + " " + AmountFormat.unitSymbol(event.currency)
        let limit = AmountFormat.bare(event.budget) + " " + AmountFormat.unitSymbol(event.currency)
        let label: String
        switch event.source {
        case .actual: label = ""
        case .estimated: label = "（估算）"
        case .mixed: label = "（含估算）"
        }
        let period = event.period == .day ? "今日" : "本月"
        let title = "\(name) · \(event.tier.title)"
        let body = event.tier == .exceeded
            ? "\(period)已用 \(amount)\(label)，超过\(event.period.title) \(limit)。"
            : "\(period)已用 \(amount)\(label)，达到\(event.period.title) \(limit) 的 \(event.tier.rawValue)%。"
        return NotificationContent(title: title, body: body)
    }
}

// MARK: - Persistence

/// Persists analysis data separately from account settings and notification receipts.
public final class FinanceModel: @unchecked Sendable {
    public static let retentionDays = 90
    public let fileURL: URL
    private let queue = DispatchQueue(label: "com.iivn.apibalancepet.finance")
    private var records: [LedgerKey: LedgerRecord] = [:]
    private var loaded = false
    private var saveError: String?
    public var lastSaveError: String? { queue.sync { saveError } }

    public init(fileURL: URL = FinanceModel.defaultFileURL()) {
        self.fileURL = fileURL
    }

    public static func defaultFileURL() -> URL {
        SettingsStore.defaultFileURL().deletingLastPathComponent().appendingPathComponent("finance.json")
    }

    /// `APIBALANCEPET_FINANCE_FILE` points the app (and tests) at another history file.
    public static func environmentFileURL() -> URL? {
        if let path = ProcessInfo.processInfo.environment["APIBALANCEPET_FINANCE_FILE"], !path.isEmpty {
            return URL(fileURLWithPath: path)
        }
        return nil
    }

    private struct File: Codable {
        var version = 1
        var records: [LedgerRecord] = []
    }

    @discardableResult
    private func ensureLoaded() -> Bool {
        guard !loaded else { return true }
        do {
            let file = try JSONDecoder().decode(File.self, from: Data(contentsOf: fileURL))
            guard file.version == 1 else { throw CocoaError(.fileReadUnknown) }
            records = Dictionary(file.records.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
        } catch CocoaError.fileReadNoSuchFile {
            records = [:]
        } catch {
            saveError = "无法读取已有消费记录，已保留原文件。"
            return false
        }
        loaded = true
        saveError = nil
        return true
    }

    @discardableResult
    private func persist(_ next: [LedgerKey: LedgerRecord]) -> Bool {
        do {
            try writeAtomically(next)
            records = next
            saveError = nil
            return true
        } catch {
            saveError = "无法写入本地消费记录，已保留原文件。"
            return false
        }
    }

    private func writeAtomically(_ nextRecords: [LedgerKey: LedgerRecord]) throws {
        let folder = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        var file = File()
        file.records = nextRecords.values.sorted { ($0.key.accountID, $0.key.source, $0.key.currency) < ($1.key.accountID, $1.key.source, $1.key.currency) }
        let data = try encoder.encode(file)
        let temporary = folder.appendingPathComponent(".finance-\(UUID().uuidString).tmp")
        guard FileManager.default.createFile(atPath: temporary.path, contents: data,
                                             attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        do {
            if FileManager.default.fileExists(atPath: fileURL.path) {
                _ = try FileManager.default.replaceItemAt(fileURL, withItemAt: temporary, backupItemName: nil, options: .usingNewMetadataOnly)
            } else {
                // First write: there is nothing to replace, so move the finished file into place in one step.
                try FileManager.default.moveItem(at: temporary, to: fileURL)
            }
        } catch {
            try? FileManager.default.removeItem(at: temporary)
            throw error
        }
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
    }

    // MARK: Queries

    public func record(for key: LedgerKey) -> LedgerRecord {
        queue.sync {
            ensureLoaded()
            return records[key] ?? LedgerRecord(key: key)
        }
    }

    public func allRecords() -> [LedgerRecord] {
        queue.sync {
            ensureLoaded()
            return records.values.sorted { ($0.key.accountID, $0.key.source, $0.key.currency) < ($1.key.accountID, $1.key.source, $1.key.currency) }
        }
    }

    // MARK: Recording

    public enum RecordOutcome: Equatable {
        case recorded
        case saveFailed
        case ignoredUnlimited
    }

    /// Adds one fresh successful reading for the given account identity. Unlimited subscriptions carry no amount
    /// and are not recorded; the currency of the snapshot selects (or creates) that currency's record, so a change
    /// of currency never mixes into another currency's history.
    @discardableResult
    public func record(_ snapshot: BalanceSnapshot, identity: LedgerIdentity, now: Date? = nil,
                       calendar: Calendar = .current) -> RecordOutcome {
        guard let amount = snapshot.amount, !snapshot.unlimited, amount.isFinite else { return .ignoredUnlimited }
        let unit = snapshot.unit.uppercased()
        let key = LedgerKey(identity: identity, currency: unit)
        let fetched = snapshot.fetchedAt
        return queue.sync {
            guard ensureLoaded() else { return .saveFailed }
            var record = records[key] ?? LedgerRecord(key: key)
            // Keep only analysis fields.
            let observation = BalanceObservation(fetchedAt: fetched, amount: amount, unit: unit, kind: snapshot.kind)
            if let last = record.observations.last, last.fetchedAt == observation.fetchedAt {
                // Same instant twice is the same sample; keep the lower reading as the baseline.
                if amount < last.amount { record.observations[record.observations.count - 1] = observation }
            } else {
                record.observations.append(observation)
            }
            let dayKey = CalendarDays.day(of: fetched, calendar: calendar)
            if let period = snapshot.period, let start = snapshot.windowStart, let end = snapshot.windowEnd {
                if period == .day, snapshot.evidence == .calendarDaily, start == dayKey, end == dayKey,
                   let total = snapshot.totalSpent() {
                    // A natural-day confirmed actual replaces the day's previous total (latest wins).
                    record.actualDays[dayKey] = ActualDay(day: dayKey, actualCost: total, models: snapshot.models,
                                                          tokens: Self.tokenSum(snapshot.models), windowStart: start, windowEnd: end)
                } else if snapshot.evidence == .rolling, unit == "USD", let total = snapshot.totalSpent() {
                    // Rolling 24h/7d/30d totals are stored as the latest total for that period, never summed.
                    // Model rows are kept only here, beside the window they were reported for.
                    record.windowTotals[period.storageValue] = WindowTotal(period: period, start: start, end: end, total: total,
                                                                           fetchedAt: fetched, models: snapshot.models)
                }
            }
            var next = records
            next[key] = record
            let today = CalendarDays.day(of: now ?? fetched, calendar: calendar)
            let oldest = CalendarDays.adding(days: 1 - Self.retentionDays, to: today, calendar: calendar) ?? today
            let start = calendar.startOfDay(for: now ?? fetched)
            let cutoff = calendar.date(byAdding: .day, value: 1 - Self.retentionDays, to: start) ?? start
            for (key, item) in next {
                var retained = item
                if let first = item.observations.first, first.fetchedAt < cutoff {
                    retained.observations.removeAll { $0.fetchedAt < cutoff }
                }
                retained.actualDays = item.actualDays.filter { $0.key >= oldest }
                retained.windowTotals = item.windowTotals.filter { $0.value.end >= oldest }
                next[key] = retained.isEmpty ? nil : retained
            }
            return persist(next) ? .recorded : .saveFailed
        }
    }

    static func tokenSum(_ models: [ModelUsage]) -> Int? {
        let tokens = models.compactMap(\.tokens)
        return tokens.count == models.count && !tokens.isEmpty ? tokens.reduce(0, +) : nil
    }

    /// Clears every currency for an account, including sources previously used by that account.
    public func clearAccount(_ accountID: String) {
        queue.sync {
            guard ensureLoaded() else { return }
            let retained = records.filter { $0.key.accountID != accountID.uppercased() }
            if retained.count != records.count { persist(retained) }
        }
    }
}

public extension BalanceSnapshot {
    /// Confirmed total spent in the requested window when the provider gives one as a sum (usageTotal) rather than
    /// only per-model rows. Rows' actual_cost sum is used only when every row has one and no total was given; a row
    /// without a cost makes the total unknown rather than guessing zero.
    func totalSpent() -> Decimal? {
        guard evidence != .balanceOnly, period != nil else { return nil }
        if let usageTotal { return usageTotal >= 0 ? usageTotal : nil }
        guard !models.isEmpty else { return nil }
        var sum = Decimal.zero
        for model in models {
            guard let cost = model.actualCost, cost.isFinite, cost >= 0 else { return nil }
            sum += cost
        }
        return sum
    }
}
