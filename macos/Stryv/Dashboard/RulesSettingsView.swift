import SwiftUI
import UniformTypeIdentifiers
import StryvCore

/// What the rule editor starts from: an existing rule, a blank rule, or a session.
struct RuleDraft: Identifiable {
    let id = UUID()
    var ruleID: String?
    var name: String
    var field: ActivityMatchField
    var pattern: String
    var categoryID: String
    var isEnabled: Bool

    static func blank(categoryID: String) -> RuleDraft {
        RuleDraft(ruleID: nil, name: "", field: .appName, pattern: "", categoryID: categoryID, isEnabled: true)
    }

    static func editing(_ rule: ActivityRule) -> RuleDraft {
        RuleDraft(ruleID: rule.id, name: rule.name, field: rule.field, pattern: rule.pattern, categoryID: rule.categoryID, isEnabled: rule.isEnabled)
    }

    static func from(_ session: ActivitySession, field: ActivityMatchField) -> RuleDraft {
        let pattern: String
        switch field {
        case .appName: pattern = session.appName
        case .bundleIdentifier: pattern = session.bundleIdentifier
        case .domain: pattern = session.domain ?? ""
        case .exactDomain: pattern = session.domain.flatMap(DomainRules.normalize) ?? session.domain ?? ""
        case .appBundleWithoutWebsite: pattern = session.bundleIdentifier
        case .appNameWithoutWebsite: pattern = session.appName
        case .windowTitle: pattern = session.windowTitle ?? ""
        }
        return RuleDraft(ruleID: nil, name: pattern, field: field, pattern: pattern, categoryID: session.category.id, isEnabled: true)
    }
}

/// Rules, in priority order. The first rule that matches wins; new rules start at the top.
/// Reorder by dragging, with the row menu, or with VoiceOver's actions.
struct RulesSettingsView: View {
    @EnvironmentObject private var tracking: TrackingModel
    @State private var draft: RuleDraft?
    @State private var error: String?
    @State private var dropTargetID: String?
    @State private var pendingDelete: ActivityRule?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                SettingsPageHeader(
                    title: "Rules",
                    subtitle: "Rules sort activity into categories, checked top to bottom. The first match wins, and new rules start at the top. Drag to reorder."
                ) {
                    Button {
                        draft = .blank(categoryID: tracking.categories.first(where: { !$0.isSystem })?.id ?? tracking.categories.first?.id ?? "")
                    } label: {
                        Label("New rule", systemImage: "plus")
                    }
                    .buttonStyle(DashButtonStyle(kind: .primary))
                    .keyboardShortcut("n", modifiers: .command)
                    .disabled(tracking.categories.isEmpty)
                }

                if let error {
                    DashErrorBanner(message: error) { self.error = nil }
                }

