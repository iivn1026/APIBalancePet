import Foundation

// MARK: - Usage types

/// One model row returned by a compatible balance endpoint.
public struct ModelUsage: Identifiable, Equatable, Sendable {
    public init(model: String, tokens: Int?, actualCost: Decimal?) {
        self.model = model
        self.tokens = tokens
        self.actualCost = actualCost
    }

    public let id = UUID()
    public let model: String
    /// Token total, or nil when the endpoint omitted it.
    public let tokens: Int?
    /// Actual charge in USD, or nil when the endpoint did not report it.
    public let actualCost: Decimal?

    public static func == (lhs: ModelUsage, rhs: ModelUsage) -> Bool {
        lhs.model == rhs.model && lhs.tokens == rhs.tokens && lhs.actualCost == rhs.actualCost
    }
}

/// The amount the endpoint reported, with the meaning the endpoint gave it.
public enum BalanceKind: String, Equatable, Sendable {
    case wallet
    case quota
    case subscription

    public var label: String {
        switch self {
        case .wallet: "钱包余额"
        case .quota: "Key 剩余额度"
        case .subscription: "订阅剩余额度"
        }
    }
}

public struct BalanceSnapshot: Equatable, Sendable {
    public init(amount: Decimal, unit: String, kind: BalanceKind, unlimited: Bool,
                models: [ModelUsage], fetchedAt: Date) {
        self.amount = amount
        self.unit = unit
        self.kind = kind
        self.unlimited = unlimited
        self.models = models
        self.fetchedAt = fetchedAt
    }

    public let amount: Decimal
    public let unit: String
    public let kind: BalanceKind
    public let unlimited: Bool
    public let models: [ModelUsage]
    public let fetchedAt: Date
}

// MARK: - Parsing

/// Errors surfaced to the UI. Messages are user-facing Chinese text.
public enum BalanceError: Error, Equatable {
    case invalidEndpoint(String)
    case invalidResponse
    case invalidJSON
    case noPermission
    case keyRejected
    case notFound
    case throttled
    case http(Int)
    case network
    case missingHTTPSAsset

    public var message: String {
        switch self {
        case .invalidEndpoint(let text): text
        case .invalidResponse: "站点返回的不是 JSON 余额数据。"
        case .invalidJSON: "站点返回的余额数据无法解析。"
        case .keyRejected: "API Key 无效，请检查设置。"
        case .noPermission: "此 Key 没有查询权限。"
        case .notFound: "没有找到余额接口，请检查地址。"
        case .throttled: "查询太频繁，请稍后再试。"
        case .http(let code): "查询失败（HTTP \(code)），请稍后再试。"
        case .network: "网络连接失败，请检查网络或请求地址。"
        case .missingHTTPSAsset: "程序缺少 HTTPS 运行文件，请重新安装新版。"
        }
    }
}

extension BalanceError: LocalizedError {
    public var errorDescription: String? { message }
}

// MARK: - Numbers

public enum BalanceNumbers {
    /// Parses a JSON number without going through binary floating point.
    ///
    /// Accepts numbers and numeric strings; rejects booleans, NaN, infinity and
    /// anything that is not finite.
    public static func decimal(_ value: Any?) -> Decimal? {
        switch value {
        case let number as NSNumber:
            if CFGetTypeID(number) == CFBooleanGetTypeID() { return nil }
            let text = number.stringValue
            guard let parsed = Decimal(string: text, locale: Locale(identifier: "en_US_POSIX")),
                  parsed.isFinite else { return nil }
            return parsed
        case let text as String:
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty,
                  let parsed = Decimal(string: trimmed, locale: Locale(identifier: "en_US_POSIX")),
                  parsed.isFinite else { return nil }
            return parsed
        default:
            return nil
        }
    }

