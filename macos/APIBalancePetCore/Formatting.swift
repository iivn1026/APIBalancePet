import Foundation

/// Formats amounts for the menu bar and the panel.
///
/// Small non-zero balances keep four decimals so they never read as zero;
/// other amounts use grouping with at most two decimals and never round up to zero.
public enum AmountFormat {
    public static func menuBar(_ amount: Decimal, unit: String) -> String {
        "\(bare(amount, small: 2)) \(unitSymbol(unit))"
    }

    public static func panel(_ amount: Decimal, unit: String, kind: BalanceKind) -> String {
        "\(bare(amount, small: 2)) \(unitSymbol(unit))"
    }

    public static func bare(_ amount: Decimal, small minimumFractionDigits: Int = 2) -> String {
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "en_US")
        formatter.numberStyle = .decimal
        formatter.usesGroupingSeparator = true
        formatter.minimumFractionDigits = 0
        formatter.maximumFractionDigits = 4
        if amount != 0, abs(amount) < Decimal(string: "0.01")! {
            formatter.minimumFractionDigits = minimumFractionDigits
            formatter.maximumFractionDigits = 4
        } else {
            formatter.minimumFractionDigits = minimumFractionDigits
            formatter.maximumFractionDigits = 2
            if let string = formatter.string(from: amount as NSDecimalNumber), Decimal(string: string.replacingOccurrences(of: ",", with: "")) == 0, amount != 0 {
                formatter.maximumFractionDigits = 4
            }
        }
        return formatter.string(from: amount as NSDecimalNumber) ?? "\(amount)"
    }

    public static func unitSymbol(_ unit: String) -> String {
        switch unit.uppercased() {
        case "USD": "$"
        case "CNY", "RMB": "¥"
        case "EUR": "€"
        case "" : ""
        default: unit
        }
    }

    public static func tokens(_ value: Int?) -> String {
        guard let value else { return "未提供" }
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.locale = Locale(identifier: "en_US")
        return formatter.string(from: NSNumber(value: value)) ?? "\(value)"
    }

    public static func cost(_ value: Decimal?) -> String {
        guard let value else { return "未提供" }
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "en_US")
        formatter.numberStyle = .decimal
        formatter.minimumFractionDigits = 6
        formatter.maximumFractionDigits = 6
        return "\(formatter.string(from: value as NSDecimalNumber) ?? "\(value)") USD"
    }

    public static func time(_ date: Date, relativeTo now: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_Hans_CN")
        formatter.dateStyle = .none
        formatter.timeStyle = .short
        if Calendar.current.isDate(date, inSameDayAs: now) {
            return formatter.string(from: date)
        }
        formatter.dateStyle = .short
        return formatter.string(from: date)
    }

    public static func isLow(_ amount: Decimal, threshold: Decimal) -> Bool {
        amount < threshold
    }
}
