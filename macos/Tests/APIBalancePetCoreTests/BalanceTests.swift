@testable import APIBalancePetCore
import XCTest

final class BalanceTests: XCTestCase {
    func testWalletBalanceWins() throws {
        let snapshot = try BalanceParser.parse(["balance": 12.34, "unit": "USD"])
        XCTAssertEqual(snapshot.kind, .wallet)
        XCTAssertEqual(snapshot.amount, Decimal(string: "12.34"))
        XCTAssertEqual(snapshot.unit, "USD")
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
