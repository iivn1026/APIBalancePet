@testable import APIBalancePetCore
import XCTest

/// Loads fixtures/providers.json, the same file the C# suite reads, and checks every provider against it.
final class ProviderFixtureTests: XCTestCase {
    struct Case {
        let name: String
        let provider: String
        let address: String
        let apiPath: String
        let period: UsagePeriod?
        let httpStatus: Int
        let body: Any
        let expect: [String: Any]
    }

    func cases() throws -> (now: Date, cases: [Case]) {
        let root = try Fixtures.json("providers")
        let now = Date(timeIntervalSince1970: (root["now"] as! NSNumber).doubleValue)
        let rows = root["cases"] as! [[String: Any]]
        return (now, rows.map { row in
            Case(name: row["name"] as! String, provider: row["provider"] as! String, address: row["address"] as! String,
                 apiPath: row["apiPath"] as! String, period: (row["period"] as? String).flatMap(UsagePeriod.init(rawValue:)),
                 httpStatus: (row["httpStatus"] as! NSNumber).intValue, body: row["body"]!,
                 expect: row["expect"] as! [String: Any])
        })
    }

    private func decimal(_ value: Any?) -> Decimal? { BalanceNumbers.decimal(value) }

    func testResolutionMatchesExpectedProvider() throws {
        let (_, cases) = try cases()
        var seen = Set<String>()
        for item in cases {
            XCTAssertEqual(Providers.id(address: item.address, apiPath: item.apiPath).rawValue, item.provider, item.name)
            if item.expect["error"] != nil { continue }
            seen.insert(item.provider)
            let adapter = Providers.resolve(address: item.address, apiPath: item.apiPath)
            XCTAssertEqual(adapter.id.rawValue, item.provider, item.name)
            XCTAssertEqual(adapter.usageWindow(address: item.address, apiPath: item.apiPath).rawValue, item.expect["usageWindow"] as? String, item.name)
        }
        for provider in ProviderID.allCases { XCTAssertTrue(seen.contains(provider.rawValue), "no fixture for \(provider)") }
    }

    func testOpenRouterRecognitionBoundaries() {
        XCTAssertEqual(Providers.id(address: "https://openrouter.ai", apiPath: "/api/v1/credits"), .openrouter)
        XCTAssertEqual(Providers.id(address: "https://OPENROUTER.ai/api", apiPath: "/api/v1/credits/"), .openrouter)
        XCTAssertEqual(Providers.id(address: "https://openrouter.ai", apiPath: "/v1/usage"), .generic)
        XCTAssertEqual(Providers.id(address: "https://example.com", apiPath: "/api/v1/credits"), .generic)
        XCTAssertEqual(Providers.id(address: "https://api.deepseek.com", apiPath: "/user/balance"), .deepseek)
        XCTAssertEqual(Providers.id(address: "http://openrouter.ai", apiPath: "/api/v1/credits"), .generic)
        XCTAssertEqual(Providers.id(address: "https://openrouter.ai", apiPath: "/v1/usage"), .generic)
    }

    func testPresetsForOpenRouter() {
        let preset = OpenRouterProvider.presets.first!
        XCTAssertEqual(preset.address, "https://openrouter.ai")
        XCTAssertEqual(preset.apiPath, "/api/v1/credits")
        let draft = AccountDraft.preset(.openrouter, name: "OpenRouter")
        XCTAssertEqual(draft.address, preset.address)
        XCTAssertEqual(draft.apiPath, preset.apiPath)
        XCTAssertEqual(Providers.id(address: draft.address, apiPath: draft.apiPath), .openrouter)
        XCTAssertEqual(Providers.sourceID(provider: .openrouter, address: draft.address, apiPath: draft.apiPath), "openrouter:openrouter.ai/api/v1/credits")
    }

