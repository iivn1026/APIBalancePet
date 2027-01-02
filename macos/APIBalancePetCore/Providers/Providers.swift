import Foundation

// MARK: - Capabilities

/// How a provider's expenses can be known. Ordered from strongest to weakest evidence.
public enum UsageEvidence: String, Codable, Sendable, Equatable {
    /// The provider reports a confirmed total for each calendar day (natural day).
    case calendarDaily
    /// The provider reports a confirmed total for a rolling window ending today (24h / 7d / 30d).
    case rolling
    /// Only the balance is reported; spending can only be estimated from its decreases.
    case balanceOnly
}

/// The statistics window a provider request asks for.
public enum UsageWindow: String, Codable, Sendable, Equatable {
    /// start_date / end_date / days, interpreted by the server in its own day boundaries.
    case apiRange
    /// No statistics parameters at all.
    case none
}

public enum UsageCapability: String, Codable, Sendable, Equatable {
    /// The provider reports per-model rows for its statistics window.
    case modelBreakdown
    /// The provider reports a total spent for a window, but no per-model rows.
    case totalOnly
    /// No usage data is provided.
    case none
}

/// What a provider reports and what the app may therefore claim. The provider decides which request to
/// send and how its payload maps onto a snapshot; the app decides what it may conclude from it.
public struct ProviderCapabilities: Equatable, Sendable {
    public init(evidence: UsageEvidence, usageWindow: UsageWindow, usage: UsageCapability,
                balanceKind: BalanceKind, unlimited: Bool, notes: [String] = []) {
        self.evidence = evidence
        self.usageWindow = usageWindow
        self.usage = usage
        self.balanceKind = balanceKind
        self.unlimited = unlimited
        self.notes = notes
    }

    /// What kind of usage evidence the provider can ever give.
    public let evidence: UsageEvidence
    /// Whether requests carry the start_date/end_date/days parameters.
    public let usageWindow: UsageWindow
    public let usage: UsageCapability
    public let balanceKind: BalanceKind
    public let unlimited: Bool
    /// Short explanations shown under the account card.
    public let notes: [String]

    /// Model rows mean per-window usage only when the provider reports a window; balance-only sources never have any.
    public var showsModelUsage: Bool { usage == .modelBreakdown && evidence != .balanceOnly }
}

// MARK: - Normalised snapshot

/// A normalised balance reading. `amount` is the usable balance; an unlimited subscription has no amount
/// (`amount == nil`) and is never counted as zero or as spending.
public struct BalanceSnapshot: Equatable, Sendable {
    public init(amount: Decimal?, unit: String, kind: BalanceKind, unlimited: Bool,
                models: [ModelUsage], fetchedAt: Date, provider: ProviderID = .generic, accountID: String? = nil,
                source: String? = nil, evidence: UsageEvidence? = nil, usageWindow: UsageWindow? = nil,
                usage: UsageCapability? = nil, period: UsagePeriod? = nil,
                windowStart: String? = nil, windowEnd: String? = nil, usageTotal: Decimal? = nil,
                notes: [String] = []) {
        self.amount = amount
        self.unit = unit
        self.kind = kind
        self.unlimited = unlimited
        self.models = models
        self.fetchedAt = fetchedAt
        self.provider = provider
        self.accountID = accountID
        self.source = source
        self.evidence = evidence ?? provider.descriptor.capabilities(for: nil).evidence
        self.usageWindow = usageWindow ?? provider.descriptor.capabilities(for: nil).usageWindow
        self.usage = usage ?? provider.descriptor.capabilities(for: nil).usage
        self.period = period
        self.windowStart = windowStart
        self.windowEnd = windowEnd
        self.usageTotal = usageTotal
        self.notes = notes
    }

