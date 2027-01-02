import Foundation

// MARK: - Usage types

/// One model row returned by a compatible balance endpoint.
public struct ModelUsage: Identifiable, Equatable, Sendable, Codable {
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

    private enum CodingKeys: String, CodingKey { case model, tokens, actualCost }
}

/// The amount the endpoint reported, with the meaning the endpoint gave it.
public enum BalanceKind: String, Equatable, Sendable, Codable {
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
