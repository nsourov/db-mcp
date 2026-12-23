import SwiftUI

struct ApprovalsView: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        Group {
            if store.pending.isEmpty {
                AllClearView()
            } else {
                Page(maxWidth: 920) {
                    ForEach(Array(store.pending.enumerated()), id: \.element.id) { index, req in
                        RequestCard(req: req, isFirst: index == 0)
                            .transition(.asymmetric(insertion: .move(edge: .top).combined(with: .opacity),
                                                    removal: .scale(scale: 0.96).combined(with: .opacity)))
                    }
                }
                .animation(.smooth(duration: 0.35), value: store.pending.map(\.id))
            }
        }
        .navigationTitle("Approvals")
        .navigationSubtitle(subtitle)
    }

    private var subtitle: String {
        switch store.pending.count {
        case 0: ""
        case 1: "An agent is waiting for your answer"
        case let n: "\(n) requests waiting, oldest first"
        }
    }
}

struct AllClearView: View {
    @Environment(AppStore.self) private var store
    @State private var appeared = false

    var body: some View {
        Page(maxWidth: 820) {
            VStack(spacing: 14) {
                ZStack {
                    Circle()
                        .fill(Color.blue.opacity(0.10))
                        .frame(width: 120, height: 120)
                    Image(systemName: "checkmark.shield.fill")
                        .font(.system(size: 52, weight: .medium))
                        .foregroundStyle(.blue.gradient)
                        .symbolEffect(.bounce, value: appeared)
                }
                .glassEffect(.regular, in: .circle)
                Text(store.connections.isEmpty ? "Welcome to DB MCP" : "All clear")
                    .font(.system(size: 28, weight: .bold))
                Text(store.connections.isEmpty
                     ? "Add a database, connect your agent, and every change waits for your OK."
                     : "No agent is waiting for your answer. When one asks to change a database, it shows up here with a dry run.")
                    .font(.title3)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 520)
                if store.connections.isEmpty {
                    Button {
                        NotificationCenter.default.post(name: .addDatabase, object: nil)
                    } label: {
                        Label("Add Your First Database", systemImage: "plus")
                            .padding(.horizontal, 8)
                    }
                    .buttonStyle(.glassProminent)
                    .controlSize(.extraLarge)
                    .padding(.top, 6)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 40)

            VStack(alignment: .leading, spacing: 12) {
                SectionTitle("How it works")
                HStack(alignment: .top, spacing: 12) {
                    HowStep(number: 1, symbol: "sparkles", color: .purple, title: "Agent asks",
                            text: "Your agent sends a change through the request_write tool.")
                    HowStep(number: 2, symbol: "eye.fill", color: .blue, title: "You see the effect",
                            text: "DB MCP runs a dry run and rolls it back, so you see exactly what changes.")
                    HowStep(number: 3, symbol: "checkmark.seal.fill", color: .green, title: "You decide",
                            text: "Approve to run it for real, or reject. Nothing changes without you.")
                }
            }
        }
        .onAppear { appeared.toggle() }
    }
}

private struct HowStep: View {
    var number: Int
    var symbol: String
    var color: Color
    var title: String
    var text: String

    var body: some View {
        Card(padding: 16) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    IconBadge(symbol: symbol, color: color, size: 34)
                    Spacer()
                    Text("\(number)")
                        .font(.system(.title2, design: .rounded).weight(.bold))
                        .foregroundStyle(.quaternary)
                }
                Text(title).font(.headline)
                Text(text)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, minHeight: 120, alignment: .topLeading)
        }
    }
}

struct RequestCard: View {
    @Environment(AppStore.self) private var store
    var req: WriteRequest
    var isFirst: Bool

    @State private var busy = false
    @State private var armed = false
    @State private var error: String?

