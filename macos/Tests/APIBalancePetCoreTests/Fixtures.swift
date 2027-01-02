@testable import APIBalancePetCore
import XCTest

enum Fixtures {
    /// The shared fixtures live at `<repo>/fixtures` so the C# tests load the very same files. They are not copied
    /// into the test bundle (SwiftPM cannot reference resources above the package directory); the path is resolved
    /// from this source file.
    /// Tests/APIBalancePetCoreTests/Fixtures.swift → repository root.
    static let directory: URL = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()   // APIBalancePetCoreTests
        .deletingLastPathComponent()   // Tests
        .deletingLastPathComponent()   // macos
        .deletingLastPathComponent()   // repository root
        .appendingPathComponent("fixtures", isDirectory: true)

    static func json(_ name: String, file: StaticString = #filePath, line: UInt = #line) throws -> [String: Any] {
        let url = directory.appendingPathComponent("\(name).json")
        let data = try Data(contentsOf: url)
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            XCTFail("fixture \(name).json is not an object", file: file, line: line)
            return [:]
        }
        return object
    }

    static func date(_ text: String) -> Date {
        ISO8601DateFormatter().date(from: text)!
    }

    static func localNoon(_ day: String, calendar: Calendar) -> Date {
        let parts = day.split(separator: "-").map { Int($0)! }
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2], hour: 12))!
    }

    static var shanghai: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        calendar.locale = Locale(identifier: "zh_CN")
        return calendar
    }
}

/// 2026-12-31 12:00 +08:00, the injected clock in the provider fixtures.
let fixtureNow = Date(timeIntervalSince1970: 1798814400)
