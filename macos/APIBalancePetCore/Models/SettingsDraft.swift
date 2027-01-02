import Foundation

/// A model usage row while editing in settings; fully editable, validated on save.
public struct ModelUsageDraft: Identifiable, Equatable {
    public init(model: String = "", tokens: Int? = nil, actualCost: Decimal? = nil) {
        self.model = model
        self.tokens = tokens
        self.actualCost = actualCost
    }

    public var id = UUID()
    public var model = ""
    public var tokens: Int?
    public var actualCost: Decimal?
}

public struct AccountDraft: Identifiable, Equatable {
    public init(id: UUID = UUID(), name: String = "", address: String = "", apiPath: String = "/v1/usage",
                key: String = "", threshold: Decimal = 5, isEnabled: Bool = true,
                showsInMenuBar: Bool = false, models: [ModelUsageDraft] = [], budget: BudgetSettings = BudgetSettings()) {
        self.id = id
        self.name = name
        self.address = address
        self.apiPath = apiPath
        self.key = key
        self.threshold = threshold
        self.isEnabled = isEnabled
        self.showsInMenuBar = showsInMenuBar
        self.models = models
        self.budget = budget
    }

    public var id = UUID()
    public var name = ""
    public var address = ""
    public var apiPath = "/v1/usage"
    public var key = ""
    public var threshold: Decimal = 5
    public var isEnabled = true
    public var showsInMenuBar = false
    /// Filled from the configured models or the last successful query.
    public var models: [ModelUsageDraft] = []
    /// Daily/monthly budgets for this connection (off by default).
    public var budget = BudgetSettings()

    public var summary: String {
        address.trimmingCharacters(in: .whitespaces).isEmpty ? "尚未配置地址" : address
    }

    /// True when this connection queries DeepSeek's own /user/balance endpoint (it reports balance only, no per-model usage).
    public var isDeepSeek: Bool { DeepSeek.isBalanceRequest(address: address, apiPath: apiPath) }

    /// A DeepSeek connection preset: address, path, and name.
    public static func deepSeek(name: String) -> AccountDraft {
        AccountDraft(name: name, address: DeepSeek.address, apiPath: DeepSeek.balancePath)
    }

    /// The provider adapter serving this address + API path.
    public var provider: ProviderID { Providers.id(address: address, apiPath: apiPath) }

    /// Source identity of a saved connection (drafts use a random id, so their source is built from address + path).
    public var source: String { Providers.sourceID(provider: provider, address: address, apiPath: apiPath) }

    /// Hint shown for the selected provider, if it has one.
    public var providerHint: String? { provider.descriptor.presets.first?.hint }

    /// A connection preset for a provider, named as asked.
    public static func preset(_ provider: ProviderID, name: String) -> AccountDraft {
        guard let preset = provider.descriptor.presets.first else { return AccountDraft(name: name) }
        return AccountDraft(name: name, address: preset.address, apiPath: preset.apiPath)
    }
}

public struct SettingsDraft: Equatable {
    public init() {}

    public init(accounts: [AccountDraft] = [], intervalSeconds: Int = 300, showsUsage: Bool = true,
                usagePeriod: UsagePeriod = .day) {
        self.accounts = accounts
        self.intervalSeconds = intervalSeconds
        self.showsUsage = showsUsage
        self.usagePeriod = usagePeriod
    }

    public var accounts: [AccountDraft] = []
    public var intervalSeconds: Int = 300
    public var showsUsage = true
    public var usagePeriod: UsagePeriod = .day

    public var selectedAccountID: UUID?

    public func account(_ id: UUID?) -> AccountDraft? {
        accounts.first { $0.id == id }
    }
}

public enum UsagePeriod: String, CaseIterable, Identifiable, Codable, Sendable {
    case day, week, month

    public var id: String { rawValue }

    /// The on-disk token used by settings files ("24h", "7d", "30d").
    public var storageValue: String {
        switch self {
        case .day: "24h"
        case .week: "7d"
        case .month: "30d"
        }
    }

    public init?(storageValue: String) {
        switch storageValue {
        case "24h": self = .day
        case "7d": self = .week
        case "30d": self = .month
        default: return nil
        }
    }

    public var title: String {
        switch self {
        case .day: "近 24 小时"
        case .week: "近 7 天"
        case .month: "近 30 天"
        }
    }

    public var days: Int {
        switch self {
        case .day: 1
        case .week: 7
        case .month: 30
        }
    }

    public var note: String? {
        self == .day ? "按今日汇总，非滚动 24 小时" : nil
    }

    /// Inclusive date window ending today, generated in the local calendar.
    public func window(now: Date = Date(), calendar: Calendar = .current) -> (start: String, end: String) {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        let end = calendar.startOfDay(for: now)
        let start = calendar.date(byAdding: .day, value: -(days - 1), to: end) ?? end
        return (formatter.string(from: start), formatter.string(from: end))
    }
}

public enum SettingsValidator {
    /// Validates a draft and returns user-facing errors.
    public static func errors(for draft: SettingsDraft) -> [String] {
        var errors: [String] = []
        if !(60...86_400).contains(draft.intervalSeconds) {
            errors.append("刷新间隔需为 60～86400 秒。")
        }
        var seen = Set<String>()
        for account in draft.accounts {
            let label = account.name.trimmingCharacters(in: .whitespaces).isEmpty
                ? "未命名连接" : "“\(account.name)”"
            if account.name.trimmingCharacters(in: .whitespaces).isEmpty {
                errors.append("请为每个连接填写名称。")
            }
            do {
                _ = try Endpoint.build(address: account.address, apiPath: account.apiPath)
            } catch let error as BalanceError {
                errors.append("\(label)：\(error.message)")
            } catch {
                errors.append("\(label)：地址无效。")
            }
            if account.key.contains(where: { $0.isWhitespace }) {
                errors.append("\(label)：API Key 不能含空格或换行。")
            }
            if account.threshold < 0 {
                errors.append("\(label)：低余额阈值不能小于 0。")
            }
            for problem in account.budget.validationErrors {
                errors.append("\(label)：\(problem)")
            }
            let lowered = account.name.trimmingCharacters(in: .whitespaces).lowercased()
            if !lowered.isEmpty, !seen.insert(lowered).inserted {
                errors.append("连接名称不能重复：\(account.name)")
            }
        }
        if draft.accounts.filter(\.showsInMenuBar).count > 1 {
            errors.append("菜单栏一次只显示一个连接。")
        }
        return errors
    }
}