    private var d: DryRun { req.dryRun }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Text(req.agent.prefix(1).uppercased())
                    .font(.system(size: 15, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white)
                    .frame(width: 34, height: 34)
                    .background(Color.accentColor.gradient, in: Circle())
                VStack(alignment: .leading, spacing: 2) {
                    Text("**\(req.agent)** wants to change **\(req.connectionName)**")
                    HStack(spacing: 4) {
                        Text(req.engine)
                        Text("·")
                        RelativeTime(date: req.created)
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                Spacer()
                Label("Waiting", systemImage: "hourglass")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.orange)
            }

            Text(req.reason.isEmpty ? "The agent gave no reason." : req.reason)
                .font(.title3.weight(.semibold))
                .fixedSize(horizontal: false, vertical: true)

            SQLText(sql: req.sql)

            if req.hasNoWhere {
                Callout(kind: .danger, title: "No WHERE clause", message: "This changes every row in the table.")
            }

            if d.supported {
                dryRunSection
            } else {
                Callout(kind: .warning, title: "No dry run for this query", message: d.note)
            }

            if let error {
                Callout(kind: .danger, title: "Something went wrong", message: error)
            }

            Divider()

            HStack {
                Text("The agent waits until you decide.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Reject") { decide(false) }
                    .buttonStyle(.glass)
                    .controlSize(.large)
                    .disabled(busy)
                    .keyboardShortcut(isFirst ? KeyboardShortcut(.escape, modifiers: .command) : nil)
                Button {
                    decide(true)
                } label: {
                    Text("Approve and Run").padding(.horizontal, 6)
                }
                .buttonStyle(.glassProminent)
                .controlSize(.large)
                .disabled(busy || !armed)
                .keyboardShortcut(isFirst ? KeyboardShortcut(.return, modifiers: .command) : nil)
            }
        }
        .padding(22)
        .background(Color.cardBackground, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(.separator.opacity(0.6)))
        .shadow(color: .black.opacity(0.07), radius: 16, y: 6)
        .task {
            try? await Task.sleep(for: .seconds(1.5))
            armed = true
        }
    }

    @ViewBuilder
    private var dryRunSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                if let n = d.rowsAffected, d.previewKind != "other" {
                    Text("\(n)")
                        .font(.system(size: 34, weight: .bold, design: .rounded))
                        .foregroundStyle(n == 0 ? Color.secondary : impactColor)
                    Text("\(n == 1 ? "row" : "rows") will be \(verb)")
                        .font(.title3)
                } else {
                    Label("Test run worked", systemImage: "checkmark.circle.fill")
                        .font(.title3.weight(.medium))
                        .foregroundStyle(.green)
                }
                Spacer()
                Label("Dry run, then rolled back", systemImage: "arrow.uturn.backward.circle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            preview

            if d.truncated {
                Text("Showing the first 20 rows.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let note = d.note {
                Text(note)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private var preview: some View {
        if !d.columns.isEmpty {
            if d.previewKind == "update", let after = d.after {
                DataGrid(columns: d.columns, rows: d.before, after: after)
            } else {
                let rows = d.previewKind == "insert" ? (d.after ?? []).compactMap { $0 } : d.before
                if !rows.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(d.previewKind == "delete" ? "Rows that will be deleted" : d.previewKind == "insert" ? "Rows that will be added" : "Rows that will change")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                        DataGrid(
                            columns: d.columns,
                            rows: rows,
                            style: d.previewKind == "delete" ? .deleting : d.previewKind == "insert" ? .adding : .plain
                        )
                    }
                }
            }
        }
    }

    private var verb: String {
        switch d.previewKind {
        case "delete": "deleted"
        case "insert": "added"
        default: "changed"
        }
    }

    private var impactColor: Color {
        switch d.previewKind {
        case "delete": .red
        case "insert": .green
        default: .orange
        }
    }

    private func decide(_ approve: Bool) {
        busy = true
        Task {
            do {
                try await store.decide(req, approve: approve)
            } catch {
                self.error = error.localizedDescription
                busy = false
            }
        }
    }
}
