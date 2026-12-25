import Foundation
import Security

public struct StoredAccount: Identifiable, Codable, Equatable, BalanceTarget {
    public var id: UUID
    public var name: String
    public var address: String
    public var apiPath: String
    public var threshold: Decimal
    public var isEnabled: Bool
    /// Held in the keychain; never written to settings.json.
    public var key: String

    private enum CodingKeys: String, CodingKey { case id, name, address, apiPath, threshold, isEnabled }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encode(address, forKey: .address)
        try container.encode(apiPath, forKey: .apiPath)
        try container.encode(threshold, forKey: .threshold)
        try container.encode(isEnabled, forKey: .isEnabled)
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let uuid = try? container.decode(UUID.self, forKey: .id) {
            id = uuid
        } else {
            guard let legacy = try container.decodeIfPresent(String.self, forKey: .id),
                  let uuid = UUID(legacyHex: legacy) else { throw DecodingError.dataCorruptedError(
                      forKey: .id, in: container, debugDescription: "id") }
            id = uuid
        }
        name = try container.decode(String.self, forKey: .name)
        address = try container.decode(String.self, forKey: .address)
        apiPath = try container.decode(String.self, forKey: .apiPath)
        threshold = (try? container.decode(Decimal.self, forKey: .threshold)) ?? 5
        isEnabled = (try? container.decode(Bool.self, forKey: .isEnabled)) ?? true
        key = ""
    }

    public init(id: UUID = UUID(), name: String, address: String, apiPath: String, threshold: Decimal,
         isEnabled: Bool = true, key: String) {
        self.id = id
        self.name = name
        self.address = address
        self.apiPath = apiPath
        self.threshold = threshold
        self.isEnabled = isEnabled
        self.key = key
    }
}

public struct StoredSettings: Codable, Equatable {
    public var version = 4
    public var accounts: [StoredAccount] = []
    public var intervalSeconds = 300
    public var showsUsage = true
    public var usagePeriod: UsagePeriod = .day
    public var menuBarAccountID: UUID?

    enum CodingKeys: String, CodingKey {
        case version, accounts, intervalSeconds, showsUsage, usagePeriod, menuBarAccountID
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(version, forKey: .version)
        try container.encode(accounts, forKey: .accounts)
        try container.encode(intervalSeconds, forKey: .intervalSeconds)
        try container.encode(showsUsage, forKey: .showsUsage)
        try container.encode(usagePeriod.storageValue, forKey: .usagePeriod)
        try container.encodeIfPresent(menuBarAccountID, forKey: .menuBarAccountID)
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = (try? container.decode(Int.self, forKey: .version)) ?? 4
        accounts = (try? container.decode([StoredAccount].self, forKey: .accounts)) ?? []
        intervalSeconds = (try? container.decode(Int.self, forKey: .intervalSeconds)) ?? 300
        showsUsage = (try? container.decode(Bool.self, forKey: .showsUsage)) ?? true
        let period = (try? container.decode(String.self, forKey: .usagePeriod)) ?? "24h"
        usagePeriod = UsagePeriod(storageValue: period) ?? .day
        menuBarAccountID = try? container.decodeIfPresent(UUID.self, forKey: .menuBarAccountID)
    }

    public init() {}

    public init(version: Int = 4, accounts: [StoredAccount] = [], intervalSeconds: Int = 300,
                showsUsage: Bool = true, usagePeriod: UsagePeriod = .day, menuBarAccountID: UUID? = nil) {
        self.version = version
        self.accounts = accounts
        self.intervalSeconds = intervalSeconds
        self.showsUsage = showsUsage
        self.usagePeriod = usagePeriod
        self.menuBarAccountID = menuBarAccountID
    }

    /// Converts drafts into stored settings; callers validate the drafts first.
    public func merge(_ draft: SettingsDraft) -> StoredSettings {
        var merged = StoredSettings(version: version, accounts: [], intervalSeconds: draft.intervalSeconds,
                                    showsUsage: draft.showsUsage, usagePeriod: draft.usagePeriod,
                                    menuBarAccountID: draft.accounts.first(where: { $0.showsInMenuBar })?.id)
        for item in draft.accounts {
            merged.accounts.append(StoredAccount(id: item.id, name: item.name.trimmingCharacters(in: .whitespaces),
                                                 address: item.address.trimmingCharacters(in: .whitespaces),
                                                 apiPath: item.apiPath.trimmingCharacters(in: .whitespaces),
                                                 threshold: item.threshold, isEnabled: item.isEnabled, key: item.key))
        }
        return merged
    }

