import Foundation
import Security

/// Everything about one connection that settings.json stores. Anything else found in the file's account objects
/// (keys written by newer versions or other tools) is kept verbatim in `extras` and written back unchanged.
public struct StoredAccount: Identifiable, Equatable, BalanceTarget, Codable {
    public var id: UUID
    public var name: String
    public var address: String
    public var apiPath: String
    public var threshold: Decimal
    public var isEnabled: Bool
    /// Daily/monthly budgets of this account in its own currency unit, with notification receipts.
    public var budget: BudgetSettings = BudgetSettings()
    /// Held in the keychain; never written to settings.json.
    public var key: String
    /// Unknown keys seen in settings.json for this account, kept as raw JSON values.
    public var extras: [String: JSONValue] = [:]

    private enum CodingKeys: String, CodingKey { case id, name, address, apiPath, threshold, isEnabled, budget }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encode(address, forKey: .address)
        try container.encode(apiPath, forKey: .apiPath)
        try container.encode(threshold, forKey: .threshold)
        try container.encode(isEnabled, forKey: .isEnabled)
        try container.encodeIfPresent(budget, forKey: .budget)
        if !extras.isEmpty {
            var dynamic = encoder.container(keyedBy: DynamicCodingKey.self)
            for (key, value) in extras {
                // Never let an unknown key shadow a known field, and never write a key.
                let known = ["id", "name", "address", "apiPath", "threshold", "isEnabled", "budget", "key", "protectedKey", "api_key", "apiKey"]
                if known.contains(key) { continue }
                try dynamic.encode(value, forKey: DynamicCodingKey(key))
            }
        }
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
        budget = (try? container.decode(BudgetSettings.self, forKey: .budget)) ?? BudgetSettings()
        key = ""
        let dynamic = try decoder.container(keyedBy: DynamicCodingKey.self)
        let known: Set<String> = ["id", "name", "address", "apiPath", "threshold", "isEnabled", "budget"]
        extras = [:]
        for codingKey in dynamic.allKeys where !known.contains(codingKey.stringValue) {
            if let value = try? dynamic.decode(JSONValue.self, forKey: codingKey) { extras[codingKey.stringValue] = value }
        }
    }

    /// True when this connection queries DeepSeek's own /user/balance endpoint (it reports balance only, no per-model usage).
    public var isDeepSeek: Bool { DeepSeek.isBalanceRequest(address: address, apiPath: apiPath) }

    /// Provider adapter serving this address + API path.
    public var provider: ProviderID { Providers.id(address: address, apiPath: apiPath) }

    /// Source identity: provider + host + effective path. Histories and notifications are keyed by it, so editing the
    /// display name keeps the history while changing the address, API path or provider starts a separate record.
    public var source: String { Providers.sourceID(provider: provider, address: address, apiPath: apiPath) }

    /// Account identifier used to tag snapshots.
    public var accountID: String? { id.uuidString }

    /// The ledger identity of this account's readings: account + source.
    public var ledgerIdentity: LedgerIdentity {
        LedgerIdentity(accountID: id.uuidString, source: source)
    }

    public init(id: UUID = UUID(), name: String, address: String, apiPath: String, threshold: Decimal,
                isEnabled: Bool = true, key: String, budget: BudgetSettings = BudgetSettings()) {
        self.id = id
        self.name = name
        self.address = address
        self.apiPath = apiPath
        self.threshold = threshold
        self.isEnabled = isEnabled
        self.key = key
        self.budget = budget
    }
}

