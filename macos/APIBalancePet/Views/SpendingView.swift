import APIBalancePetCore
import SwiftUI

struct SpendingView: View {
    @ObservedObject var model: AppModel
    let account: StoredAccount
    let state: AccountState
    @State private var expanded = false
    @State private var clearing = false

    var body: some View {
        if let snapshot = state.snapshot, !snapshot.unlimited {
            if !state.isStale, let warning = state.summary?.warning(for: account.budget) {
                Label(warning, systemImage: "bell.badge")
                    .font(.caption.weight(.medium)).foregroundStyle(.orange)
            }
            DisclosureGroup(isExpanded: $expanded) {
                VStack(alignment: .leading, spacing: 10) {
                    if let summary = state.summary {
                        SpendingDetails(summary: summary, budget: account.budget)
                    } else {
                        Text("尚无消费记录，刷新成功后开始统计。").foregroundStyle(.secondary)
                    }
                    if account.budget.enabled && model.notificationStatus == .denied {
                        Text("系统通知不可用，预算提醒会显示在此卡片。").foregroundStyle(.secondary)
                    }
                    Button("清除此连接的记录…", role: .destructive) { clearing = true }
                        .buttonStyle(.borderless)
                        .confirmationDialog("清除「\(account.name)」各币种的消费记录？", isPresented: $clearing,
                                            titleVisibility: .visible) {
                            Button("清除记录", role: .destructive) { model.clearHistory(account.id) }
                            Button("取消", role: .cancel) {}
                        } message: {
                            Text("清除后将重新统计趋势，预算设置保留。")
                        }
                }
                .padding(.top, 6)
                .font(.caption)
                .fixedSize(horizontal: false, vertical: true)
            } label: {
                Text("趋势与预算").font(.caption.weight(.medium))
            }
            .accessibilityIdentifier("spending-details")
        }
    }
}

private struct SpendingDetails: View {
    let summary: SpendingSummary
    let budget: BudgetSettings
    @State private var range = 7

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            let today = summary.days.last
            LabeledContent("今日消费", value: amount(today?.actual ?? today?.estimated, estimated: today?.actual == nil))
            LabeledContent("本月消费", value: amount(summary.month, estimated: summary.monthEstimated))
            Text("本月已记录 \(summary.recordedDays)/\(summary.monthDays) 天 · \(summary.currency)")
                .foregroundStyle(.secondary)
            Picker("趋势范围", selection: $range) {
                Text("近 7 天").tag(7)
                Text("近 30 天").tag(30)
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            SpendChart(days: Array(summary.days.suffix(range)), currency: summary.currency)
                .id(range)
            Divider()
            LabeledContent("近 7 日日均", value: amount(summary.projection.average))
            LabeledContent("预计可用", value: summary.projection.estimate.text)
            Text("过去 7 个完整自然日中有 \(summary.projection.sampleDays) 个可比日，至少需要 3 天。")
                .foregroundStyle(.secondary)
            if budget.applies(to: summary.currency) {
                ForEach(BudgetPeriod.allCases, id: \.self) { period in
                    if let limit = budget.limit(for: period) {
                        let spend = summary.spend(period)
                        LabeledContent(period.title) {
                            Text("\(amount(spend.amount, estimated: spend.kind != .actual)) / \(AmountFormat.bare(limit))")
                        }
                        if let used = spend.amount {
                            ProgressView(value: min(1, max(0, NSDecimalNumber(decimal: used / limit).doubleValue)))
                                .tint(used >= limit ? .orange : .accentColor)
                                .accessibilityLabel(period.title)
                        }
                    }
                }
                Text("预算按保守口径计入跨日未归属下降额。").foregroundStyle(.secondary)
            } else {
                Text("可在连接设置中启用 \(summary.currency) 日预算或月预算。").foregroundStyle(.secondary)
            }
            Text("保留 90 天。余额下降仅作估算，期间余额增加可能抵消消费。已记录 \(summary.increases) 次余额增加。")
                .foregroundStyle(.secondary)
        }
        .monospacedDigit()
    }

    private func amount(_ amount: Decimal?, estimated: Bool = false) -> String {
        guard let amount else { return "未提供" }
        return (estimated ? "估算 " : "") + AmountFormat.menuBar(amount, unit: summary.currency)
    }
}

private struct SpendChart: View {
    let days: [DayCost]
    let currency: String
    @State private var offset = 0

    var body: some View {
        if !days.isEmpty {
            let top = days.compactMap { $0.actual ?? $0.estimated }.max() ?? 0
            HStack(alignment: .bottom, spacing: 2) {
                ForEach(Array(days.enumerated()), id: \.element.day) { index, day in
                    let spent = day.actual ?? day.estimated
                    let ratio = top > 0 ? NSDecimalNumber(decimal: (spent ?? 0) / top).doubleValue : 0
                    Button {
                        offset = days.count - 1 - index
                    } label: {
                        RoundedRectangle(cornerRadius: 2)
                            .fill(day.actual == nil ? Color.secondary : Color.accentColor)
                            .frame(height: max(2, ratio * 64))
                            .opacity(spent == nil ? 0 : 1)
                            .frame(maxWidth: .infinity, minHeight: 70, alignment: .bottom)
                            .background(index == days.count - 1 - offset ? Color.accentColor.opacity(0.14) : .clear)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(detail(day))
                    .accessibilityLabel(detail(day))
                }
            }
            .frame(height: 70)
            .focusable()
            .onKeyPress(.leftArrow) {
                offset = min(days.count - 1, offset + 1)
                return .handled
            }
            .onKeyPress(.rightArrow) {
                offset = max(0, offset - 1)
                return .handled
            }
            HStack {
                Text(days[0].day.suffix(5))
                Spacer()
                Text("短线为 0，空白为缺失")
                Spacer()
                Text(days[days.count - 1].day.suffix(5))
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
            Text(detail(days[max(0, days.count - 1 - offset)]))
                .accessibilityLabel("所选日期消费")
                .accessibilityValue(detail(days[max(0, days.count - 1 - offset)]))
        }
    }

    private func detail(_ day: DayCost) -> String {
        var text = day.day + " · "
        if let value = day.actual ?? day.estimated {
            text += (day.actual == nil ? "估算 " : "实际 ") + AmountFormat.menuBar(value, unit: currency)
        } else {
            text += "暂无数据"
        }
        if day.notAttributed > 0 {
            text += " · 跨日未归属 " + AmountFormat.menuBar(day.notAttributed, unit: currency)
        }
        return text
    }
}
