import SwiftUI

struct ConnectView: View {
    enum Agent: String, CaseIterable, Identifiable {
        case grok = "Grok Build"
        case claude = "Claude Code"
        case cursor = "Cursor"
        case other = "Other"
        var id: String { rawValue }

        var logo: String {
            switch self {
            case .grok: "grok"
            case .claude: "claude"
            case .cursor: "cursor"
            case .other: "mcp"
            }
        }

        var color: Color {
            switch self {
            case .grok: Color(white: 0.08)
            case .claude: Color(red: 0.85, green: 0.47, blue: 0.34)
            case .cursor: Color(white: 0.16)
            case .other: Color(red: 0.42, green: 0.45, blue: 0.52)
            }
        }

        var steps: [String] {
            switch self {
            case .grok: ["Copy the config below.", "Paste it into your Grok Build MCP settings.", "Start a new chat. The agent now has the database tools."]
            case .claude: ["Copy the command below.", "Run it in your terminal.", "Start a new Claude Code session."]
            case .cursor: ["Copy the config below.", "Paste it into ~/.cursor/mcp.json.", "Reload Cursor."]
            case .other: ["Copy the config below.", "Add it wherever your agent keeps MCP servers. It must support MCP over HTTP.", "Restart the agent."]
            }
        }
    }

    private static let tools: [(String, String, String)] = [
        ("list_databases", "Names, types and what the agent may do", "list.bullet.rectangle"),
        ("list_tables", "Tables and views in a database", "tablecells"),
        ("describe_table", "Columns, types and primary keys", "text.magnifyingglass"),
        ("run_read_query", "One read-only query, rows come back as JSON", "magnifyingglass"),
        ("request_write", "Dry run, then waits for your approval", "checkmark.shield"),
    ]

    @Environment(AppStore.self) private var store
    @State private var agent: Agent = .grok
    @State private var reveal = false
    @State private var copied = false
    @State private var confirmRotate = false

    var body: some View {
        Page {
            VStack(alignment: .leading, spacing: 12) {
                SectionTitle("Pick your agent", subtitle: "Add DB MCP once. It keeps working while this app is open.")
                HStack(spacing: 12) {
                    ForEach(Agent.allCases) { a in
                        AgentTile(agent: a, selected: agent == a) {
                            withAnimation(.snappy) { agent = a }
                        }
                    }
                }
            }

            VStack(alignment: .leading, spacing: 12) {
                SectionTitle("Set it up")
                Card(padding: 0) {
                    VStack(alignment: .leading, spacing: 0) {
                        VStack(alignment: .leading, spacing: 12) {
                            ForEach(Array(agent.steps.enumerated()), id: \.offset) { i, step in
                                HStack(spacing: 12) {
                                    Text("\(i + 1)")
                                        .font(.callout.weight(.bold))
                                        .foregroundStyle(.white)
                                        .frame(width: 26, height: 26)
                                        .background(Color.accentColor, in: Circle())
                                    Text(step)
                                }
                            }
                        }
                        .padding(18)
                        .id(agent)
                        .transition(.opacity)

                        Divider()

                        HStack {
                            Label(agent == .claude ? "Terminal" : "mcp.json", systemImage: agent == .claude ? "terminal" : "doc.text")
                                .font(.callout.weight(.medium))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button {
                                withAnimation(.snappy) { reveal.toggle() }
                            } label: {
                                Label(reveal ? "Hide Token" : "Show Token", systemImage: reveal ? "eye.slash" : "eye")
                            }
                            .buttonStyle(.glass)
                            Button {
                                store.copy(build(store.overview.token).replacingOccurrences(of: " \\\n  ", with: " "))
                                withAnimation(.snappy) { copied = true }
                                Task {
                                    try? await Task.sleep(for: .seconds(1.8))
                                    withAnimation(.snappy) { copied = false }
                                }
                            } label: {
                                Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                                    .contentTransition(.symbolEffect(.replace))
                                    .frame(minWidth: 70)
                            }
                            .buttonStyle(.glassProminent)
                        }
                        .padding(.horizontal, 18)
                        .padding(.vertical, 12)

                        ScrollView(.horizontal) {
                            Text(build(reveal ? store.overview.token : masked))
                                .font(.system(.callout, design: .monospaced))
                                .textSelection(.enabled)
                                .fixedSize()
                                .padding(18)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.primary.opacity(0.04))
                    }
                }
            }

            HStack(alignment: .top, spacing: 12) {
                Card {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(spacing: 12) {
                            IconBadge(symbol: "key.fill", color: .orange, size: 36)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Access token").font(.headline)
                                Text("Agents need it to talk to this app. It's stored privately on this Mac.")
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        Button("Make New Token…") { confirmRotate = true }
                            .buttonStyle(.glass)
                    }
                }
                Card {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(spacing: 12) {
                            IconBadge(symbol: "lock.shield.fill", color: .green, size: 36)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Only this Mac").font(.headline)
                                Text("The server listens on 127.0.0.1, so nothing outside this Mac can reach it.")
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        Text(store.overview.url)
                            .font(.system(.callout, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                }
            }

            VStack(alignment: .leading, spacing: 12) {
                SectionTitle("Tools the agent gets")
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                    ForEach(Self.tools, id: \.0) { name, desc, symbol in
                        Card(padding: 14) {
                            HStack(spacing: 12) {
                                IconBadge(symbol: symbol, color: .blue, size: 32)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(name)
                                        .font(.system(.callout, design: .monospaced).weight(.semibold))
                                    Text(desc)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("Connect Agent")
        .confirmationDialog("Make a new token?", isPresented: $confirmRotate) {
            Button("Make New Token", role: .destructive) { Task { await store.rotateToken() } }
        } message: {
            Text("Agents with the old token will stop working until you paste the new config.")
        }
    }

    private var masked: String {
        String(store.overview.token.prefix(8)) + String(repeating: "•", count: 12)
    }

    private func build(_ token: String) -> String {
        let url = store.overview.url
        if agent == .claude {
            return "claude mcp add --transport http databases \(url) \\\n  --header \"Authorization: Bearer \(token)\" \\\n  --header \"X-DBMCP-Agent: Claude Code\""
        }
        let name = agent == .other ? "My Agent" : agent.rawValue
        return """
        {
          "mcpServers": {
            "databases": {
              "url": "\(url)",
              "headers": {
                "Authorization": "Bearer \(token)",
                "X-DBMCP-Agent": "\(name)"
              }
            }
          }
        }
        """
    }
}

private struct AgentTile: View {
    var agent: ConnectView.Agent
    var selected: Bool
    var action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 10) {
                BrandLogo(name: agent.logo)
                    .foregroundStyle(.white)
                    .frame(width: 24, height: 24)
                    .frame(width: 46, height: 46)
                    .background(agent.color, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                Text(agent.rawValue)
                    .font(.callout.weight(.semibold))
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 16)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(selected ? Color.accentColor.opacity(0.08) : Color.cardBackground)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(selected ? Color.accentColor : Color.primary.opacity(hovering ? 0.2 : 0.08),
                                  lineWidth: selected ? 2 : 1)
            )
            .overlay(alignment: .topTrailing) {
                if selected {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.title3)
                        .foregroundStyle(Color.accentColor)
                        .padding(8)
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(PressableStyle())
        .onHover { hovering = $0 }
    }
}
