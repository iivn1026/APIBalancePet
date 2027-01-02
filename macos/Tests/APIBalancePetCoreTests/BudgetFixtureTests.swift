@testable import APIBalancePetCore
import XCTest

/// Simulated notification receiver: records what the app would hand to the system and keeps the receipts that
/// would be persisted in settings, so restarts (a new evaluator over the same receipts) can be tested.
final class FakeNotifier: NotificationDelivering {
    var delivered: [BudgetEvent] = []
    var receipts: [AlertReceipt] = []
    var authorization = NotificationAuthorization.denied

    func requestAuthorization() async -> NotificationAuthorization { authorization }

    func deliver(_ alert: BudgetEvent) async -> Bool {
        guard authorization == .authorized else { return false }
        delivered.append(alert)
        return true
    }

    /// The fake receiver keeps its own durable receipts (like the app's stored state after a restart).
    func recordDelivery(_ receipt: AlertReceipt) {
        if !receipts.contains(receipt) { receipts.append(receipt) }
    }
}

final class BudgetFixtureTests: XCTestCase {
    private func dec(_ text: String) -> Decimal { Decimal(string: text, locale: Locale(identifier: "en_US_POSIX"))! }

    /// Evaluates one step of a fixture: the spend measure is turned into the record's actual or observation data.
    private func evaluate(_ step: [String: Any], budget: Decimal, now: Date, calendar: Calendar, accountID: String,
                          currency: String, notifier: FakeNotifier, settings: inout BudgetSettings) async -> [BudgetTier] {
        let spendAmount = dec(step["spend"] as! String)
        let selected = step["selected"] as! String
        var record = LedgerRecord(key: LedgerKey(accountID: accountID, source: "generic:gw/v1/usage", currency: currency))
        if selected == "actual" {
            let day = CalendarDays.day(of: now, calendar: calendar)
            record.actualDays[day] = ActualDay(day: day, actualCost: spendAmount)
        } else {
            let day = CalendarDays.day(of: now, calendar: calendar)
            record.actualDays[day] = ActualDay(day: day, actualCost: 0)
            // An estimate on the day: spending this much between two same-day snapshots (the first drop may be a rise
            // only when spend is 0).
            let start = now.addingTimeInterval(-3600)
            record.observations = [
                BalanceObservation(fetchedAt: start, amount: 1000, unit: currency, kind: .wallet),
                BalanceObservation(fetchedAt: now, amount: 1000 - spendAmount, unit: currency, kind: .wallet),
            ]
            record.actualDays[day] = nil
        }
        let enabled = (step["budgetEnabled"] as? Bool) ?? true
        let stale = (step["stale"] as? Bool) ?? false
        let failed = (step["failed"] as? Bool) ?? false
        settings = BudgetSettings(enabled: enabled, daily: budget, monthly: nil, alertReceipts: notifier.receipts.filter { $0.currency == currency }, currency: "USD")
        let events = await BudgetMonitor.consider(record: record, accountName: "Test", settings: settings, now: now,
                                                  calendar: calendar, stale: stale, failed: failed, notifier: notifier)
        return events.map(\.tier)
    }

    func testSharedBudgetScenariosThroughTheMonitor() async throws {
        let root = try Fixtures.json("budget")
        let budget = dec(root["budget"] as! String)
        let calendar = Fixtures.shanghai
        let account = "4D5F4DCF-6593-4E96-BF5F-0AA232465009"
        for item in root["cases"] as! [[String: Any]] {
            let name = item["name"] as! String
            let notifier = FakeNotifier()
            notifier.authorization = .authorized
            var settings = BudgetSettings(enabled: true, daily: budget, monthly: nil, currency: "USD")
            var tiers: [[BudgetTier]] = []
            let steps = item["steps"] as! [[String: Any]]
            // A restart between refreshes: a fresh evaluation over the same persisted receipts changes nothing.
            if name == "repeated-alerts-in-same-day-stay-deduplicated" {
                // Also check restart semantics explicitly below.
            }
            for step in steps {
                let now = Fixtures.date(step["localNoon"] as! String)
                tiers.append(await evaluate(step, budget: budget, now: now, calendar: calendar, accountID: account, currency: "USD",
                                            notifier: notifier, settings: &settings))
            }
            let expected = steps.map { ($0["expectAlerts"] as! [String]).compactMap { BudgetTier(rawValue: $0 == "warning" ? 80 : 100) } }
            XCTAssertEqual(tiers, expected, name)
            _ = steps
        }
    }

