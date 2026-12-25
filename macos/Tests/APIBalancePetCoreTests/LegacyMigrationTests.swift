@testable import APIBalancePetCore
import XCTest

final class LegacyMigrationTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    func testReadsPythonFileWithHexIdentifiers() throws {
        let file = folder.appendingPathComponent("settings.json")
        try Data("""
        {
          "version": 3,
          "accounts": [
            {"id": "4d5f4dcf65934e96bf5f0aa232465009", "name": "GPT", "url": "https://gpt.example.com",
             "api_path": "/v1/usage", "threshold": 2, "enabled": true, "key": "sk-gpt"},
            {"id": "aa11bb22cc33dd44ee55ff6677889900", "name": "Claude", "url": "https://claude.example.com",
             "api_path": "/v1/usage", "threshold": 5, "enabled": false, "key": "sk-claude"}
          ],
          "interval": 600,
          "menubar_account": "4d5f4dcf65934e96bf5f0aa232465009",
          "usage_enabled": true,
          "usage_period": "7d"
        }
        """.utf8).write(to: file)

        let store = SettingsStore(fileURL: file)
        let loaded = try store.load()

        XCTAssertEqual(loaded.accounts.map(\.name), ["GPT", "Claude"])
        XCTAssertEqual(loaded.accounts.map(\.key), ["sk-gpt", "sk-claude"])
        XCTAssertEqual(loaded.accounts[0].id.uuidString, "4D5F4DCF-6593-4E96-BF5F-0AA232465009")
        XCTAssertEqual(loaded.intervalSeconds, 600)
        XCTAssertEqual(loaded.usagePeriod, .week)
        XCTAssertFalse(loaded.accounts[1].isEnabled)
        XCTAssertEqual(loaded.menuBarAccountID, loaded.accounts[0].id)

        // The file is rewritten in the new format without plaintext keys; keys move to the keychain.
        let rewritten = try String(contentsOf: file, encoding: .utf8)
        XCTAssertTrue(rewritten.contains("apiPath"))
        XCTAssertFalse(rewritten.contains("sk-gpt"))
        let reloaded = try store.load()
        XCTAssertEqual(reloaded.accounts.map(\.key), ["sk-gpt", "sk-claude"])
        for account in reloaded.accounts { Keychain.delete(account: account.id.uuidString) }
    }

    func testLegacyHexParsing() {
        XCTAssertEqual(UUID(legacyHex: "4d5f4dcf65934e96bf5f0aa232465009")?.uuidString,
                       "4D5F4DCF-6593-4E96-BF5F-0AA232465009")
        XCTAssertNil(UUID(legacyHex: "not-a-uuid"))
        XCTAssertNil(UUID(legacyHex: "1234"))
    }

    func testCurrentFormatStillLoads() throws {
        let file = folder.appendingPathComponent("settings.json")
        let account = StoredAccount(name: "a", address: "https://example.com", apiPath: "/v1/usage", threshold: 3, key: "")
        var settings = StoredSettings(accounts: [account], intervalSeconds: 120)
        settings.menuBarAccountID = account.id
        let store = SettingsStore(fileURL: file)
        try store.save(settings)
        let loaded = try store.load()
        XCTAssertEqual(loaded.accounts.first?.name, "a")
        XCTAssertEqual(loaded.accounts.first?.threshold, 3)
        XCTAssertEqual(loaded.intervalSeconds, 120)
    }
}

final class SHA256Tests: XCTestCase {
    func testKnownVectors() {
        XCTAssertEqual(SHA256Digest.hex(Data()),
                       "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
        XCTAssertEqual(SHA256Digest.hex("abc"),
                       "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        XCTAssertEqual(SHA256Digest.hex("The quick brown fox jumps over the lazy dog"),
                       "d7a8fbb307d7809469ca9abcb0082e4f8d5651e46d3cdb762d02d0bf37c9e592")
    }
}
