@testable import APIBalancePetCore
import XCTest

final class BalanceTests: XCTestCase {
    func testWalletBalanceWins() throws {
        let snapshot = try BalanceParser.parse(["balance": 12.34, "unit": "USD"])
        XCTAssertEqual(snapshot.kind, .wallet)
        XCTAssertEqual(snapshot.amount, Decimal(string: "12.34"))
        XCTAssertEqual(snapshot.unit, "USD")
    }

    func testDeepSeekBalanceInfos() throws {
        let payload: [String: Any] = [
            "is_available": true,
            "balance_infos": [
                ["currency": "CNY", "total_balance": "110.00", "granted_balance": "10.00", "topped_up_balance": "100.00"],
            ],
        ]
        let snapshot = try BalanceParser.parse(payload)
        XCTAssertEqual(snapshot.kind, .wallet)
        XCTAssertEqual(snapshot.amount, Decimal(string: "110.00"))
        XCTAssertEqual(snapshot.unit, "CNY")
        XCTAssertFalse(snapshot.unlimited)
        XCTAssertTrue(snapshot.models.isEmpty)
    }

    func testDeepSeekPicksUsdEntryWhenOnlyUsdIsPresent() throws {
        let payload: [String: Any] = [
            "is_available": false,
            "balance_infos": [
                ["currency": "USD", "total_balance": "0.03", "granted_balance": "0.00", "topped_up_balance": "0.03"],
            ],
        ]
        let snapshot = try BalanceParser.parse(payload)
        XCTAssertEqual(snapshot.amount, Decimal(string: "0.03"))
        XCTAssertEqual(snapshot.unit, "USD")
    }

    func testDeepSeekFirstEntryWinsWhenBothCurrenciesAppear() throws {
        let payload: [String: Any] = [
            "balance_infos": [
                ["currency": "CNY", "total_balance": "20.50"],
                ["currency": "USD", "total_balance": "3.10"],
            ],
        ]
        let snapshot = try BalanceParser.parse(payload)
        XCTAssertEqual(snapshot.unit, "CNY")
        XCTAssertEqual(snapshot.amount, Decimal(string: "20.50"))
    }

    func testDeepSeekRejectsPayloadWithoutUsableBalance() {
        XCTAssertThrowsError(try BalanceParser.parse(["is_available": true, "balance_infos": []]))
        XCTAssertThrowsError(try BalanceParser.parse(["is_available": true, "balance_infos": [["currency": "CNY", "total_balance": "abc"]]]))
        XCTAssertThrowsError(try BalanceParser.parse(["is_available": true]))
    }

    func testDeepSeekRequestShape() throws {
        let draft = AccountDraft.deepSeek(name: "DeepSeek")
        XCTAssertEqual(draft.address, "https://api.deepseek.com")
        XCTAssertEqual(draft.apiPath, "/user/balance")
        XCTAssertTrue(draft.isDeepSeek)
        let request = try BalanceService.request(for: draft, period: .week)
        let components = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!
        XCTAssertEqual(components.host, "api.deepseek.com")
        XCTAssertEqual(components.path, "/user/balance")
        XCTAssertNil(components.query)   // /user/balance takes no date range
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer ")
        // A normal compatible endpoint keeps the range query.
        let generic = AccountDraft(name: "t", address: "https://example.com", apiPath: "/v1/usage", key: "k")
        XCTAssertNotNil(URLComponents(url: try BalanceService.request(for: generic, period: .day).url!, resolvingAgainstBaseURL: false)!.query)
        // Host is only matched for DeepSeek's own balance path.
        XCTAssertFalse(AccountDraft(name: "x", address: "https://api.deepseek.com", apiPath: "/v1/usage").isDeepSeek)
        // Trailing slash and an address that carries its own path still resolve to DeepSeek's balance endpoint.
        XCTAssertTrue(DeepSeek.isBalanceRequest(address: "https://API.deepseek.com/", apiPath: "/user/balance/"))
        XCTAssertTrue(DeepSeek.isBalanceRequest(address: "https://api.deepseek.com/v1", apiPath: "/user/balance"))
        let viaPath = try! Endpoint.build(address: "https://api.deepseek.com/v1", apiPath: "/user/balance")
        XCTAssertEqual(viaPath.absoluteString, "https://api.deepseek.com/user/balance")
    }

