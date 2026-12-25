import AppKit
import SwiftUI

/// One-shot off-screen capture used by `--capture <panel|settings|menubar> <path>`.
/// Writes a PNG and exits; used to verify layout without screen-recording permission.
@MainActor
enum Capture {

    static func runIfRequested() {
        let arguments = CommandLine.arguments
        guard let index = arguments.firstIndex(of: "--capture"), arguments.count > index + 2 else { return }
        let name = arguments[index + 1]
        let path = arguments[index + 2]
        let dark = !arguments.contains("--light")
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
            let model = AppModel(preview: true)
            switch name {
            case "panel":
                render(width: 360, path: path, dark: dark) { BalancePanel(model: model, inWindow: true) }
            case "settings":
                render(width: 820, height: 600, path: path, dark: dark) { SettingsView(model: model, openSettingsTab: true) }
            case "menubar":
                render(width: 160, height: 26, path: path, dark: dark) { MenuBarLabel(model: model) }
            default:
                break
            }
            NSApp.terminate(nil)
            exit(0)
        }
    }

    private static func render<V: View>(width: CGFloat, height: CGFloat? = nil, path: String, dark: Bool,
                                        @ViewBuilder view: () -> V) {
        let hosting = NSHostingView(rootView: AnyView(view()
            .environment(\.colorScheme, dark ? .dark : .light)
            .frame(width: width)))
        hosting.frame = NSRect(x: 0, y: 0, width: width, height: height ?? 600)
        hosting.layoutSubtreeIfNeeded()
        if height == nil {
            hosting.frame.size.height = max(hosting.fittingSize.height, 80)
            hosting.layoutSubtreeIfNeeded()
        }
        guard let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else { return }
        hosting.cacheDisplay(in: hosting.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }
}