    func testRestartKeepsDeduplicationAndNewPeriodRestores() async throws {
        let calendar = Fixtures.shanghai
        let budget = Decimal(100)
        let account = "ACC-1"
        let noon = Fixtures.localNoon("2027-03-01", calendar: calendar)
        let notifier = FakeNotifier()
        notifier.authorization = .authorized
        var settings = BudgetSettings(enabled: true, daily: budget, monthly: nil, currency: "USD")
        var record = LedgerRecord(key: LedgerKey(accountID: account, source: "generic:gw/v1/usage", currency: "USD"))
        record.actualDays["2027-03-01"] = ActualDay(day: "2027-03-01", actualCost: 81)
        let first = await BudgetMonitor.consider(record: record, accountName: "A", settings: settings, now: noon, calendar: calendar, notifier: notifier)
        XCTAssertEqual(first.map(\.tier), [.warning])
        XCTAssertEqual(notifier.receipts.count, 1)
        // "Restart": the receipts come back from settings.json; a fresh evaluation must not re-fire.
        settings.alertReceipts = notifier.receipts
        let again = await BudgetMonitor.consider(record: record, accountName: "A", settings: settings, now: noon.addingTimeInterval(300), calendar: calendar, notifier: notifier)
        XCTAssertTrue(again.isEmpty)
        // Exceeding the budget fires the 100% tier once, the 80% tier is already silenced.
        record.actualDays["2027-03-01"] = ActualDay(day: "2027-03-01", actualCost: 102)
        let over = await BudgetMonitor.consider(record: record, accountName: "A", settings: settings, now: noon.addingTimeInterval(600), calendar: calendar, notifier: notifier)
        XCTAssertEqual(over.map(\.tier), [.exceeded])
        settings.alertReceipts = notifier.receipts
        // Next day: the daily period key changes, the warning can fire again for the new day.
        let next = Fixtures.localNoon("2027-03-02", calendar: calendar)
        record.actualDays["2027-03-02"] = ActualDay(day: "2027-03-02", actualCost: 85)
        let restored = await BudgetMonitor.consider(record: record, accountName: "A", settings: settings, now: next, calendar: calendar, notifier: notifier)
        XCTAssertEqual(restored.map(\.tier), [.warning])
        XCTAssertEqual(restored.first?.periodKey, "2027-03-02")
        XCTAssertEqual(notifier.delivered.count, 3)
    }

    func testEstimatesAreLabelledAndCurrencyAndBudgetAreIsolated() async throws {
        let calendar = Fixtures.shanghai
        let noon = Fixtures.localNoon("2027-03-01", calendar: calendar)
        var record = LedgerRecord(key: LedgerKey(accountID: "ACC-1", source: "generic:gw/v1/usage", currency: "USD"))
        // 119 -> 20 is an estimated spend of 99 (99% of the 100 budget: the 80% tier).
        record.observations = [
            BalanceObservation(fetchedAt: noon.addingTimeInterval(-1800), amount: 119, unit: "USD", kind: .wallet),
            BalanceObservation(fetchedAt: noon, amount: 20, unit: "USD", kind: .wallet),
        ]
        let notifier = FakeNotifier()
        notifier.authorization = .authorized
        // A CNY budget does not see the USD spend, and a USD budget with CNY spend does not fire.
        let settings = BudgetSettings(enabled: true, daily: 100, monthly: nil, currency: "USD")
        let cnyRecord = LedgerRecord(key: LedgerKey(accountID: "ACC-1", source: "generic:gw/v1/usage", currency: "CNY"))
        let wrong = await BudgetMonitor.consider(record: cnyRecord, accountName: "A", settings: settings, now: noon, calendar: calendar, notifier: notifier)
        XCTAssertTrue(wrong.isEmpty)
        let events = await BudgetMonitor.consider(record: record, accountName: "A", settings: settings, now: noon, calendar: calendar, notifier: notifier)
        XCTAssertEqual(events.count, 1)
        XCTAssertEqual(events.first?.tier, .warning)
        XCTAssertEqual(events.first?.spend, 99)
        XCTAssertEqual(events.first?.source, .estimated, "estimate-sourced alert must be labelled as estimated")
        XCTAssertEqual(events.first?.currency, "USD")
        XCTAssertEqual(events.first?.identity.source, "generic:gw/v1/usage")
        let body = BudgetMonitor.notificationContent(for: events[0], name: "A")
        XCTAssertTrue(body.body.contains("估算"), "notification text must say the amount is estimated: \(body.body)")
    }

