import AppKit
import SwiftUI
import StryvCore

/// The dashboard's dark palette. Warm near-black surfaces, quiet white hairlines, and
/// Stryv's ember for the one strong action. Category colors come from `CategoryPalette`.
enum Dash {
    static let canvas = Color(hex: 0x0E0E10)
    static let sidebar = Color(hex: 0x121214)
    static let surface = Color(hex: 0x17171A)
    static let surfaceRaised = Color(hex: 0x1E1E22)
    static let field = Color.white.opacity(0.05)
    static let fieldHover = Color.white.opacity(0.08)
    static let hairline = Color.white.opacity(0.07)
    static let grid = Color.white.opacity(0.045)

    static let textPrimary = Color.white.opacity(0.93)
    static let textSecondary = Color.white.opacity(0.58)
    static let textTertiary = Color.white.opacity(0.38)

    static let accent = Theme.ember
    static let positive = Color(hex: 0x5BC88A)
    static let warning = Color(hex: 0xF2B35B)

    static let corner: CGFloat = 12
    static let nsCanvas = NSColor(srgbRed: 14 / 255, green: 14 / 255, blue: 16 / 255, alpha: 1)
}

/// An on/off switch drawn in SwiftUI, in the dashboard's colors. The system switch makes the
/// window set up GPU drawing, which briefly takes over 100 MB each time the window opens.
/// Use it for every switch in Stryv. Its label shows to the left unless `showsLabel` is false;
/// the label still names it to VoiceOver.
struct DashSwitchStyle: ToggleStyle {
    var showsLabel = true
    var tint = Dash.accent
    var track = Color.white.opacity(0.16)

    func makeBody(configuration: Configuration) -> some View {
        DashSwitch(configuration: configuration, showsLabel: showsLabel, tint: tint, track: track)
    }
}

private struct DashSwitch: View {
    let configuration: ToggleStyleConfiguration
    let showsLabel: Bool
    let tint: Color
    let track: Color
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        HStack(spacing: 8) {
            if showsLabel { configuration.label }
            Button {
                withAnimation(.easeOut(duration: 0.15)) { configuration.isOn.toggle() }
            } label: {
                Capsule()
                    .fill(configuration.isOn ? tint : track)
                    .frame(width: 26, height: 15)
                    .overlay(alignment: configuration.isOn ? .trailing : .leading) {
                        Circle()
                            .fill(Color.white)
                            .padding(2)
                    }
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .opacity(isEnabled ? 1 : 0.4)
        }
        // Reads as the system switch to VoiceOver.
        .accessibilityRepresentation {
            Toggle(isOn: configuration.$isOn) { configuration.label }
        }
    }
}

enum DashFont {
    static let caption = Font.system(size: 11)
    static let captionStrong = Font.system(size: 11, weight: .medium)
    static let body = Font.system(size: 13)
    static let bodyStrong = Font.system(size: 13, weight: .semibold)
    static let section = Font.system(size: 14, weight: .semibold)
    static let title = Font.system(size: 22, weight: .semibold)
    static func figure(_ size: CGFloat = 26) -> Font {
        .system(size: size, weight: .semibold, design: .rounded).monospacedDigit()
    }
    static let mono = Font.system(size: 11, weight: .medium).monospacedDigit()
}

// MARK: - Colors to hex strings

extension Color {
    /// "#RRGGBB" in sRGB, for saving a picked color.
    var activityHex: String {
        let ns = NSColor(self).usingColorSpace(.sRGB) ?? NSColor.gray
        let r = Int((ns.redComponent * 255).rounded())
        let g = Int((ns.greenComponent * 255).rounded())
        let b = Int((ns.blueComponent * 255).rounded())
        return String(format: "#%02X%02X%02X", max(0, min(255, r)), max(0, min(255, g)), max(0, min(255, b)))
    }
}

// MARK: - Formatting

enum DashFormat {
    /// "3h 24m", "42m", "<1m".
    static func duration(_ seconds: TimeInterval) -> String {
        guard seconds >= 60 else { return seconds > 0 ? "<1m" : "0m" }
        let minutes = Int((seconds / 60).rounded())
        let hours = minutes / 60
        let rest = minutes % 60
        if hours == 0 { return "\(rest)m" }
        return rest == 0 ? "\(hours)h" : "\(hours)h \(rest)m"
    }

    /// "42%", or "<1%" for a sliver that would otherwise read as nothing.
    static func percent(_ share: Double) -> String {
        guard share.isFinite, share > 0 else { return "0%" }
        if share < 0.005 { return "<1%" }
        return "\(Int((min(1, share) * 100).rounded()))%"
    }

    /// Spoken form for VoiceOver: "3 hours 24 minutes".
    static func spoken(_ seconds: TimeInterval) -> String {
        Format.spokenDuration(minutes: max(0, Int((seconds / 60).rounded())))
    }

    static func time(_ date: Date) -> String {
        date.formatted(date: .omitted, time: .shortened)
    }

    static func range(_ start: Date, _ end: Date) -> String {
        "\(time(start)) – \(time(end))"
    }

    /// "Today", "Yesterday", or "Monday, November 30".
    static func dayTitle(_ date: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(date) { return "Today" }
        if calendar.isDateInYesterday(date) { return "Yesterday" }
        return date.formatted(.dateTime.weekday(.wide).month(.wide).day())
    }

    static func daySubtitle(_ date: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(date) || calendar.isDateInYesterday(date) {
            return date.formatted(.dateTime.weekday(.wide).month(.wide).day().year())
        }
        return date.formatted(.dateTime.year())
    }

