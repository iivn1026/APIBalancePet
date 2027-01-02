import APIBalancePetCore
import Foundation
import SwiftUI

/// Per-account runtime state shown in the panel and menu bar label.
struct AccountState {
    var refresh = BalanceRefreshState()
    var summary: SpendingSummary?
    var snapshot: BalanceSnapshot? { refresh.snapshot }
    var error: String? { refresh.error }
    var isLoading: Bool { refresh.isLoading }
    var isStale: Bool { refresh.isStale }
    var lastAttempt: Date? { refresh.lastAttempt }
}

@MainActor
final class AppModel: ObservableObject {
    @Published private(set) var store = StoredSettings()
    @Published private(set) var states: [UUID: AccountState] = [:]
    @Published var loadError: String?

    @Published private(set) var notificationStatus: NotificationAuthorization = .notDetermined
    private let finance: FinanceModel
    private let notifier = BudgetNotifier()
    private var requests: [UUID: Task<Void, Never>] = [:]
    private var wakeTask: Task<Void, Never>?
    private var permissionTask: Task<Void, Never>?
    private var schedule = RefreshSchedule()
    private let settings: SettingsStore
    private let session: URLSession
    private var refreshTask: Task<Void, Never>?
    /// Per-account request numbers: one account's refresh never invalidates another account's answer.
    private var refreshes = RefreshTracker()
    private let preview: Bool

    init(settings: SettingsStore = SettingsStore(), session: URLSession = BalanceService.sharedSession,
         preview: Bool = false) {
        self.settings = settings
        let history = FinanceModel.environmentFileURL()
            ?? settings.fileURL.deletingLastPathComponent().appendingPathComponent("finance.json")
        self.finance = FinanceModel(fileURL: history)
        self.session = session
        self.preview = preview
        if preview {
            store = AppModel.previewSettings
            states = AppModel.previewStates
        } else {
            load()
            restoreBalances()
            startTimer()
            watchWake()
            updatePermission(request: false)
            // Fetch right away so the menu bar shows a balance without waiting for a click.
            refreshAll()
        }
    }

    deinit {
        refreshTask?.cancel()
        wakeTask?.cancel()
        permissionTask?.cancel()
        for request in requests.values { request.cancel() }
    }

    // MARK: Querying

    var intervalSeconds: Int { store.intervalSeconds }
    var showsUsage: Bool { store.showsUsage }
    var usagePeriod: UsagePeriod { store.usagePeriod }
    var menuBarAccountID: UUID? { store.menuBarAccountID }

    var menuBarAccount: StoredAccount? {
        store.menuBarAccountID.flatMap { id in store.accounts.first { $0.id == id && $0.isEnabled } }
            ?? store.accounts.first(where: \.isEnabled)
    }

    var accounts: [StoredAccount] { store.accounts }

    var draft: SettingsDraft { store.draft() }

    func state(for account: StoredAccount) -> AccountState { states[account.id] ?? AccountState() }

    func refreshAll() {
        guard !preview else { return }
        for account in store.accounts where account.isEnabled {
            refresh(account)
        }
    }

    func refresh(_ account: StoredAccount) {
        let id = account.id
        guard !preview, account.isEnabled, requests[id] == nil,
              store.accounts.contains(where: { $0.id == id && $0.isEnabled && $0.key == account.key && $0.source == account.source })
        else { return }
        let generation = refreshes.begin(id)
        states[id, default: AccountState()].refresh.begin(at: Date())
        let period = store.showsUsage ? store.usagePeriod : nil
        let session = self.session
        requests[id] = Task { [weak self] in
            let result: Result<BalanceSnapshot, BalanceError>
            do {
                guard !account.key.isEmpty else { throw BalanceError.invalidEndpoint("请在连接设置中填写 API Key。") }
                result = .success(try await BalanceService.fetch(account, period: period, session: session))
            } catch let error as BalanceError {
                result = .failure(error)
            } catch {
                result = .failure(.network)
            }
            guard let self, !Task.isCancelled, self.refreshes.accepts(id, token: generation) else { return }
            defer {
                if self.refreshes.accepts(id, token: generation) { self.requests[id] = nil }
            }
            var state = self.state(for: account)
            state.refresh.complete(result, at: Date(), interval: self.intervalSeconds)
            if state.snapshot?.unlimited == true || state.snapshot?.unit.uppercased() != state.summary?.currency
                || state.summary?.days.last?.day != CalendarDays.day(of: Date()) {
                state.summary = nil
            }
            self.states[id] = state
            if case .success(let snapshot) = result, !state.isStale, !snapshot.unlimited {
                await self.record(snapshot, for: account)
            } else if case .failure = result, let snapshot = state.snapshot, state.summary == nil {
                let key = LedgerKey(identity: account.ledgerIdentity, currency: snapshot.unit)
                let record = self.finance.record(for: key)
                if !record.isEmpty {
                    let summary = await Task.detached(priority: .utility) {
                        SpendingSummary(record: record, now: Date())
                    }.value
                    if !Task.isCancelled { self.states[id]?.summary = summary }
                }
            }
        }
    }

