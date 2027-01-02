import APIBalancePetCore
import SwiftUI

/// Connection editor in two tabs: the selected connection, and refresh settings.
///
/// Edits stay in a draft; Save validates the whole draft before writing and shows every problem.
struct SettingsView: View {
    @ObservedObject var model: AppModel
    /// When true, no account starts selected so the refresh settings are visible first.
    var openSettingsTab = false

    @State private var draft = SettingsDraft()
    @State private var selection: UUID?
    @State private var tab: Tab = .connections
    @State private var keyVisible = false
    @State private var errors: [String] = []
    @State private var savedNotice = false

    enum Tab: Hashable { case connections, refresh }

    var body: some View {
        TabView(selection: $tab) {
            connectionsTab.tabItem { Label("连接", systemImage: "point.3.connected.trianglepath.dotted") }
                .tag(Tab.connections)
            refreshTab.tabItem { Label("刷新", systemImage: "arrow.triangle.2.circlepath") }
                .tag(Tab.refresh)
        }
        .padding(.horizontal, 20)
        .padding(.top, 14)
        .frame(minWidth: 600, minHeight: 470)
        .safeAreaInset(edge: .bottom, spacing: 0) { footer }
        .onAppear(perform: load)
        .accessibilityIdentifier("settings-root")
    }

    // MARK: Tabs

