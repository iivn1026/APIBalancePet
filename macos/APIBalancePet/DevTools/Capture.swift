import APIBalancePetCore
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
        // --height N renders the settings view at another window size (default 600).
        // --empty uses a store with no connections, like a first launch.
        let heightIndex = arguments.firstIndex(of: "--height")
        let settingsHeight = heightIndex.flatMap { index -> CGFloat? in
            arguments.count > index + 1 ? CGFloat(Double(arguments[index + 1]) ?? 600) : nil
        } ?? 600
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
            let preview = AppModel(preview: true)
            let model = arguments.contains("--empty")
                ? AppModel(settings: SettingsStore(fileURL: FileManager.default.temporaryDirectory
                    .appendingPathComponent("apibalancepet-empty-\(UUID().uuidString).json")))
                : preview
            switch name {
            case "panel":
                render(width: 360, path: path, dark: dark) { BalancePanel(model: preview, inWindow: true) }
            case "settings":
                render(width: 820, height: settingsHeight, path: path, dark: dark) { SettingsView(model: model) }
            case "menubar":
                render(width: 160, height: 26, path: path, dark: dark) { MenuBarLabel(model: preview) }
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