    private func restoreBalances() {
        let records = finance.allRecords()
        let cutoff = Calendar.current.date(byAdding: .day, value: -89, to: Calendar.current.startOfDay(for: Date()))!
        for account in accounts where account.isEnabled {
            let matching = records.filter { $0.key.identity == account.ledgerIdentity }
            guard let last = matching.compactMap({ $0.observations.last }).max(by: { $0.fetchedAt < $1.fetchedAt }),
                  last.fetchedAt >= cutoff else { continue }
            let snapshot = BalanceSnapshot(amount: last.amount, unit: last.unit, kind: last.kind, unlimited: false,
                                           models: [], fetchedAt: last.fetchedAt, provider: account.provider)
            var state = AccountState(refresh: BalanceRefreshState(snapshot: snapshot))
            state.refresh.expire(at: Date(), interval: intervalSeconds)
            states[account.id] = state
        }
    }

    private func record(_ snapshot: BalanceSnapshot, for account: StoredAccount) async {
        let id = account.id
        let identity = account.ledgerIdentity
        let key = LedgerKey(identity: identity, currency: snapshot.unit.uppercased())
        finance.record(snapshot, identity: identity)
        if let error = finance.lastSaveError {
            loadError = "消费记录保存失败：" + error
            return
        }
        if loadError?.hasPrefix("消费记录保存失败") == true { loadError = nil }
        let record = finance.record(for: key)
        let now = Date()
        let summary = await Task.detached(priority: .utility) {
            SpendingSummary(record: record, now: now)
        }.value
        guard !Task.isCancelled else { return }
        states[id]?.summary = summary
        guard account.budget.applies(to: snapshot.unit), !state(for: account).isStale else { return }
        await permissionTask?.value
        guard !Task.isCancelled else { return }
        let events = await BudgetMonitor.consider(record: record, accountName: account.name,
                                                  settings: account.budget, now: now, notifier: nil)
        for event in events {
            guard !Task.isCancelled, !state(for: account).isStale,
                  Date().timeIntervalSince(snapshot.fetchedAt) < Double(intervalSeconds),
                  event.period.key(for: Date()) == event.periodKey else { return }
            let status = await notifier.authorization
            guard !Task.isCancelled else { return }
            notificationStatus = status
            guard status == .authorized, await notifier.deliver(event), !Task.isCancelled,
                  let index = store.accounts.firstIndex(where: { $0.id == id }) else { continue }
            var receipts: [AlertReceipt] = []
            // Crossing 100% also consumes 80%. A tied daily/monthly alert is delivered once.
            for period in BudgetPeriod.allCases {
                guard let spend = summary.spend(period).amount, let limit = account.budget.limit(for: period),
                      let reached = BudgetTier.reached(spend: spend, budget: limit) else { continue }
                for tier in BudgetTier.allCases where tier <= reached {
                    let receipt = AlertReceipt(identity: identity, currency: summary.currency, period: period,
                                               periodKey: period.key(for: now), tier: tier)
                    if !store.accounts[index].budget.alertReceipts.contains(receipt) { receipts.append(receipt) }
                }
            }
            store.accounts[index].budget.alertReceipts.append(contentsOf: receipts)
            if !settings.saveReceipts(receipts, account: id) { loadError = "预算提醒记录保存失败，重启后可能再次提醒。" }
        }
    }

    func clearHistory(_ id: UUID) {
        guard !preview else { return }
        cancel(id)
        finance.clearAccount(id.uuidString)
        if let error = finance.lastSaveError {
            loadError = "清除记录失败：" + error
        } else {
            states[id]?.summary = nil
            loadError = nil
        }
    }

    private func cancel(_ id: UUID) {
        refreshes.begin(id)
        requests.removeValue(forKey: id)?.cancel()
        states[id]?.refresh.cancel()
    }

    private func updatePermission(request: Bool) {
        permissionTask?.cancel()
        guard accounts.contains(where: { $0.isEnabled && $0.budget.enabled }) else { return }
        permissionTask = Task { [weak self, notifier] in
            let status = request ? await notifier.requestAuthorization() : await notifier.authorization
            guard !Task.isCancelled else { return }
            self?.notificationStatus = status
        }
    }

    // MARK: Settings

    func load() {
        do {
            store = try settings.load()
            loadError = nil
        } catch {
            loadError = "无法读取配置：\(error.localizedDescription)"
        }
        let known = Set(store.accounts.map { $0.id })
        states = states.filter { known.contains($0.key) }
    }

