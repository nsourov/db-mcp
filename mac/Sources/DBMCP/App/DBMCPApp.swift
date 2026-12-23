import AppKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        switch UserDefaults.standard.string(forKey: "appearance") {
        case "dark": NSApp.appearance = NSAppearance(named: .darkAqua)
        case "light": NSApp.appearance = NSAppearance(named: .aqua)
        default: break
        }
        if Bundle.main.bundleURL.pathExtension != "app" {
            NSApp.setActivationPolicy(.regular)
            NSApp.activate(ignoringOtherApps: true)
        }
    }
}

@main
struct DBMCPApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var store = AppStore()

    var body: some Scene {
        Window("DB MCP", id: "main") {
            ContentView()
                .environment(store)
                .frame(minWidth: 820, minHeight: 540)
                .onAppear { store.start() }
        }
        .defaultSize(width: 1080, height: 720)
        .windowToolbarStyle(.unified)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Add Database…") {
                    NotificationCenter.default.post(name: .addDatabase, object: nil)
                }
                .keyboardShortcut("n")
            }
            CommandGroup(after: .sidebar) {
                Button("Approvals") { store.selection = .approvals }
                    .keyboardShortcut("1")
                Button("Activity") { store.selection = .activity }
                    .keyboardShortcut("2")
                Button("Connect Agent") { store.selection = .connect }
                    .keyboardShortcut("3")
                Divider()
            }
        }

        MenuBarExtra {
            MenuBarContent()
                .environment(store)
        } label: {
            MenuBarLabel(count: store.pending.count)
                .onAppear { store.start() }
        }
    }
}

extension Notification.Name {
    static let addDatabase = Notification.Name("DBMCPAddDatabase")
}
