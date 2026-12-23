import AppKit
import SwiftUI

extension Color {
    static let pageBackground = Color(nsColor: .windowBackgroundColor)
    static let cardBackground = Color(nsColor: .controlBackgroundColor)
}

@MainActor
private var logoCache: [String: NSImage] = [:]

struct BrandLogo: View {
    var name: String

    var body: some View {
        if let image = Self.image(name) {
            Image(nsImage: image)
                .renderingMode(.template)
                .resizable()
                .interpolation(.high)
                .scaledToFit()
        } else {
            Image(systemName: "puzzlepiece.extension.fill")
                .resizable()
                .scaledToFit()
        }
    }

    @MainActor
    static func image(_ name: String) -> NSImage? {
        if let cached = logoCache[name] { return cached }
        guard let url = Bundle.main.url(forResource: name, withExtension: "png", subdirectory: "logos"),
              let image = NSImage(contentsOf: url) else { return nil }
        image.isTemplate = true
        logoCache[name] = image
        return image
    }
}

struct Page<Content: View>: View {
    var maxWidth: CGFloat = 960
    @ViewBuilder var content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                content
            }
            .padding(.horizontal, 32)
            .padding(.top, 20)
            .padding(.bottom, 40)
            .frame(maxWidth: maxWidth)
            .frame(maxWidth: .infinity)
        }
        .scrollEdgeEffectStyle(.soft, for: .top)
        .background(Color.pageBackground)
    }
}

struct Card<Content: View>: View {
    var padding: CGFloat = 18
    var radius: CGFloat = 18
    @ViewBuilder var content: Content

    var body: some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.cardBackground, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(Color.primary.opacity(0.08)))
    }
}

struct SectionTitle<Trailing: View>: View {
    var title: String
    var subtitle: String?
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(alignment: .lastTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.title3.weight(.semibold))
                if let subtitle {
                    Text(subtitle)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            trailing
        }
    }
}

extension SectionTitle where Trailing == EmptyView {
    init(_ title: String, subtitle: String? = nil) {
        self.title = title
        self.subtitle = subtitle
        self.trailing = EmptyView()
    }
}

struct IconBadge: View {
    var symbol: String
    var color: Color
    var size: CGFloat = 30

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.46, weight: .semibold))
            .foregroundStyle(color)
            .frame(width: size, height: size)
            .background(color.opacity(0.14), in: RoundedRectangle(cornerRadius: size * 0.3, style: .continuous))
    }
}

struct Pill: View {
    var text: String
    var symbol: String?
    var color: Color

    var body: some View {
        HStack(spacing: 5) {
            if let symbol {
                Image(systemName: symbol).font(.caption2.weight(.bold))
            }
            Text(text).font(.caption.weight(.semibold))
        }
        .foregroundStyle(color)
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(color.opacity(0.13), in: Capsule())
    }
}

struct Hoverable: ViewModifier {
    var radius: CGFloat = 10
    @State private var hovering = false

    func body(content: Content) -> some View {
        content
            .background(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(Color.primary.opacity(hovering ? 0.05 : 0))
            )
            .contentShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
            .onHover { hovering = $0 }
    }
}

extension View {
    func hoverable(radius: CGFloat = 10) -> some View {
        modifier(Hoverable(radius: radius))
    }
}

struct PressableStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
            .animation(.spring(duration: 0.2), value: configuration.isPressed)
    }
}

struct ActivityRow: View {
    var entry: LogEntry
    var showDatabase = false

    var body: some View {
        HStack(spacing: 12) {
            IconBadge(symbol: entry.status.symbol, color: entry.status.color, size: 28)
            VStack(alignment: .leading, spacing: 3) {
                Text(entry.sql)
                    .font(.system(.callout, design: .monospaced))
                    .lineLimit(1)
                    .truncationMode(.tail)
                HStack(spacing: 5) {
                    if let logo = agentLogo {
                        BrandLogo(name: logo)
                            .frame(width: 11, height: 11)
                    }
                    Text(subtitle)
                        .lineLimit(1)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Spacer(minLength: 12)
            RelativeTime(date: entry.date)
                .font(.caption)
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .hoverable()
        .help(entry.sql)
    }

    private var agentLogo: String? {
        let a = entry.agent.lowercased()
        if a.contains("grok") { return "grok" }
        if a.contains("claude") { return "claude" }
        if a.contains("cursor") { return "cursor" }
        return nil
    }

    private var subtitle: String {
        var parts = [entry.agent]
        if showDatabase { parts.append(entry.connection) }
        parts.append(entry.result)
        return parts.joined(separator: " · ")
    }
}
