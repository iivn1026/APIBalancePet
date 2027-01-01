import APIBalancePetCore
import Foundation
import SwiftUI

/// Per-account runtime state shown in the panel and menu bar label.
struct AccountState {
    var snapshot: BalanceSnapshot?
    var error: String?
    /// True while a request is in flight.
    var isLoading = false
    /// True when the snapshot is older than one refresh interval.
    var isStale = false
    var lastAttempt: Date?
}

@MainActor
final class AppModel: ObservableObject {
    @Published private(set) var store = StoredSettings()
    @Published private(set) var states: [UUID: AccountState] = [:]
    @Published var loadError: String?

    private let settings: SettingsStore
    private let session: URLSession
    private var refreshTask: Task<Void, Never>?
    /// Per-account request numbers: one account's refresh never invalidates another account's answer.
    private var refreshes = RefreshTracker()
    private let preview: Bool

    init(settings: SettingsStore = SettingsStore(), session: URLSession = BalanceService.sharedSession,
         preview: Bool = false) {
        self.settings = settings
        self.session = session
        self.preview = preview
        if preview {
            store = AppModel.previewSettings
            states = AppModel.previewStates
        } else {
            load()
            startTimer()
            // Fetch right away so the menu bar shows a balance without waiting for a click.
            refreshAll()
        }
    }

    // MARK: Querying

    var intervalSeconds: Int { store.intervalSeconds }
    var showsUsage: Bool { store.showsUsage }
    var usagePeriod: UsagePeriod { store.usagePeriod }
    var menuBarAccountID: UUID? { store.menuBarAccountID }

    var menuBarAccount: StoredAccount? {
        store.menuBarAccountID.flatMap { id in store.accounts.first { $0.id == id } }
            ?? store.accounts.first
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
        guard !preview, !account.address.isEmpty, !account.key.isEmpty else { return }
        let generation = refreshes.begin(account.id)
        states[account.id, default: AccountState()].isLoading = true
        states[account.id]?.lastAttempt = Date()
        let period = store.showsUsage ? store.usagePeriod : nil
        let session = self.session
        Task { [weak self] in
            let result: Result<BalanceSnapshot, BalanceError>
            do {
                result = .success(try await BalanceService.fetch(account, period: period, session: session))
            } catch let error as BalanceError {
                result = .failure(error)
            } catch {
                result = .failure(BalanceError.network)
            }
            guard let self, self.refreshes.accepts(account.id, token: generation) else { return }
            self.apply(result, to: account.id)
        }
    }

    private func apply(_ result: Result<BalanceSnapshot, BalanceError>, to id: UUID) {
        var state = states[id] ?? AccountState()
        state.isLoading = false
        state.isStale = false
        switch result {
        case .success(let snapshot):
            state.snapshot = snapshot
            state.error = nil
        case .failure(let error):
            state.error = error.message
        }
        states[id] = state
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
        let merged = store.merge(draft)
        try settings.save(merged)
        store = merged
        let known = Set(merged.accounts.map { $0.id })
        states = states.filter { known.contains($0.key) }
        refreshAll()
    }

    func setMenuBarAccount(_ id: UUID?) {
        guard !preview else { return }
        store.menuBarAccountID = id
        try? settings.save(store)
    }

    func quit() {
        NSApp.terminate(nil)
    }

    // MARK: Timer

    private func startTimer() {
        refreshTask?.cancel()
        refreshTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let seconds = UInt64(max(60, self.intervalSeconds))
                try? await Task.sleep(nanoseconds: seconds * 1_000_000_000)
                guard !Task.isCancelled else { return }
                self.markStale()
                self.refreshAll()
            }
        }
    }

    private func markStale() {
        for (id, var state) in states where state.snapshot != nil {
            state.isStale = true
            states[id] = state
        }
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
        settings.menuBarAccountID = settings.accounts.first?.id
        return settings
    }()

    static let previewStates: [UUID: AccountState] = {
        let now = Date()
        let models = [
            ModelUsage(model: "example-model", tokens: 1_234_567, actualCost: Decimal(string: "0.001235")),
            ModelUsage(model: "example-large", tokens: nil, actualCost: nil),
        ]
        let low = BalanceSnapshot(amount: Decimal(string: "3.20")!, unit: "USD", kind: .wallet,
                                  unlimited: false, models: models, fetchedAt: now)
        let healthy = BalanceSnapshot(amount: Decimal(string: "48.00")!, unit: "USD", kind: .wallet,
                                      unlimited: false, models: models, fetchedAt: now.addingTimeInterval(-900))
        let ids = previewSettings.accounts.map { $0.id }
        return [
            ids[0]: AccountState(snapshot: low, lastAttempt: now),
            ids[1]: AccountState(snapshot: healthy, error: "网络连接失败，请检查网络或请求地址。",
                                 lastAttempt: now.addingTimeInterval(-60)),
        ]
    }()
}

struct ValidationError: LocalizedError {
    let messages: [String]
    var errorDescription: String? { messages.joined(separator: "\n") }
}
