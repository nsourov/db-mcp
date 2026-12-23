import SwiftUI

struct ActivityView: View {
    enum Filter: String, CaseIterable, Identifiable {
        case all = "All"
        case changes = "Changes"
        case stopped = "Stopped"
        case errors = "Errors"
        var id: String { rawValue }
    }

    @Environment(AppStore.self) private var store
    @State private var search = ""
    @State private var filter: Filter = .all
    @State private var agent = ""
    @State private var selected: LogEntry.ID?
    @State private var showInspector = false
    @State private var confirmClear = false

    var body: some View {
        Group {
            if store.logs.isEmpty {
                ContentUnavailableView {
                    Label("No Activity Yet", systemImage: "clock.arrow.circlepath")
                } description: {
                    Text("Every request an agent sends shows up here, newest first.")
                }
            } else if filtered.isEmpty {
                ContentUnavailableView.search(text: search)
            } else {
                table
            }
        }
        .navigationTitle("Activity")
        .navigationSubtitle("\(store.logs.count) requests")
        .searchable(text: $search, placement: .toolbar, prompt: "Search queries, databases, results")
        .toolbar {
            ToolbarItemGroup {
                Picker("Show", selection: $filter) {
                    ForEach(Filter.allCases) { f in
                        Text(f.rawValue).tag(f)
                    }
                }
                .pickerStyle(.segmented)
                .help("Filter by result")

                Picker("Agent", selection: $agent) {
                    Text("All Agents").tag("")
                    if !agents.isEmpty { Divider() }
                    ForEach(agents, id: \.self) { a in
                        Text(a).tag(a)
                    }
                }
                .help("Filter by agent")

                Button {
                    showInspector.toggle()
                } label: {
                    Label("Details", systemImage: "sidebar.trailing")
                }
                .help("Show details")

                Button(role: .destructive) {
                    confirmClear = true
                } label: {
                    Label("Clear History", systemImage: "trash")
                }
                .help("Clear history")
                .disabled(store.logs.isEmpty)
            }
        }
        .inspector(isPresented: $showInspector) {
            ActivityInspector(entry: store.logs.first { $0.id == selected })
                .inspectorColumnWidth(min: 260, ideal: 320, max: 420)
        }
        .confirmationDialog("Clear all activity?", isPresented: $confirmClear) {
            Button("Clear History", role: .destructive) { Task { await store.clearLogs() } }
        } message: {
            Text("This removes the history from this Mac. It does not touch your databases.")
        }
    }

    private var table: some View {
        let items = filtered
        return Page {
            HStack(spacing: 12) {
                StatTile(symbol: "magnifyingglass", color: .blue, value: items.filter { !$0.isWrite }.count, label: "Reads")
                StatTile(symbol: "pencil.and.list.clipboard", color: .purple, value: items.filter(\.isWrite).count, label: "Change requests")
                StatTile(symbol: "hand.raised.fill", color: .orange, value: items.filter { $0.status == .rejected || $0.status == .blocked }.count, label: "Stopped")
                StatTile(symbol: "exclamationmark.triangle.fill", color: .red, value: items.filter { $0.status == .error }.count, label: "Errors")
            }

            ForEach(groups(items), id: \.title) { group in
                VStack(alignment: .leading, spacing: 10) {
                    Text(group.title)
                        .font(.headline)
                        .foregroundStyle(.secondary)
                    Card(padding: 6) {
                        LazyVStack(spacing: 0) {
                            ForEach(group.entries) { e in
                                Button {
                                    selected = e.id
                                    withAnimation(.snappy) { showInspector = true }
                                } label: {
                                    ActivityRow(entry: e, showDatabase: true)
                                        .background(
                                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                                .fill(selected == e.id && showInspector ? Color.accentColor.opacity(0.12) : .clear)
                                        )
                                }
                                .buttonStyle(.plain)
                                .contextMenu {
                                    Button("Copy Query") { store.copy(e.sql) }
                                    Button("Show Details") {
                                        selected = e.id
                                        showInspector = true
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private func groups(_ items: [LogEntry]) -> [(title: String, entries: [LogEntry])] {
        let cal = Calendar.current
        var out: [(title: String, entries: [LogEntry])] = []
        for e in items {
            let title = cal.isDateInToday(e.date) ? "Today"
                : cal.isDateInYesterday(e.date) ? "Yesterday"
                : e.date.formatted(date: .complete, time: .omitted)
            if out.last?.title == title {
                out[out.count - 1].entries.append(e)
            } else {
                out.append((title, [e]))
            }
        }
        return out
    }

    private var agents: [String] {
        Array(Set(store.logs.map(\.agent))).sorted()
    }

    private var filtered: [LogEntry] {
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        return store.logs.filter { e in
            switch filter {
            case .all: break
            case .changes: if !e.isWrite { return false }
            case .stopped: if e.status != .rejected && e.status != .blocked { return false }
            case .errors: if e.status != .error { return false }
            }
            if !agent.isEmpty && e.agent != agent { return false }
            if q.isEmpty { return true }
            return e.sql.lowercased().contains(q) || e.connection.lowercased().contains(q)
                || e.result.lowercased().contains(q) || e.agent.lowercased().contains(q)
        }
    }
}

struct ActivityInspector: View {
    @Environment(AppStore.self) private var store
    var entry: LogEntry?

    var body: some View {
        if let e = entry {
            Form {
                Section {
                    StatusBadge(status: e.status)
                        .font(.headline)
                    Text(e.result)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
                Section("Query") {
                    SQLText(sql: e.sql)
                    Button("Copy Query") { store.copy(e.sql) }
                }
                Section {
                    LabeledContent("Agent", value: e.agent)
                    LabeledContent("Database", value: e.connection)
                    LabeledContent("Tool") {
                        Text(e.tool).font(.system(.body, design: .monospaced))
                    }
                    LabeledContent("Time", value: e.date.formatted(date: .abbreviated, time: .standard))
                }
            }
            .formStyle(.grouped)
        } else {
            ContentUnavailableView("No Request Selected", systemImage: "cursorarrow.click", description: Text("Pick a row to see the full query and result."))
        }
    }
}
