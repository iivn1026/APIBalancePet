@testable import APIBalancePetCore
import XCTest

/// Runs the synthetic cost-analysis scenarios shared with the C# suite (fixtures/cost-analysis.json).
final class CostAnalysisFixtureTests: XCTestCase {
    private func dec(_ text: String) -> Decimal { Decimal(string: text, locale: Locale(identifier: "en_US_POSIX"))! }

    func testSharedScenarios() throws {
        let root = try Fixtures.json("cost-analysis")
        let calendar = Fixtures.shanghai
        let cases = root["cases"] as! [[String: Any]]
        XCTAssertGreaterThanOrEqual(cases.count, 10)
        for item in cases {
            let name = item["name"] as! String
            let account = (item["account"] as! String).uppercased()
            let source = item["source"] as! String
            let currency = (item["currency"] as! String).uppercased()
            let kind = BalanceKind(rawValue: item["kind"] as! String)!
            // For fixtures that describe per-row currencies, rebuild one record per currency.
            var records: [String: LedgerRecord] = [:]
            for row in item["observations"] as! [[String: Any]] {
                let cur = ((row["currency"] as? String) ?? item["currency"] as! String).uppercased()
                let rowKind = BalanceKind(rawValue: (row["kind"] as? String) ?? kind.rawValue)!
                var r = records[cur] ?? LedgerRecord(key: LedgerKey(accountID: account, source: source, currency: cur))
                r.observations.append(BalanceObservation(fetchedAt: Fixtures.date(row["at"] as! String), amount: dec(row["amount"] as! String), unit: cur, kind: rowKind))
                records[cur] = r
            }
            for s in (item["settlements"] as? [[String: Any]] ?? []) {
                let models = (s["models"] as? [[String: Any]] ?? []).map { m in
                    ModelUsage(model: m["model"] as! String, tokens: (m["tokens"] as? NSNumber)?.intValue, actualCost: dec(m["cost"] as! String))
                }
                let actual = ActualDay(day: s["day"] as! String, actualCost: dec(s["actualCost"] as! String), models: models,
                                       tokens: (s["tokens"] as? NSNumber)?.intValue)
                let target = (s["currency"] as? String ?? item["currency"] as! String).uppercased()
                records[target]?.actualDays[actual.day] = actual
            }
            let expect = item["expect"] as! [String: Any]
            let relevant = records[currency]!
            let analysis = CostAnalyzer.analyze(relevant)
            let record = relevant

            if let estimated = expect["estimatedDays"] as? [String: String] {
                for (day, amount) in estimated {
                    let cost = CostAnalyzer.analyze(relevant).day(day)
                    XCTAssertNil(cost.actual, "\(name): actual must not be shown beside an estimate")
                    if analysis.increaseEvents > 0 && amount == "0" { continue } // checked below as an incomplete rise day
                    XCTAssertEqual(cost.estimated, dec(amount), "\(name) \(day)")
                }
            }
            if let actual = expect["actualDays"] as? [String: String] {
                for (day, amount) in actual {
                    let cost = analysis.day(day)
                    XCTAssertEqual(cost.actual, dec(amount), "\(name) \(day)")
                    XCTAssertNil(cost.estimated, "\(name): estimate must be dropped when actual exists")
                    XCTAssertEqual(analysis.day(day).selected?.kind, .actual)
                }
            }
            if let notAttributed = expect["notAttributedDays"] as? [String: String] {
                for (day, amount) in notAttributed {
                    XCTAssertEqual(analysis.day(day).notAttributed, dec(amount), "\(name) \(day)")
                }
            }
            if let increase = expect["increaseEvents"] as? NSNumber { XCTAssertEqual(analysis.increaseEvents, increase.intValue, name) }
            if let ignored = expect["ignoredObservations"] as? NSNumber { XCTAssertEqual(analysis.ignoredObservations, ignored.intValue, name) }
            if let totals = expect["dayTotalsByCurrency"] as? [String: [String: String]] {
                for (cur, days) in totals {
                    for (day, amount) in days {
                        let other = records[cur]!
                        let cost = CostAnalyzer.analyze(other).day(day)
                        XCTAssertEqual(cost.selected?.amount, dec(amount), "\(name) \(cur) \(day)")
                    }
                }
            }
            if let totals = expect["dayTotalsByKind"] as? [String: [String: String]] {
                for (kindName, days) in totals {
                    let kind = BalanceKind(rawValue: kindName)!
                    let filtered = LedgerRecord(key: record.key, observations: record.observations.filter { $0.kind == kind })
                    for (day, amount) in days {
                        let cost = CostAnalyzer.analyze(filtered).day(day)
                        XCTAssertEqual(cost.selected?.amount ?? 0, dec(amount), "\(name) \(kindName) \(day)")
                    }
                }
            }
            // A day with only an increase recorded has zero estimated spend and is not a complete day.
            if let estimate = expect["estimatedDays"] as? [String: String], expect["notAttributedDays"] == nil, analysis.increaseEvents > 0 {
                for (day, amount) in estimate {
                    XCTAssertEqual(analysis.day(day).estimated, dec(amount), "\(name) \(day)")
                    XCTAssertFalse(analysis.day(day).isComplete, "\(name): a day with a balance rise is not complete")
                }
            }
            // Runway samples: days of the finished week before the day of the last reading.
            if let mins = expect["minSampleDays"] as? [String: NSNumber], let last = relevant.observations.map(\.fetchedAt).max() {
                let midday = Fixtures.localNoon(CalendarDays.day(of: last, calendar: calendar), calendar: calendar)
                let runway = Projection.runway(record: relevant, now: midday, calendar: calendar)
                for (_, minimum) in mins {
                    XCTAssertEqual(runway.sampleDays, minimum.intValue, "\(name): sample days")
                    XCTAssertEqual(runway.estimate, .insufficientSample, "\(name): fewer than three complete days")
                }
            }
        }
    }

