import SwiftUI

struct ContentView: View {
    @Environment(AppStore.self) private var store
    @State private var editing: EditTarget?

    var body: some View {
        @Bindable var store = store
        NavigationSplitView {
            Sidebar(selection: $store.selection, onAdd: { editing = .new }, onEdit: { editing = .edit($0) })
                .navigationSplitViewColumnWidth(min: 210, ideal: 240, max: 320)
        } detail: {
            detail
        }
        .sheet(item: $editing) { target in
            ConnectionForm(existing: target.connection) { saved in
                store.selection = .database(saved.id)
            }
            .environment(store)
        }
        .overlay(alignment: .bottom) {
            FlashOverlay(message: store.flash)
                .animation(.spring(duration: 0.3), value: store.flash)
        }
        .onReceive(NotificationCenter.default.publisher(for: .addDatabase)) { _ in
            editing = .new
        }
    }

    @ViewBuilder
    private var detail: some View {
        switch store.selection {
        case .approvals, nil:
            ApprovalsView()
        case .activity:
            ActivityView()
        case .connect:
            ConnectView()
        case .database(let id):
            if let conn = store.connection(id) {
                DatabaseDetailView(conn: conn, onEdit: { editing = .edit(conn) })
                    .id(conn.id)
            } else {
                ContentUnavailableView("Database not found", systemImage: "cylinder.split.1x2")
            }
        }
    }
}

enum EditTarget: Identifiable {
    case new
    case edit(Connection)

    var id: String {
        switch self {
        case .new: "new"
        case .edit(let c): c.id
        }
    }

    var connection: Connection? {
        if case .edit(let c) = self { return c }
        return nil
    }
}