    func save(_ draft: SettingsDraft) throws {
        guard !preview else { return }
        let problems = SettingsValidator.errors(for: draft)
        guard problems.isEmpty else { throw ValidationError(messages: problems) }
        var merged = store.merge(draft)
        var replaced = Set<UUID>()
        for old in accounts {
            guard let index = merged.accounts.firstIndex(where: { $0.id == old.id }) else {
                replaced.insert(old.id)
                continue
            }
            let updated = merged.accounts[index]
            if old.source != updated.source || old.key != updated.key {
                replaced.insert(old.id)
                merged.accounts[index].budget.alertReceipts.removeAll()
            }
        }
        for account in merged.accounts where account.budget.enabled {
            if account.budget.daily == nil && account.budget.monthly == nil {
                throw ValidationError(messages: ["请为“\(account.name)”填写日预算或月预算。"])
            }
        }
        try settings.save(merged)
        for id in Array(requests.keys) { cancel(id) }
        loadError = nil
        for id in replaced {
            states.removeValue(forKey: id)
            finance.clearAccount(id.uuidString)
            if let error = finance.lastSaveError { loadError = "旧记录清除失败：" + error }
        }
        store = merged
        startTimer()
        updatePermission(request: true)
        refreshAll()
    }

    func setMenuBarAccount(_ id: UUID?) {
        guard !preview else { return }
        store.menuBarAccountID = id
        try? settings.save(store)
    }

    func quit() {
        refreshTask?.cancel()
        wakeTask?.cancel()
        permissionTask?.cancel()
        for id in Array(requests.keys) { cancel(id) }
        NSApp.terminate(nil)
    }

    // MARK: Timer

    private func startTimer() {
        refreshTask?.cancel()
        schedule.reset(at: Date(), intervalSeconds: intervalSeconds)
        checkDeadline()
        refreshTask = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(5)) } catch { return }
                guard let self else { return }
                self.checkDeadline()
            }
        }
    }

    private func watchWake() {
        wakeTask = Task { [weak self] in
            let center = NSWorkspace.shared.notificationCenter
            for await _ in center.notifications(named: NSWorkspace.didWakeNotification) {
                guard let self, !Task.isCancelled else { return }
                self.checkDeadline()
            }
        }
    }

    private func checkDeadline() {
        let now = Date()
        for (id, var state) in states {
            state.refresh.expire(at: now, interval: intervalSeconds)
            if state.isStale != states[id]?.isStale { states[id] = state }
        }
        if schedule.takeDue(at: now) { refreshAll() }
    }

    // MARK: Preview data

    static let previewSettings: StoredSettings = {
        var settings = StoredSettings()
        settings.accounts = [
            StoredAccount(name: "示例站点", address: "https://example.com", apiPath: "/v1/usage",
                          threshold: 5, key: ""),
            StoredAccount(name: "备用量", address: "https://backup.example.com", apiPath: "/v1/usage",
                          threshold: 1, key: ""),
        ]
        settings.accounts[0].budget = BudgetSettings(enabled: true, daily: 1, monthly: 25, currency: "USD")
        settings.menuBarAccountID = settings.accounts.first?.id
        return settings
    }()

    static let previewStates: [UUID: AccountState] = {
        let now = Date()
        let models = [
            ModelUsage(model: "example-model", tokens: 1_234_567, actualCost: Decimal(string: "0.001235")),
            ModelUsage(model: "example-large", tokens: nil, actualCost: nil),
        ]
        let today = CalendarDays.day(of: now)
        let low = BalanceSnapshot(amount: Decimal(string: "3.20")!, unit: "USD", kind: .wallet,
                                  unlimited: false, models: models, fetchedAt: now, period: .day,
                                  windowStart: today, windowEnd: today)
        let healthy = BalanceSnapshot(amount: Decimal(string: "48.00")!, unit: "USD", kind: .wallet,
                                      unlimited: false, models: models, fetchedAt: now.addingTimeInterval(-900))
        let ids = previewSettings.accounts.map { $0.id }
        var record = LedgerRecord(key: LedgerKey(identity: previewSettings.accounts[0].ledgerIdentity, currency: "USD"))
        record.observations = [BalanceObservation(fetchedAt: now, amount: 3.20, unit: "USD", kind: .wallet)]
        for (index, cents) in [85, 49, 70, 32, 51, 30, 76].enumerated() {
            if let day = CalendarDays.adding(days: -index, to: today) {
                record.actualDays[day] = ActualDay(day: day, actualCost: Decimal(cents) / 100)
            }
        }
        return [
            ids[0]: AccountState(refresh: BalanceRefreshState(snapshot: low, lastAttempt: now),
                                 summary: SpendingSummary(record: record, now: now)),
            ids[1]: AccountState(refresh: BalanceRefreshState(snapshot: healthy, error: "网络连接失败，请检查网络或请求地址。",
                                                             lastAttempt: now.addingTimeInterval(-60))),
        ]
    }()
}

struct ValidationError: LocalizedError {
    let messages: [String]
    var errorDescription: String? { messages.joined(separator: "\n") }
}
