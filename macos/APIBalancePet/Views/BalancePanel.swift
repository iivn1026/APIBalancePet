import APIBalancePetCore
import SwiftUI

/// The popover panel: every enabled account as a rounded card with its balance,
/// status and expandable model usage.
struct BalancePanel: View {
    @ObservedObject var model: AppModel
    /// When shown in a regular window, the footer offers a Close button instead of relying on click-outside.
    var inWindow = false
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var expanded: Set<UUID> = []
    /// Measured height of the cards; the menu bar popover needs an explicit height or a
    /// ScrollView collapses to zero there.
    @State private var contentHeight: CGFloat = 0
    private static let statusItemExists = NSStatusBar.system.value(forKey: "_statusItems")
        .map { ($0 as? NSArray)?.count ?? 0 } ?? 0 > 0

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            ScrollView {
                VStack(spacing: 12) {
                    if let error = model.loadError {
                        Label(error, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
                    }
                    if model.accounts.isEmpty {
                        EmptyStateView { openSettings() }
                            .padding(.top, 24)
                    } else {
                        ForEach(model.accounts) { account in
                            AccountCard(model: model, account: account,
                                        isExpanded: expanded.contains(account.id)) {
                                if expanded.contains(account.id) {
                                    expanded.remove(account.id)
                                } else {
                                    expanded.insert(account.id)
                                }
                            }
                            .opacity(account.isEnabled ? 1 : 0.55)
                        }
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity)
                .background(GeometryReader { proxy in
                    Color.clear.preference(key: PanelContentHeightKey.self, value: proxy.size.height)
                })
            }
            .frame(height: visibleHeight)
            .onPreferenceChange(PanelContentHeightKey.self) { height in
                if abs(height - contentHeight) > 0.5 { contentHeight = height }
            }
            Divider()
            footer
        }
        .frame(width: 360)
        .onAppear {
            model.refreshAll()
            Automation.statusItemVisible = Self.statusItemExists
        }
        .accessibilityIdentifier("balance-panel")
    }

    /// Content height, capped so many cards scroll; an estimate keeps the first frame open
    /// before the measurement arrives.
    private var visibleHeight: CGFloat {
        let measured = contentHeight > 0 ? contentHeight : estimatedHeight
        return min(measured, 460)
    }

    private var estimatedHeight: CGFloat {
        model.accounts.isEmpty ? 216 : CGFloat(model.accounts.count) * 184 + 24
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text("API 余额").font(.headline)
                Text(updatedText).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button {
                model.refreshAll()
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .buttonStyle(.borderless)
            .disabled(model.accounts.allSatisfy { !$0.isEnabled })
            .help("刷新全部")
            .accessibilityLabel("刷新全部")
        }
        .padding(12)
    }

    private var updatedText: String {
        let times = model.accounts.compactMap { model.state(for: $0).refresh.lastSuccess }
        guard let latest = times.max() else { return "尚未刷新" }
        return "上次更新 \(AmountFormat.time(latest))"
    }

    private var footer: some View {
        HStack(spacing: 12) {
            Button("管理连接…") { openSettings() }
                .buttonStyle(.borderless)
            Spacer()
            if inWindow {
                Button("关闭") { dismissWindow(id: SettingsWindow.panelIdentifier) }
                    .buttonStyle(.borderless)
                    .keyboardShortcut(.cancelAction)
            }
            Button("退出") { model.quit() }
                .buttonStyle(.borderless)
                .keyboardShortcut("q")
        }
        .padding(12)
    }

    private func openSettings() {
        openWindow(id: SettingsWindow.identifier)
        if inWindow { dismissWindow(id: SettingsWindow.panelIdentifier) }
        NSApp.activate()
    }
}

/// One account's balance card.
struct AccountCard: View {
    @ObservedObject var model: AppModel
    let account: StoredAccount
    let isExpanded: Bool
    let toggleUsage: () -> Void