    private func record(_ amounts: [Decimal], day: String = "2027-03-01", kind: BalanceKind = .wallet, unit: String = "USD") -> LedgerRecord {
        var calendar = Fixtures.shanghai
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        let base = Fixtures.localNoon(day, calendar: calendar)
        var record = LedgerRecord(key: LedgerKey(accountID: "ACC", source: "generic:gw/v1/usage", currency: unit))
        for (index, amount) in amounts.enumerated() {
            record.observations.append(BalanceObservation(fetchedAt: base.addingTimeInterval(Double(index) * 600), amount: amount, unit: unit, kind: kind))
        }
        return record
    }

    func testTradeDayEstimate() {
        let r = record([100, 90, 140, 135])
        let day = CostAnalyzer.analyze(r).day("2027-03-01")
        XCTAssertEqual(day.estimated, 15)
        XCTAssertNil(day.actual)
        XCTAssertEqual(day.notAttributed, 0)
        XCTAssertEqual(day.selected?.kind, .estimated)
        // Same snapshot repeated adds nothing.
        var repeated = r
        for second in 0..<10 {
            repeated.observations.append(BalanceObservation(fetchedAt: r.observations[0].fetchedAt.addingTimeInterval(3600 + Double(second)), amount: 135, unit: "USD", kind: .wallet))
        }
        XCTAssertEqual(CostAnalyzer.analyze(repeated).day("2027-03-01").estimated, 15)
        XCTAssertFalse(CostAnalyzer.analyze(r).day("2027-03-01").isComplete, "an estimate after a top-up is not a complete day")
    }