                if tracking.rules.isEmpty {
                    DashPanel {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("No rules yet")
                                .font(DashFont.bodyStrong)
                            Text("Add one to sort an app, site or window title into a category automatically. You can also make one from any session on the Calendar page.")
                                .font(DashFont.body)
                                .foregroundStyle(Dash.textSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                } else {
                    rulesList
                }
            }
            .padding(.horizontal, 28)
            .padding(.top, 34)
            .padding(.bottom, 28)
            .frame(maxWidth: 880, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .sheet(item: $draft) { draft in
            RuleEditorView(draft: draft)
                .environmentObject(tracking)
                .preferredColorScheme(.dark)
        }
        .confirmationDialog(
            "Delete the rule “\(pendingDelete?.name ?? "")”?",
            isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
            presenting: pendingDelete
        ) { rule in
            Button("Delete rule", role: .destructive) { run { try await tracking.deleteRule(id: rule.id) } }
        } message: { _ in
            Text("New activity stops matching it. Past sessions keep their category.")
        }
    }

    private var rulesList: some View {
        let rules = tracking.rules
        return VStack(spacing: 0) {
            HStack(spacing: 12) {
                Text("Priority").frame(width: 62, alignment: .leading)
                Text("Rule").frame(maxWidth: .infinity, alignment: .leading)
                Text("Category").frame(width: 170, alignment: .leading)
                Text("On").frame(width: 40)
                Color.clear.frame(width: 26)
            }
            .font(DashFont.captionStrong)
            .foregroundStyle(Dash.textTertiary)
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .accessibilityHidden(true)

            DashHairline()

            ForEach(Array(rules.enumerated()), id: \.element.id) { index, rule in
                if index > 0 { DashHairline().padding(.leading, 14) }
                RuleRow(
                    rule: rule,
                    position: index + 1,
                    count: rules.count,
                    category: tracking.categories.first { $0.id == rule.categoryID },
                    isDropTarget: dropTargetID == rule.id,
                    edit: { draft = .editing(rule) },
                    toggle: { enabled in
                        run {
                            try await tracking.saveRule(id: rule.id, name: rule.name, field: rule.field, pattern: rule.pattern, categoryID: rule.categoryID, isEnabled: enabled)
                        }
                    },
                    move: { offset in run { try await tracking.moveRule(id: rule.id, offset: offset) } },
                    delete: { pendingDelete = rule }
                )
                .draggable(rule.id) {
                    RuleDragPreview(rule: rule)
                }
                .dropDestination(for: String.self) { items, _ in
                    guard let sourceID = items.first, sourceID != rule.id,
                          let from = rules.firstIndex(where: { $0.id == sourceID }),
                          let to = rules.firstIndex(where: { $0.id == rule.id }) else { return false }
                    run { try await tracking.moveRule(id: sourceID, offset: to - from) }
                    return true
                } isTargeted: { targeted in
                    if targeted { dropTargetID = rule.id } else if dropTargetID == rule.id { dropTargetID = nil }
                }
            }
        }
        .background(RoundedRectangle(cornerRadius: Dash.corner, style: .continuous).fill(Dash.surface))
        .overlay(RoundedRectangle(cornerRadius: Dash.corner, style: .continuous).strokeBorder(Dash.hairline))
    }

    private func run(_ work: @escaping () async throws -> Void) {
        Task {
            do { try await work() } catch { self.error = error.localizedDescription }
        }
    }
}

private struct RuleRow: View {
    let rule: ActivityRule
    let position: Int
    let count: Int
    let category: ActivityCategory?
    let isDropTarget: Bool
    let edit: () -> Void
    let toggle: (Bool) -> Void
    let move: (Int) -> Void
    let delete: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 12) {
            HStack(spacing: 6) {
                Image(systemName: "line.3.horizontal")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(hovering ? Dash.textSecondary : Dash.textTertiary)
                    .help("Drag to reorder")
                    .accessibilityHidden(true)
                Text("\(position)")
                    .font(DashFont.mono)
                    .foregroundStyle(Dash.textTertiary)
            }
            .frame(width: 62, alignment: .leading)

            VStack(alignment: .leading, spacing: 3) {
                Text(rule.name.isEmpty ? rule.pattern : rule.name)
                    .font(DashFont.bodyStrong)
                    .foregroundStyle(rule.isEnabled ? Dash.textPrimary : Dash.textSecondary)
                    .lineLimit(1)
                HStack(spacing: 5) {
                    Text(rule.field.label)
                        .foregroundStyle(Dash.textTertiary)
                    Text(rule.pattern)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(Dash.textSecondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(Dash.field))
                        .lineLimit(1)
                }
                .font(DashFont.caption)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 7) {
                CategorySwatch(color: category?.color ?? Dash.textTertiary)
                Text(category?.name ?? "Missing category")
                    .font(DashFont.body)
                    .foregroundStyle(category == nil ? Dash.warning : Dash.textPrimary)
                    .lineLimit(1)
            }
            .frame(width: 170, alignment: .leading)

            Toggle("Enabled", isOn: Binding(get: { rule.isEnabled }, set: toggle))
                .toggleStyle(.switch)
                .controlSize(.mini)
                .labelsHidden()
                .tint(Dash.accent)
                .frame(width: 40)
                .accessibilityLabel(rule.isEnabled ? "Enabled" : "Disabled")

            Menu {
                Button("Edit…", action: edit)
                Divider()
                Button("Move to top") { move(-(position - 1)) }.disabled(position == 1)
                Button("Move up") { move(-1) }.disabled(position == 1)
                Button("Move down") { move(1) }.disabled(position == count)
                Button("Move to bottom") { move(count - position) }.disabled(position == count)
                Divider()
                Button("Delete…", role: .destructive, action: delete)
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Dash.textSecondary)
                    .frame(width: 26, height: 26)
                    .contentShape(Rectangle())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .frame(width: 26)
            .help("More")
            .accessibilityLabel("More actions for \(rule.name)")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(hovering ? Color.white.opacity(0.025) : .clear)
        .overlay(alignment: .top) {
            if isDropTarget {
                Rectangle().fill(Dash.accent).frame(height: 2)
            }
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture(count: 2, perform: edit)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Rule \(position) of \(count): \(rule.name), \(rule.field.label) \(rule.pattern), \(category?.name ?? "missing category")")
        .accessibilityAction(named: "Edit", edit)
        .accessibilityAction(named: "Move up") { if position > 1 { move(-1) } }
        .accessibilityAction(named: "Move down") { if position < count { move(1) } }
    }
}

private struct RuleDragPreview: View {
    let rule: ActivityRule

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "line.3.horizontal")
            Text(rule.name.isEmpty ? rule.pattern : rule.name)
                .font(DashFont.bodyStrong)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Dash.surfaceRaised))
        .foregroundStyle(Dash.textPrimary)
    }
}

/// Add or edit one rule.
struct RuleEditorView: View {
    @EnvironmentObject private var tracking: TrackingModel
    @Environment(\.dismiss) private var dismiss

    @State private var draft: RuleDraft
    @State private var error: String?
    @State private var isSaving = false
    @State private var confirmsDelete = false

