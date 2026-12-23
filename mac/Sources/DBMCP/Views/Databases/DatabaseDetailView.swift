import SwiftUI

struct DatabaseDetailView: View {
    enum Health: Equatable {
        case checking
        case ok(String)
        case failed(String)
    }

    @Environment(AppStore.self) private var store
    var conn: Connection
    var onEdit: () -> Void

    @State private var health: Health = .checking
    @State private var confirmRemove = false

    var body: some View {
        Page {
            hero

            VStack(alignment: .leading, spacing: 12) {
                SectionTitle("What agents can do", subtitle: "Changes apply right away, also to agents that are already connected.")
                HStack(alignment: .top, spacing: 12) {
                    ForEach(Mode.allCases) { mode in
                        ModeTile(mode: mode, selected: conn.mode == mode) {
                            Task { await store.setMode(conn, mode) }
                        }
                    }
                }
            }

            VStack(alignment: .leading, spacing: 12) {
                SectionTitle("Today")
                HStack(spacing: 12) {
                    StatTile(symbol: "magnifyingglass", color: .blue, value: today.filter { !$0.isWrite }.count, label: "Queries")
                    StatTile(symbol: "checkmark.seal.fill", color: .green, value: today.filter { $0.isWrite && ($0.status == .approved || $0.status == .ok) }.count, label: "Changes made")
                    StatTile(symbol: "hand.raised.fill", color: .orange, value: today.filter { $0.status == .rejected || $0.status == .blocked }.count, label: "Changes stopped")
                }
            }

            VStack(alignment: .leading, spacing: 12) {
                SectionTitle(title: "Recent activity") {
                    if !recent.isEmpty {
                        Button("See All") { store.selection = .activity }
                            .buttonStyle(.link)
                    }
                }
                Card(padding: 6) {
                    if recent.isEmpty {
                        HStack(spacing: 12) {
                            IconBadge(symbol: "sparkles", color: .secondary, size: 28)
                            Text("No agent has used this database yet.")
                                .foregroundStyle(.secondary)
                        }
                        .padding(12)
                    } else {
                        VStack(spacing: 0) {
                            ForEach(recent) { entry in
                                ActivityRow(entry: entry)
                            }
                        }
                    }
                }
            }

            VStack(alignment: .leading, spacing: 12) {
                SectionTitle("Connection details")
                Card {
                    Grid(alignment: .leading, horizontalSpacing: 28, verticalSpacing: 16) {
                        GridRow {
                            Detail(label: "Host", value: conn.host, mono: true)
                            Detail(label: "Port", value: String(conn.port), mono: true)
                            Detail(label: "Database", value: conn.database, mono: true)
                        }
                        GridRow {
                            Detail(label: "User", value: conn.user, mono: true)
                            Detail(label: "SSL", value: conn.ssl.label)
                            Detail(label: "Password", value: conn.hasPassword == true ? "Saved in Keychain" : "None",
                                   symbol: conn.hasPassword == true ? "key.fill" : nil)
                        }
                    }
                }
            }
        }
        .navigationTitle(conn.name)
        .navigationSubtitle(conn.engine.label)
        .task(id: conn) { await check() }
        .confirmationDialog("Remove \(conn.name)?", isPresented: $confirmRemove) {
            Button("Remove", role: .destructive) { Task { await store.delete(conn) } }
        } message: {
            Text("Agents will lose access. The saved password is deleted from your keychain.")
        }
    }