    public func draft() -> SettingsDraft {
        SettingsDraft(accounts: accounts.map {
            AccountDraft(id: $0.id, name: $0.name, address: $0.address, apiPath: $0.apiPath, key: $0.key,
                         threshold: $0.threshold, isEnabled: $0.isEnabled,
                         showsInMenuBar: $0.id == menuBarAccountID)
        }, intervalSeconds: intervalSeconds, showsUsage: showsUsage, usagePeriod: usagePeriod)
    }
}

extension UUID {
    /// Accepts the legacy 32-character hex identifier as well as the usual dashed form.
    init?(legacyHex text: String) {
        let hex = text.replacingOccurrences(of: "-", with: "")
        guard hex.count == 32, let value = UInt64(hex.prefix(16), radix: 16),
              let lower = UInt64(hex.suffix(16), radix: 16) else { return nil }
        self = UUID(uuid: (UInt8(value >> 56), UInt8((value >> 48) & 0xFF), UInt8((value >> 40) & 0xFF),
                           UInt8((value >> 32) & 0xFF), UInt8((value >> 24) & 0xFF), UInt8((value >> 16) & 0xFF),
                           UInt8((value >> 8) & 0xFF), UInt8(value & 0xFF), UInt8(lower >> 56),
                           UInt8((lower >> 48) & 0xFF), UInt8((lower >> 40) & 0xFF), UInt8((lower >> 32) & 0xFF),
                           UInt8((lower >> 24) & 0xFF), UInt8((lower >> 16) & 0xFF), UInt8((lower >> 8) & 0xFF),
                           UInt8(lower & 0xFF)))
    }
}

/// Stores credentials in the login keychain; settings (without keys) stay in Application Support.
public final class SettingsStore: @unchecked Sendable {
    public static let service = "APIBalancePet"
    public static let bundleIdentifier = "com.iivn.apibalancepet"

    public let fileURL: URL
    private let queue = DispatchQueue(label: "com.iivn.apibalancepet.settings")

    public init(fileURL: URL = SettingsStore.defaultFileURL()) {
        self.fileURL = fileURL
    }

    /// The resolved settings path, also used as the Python release's keychain account name.
    public static func resolvedPath(_ url: URL) -> String {
        url.resolvingSymlinksInPath().path
    }

    /// Test hook: `APIBALANCEPET_SETTINGS_FILE` points the app at a different settings file.
    public static func environmentFileURL(settingsFile: String? = ProcessInfo.processInfo.environment["APIBALANCEPET_SETTINGS_FILE"]) -> URL? {
        if let settingsFile, !settingsFile.isEmpty { return URL(fileURLWithPath: settingsFile) }
        return nil
    }

