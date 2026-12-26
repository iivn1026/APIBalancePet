import APIBalancePetCore
import Foundation

/// `--probe-settings <file>` prints what SettingsStore.load() returns (no keys), for diagnosis.
@MainActor
enum Probe {
    static func runIfRequested() {
        let arguments = CommandLine.arguments
        if let index = arguments.firstIndex(of: "--probe-fetch") {
            let file = arguments.count > index + 1 ? URL(fileURLWithPath: arguments[index + 1]) : SettingsStore.defaultFileURL()
            Task { @MainActor in
                await probeFetch(file)
                exit(0)
            }
            return
        }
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

    /// `--probe-fetch [file]` performs one real query and prints only the response shape
    /// (no keys, no raw payload) to diagnose missing model usage.
    private static func probeFetch(_ file: URL) async {
        var lines: [String] = []
        do {
            let store = SettingsStore(fileURL: file)
            let loaded = try store.load()
            lines.append("settings: accounts=\(loaded.accounts.count) showsUsage=\(loaded.showsUsage) period=\(loaded.usagePeriod.storageValue)")
            for account in loaded.accounts where account.isEnabled {
                let period: UsagePeriod? = loaded.showsUsage ? loaded.usagePeriod : nil
                let request = try BalanceService.request(for: account, period: period)
                lines.append("request: \(request.url?.host ?? "?") path=\(request.url?.path ?? "?") query=\(request.url?.query ?? "")")
                let (data, response) = try await URLSession.shared.data(for: request)
                let status = (response as? HTTPURLResponse)?.statusCode ?? -1
                lines.append("http=\(status) bytes=\(data.count) contentType=\((response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Type") ?? "?")")
                if let payload = try? JSONSerialization.jsonObject(with: data) {
                    lines.append(contentsOf: describe(payload))
                } else {
                    lines.append("payload is not JSON")
                }
                do {
                    let snapshot = try await BalanceService.fetch(account, period: period)
                    lines.append("parsed: kind=\(snapshot.kind.label) unlimited=\(snapshot.unlimited) models=\(snapshot.models.count)")
                    for model in snapshot.models { lines.append("  model=\(model.model) tokens=\(model.tokens.map(String.init) ?? "nil") cost=\(model.actualCost.map { "\($0)" } ?? "nil")") }
                } catch {
                    lines.append("parsed error: \(error)")
                }
            }
        } catch {
            lines.append("probe failed: \(error)")
        }
        FileHandle.standardError.write(Data((lines.joined(separator: "\n") + "\n").utf8))
    }

    /// Keys and value types only; values are omitted so nothing sensitive reaches the log.
    private static func describe(_ payload: Any, prefix: String = "") -> [String] {
        var lines: [String] = []
        guard let root = payload as? [String: Any] else {
            lines.append("\(prefix.isEmpty ? "payload" : prefix) is \(type(of: payload))")
            return lines
        }
        let label = prefix.isEmpty ? "" : prefix + "."
        lines.append("\(prefix.isEmpty ? "payload" : prefix) object keys=\(root.keys.sorted().joined(separator: ","))")
        for key in root.keys.sorted() {
            let value = root[key]!
            if let dict = value as? [String: Any] {
                if key == "data" && prefix.isEmpty {
                    lines.append(contentsOf: describe(dict, prefix: "data"))
                } else {
                    lines.append("\(label)\(key): object(\(dict.keys.sorted().joined(separator: ",")))")
                }
            } else if let array = value as? [Any] {
                let first = array.first as? [String: Any]
                lines.append("\(label)\(key): array count=\(array.count) firstKeys=\(first?.keys.sorted().joined(separator: ",") ?? "-")")
                for (index, row) in (array as? [[String: Any]] ?? []).enumerated() where row["model"] != nil || row["model_name"] != nil {
                    let name = (row["model"] as? String) ?? (row["model_name"] as? String) ?? "?"
                    lines.append("  [\(index)] model=\(name) total_tokens=\(typeName(row["total_tokens"])) actual_cost=\(typeName(row["actual_cost"])) keys=\(row.keys.sorted().joined(separator: ","))")
                }
            }
        }
        return lines
    }

    private static func typeName(_ value: Any?) -> String {
        guard let value else { return "missing" }
        if value is NSNull { return "null" }
        if value is NSNumber { return "number" }
        if value is String { return "string" }
        return "\(type(of: value))"
    }
}