    func testActualReplacesEstimateAndKeepsModels() {
        var r = record([100, 90, 140, 135])
        let models = [ModelUsage(model: "m", tokens: 100, actualCost: 12)]
        r.actualDays["2027-03-01"] = ActualDay(day: "2027-03-01", actualCost: 12, models: models, tokens: 100)
        let day = CostAnalyzer.analyze(r).day("2027-03-01")
        XCTAssertEqual(day.actual, 12)
        XCTAssertNil(day.estimated)
        XCTAssertEqual(day.selected?.kind, .actual)
        XCTAssertEqual(day.actualModels.first?.model, "m")
        XCTAssertTrue(day.isComplete)
    }

    func testCurrenciesKindsAndUnlimitedNeverMix() {
        let calendar = Fixtures.shanghai
        let noon = Fixtures.localNoon("2027-03-01", calendar: calendar)
        func obs(_ minutes: Double, _ amount: Decimal, _ unit: String = "USD", _ kind: BalanceKind = .wallet) -> BalanceObservation {
            BalanceObservation(fetchedAt: noon.addingTimeInterval(minutes * 60), amount: amount, unit: unit, kind: kind)
        }
        // One account whose records hold several chains: USD wallet 100 -> 90 (10), CNY wallet 50 -> 30 (20),
        // USD subscription 5 -> 2 (3). Each currency keeps its own record; estimates never cross either boundary.
        let usd = LedgerRecord(key: LedgerKey(accountID: "ACC", source: "generic:gw/v1/usage", currency: "USD"), observations: [
            obs(0, 100), obs(1, 50, "CNY"), obs(2, 5, "USD", .subscription), obs(3, 90), obs(4, 30, "CNY"), obs(5, 2, "USD", .subscription),
        ])
        let cny = LedgerRecord(key: LedgerKey(accountID: "ACC", source: "generic:gw/v1/usage", currency: "CNY"), observations: usd.observations.filter { $0.unit == "CNY" })
        // One record is one currency, so the CNY readings of the USD record are not this record's money: only the
        // USD chains count, and wallet (10) and subscription (3) are kept apart but both are USD spend of this record.
        XCTAssertEqual(CostAnalyzer.analyze(usd).day("2027-03-01").estimated, 13, "USD wallet 10 + USD subscription 3; the CNY wallet is not USD")
        XCTAssertEqual(CostAnalyzer.analyze(cny).day("2027-03-01").estimated, 20)
        // A wallet value is never compared with a subscription value even in the same currency.
        let walletOnly = LedgerRecord(key: usd.key, observations: [obs(0, 100), obs(1, 5, "USD", .subscription), obs(2, 90), obs(3, 2, "USD", .subscription)])
        XCTAssertEqual(CostAnalyzer.analyze(walletOnly).day("2027-03-01").estimated, 13)
        let singleKind = LedgerRecord(key: usd.key, observations: walletOnly.observations.filter { $0.kind == .wallet })
        XCTAssertEqual(CostAnalyzer.analyze(singleKind).day("2027-03-01").estimated, 10)
    }

    func testUnlimitedSubscriptionIsNeverAnAmount() {
        let r = record([-1, -1], kind: .subscription)
        let analysis = CostAnalyzer.analyze(r)
        XCTAssertEqual(analysis.ignoredObservations, 2)
        XCTAssertTrue(analysis.days.isEmpty)
        let calendar = Fixtures.shanghai
        let midday = Fixtures.localNoon("2027-03-01", calendar: calendar)
        XCTAssertEqual(Projection.runway(record: r, now: midday, calendar: calendar).estimate, .notApplicable)
    }