/// An arbitrary JSON value kept for keys this version does not interpret.
public enum JSONValue: Codable, Equatable, Sendable {
    case string(String), number(Decimal), bool(Bool), null
    case array([JSONValue]), object([String: JSONValue])

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() { self = .null }
        else if let value = try? container.decode([JSONValue].self) { self = .array(value) }
        else if let value = try? container.decode([String: JSONValue].self) { self = .object(value) }
        else if let value = try? container.decode(String.self) { self = .string(value) }
        else if let value = try? container.decode(Bool.self) { self = .bool(value) }
        else if let value = try? container.decode(Decimal.self) { self = .number(value) }
        else { throw DecodingError.dataCorruptedError(in: container, debugDescription: "unsupported JSON value") }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .string(let value): try container.encode(value)
        case .number(let value): try container.encode(value)
        case .bool(let value): try container.encode(value)
        case .null: try container.encodeNil()
        case .array(let value): try container.encode(value)
        case .object(let value): try container.encode(value)
        }
    }
}

struct DynamicCodingKey: CodingKey {
    var stringValue: String
    var intValue: Int? { nil }
    init(_ string: String) { stringValue = string }
    init?(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { return nil }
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
            // Receipts of notifications that were already delivered belong to the stored account, not to the draft.
            let previous = accounts.first { $0.id == item.id }
            var budget = item.budget.clearedReceipts
            budget.alertReceipts = previous?.budget.alertReceipts ?? []
            var account = StoredAccount(id: item.id, name: item.name.trimmingCharacters(in: .whitespaces),
                                        address: item.address.trimmingCharacters(in: .whitespaces),
                                        apiPath: item.apiPath.trimmingCharacters(in: .whitespaces),
                                        threshold: item.threshold, isEnabled: item.isEnabled, key: item.key,
                                        budget: budget)
            account.extras = previous?.extras ?? [:]
            merged.accounts.append(account)
        }
        return merged
    }

    public func draft() -> SettingsDraft {
        SettingsDraft(accounts: accounts.map {
            AccountDraft(id: $0.id, name: $0.name, address: $0.address, apiPath: $0.apiPath, key: $0.key,
                         threshold: $0.threshold, isEnabled: $0.isEnabled,
                         showsInMenuBar: $0.id == menuBarAccountID, budget: $0.budget.clearedReceipts)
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
        try queue.sync { try loadUnqueued() }
    }

    /// Called while holding the settings queue.
    private func loadUnqueued() throws -> StoredSettings {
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
        let path = SettingsStore.resolvedPath(fileURL)
        candidates.append(path)
        // The Python app hashed its settings path to make the account name.
        candidates.append(SHA256Digest.hex(path))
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

    /// Stores delivered alert receipts for the account in settings.json (the current file on disk is kept, only the
    /// receipts of that account change; other accounts and unknown fields are untouched). A failed write leaves the
    /// file as it was and returns false.
    @discardableResult
    public func saveReceipts(_ receipts: [AlertReceipt], account id: UUID) -> Bool {
        queue.sync {
            guard let data = try? Data(contentsOf: fileURL),
                  var settings = try? JSONDecoder().decode(StoredSettings.self, from: data),
                  let index = settings.accounts.firstIndex(where: { $0.id == id }) else { return false }
            let missing = receipts.filter { !settings.accounts[index].budget.alertReceipts.contains($0) }
            guard !missing.isEmpty else { return true }
            settings.accounts[index].budget.alertReceipts.append(contentsOf: missing)
            do {
                // Only the receipts are added to the file; the account's other stored values (including unknown
                // fields) are those already on disk, unchanged.
                try persist(settings)
                return true
            } catch {
                return false
            }
        }
    }

    private func encodedSettings(_ settings: StoredSettings) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(settings)
    }

    /// Writes data atomically, keeping the previous file intact when anything fails.
    private func writeAtomically(_ data: Data) throws {
        let folder = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let temporary = folder.appendingPathComponent(".settings-\(UUID().uuidString).tmp")
        guard FileManager.default.createFile(atPath: temporary.path, contents: data,
                                             attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        do {
            if FileManager.default.fileExists(atPath: fileURL.path) {
                _ = try FileManager.default.replaceItemAt(fileURL, withItemAt: temporary, backupItemName: nil, options: .usingNewMetadataOnly)
            } else {
                // First write: there is nothing to replace, so move the finished file into place in one step.
                try FileManager.default.moveItem(at: temporary, to: fileURL)
            }
        } catch {
            try? FileManager.default.removeItem(at: temporary)
            throw error
        }
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
    }

    /// Encodes and atomically replaces settings.json; top-level keys this version does not know about (inside
    /// accounts they travel in `StoredAccount.extras`) are carried over from the existing file.
    private func persist(_ settings: StoredSettings) throws {
        let merged = UnknownFields.merge(encoded: try encodedSettings(settings), existing: fileURL)
        try writeAtomically(merged)
    }

    private func storedAccountIDs() throws -> [String] {
        guard let data = try? Data(contentsOf: fileURL),
              let saved = try? JSONDecoder().decode(StoredSettings.self, from: data) else { return [] }
        return saved.accounts.map(\.id.uuidString)
    }
}

/// Keeps keys this version does not know about (written by newer versions or other tools) when rewriting a JSON file.
enum UnknownFields {
    static func merge(encoded: Data, existing url: URL) -> Data {
        guard let newObject = try? JSONSerialization.jsonObject(with: encoded) as? [String: Any] else { return encoded }
        guard let oldData = try? Data(contentsOf: url),
              let oldObject = try? JSONSerialization.jsonObject(with: oldData) as? [String: Any] else { return encoded }
        let reserved = ["menuBarAccountID", "key", "protectedKey", "api_key", "apiKey"]
        let unknowns = oldObject.filter { newObject[$0.key] == nil && !reserved.contains($0.key) }
        if unknowns.isEmpty { return encoded }
        var merged = newObject
        for (key, value) in unknowns { merged[key] = value }
        return (try? JSONSerialization.data(withJSONObject: merged, options: [.prettyPrinted, .sortedKeys])) ?? encoded
    }
}

// MARK: - Keychain

public enum SHA256Digest {
    private static let constants: [UInt32] = [
        0x428A2F98, 0x71374491, 0xB5C0FBCF, 0xE9B5DBA5, 0x3956C25B, 0x59F111F1, 0x923F82A4, 0xAB1C5ED5,
        0xD807AA98, 0x12835B01, 0x243185BE, 0x550C7DC3, 0x72BE5D74, 0x80DEB1FE, 0x9BDC06A7, 0xC19BF174,
        0xE49B69C1, 0xEFBE4786, 0x0FC19DC6, 0x240CA1CC, 0x2DE92C6F, 0x4A7484AA, 0x5CB0A9DC, 0x76F988DA,
        0x983E5152, 0xA831C66D, 0xB00327C8, 0xBF597FC7, 0xC6E00BF3, 0xD5A79147, 0x06CA6351, 0x14292967,
        0x27B70A85, 0x2E1B2138, 0x4D2C6DFC, 0x53380D13, 0x650A7354, 0x766A0ABB, 0x81C2C92E, 0x92722C85,
        0xA2BFE8A1, 0xA81A664B, 0xC24B8B70, 0xC76C51A3, 0xD192E819, 0xD6990624, 0xF40E3585, 0x106AA070,
        0x19A4C116, 0x1E376C08, 0x2748774C, 0x34B0BCB5, 0x391C0CB3, 0x4ED8AA4A, 0x5B9CCA4F, 0x682E6FF3,
        0x748F82EE, 0x78A5636F, 0x84C87814, 0x8CC70208, 0x90BEFFFA, 0xA4506CEB, 0xBEF9A3F7, 0xC67178F2,
    ]

    /// UTF-8 form of the text.
    public static func hex(_ text: String) -> String { hex(Data(text.utf8)) }

    public static func hex(_ data: Data) -> String {
        var message = [UInt8](data)
        let bitLength = UInt64(message.count) * 8
        message.append(0x80)
        while message.count % 64 != 56 { message.append(0) }
        for shift in stride(from: 56, through: 0, by: -8) { message.append(UInt8(truncatingIfNeeded: bitLength >> UInt64(shift))) }

        var hash: [UInt32] = [0x6A09E667, 0xBB67AE85, 0x3C6EF372, 0xA54FF53A,
                              0x510E527F, 0x9B05688C, 0x1F83D9AB, 0x5BE0CD19]
        var schedule = [UInt32](repeating: 0, count: 64)
        for chunk in stride(from: 0, to: message.count, by: 64) {
            for index in 0..<16 {
                let base = chunk + index * 4
                schedule[index] = UInt32(message[base]) &<< 24 | UInt32(message[base + 1]) &<< 16
                    | UInt32(message[base + 2]) &<< 8 | UInt32(message[base + 3])
            }
            for index in 16..<64 {
                let a = schedule[index - 15], b = schedule[index - 2]
                let s0 = rotate(a, 7) ^ rotate(a, 18) ^ (a >> 3)
                let s1 = rotate(b, 17) ^ rotate(b, 19) ^ (b >> 10)
                schedule[index] = schedule[index - 16] &+ s0 &+ schedule[index - 7] &+ s1
            }
            var a = hash[0], b = hash[1], c = hash[2], d = hash[3]
            var e = hash[4], f = hash[5], g = hash[6], h = hash[7]
            for index in 0..<64 {
                let s1 = rotate(e, 6) ^ rotate(e, 11) ^ rotate(e, 25)
                let choice = (e & f) ^ (~e & g)
                let temp1 = h &+ s1 &+ choice &+ constants[index] &+ schedule[index]
                let s0 = rotate(a, 2) ^ rotate(a, 13) ^ rotate(a, 22)
                let majority = (a & b) ^ (a & c) ^ (b & c)
                let temp2 = s0 &+ majority
                h = g; g = f; f = e; e = d &+ temp1
                d = c; c = b; b = a; a = temp1 &+ temp2
            }
            hash[0] = hash[0] &+ a; hash[1] = hash[1] &+ b; hash[2] = hash[2] &+ c; hash[3] = hash[3] &+ d
            hash[4] = hash[4] &+ e; hash[5] = hash[5] &+ f; hash[6] = hash[6] &+ g; hash[7] = hash[7] &+ h
        }
        return hash.map { String(format: "%08x", $0) }.joined()
    }

    private static func rotate(_ value: UInt32, _ count: UInt32) -> UInt32 {
        (value >> count) | (value << (32 - count))
    }
}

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
        if let access = signedAppAccess() {
            attributes[kSecAttrAccess as String] = access
        }
        guard SecItemAdd(attributes as CFDictionary, nil) == errSecSuccess else {
            throw BalanceError.invalidEndpoint("无法保存到 macOS 钥匙串，请检查钥匙串是否已解锁。")
        }
    }

    /// Lets the signed build at the app's install path read the item without a prompt. The
    /// trust is pinned by the signing certificate, so rebuilding the app keeps working; only
    /// running it from another path (for example `dist/`) asks once more.
    private static func signedAppAccess() -> SecAccess? {
        let path = Bundle.main.bundlePath
        guard path.hasSuffix(".app") else { return nil }
        var item: CFTypeRef?
        let query: [String: Any] = [kSecClass as String: kSecClassCertificate,
                                    kSecMatchLimit as String: kSecMatchLimitOne,
                                    kSecMatchSubjectStartsWith as String: "APIBalancePet Local Signing",
                                    kSecReturnRef as String: true]
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let certificate = item, CFGetTypeID(certificate) == SecCertificateGetTypeID() else { return nil }
        var identity: SecIdentity?
        guard SecIdentityCreateWithCertificate(nil, unsafeDowncast(certificate, to: SecCertificate.self), &identity) == errSecSuccess,
              identity != nil else { return nil }
        var app: SecTrustedApplication?
        guard SecTrustedApplicationCreateFromPath(path, &app) == errSecSuccess, let app else { return nil }
        var access: SecAccess?
        guard SecAccessCreate("APIBalancePet API key" as CFString,
                              [app, identity] as CFArray, &access) == errSecSuccess else { return nil }
        return access
    }

    public static func delete(account: String) {
        SecItemDelete(query(account: account) as CFDictionary)
    }
}
