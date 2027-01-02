import APIBalancePetCore
import Foundation

/// Compute one immutable view of the account outside SwiftUI's render pass.
struct SpendingSummary: Sendable {
    let currency: String
    let days: [DayCost]
    let month: Decimal?
    let monthEstimated: Bool
    let recordedDays: Int
    let monthDays: Int
    let projection: Runway
    let dailyBudgetSpend: BudgetSpend
    let monthlyBudgetSpend: BudgetSpend
    let increases: Int

    init(record: LedgerRecord, now: Date) {
        let analysis = CostAnalyzer.analyze(record)
        let today = CalendarDays.day(of: now)
        let monthPrefix = today.prefix(7)
        currency = record.key.currency
        days = (-29...0).compactMap { offset in
            CalendarDays.adding(days: offset, to: today).map(analysis.day)
        }
        let monthItems = analysis.days.values.filter { $0.day.hasPrefix(monthPrefix) && $0.day <= today }
        let costs = monthItems.compactMap { $0.actual ?? $0.estimated }
        month = costs.isEmpty ? nil : costs.reduce(Decimal.zero, +)
        monthEstimated = monthItems.contains { $0.actual == nil && $0.estimated != nil }
        recordedDays = costs.count
        monthDays = Calendar.current.component(.day, from: now)
        projection = Projection.runway(record: record, now: now)
        dailyBudgetSpend = record.daySpend(today)
        monthlyBudgetSpend = record.monthSpend(of: today)
        increases = analysis.increaseEvents
    }

    func spend(_ period: BudgetPeriod) -> BudgetSpend {
        period == .day ? dailyBudgetSpend : monthlyBudgetSpend
    }

    func warning(for budget: BudgetSettings) -> String? {
        guard budget.applies(to: currency) else { return nil }
        let warnings = BudgetPeriod.allCases.compactMap { period -> String? in
            let current = spend(period)
            guard let amount = current.amount, let limit = budget.limit(for: period),
                  let tier = BudgetTier.reached(spend: amount, budget: limit) else { return nil }
            let suffix = current.kind == .actual ? "" : "（含估算）"
            return "\(period.title)已达 \(tier.rawValue)%\(suffix)"
        }
        return warnings.isEmpty ? nil : warnings.joined(separator: " · ")
    }
}

extension BudgetSettings {
    func applies(to unit: String) -> Bool {
        enabled && applied(toUnit: unit) != nil
    }
}