    public static func defaultFileURL() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        let folder = (base ?? FileManager.default.temporaryDirectory).appendingPathComponent("APIBalancePet", isDirectory: true)
        return folder.appendingPathComponent("settings.json")
    }

    /// Numbers written by the previous release may be JSON numbers or strings ("5").
    struct LegacyDecimal: Decodable {
        var value: Decimal
        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            if let number = try? container.decode(Decimal.self) { value = number; return }
            if let text = try? container.decode(String.self),
               let parsed = Decimal(string: text.trimmingCharacters(in: .whitespaces), locale: Locale(identifier: "en_US_POSIX")) {
                value = parsed; return
            }
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "threshold")
        }
    }

    struct LegacySettings: Decodable {
        struct Account: Decodable {
            enum TopKeys: String, CodingKey { case usagePeriod = "usage_period" }
            var id: String?
            var name: String?
            var url: String?
            var apiPath: String?
            var threshold: LegacyDecimal?
            var enabled: Bool?
            var key: String?

            enum CodingKeys: String, CodingKey {
                case id, name, url, key, threshold, enabled
                case apiPath = "api_path"
            }

            init(from decoder: Decoder) throws {
                let container = try decoder.container(keyedBy: CodingKeys.self)
                id = try container.decodeIfPresent(String.self, forKey: .id)
                name = try container.decodeIfPresent(String.self, forKey: .name)
                url = try container.decodeIfPresent(String.self, forKey: .url)
                key = try container.decodeIfPresent(String.self, forKey: .key)
                threshold = try container.decodeIfPresent(LegacyDecimal.self, forKey: .threshold)
                enabled = try container.decodeIfPresent(Bool.self, forKey: .enabled)
                apiPath = try container.decodeIfPresent(String.self, forKey: .apiPath)
                // Older single-connection files kept the usage settings inside the account-like root.
                let top = try decoder.container(keyedBy: TopKeys.self)
                _ = try top.decodeIfPresent(String.self, forKey: .usagePeriod)
            }
        }

        var accounts: [Account] = []
        var interval: Int?
        var usageEnabled: Bool?
        var usagePeriod: String?
        var menuBarAccount: String?

        enum CodingKeys: String, CodingKey {
            case accounts, interval
            case usageEnabled = "usage_enabled"
            case usagePeriod = "usage_period"
            case menuBarAccount = "menubar_account"
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            accounts = try container.decodeIfPresent([Account].self, forKey: .accounts) ?? []
            interval = try container.decodeIfPresent(Int.self, forKey: .interval)
            usageEnabled = try container.decodeIfPresent(Bool.self, forKey: .usageEnabled)
            usagePeriod = try container.decodeIfPresent(String.self, forKey: .usagePeriod)
            menuBarAccount = try container.decodeIfPresent(String.self, forKey: .menuBarAccount)
        }
    }

    /// Reads the v2/v3 file written by the previous Python menu bar release (snake_case keys,
    /// hex account identifiers, plaintext keys stored in that local file).
    private func loadLegacy(_ data: Data) -> StoredSettings? {
        guard let legacy = try? JSONDecoder().decode(LegacySettings.self, from: data),
              !legacy.accounts.isEmpty else { return nil }
        var settings = StoredSettings()
        settings.intervalSeconds = legacy.interval ?? 300
        settings.showsUsage = legacy.usageEnabled ?? true
        settings.usagePeriod = UsagePeriod(storageValue: legacy.usagePeriod ?? "24h") ?? .day
        for row in legacy.accounts {
            let name = row.name?.trimmingCharacters(in: .whitespaces) ?? ""
            let address = row.url?.trimmingCharacters(in: .whitespaces) ?? ""
            guard !name.isEmpty, !address.isEmpty else { continue }
            let id = row.id.flatMap(UUID.init(legacyHex:)) ?? UUID()
            let account = StoredAccount(id: id, name: name, address: address, apiPath: row.apiPath ?? "/v1/usage",
                                        threshold: row.threshold?.value ?? 5, isEnabled: row.enabled ?? true,
                                        key: row.key ?? Keychain.read(account: row.id ?? id.uuidString) ?? "")
            settings.accounts.append(account)
        }
        if let selected = legacy.menuBarAccount.flatMap(UUID.init(legacyHex:)),
           settings.accounts.contains(where: { $0.id == selected }) {
            settings.menuBarAccountID = selected
        } else {
            settings.menuBarAccountID = settings.accounts.first(where: { $0.isEnabled })?.id
        }
        return settings
    }

    // MARK: Loading

    public func load() throws -> StoredSettings {
        guard let data = try? Data(contentsOf: fileURL) else { return StoredSettings() }
        let decoder = JSONDecoder()
        if let recognized = try? decoder.decode(StoredSettings.self, from: data),
           recognized.version >= 4 || recognized.accounts.isEmpty == false {
            return finish(recognized)
        } else {
            guard let legacy = loadLegacy(data) else {
                return StoredSettings()
            }
            for index in legacy.accounts.indices where !legacy.accounts[index].key.isEmpty {
                Keychain.write(legacy.accounts[index].key, account: legacy.accounts[index].id.uuidString)
            }
            // Keep the original file once, in case the user wants to go back to the previous release.
            let backup = fileURL.appendingPathExtension("legacy.bak")
            if !FileManager.default.fileExists(atPath: backup.path) {
                try? FileManager.default.copyItem(at: fileURL, to: backup)
            }
            try? persist(legacy)
            return finish(legacy)
        }
    }

    /// Applies defaults/limits, attaches keychain keys and migrates the old single keychain entry.
    private func finish(_ settings: StoredSettings) -> StoredSettings {
        var loaded = validate(settings)
        for index in loaded.accounts.indices {
            if loaded.accounts[index].key.isEmpty {
                loaded.accounts[index].key = Keychain.read(account: loaded.accounts[index].id.uuidString) ?? ""
            }
        }
        return migrateLegacyKey(loaded)
    }

    private func validate(_ saved: StoredSettings) -> StoredSettings {
        var result = StoredSettings()
        result.intervalSeconds = (60...86_400).contains(saved.intervalSeconds) ? saved.intervalSeconds : 300
        result.showsUsage = saved.showsUsage
        result.usagePeriod = saved.usagePeriod
        result.accounts = saved.accounts.filter { !$0.name.isEmpty && !$0.address.isEmpty }
        if let id = saved.menuBarAccountID, result.accounts.contains(where: { $0.id == id }) {
            result.menuBarAccountID = id
        } else {
            result.menuBarAccountID = result.accounts.first(where: { $0.isEnabled })?.id
        }
        return result
    }

    /// Reads the single keychain entry written by the previous Python release, when all accounts lack keys.
    private func migrateLegacyKey(_ settings: StoredSettings) -> StoredSettings {
        var result = settings
        guard !result.accounts.isEmpty, result.accounts.allSatisfy({ $0.key.isEmpty }),
              let legacyKey = readLegacyKey(), !legacyKey.isEmpty else { return result }
        for index in result.accounts.indices {
            result.accounts[index].key = legacyKey
            Keychain.write(legacyKey, account: result.accounts[index].id.uuidString)
        }
        try? persist(result)
        return result
    }

    /// The Python menu bar app stored the key under sha256(settings path); the desktop pet
    /// under the bundle identifier, both in the "APIBalancePet" keychain service.
    private func readLegacyKey() -> String? {
        var candidates: [String] = []
        if let bundle = Bundle.main.bundleIdentifier, !bundle.isEmpty { candidates.append(bundle) }
        candidates.append(SettingsStore.bundleIdentifier)
        candidates.append(SettingsStore.resolvedPath(fileURL))
        for candidate in candidates {
            if let key = Keychain.read(account: candidate) { return key }
        }
        return nil
    }

    // MARK: Saving

    /// Saves keys to the keychain, then settings without keys, then removes orphaned keys.
    public func save(_ settings: StoredSettings) throws {
        try queue.sync {
            let previous = (try? storedAccountIDs()) ?? []
            for account in settings.accounts where !account.key.isEmpty {
                try Keychain.writeOrThrow(account.key, account: account.id.uuidString)
            }
            try persist(settings)
            let kept = Set(settings.accounts.map(\.id.uuidString))
            for orphan in previous where !kept.contains(orphan) {
                Keychain.delete(account: orphan)
            }
        }
    }

    private func persist(_ settings: StoredSettings) throws {
        let folder = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(settings)
        let temporary = folder.appendingPathComponent(".settings-\(UUID().uuidString).tmp")
        FileManager.default.createFile(atPath: temporary.path, contents: data,
                                       attributes: [.posixPermissions: 0o600])
        do {
            _ = try FileManager.default.replaceItemAt(fileURL, withItemAt: temporary,
                                                      backupItemName: nil, options: .usingNewMetadataOnly)
        } catch {
            try? FileManager.default.removeItem(at: temporary)
            throw error
        }
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
    }

    private func storedAccountIDs() throws -> [String] {
        guard let data = try? Data(contentsOf: fileURL),
              let saved = try? JSONDecoder().decode(StoredSettings.self, from: data) else { return [] }
        return saved.accounts.map(\.id.uuidString)
    }
}

private extension StoredSettings {
    public func account(_ id: UUID?) -> StoredAccount? {
        accounts.first { $0.id == id }
    }
}

// MARK: - Keychain

public enum Keychain {
    private static func query(service: String = SettingsStore.service, account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    public static func read(account: String) -> String? {
        var query = query(account: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    public static func write(_ value: String, account: String) {
        try? writeOrThrow(value, account: account)
    }

    public static func writeOrThrow(_ value: String, account: String) throws {
        let data = Data(value.utf8)
        let status = SecItemUpdate(query(account: account) as CFDictionary,
                                   [kSecValueData as String: data] as CFDictionary)
        if status == errSecSuccess { return }
        var attributes = query(account: account)
        attributes[kSecValueData as String] = data
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        guard SecItemAdd(attributes as CFDictionary, nil) == errSecSuccess else {
            throw BalanceError.invalidEndpoint("无法保存到 macOS 钥匙串，请检查钥匙串是否已解锁。")
        }
    }

    public static func delete(account: String) {
        SecItemDelete(query(account: account) as CFDictionary)
    }
}
