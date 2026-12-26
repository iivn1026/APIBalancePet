import APIBalancePetCore
import AppKit
import SwiftUI

@main
struct APIBalancePetApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var model = AppModel(settings: SettingsStore(fileURL: SettingsStore.environmentFileURL() ?? SettingsStore.defaultFileURL()),
                                              preview: CommandLine.arguments.contains("--preview"))
    @Environment(\.openWindow) private var openWindow
    /// Automation: open the panel as a regular window instead of the menu bar popover.
    private let panelWindow = CommandLine.arguments.contains("--panel-window")

    var body: some Scene {
        MenuBarExtra {
            BalancePanel(model: model, inWindow: panelWindow)
        } label: {
            MenuBarLabel(model: model)
        }
        .menuBarExtraStyle(.window)

        Window("余额", id: SettingsWindow.panelIdentifier) {
            BalancePanel(model: model, inWindow: true)
        }
        .windowResizability(.contentSize)
        .defaultPosition(.center)
        .commands { commandMenu }

        Window("连接设置", id: SettingsWindow.identifier) {
            SettingsView(model: model)
        }
        .windowResizability(.contentMinSize)
        .defaultPosition(.center)
    }

    private var commandMenu: some Commands {
        CommandGroup(after: .appInfo) {
            Button("打开余额面板…") { openWindow(id: SettingsWindow.panelIdentifier) }
            Button("设置…") { openWindow(id: SettingsWindow.identifier) }
                .keyboardShortcut(",", modifiers: .command)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // `--regular` keeps a Dock icon and menu bar for local UI inspection; the normal
        // launch is a menu bar accessory with no Dock presence.
        if !CommandLine.arguments.contains("--regular") {
            NSApp.setActivationPolicy(.accessory)
        }
        Probe.runIfRequested()
        Capture.runIfRequested()
        Automation.runIfRequested()
    }
}

/// `--smoke-test` checks that the menu bar item exists and exits with `SMOKE_RESULT=`.
/// `--open-settings` also reports whether the settings window opened.
enum Automation {
    /// Set by a panel/status label that rendered; the only cheap signal that a MenuBarExtra or scene came up.
    static var statusItemVisible = false

    static func runIfRequested() {
        let arguments = CommandLine.arguments
        guard arguments.contains("--smoke-test") else { return }
        let opensSettings = arguments.contains("--open-settings")
        if opensSettings {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
                for item in NSApp.mainMenu?.items ?? [] {
                    for entry in item.submenu?.items ?? [] where entry.title == "设置…" {
                        item.submenu?.performActionForItem(at: item.submenu?.index(of: entry) ?? 0)
                    }
                }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
            var lines: [String] = []
            let statusItems = (NSStatusBar.system.value(forKey: "_statusItems") as? NSArray)?.count ?? 0
            let visible = NSApp.windows.contains { $0.className == "NSStatusBarWindow" && $0.isVisible }
            Automation.statusItemVisible = Automation.statusItemVisible || statusItems > 0 || visible
            let ok = Automation.statusItemVisible
            lines.append("SMOKE_RESULT=\(ok ? "PASS" : "FAIL")")
            if opensSettings {
                let settings = NSApp.windows.contains { $0.title == "连接设置" }
                lines.append("SETTINGS=\(settings ? "PASS" : "FAIL")")
            }
            FileHandle.standardError.write(Data((lines.joined(separator: "\n") + "\n").utf8))
            NSApp.terminate(nil)
            exit(ok ? 0 : 1)
        }
    }
}