    func testEstimatedAndMixedAlertsAreLabelledActualIsNot() {
        let alert = BudgetEvent(identity: LedgerIdentity(accountID: "a", source: "s"), accountID: "a", accountName: "A", currency: "USD", period: .day,
                                periodKey: "2027-03-01", tier: .warning, budget: 100, spend: 85, source: .estimated, systemDelivered: true)
        XCTAssertTrue(BudgetMonitor.notificationContent(for: alert, name: "A").body.contains("估算"))
        let actual = BudgetEvent(identity: LedgerIdentity(accountID: "a", source: "s"), accountID: "a", accountName: "A", currency: "USD", period: .day,
                                 periodKey: "2027-03-01", tier: .warning, budget: 100, spend: 85, source: .actual, systemDelivered: true)
        XCTAssertFalse(BudgetMonitor.notificationContent(for: actual, name: "A").body.contains("估算"))
        XCTAssertTrue(BudgetMonitor.notificationContent(for: actual, name: "A").title.contains("接近预算"))
    }

    func testDeniedPermissionKeepsInAppHintAndNoReceipt() async {
        let calendar = Fixtures.shanghai
        let noon = Fixtures.localNoon("2027-03-01", calendar: calendar)
        var record = LedgerRecord(key: LedgerKey(accountID: "ACC-1", source: "s", currency: "USD"))
        record.actualDays["2027-03-01"] = ActualDay(day: "2027-03-01", actualCost: 120)
        let notifier = FakeNotifier()
        notifier.authorization = .denied
        let events = await BudgetMonitor.consider(record: record, accountName: "A", settings: BudgetSettings(enabled: true, daily: 100, monthly: nil, currency: "USD"),
                                                  now: noon, calendar: calendar, notifier: notifier)
        XCTAssertEqual(events.map(\.tier), [.exceeded], "the crossing is reported to the app even when the system notification is unavailable")
        XCTAssertEqual(events.first?.systemDelivered, false)
        XCTAssertTrue(notifier.receipts.isEmpty, "an alert that was not delivered by the system is not marked as delivered")
        XCTAssertTrue(notifier.delivered.isEmpty)
    }

    func testDisabledBudgetAndStaleOrFailedResultsNeverAlert() async {
        let calendar = Fixtures.shanghai
        let noon = Fixtures.localNoon("2027-03-01", calendar: calendar)
        var record = LedgerRecord(key: LedgerKey(accountID: "A", source: "s", currency: "USD"))
        record.actualDays["2027-03-01"] = ActualDay(day: "2027-03-01", actualCost: 200)
        let notifier = FakeNotifier()
        notifier.authorization = .authorized
        let off = await BudgetMonitor.consider(record: record, accountName: "A", settings: BudgetSettings(enabled: false, daily: 100, monthly: nil, currency: "USD"), now: noon, calendar: calendar, notifier: notifier)
        XCTAssertTrue(off.isEmpty)
        let on = BudgetSettings(enabled: true, daily: 100, monthly: nil, currency: "USD")
        let stale = await BudgetMonitor.consider(record: record, accountName: "A", settings: on, now: noon, calendar: calendar, stale: true, notifier: notifier)
        XCTAssertTrue(stale.isEmpty)
        let failed = await BudgetMonitor.consider(record: record, accountName: "A", settings: on, now: noon, calendar: calendar, failed: true, notifier: notifier)
        XCTAssertTrue(failed.isEmpty)
        // Nothing persisted for the suppressed attempts, so the first good reading still alerts.
        let fresh = await BudgetMonitor.consider(record: record, accountName: "A", settings: on, now: noon, calendar: calendar, notifier: notifier)
        XCTAssertEqual(fresh.map(\.tier), [.exceeded])
    }

    func testMonthBudgetSumsDaysAndSurvivesRestart() async {
        let calendar = Fixtures.shanghai
        let notifier = FakeNotifier()
        notifier.authorization = .authorized
        var settings = BudgetSettings(enabled: true, daily: nil, monthly: 100, currency: "USD")
        // The ledger accumulates the month's days, as the app's history does; it survives "restarts" because receipts do.
        var record = LedgerRecord(key: LedgerKey(accountID: "A", source: "s", currency: "USD"))
        for (day, amount) in [("2027-03-10", Decimal(40)), ("2027-03-11", Decimal(45)), ("2027-03-12", Decimal(15))] { // 40 + 45 + 15 = 100
            record.actualDays[day] = ActualDay(day: day, actualCost: amount)
            let noon = Fixtures.localNoon(day, calendar: calendar)
            let events = await BudgetMonitor.consider(record: record, accountName: "A", settings: settings, now: noon, calendar: calendar, notifier: notifier)
            settings.alertReceipts = notifier.receipts
            switch day {
            case "2027-03-10": XCTAssertTrue(events.isEmpty)
            case "2027-03-11": XCTAssertEqual(events.map(\.tier), [.warning]); XCTAssertEqual(events.first?.period, .month); XCTAssertEqual(events.first?.periodKey, "2027-03")
            default: XCTAssertEqual(events.map(\.tier), [.exceeded])
            }
        }
        // Next month starts a fresh budget: the March receipts do not silence April.
        let april = Fixtures.localNoon("2027-04-02", calendar: calendar)
        record.actualDays["2027-04-02"] = ActualDay(day: "2027-04-02", actualCost: 90)
        let events = await BudgetMonitor.consider(record: record, accountName: "A", settings: settings, now: april, calendar: calendar, notifier: notifier)
        XCTAssertEqual(events.map(\.tier), [.warning])
        XCTAssertEqual(events.first?.periodKey, "2027-04")
        XCTAssertEqual(events.first?.spend, 90, "April only: March's 95 is not part of the new month")
    }