    private var connectionsTab: some View {
        HSplitView {
            connectionSidebar
                .frame(minWidth: 220, idealWidth: 240, maxWidth: 320)
            detail
                .frame(minWidth: 380, maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    /// Sidebar list with fixed-width rows. Add/remove live in the window footer, which is drawn
    /// above every pane and cannot be covered by the sidebar material.
    private var connectionSidebar: some View {
        List(selection: $selection) {
            ForEach(draft.accounts) { account in
                AccountRow(account: account, isMenuBar: account.showsInMenuBar,
                           state: model.states[account.id])
                    .tag(account.id)
                    .listRowInsets(EdgeInsets(top: 6, leading: 10, bottom: 6, trailing: 10))
            }
        }
        .listStyle(.sidebar)
        .background(Color(nsColor: .underPageBackgroundColor))
    }

    @ViewBuilder
    private var detail: some View {
        if let index = draft.accounts.firstIndex(where: { $0.id == selection }) {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Text(draft.accounts[index].name.isEmpty ? "未命名连接" : draft.accounts[index].name)
                        .font(.title2.weight(.semibold))
                    accountForm(index: index)
                }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        } else {
            ContentUnavailableView("尚未添加连接", systemImage: "wallet.pass",
                                   description: Text("点击左下角的 + 添加一个 HTTPS 地址与 API Key。"))
        }
    }

    private func accountForm(index: Int) -> some View {
        Form {
            Section("连接") {
                TextField("名称", text: $draft.accounts[index].name, prompt: Text("例如：主力账号"))
                TextField("请求地址", text: $draft.accounts[index].address, prompt: Text("https://example.com"))
                    .autocorrectionDisabled()
                TextField("接口路径", text: $draft.accounts[index].apiPath, prompt: Text("/v1/usage"))
                    .autocorrectionDisabled()
                Text("路径从站点根目录开始；地址中的路径会被替换，留空使用 /v1/usage。")
                    .font(.caption).foregroundStyle(.secondary)
                if let hint = draft.accounts[index].providerHint {
                    Text(hint)
                        .font(.caption).foregroundStyle(.secondary)
                }
                HStack {
                    if keyVisible {
                        TextField("API Key", text: $draft.accounts[index].key)
                    } else {
                        SecureField("API Key", text: $draft.accounts[index].key)
                    }
                    Button { keyVisible.toggle() } label: {
                        Image(systemName: keyVisible ? "eye.slash" : "eye")
                    }
                    .buttonStyle(.borderless)
                    .help(keyVisible ? "隐藏 Key" : "显示 Key")
                }
                Text("Key 保存在登录钥匙串，不写入配置文件。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            budgetForm(index: index)
            Section("显示") {
                Toggle("启用此连接", isOn: $draft.accounts[index].isEnabled)
                Toggle("菜单栏显示此连接", isOn: menuBarBinding(index: index))
                LabeledContent("低余额阈值") {
                    TextField("低余额阈值", value: Binding(
                        get: { draft.accounts[index].threshold },
                        set: { draft.accounts[index].threshold = max(0, $0) }
                    ), format: .number)
                    .labelsHidden()
                    .multilineTextAlignment(.trailing)
                    .frame(width: 100)
                }
                Text("低于此值时金额显示为粉色，并标注“余额偏低”。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private func budgetForm(index: Int) -> some View {
        let account = draft.accounts[index]
        let unit = model.states[account.id]?.snapshot?.unit.uppercased()
            ?? (account.isDeepSeek ? "CNY" : "USD")
        let units = Set(["CNY", "USD", unit, account.budget.currency ?? unit]).sorted()
        return Section("消费预算") {
            Toggle("启用预算提醒", isOn: Binding(get: { draft.accounts[index].budget.enabled }, set: { enabled in
                draft.accounts[index].budget.enabled = enabled
                if enabled && draft.accounts[index].budget.currency == nil {
                    draft.accounts[index].budget.currency = unit
                }
            }))
            if account.budget.enabled {
                Picker("计价单位", selection: Binding(get: { draft.accounts[index].budget.currency ?? unit },
                                                      set: { draft.accounts[index].budget.currency = $0 })) {
                    ForEach(units, id: \.self) { Text($0).tag($0) }
                }
                TextField("日预算", value: $draft.accounts[index].budget.daily,
                          format: .number, prompt: Text("留空关闭"))
                TextField("月预算", value: $draft.accounts[index].budget.monthly,
                          format: .number, prompt: Text("留空关闭"))
                Text("仅对所选单位生效。金额须大于 0，达到 80% 和 100% 时各提醒一次，估算值会标注。")
                    .font(.caption).foregroundStyle(.secondary)
                if model.notificationStatus == .denied {
                    Text("请在系统设置中允许通知。余额卡片仍会展示提醒。")
                        .font(.caption).foregroundStyle(.orange)
                }
            }
        }
    }

    private func menuBarBinding(index: Int) -> Binding<Bool> {
        Binding {
            draft.accounts[index].showsInMenuBar
        } set: { value in
            var account = draft.accounts[index]
            account.showsInMenuBar = value
            if value {
                for other in draft.accounts.indices where other != index {
                    draft.accounts[other].showsInMenuBar = false
                }
            }
            draft.accounts[index] = account
        }
    }

    private var refreshTab: some View {
        Form {
            Section("刷新间隔") {
                Stepper(value: $draft.intervalSeconds, in: 60...86_400, step: 60) {
                    Text("每 \(draft.intervalSeconds) 秒刷新一次")
                }
                Text("可设置 60～86400 秒。所有启用的连接按此间隔刷新。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("模型用量") {
                Toggle("显示模型用量", isOn: $draft.showsUsage)
                if draft.showsUsage {
                    Picker("统计范围", selection: $draft.usagePeriod) {
                        ForEach(UsagePeriod.allCases) { period in
                            Text(period.title).tag(period)
                        }
                    }
                    .pickerStyle(.segmented)
                    if let note = draft.usagePeriod.note {
                        Text(note).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    // MARK: Footer

    private var footer: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(errors, id: \.self) { error in
                Label(error, systemImage: "exclamationmark.circle.fill")
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                if tab == .connections {
                    Button(action: addAccount) {
                        Label("添加连接", systemImage: "plus")
                            .labelStyle(.iconOnly)
                            .frame(width: 18, height: 18)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.regular)
                    .help("添加连接")
                    Menu("预设") {
                        Button("DeepSeek") { addPreset(.deepseek) }
                        Button("OpenRouter") { addPreset(.openrouter) }
                    }
                    .fixedSize()
                    Button(role: .destructive, action: removeSelected) {
                        Label("删除连接", systemImage: "minus")
                            .labelStyle(.iconOnly)
                            .frame(width: 18, height: 18)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.regular)
                    .disabled(selection == nil)
                    .help("删除连接")
                    if !draft.accounts.isEmpty {
                        Text("\(draft.accounts.count) 个连接")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                if savedNotice {
                    Label("已保存", systemImage: "checkmark.circle")
                        .font(.caption)
                        .foregroundStyle(.green)
                }
                Spacer()
                Button("恢复") { load() }
                    .disabled(!changed)
                Button("保存", action: save)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut("s")
                    .disabled(!changed)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .background(.bar)
    }

    private var changed: Bool { draft != model.draft }

    // MARK: Actions

    private func load() {
        draft = model.draft
        if !draft.accounts.contains(where: { $0.id == selection }) {
            selection = draft.accounts.first?.id
        }
        errors = []
    }

    private func addAccount() {
        var account = AccountDraft()
        account.name = "连接 \(draft.accounts.count + 1)"
        account.showsInMenuBar = !draft.accounts.contains(where: \.showsInMenuBar)
        draft.accounts.append(account)
        selection = account.id
        tab = .connections
    }

    private func addPreset(_ provider: ProviderID) {
        guard let preset = provider.descriptor.presets.first else { return }
        var name = preset.name
        var index = 2
        while draft.accounts.contains(where: { $0.name == name }) {
            name = "\(preset.name) \(index)"
            index += 1
        }
        var account = AccountDraft.preset(provider, name: name)
        account.showsInMenuBar = !draft.accounts.contains(where: \.showsInMenuBar)
        draft.accounts.append(account)
        selection = account.id
        tab = .connections
    }

    private func removeSelected() {
        guard let selection, let index = draft.accounts.firstIndex(where: { $0.id == selection }) else { return }
        draft.accounts.remove(at: index)
        if !draft.accounts.contains(where: \.showsInMenuBar), !draft.accounts.isEmpty {
            draft.accounts[0].showsInMenuBar = true
        }
        self.selection = draft.accounts.indices.contains(index) ? draft.accounts[index].id : draft.accounts.last?.id
    }

    private func save() {
        do {
            try model.save(draft)
            errors = []
            savedNotice = true
            draft = model.draft
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { savedNotice = false }
        } catch {
            errors = (error as? ValidationError)?.messages ?? [error.localizedDescription]
        }
    }
}

/// A row in the connection list: name, current balance (or address), and menu bar marker.
private struct AccountRow: View {
    let account: AccountDraft
    let isMenuBar: Bool
    let state: AccountState?

    var body: some View {
        HStack(spacing: 6) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text(account.name.isEmpty ? "未命名连接" : account.name)
                        .lineLimit(1)
                    if !account.isEnabled {
                        Image(systemName: "pause.circle").font(.caption).foregroundStyle(.tertiary)
                            .accessibilityLabel("已停用")
                    }
                }
                Text(summary)
                    .font(.caption)
                    .foregroundStyle(state?.error == nil ? Color.secondary : Color.orange)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            if isMenuBar {
                Image(systemName: "menubar.rectangle").foregroundStyle(.secondary)
                    .accessibilityLabel("菜单栏显示")
            }
        }
    }

    private var summary: String {
        if let state, let snapshot = state.snapshot {
            let amount = snapshot.amount.map { AmountFormat.menuBar($0, unit: snapshot.unit) } ?? "不限额"
            return state.error == nil ? amount : "\(amount) · 刷新失败"
        }
        if let state, let error = state.error { return error }
        return account.summary
    }
}

enum SettingsWindow {
    static let identifier = "settings"
    static let panelIdentifier = "panel"
}
