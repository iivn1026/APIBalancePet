import APIBalancePetCore
import AppKit
import SwiftUI

/// The menu bar item: a template wallet glyph followed by the selected account's balance.
///
/// Like the previous release, the item shows `12.50 $` (two decimals, currency symbol last)
/// in the system monospaced-digit font. A trailing `!` marks a failed refresh while the last
/// result is still shown; `—` means no result yet.
struct MenuBarLabel: View {
    @ObservedObject var model: AppModel

    private static let wallet = MenuBarImage.wallet

    var body: some View {
        let account = model.menuBarAccount
        let state = account.map { model.state(for: $0) } ?? AccountState()
        Image(nsImage: Self.wallet)
            .renderingMode(.template)
            .accessibilityHidden(true)
        Text(text(for: account, state: state))
            .font(.system(size: 13, weight: .medium, design: .monospaced))
            .accessibilityLabel(accessibility(for: account, state: state))
    }

    private func text(for account: StoredAccount?, state: AccountState) -> String {
        guard account != nil else { return "—" }
        guard let snapshot = state.snapshot else {
            return state.error == nil ? "—" : "— !"
        }
        guard let value = snapshot.amount else { return "不限额" }
        let amount = MenuBarAmount.text(value, unit: snapshot.unit)
        return state.error == nil && !state.isStale ? amount : "\(amount) !"
    }

    private func accessibility(for account: StoredAccount?, state: AccountState) -> String {
        guard let account else { return "API 余额：未配置连接" }
        if let snapshot = state.snapshot {
            let amount = snapshot.amount.map { MenuBarAmount.text($0, unit: snapshot.unit) } ?? "不限额"
            return "\(account.name) 余额 \(amount)\(state.error == nil ? "" : "，刷新失败")"
        }
        return "\(account.name) 余额未获取"
    }
}

enum MenuBarAmount {
    private static let formatter: NumberFormatter = {
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "en_US")
        formatter.numberStyle = .decimal
        formatter.usesGroupingSeparator = true
        formatter.minimumFractionDigits = 2
        formatter.maximumFractionDigits = 2
        return formatter
    }()

    /// `24.84 USD`, keeping four decimals for small non-zero balances so they never read as 0.
    static func text(_ amount: Decimal, unit: String) -> String {
        var value = amount
        var digits = 2
        if amount != 0, abs(amount) < Decimal(string: "0.01")! {
            digits = 4
        }
        let rounded = NSDecimalNumber(decimal: value).rounding(accordingToBehavior:
            NSDecimalNumberHandler(roundingMode: .plain, scale: Int16(digits), raiseOnExactness: false,
                                   raiseOnOverflow: false, raiseOnUnderflow: false, raiseOnDivideByZero: false))
        if rounded.decimalValue == 0, amount != 0 {
            digits = 4
            value = amount
        }
        formatter.minimumFractionDigits = digits
        formatter.maximumFractionDigits = digits
        let number = formatter.string(from: NSDecimalNumber(decimal: value)) ?? "\(amount)"
        return "  \(number) \(unit)"
    }

}

/// The wallet glyph from the previous release, redrawn with AppKit as a template image:
/// a rounded body, a clasp, a dot, and a short lid line sweeping above the top-left corner.
enum MenuBarImage {
    static let wallet: NSImage = {
        // Geometries are in the 44 pt design space used by the previous release, scaled to 18 pt.
        let canvas: CGFloat = 44
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { rect in
            let scale = min(rect.width, rect.height) / canvas
            func point(_ x: CGFloat, _ y: CGFloat) -> NSPoint { NSPoint(x: x * scale, y: (canvas - y) * scale) }
            NSColor.black.setStroke()
            NSColor.black.setFill()

            let pen = 3.2 * scale
            let body = NSBezierPath(roundedRect: NSRect(x: 5 * scale, y: (canvas - 10 - 26) * scale,
                                                        width: 34 * scale, height: 26 * scale),
                                    xRadius: 6 * scale, yRadius: 6 * scale)
            body.lineWidth = pen
            body.stroke()

            let lid = NSBezierPath()
            lid.move(to: point(9, 10))
            lid.line(to: point(31, 6))
            lid.lineWidth = pen
            lid.stroke()

            let clasp = NSBezierPath(ovalIn: NSRect(x: 27 * scale, y: (canvas - 20 - 9) * scale,
                                                    width: 13 * scale, height: 9 * scale))
            clasp.lineWidth = pen
            clasp.stroke()
            NSBezierPath(ovalIn: NSRect(x: 32 * scale - 1.6 * scale, y: (canvas - 24 - 1.6 * scale),
                                        width: 3.2 * scale, height: 3.2 * scale)).fill()
            return true
        }
        image.isTemplate = true
        image.size = NSSize(width: 18, height: 18)
        return image
    }()
}