    /// Nil when the balance is unlimited; otherwise the usable amount (zero is valid).
    public let amount: Decimal?
    public let unit: String
    public let kind: BalanceKind
    public let unlimited: Bool
    public let models: [ModelUsage]
    public let fetchedAt: Date
    public var provider: ProviderID
    /// Account the reading was fetched for (filled by the service).
    public var accountID: String?
    /// Full origin + path the reading came from; readings with a different source are never compared.
    public var source: String?
    public var evidence: UsageEvidence
    public var usageWindow: UsageWindow
    public var usage: UsageCapability
    /// Statistics window requested (nil when usage display is off or the provider takes no window).
    public var period: UsagePeriod?
    /// Inclusive local dates the statistics cover ("yyyy-MM-dd"), when a window was requested.
    public var windowStart: String?
    public var windowEnd: String?
    /// Confirmed total spent in the requested window when the provider reports a sum rather than rows.
    public var usageTotal: Decimal?
    public var notes: [String]

    /// True when the models list is real per-window usage (not a lifetime total, not list price).
    public var showsModelUsage: Bool { provider.descriptor.capabilities(for: self).showsModelUsage }

    /// What the provider can tell about usage of this reading; also carries the balance kind and notes.
    public var capabilities: ProviderCapabilities { provider.descriptor.capabilities(for: self) }
}

// MARK: - Provider protocol

public enum ProviderID: String, Codable, CaseIterable, Sendable {
    case generic
    case deepseek
    case openrouter

    public var descriptor: any ProviderAdapter.Type {
        switch self {
        case .generic: GenericProvider.self
        case .deepseek: DeepSeekProvider.self
        case .openrouter: OpenRouterProvider.self
        }
    }

    public var displayName: String { descriptor.displayName }
}

/// A provider adapter: recognises the addresses it serves, builds the request, parses the payload into a
/// normalised snapshot, and describes what the data can be used for.
public protocol ProviderAdapter {
    static var id: ProviderID { get }
    static var displayName: String { get }
    /// Built-in connections of this provider as offered in settings.
    static var presets: [ProviderPreset] { get }
    /// True when an address + API path belong to this provider. Unowned addresses fall back to Generic.
    static func matches(address: String, apiPath: String) -> Bool
    /// The statistics parameters this provider reads.
    static func usageWindow(address: String, apiPath: String) -> UsageWindow
    /// Parses the payload. Returns nil when the payload is not this provider's shape (only Generic does that).
    /// `context` carries the request details so the snapshot can be normalised completely.
    static func parse(_ payload: Any, context: ProviderContext) throws -> BalanceSnapshot?
    /// What this provider can be used for; `snapshot` refines it (kind, unlimited) when the reading is known.
    static func capabilities(for snapshot: BalanceSnapshot?) -> ProviderCapabilities
}

/// Details of the request the payload answers.
public struct ProviderContext: Sendable {
    public init(now: Date, period: UsagePeriod? = nil, address: String = "", apiPath: String = "",
                accountID: String? = nil, windowStart: String? = nil, windowEnd: String? = nil) {
        self.now = now
        self.period = period
        self.address = address
        self.apiPath = apiPath
        self.accountID = accountID
        self.windowStart = windowStart
        self.windowEnd = windowEnd
    }

    public var now: Date
    public var period: UsagePeriod?
    public var unitFallback = "USD"
    public var address: String
    public var apiPath: String
    public var accountID: String?
    public var windowStart: String?
    public var windowEnd: String?
}

public struct ProviderPreset: Equatable, Sendable {
    public init(name: String, address: String, apiPath: String, hint: String) {
        self.name = name
        self.address = address
        self.apiPath = apiPath
        self.hint = hint
    }

    public var name: String
    public var address: String
    public var apiPath: String
    /// Shown in the settings editor when the selected connection uses this preset.
    public var hint: String
}