    func testBudgetSettingsDefaultsAndValidation() {
        let fresh = BudgetSettings()
        XCTAssertFalse(fresh.enabled)
        XCTAssertNil(fresh.daily)
        XCTAssertNil(fresh.monthly)
        XCTAssertEqual(BudgetTier.warning.rawValue, 80)
        XCTAssertEqual(BudgetTier.reached(spend: 79.99, budget: 100), nil)
        XCTAssertEqual(BudgetTier.reached(spend: 80, budget: 100), .warning)
        XCTAssertEqual(BudgetTier.reached(spend: 99.99, budget: 100), .warning)
        XCTAssertEqual(BudgetTier.reached(spend: 100, budget: 100), .exceeded)
        XCTAssertNil(BudgetTier.reached(spend: 200, budget: 0))
        var draft = SettingsDraft()
        draft.accounts = [AccountDraft(name: "a", address: "https://example.com", apiPath: "/v1/usage", key: "k")]
        draft.accounts[0].budget = BudgetSettings(enabled: true, daily: 0, monthly: -5, currency: "USD")
        let errors = SettingsValidator.errors(for: draft)
        XCTAssertTrue(errors.contains { $0.contains("日预算需为正数") })
        XCTAssertTrue(errors.contains { $0.contains("月预算需为正数") }, "every invalid budget is reported at once")
        draft.accounts[0].budget = BudgetSettings(enabled: false, daily: 0, monthly: nil, currency: "USD")
        XCTAssertTrue(SettingsValidator.errors(for: draft).isEmpty, "a disabled budget ignores zero/empty values")
        draft.accounts[0].budget = BudgetSettings(enabled: true, daily: Decimal(string: "12.5")!, monthly: 300, currency: "USD")
        XCTAssertTrue(SettingsValidator.errors(for: draft).isEmpty)
    }

