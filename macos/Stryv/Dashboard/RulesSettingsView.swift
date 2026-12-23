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
/// Reorder by dragging, with the row menu, or with VoiceOver's actions. A search narrows the
/// list by name, pattern, or category; each rule keeps its place in the full order.
struct RulesSettingsView: View {
    @EnvironmentObject private var tracking: TrackingModel
    @State private var draft: RuleDraft?
    @State private var error: String?
    @State private var dropTargetID: String?
    @State private var pendingDelete: ActivityRule?
    @State private var query = ""
    @FocusState private var searchFocused: Bool

    private var isSearching: Bool { !RuleSearch.terms(query).isEmpty }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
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
                }
                .padding(.bottom, tracking.rules.isEmpty ? 20 : 8)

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
                    // The search stays pinned above a long list as it scrolls.
                    Section {
                        rulesList
                    } header: {
                        searchBar
                    }
                }
            }
            .padding(.horizontal, 28)
            .padding(.top, 34)
            .padding(.bottom, 28)
            .frame(maxWidth: 880, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background {
            // ⌘F searches without a visible button; Esc clears a search from anywhere on the page.
            Group {
                Button("Search rules") { searchFocused = true }
                    .keyboardShortcut("f", modifiers: .command)
                if !query.isEmpty {
                    Button("Clear search", action: clearSearch)
                        .keyboardShortcut(.cancelAction)
                }
            }
            .opacity(0)
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        // A rule just added or edited that the search would hide clears the search, so it shows.
        .onChange(of: tracking.rules) { old, new in
            guard isSearching else { return }
            let before = Dictionary(old.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let hidden = new.contains { rule in before[rule.id] != rule && !matches(rule) }
            if hidden { query = "" }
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

    // MARK: Search

    private func category(for rule: ActivityRule) -> ActivityCategory? {
        tracking.categories.first { $0.id == rule.categoryID }
    }

    private func matches(_ rule: ActivityRule) -> Bool {
        RuleSearch.matches(rule, categoryName: category(for: rule)?.name, query: query)
    }

    private func clearSearch() {
        query = ""
    }

    /// The search well, pinned over the canvas so rows scroll beneath it.
    private var searchBar: some View {
        let total = tracking.rules.count
        let matchCount = isSearching ? tracking.rules.filter(matches).count : total
        return HStack(spacing: 12) {
            RuleSearchField(query: $query, focused: $searchFocused, matchCount: matchCount, totalCount: total)
                .frame(maxWidth: 300)
            Spacer(minLength: 8)
            Text(isSearching ? "Numbers show each rule's place in the full order" : (total == 1 ? "1 rule" : "\(total) rules"))
                .font(DashFont.caption.monospacedDigit())
                .foregroundStyle(Dash.textTertiary)
                .lineLimit(1)
        }
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Dash.canvas)
    }

    // MARK: List

    /// The rules as one card. `RuleRows` builds only the rows near the visible ones.
    @ViewBuilder
    private var rulesList: some View {
        let rules = tracking.rules
        let canReorderByDrag = !isSearching
        // Each rule keeps its global position, so a filtered row's number is its real priority.
        let shown = Array(rules.enumerated()).filter { !isSearching || matches($0.element) }
            .map { RuleRowEntry(position: $0.offset + 1, rule: $0.element) }
        let hasFooter = isSearching && !shown.isEmpty

        VStack(spacing: 0) {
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
        }
        .background(RuleCardSegment(isTop: true, isBottom: false))

        if shown.isEmpty {
            noMatches
                .background(RuleCardSegment(isTop: false, isBottom: true))
        }

        RuleRows(rules: shown) { row, position, rule in
            VStack(spacing: 0) {
                if row > 0 { DashHairline().padding(.leading, 14) }
                RuleRow(
                    rule: rule,
                    position: position,
                    count: rules.count,
                    category: category(for: rule),
                    isDropTarget: canReorderByDrag && dropTargetID == rule.id,
                    canDrag: canReorderByDrag,
                    edit: { draft = .editing(rule) },
                    toggle: { enabled in
                        run {
                            try await tracking.saveRule(id: rule.id, name: rule.name, field: rule.field, pattern: rule.pattern, categoryID: rule.categoryID, isEnabled: enabled)
                        }
                    },
                    move: { offset in run { try await tracking.moveRule(id: rule.id, offset: offset) } },
                    delete: { pendingDelete = rule }
                )
                .modifier(RuleReorderDrag(rule: rule, isEnabled: canReorderByDrag, rules: rules, dropTargetID: $dropTargetID, run: run))
            }
            .background(RuleCardSegment(isTop: false, isBottom: !hasFooter && row == shown.count - 1))
        }

        if hasFooter {
            VStack(spacing: 0) {
                DashHairline()
                Text("Drag to reorder is off while searching. Use a rule's menu to move it, or clear the search to drag.")
                    .font(DashFont.caption)
                    .foregroundStyle(Dash.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(RuleCardSegment(isTop: false, isBottom: true))
        }
    }

    private var noMatches: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("No matching rules")
                .font(DashFont.bodyStrong)
            Text("No rule name, pattern, or category matches “\(RuleSearch.trimmed(query))”. Disabled rules are searched too.")
                .font(DashFont.body)
                .foregroundStyle(Dash.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Button("Clear search") {
                clearSearch()
                searchFocused = true
            }
            .buttonStyle(DashButtonStyle(compact: true))
            .padding(.top, 4)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 16)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func run(_ work: @escaping () async throws -> Void) {
        Task {
            do { try await work() } catch { self.error = error.localizedDescription }
        }
    }
}

private struct RuleRowEntry {
    /// The rule's place in the full order, from 1.
    let position: Int
    let rule: ActivityRule
}

/// The rule rows near the visible part of the page, with empty space for the rest. A lazy stack
/// keeps every row it has shown, each with a menu and a switch, which takes over 100 MB by the
/// end of a long list.
private struct RuleRows<Row: View>: View {
    let rules: [RuleRowEntry]
    @ViewBuilder let row: (_ row: Int, _ position: Int, _ rule: ActivityRule) -> Row

    /// The rows being built, moved in steps so scrolling rarely changes them.
    @State private var built = 0..<24
    /// VoiceOver reaches every rule without scrolling to it.
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver

    private static var step: Int { 8 }

    var body: some View {
        let rows = voiceOver ? rules.indices : built.clamped(to: rules.indices)
        VStack(spacing: 0) {
            Color.clear.frame(height: max(0, CGFloat(rows.lowerBound) * RuleRow.height - 1))
            ForEach(Array(zip(rows, rules[rows])), id: \.1.rule.id) { index, entry in
                row(index, entry.position, entry.rule)
                    .frame(height: index == 0 ? RuleRow.height - 1 : RuleRow.height)
            }
            Color.clear.frame(height: CGFloat(rules.count - rows.upperBound) * RuleRow.height)
        }
        .background {
            GeometryReader { geometry in
                let rows = Self.rows(around: geometry.bounds(of: .scrollView))
                Color.clear.onChange(of: rows, initial: true) { _, rows in
                    if let rows { built = rows }
                }
            }
        }
    }

    /// The visible rows and at least one step on either side of them.
    private static func rows(around visible: CGRect?) -> Range<Int>? {
        guard let visible, visible.height > 0 else { return nil }
        let step = CGFloat(step) * RuleRow.height
        let first = max(0, Int((visible.minY / step).rounded(.down)) - 1)
        let last = max(first, Int((visible.maxY / step).rounded(.up)) + 1)
        return (first * Self.step)..<(last * Self.step)
    }
}

/// One row's share of the rules card: its fill and its part of the border. The card's top row
/// has the top corners and its last row the bottom ones; rows between show only the sides.
private struct RuleCardSegment: View {
    let isTop: Bool
    let isBottom: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Dash.corner, style: .continuous)
        // The card's shape, stretched past the edges this row doesn't close and cut to the row.
        Color.clear
            .overlay {
                ZStack {
                    shape.fill(Dash.surface)
                    shape.strokeBorder(Dash.hairline)
                }
                .padding(.top, isTop ? 0 : -(Dash.corner + 2))
                .padding(.bottom, isBottom ? 0 : -(Dash.corner + 2))
            }
            .clipped()
            .accessibilityHidden(true)
    }
}

/// Drag a rule onto another to take its place. Only offered over the full list: in a filtered
/// list the rows around a drop aren't its real neighbors, so where it lands would be a guess.
private struct RuleReorderDrag: ViewModifier {
    let rule: ActivityRule
    let isEnabled: Bool
    let rules: [ActivityRule]
    @Binding var dropTargetID: String?
    let run: (@escaping () async throws -> Void) -> Void
    @EnvironmentObject private var tracking: TrackingModel

    func body(content: Content) -> some View {
        if isEnabled {
            content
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
                .onDisappear { if dropTargetID == rule.id { dropTargetID = nil } }
        } else {
            content
        }
    }
}

/// Finds rules by what a person would type: their name, the app, site, bundle ID or title they
/// match, or their category. Ignores case and accents. Every word typed must match somewhere.
enum RuleSearch {
    static func trimmed(_ query: String) -> String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func terms(_ query: String) -> [String] {
        query.split(whereSeparator: \.isWhitespace).map(String.init)
    }

    static func matches(_ rule: ActivityRule, categoryName: String?, query: String) -> Bool {
        let fields = [rule.name, rule.pattern, categoryName ?? ""]
        return terms(query).allSatisfy { term in
            if fields.contains(where: { contains($0, term) }) { return true }
            // A pasted address ("https://www.github.com/pulls") finds the site's rule.
            guard term.contains("."), let host = DomainRules.normalize(term), host != term.lowercased() else { return false }
            return contains(rule.pattern, host)
        }
    }

    private static func contains(_ text: String, _ term: String) -> Bool {
        text.range(of: term, options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]) != nil
    }
}

/// A compact search well in the dashboard's style. Shows how many rules match while
/// searching, and clears with its button or Escape.
private struct RuleSearchField: View {
    @Binding var query: String
    var focused: FocusState<Bool>.Binding
    let matchCount: Int
    let totalCount: Int

    private var isSearching: Bool { !RuleSearch.terms(query).isEmpty }

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(focused.wrappedValue || isSearching ? Dash.textSecondary : Dash.textTertiary)
                .accessibilityHidden(true)
            TextField("Search rules", text: $query)
                .textFieldStyle(.plain)
                .font(DashFont.body)
                .foregroundStyle(Dash.textPrimary)
                .focused(focused)
                .onExitCommand { query = "" }
                .accessibilityLabel("Search rules")
                .accessibilityHint("Filters rules by name, pattern, or category as you type")
            if isSearching {
                Text("\(matchCount) of \(totalCount)")
                    .font(DashFont.caption.monospacedDigit())
                    .foregroundStyle(matchCount == 0 ? Dash.textTertiary : Dash.textSecondary)
                    .lineLimit(1)
                    .fixedSize()
                    .accessibilityLabel(matchCount == 1 ? "1 matching rule" : "\(matchCount) matching rules")
            }
            if !query.isEmpty {
                DashIconButton(systemImage: "xmark.circle.fill", label: "Clear search", size: 18) {
                    query = ""
                    focused.wrappedValue = true
                }
            }
        }
        .padding(.leading, 10)
        .padding(.trailing, query.isEmpty ? 10 : 4)
        .frame(height: 30)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Dash.field))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(focused.wrappedValue ? Dash.accent.opacity(0.5) : Dash.hairline)
        )
        .help("Search by rule name, app, site, bundle ID, title, or category (⌘F)")
        .onChange(of: matchCount) { _, count in
            guard isSearching else { return }
            AccessibilityNotification.Announcement(count == 1 ? "1 matching rule" : "\(count) matching rules").post()
        }
    }
}

private struct RuleRow: View {
    /// Every row's height, with the line above it. The first row has no line, and is a point less.
    static let height: CGFloat = 56

    let rule: ActivityRule
    let position: Int
    let count: Int
    let category: ActivityCategory?
    let isDropTarget: Bool
    var canDrag = true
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
                    .foregroundStyle(hovering && canDrag ? Dash.textSecondary : Dash.textTertiary)
                    .opacity(canDrag ? 1 : 0.35)
                    .help(canDrag ? "Drag to reorder" : "Clear the search to drag rules into a new order")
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
                .toggleStyle(DashSwitchStyle(showsLabel: false))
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
                    .toggleStyle(DashSwitchStyle())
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
