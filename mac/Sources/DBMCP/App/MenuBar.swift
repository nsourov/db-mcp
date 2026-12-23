import AppKit
import SwiftUI

struct MenuBarLabel: View {
    var count: Int

    var body: some View {
        if let image = trayImage {
            Image(nsImage: image)
        } else {
            Image(systemName: "cylinder.split.1x2")
        }
        if count > 0 {
            Text("\(count)")
        }
    }

    private var trayImage: NSImage? {
        guard let url = Bundle.main.url(forResource: "tray", withExtension: "png"),
              let image = NSImage(contentsOf: url) else { return nil }
        image.size = NSSize(width: 18, height: 18)
        image.isTemplate = true
        return image
    }
}

struct MenuBarContent: View {
    @Environment(AppStore.self) private var store
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Text(statusText)
        if let err = store.overview.serverError {
            Text(err)
        }
        if !store.pending.isEmpty {
            Divider()
            ForEach(store.pending) { req in
                Button("\(req.agent) → \(req.connectionName)") {
                    store.selection = .approvals
                    open()
                }
            }
        }
        Divider()
        Button("Open DB MCP") { open() }
            .keyboardShortcut("o")
        Button("Connect an Agent…") {
            store.selection = .connect
            open()
        }
        Divider()
        Button("Quit DB MCP") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }

    private var statusText: String {
        switch store.pending.count {
        case 0: "No changes waiting"
        case 1: "1 change waiting for you"
        case let n: "\(n) changes waiting for you"
        }
    }

    private func open() {
        NSApp.setActivationPolicy(.regular)
        openWindow(id: "main")
        NSApp.activate(ignoringOtherApps: true)
    }
}