    func testMidnightBoundarySplitsDaysAndKeepsSameDayDrops() {
        let calendar = Fixtures.shanghai
        let before = calendar.date(from: DateComponents(year: 2027, month: 3, day: 7, hour: 23))!
        var r = LedgerRecord(key: LedgerKey(accountID: "ACC", source: "s", currency: "USD"))
        // 5 before midnight (23:00 -> 23:30), 4 after midnight (00:10 -> 00:40), 1 crossing (23:30 -> 00:10).
        r.observations = [
            BalanceObservation(fetchedAt: before, amount: 100, unit: "USD", kind: .wallet),
            BalanceObservation(fetchedAt: before.addingTimeInterval(1800), amount: 95, unit: "USD", kind: .wallet),
            BalanceObservation(fetchedAt: before.addingTimeInterval(4200), amount: 91, unit: "USD", kind: .wallet),
            BalanceObservation(fetchedAt: before.addingTimeInterval(6000), amount: 87, unit: "USD", kind: .wallet),
        ]
        let analysis = CostAnalyzer.analyze(r)
        XCTAssertEqual(analysis.day("2027-03-07").estimated, 5)
        XCTAssertTrue(analysis.day("2027-03-07").isComplete)
        XCTAssertEqual(analysis.day("2027-03-08").estimated, 4)
        XCTAssertEqual(analysis.day("2027-03-08").notAttributed, 4)
        XCTAssertFalse(analysis.day("2027-03-08").isComplete)
        XCTAssertTrue(CalendarDays.months(from: before, to: before.addingTimeInterval(31 * 86400), calendar: calendar) == ["2027-03", "2027-04"])
        XCTAssertEqual(CalendarDays.month(of: before.addingTimeInterval(2 * 86400), calendar: calendar), "2027-03")
        // Month boundary: 31 March 23:50 -> 1 April 00:05 belongs to no single day.
        let lastOfMarch = calendar.date(from: DateComponents(year: 2027, month: 3, day: 31, hour: 23, minute: 50))!
        let april = LedgerRecord(key: r.key, observations: [
            BalanceObservation(fetchedAt: lastOfMarch, amount: 80, unit: "USD", kind: .wallet),
            BalanceObservation(fetchedAt: lastOfMarch.addingTimeInterval(900), amount: 30, unit: "USD", kind: .wallet),
        ])
        let boundary = CostAnalyzer.analyze(april)
        XCTAssertEqual(boundary.day("2027-04-01").notAttributed, 50)
        XCTAssertNil(boundary.day("2027-04-01").estimated)
        XCTAssertNil(boundary.day("2027-03-31").estimated)
    }