    init(draft: RuleDraft) {
        _draft = State(initialValue: draft)
    }

    private var isEditing: Bool { draft.ruleID != nil }
    private var trimmedPattern: String { draft.pattern.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var canSave: Bool { !trimmedPattern.isEmpty && !draft.categoryID.isEmpty && !isSaving }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(isEditing ? "Edit rule" : "New rule")
                .font(.system(size: 17, weight: .semibold))
                .padding(.bottom, 4)
            Text(isEditing
                 ? "Changes apply to new activity. Past sessions keep their category."
                 : "New rules go to the top of the list, so they win over older ones.")
                .font(DashFont.body)
                .foregroundStyle(Dash.textSecondary)
                .padding(.bottom, 20)

            VStack(alignment: .leading, spacing: 18) {
                FormRow(title: "When", detail: fieldDetail) {
                    HStack(spacing: 8) {
                        Picker("Match", selection: $draft.field) {
                            ForEach(ActivityMatchField.allCases, id: \.self) { field in
                                Text(field.label).tag(field)
                            }
                        }
                        .labelsHidden()
                        .fixedSize()
                        Text("matches")
                            .font(DashFont.body)
                            .foregroundStyle(Dash.textSecondary)
                        DashField(placeholder: placeholder, text: $draft.pattern, onSubmit: save)
                            .accessibilityLabel("Pattern")
                    }
                }

                FormRow(title: "Count it as") {
                    CategoryPicker(categories: tracking.categories, selection: $draft.categoryID)
                }

                FormRow(title: "Name", detail: "Optional. Shown in the rules list.") {
                    DashField(placeholder: trimmedPattern.isEmpty ? "Rule name" : trimmedPattern, text: $draft.name, onSubmit: save)
                }

                Toggle("Enabled", isOn: $draft.isEnabled)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .font(DashFont.body)
            }

            if let error {
                DashErrorBanner(message: error) { self.error = nil }
                    .padding(.top, 16)
            }

            HStack {
                if isEditing {
                    Button("Delete", role: .destructive) { confirmsDelete = true }
                        .buttonStyle(DashButtonStyle(kind: .destructive))
                }
                Spacer()
                Button("Cancel") { dismiss() }
                    .buttonStyle(DashButtonStyle())
                    .keyboardShortcut(.cancelAction)
                Button(isEditing ? "Save" : "Add rule", action: save)
                    .buttonStyle(DashButtonStyle(kind: .primary))
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canSave)
            }
            .padding(.top, 24)
        }
        .padding(24)
        .frame(width: 520)
        .background(Dash.surfaceRaised)
        .foregroundStyle(Dash.textPrimary)
        .tint(Dash.accent)
        .confirmationDialog("Delete this rule?", isPresented: $confirmsDelete) {
            Button("Delete rule", role: .destructive) {
                guard let id = draft.ruleID else { return }
                Task {
                    do {
                        try await tracking.deleteRule(id: id)
                        dismiss()
                    } catch {
                        self.error = error.localizedDescription
                    }
                }
            }
        }
    }

    private var placeholder: String {
        switch draft.field {
        case .appName: "Xcode"
        case .bundleIdentifier: "com.apple.dt.Xcode"
        case .domain: "github.com"
        case .exactDomain: "docs.github.com"
        case .appBundleWithoutWebsite: "com.apple.Safari"
        case .appNameWithoutWebsite: "Safari"
        case .windowTitle: "Keyword in the title"
        }
    }

    /// What the chosen field matches, so a site rule reads as exact or as covering subdomains.
    private var fieldDetail: String {
        let site = DomainRules.normalize(trimmedPattern) ?? ""
        switch draft.field {
        case .appName:
            return "Any app whose name contains this text."
        case .bundleIdentifier:
            return "One app by its bundle identifier, including any website open in it."
        case .domain:
            return site.isEmpty
                ? "The site and every subdomain of it, in any browser."
                : "\(site) and every subdomain of it, in any browser."
        case .exactDomain:
            return site.isEmpty
                ? "Only this site, with or without www, in any browser. Other subdomains don't match."
                : "Only \(site), with or without www, in any browser. Other subdomains of it don't match."
        case .appBundleWithoutWebsite:
            return "One app by its bundle identifier, only while no website is open in it."
        case .appNameWithoutWebsite:
            return "An app with exactly this name and no bundle identifier, only while no website is open in it."
        case .windowTitle:
            return "Any window or tab whose title contains this text, in any app."
        }
    }

    private func save() {
        guard canSave else { return }
        isSaving = true
        let name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        Task {
            defer { isSaving = false }
            do {
                try await tracking.saveRule(
                    id: draft.ruleID,
                    name: name.isEmpty ? trimmedPattern : name,
                    field: draft.field,
                    pattern: trimmedPattern,
                    categoryID: draft.categoryID,
                    isEnabled: draft.isEnabled
                )
                dismiss()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}