    var body: some View {
        let state = model.state(for: account)
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(account.name).font(.subheadline).foregroundStyle(.secondary)
                if account.id == model.menuBarAccountID {
                    Image(systemName: "menubar.rectangle")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .help("菜单栏显示此连接")
                        .accessibilityLabel("菜单栏显示此连接")
                }
                if !account.isEnabled {
                    Text("已停用").font(.caption2).foregroundStyle(.tertiary)
                }
                Spacer()
                if state.isStale {
                    Image(systemName: "clock.arrow.circlepath").foregroundStyle(.secondary)
                        .help("结果已过期，等待刷新")
                }
                if state.isLoading {
                    ProgressView().controlSize(.small)
                } else {
                    Button {
                        model.refresh(account)
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .buttonStyle(.borderless)
                    .disabled(!account.isEnabled)
                    .help("刷新此连接")
                    .accessibilityLabel("刷新 \(account.name)")
                }
            }
            balanceLine(state: state)
            statusLine(state: state)
            SpendingView(model: model, account: account, state: state)
            if let snapshot = state.snapshot, model.showsUsage {
                if !snapshot.models.isEmpty, let period = snapshot.period,
                   let start = snapshot.windowStart, let end = snapshot.windowEnd {
                    UsageList(models: snapshot.models, isExpanded: isExpanded, toggle: toggleUsage,
                              periodTitle: period.title)
                    Text(start == end ? start : "\(start) 至 \(end)")
                        .font(.caption2).foregroundStyle(.secondary)
                } else if snapshot.provider != .generic {
                    Text(snapshot.provider == .openrouter
                         ? "OpenRouter 额度接口仅返回账户余额，赠送额度可能有使用限制。"
                         : "DeepSeek 接口只返回余额，不提供模型用量。")
                        .font(.caption2).foregroundStyle(.secondary)
                }
            }
        }
        .padding(12)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.6),
                    in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
            .strokeBorder(Color(nsColor: .separatorColor).opacity(0.6)))
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private func balanceLine(state: AccountState) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            if let snapshot = state.snapshot {
                if let amount = snapshot.amount {
                    Text(AmountFormat.bare(amount))
                        .font(.system(size: 24, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(isLow(state.snapshot, account) ? Color.pink : Color.primary)
                    Text(AmountFormat.unitSymbol(snapshot.unit))
                        .font(.title3)
                        .foregroundStyle(.secondary)
                } else {
                    Text("不限额").font(.system(size: 24, weight: .semibold, design: .rounded))
                }
            } else {
                Text("—").font(.system(size: 24, weight: .semibold, design: .rounded))
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
    }

    @ViewBuilder
    private func statusLine(state: AccountState) -> some View {
        let kind = state.snapshot?.kind.label
        if let error = state.error {
            Label(error, systemImage: "exclamationmark.triangle.fill")
                .font(.caption)
                .foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
        }
        HStack(spacing: 6) {
            if let kind {
                Text(kind)
            }
            if let fetched = state.refresh.lastSuccess {
                Text(state.isStale ? "旧结果 · 上次成功 \(AmountFormat.time(fetched))" : AmountFormat.time(fetched))
            }
            if state.snapshot == nil, let attempted = state.lastAttempt {
                Text("上次尝试 \(AmountFormat.time(attempted))")
            }
            if state.error != nil && account.isEnabled && !state.isLoading {
                Button("重试") { model.refresh(account) }.buttonStyle(.borderless)
            }
            if isLow(state.snapshot, account) {
                Label("余额偏低", systemImage: "arrow.down.circle")
                    .foregroundStyle(.pink)
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }

    private func isLow(_ snapshot: BalanceSnapshot?, _ account: StoredAccount) -> Bool {
        guard let snapshot, let amount = snapshot.amount else { return false }
        return AmountFormat.isLow(amount, threshold: account.threshold)
    }
}

/// Model rows, collapsed to the first model with a disclosure control.
struct UsageList: View {
    let models: [ModelUsage]
    let isExpanded: Bool
    let toggle: () -> Void
    let periodTitle: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button(action: toggle) {
                HStack(spacing: 4) {
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right").font(.caption2)
                    Text(periodTitle.map { "模型用量 · \($0)" } ?? "模型用量")
                        .font(.caption.weight(.medium))
                    Spacer()
                    Text("\(models.count) 个模型").font(.caption).foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isExpanded ? "收起模型用量" : "展开模型用量")

            ForEach(isExpanded ? models : Array(models.prefix(1))) { usage in
                HStack {
                    Text(usage.model).font(.caption).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    VStack(alignment: .trailing, spacing: 1) {
                        Text("\(AmountFormat.tokens(usage.tokens)) tokens").font(.caption).monospacedDigit()
                        Text(AmountFormat.cost(usage.actualCost)).font(.caption2).foregroundStyle(.secondary)
                    }
                }
            }
            if isExpanded, let note = UsagePeriod.day.note, periodTitle == UsagePeriod.day.title {
                Text(note).font(.caption2).foregroundStyle(.tertiary)
            }
        }
    }
}

struct EmptyStateView: View {
    let openSettings: () -> Void

    var body: some View {
        ContentUnavailableView {
            Label("尚未添加连接", systemImage: "wallet.pass")
        } description: {
            Text("添加 HTTPS 地址与 API Key 后即可查看余额。")
        } actions: {
            Button("管理连接…", action: openSettings).buttonStyle(.borderedProminent)
        }
    }
}

private struct PanelContentHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}