    func testProjectionRules() {
        let calendar = Fixtures.shanghai
        // Seven finished days with actuals: 1..7 USD and today's balance 30 -> avg 1/day (sum 7/7) -> 10 days? sum=28 → 4/day → 7.5 → 7.
        let now = Fixtures.localNoon("2027-03-08", calendar: calendar)
        var r = LedgerRecord(key: LedgerKey(accountID: "ACC", source: "s", currency: "USD"))
        let costs: [Decimal] = [1, 2, 3, 4, 5, 6, 7]
        for (index, cost) in costs.enumerated() {
            let day = CalendarDays.adding(days: index - 7, to: "2027-03-08", calendar: calendar)!
            r.actualDays[day] = ActualDay(day: day, actualCost: cost)
        }
        r.observations.append(BalanceObservation(fetchedAt: now.addingTimeInterval(-60), amount: 30, unit: "USD", kind: .wallet))
        let runway = Projection.runway(record: r, now: now, calendar: calendar)
        XCTAssertEqual(runway.sampleDays, 7)
        XCTAssertEqual(runway.average, 4)
        XCTAssertEqual(runway.estimate, .days(7), "30 / 4 = 7.5 floors to 7")
        XCTAssertEqual(runway.estimate.text, "约 7 天")
        // Today is excluded even if it has data.
        r.actualDays["2027-03-08"] = ActualDay(day: "2027-03-08", actualCost: 1000)
        XCTAssertEqual(Projection.runway(record: r, now: now, calendar: calendar).estimate, .days(7))
        // Balance below the daily average: less than one day.
        r.observations.append(BalanceObservation(fetchedAt: now.addingTimeInterval(-10), amount: 3, unit: "USD", kind: .wallet))
        XCTAssertEqual(Projection.runway(record: r, now: now, calendar: calendar).estimate, .days(0))
        XCTAssertEqual(DaysEstimate.days(0).text, "<1 天")
        // Exactly one day: not "<1".
        r.observations.append(BalanceObservation(fetchedAt: now.addingTimeInterval(-5), amount: 4, unit: "USD", kind: .wallet))
        XCTAssertEqual(Projection.runway(record: r, now: now, calendar: calendar).estimate, .days(1))
        // Zero balance is a valid finite balance: nothing left.
        r.observations.append(BalanceObservation(fetchedAt: now.addingTimeInterval(-1), amount: 0, unit: "USD", kind: .wallet))
        XCTAssertEqual(Projection.runway(record: r, now: now, calendar: calendar).estimate, .days(0))
        // Only two days with data: insufficient, gaps are not zeros.
        var sparse = LedgerRecord(key: r.key)
        sparse.actualDays["2027-03-06"] = ActualDay(day: "2027-03-06", actualCost: 3)
        sparse.actualDays["2027-03-07"] = ActualDay(day: "2027-03-07", actualCost: 0)
        sparse.observations = [BalanceObservation(fetchedAt: now.addingTimeInterval(-1), amount: 3, unit: "USD", kind: .wallet)]
        let low = Projection.runway(record: sparse, now: now, calendar: calendar)
        XCTAssertEqual(low.sampleDays, 2)
        XCTAssertEqual(low.estimate, .insufficientSample)
        XCTAssertEqual(low.estimate.text, "样本不足")
        // Three days in a row with zero spend: the average is zero, so no days can be estimated even though the
        // balance is positive.
        var flat = LedgerRecord(key: r.key)
        flat.actualDays["2027-03-05"] = ActualDay(day: "2027-03-05", actualCost: 0)
        flat.actualDays["2027-03-06"] = ActualDay(day: "2027-03-06", actualCost: 0)
        flat.actualDays["2027-03-07"] = ActualDay(day: "2027-03-07", actualCost: 0)
        flat.observations = [BalanceObservation(fetchedAt: now.addingTimeInterval(-1), amount: 25, unit: "USD", kind: .wallet)]
        let zero = Projection.runway(record: flat, now: now, calendar: calendar)
        XCTAssertEqual(zero.sampleDays, 3)
        XCTAssertEqual(zero.average, 0)
        XCTAssertEqual(zero.estimate, .insufficientSample, "zero average: nothing is being spent from which to estimate")
        XCTAssertEqual(DaysEstimate.notApplicable.text, "不适用")
        // No balance at all: no projection.
        XCTAssertEqual(Projection.runway(record: LedgerRecord(key: r.key, actualDays: r.actualDays), now: now, calendar: calendar).estimate, .insufficientSample)
        // Exact division must not be rounded up: avg 25/7 ≈ 3.571, balance 25 → exactly 7 days; 24.99 → 6.
        sparse = LedgerRecord(key: r.key)
        sparse.actualDays["2027-03-01"] = ActualDay(day: "2027-03-01", actualCost: 25) // sum 25 over the seven days
        sparse.actualDays["2027-03-04"] = ActualDay(day: "2027-03-04", actualCost: 0)
        sparse.actualDays["2027-03-05"] = ActualDay(day: "2027-03-05", actualCost: 0)
        sparse.actualDays["2027-03-06"] = ActualDay(day: "2027-03-06", actualCost: 0)
        sparse.actualDays["2027-03-07"] = ActualDay(day: "2027-03-07", actualCost: 0)
        sparse.observations = [BalanceObservation(fetchedAt: now.addingTimeInterval(-1), amount: 25, unit: "USD", kind: .wallet)]
        XCTAssertEqual(Projection.runway(record: sparse, now: now, calendar: calendar).estimate, .days(7))
        sparse.observations = [BalanceObservation(fetchedAt: now.addingTimeInterval(-1), amount: Decimal(string: "24.99")!, unit: "USD", kind: .wallet)]
        XCTAssertEqual(Projection.runway(record: sparse, now: now, calendar: calendar).estimate, .days(6))
    }
}
