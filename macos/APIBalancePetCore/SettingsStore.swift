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
        id = try container.decode(UUID.self, forKey: .id)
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

    public static func defaultFileURL() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        let folder = (base ?? FileManager.default.temporaryDirectory).appendingPathComponent("APIBalancePet", isDirectory: true)
        return folder.appendingPathComponent("settings.json")
    }

    // MARK: Loading

    public func load() throws -> StoredSettings {
        guard let data = try? Data(contentsOf: fileURL) else { return StoredSettings() }
        let decoder = JSONDecoder()
        guard let saved = try? decoder.decode(StoredSettings.self, from: data) else { return StoredSettings() }
        var loaded = validate(saved)
        for index in loaded.accounts.indices {
            loaded.accounts[index].key = Keychain.read(account: loaded.accounts[index].id.uuidString) ?? ""
        }
        loaded = migrateLegacyKey(loaded)
        return loaded
    }

    private func validate(_ saved: StoredSettings) -> StoredSettings {
        var result = StoredSettings()
        result.intervalSeconds = (60...86_400).contains(saved.intervalSeconds) ? saved.intervalSeconds : 300
        result.showsUsage = saved.showsUsage
        result.usagePeriod = UsagePeriod(rawValue: saved.usagePeriod.rawValue) ?? .day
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