    func testBudgetModelNotifiesOncePerCrossingAndPersistsReceipts() async {
        let calendar = Fixtures.shanghai
        let noon = Fixtures.localNoon("2027-03-01", calendar: calendar)
        let fake = FakeNotifier()
        fake.authorization = .authorized
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("apibalancepet-fin-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let settingsFile = folder.appendingPathComponent("settings.json")
        let account = StoredAccount(name: "A", address: "https://example.com", apiPath: "/v1/usage", threshold: 5, key: "k",
                                    budget: BudgetSettings(enabled: true, daily: 100, monthly: nil, currency: "USD"))
        let store = SettingsStore(fileURL: settingsFile)
        // Keep the test entirely file-based. Loading account credentials would consult the login keychain.
        try! JSONEncoder().encode(StoredSettings(accounts: [account])).write(to: settingsFile)
        func savedSettings() throws -> StoredSettings {
            try JSONDecoder().decode(StoredSettings.self, from: Data(contentsOf: settingsFile))
        }
        let key = LedgerKey(identity: account.ledgerIdentity, currency: "USD")
        func feed(_ amount: String, now: Date = noon) async -> [BudgetEvent] {
            let day = CalendarDays.day(of: now, calendar: calendar)
            let record = LedgerRecord(key: key, actualDays: [day: ActualDay(day: day, actualCost: dec(amount))])
            // Like the app: read the current settings (with their receipts) each time a fresh reading arrives.
            let current = (try? savedSettings())?.accounts.first { $0.id == account.id }?.budget ?? account.budget
            let events = await BudgetMonitor.consider(record: record, accountName: "A", settings: current, now: now, calendar: calendar, notifier: fake)
            // The app also mirrors delivered receipts into settings.json with the account.
            let receipts = events.filter(\.systemDelivered).map {
                AlertReceipt(identity: key.identity, currency: $0.currency, period: $0.period, periodKey: $0.periodKey, tier: $0.tier)
            }
            if !receipts.isEmpty { XCTAssertTrue(store.saveReceipts(receipts, account: account.id)) }
            return events
        }
        let first = await feed("79"); XCTAssertTrue(first.isEmpty)
        let warn = await feed("81"); XCTAssertEqual(warn.map(\.tier), [.warning])
        let repeatWarn = await feed("81"); XCTAssertTrue(repeatWarn.isEmpty)
        let over = await feed("102"); XCTAssertEqual(over.map(\.tier), [.exceeded])
        let saved = try! savedSettings()
        XCTAssertEqual(saved.accounts[0].budget.alertReceipts.count, 2, "mirrored into settings.json")
        // The saved receipts never contain the key itself.
        let raw = try! String(contentsOf: settingsFile, encoding: .utf8)
        let dictionary = try! JSONSerialization.jsonObject(with: Data(raw.utf8)) as! [String: Any]
        let storedAccounts = dictionary["accounts"] as! [[String: Any]]
        let budget = storedAccounts[0]["budget"] as! [String: Any]
        let receipts = budget["alertReceipts"] as! [[String: Any]]
        XCTAssertEqual(receipts.count, 2)
        for receipt in receipts {
            XCTAssertNil(receipt["key"], "receipts never contain the API key")
            XCTAssertFalse(String(describing: receipt).contains("\"k\""))
        }
        XCTAssertFalse(raw.contains("keyFingerprint"), "nothing credential-derived is stored")
        XCTAssertTrue(raw.contains("alertReceipts"), "receipts are persisted in settings.json")
        let restarted = try! savedSettings()
        let record = LedgerRecord(key: key, actualDays: ["2027-03-01": ActualDay(day: "2027-03-01", actualCost: 102)])
        let replayed = await BudgetMonitor.consider(record: record, accountName: "A", settings: restarted.accounts[0].budget,
                                                    now: noon.addingTimeInterval(60), calendar: calendar, notifier: fake)
        XCTAssertTrue(replayed.isEmpty)
        // The next day fires again: the dedupe key includes the local day.
        let next = await feed("86", now: Fixtures.localNoon("2027-03-02", calendar: calendar))
        XCTAssertEqual(next.map(\.tier), [.warning])
    }

    func testSingleRefreshAcrossDailyAndMonthlyBudgetsSendsOnlyTheHighestTier() async {
        let calendar = Fixtures.shanghai
        let noon = Fixtures.localNoon("2027-03-20", calendar: calendar)
        var record = LedgerRecord(key: LedgerKey(accountID: "A", source: "s", currency: "USD"))
        record.actualDays["2027-03-19"] = ActualDay(day: "2027-03-19", actualCost: 50)
        record.actualDays["2027-03-20"] = ActualDay(day: "2027-03-20", actualCost: 60)
        let fake = FakeNotifier()
        fake.authorization = .authorized
        // Daily budget 50 (60 is 120% → exceeded), monthly budget 100 (110 → exceeded). Both are 100%, one alert only.
        let events = await BudgetMonitor.consider(record: record, accountName: "A", settings: BudgetSettings(enabled: true, daily: 50, monthly: 100, currency: "USD"),
                                                  now: noon, calendar: calendar, notifier: fake)
        XCTAssertEqual(events.count, 1)
        XCTAssertEqual(events.first?.tier, .exceeded)
        XCTAssertEqual(events.first?.period, .month)
        XCTAssertEqual(fake.delivered.count, 1)
        // Daily 100% while monthly is only 80%: the monthly 80% is the different tier reached in the same refresh.
        let fake2 = FakeNotifier()
        fake2.authorization = .authorized
        var r2 = LedgerRecord(key: record.key)
        r2.actualDays["2027-03-20"] = ActualDay(day: "2027-03-20", actualCost: 60) // daily over 50 (100% of daily)
        r2.actualDays["2027-03-19"] = ActualDay(day: "2027-03-19", actualCost: 30) // month 90 of 100 → 80%
        let mixed = await BudgetMonitor.consider(record: r2, accountName: "A", settings: BudgetSettings(enabled: true, daily: 50, monthly: 100, currency: "USD"), now: noon, calendar: calendar, notifier: fake2)
        XCTAssertEqual(mixed.map(\.tier), [.exceeded])
        XCTAssertEqual(mixed.map(\.period), [.day])
        XCTAssertEqual(fake2.delivered.count, 1)
    }
}
