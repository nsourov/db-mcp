import AppKit
import Observation
import SwiftUI
import UserNotifications

enum SidebarItem: Hashable {
    case approvals
    case activity
    case connect
    case database(String)
}

@MainActor
@Observable
final class AppStore {
    var overview = Overview(connections: [], url: "", token: "", serverError: nil)
    var pending: [WriteRequest] = []
    var logs: [LogEntry] = []
    var startError: String?
    var ready = false
    var selection: SidebarItem? = .approvals
    var flash: String?

    @ObservationIgnored private var observer: NSObjectProtocol?
    @ObservationIgnored private var flashTask: Task<Void, Never>?
    @ObservationIgnored private var started = false

    var connections: [Connection] { overview.connections }

    func connection(_ id: String) -> Connection? {
        overview.connections.first { $0.id == id }
    }

    func start() {
        guard !started else { return }
        started = true
        observer = NotificationCenter.default.addObserver(forName: .coreEvent, object: nil, queue: .main) { [weak self] note in
            guard let name = note.object as? String else { return }
            MainActor.assumeIsolated { self?.handle(name) }
        }
        if canNotify {
            UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
        }
        Task {
            startError = await Task.detached { Core.start() }.value
            ready = true
            await refreshOverview()
            await refreshPending()
            await refreshLogs()
            switch UserDefaults.standard.string(forKey: "screen") {
            case "activity": selection = .activity
            case "connect": selection = .connect
            case "approvals": selection = .approvals
            case let s? where s.hasPrefix("db"):
                let i = Int(s.dropFirst(2)) ?? 0
                if connections.indices.contains(i) { selection = .database(connections[i].id) }
            default:
                if selection == .approvals, pending.isEmpty, let first = connections.first {
                    selection = .database(first.id)
                }
            }
        }
    }

    private func handle(_ event: String) {
        switch event {
        case "approvals": Task { await refreshPending() }
        case "activity": Task { await refreshLogs() }
        case "server": Task { await refreshOverview() }
        case "attention": Task { await bringForward() }
        default: break
        }
    }

    func refreshOverview() async {
        if let o: Overview = try? await Core.call("overview") {
            overview = o
        }
    }

    func refreshPending() async {
        guard let list: [WriteRequest] = try? await Core.call("list_pending") else { return }
        pending = list
        let n = list.count
        NSApp.dockTile.badgeLabel = n > 0 ? String(n) : nil
    }

    func refreshLogs() async {
        guard var list: [LogEntry] = try? await Core.call("get_logs") else { return }
        let total = list.count
        for i in list.indices {
            list[i].seq = total - i
        }
        logs = list
    }

    private func bringForward() async {
        await refreshPending()
        selection = .approvals
        if let window = NSApp.windows.first(where: { $0.identifier?.rawValue.contains("main") == true && $0.isVisible }) {
            window.orderFrontRegardless()
        }
        NSApp.requestUserAttention(.criticalRequest)
        guard canNotify, let req = pending.last else { return }
        let content = UNMutableNotificationContent()
        content.title = "\(req.agent) wants to change \(req.connectionName)"
        content.body = req.reason.isEmpty ? req.sql : req.reason
        content.sound = .default
        let note = UNNotificationRequest(identifier: req.id, content: content, trigger: nil)
        try? await UNUserNotificationCenter.current().add(note)
    }

    private var canNotify: Bool {
        Bundle.main.bundleIdentifier != nil && Bundle.main.bundleURL.pathExtension == "app"
    }

    func show(_ message: String) {
        flash = message
        flashTask?.cancel()
        flashTask = Task {
            try? await Task.sleep(for: .seconds(2.5))
            if !Task.isCancelled { flash = nil }
        }
    }

    func setMode(_ conn: Connection, _ mode: Mode) async {
        struct Args: Encodable { var id: String; var mode: Mode }
        do {
            try await Core.run("set_mode", Args(id: conn.id, mode: mode))
            await refreshOverview()
            show("\(conn.name) is now \(mode.label.lowercased()).")
        } catch {
            show(error.localizedDescription)
        }
    }

    func save(_ input: ConnectionInput, password: String?) async throws -> Connection {
        struct Args: Encodable { var input: ConnectionInput; var password: String? }
        let saved: Connection = try await Core.call("save_connection", Args(input: input, password: password))
        await refreshOverview()
        return saved
    }

    func test(_ input: ConnectionInput, password: String?) async throws -> String {
        struct Args: Encodable { var input: ConnectionInput; var password: String? }
        return try await Core.call("test_connection", Args(input: input, password: password))
    }

    func delete(_ conn: Connection) async {
        struct Args: Encodable { var id: String }
        try? await Core.run("delete_connection", Args(id: conn.id))
        if selection == .database(conn.id) { selection = .approvals }
        await refreshOverview()
        show("\(conn.name) was removed.")
    }

    func decide(_ req: WriteRequest, approve: Bool) async throws {
        struct Args: Encodable { var id: String; var approve: Bool }
        try await Core.run("decide", Args(id: req.id, approve: approve))
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [req.id])
        await refreshPending()
        show(approve ? "Approved. Running the change now." : "Rejected. Nothing was changed.")
    }

    func clearLogs() async {
        try? await Core.run("clear_logs")
        await refreshLogs()
    }

    func rotateToken() async {
        let _: String? = try? await Core.call("rotate_token")
        await refreshOverview()
        show("New token made. Update your agents.")
    }

    func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    func logs(for conn: Connection) -> [LogEntry] {
        logs.filter { $0.connection == conn.name }
    }
}