/// Address/path helpers shared by the adapters.
public enum ProviderAddress {
    /// Lower-cased host and the effective path (trailing slashes removed) for an HTTPS address + API path.
    /// The host is taken from the address itself and the path from the API path, matching the request that will be
    /// sent (Endpoint.build replaces the address's own path). A trailing slash on the API path is tolerated.
    public static func resolve(address: String, apiPath: String, fullPath: Bool = false) -> (host: String, path: String)? {
        let trimmedAddress = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var components = URLComponents(string: trimmedAddress), components.scheme?.lowercased() == "https",
              let host = components.host?.lowercased(), !host.isEmpty,
              components.user == nil, components.password == nil else { return nil }
        var full = apiPath.trimmingCharacters(in: .whitespaces)
        if full.isEmpty { full = "/v1/usage" }
        guard full.hasPrefix("/"), !full.hasPrefix("//"), !full.contains("?"), !full.contains("#"),
              !full.contains("\\"), !full.contains(where: { $0.isWhitespace }) else { return nil }
        components.path = full
        guard let url = components.url else { return nil }
        guard fullPath else { return (host, url.path) }
        var path = apiPath.trimmingCharacters(in: .whitespaces)
        if path.isEmpty { path = "/v1/usage" }
        while path.count > 1 && path.hasSuffix("/") { path.removeLast() }
        return (host, path)
    }

    /// Origin + path the reading came from, e.g. "generic:gateway.example.com/v1/usage".
    public static func sourceID(provider: ProviderID, address: String, apiPath: String) -> String {
        guard let resolved = resolve(address: address, apiPath: apiPath) else {
            return "\(provider.rawValue):\(address.trimmingCharacters(in: .whitespaces).lowercased())\(apiPath)"
        }
        return "\(provider.rawValue):\(resolved.host)\(resolved.path)"
    }
}

// MARK: - Generic

/// The stats-style JSON the app has always supported (balance / mode / remaining / model_stats).
public enum GenericProvider: ProviderAdapter {
    public static let id = ProviderID.generic
    public static let displayName = "兼容接口（Generic）"
    public static var presets: [ProviderPreset] { [] }

    public static func matches(address: String, apiPath: String) -> Bool { true }

    public static func usageWindow(address: String, apiPath: String) -> UsageWindow { .apiRange }

