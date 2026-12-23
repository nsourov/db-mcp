import SwiftUI

extension Engine {
    var color: Color {
        self == .postgres
            ? Color(red: 0.20, green: 0.40, blue: 0.62)
            : Color(red: 0.86, green: 0.52, blue: 0.05)
    }
}

extension Mode {
    var color: Color {
        switch self {
        case .read: .gray
        case .ask: .blue
        case .allow: .orange
        }
    }
}

extension LogStatus {
    var color: Color {
        switch self {
        case .ok: .green
        case .approved: .teal
        case .rejected: .orange
        case .blocked, .error: .red
        }
    }

    var symbol: String {
        switch self {
        case .ok: "checkmark.circle.fill"
        case .approved: "checkmark.seal.fill"
        case .rejected: "hand.raised.fill"
        case .blocked: "nosign"
        case .error: "exclamationmark.triangle.fill"
        }
    }
}

struct EngineIcon: View {
    var engine: Engine
    var size: CGFloat = 22

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.26, style: .continuous)
            .fill(engine.color.gradient)
            .frame(width: size, height: size)
            .overlay {
                Text(engine.short)
                    .font(.system(size: size * 0.42, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
            }
            .accessibilityLabel(engine.label)
    }
}

struct ModeBadge: View {
    var mode: Mode

    var body: some View {
        Label(mode.label, systemImage: mode.symbol)
            .font(.caption.weight(.medium))
            .foregroundStyle(mode.color)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(mode.color.opacity(0.12), in: Capsule())
    }
}

struct StatusBadge: View {
    var status: LogStatus

    var body: some View {
        Label(status.label, systemImage: status.symbol)
            .foregroundStyle(status.color)
            .labelStyle(.titleAndIcon)
    }
}

struct SQLText: View {
    var sql: String

    private static let keywords: Set<String> = [
        "select", "from", "where", "and", "or", "not", "update", "set", "delete", "insert", "into", "values",
        "returning", "join", "left", "right", "inner", "outer", "on", "group", "by", "order", "limit", "offset",
        "as", "create", "alter", "drop", "table", "index", "add", "column", "null", "is", "in", "like", "having",
        "distinct", "with", "case", "when", "then", "else", "end", "truncate", "primary", "key", "default",
        "explain", "show", "describe", "asc", "desc", "between", "exists", "union", "all", "view",
    ]

    var body: some View {
        Text(highlighted)
            .font(.system(.body, design: .monospaced))
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private var highlighted: AttributedString {
        var out = AttributedString()
        let pattern = #"'(?:[^']|'')*'|"[^"]*"|\b\d+(?:\.\d+)?\b|[A-Za-z_][A-Za-z0-9_]*|\s+|."#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return AttributedString(sql) }
        let ns = sql as NSString
        for m in regex.matches(in: sql, range: NSRange(location: 0, length: ns.length)) {
            let token = ns.substring(with: m.range)
            var part = AttributedString(token)
            if token.hasPrefix("'") {
                part.foregroundColor = .green
            } else if token.first?.isNumber == true {
                part.foregroundColor = .purple
            } else if Self.keywords.contains(token.lowercased()) {
                part.foregroundColor = .pink
                part.font = .system(.body, design: .monospaced).weight(.semibold)
            }
            out += part
        }
        return out
    }
}

struct Callout: View {
    enum Kind { case warning, danger, info, success }
    var kind: Kind
    var title: String
    var message: String?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: symbol)
                .foregroundStyle(color)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).fontWeight(.semibold)
                if let message {
                    Text(message).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(10)
        .background(color.opacity(0.1), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(color.opacity(0.25)))
    }

    private var color: Color {
        switch kind {
        case .warning: .orange
        case .danger: .red
        case .info: .blue
        case .success: .green
        }
    }

    private var symbol: String {
        switch kind {
        case .warning: "exclamationmark.triangle.fill"
        case .danger: "exclamationmark.octagon.fill"
        case .info: "info.circle.fill"
        case .success: "checkmark.circle.fill"
        }
    }
}

struct DataGrid: View {
    enum Style { case plain, deleting, adding }

    var columns: [String]
    var rows: [[Cell]]
    var after: [[Cell]?]? = nil
    var style: Style = .plain

    var body: some View {
        ScrollView(.horizontal) {
            Grid(alignment: .leading, horizontalSpacing: 0, verticalSpacing: 0) {
                GridRow {
                    ForEach(columns.indices, id: \.self) { c in
                        Text(columns[c])
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(.quaternary.opacity(0.6))
                    }
                }
                ForEach(rows.indices, id: \.self) { r in
                    Divider()
                    GridRow {
                        ForEach(columns.indices, id: \.self) { c in
                            cell(row: r, col: c)
                        }
                    }
                }
            }
            .fixedSize(horizontal: true, vertical: false)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(.separator))
    }

    @ViewBuilder
    private func cell(row r: Int, col c: Int) -> some View {
        let old = c < rows[r].count ? rows[r][c] : .null
        let newRow = after.flatMap { r < $0.count ? $0[r] : nil }
        let new = newRow.flatMap { c < $0.count ? $0[c] : nil }
        let changed = new != nil && new!.text != old.text

        Group {
            if changed, let new {
                HStack(spacing: 6) {
                    Text(old.text)
                        .strikethrough()
                        .foregroundStyle(.red)
                    Image(systemName: "arrow.right")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Text(new.text)
                        .foregroundStyle(.green)
                        .fontWeight(.medium)
                }
            } else {
                Text(old.text)
                    .foregroundStyle(old.isNull ? .tertiary : .primary)
                    .strikethrough(style == .deleting, color: .red.opacity(0.6))
            }
        }
        .font(.system(.callout, design: .monospaced))
        .lineLimit(1)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(background(changed: changed))
    }

    private func background(changed: Bool) -> Color {
        if changed { return .yellow.opacity(0.12) }
        switch style {
        case .plain: return .clear
        case .deleting: return .red.opacity(0.06)
        case .adding: return .green.opacity(0.07)
        }
    }
}

struct FlashOverlay: View {
    var message: String?

    var body: some View {
        if let message {
            Text(message)
                .font(.callout.weight(.medium))
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .glassEffect(.regular, in: .capsule)
                .padding(.bottom, 22)
                .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }
}

struct RelativeTime: View {
    var date: Date

    var body: some View {
        TimelineView(.everyMinute) { ctx in
            Text(label(now: ctx.date))
        }
    }

    private func label(now: Date) -> String {
        let s = max(0, now.timeIntervalSince(date))
        if s < 45 { return "just now" }
        if s < 3600 { return "\(Int(s / 60).clamped(1)) min ago" }
        if s < 86400 { return "\(Int(s / 3600)) h ago" }
        return date.formatted(date: .abbreviated, time: .shortened)
    }
}

private extension Int {
    func clamped(_ low: Int) -> Int { Swift.max(low, self) }
}
