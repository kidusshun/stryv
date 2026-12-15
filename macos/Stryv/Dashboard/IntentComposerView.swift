import SwiftUI
import StryvCore

/// Starts a timed intent session: for a while, matching activity (or everything) counts
/// toward the chosen category instead of its usual one.
struct IntentComposerView: View {
    @EnvironmentObject private var tracking: TrackingModel
    @Environment(\.dismiss) private var dismiss

    @State private var name = ""
    @State private var durationText = "45m"
    @State private var categoryID = ""
    @State private var scopedToMatch = false
    @State private var field: ActivityMatchField = .domain
    @State private var pattern = ""
    @State private var isStarting = false
    @State private var error: String?
    @FocusState private var nameFocused: Bool

    private static let presets = [25, 45, 60, 90, 120]

    private var minutes: Int? { DurationParser.minutes(from: durationText) }

    private var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var trimmedPattern: String { pattern.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var canStart: Bool {
        !trimmedName.isEmpty && minutes != nil && !categoryID.isEmpty && (!scopedToMatch || !trimmedPattern.isEmpty) && !isStarting
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Start an intent session")
                    .font(.system(size: 17, weight: .semibold))
                Text("For a set time, count chosen activity toward a category on purpose. Your rules stay as they are.")
                    .font(DashFont.body)
                    .foregroundStyle(Dash.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.bottom, 20)

            VStack(alignment: .leading, spacing: 18) {
                FormRow(title: "Name") {
                    DashField(placeholder: "Content research", text: $name, onSubmit: start)
                        .focused($nameFocused)
                }

                FormRow(title: "Duration", detail: durationDetail) {
                    HStack(spacing: 6) {
                        ForEach(Self.presets, id: \.self) { preset in
                            let selected = minutes == preset
                            Button(Format.duration(minutes: preset)) {
                                durationText = Format.duration(minutes: preset)
                            }
                            .buttonStyle(ChipStyle(isSelected: selected))
                            .accessibilityAddTraits(selected ? .isSelected : [])
                        }
                        DashField(placeholder: "1h 15m", text: $durationText, onSubmit: start)
                            .frame(width: 90)
                            .accessibilityLabel("Custom duration")
                    }
                }

                FormRow(title: "Counts as") {
                    CategoryPicker(categories: tracking.categories, selection: $categoryID)
                }

                FormRow(title: "Applies to") {
                    VStack(alignment: .leading, spacing: 10) {
                        Picker("Applies to", selection: $scopedToMatch) {
                            Text("Everything I do").tag(false)
                            Text("Only matching activity").tag(true)
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .frame(maxWidth: 320)

                        if scopedToMatch {
                            HStack(spacing: 8) {
                                Picker("Match", selection: $field) {
                                    ForEach(ActivityMatchField.allCases, id: \.self) { field in
                                        Text(field.label).tag(field)
                                    }
                                }
                                .labelsHidden()
                                .frame(width: 150)
                                DashField(placeholder: placeholder(for: field), text: $pattern, onSubmit: start)
                                    .accessibilityLabel("\(field.label) to match")
                            }
                        }
                        Text(scopeExplanation)
                            .font(DashFont.caption)
                            .foregroundStyle(Dash.textTertiary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }

            if let error {
                DashErrorBanner(message: error) { self.error = nil }
                    .padding(.top, 16)
            }

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .buttonStyle(DashButtonStyle())
                    .keyboardShortcut(.cancelAction)
                Button(isStarting ? "Starting…" : "Start session", action: start)
                    .buttonStyle(DashButtonStyle(kind: .primary))
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canStart)
            }
            .padding(.top, 24)
        }
        .padding(24)
        .frame(width: 520)
        .background(Dash.surfaceRaised)
        .foregroundStyle(Dash.textPrimary)
        .tint(Dash.accent)
        .onAppear {
            if categoryID.isEmpty {
                categoryID = tracking.categories.first(where: { !$0.isSystem })?.id ?? tracking.categories.first?.id ?? ""
            }
            nameFocused = true
        }
    }

    private var durationDetail: String? {
        guard let minutes else { return "Between 1 minute and 24 hours, like 45m or 1h 30m" }
        let end = Date().addingTimeInterval(TimeInterval(minutes * 60))
        return "Ends at \(DashFormat.time(end))"
    }

    private var scopeExplanation: String {
        let category = tracking.categories.first { $0.id == categoryID }?.name ?? "the category"
        if scopedToMatch {
            return "Only activity whose \(field.label.lowercased()) matches counts as \(category). Everything else keeps its usual category."
        }
        return "Everything you do until the session ends counts as \(category)."
    }

    private func placeholder(for field: ActivityMatchField) -> String {
        switch field {
        case .appName: "Final Cut Pro"
        case .bundleIdentifier: "com.apple.FinalCut"
        case .domain: "youtube.com"
        case .exactDomain: "music.youtube.com"
        case .appBundleWithoutWebsite: "com.apple.Safari"
        case .appNameWithoutWebsite: "Safari"
        case .windowTitle: "Keyword in the title"
        }
    }

    private func start() {
        guard canStart, let minutes else { return }
        isStarting = true
        Task {
            defer { isStarting = false }
            do {
                try await tracking.startIntent(
                    name: trimmedName,
                    categoryID: categoryID,
                    duration: TimeInterval(minutes * 60),
                    field: scopedToMatch ? field : nil,
                    pattern: scopedToMatch ? trimmedPattern : nil
                )
                dismiss()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}

// MARK: - Shared form pieces

struct FormRow<Content: View>: View {
    let title: String
    var detail: String?
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title)
                .font(DashFont.captionStrong)
                .foregroundStyle(Dash.textSecondary)
            content
            if let detail {
                Text(detail)
                    .font(DashFont.caption)
                    .foregroundStyle(Dash.textTertiary)
            }
        }
    }
}

struct ChipStyle: ButtonStyle {
    let isSelected: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: isSelected ? .semibold : .regular).monospacedDigit())
            .foregroundStyle(isSelected ? Dash.textPrimary : Dash.textSecondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(isSelected ? Dash.accent.opacity(0.22) : (configuration.isPressed ? Dash.fieldHover : Dash.field))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(isSelected ? Dash.accent.opacity(0.6) : Dash.hairline)
            )
            .contentShape(Rectangle())
    }
}

