import APIBalancePetCore
import Foundation

/// `--probe-settings <file>` prints what SettingsStore.load() returns (no keys), for diagnosis.
@MainActor
enum Probe {
    static func runIfRequested() {
        let arguments = CommandLine.arguments
        guard let index = arguments.firstIndex(of: "--probe-settings"), arguments.count > index + 1 else { return }
        let url = URL(fileURLWithPath: arguments[index + 1])
        do {
            let loaded = try SettingsStore(fileURL: url).load()
            let lines = ["accounts=\(loaded.accounts.count) period=\(loaded.usagePeriod.storageValue) interval=\(loaded.intervalSeconds) enabled=\(loaded.showsUsage)"] +
                loaded.accounts.map { "\($0.name) | \($0.address) | \($0.apiPath) | threshold=\($0.threshold) | on=\($0.isEnabled) | key=\($0.key.isEmpty ? "empty" : "set")" }
            FileHandle.standardError.write(Data((lines.joined(separator: "\n") + "\n").utf8))
        } catch {
            FileHandle.standardError.write(Data("load failed: \(error)\n".utf8))
        }
        exit(0)
    }
}
