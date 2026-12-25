@testable import APIBalancePetCore
import XCTest

final class EndpointTests: XCTestCase {
    func testPathReplacesAddressPath() throws {
        let url = try Endpoint.build(address: "https://example.com/v1", apiPath: "/api/balance")
        XCTAssertEqual(url.absoluteString, "https://example.com/api/balance")
    }

    func testDefaultsToUsagePath() throws {
        let url = try Endpoint.build(address: "https://example.com", apiPath: "")
        XCTAssertEqual(url.absoluteString, "https://example.com/v1/usage")
    }

    func testRejectsUnsafeAddressesAndPaths() {
        for address in ["http://example.com", "https://user:pw@example.com", "https://example.com/?a=1",
                        "https://example.com/#x", "example.com", ""] {
            XCTAssertThrowsError(try Endpoint.build(address: address, apiPath: "/v1/usage"), address)
        }
        for path in ["/a b", "relative", "//evil.test/a", "/foo?key=x", "/foo#x", "/a\\b"] {
            XCTAssertThrowsError(try Endpoint.build(address: "https://example.com", apiPath: path), path)
        }
    }
}

final class RequestTests: XCTestCase {
    func testUsageWindowEndsToday() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        let now = calendar.date(from: DateComponents(year: 2026, month: 9, day: 30, hour: 15))!
        XCTAssertEqual(UsagePeriod.day.window(now: now, calendar: calendar).start, "2026-09-30")
        XCTAssertEqual(UsagePeriod.week.window(now: now, calendar: calendar).start, "2026-09-24")
        XCTAssertEqual(UsagePeriod.month.window(now: now, calendar: calendar).start, "2026-09-01")
        XCTAssertEqual(UsagePeriod.month.window(now: now, calendar: calendar).end, "2026-09-30")
        XCTAssertEqual(UsagePeriod.day.note, "按今日汇总，非滚动 24 小时")
    }

    func testRequestAddsRangeAndBearer() throws {
        let draft = AccountDraft(name: "t", address: "https://example.com", apiPath: "/api/balance", key: "dummy")
        let request = try BalanceService.request(for: draft, period: .week)
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer dummy")
        let components = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!
        XCTAssertEqual(components.path, "/api/balance")
        let items = Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).map { ($0.name, $0.value) })
        XCTAssertEqual(items["days"], "7")
        XCTAssertNotNil(items["start_date"])
        XCTAssertNotNil(items["end_date"])
    }

    func testRequestOmitsRangeWhenUsageDisabled() throws {
        let draft = AccountDraft(name: "t", address: "https://example.com", apiPath: "/v1/usage", key: "k")
        let request = try BalanceService.request(for: draft, period: nil)
        XCTAssertNil(URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!.query)
    }

    func testFetchMapsStatusCodes() async {
        for (code, expected) in [(401, BalanceError.keyRejected), (403, .noPermission), (404, .notFound), (429, .throttled), (500, .http(500))] {
            URLProtocolStub.handler = { _ in (code, Data("{}".utf8)) }
            let draft = AccountDraft(name: "t", address: "https://example.com", apiPath: "/v1/usage", key: "k")
            do {
                _ = try await BalanceService.fetch(draft, period: nil, session: URLProtocolStub.session)
                XCTFail("expected \(code) to throw")
            } catch let error as BalanceError {
                XCTAssertEqual(error, expected)
            } catch {
                XCTFail("unexpected \(error)")
            }
        }
    }

    func testFetchParsesBodyAndRejectsNonJSON() async throws {
        URLProtocolStub.handler = { _ in (200, Data(#"{"balance": 10, "model_stats": [{"model": "a", "total_tokens": 10, "actual_cost": 0.1}]}"#.utf8)) }
        let draft = AccountDraft(name: "t", address: "https://example.com", apiPath: "/v1/usage", key: "k")
        let snapshot = try await BalanceService.fetch(draft, period: .day, session: URLProtocolStub.session)
        XCTAssertEqual(snapshot.amount, 10)
        XCTAssertEqual(snapshot.models.count, 1)

        URLProtocolStub.handler = { _ in (200, Data("<html>".utf8)) }
        do {
            _ = try await BalanceService.fetch(draft, period: nil, session: URLProtocolStub.session)
            XCTFail("expected invalidResponse")
        } catch let error as BalanceError {
            XCTAssertEqual(error, .invalidResponse)
        }
    }
}

final class FormatTests: XCTestCase {
    func testSmallAmountsKeepPrecision() {
        XCTAssertEqual(AmountFormat.bare(Decimal(string: "0.0042")!), "0.0042")
        XCTAssertEqual(AmountFormat.bare(Decimal(string: "0.0042")!, small: 4), "0.0042")
        XCTAssertEqual(AmountFormat.bare(Decimal(string: "1234.5")!), "1,234.50")
        XCTAssertEqual(AmountFormat.bare(0), "0.00")
    }

    func testMenuBarText() {
        XCTAssertEqual(AmountFormat.menuBar(Decimal(string: "12.5")!, unit: "USD"), "12.50 $")
        XCTAssertEqual(AmountFormat.menuBar(Decimal(string: "0.0031")!, unit: "USD"), "0.0031 $")
        XCTAssertEqual(AmountFormat.tokens(1234), "1,234")
        XCTAssertEqual(AmountFormat.tokens(nil), "未提供")
        XCTAssertEqual(AmountFormat.cost(nil), "未提供")
    }

    func testLowThreshold() {
        XCTAssertTrue(AmountFormat.isLow(4.9, threshold: 5))
        XCTAssertFalse(AmountFormat.isLow(5, threshold: 5))
    }
}

final class ValidationTests: XCTestCase {
    func testValidationErrors() {
        var draft = SettingsDraft()
        draft.intervalSeconds = 10
        draft.accounts = [
            AccountDraft(name: "", address: "http://x", apiPath: "", key: "a b", threshold: -1, showsInMenuBar: true),
            AccountDraft(name: "b", address: "https://example.com", apiPath: "/v1/usage", key: "k", showsInMenuBar: true),
        ]
        let errors = SettingsValidator.errors(for: draft)
        XCTAssertTrue(errors.contains("刷新间隔需为 60～86400 秒。"))
        XCTAssertTrue(errors.contains("请为每个连接填写名称。"))
        XCTAssertTrue(errors.contains("菜单栏一次只显示一个连接。"))
        XCTAssertTrue(errors.contains { $0.contains("不能含空格") })
        XCTAssertTrue(errors.contains { $0.contains("不能小于 0") })
    }
}

// MARK: - URLProtocol stub

final class URLProtocolStub: URLProtocol {
    static var handler: ((URLRequest) throws -> (Int, Data))?

    static var session: URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [URLProtocolStub.self]
        return URLSession(configuration: configuration)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let handler = URLProtocolStub.handler else { return }
        do {
            let (code, data) = try handler(request)
            let response = HTTPURLResponse(url: request.url!, statusCode: code, httpVersion: "HTTP/1.1",
                                           headerFields: ["Content-Type": "application/json"])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}