    func testEveryFixtureThroughTheService() async throws {
        let (now, cases) = try cases()
        for item in cases {
            let body = try JSONSerialization.data(withJSONObject: item.body)
            URLProtocolStub.handler = { _ in (item.httpStatus, body) }
            var draft = AccountDraft(name: item.name, address: item.address, apiPath: item.apiPath, key: "sk-fixture")
            draft.id = UUID(uuidString: "4D5F4DCF-6593-4E96-BF5F-0AA232465009")!
            do {
                let snapshot = try await BalanceService.fetch(draft, period: item.period, session: URLProtocolStub.session, now: now)
                if let expected = item.expect["error"] as? String { XCTFail("\(item.name): expected \(expected)"); continue }
                XCTAssertEqual(snapshot.provider.rawValue, item.expect["provider"] as? String, item.name)
                XCTAssertEqual(snapshot.kind.rawValue, item.expect["kind"] as? String, item.name)
                XCTAssertEqual(snapshot.unit, item.expect["unit"] as? String, item.name)
                if item.expect["unlimited"] as? Bool == true {
                    XCTAssertNil(snapshot.amount, "unlimited subscriptions carry no amount")
                } else {
                    XCTAssertEqual(snapshot.amount, decimal(item.expect["amount"]), item.name)
                }
                XCTAssertEqual(snapshot.unlimited, item.expect["unlimited"] as? Bool, item.name)
                XCTAssertEqual(snapshot.fetchedAt, now, item.name)
                XCTAssertEqual(snapshot.accountID, draft.id.uuidString, item.name)
                XCTAssertEqual(snapshot.evidence.rawValue, item.expect["proxy"] as? String, item.name)
                XCTAssertEqual(snapshot.usageWindow.rawValue, item.expect["usageWindow"] as? String, item.name)
                let expectedModels = item.expect["models"] as! [[String: Any]]
                XCTAssertEqual(snapshot.models.count, expectedModels.count, item.name)
                for (model, expected) in zip(snapshot.models, expectedModels) {
                    XCTAssertEqual(model.model, expected["model"] as? String, item.name)
                    XCTAssertEqual(model.tokens, (expected["tokens"] as? NSNumber)?.intValue, item.name)
                    XCTAssertEqual(model.actualCost, decimal(expected["cost"]), item.name)
                }
                let caps = snapshot.provider.descriptor.capabilities(for: snapshot)
                XCTAssertEqual(caps.showsModelUsage, item.expect["showsModelUsage"] as? Bool, item.name)
                XCTAssertEqual(!snapshot.notes.isEmpty, item.expect["showsNote"] as? Bool ?? false, item.name)
                if item.expect["showsModelUsage"] as? Bool == false {
                    // Balance-only endpoints explain why there are no model rows, and expose no rows at all.
                    XCTAssertEqual(caps.usage, .none, item.name)
                    XCTAssertEqual(caps.evidence, .balanceOnly, item.name)
                }
                if item.period == nil || caps.usageWindow == .none {
                    XCTAssertNil(snapshot.windowStart, item.name)
                    XCTAssertNil(snapshot.windowEnd, item.name)
                } else {
                    let window = item.period!.window(now: now)
                    XCTAssertEqual(snapshot.windowStart, window.start, item.name)
                    XCTAssertEqual(snapshot.windowEnd, window.end, item.name)
                }
                if item.provider != "generic" || item.address != "https://example.com" {
                    XCTAssertEqual(snapshot.source, Providers.sourceID(provider: snapshot.provider, address: item.address, apiPath: item.apiPath), item.name)
                }
                // Unlimited subscriptions carry no amount at all.
                if item.expect["unlimited"] as? Bool == true { XCTAssertNil(snapshot.amount, item.name) }
            } catch let error as BalanceError {
                XCTAssertEqual(error.kindName, item.expect["error"] as? String, item.name)
                XCTAssertNil(item.expect["amount"], "\(item.name) unexpectedly failed: \(error)")
            }
        }
    }

    func testRequestShapePerProvider() throws {
        let week = try BalanceService.request(for: AccountDraft(name: "o", address: "https://openrouter.ai", apiPath: "/api/v1/credits", key: "k"), period: .week)
        XCTAssertNil(URLComponents(url: week.url!, resolvingAgainstBaseURL: false)!.query, "OpenRouter credits takes no date range")
        XCTAssertEqual(week.url!.absoluteString, "https://openrouter.ai/api/v1/credits")
        XCTAssertEqual(week.value(forHTTPHeaderField: "Authorization"), "Bearer k")
        let deep = try BalanceService.request(for: AccountDraft.deepSeek(name: "d"), period: .week)
        XCTAssertNil(URLComponents(url: deep.url!, resolvingAgainstBaseURL: false)!.query)
        let generic = try BalanceService.request(for: AccountDraft(name: "g", address: "https://openrouter.ai", apiPath: "/v1/usage", key: "k"), period: .week)
        XCTAssertTrue(URLComponents(url: generic.url!, resolvingAgainstBaseURL: false)!.query!.contains("days=7"))
        // Turning usage display off removes the range for generic endpoints too.
        let noUsage = try BalanceService.request(for: AccountDraft(name: "g", address: "https://example.com", apiPath: "/v1/usage", key: "k"), period: nil)
        XCTAssertNil(URLComponents(url: noUsage.url!, resolvingAgainstBaseURL: false)!.query)
    }