    func testDeepSeekFetchUsesBalanceEndpoint() async throws {
        URLProtocolStub.handler = { request in
            XCTAssertEqual(request.url?.absoluteString, "https://api.deepseek.com/user/balance")
            return (200, Data(#"{"is_available":true,"balance_infos":[{"currency":"CNY","total_balance":"110.00","granted_balance":"10.00","topped_up_balance":"100.00"}]}"#.utf8))
        }
        let draft = AccountDraft.deepSeek(name: "DeepSeek")
        var copy = draft
        copy.key = "sk-test-placeholder"
        let snapshot = try await BalanceService.fetch(copy, period: .day, session: URLProtocolStub.session)
        XCTAssertEqual(snapshot.amount, Decimal(string: "110.00"))
        XCTAssertEqual(snapshot.unit, "CNY")
        // DeepSeek rejects bad keys with HTTP 401, which surfaces as the key-rejected message.
        URLProtocolStub.handler = { _ in (401, Data(#"{"error":{"message":"Authentication Fails","type":"authentication_error","code":"authentication_error"}}"#.utf8)) }
        do {
            _ = try await BalanceService.fetch(copy, period: nil, session: URLProtocolStub.session)
            XCTFail("expected keyRejected")
        } catch let error as BalanceError {
            XCTAssertEqual(error, .keyRejected)
            XCTAssertEqual(error.message, "API Key 无效，请检查设置。")
        }
    }

    func testWalletZeroIsValid() throws {
        let snapshot = try BalanceParser.parse(["balance": 0])
        XCTAssertEqual(snapshot.amount, 0)
    }

    func testQuotaLimitedReadsRemaining() throws {
        let snapshot = try BalanceParser.parse(["mode": "quota_limited", "remaining": 30])
        XCTAssertEqual(snapshot.kind, .quota)
        XCTAssertEqual(snapshot.amount, 30)
        let nested = try BalanceParser.parse(["mode": "quota_limited", "quota": ["remaining": 5]])
        XCTAssertEqual(nested.amount, 5)
        XCTAssertEqual(nested.kind, .quota)
    }

    func testSubscriptionMinusOneIsUnlimited() throws {
        let snapshot = try BalanceParser.parse(["remaining": -1, "subscription": ["name": "Pro"]])
        XCTAssertEqual(snapshot.kind, .subscription)
        XCTAssertTrue(snapshot.unlimited)
    }

    func testDataWrapper() throws {
        let snapshot = try BalanceParser.parse(["data": ["balance": 3.5, "model_stats": [["model": "m", "total_tokens": 10, "actual_cost": 0.1]]]])
        XCTAssertEqual(snapshot.models.count, 1)
    }

    func testRejectsInvalidPayloads() {
        let payloads: [Any] = [
            [:], ["balance": "NaN"], ["balance": true], ["balance": NSNull()],
            ["mode": "quota_limited", "rate_limits": []], ["isValid": false, "balance": 10],
            ["isValid": 0, "balance": 10],
        ]
        for payload in payloads {
            XCTAssertThrowsError(try BalanceParser.parse(payload), "\(payload)")
        }
    }

    func testIsValidGTENumberStillAccepted() throws {
        let snapshot = try BalanceParser.parse(["isValid": 1, "balance": 7])
        XCTAssertEqual(snapshot.amount, 7)
    }

    func testActualCostIgnoresListPrice() throws {
        let payload: [String: Any] = ["balance": 1, "model_stats": [
            ["model": "a", "total_tokens": 1234, "actual_cost": 0.001235, "cost": 100],
            ["model": "b", "total_tokens": 0, "actual_cost": 0],
            ["model": "c", "cost": 9876],
            ["model": "d", "total_tokens": "NaN", "actual_cost": true],
        ]]
        let models = try BalanceParser.parse(payload).models
        XCTAssertEqual(models[0].actualCost, Decimal(string: "0.001235"))
        XCTAssertEqual(models[0].tokens, 1234)
        XCTAssertEqual(models[1].actualCost, 0)
        XCTAssertNil(models[2].actualCost)
        XCTAssertNil(models[3].tokens)
        XCTAssertNil(models[3].actualCost)
    }

    func testNoLifetimeTotalsMislabeled() throws {
        let snapshot = try BalanceParser.parse(["balance": 1, "usage": ["total": ["actual_cost": 999]]])
        XCTAssertTrue(snapshot.models.isEmpty)
    }

    func testModelNameFallback() throws {
        let snapshot = try BalanceParser.parse(["balance": 1, "model_stats": [["model_name": "x"]]])
        XCTAssertEqual(snapshot.models.first?.model, "x")
    }
}

final class RefreshTrackerTests: XCTestCase {
    func testRefreshingOneAccountDoesNotInvalidateAMoreSlowlyRefreshingOne() {
        // Two accounts start refreshing together; the second request is issued after the first.
        var tracker = RefreshTracker()
        let first = UUID(), second = UUID()
        let firstToken = tracker.begin(first)
        let secondToken = tracker.begin(second)
        // Adding another account (or pressing refresh again) must not make the first answer stale.
        _ = tracker.begin(second)
        _ = tracker.begin(UUID())
        XCTAssertTrue(tracker.accepts(first, token: firstToken))
        XCTAssertFalse(tracker.accepts(second, token: secondToken))
    }

    func testOnlyTheNewestAnswerOfTheSameAccountWins() {
        var tracker = RefreshTracker()
        let id = UUID()
        let old = tracker.begin(id)
        let fresh = tracker.begin(id)
        XCTAssertFalse(tracker.accepts(id, token: old))
        XCTAssertTrue(tracker.accepts(id, token: fresh))
        XCTAssertFalse(tracker.accepts(UUID(), token: 1))
    }

    func testManyAccountsAllAcceptedAfterRefreshAll() {
        var tracker = RefreshTracker()
        let ids = (0..<5).map { _ in UUID() }
        let tokens = ids.map { tracker.begin($0) }
        for (id, token) in zip(ids, tokens) { XCTAssertTrue(tracker.accepts(id, token: token)) }
    }
}
