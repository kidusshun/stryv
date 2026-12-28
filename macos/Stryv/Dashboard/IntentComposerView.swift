import SwiftUI
import StryvCore

/// Starts a timed intent session: for a while, matching activity (or everything) counts
/// toward the chosen category instead of its usual one.
struct IntentComposerView: View {
    enum Style {
        /// A sheet in the dark dashboard.
        case sheet
        /// The menu bar form, on the popover's own translucent background like `MenuContentView`.
        case popover
    }

    @EnvironmentObject private var tracking: TrackingModel
    private let style: Style
    private let siteOptions: [String]
    private let onClose: () -> Void

    init(style: Style = .sheet, siteOptions: [String], onClose: @escaping () -> Void) {
        self.style = style
        self.siteOptions = DomainRules.normalizedList(siteOptions)
        self.onClose = onClose
    }

    @State private var durationText = "45m"
    @State private var categoryID = ""
    @State private var scopedToMatch = false
    @State private var field: ActivityMatchField = .domain
    @State private var pattern = ""
    @State private var selectedSites: Set<String> = []
    @State private var isStarting = false
    @State private var error: String?

    private static let presets = [25, 45, 60, 90, 120]
    /// Lines up the popover's two menus.
    fileprivate static let popoverMenuWidth: CGFloat = 222

    private var minutes: Int? { DurationParser.minutes(from: durationText) }