    private var hero: some View {
        Card(padding: 22, radius: 22) {
            HStack(alignment: .center, spacing: 18) {
                EngineIcon(engine: conn.engine, size: 64)
                VStack(alignment: .leading, spacing: 8) {
                    Text(conn.name)
                        .font(.system(size: 26, weight: .bold))
                    HStack(spacing: 8) {
                        healthPill
                        ModeBadge(mode: conn.mode)
                    }
                    Text("\(conn.user)@\(conn.address)/\(conn.database)")
                        .font(.system(.callout, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
                Spacer(minLength: 16)
                HStack(spacing: 8) {
                    Button {
                        Task { await check() }
                    } label: {
                        Label("Test", systemImage: "bolt.horizontal")
                    }
                    .buttonStyle(.glass)
                    .disabled(health == .checking)
                    .help("Test the connection again")

                    Button(action: onEdit) {
                        Label("Edit", systemImage: "pencil")
                    }
                    .buttonStyle(.glass)

                    Menu {
                        Button("Edit…", action: onEdit)
                        Divider()
                        Button("Remove…", role: .destructive) { confirmRemove = true }
                    } label: {
                        Image(systemName: "ellipsis")
                    }
                    .menuIndicator(.hidden)
                    .buttonStyle(.glass)
                    .help("More")
                }
                .controlSize(.large)
            }
        }
    }

    @ViewBuilder
    private var healthPill: some View {
        switch health {
        case .checking:
            HStack(spacing: 6) {
                ProgressView().controlSize(.mini)
                Text("Checking…").font(.caption.weight(.semibold))
            }
            .foregroundStyle(.secondary)
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(.quaternary.opacity(0.6), in: Capsule())
        case .ok(let msg):
            Pill(text: "Connected", symbol: "circle.fill", color: .green)
                .help(msg)
        case .failed(let msg):
            Pill(text: "Can't connect", symbol: "exclamationmark.triangle.fill", color: .red)
                .help(msg)
        }
    }

    private var recent: [LogEntry] {
        Array(store.logs(for: conn).prefix(6))
    }

    private var today: [LogEntry] {
        store.logs(for: conn).filter { Calendar.current.isDateInToday($0.date) }
    }

    private func check() async {
        withAnimation(.snappy) { health = .checking }
        let input = ConnectionInput(
            id: conn.id, name: conn.name, engine: conn.engine, host: conn.host, port: conn.port,
            database: conn.database, user: conn.user, ssl: conn.ssl, mode: conn.mode
        )
        let result: Health
        do {
            result = .ok(try await store.test(input, password: nil))
        } catch {
            result = .failed(error.localizedDescription)
        }
        withAnimation(.snappy) { health = result }
    }
}

private struct Detail: View {
    var label: String
    var value: String
    var mono = false
    var symbol: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack(spacing: 5) {
                if let symbol {
                    Image(systemName: symbol)
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
                Text(value)
                    .font(mono ? .system(.body, design: .monospaced) : .body)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct StatTile: View {
    var symbol: String
    var color: Color
    var value: Int
    var label: String

    var body: some View {
        Card(padding: 16) {
            HStack(spacing: 12) {
                IconBadge(symbol: symbol, color: color, size: 36)
                VStack(alignment: .leading, spacing: 0) {
                    Text("\(value)")
                        .font(.system(size: 26, weight: .semibold, design: .rounded))
                        .contentTransition(.numericText(value: Double(value)))
                        .animation(.snappy, value: value)
                    Text(label)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}

struct ModeTile: View {
    var mode: Mode
    var selected: Bool
    var action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Image(systemName: mode.symbol)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(selected ? .white : mode.color)
                        .frame(width: 34, height: 34)
                        .background(selected ? AnyShapeStyle(mode.color.gradient) : AnyShapeStyle(mode.color.opacity(0.14)),
                                    in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    Spacer()
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundStyle(selected ? mode.color : Color.secondary.opacity(0.4))
                        .symbolEffect(.bounce, value: selected)
                }
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(mode.label)
                            .font(.headline)
                        if mode == .ask {
                            Text("Recommended")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.blue)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(.blue.opacity(0.12), in: Capsule())
                        }
                    }
                    Text(mode.help)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .multilineTextAlignment(.leading)
                }
                Spacer(minLength: 0)
            }
            .padding(16)
            .frame(maxWidth: .infinity, minHeight: 150, alignment: .topLeading)
            .background(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(selected ? mode.color.opacity(0.08) : Color.cardBackground)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(selected ? mode.color.opacity(0.8) : Color.primary.opacity(hovering ? 0.2 : 0.08),
                                  lineWidth: selected ? 2 : 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        .buttonStyle(PressableStyle())
        .onHover { hovering = $0 }
        .animation(.snappy(duration: 0.18), value: selected)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