/// A menu of categories with their colors.
struct CategoryPicker: View {
    let categories: [ActivityCategory]
    @Binding var selection: String

    private var selected: ActivityCategory? { categories.first { $0.id == selection } }

    var body: some View {
        Menu {
            ForEach(categories) { category in
                Button {
                    selection = category.id
                } label: {
                    Label {
                        Text(category.name)
                    } icon: {
                        Image(nsImage: Self.swatchImage(category.colorHex))
                    }
                }
            }
        } label: {
            HStack(spacing: 8) {
                CategorySwatch(color: selected?.color ?? Dash.textTertiary)
                Text(selected?.name ?? "Choose a category")
                    .font(DashFont.body)
                    .foregroundStyle(selected == nil ? Dash.textSecondary : Dash.textPrimary)
                Spacer(minLength: 8)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(Dash.textTertiary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .frame(minWidth: 200, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Dash.field))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Dash.hairline))
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel("Category")
        .accessibilityValue(selected?.name ?? "None")
    }

    /// Menus render SwiftUI shapes poorly; a small bitmap swatch shows the color reliably.
    static func swatchImage(_ hex: String) -> NSImage {
        let size = NSSize(width: 12, height: 12)
        let image = NSImage(size: size, flipped: false) { rect in
            NSColor(Color(activityHex: hex)).setFill()
            NSBezierPath(roundedRect: rect.insetBy(dx: 1, dy: 1), xRadius: 3, yRadius: 3).fill()
            return true
        }
        image.isTemplate = false
        return image
    }
}