    /// Integer tokens: accepts whole numbers and numeric strings, rejects booleans.
    public static func tokens(_ value: Any?) -> Int? {
        if case let number as NSNumber = value {
            if CFGetTypeID(number) == CFBooleanGetTypeID() { return nil }
            let double = number.doubleValue
            guard double.isFinite, double >= 0, double == double.rounded(),
                  double <= Double(Int.max) else { return nil }
            return Int(double)
        }
        if let text = value as? String, let parsed = Int(text.trimmingCharacters(in: .whitespaces)) {
            return parsed >= 0 ? parsed : nil
        }
        return nil
    }
}

/// DeepSeek serves its account balance from a fixed path and a fixed response shape.
public enum DeepSeek {
    public static let host = "api.deepseek.com"
    public static let address = "https://api.deepseek.com"
    public static let balancePath = "/user/balance"

    /// True when an address and path point at DeepSeek's balance endpoint (host case-insensitive, path exact after trimming).
    public static func isBalanceRequest(address: String, apiPath: String) -> Bool {
        guard let url = try? Endpoint.build(address: address, apiPath: apiPath),
              let host = url.host?.lowercased(), host == Self.host else { return false }
        // Endpoint.build replaces the address's own path with apiPath; a trailing slash is tolerated.
        var path = url.path
        while path.count > 1 && path.hasSuffix("/") { path.removeLast() }
        return path == balancePath
    }

    /// Reads DeepSeek's get-user-balance payload:
    /// {"is_available": true, "balance_infos": [{"currency":"CNY","total_balance":"110.00","granted_balance":"10.00","topped_up_balance":"100.00"}]}.
    /// total_balance already includes granted credit. When both CNY and USD entries exist the first one is shown; currencies are never mixed.
    public static func parse(_ root: [String: Any], now: Date) -> BalanceSnapshot? {
        guard let infos = root["balance_infos"] as? [[String: Any]] else { return nil }
        for info in infos {
            guard let total = BalanceNumbers.decimal(info["total_balance"]) else { continue }
            let currency = (info["currency"] as? String)?.trimmingCharacters(in: .whitespaces).uppercased()
            let unit = (currency?.isEmpty == false ? currency! : "USD")
            return BalanceSnapshot(amount: total, unit: unit, kind: .wallet, unlimited: false, models: [], fetchedAt: now)
        }
        return nil
    }
}

public enum BalanceParser {
    /// Parses the compatible response structure. The payload may wrap everything in `data`.
    public static func parse(_ payload: Any, unitFallback: String = "USD", now: Date = Date()) throws -> BalanceSnapshot {
        guard var root = payload as? [String: Any] else { throw BalanceError.invalidResponse }
        if let data = root["data"] as? [String: Any] { root = data }

        if let valid = root["isValid"], isFalse(valid) {
            throw BalanceError.keyRejected
        }
        // DeepSeek answers in its own shape: balance_infos, amounts as strings, no unit field.
        if let deepSeek = DeepSeek.parse(root, now: now) { return deepSeek }
        let mode = root["mode"] as? String
        let unit = (root["unit"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? unitFallback
        let models = parseModels(root["model_stats"])

        if let balance = BalanceNumbers.decimal(root["balance"]) {
            return BalanceSnapshot(amount: balance, unit: unit, kind: .wallet,
                                   unlimited: false, models: models, fetchedAt: now)
        }
        let quota = root["quota"] as? [String: Any]
        if mode == "quota_limited", let remaining = BalanceNumbers.decimal(root["remaining"])
            ?? BalanceNumbers.decimal(quota?["remaining"]) {
            return BalanceSnapshot(amount: remaining, unit: unit, kind: .quota,
                                   unlimited: false, models: models, fetchedAt: now)
        }
        let subscription = root["subscription"] as? [String: Any]
        if let remaining = BalanceNumbers.decimal(root["remaining"]) ?? BalanceNumbers.decimal(subscription?["remaining"]) {
            let unlimited = remaining == -1
            return BalanceSnapshot(amount: unlimited ? 0 : remaining, unit: unit, kind: .subscription,
                                   unlimited: unlimited, models: models, fetchedAt: now)
        }
        throw BalanceError.invalidResponse
    }

    /// JSON false, or a numeric 0, which some endpoints send for an invalid key.
    private static func isFalse(_ value: Any) -> Bool {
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