    static func hourLabel(_ hour: Int) -> String {
        var components = DateComponents()
        components.hour = hour % 24
        let date = Calendar.current.date(from: components) ?? Date()
        return date.formatted(.dateTime.hour())
    }
}

// MARK: - Building blocks

/// A quiet raised panel with a hairline edge.
struct DashPanel<Content: View>: View {
    var padding: CGFloat = 18
    @ViewBuilder var content: Content

    var body: some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: Dash.corner, style: .continuous)
                    .fill(Dash.surface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: Dash.corner, style: .continuous)
                    .strokeBorder(Dash.hairline)
            )
    }
}

/// A panel title with an optional trailing accessory.
struct PanelHeader<Accessory: View>: View {
    let title: String
    var systemImage: String?
    @ViewBuilder var accessory: Accessory

    var body: some View {
        HStack(spacing: 8) {
            if let systemImage {
                Image(systemName: systemImage)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Dash.textSecondary)
                    .frame(width: 22, height: 22)
                    .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Dash.field))
                    .accessibilityHidden(true)
            }
            Text(title)
                .font(DashFont.section)
                .foregroundStyle(Dash.textPrimary)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 8)
            accessory
        }
    }
}

extension PanelHeader where Accessory == EmptyView {
    init(title: String, systemImage: String? = nil) {
        self.init(title: title, systemImage: systemImage) { EmptyView() }
    }
}

struct DashHairline: View {
    var vertical = false
    var body: some View {
        Rectangle()
            .fill(Dash.hairline)
            .frame(width: vertical ? 1 : nil, height: vertical ? nil : 1)
    }
}

/// Small rounded square in a category's color.
struct CategorySwatch: View {
    let color: Color
    var size: CGFloat = 9

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.3, style: .continuous)
            .fill(color)
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

/// Bordered secondary button for the dark dashboard.
struct DashButtonStyle: ButtonStyle {
    enum Kind { case primary, secondary, quiet, destructive }
    var kind: Kind = .secondary
    var compact = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(compact ? DashFont.captionStrong : .system(size: 12.5, weight: .medium))
            .foregroundStyle(foreground)
            .padding(.horizontal, compact ? 8 : 12)
            .padding(.vertical, compact ? 4 : 7)
            .background(
                RoundedRectangle(cornerRadius: compact ? 6 : 8, style: .continuous)
                    .fill(background(pressed: configuration.isPressed))
            )
            .overlay(
                RoundedRectangle(cornerRadius: compact ? 6 : 8, style: .continuous)
                    .strokeBorder(kind == .secondary ? Dash.hairline : .clear)
            )
            .opacity(isEnabled ? 1 : 0.45)
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private var foreground: Color {
        switch kind {
        case .primary: .white
        case .secondary, .quiet: Dash.textPrimary
        case .destructive: Color(hex: 0xFF7A6B)
        }
    }

    private func background(pressed: Bool) -> Color {
        switch kind {
        case .primary: pressed ? Theme.emberDeep : Theme.ember
        case .secondary: pressed ? Dash.fieldHover : Dash.field
        case .quiet: pressed ? Dash.field : .clear
        case .destructive: pressed ? Color(hex: 0xFF7A6B).opacity(0.18) : Color(hex: 0xFF7A6B).opacity(0.1)
        }
    }
}

/// Icon-only button with a hover wash. Always carries a label for VoiceOver and a tooltip.
struct DashIconButton: View {
    let systemImage: String
    let label: String
    var size: CGFloat = 26
    let action: () -> Void
    @State private var hovering = false
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: size * 0.42, weight: .semibold))
                .foregroundStyle(isEnabled ? Dash.textSecondary : Dash.textTertiary.opacity(0.5))
                .frame(width: size, height: size)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(hovering && isEnabled ? Dash.fieldHover : .clear)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(label)
        .accessibilityLabel(label)
    }
}

/// A text field in a dark well.
struct DashField: View {
    let placeholder: String
    @Binding var text: String
    var systemImage: String?
    var onSubmit: () -> Void = {}

    var body: some View {
        HStack(spacing: 8) {
            if let systemImage {
                Image(systemName: systemImage)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Dash.textTertiary)
                    .accessibilityHidden(true)
            }
            TextField(placeholder, text: $text)
                .textFieldStyle(.plain)
                .font(DashFont.body)
                .foregroundStyle(Dash.textPrimary)
                .onSubmit(onSubmit)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Dash.field))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Dash.hairline))
    }
}

/// An inline error line that can be dismissed.
struct DashErrorBanner: View {
    let message: String
    let dismiss: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "exclamationmark.circle.fill")
                .foregroundStyle(Color(hex: 0xFF7A6B))
                .accessibilityHidden(true)
            Text(message)
                .font(DashFont.caption)
                .foregroundStyle(Dash.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            DashIconButton(systemImage: "xmark", label: "Dismiss", size: 20, action: dismiss)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color(hex: 0xFF7A6B).opacity(0.1)))
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Loading

/// Runs `load` when the view appears, when `key` changes and when activity changes. Only this
/// modifier follows the changes, so the view itself redraws once, with the new data.
private struct ReloadModifier<Key: Hashable>: ViewModifier {
    private struct TaskID: Hashable {
        let key: Key
        let revision: Int
    }

    @ObservedObject var changes: ActivityChanges
    let key: Key
    let load: @MainActor () async -> Void

    func body(content: Content) -> some View {
        content.task(id: TaskID(key: key, revision: changes.revision)) { await load() }
    }
}

extension View {
    func reloads(on changes: ActivityChanges, key: some Hashable, load: @escaping @MainActor () async -> Void) -> some View {
        modifier(ReloadModifier(changes: changes, key: key, load: load))
    }
}