    private var trimmedPattern: String { pattern.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var canStart: Bool {
        guard minutes != nil, !categoryID.isEmpty, !isStarting else { return false }
        if !scopedToMatch { return true }
        return field.isWebsite ? !selectedSites.isEmpty : !trimmedPattern.isEmpty
    }

    var body: some View {
        Group {
            switch style {
            case .sheet: sheetForm
            case .popover: popoverForm
            }
        }
        .onAppear {
            if categoryID.isEmpty {
                categoryID = tracking.categories.first(where: { !$0.isSystem })?.id ?? tracking.categories.first?.id ?? ""
            }
        }
    }

    // MARK: Menu bar popover

    private var popoverForm: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Intent session")
                .font(.system(size: 17, weight: .bold, design: .rounded))

            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .lastTextBaseline) {
                    popoverLabel("Focus for")
                    Spacer()
                    Text(minutes == nil ? "Try 25m, 45m or 1h 30m" : durationDetail)
                        .font(TypeScale.meta)
                        .foregroundStyle(minutes == nil ? Theme.ember : Color.secondary)
                }
                DurationField(text: $durationText)
                HStack(spacing: 2) {
                    ForEach(Self.presets, id: \.self) { preset in
                        PresetButton(title: Format.duration(minutes: preset), isSelected: minutes == preset) {
                            durationText = Format.duration(minutes: preset)
                        }
                        .accessibilityAddTraits(minutes == preset ? .isSelected : [])
                    }
                }
                .padding(.leading, -7)
                .padding(.top, 4)
            }

            HStack {
                popoverLabel("Counts as")
                Spacer()
                CategoryPicker(categories: tracking.categories, selection: $categoryID, isInPopover: true)
            }

            VStack(alignment: .leading, spacing: 10) {
                popoverScopePicker
                if scopedToMatch {
                    HStack {
                        popoverLabel("Match")
                        Spacer()
                        fieldPicker.frame(width: Self.popoverMenuWidth)
                    }
                    if !field.isWebsite {
                        InputWell(systemImage: "scope", placeholder: placeholder(for: field), text: $pattern)
                            .accessibilityLabel("\(field.label) to match")
                    }
                    siteList
                }
                Text(scopeExplanation)
                    .font(TypeScale.meta)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let error {
                Text(error)
                    .font(TypeScale.meta)
                    .foregroundStyle(Theme.ember)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 8) {
                Button("Cancel", action: onClose)
                    .buttonStyle(QuietButtonStyle())
                    .keyboardShortcut(.cancelAction)
                Button(isStarting ? "Starting…" : "Start session", action: start)
                    .buttonStyle(EmberButtonStyle())
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canStart)
            }
        }
        .padding(18)
        .frame(width: 380)
        .tint(Theme.ember)
        // Return in a text field starts the session, like the button.
        .onSubmit(start)
    }

    @ViewBuilder
    private var popoverScopePicker: some View {
        if #available(macOS 26, *) {
            scopePicker.buttonSizing(.flexible)
        } else {
            scopePicker
        }
    }

    private func popoverLabel(_ title: String) -> some View {
        Text(title)
            .font(TypeScale.body)
            .foregroundStyle(.secondary)
    }

    // MARK: Dashboard sheet

    private var sheetForm: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Start an intent session")
                .font(.system(size: 17, weight: .semibold))
                .padding(.bottom, 20)

            VStack(alignment: .leading, spacing: 18) {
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
                        scopePicker
                            .frame(maxWidth: 320)

                        if scopedToMatch {
                            HStack(spacing: 8) {
                                fieldPicker
                                    .frame(width: 150)
                                if !field.isWebsite {
                                    DashField(placeholder: placeholder(for: field), text: $pattern, onSubmit: start)
                                        .accessibilityLabel("\(field.label) to match")
                                }
                            }
                            siteList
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
                Button("Cancel", action: onClose)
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
    }

    // MARK: Shared controls

    private var scopePicker: some View {
        Picker("Applies to", selection: $scopedToMatch) {
            Text("Everything I do").tag(false)
            Text("Only matching activity").tag(true)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
    }

    private var fieldPicker: some View {
        Picker("Match", selection: $field) {
            ForEach(ActivityMatchField.allCases, id: \.self) { field in
                Text(field.label).tag(field)
            }
        }
        .labelsHidden()
    }

    @ViewBuilder
    private var siteList: some View {
        if field.isWebsite && !siteOptions.isEmpty {
            ViewThatFits(in: .vertical) {
                sitePills
                ScrollView { sitePills }
            }
            .frame(maxHeight: 144, alignment: .topLeading)
        }
    }

    private var sitePills: some View {
        FlowLayout {
            ForEach(siteOptions, id: \.self) { domain in
                let isSelected = selectedSites.contains(domain)
                Button {
                    if isSelected { selectedSites.remove(domain) } else { selectedSites.insert(domain) }
                } label: {
                    SiteChip(domain: domain, isSelected: isSelected)
                        .frame(maxWidth: style == .popover ? 344 : 460, alignment: .leading)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(domain)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Lock In sites")
    }

    private var durationDetail: String {
        guard let minutes else { return "Between 1 minute and 24 hours, like 45m or 1h 30m" }
        let end = Date().addingTimeInterval(TimeInterval(minutes * 60))
        return "Ends at \(DashFormat.time(end))"
    }

    private var scopeExplanation: String {
        let category = tracking.categories.first { $0.id == categoryID }?.name ?? "the category"
        if scopedToMatch {
            if field.isWebsite {
                return siteOptions.isEmpty
                    ? "Add sites in Lock In to select them here."
                    : "Select the Lock In sites that count as \(category)."
            }
            return "Only activity whose \(field.label.lowercased()) matches counts as \(category)."
        }
        return "Everything you do until the session ends counts as \(category)."
    }

    private func placeholder(for field: ActivityMatchField) -> String {
        switch field {
        case .appName: "Final Cut Pro"
        case .bundleIdentifier: "com.apple.FinalCut"
        case .domain, .exactDomain: ""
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
                    categoryID: categoryID,
                    duration: TimeInterval(minutes * 60),
                    field: scopedToMatch ? field : nil,
                    pattern: scopedToMatch && !field.isWebsite ? trimmedPattern : nil,
                    websiteDomains: siteOptions.filter(selectedSites.contains)
                )
                onClose()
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
    /// Uses colors that adapt to light and dark, for the menu bar popover.
    var isInPopover = false

    private var secondaryText: Color { isInPopover ? .secondary : Dash.textSecondary }
    private var tertiaryText: Color { isInPopover ? .secondary : Dash.textTertiary }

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
                        Image(nsImage: Self.swatchImage(category.tone))
                    }
                }
            }
        } label: {
            HStack(spacing: 8) {
                CategorySwatch(color: selected?.color ?? tertiaryText)
                Text(selected?.name ?? "Choose a category")
                    .font(DashFont.body)
                    .foregroundStyle(selected == nil ? secondaryText : (isInPopover ? .primary : Dash.textPrimary))
                Spacer(minLength: 8)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(tertiaryText)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .frame(minWidth: isInPopover ? IntentComposerView.popoverMenuWidth : 200, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(isInPopover ? Theme.wash : Dash.field))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(isInPopover ? .clear : Dash.hairline))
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
    static func swatchImage(_ tone: CategoryTone) -> NSImage {
        let size = NSSize(width: 12, height: 12)
        let image = NSImage(size: size, flipped: false) { rect in
            NSColor(tone.base).setFill()
            NSBezierPath(roundedRect: rect.insetBy(dx: 1, dy: 1), xRadius: 3, yRadius: 3).fill()
            return true
        }
        image.isTemplate = false
        return image
    }
}
