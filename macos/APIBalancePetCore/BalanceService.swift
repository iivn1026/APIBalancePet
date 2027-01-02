import Foundation

/// GET requests to user-configured HTTPS endpoints only.
///
/// Requests carry a Bearer key, never follow redirects, and time out after 20 s. The provider adapter
/// chosen from the address + API path decides how the request is shaped and how the payload is parsed.
public enum BalanceService {
    public static let timeout: TimeInterval = 20

    public static func request(for account: BalanceTarget, period: UsagePeriod?, now: Date = Date()) throws -> URLRequest {
        let provider = Providers.resolve(address: account.address, apiPath: account.apiPath)
        var components = URLComponents(url: try Endpoint.build(address: account.address, apiPath: account.apiPath),
                                       resolvingAgainstBaseURL: false)!
        // Only stats-style providers take the date range; balance endpoints reject or ignore it.
        if let period, provider.usageWindow(address: account.address, apiPath: account.apiPath) == .apiRange {
            let window = period.window(now: now)
            components.queryItems = [
                URLQueryItem(name: "start_date", value: window.start),
                URLQueryItem(name: "end_date", value: window.end),
                URLQueryItem(name: "days", value: String(period.days)),
            ]
        }
        guard let url = components.url else { throw BalanceError.invalidEndpoint("地址无效。") }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        request.httpMethod = "GET"
        request.setValue("Bearer \(account.key)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return request
    }

    public static func fetch(_ account: BalanceTarget, period: UsagePeriod?, session: URLSession = sharedSession,
                      now: Date = Date()) async throws -> BalanceSnapshot {
        let requestedAt = now
        let request = try request(for: account, period: period, now: requestedAt)
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw BalanceError.invalidResponse }
            switch http.statusCode {
            case 200..<300:
                break
            case 401: throw BalanceError.keyRejected
            case 403: throw BalanceError.noPermission
            case 404: throw BalanceError.notFound
            case 429: throw BalanceError.throttled
            default: throw BalanceError.http(http.statusCode)
            }
            guard data.isEmpty == false else { throw BalanceError.invalidResponse }
            let payload: Any
            do { payload = try JSONSerialization.jsonObject(with: data) }
            catch { throw BalanceError.invalidResponse }
            let provider = Providers.id(address: account.address, apiPath: account.apiPath)
            return try BalanceParser.parse(payload, now: requestedAt, provider: provider, address: account.address,
                                           apiPath: account.apiPath, period: period, accountID: account.accountID)
        } catch let error as BalanceError {
            throw error
        } catch let error as URLError where error.code == .fileDoesNotExist {
            throw BalanceError.missingHTTPSAsset
        } catch is DecodingError {
            throw BalanceError.invalidResponse
        } catch {
            throw BalanceError.network
        }
    }

    public static let sharedSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        return URLSession(configuration: configuration)
    }()
}

/// The shape shared by drafts (settings) and stored accounts (runtime).
public protocol BalanceTarget {
    var address: String { get }
    var apiPath: String { get }
    var key: String { get }
    /// Stable account identifier used to tag snapshots and keep histories apart.
    var accountID: String? { get }
}

public extension BalanceTarget {
    var accountID: String? { nil }
}

extension AccountDraft: BalanceTarget {
    public var accountID: String? { id.uuidString }
}