    public static func parse(_ payload: Any, context: ProviderContext) throws -> BalanceSnapshot? {
        guard var root = payload as? [String: Any] else { throw BalanceError.invalidResponse }
        if let data = root["data"] as? [String: Any] { root = data }

        if let valid = root["isValid"], BalanceParser.isFalse(valid) {
            throw BalanceError.keyRejected
        }
        let mode = root["mode"] as? String
        let unit = (root["unit"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? context.unitFallback
        let models = BalanceParser.parseModels(root["model_stats"])
        var snapshot: BalanceSnapshot

        if let balance = BalanceNumbers.decimal(root["balance"]) {
            snapshot = BalanceSnapshot(amount: balance, unit: unit, kind: .wallet, unlimited: false,
                                       models: models, fetchedAt: context.now)
        } else if mode == "quota_limited", let remaining = BalanceNumbers.decimal(root["remaining"])
                    ?? BalanceNumbers.decimal((root["quota"] as? [String: Any])?["remaining"]) {
            snapshot = BalanceSnapshot(amount: remaining, unit: unit, kind: .quota, unlimited: false,
                                       models: models, fetchedAt: context.now)
        } else if let remaining = BalanceNumbers.decimal(root["remaining"]) ?? BalanceNumbers.decimal((root["subscription"] as? [String: Any])?["remaining"]) {
            // A plain remaining amount (with or without subscription details) is subscription credit; -1 means unlimited.
            let unlimited = remaining == -1
            snapshot = BalanceSnapshot(amount: unlimited ? nil : remaining, unit: unit, kind: .subscription,
                                       unlimited: unlimited, models: models, fetchedAt: context.now)
        } else {
            throw BalanceError.invalidResponse
        }
        snapshot.accountID = context.accountID
        if !context.address.isEmpty {
            snapshot.source = ProviderAddress.sourceID(provider: .generic, address: context.address, apiPath: context.apiPath)
        }
        guard let period = context.period else { return snapshot }
        let window = period.window(now: context.now)
        snapshot.period = period
        snapshot.windowStart = context.windowStart ?? window.start
        snapshot.windowEnd = context.windowEnd ?? window.end

        // Request parameters alone do not establish that a provider honored the range.
        if period == .day, let usage = root["usage"] as? [String: Any],
           usage["start"] as? String == snapshot.windowStart, usage["end"] as? String == snapshot.windowEnd,
           let total = usage["total"] as? [String: Any],
           ((total["unit"] as? String) ?? "USD").uppercased() == unit.uppercased(),
           let cost = BalanceNumbers.decimal(total["actual_cost"]), cost.isFinite, cost >= 0 {
            snapshot.evidence = .calendarDaily
            snapshot.usageTotal = cost
            if models.isEmpty { snapshot.usage = .totalOnly }
        }
        return snapshot
    }

    public static func capabilities(for snapshot: BalanceSnapshot?) -> ProviderCapabilities {
        ProviderCapabilities(evidence: snapshot?.evidence ?? .rolling, usageWindow: .apiRange, usage: snapshot?.usage ?? .modelBreakdown,
                             balanceKind: snapshot?.kind ?? .wallet, unlimited: snapshot?.unlimited ?? false,
                             notes: snapshot?.kind == .subscription && snapshot?.unlimited == true ? ["订阅不限额，不计入金额。"] : [])
    }
}

/// DeepSeek serves its account balance from a fixed path and a fixed response shape.
public enum DeepSeek {
    public static let host = DeepSeekProvider.host
    public static let address = DeepSeekProvider.address
    public static let balancePath = DeepSeekProvider.balancePath

    /// True when an address and path point at DeepSeek's balance endpoint (host case-insensitive, path exact after trimming).
    public static func isBalanceRequest(address: String, apiPath: String) -> Bool {
        guard let resolved = ProviderAddress.resolve(address: address, apiPath: apiPath) else { return false }
        return resolved.host == host && resolved.path == balancePath
    }

    /// Reads DeepSeek's get-user-balance payload; nil when the payload is not in that shape.
    public static func parse(_ root: [String: Any], now: Date) -> BalanceSnapshot? {
        try? DeepSeekProvider.parse(root, context: ProviderContext(now: now))
    }
}

public enum DeepSeekProvider: ProviderAdapter {
    public static let host = "api.deepseek.com"
    public static let address = "https://api.deepseek.com"
    public static let balancePath = "/user/balance"
    public static let id = ProviderID.deepseek
    public static let displayName = "DeepSeek"
    public static var presets: [ProviderPreset] {
        [ProviderPreset(name: "DeepSeek", address: DeepSeek.address, apiPath: DeepSeek.balancePath,
                        hint: "DeepSeek 的余额接口是 /user/balance，只返回余额（CNY/USD），不提供模型用量。")]
    }

    public static func matches(address: String, apiPath: String) -> Bool {
        guard let resolved = ProviderAddress.resolve(address: address, apiPath: apiPath) else { return false }
        return resolved.host == host && resolved.path == balancePath
    }

    public static func usageWindow(address: String, apiPath: String) -> UsageWindow { .none }

    /// Reads DeepSeek's get-user-balance payload:
    /// {"is_available": true, "balance_infos": [{"currency":"CNY","total_balance":"110.00","granted_balance":"10.00","topped_up_balance":"100.00"}]}.
    /// total_balance already includes granted credit. When both CNY and USD entries exist the first one is shown.
    public static func parse(_ payload: Any, context: ProviderContext) throws -> BalanceSnapshot? {
        guard let root = payload as? [String: Any], let infos = root["balance_infos"] as? [[String: Any]] else { return nil }
        for info in infos {
            guard let total = BalanceNumbers.decimal(info["total_balance"]) else { continue }
            let currency = (info["currency"] as? String)?.trimmingCharacters(in: .whitespaces).uppercased()
            let unit = (currency?.isEmpty == false ? currency! : "USD")
            return BalanceSnapshot(amount: total, unit: unit, kind: .wallet, unlimited: false, models: [],
                                   fetchedAt: context.now, provider: .deepseek, accountID: context.accountID,
                                   source: ProviderAddress.sourceID(provider: .deepseek, address: context.address, apiPath: context.apiPath),
                                   evidence: .balanceOnly, usageWindow: UsageWindow.none, usage: UsageCapability.none, notes: Self.capabilities(for: nil).notes)
        }
        return nil
    }

    public static func capabilities(for snapshot: BalanceSnapshot?) -> ProviderCapabilities {
        ProviderCapabilities(evidence: .balanceOnly, usageWindow: .none, usage: .none, balanceKind: .wallet,
                             unlimited: false, notes: ["接口只返回余额，不提供模型用量。"])
    }
}

// MARK: - OpenRouter

/// OpenRouter's credits endpoint: https://openrouter.ai/docs/api/api-reference/credits/get-remaining-credits
/// GET /api/v1/credits → {"data": {"total_credits": 100.5, "total_usage": 25.75, optional grant_credits / grant_usage}}.
/// total_credits / total_usage are the account's purchased credits and their usage; active grants are reported
/// separately and may expire or be restricted. Remaining balance = (total_credits − total_usage) + (grant_credits − grant_usage).
/// Organization accounts need a management key or a key created by an organization admin; other keys get 403.
public enum OpenRouterProvider: ProviderAdapter {
    public static let id = ProviderID.openrouter
    public static let displayName = "OpenRouter"
    public static let host = "openrouter.ai"
    public static let address = "https://openrouter.ai"
    public static let creditsPath = "/api/v1/credits"

    public static var presets: [ProviderPreset] {
        [ProviderPreset(name: "OpenRouter", address: address, apiPath: creditsPath,
                        hint: "OpenRouter 的 /api/v1/credits 只返回账户额度（USD：已购额度减已用，再加上有效赠送额度），不提供模型明细。组织账户需要管理 Key 或组织管理员创建的 Key。")]
    }

    public static func matches(address: String, apiPath: String) -> Bool {
        guard let resolved = ProviderAddress.resolve(address: address, apiPath: apiPath) else { return false }
        return resolved.host == host && resolved.path == creditsPath
    }

    public static func usageWindow(address: String, apiPath: String) -> UsageWindow { .none }

    public static func parse(_ payload: Any, context: ProviderContext) throws -> BalanceSnapshot? {
        guard let root = payload as? [String: Any] else { throw BalanceError.invalidResponse }
        guard let data = root["data"] as? [String: Any], data["total_credits"] != nil || data["total_usage"] != nil else {
            // Not OpenRouter's credits payload at all; let the generic parser report the useful error.
            return nil
        }
        guard let purchased = BalanceNumbers.decimal(data["total_credits"]),
              let used = BalanceNumbers.decimal(data["total_usage"]) else { throw BalanceError.invalidResponse }
        var remaining = purchased - used
        // Grants are optional and only counted when both of their totals are present and valid.
        if let grant = BalanceNumbers.decimal(data["grant_credits"]),
           let grantUsed = BalanceNumbers.decimal(data["grant_usage"]) {
            remaining += max(0, grant - grantUsed)
        }
        return BalanceSnapshot(amount: remaining, unit: "USD", kind: .wallet, unlimited: false, models: [],
                               fetchedAt: context.now, provider: .openrouter, accountID: context.accountID,
                               source: ProviderAddress.sourceID(provider: .openrouter, address: context.address, apiPath: context.apiPath),
                               evidence: .balanceOnly, usageWindow: UsageWindow.none, usage: UsageCapability.none, notes: Self.capabilities(for: nil).notes)
    }

    public static func capabilities(for snapshot: BalanceSnapshot?) -> ProviderCapabilities {
        ProviderCapabilities(evidence: .balanceOnly, usageWindow: .none, usage: .none, balanceKind: .wallet,
                             unlimited: false, notes: ["接口只返回账户额度（USD），不提供模型用量。"])
    }
}

// MARK: - Registry and parser facade

public enum Providers {
    public static let all: [any ProviderAdapter.Type] = [GenericProvider.self, DeepSeekProvider.self, OpenRouterProvider.self]

    /// The provider serving this address + API path; unowned addresses use Generic.
    public static func resolve(address: String, apiPath: String) -> any ProviderAdapter.Type {
        for provider in all where provider.id != .generic && provider.matches(address: address, apiPath: apiPath) {
            return provider
        }
        return GenericProvider.self
    }

    public static func id(address: String, apiPath: String) -> ProviderID {
        resolve(address: address, apiPath: apiPath).id
    }

    /// Source identity used to keep histories apart: provider + host + effective path.
    public static func sourceID(provider: ProviderID, address: String, apiPath: String) -> String {
        ProviderAddress.sourceID(provider: provider, address: address, apiPath: apiPath)
    }

    /// Statistics window the provider takes for this address.
    public static func usageWindow(provider: ProviderID, address: String, apiPath: String) -> UsageWindow {
        provider.descriptor.usageWindow(address: address, apiPath: apiPath)
    }
}

public enum BalanceParser {
    /// Parses a payload with the adapter of the given provider (resolved from the address when omitted).
    public static func parse(_ payload: Any, unitFallback: String = "USD", now: Date = Date(),
                             provider: ProviderID? = nil, address: String? = nil, apiPath: String = "/v1/usage",
                             period: UsagePeriod? = nil, accountID: String? = nil) throws -> BalanceSnapshot {
        var chosen = provider ?? address.map { Providers.id(address: $0, apiPath: apiPath) } ?? .generic
        if address == nil, provider == nil, chosen == .generic,
           payload is [String: Any], (payload as? [String: Any])?["balance_infos"] is [[String: Any]] {
            // A bare DeepSeek payload parsed without an address still goes to the DeepSeek adapter.
            chosen = .deepseek
        }
        var context = ProviderContext(now: now, period: period, address: address ?? "", apiPath: apiPath, accountID: accountID)
        context.unitFallback = unitFallback
        if let parsed = try chosen.descriptor.parse(payload, context: context) { return parsed }
        // The provider did not recognise the payload (it answers with its own envelope only): try Generic's shape.
        if chosen != .generic, let generic = try GenericProvider.parse(payload, context: context) { return generic }
        throw BalanceError.invalidResponse
    }

    /// JSON false, or a numeric 0, which some endpoints send for an invalid key.
    static func isFalse(_ value: Any) -> Bool {
        guard let number = value as? NSNumber else { return false }
        if CFGetTypeID(number) == CFBooleanGetTypeID() { return !number.boolValue }
        return number == 0
    }

    public static func parseModels(_ value: Any?) -> [ModelUsage] {
        guard let rows = value as? [[String: Any]] else { return [] }
        return rows.compactMap { row in
            guard let name = (row["model"] as? String) ?? (row["model_name"] as? String), !name.isEmpty else {
                return nil
            }
            // `cost` / `total_cost` are list prices, never actual charges.
            return ModelUsage(model: name,
                              tokens: BalanceNumbers.tokens(row["total_tokens"]),
                              actualCost: BalanceNumbers.decimal(row["actual_cost"]))
        }
    }
}

// MARK: - Endpoint

public enum Endpoint {
    /// Builds the final URL from the configured address and API path.
    ///
    /// The path part of the address is replaced by the API path; only HTTPS
    /// addresses without credentials, query or fragment are accepted.
    public static func build(address: String, apiPath: String) throws -> URL {
        let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var components = URLComponents(string: trimmed),
              components.scheme?.lowercased() == "https",
              let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil,
              components.query == nil, components.fragment == nil else {
            throw BalanceError.invalidEndpoint("请输入 HTTPS 地址，不要包含账号、查询参数或 #。")
        }
        let path = apiPath.trimmingCharacters(in: .whitespaces)
        let usagePath = path.isEmpty ? "/v1/usage" : path
        guard usagePath.hasPrefix("/"), !usagePath.hasPrefix("//"),
              !usagePath.contains("?"), !usagePath.contains("#"), !usagePath.contains("\\"),
              !usagePath.contains(where: { $0.isWhitespace }) else {
            throw BalanceError.invalidEndpoint("接口路径需以 / 开头，且不能包含空格、? 或 #。")
        }
        components.path = usagePath
        guard let url = components.url else {
            throw BalanceError.invalidEndpoint("请输入 HTTPS 地址，不要包含账号、查询参数或 #。")
        }
        return url
    }
}