    func testOpenRouterParsingEdgeCases() throws {
        let now = Date(timeIntervalSince1970: 1798814400)
        // Grants without grant usage (inconsistent) are ignored rather than guessed.
        let partial = try BalanceParser.parse(["data": ["total_credits": 10, "total_usage": 4, "grant_credits": 50]],
                                              now: now, address: "https://openrouter.ai", apiPath: "/api/v1/credits", period: .day)
        XCTAssertEqual(partial.amount, 6)
        // Spend above purchased credit (e.g. grants exhausted the other way) is shown as-is, never clamped to zero silently.
        let over = try BalanceParser.parse(["data": ["total_credits": 10, "total_usage": 12.5]], now: now, address: "https://openrouter.ai", apiPath: "/api/v1/credits")
        XCTAssertEqual(over.amount, Decimal(string: "-2.5"))
        XCTAssertEqual(over.unit, "USD")
        XCTAssertTrue(over.models.isEmpty)
        XCTAssertEqual(over.evidence, .balanceOnly)
        // A payload without OpenRouter's fields falls through to the generic parser, which rejects it.
        XCTAssertThrowsError(try BalanceParser.parse(["unrelated": 1], now: now, address: "https://openrouter.ai", apiPath: "/api/v1/credits")) { error in
            XCTAssertEqual((error as? BalanceError)?.kindName, "invalidResponse")
        }
    }

    func testUnreadableHistorySurvivesRefreshAndClear() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
        defer { try? FileManager.default.removeItem(at: url) }
        let original = Data("invalid history".utf8)
        try original.write(to: url)
        let finance = FinanceModel(fileURL: url)
        let snapshot = try BalanceParser.parse(["balance": 3])
        finance.record(snapshot, identity: LedgerIdentity(accountID: "test", source: "gateway"))
        XCTAssertNotNil(finance.lastSaveError)
        XCTAssertTrue(finance.allRecords().isEmpty)
        finance.clearAccount("test")
        XCTAssertNotNil(finance.lastSaveError)
        XCTAssertEqual(try Data(contentsOf: url), original)
    }

    func testOnlyConfirmedDailyChargesReplaceEstimates() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
        defer { try? FileManager.default.removeItem(at: url) }
        let finance = FinanceModel(fileURL: url)
        let key = LedgerKey(accountID: "test", source: "gateway", currency: "USD")
        let now = Fixtures.localNoon("2027-03-01", calendar: .current)
        let day = CalendarDays.day(of: now)
        func record(_ amount: Int, _ seconds: Double, unit: String = "USD", start: String? = nil,
                    cost: Int = 12, period: UsagePeriod = .day) throws {
            let payload: [String: Any] = [
                "balance": amount, "model_stats": [["model": "example", "actual_cost": 55]],
                "usage": ["start": start ?? day, "end": day, "total": ["unit": unit, "actual_cost": cost]]
            ]
            let snapshot = try BalanceParser.parse(payload, now: now.addingTimeInterval(seconds), period: period)
            finance.record(snapshot, identity: key.identity)
        }
        try record(100, 0, period: .week)
        try record(90, 1, start: "2027-02-28")
        try record(85, 2, unit: "CNY")
        let estimate = CostAnalyzer.analyze(finance.record(for: key)).day(day)
        XCTAssertNil(estimate.actual)
        XCTAssertEqual(estimate.estimated, 15)
        try record(85, 3)
        try record(85, 4)
        XCTAssertEqual(finance.record(for: key).actualDays[day]?.actualCost, 12)
        try record(85, 5, cost: 0)
        XCTAssertEqual(FinanceModel(fileURL: url).record(for: key).actualDays[day]?.actualCost, 0)
    }

    func testUnknownFieldsAndNumericForms() throws {
        // OpenRouter fields may be numeric strings in proxies; numbers and numeric strings both parse.
        let snapshot = try BalanceParser.parse(["data": ["total_credits": "100.5", "total_usage": "25.75", "grant_credits": "250", "grant_usage": 102.43, "extra": true]],
                                               now: Date(timeIntervalSince1970: 1798814400), address: "https://openrouter.ai", apiPath: "/api/v1/credits")
        XCTAssertEqual(snapshot.amount, Decimal(string: "222.32"))
        XCTAssertThrowsError(try BalanceParser.parse(["data": ["total_credits": true, "total_usage": 1]], address: "https://openrouter.ai", apiPath: "/api/v1/credits"))
    }
}

extension BalanceError {
    /// Stable snake-free name used by the shared fixtures.
    var kindName: String {
        switch self {
        case .invalidEndpoint: "invalidEndpoint"
        case .invalidResponse: "invalidResponse"
        case .invalidJSON: "invalidJSON"
        case .noPermission: "noPermission"
        case .keyRejected: "keyRejected"
        case .notFound: "notFound"
        case .throttled: "throttled"
        case .http: "http"
        case .network: "network"
        case .missingHTTPSAsset: "missingHTTPSAsset"
        }
    }
}
