import SwiftUI

struct Sidebar: View {
    @Environment(AppStore.self) private var store
    @Binding var selection: SidebarItem?
    var onAdd: () -> Void
    var onEdit: (Connection) -> Void
    @State private var removing: Connection?

    var body: some View {
        List(selection: $selection) {
            Section {
                Label("Approvals", systemImage: "checkmark.shield")
                    .badge(store.pending.count)
                    .tag(SidebarItem.approvals)
                Label("Activity", systemImage: "clock.arrow.circlepath")
                    .tag(SidebarItem.activity)
                Label("Connect Agent", systemImage: "powerplug")
                    .tag(SidebarItem.connect)
            }

            Section("Databases") {
                ForEach(store.connections) { conn in
                    DatabaseRow(conn: conn)
                        .tag(SidebarItem.database(conn.id))
                        .contextMenu {
                            Button("Edit…") { onEdit(conn) }
                            Menu("Agents Can") {
                                ForEach(Mode.allCases) { m in
                                    Button {
                                        Task { await store.setMode(conn, m) }
                                    } label: {
                                        if conn.mode == m {
                                            Label(m.label, systemImage: "checkmark")
                                        } else {
                                            Text(m.label)
                                        }
                                    }
                                }
                            }
                            Divider()
                            Button("Remove…", role: .destructive) { removing = conn }
                        }
                }
                Button(action: onAdd) {
                    Label("Add Database", systemImage: "plus.circle")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom) {
            ServerStatusView()
        }
        .toolbar {
            ToolbarItem {
                Button(action: onAdd) {
                    Label("Add Database", systemImage: "plus")
                }
                .help("Add a database")
            }
        }
        .confirmationDialog(
            "Remove \(removing?.name ?? "")?",
            isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
            presenting: removing
        ) { conn in
            Button("Remove", role: .destructive) { Task { await store.delete(conn) } }
        } message: { _ in
            Text("Agents will lose access. The saved password is deleted from your keychain.")
        }
    }
}

struct DatabaseRow: View {
    var conn: Connection

    var body: some View {
        HStack(spacing: 9) {
            EngineIcon(engine: conn.engine, size: 24)
            VStack(alignment: .leading, spacing: 1) {
                Text(conn.name)
                    .lineLimit(1)
                Text(conn.mode.label)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(.vertical, 2)
    }
}

struct ServerStatusView: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        let error = store.startError ?? store.overview.serverError
        let color: Color = !store.ready ? .gray : error == nil ? .green : .red
        HStack(spacing: 8) {
            Circle()
                .fill(color)
                .frame(width: 8, height: 8)
                .shadow(color: color.opacity(0.6), radius: 3)
            VStack(alignment: .leading, spacing: 1) {
                Text(!store.ready ? "Starting…" : error == nil ? "Server running" : "Server stopped")
                    .font(.callout.weight(.medium))
                Text(!store.ready ? "Waiting for keychain access" : error ?? "Port \(port), this Mac only")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .glassEffect(.regular, in: .rect(cornerRadius: 16))
        .padding(10)
        .help(store.overview.url)
    }

    private var port: String {
        URL(string: store.overview.url)?.port.map(String.init) ?? "7420"
    }
}
