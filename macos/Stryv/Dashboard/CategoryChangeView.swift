import SwiftUI
import StryvCore

// MARK: - Request

/// What "Change category" was opened from: one visit, a page or window, or a whole app or
/// website. A visit can be moved on its own; anything can update a rule or past visits.
struct CategoryChangeRequest: Identifiable {
    enum Scope: Hashable {
        /// Recategorize the one visit only.
        case visit
        /// Save a rule so future matching visits land in the category.
        case rule
        /// Recategorize recorded visits that match, in a range of days.
        case past
    }

    let id = UUID()
    /// The page or window title, the site, or the app.
    let title: String
    /// Where and when, for example "Safari · youtube.com · 3:38 – 3:50 PM".
    let context: String
    let appName: String
    let isWebsite: Bool
    /// The category it counts as now. Nil when its visits are split across categories.
    let currentCategory: ActivityCategory?
    /// The single visit, when opened from one. Never a break.
    let visit: ActivitySession?
    let isOngoing: Bool
    /// What a rule or a past-visits change can match, most specific reliable choice first.
    let targets: [CategoryMatchTarget]
    /// The day it was opened from. Past visits default to this day.
    let day: Date
    var scope: Scope
    /// Preselected category, for debug snapshots.
    var categoryID: String?
    /// First day of the past-visits range, for debug snapshots. Defaults to `day`.
    var rangeStart: Date?

    var defaultTarget: CategoryMatchTarget? { targets.first { !$0.isBroad } }
}

/// One way to match activity: a site, title text, or an app.
struct CategoryMatchTarget: Identifiable, Equatable {
    let field: ActivityMatchField
    let pattern: String
    let label: String
    let detail: String
    /// Matches far more than the visit, like every window of a browser.
    let isBroad: Bool

    var id: String { "\(field.rawValue):\(pattern)" }
}

extension CategoryChangeRequest {
    /// One visit from the timeline or a usage page.
    static func visit(_ session: ActivitySession, isOngoing: Bool, day: Date) -> CategoryChangeRequest? {
        guard !session.isBreak else { return nil }
        let domain = session.domain.flatMap(DomainRules.normalize)
        var context = [session.appName]
        if let domain { context.append(domain) }
        context.append(isOngoing ? "Since \(DashFormat.time(session.startedAt))" : DashFormat.range(session.startedAt, session.endedAt))
        return CategoryChangeRequest(
            title: session.windowTitle.flatMap(Self.cleaned) ?? domain ?? session.appName,
            context: context.joined(separator: " · "),
            appName: session.appName,
            isWebsite: domain != nil,
            currentCategory: session.category,
            visit: session,
            isOngoing: isOngoing,
            targets: targets(
                domain: domain, title: session.windowTitle,
                app: (session.appName, session.bundleIdentifier), isBrowser: isBrowser(session)
            ),
            day: day,
            scope: .visit
        )
    }

    /// A page or window that may have several visits.
    static func entry(_ entry: ActivityUsageEntry, in item: ActivityUsage, day: Date) -> CategoryChangeRequest {
        let sample = entry.sessions.last ?? item.sessions[0]
        let categories = Set(entry.sessions.map(\.category.id))
        let visits = entry.sessions.count == 1 ? "1 visit" : "\(entry.sessions.count) visits"
        let place = item.id.isWebsite ? item.name : (entry.domain ?? item.name)
        return CategoryChangeRequest(
            title: entry.title ?? place,
            context: "\(visits) · \(place)",
            appName: sample.appName,
            isWebsite: item.id.isWebsite || entry.domain != nil,
            currentCategory: categories.count == 1 ? entry.category : nil,
            visit: nil,
            isOngoing: false,
            targets: targets(
                domain: entry.domain, title: entry.title,
                // A website's page can be open in several browsers; only offer its site.
                app: item.id.isWebsite ? nil : (sample.appName, sample.bundleIdentifier),
                isBrowser: entry.sessions.contains(where: isBrowser)
            ),
            day: day,
            scope: .rule
        )
    }

    /// A whole app or website.
    static func usage(_ item: ActivityUsage, day: Date) -> CategoryChangeRequest {
        let sample = item.sessions.last ?? item.sessions[0]
        let categories = Set(item.sessions.map(\.category.id))
        let visits = item.sessions.count == 1 ? "1 visit" : "\(item.sessions.count) visits"
        var domain: String?
        if case .website(let host) = item.id { domain = host }
        return CategoryChangeRequest(
            title: item.name,
            context: "\(item.id.isWebsite ? "Website" : "App") · \(visits) \(Self.when(day))",
            appName: sample.appName,
            isWebsite: item.id.isWebsite,
            currentCategory: categories.count == 1 ? item.category : nil,
            visit: nil,
            isOngoing: false,
            targets: targets(
                domain: domain, title: nil,
                app: item.id.isWebsite ? nil : (item.name, sample.bundleIdentifier),
                isBrowser: item.sessions.contains(where: isBrowser)
            ),
            day: day,
            scope: .rule
        )
    }

    /// The site first, then the title text, then the app. A browser as a whole is offered
    /// last and marked broad, so it is never picked for you.
    private static func targets(
        domain: String?, title: String?, app: (name: String, bundle: String)?, isBrowser: Bool
    ) -> [CategoryMatchTarget] {
        var targets: [CategoryMatchTarget] = []
        if let domain, !domain.isEmpty {
            targets.append(CategoryMatchTarget(
                field: .domain, pattern: domain, label: "Website",
                detail: "Every page on \(domain) and its subdomains, in any browser.", isBroad: false
            ))
        }
        if let title = title.flatMap(cleaned) {
            targets.append(CategoryMatchTarget(
                field: .windowTitle, pattern: String(title.prefix(255)), label: "Title contains",
                detail: "Matches this text in any window or tab title, in any app. Edit it to match more or less.",
                isBroad: false
            ))
        }
        if let app {
            let bundle = app.bundle.trimmingCharacters(in: .whitespacesAndNewlines)
            let detail = isBrowser
                ? "Every \(app.name) window and tab, including every website."
                : "Everything in \(app.name)."
            if !bundle.isEmpty {
                targets.append(CategoryMatchTarget(
                    field: .bundleIdentifier, pattern: bundle, label: app.name, detail: detail, isBroad: isBrowser
                ))
            } else if let name = cleaned(app.name) {
                targets.append(CategoryMatchTarget(
                    field: .appName, pattern: name, label: "App name contains", detail: detail, isBroad: isBrowser
                ))
            }
        }
        return targets
    }

    /// "today", "yesterday", or "on Monday, November 30".
    private static func when(_ day: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(day) { return "today" }
        if calendar.isDateInYesterday(day) { return "yesterday" }
        return "on \(DashFormat.dayTitle(day))"
    }

    private static func cleaned(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static let browserBundles = Set(BrowserWatcher.browserBundleIdentifiers.map { $0.lowercased() })
        .union(["com.duckduckgo.macos.browser", "org.torproject.torbrowser"])

    private static func isBrowser(_ session: ActivitySession) -> Bool {
        session.domain?.isEmpty == false || browserBundles.contains(session.bundleIdentifier.lowercased())
    }
}

// MARK: - Entry point

/// A compact "● Work ⌄" chip that opens "Change category". Breaks show their category
/// without the control, since they can't be moved.
struct CategoryChangeChip: View {
    let category: ActivityCategory?
    var title: String?
    var isEnabled = true
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        if isEnabled {
            Button(action: action) { label(showsChevron: true) }
                .buttonStyle(.plain)
                .onHover { hovering = $0 }
                .help("Change category")
                .accessibilityLabel("Change category")
                .accessibilityValue(category?.name ?? "Mixed")
        } else {
            label(showsChevron: false)
                .accessibilityElement(children: .combine)
        }
    }

    private func label(showsChevron: Bool) -> some View {
        HStack(spacing: 5) {
            CategorySwatch(color: category?.color ?? Dash.textTertiary, size: 7)
            Text(title ?? category?.name ?? "Mixed")
                .font(DashFont.captionStrong)
                .foregroundStyle(showsChevron ? Dash.textPrimary : Dash.textSecondary)
                .lineLimit(1)
            if showsChevron {
                Image(systemName: "chevron.down")
                    .font(.system(size: 7, weight: .bold))
                    .foregroundStyle(Dash.textTertiary)
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(Capsule().fill(hovering ? Dash.fieldHover : Dash.surfaceRaised))
        .overlay(Capsule().strokeBorder(showsChevron ? Dash.hairline : .clear))
        .contentShape(Capsule())
    }
}

/// DEBUG snapshots show hover-only actions and open the first group so they can be seen.
private struct RevealsRowActionsKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var revealsRowActions: Bool {
        get { self[RevealsRowActionsKey.self] }
        set { self[RevealsRowActionsKey.self] = newValue }
    }
}

// MARK: - Sheet

/// Change the category of a visit, of future matching visits, or of past matching visits.
struct CategoryChangeView: View {
    typealias Scope = CategoryChangeRequest.Scope

    @EnvironmentObject private var tracking: TrackingModel
    @Environment(\.dismiss) private var dismiss

    let request: CategoryChangeRequest
    /// Opens the full rule editor with this change filled in.
    let editRule: (RuleDraft) -> Void

    @State private var scope: Scope
    @State private var categoryID: String
    @State private var targetID: String?
    @State private var titleText: String
    @State private var from: Date
    @State private var through: Date
    @State private var preview: PreviewState = .idle
    /// Bumped to recount after a preview went stale.
    @State private var previewGeneration = 0
    @State private var isSaving = false
    @State private var error: String?

    private struct PreviewKey: Equatable {
        let field: ActivityMatchField
        let pattern: String
        let categoryID: String
        let from: Date
        let through: Date
        let generation: Int
    }

    private enum PreviewState {
        case idle
        case loading(PreviewKey)
        case ready(PreviewKey, CategoryChangePreview)
        case failed(PreviewKey, String)
    }

    init(request: CategoryChangeRequest, editRule: @escaping (RuleDraft) -> Void) {
        self.request = request
        self.editRule = editRule
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let day = min(calendar.startOfDay(for: request.day), today)
        let start = min(request.rangeStart.map { calendar.startOfDay(for: $0) } ?? day, day)
        let scope: Scope = request.visit == nil && request.scope == .visit ? .rule : request.scope
        _scope = State(initialValue: request.targets.isEmpty ? .visit : scope)
        _categoryID = State(initialValue: request.categoryID ?? "")
        _targetID = State(initialValue: request.defaultTarget?.id)
        _titleText = State(initialValue: request.targets.first { $0.field == .windowTitle }?.pattern ?? "")
        _from = State(initialValue: start)
        _through = State(initialValue: day)
    }

    // MARK: Derived

    private var categories: [ActivityCategory] {
        tracking.categories.filter { $0.id != ActivityDefaults.breakID }
    }

    private var category: ActivityCategory? { categories.first { $0.id == categoryID } }

    private var target: CategoryMatchTarget? {
        guard let targetID else { return nil }
        return request.targets.first { $0.id == targetID }
    }

    /// What a rule or past change matches: the edited title text, or the target's pattern.
    private var pattern: String? {
        guard let target else { return nil }
        let raw = target.field == .windowTitle ? titleText : target.pattern
        return target.field.normalizedPattern(raw)
    }

    private var previewKey: PreviewKey? {
        guard scope == .past, category != nil, let target, let pattern else { return nil }
        let calendar = Calendar.current
        return PreviewKey(
            field: target.field, pattern: pattern, categoryID: categoryID,
            from: calendar.startOfDay(for: from), through: calendar.startOfDay(for: through),
            generation: previewGeneration
        )
    }

    /// The preview for exactly what's on screen now, or nil.
    private var freshPreview: CategoryChangePreview? {
        guard case .ready(let key, let result) = preview, key == previewKey else { return nil }
        return result
    }

    /// Why the main button is off, shown under the category.
    private var noChangeReason: String? {
        guard let category else { return nil }
        switch scope {
        case .visit:
            guard let visit = request.visit, visit.category.id == category.id else { return nil }
            return "This visit already counts as \(category.name)."
        case .rule:
            guard let target, let pattern, let top = tracking.rules.first,
                  top.isEnabled, top.field == target.field, top.categoryID == category.id,
                  top.pattern.caseInsensitiveCompare(pattern) == .orderedSame else { return nil }
            return "Your top rule already counts this as \(category.name)."
        case .past:
            return nil
        }
    }

    private var canApply: Bool {
        guard !isSaving, category != nil, noChangeReason == nil else { return false }
        switch scope {
        case .visit: return request.visit != nil
        case .rule: return pattern != nil
        case .past: return (freshPreview?.count ?? 0) > 0
        }
    }

    private var applyTitle: String {
        switch scope {
        case .visit: return "Move visit"
        case .rule: return "Save rule"
        case .past:
            guard let freshPreview, freshPreview.count > 0 else { return "Apply" }
            return freshPreview.count == 1 ? "Change 1 visit" : "Change \(freshPreview.count) visits"
        }
    }

    // MARK: Body

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Change category")
                .font(.system(size: 17, weight: .semibold))
                .padding(.bottom, 14)
                .accessibilityAddTraits(.isHeader)

            summaryCard
                .padding(.bottom, 18)

            VStack(alignment: .leading, spacing: 16) {
                FormRow(title: "Count it as") {
                    VStack(alignment: .leading, spacing: 6) {
                        CategoryPicker(categories: categories, selection: $categoryID)
                        if let noChangeReason {
                            Text(noChangeReason)
                                .font(DashFont.caption)
                                .foregroundStyle(Dash.textSecondary)
                        }
                    }
                }

                if !request.targets.isEmpty {
                    FormRow(title: "Change") { scopeChoices }
                }

                if scope != .visit {
                    FormRow(title: "Match") { targetChoices }
                }

                if scope == .past {
                    FormRow(title: "Days") { dayRange }
                    previewCard
                }
            }
            .disabled(isSaving)

            if let error {
                DashErrorBanner(message: error) { self.error = nil }
                    .padding(.top, 16)
            }

            footer
                .padding(.top, 22)
        }
        .padding(24)
        .frame(width: 540)
        .background(Dash.surfaceRaised)
        .foregroundStyle(Dash.textPrimary)
        .tint(Dash.accent)
        .interactiveDismissDisabled(isSaving)
        .animation(.easeOut(duration: 0.15), value: scope)
        .task(id: previewKey) { await loadPreview(previewKey) }
        .onReceive(tracking.changes.$revision.dropFirst()) { _ in
            // Something was recorded or recategorized meanwhile: count again.
            if scope == .past { previewGeneration &+= 1 }
        }
    }

    // MARK: Summary

    private var summaryCard: some View {
        HStack(alignment: .center, spacing: 12) {
            if request.isWebsite {
                Image(systemName: "globe")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(request.currentCategory?.color ?? Dash.textSecondary)
                    .frame(width: 30, height: 30)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill((request.currentCategory?.color ?? Dash.textSecondary).opacity(0.16))
                    )
                    .accessibilityHidden(true)
            } else {
                AppInitial(name: request.appName, color: request.currentCategory?.color ?? Dash.textSecondary, size: 30)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(request.title)
                    .font(DashFont.bodyStrong)
                    .lineLimit(1)
                    .truncationMode(.middle)
                HStack(spacing: 6) {
                    Text(request.context)
                        .font(DashFont.caption.monospacedDigit())
                        .foregroundStyle(Dash.textSecondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if request.isOngoing {
                        Text("In progress")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(Dash.positive)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(Dash.positive.opacity(0.14)))
                    }
                }
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 3) {
                Text("Now")
                    .font(DashFont.caption)
                    .foregroundStyle(Dash.textTertiary)
                CategoryChangeChip(category: request.currentCategory, isEnabled: false) {}
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Dash.field))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Dash.hairline))
        .accessibilityElement(children: .combine)
    }

    // MARK: Scope

    private var scopeChoices: some View {
        VStack(alignment: .leading, spacing: 7) {
            Picker("Change", selection: $scope) {
                if request.visit != nil { Text("Move this visit").tag(Scope.visit) }
                Text("Update the rule").tag(Scope.rule)
                Text("Apply to past visits").tag(Scope.past)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            Text(scopeDetail)
                .font(DashFont.caption)
                .foregroundStyle(Dash.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var scopeDetail: String {
        switch scope {
        case .visit:
            guard let visit = request.visit else { return "" }
            return request.isOngoing
                ? "Only this visit, including the time still being recorded. Rules stay as they are."
                : "Only \(DashFormat.range(visit.startedAt, visit.endedAt)). Rules stay as they are."
        case .rule:
            return "Future visits that match count as \(category?.name ?? "the new category"). Recorded visits keep theirs."
        case .past:
            return "Recorded visits that match, on the days you choose. Rules stay as they are."
        }
    }

    // MARK: Match

    private var targetChoices: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(request.targets) { target in
                ChoiceRow(
                    title: target.label,
                    detail: targetID == target.id || target.isBroad ? target.detail : nil,
                    isSelected: targetID == target.id,
                    isWarning: target.isBroad
                ) {
                    targetID = target.id
                } accessory: {
                    if target.field != .windowTitle {
                        Text(target.pattern)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(Dash.textSecondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(Dash.field))
                    }
                } expanded: {
                    if target.field == .windowTitle && targetID == target.id {
                        DashField(placeholder: "Text in the title", text: $titleText)
                            .accessibilityLabel("Title text to match")
                    }
                }
            }
            if targetID == nil {
                Text("Choose what to match. Matching all of \(request.appName) would include every site in it.")
                    .font(DashFont.caption)
                    .foregroundStyle(Dash.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else if target?.field == .windowTitle && pattern == nil {
                Text("Enter the title text to match.")
                    .font(DashFont.caption)
                    .foregroundStyle(Dash.warning)
            }
        }
    }

    // MARK: Days

    private var dayRange: some View {
        let today = Calendar.current.startOfDay(for: Date())
        return VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 8) {
                DatePicker("From", selection: dayBinding($from), in: ...through, displayedComponents: .date)
                    .datePickerStyle(.field)
                    .labelsHidden()
                    .accessibilityLabel("From")
                Text("through")
                    .font(DashFont.body)
                    .foregroundStyle(Dash.textSecondary)
                DatePicker("Through", selection: dayBinding($through), in: from...max(from, today), displayedComponents: .date)
                    .datePickerStyle(.field)
                    .labelsHidden()
                    .accessibilityLabel("Through")
                Spacer(minLength: 8)
                Menu("Presets") {
                    Button("This day") { setRange(days: 1, endingOn: Calendar.current.startOfDay(for: request.day)) }
                    Button("Last 7 days") { setRange(days: 7, endingOn: today) }
                    Button("Last 30 days") { setRange(days: 30, endingOn: today) }
                }
                .menuStyle(.button)
                .fixedSize()
                .controlSize(.small)
            }
            Text(request.isOngoing || Calendar.current.isDateInToday(through)
                 ? "Includes both days. A visit belongs to the day it started. The visit in progress isn't changed."
                 : "Includes both days. A visit belongs to the day it started.")
                .font(DashFont.caption)
                .foregroundStyle(Dash.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func dayBinding(_ value: Binding<Date>) -> Binding<Date> {
        Binding(
            get: { value.wrappedValue },
            set: { value.wrappedValue = Calendar.current.startOfDay(for: $0) }
        )
    }

    private func setRange(days: Int, endingOn end: Date) {
        let calendar = Calendar.current
        let last = min(end, calendar.startOfDay(for: Date()))
        through = last
        from = calendar.date(byAdding: .day, value: -(days - 1), to: last) ?? last
    }

    // MARK: Preview

    private var previewCard: some View {
        HStack(alignment: .center, spacing: 12) {
            switch preview {
            case .idle:
                previewIcon("magnifyingglass", color: Dash.textTertiary)
                Text(category == nil ? "Choose a category to see which visits change." : "Choose what to match to see which visits change.")
                    .font(DashFont.body)
                    .foregroundStyle(Dash.textSecondary)
            case .loading:
                ProgressView().controlSize(.small).frame(width: 28, height: 28)
                Text("Counting matching visits…")
                    .font(DashFont.body)
                    .foregroundStyle(Dash.textSecondary)
            case .ready(_, let result):
                if result.count > 0 {
                    previewIcon("arrow.triangle.2.circlepath", color: category?.color ?? Dash.accent)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(result.count == 1 ? "1 visit" : "\(result.count) visits") · \(DashFormat.duration(result.seconds))")
                            .font(DashFont.figure(17))
                        HStack(spacing: 5) {
                            Text("will move to")
                            CategorySwatch(color: category?.color ?? Dash.textTertiary, size: 7)
                            Text(category?.name ?? "")
                                .foregroundStyle(Dash.textPrimary)
                            Text("· \(rangeText)")
                        }
                        .font(DashFont.caption)
                        .foregroundStyle(Dash.textSecondary)
                        .lineLimit(1)
                    }
                } else {
                    previewIcon("checkmark", color: Dash.textTertiary)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Nothing to change")
                            .font(DashFont.bodyStrong)
                        Text("No visits match in \(rangeText), or they already count as \(category?.name ?? "this category").")
                            .font(DashFont.caption)
                            .foregroundStyle(Dash.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            case .failed(_, let message):
                previewIcon("exclamationmark.triangle", color: Dash.warning)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Couldn't count matching visits")
                        .font(DashFont.bodyStrong)
                    Text(message)
                        .font(DashFont.caption)
                        .foregroundStyle(Dash.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                Button("Try again") { previewGeneration &+= 1 }
                    .buttonStyle(DashButtonStyle(compact: true))
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .frame(maxWidth: .infinity, minHeight: 58, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Dash.canvas.opacity(0.55)))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Dash.hairline))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Preview")
    }

    private func previewIcon(_ name: String, color: Color) -> some View {
        Image(systemName: name)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(color)
            .frame(width: 28, height: 28)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(color.opacity(0.14)))
            .accessibilityHidden(true)
    }

    private var rangeText: String {
        let calendar = Calendar.current
        if calendar.isDate(from, inSameDayAs: through) {
            return from.formatted(.dateTime.month(.abbreviated).day())
        }
        let sameYear = calendar.component(.year, from: from) == calendar.component(.year, from: through)
        let start = sameYear ? from.formatted(.dateTime.month(.abbreviated).day()) : from.formatted(.dateTime.month(.abbreviated).day().year())
        return "\(start) – \(through.formatted(.dateTime.month(.abbreviated).day()))"
    }

    private func loadPreview(_ key: PreviewKey?) async {
        guard let key else {
            preview = .idle
            return
        }
        preview = .loading(key)
        // Typing in the title field shouldn't count on every keystroke.
        try? await Task.sleep(for: .milliseconds(250))
        guard !Task.isCancelled else { return }
        do {
            let result = try await tracking.previewCategoryChanges(
                field: key.field, pattern: key.pattern, categoryID: key.categoryID, from: key.from, through: key.through
            )
            guard !Task.isCancelled, previewKey == key else { return }
            preview = .ready(key, result)
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, previewKey == key else { return }
            preview = .failed(key, error.localizedDescription)
        }
    }

    // MARK: Footer

    private var footer: some View {
        HStack(spacing: 8) {
            if scope == .rule, let target, let pattern {
                Button("Rule options…") {
                    let draft = RuleDraft(
                        ruleID: nil, name: ruleName(target, pattern: pattern), field: target.field,
                        pattern: pattern, categoryID: category?.id ?? request.currentCategory?.id ?? "", isEnabled: true
                    )
                    dismiss()
                    DispatchQueue.main.async { editRule(draft) }
                }
                .buttonStyle(DashButtonStyle(kind: .quiet))
                .disabled(isSaving)
                .help("Open the rule editor for a name and more ways to match")
                .padding(.leading, -12)
            }
            Spacer()
            Button("Cancel") { dismiss() }
                .buttonStyle(DashButtonStyle())
                .keyboardShortcut(.cancelAction)
                .disabled(isSaving)
            Button(action: apply) {
                if isSaving {
                    ProgressView().controlSize(.small).frame(minWidth: 60)
                } else {
                    Text(applyTitle)
                }
            }
            .buttonStyle(DashButtonStyle(kind: .primary))
            .keyboardShortcut(.defaultAction)
            .disabled(!canApply)
        }
    }

    private func ruleName(_ target: CategoryMatchTarget, pattern: String) -> String {
        let name: String
        switch target.field {
        case .bundleIdentifier, .appName: name = request.appName
        case .domain, .exactDomain: name = pattern
        case .appBundleWithoutWebsite, .appNameWithoutWebsite: name = "\(request.appName) outside websites"
        case .windowTitle: name = "Title: \(pattern)"
        }
        return String(name.prefix(80))
    }

    private func apply() {
        guard canApply, let category else { return }
        let scope = self.scope
        let target = self.target
        let pattern = self.pattern
        let preview = freshPreview
        isSaving = true
        error = nil
        Task {
            defer { isSaving = false }
            do {
                switch scope {
                case .visit:
                    guard let visit = request.visit else { return }
                    try await tracking.moveVisit(id: visit.recordID, categoryID: category.id)
                case .rule:
                    guard let target, let pattern else { return }
                    try await tracking.saveCategoryRule(
                        name: ruleName(target, pattern: pattern), field: target.field,
                        pattern: pattern, categoryID: category.id
                    )
                case .past:
                    guard let preview else { return }
                    try await tracking.applyCategoryChanges(preview)
                }
                dismiss()
            } catch {
                self.error = error.localizedDescription
                // A failed bulk change may mean the visits moved since the preview; count again.
                if scope == .past { previewGeneration &+= 1 }
            }
        }
    }
}

// MARK: - Choice row

/// A radio-style choice with a title, an explanation, an optional trailing detail, and
/// content shown under it while selected.
private struct ChoiceRow<Accessory: View, Expanded: View>: View {
    let title: String
    let detail: String?
    let isSelected: Bool
    var isWarning = false
    let select: () -> Void
    @ViewBuilder var accessory: Accessory
    @ViewBuilder var expanded: Expanded
    @State private var hovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 10) {
                radio
                    .padding(.top, 1)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 8) {
                        Text(title)
                            .font(DashFont.bodyStrong)
                            .foregroundStyle(Dash.textPrimary)
                            .lineLimit(1)
                        accessory
                        Spacer(minLength: 0)
                    }
                    if let detail {
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        if isWarning {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 9))
                                .foregroundStyle(Dash.warning)
                                .accessibilityHidden(true)
                        }
                        Text(detail)
                            .font(DashFont.caption)
                            .foregroundStyle(isWarning ? Dash.warning.opacity(0.9) : Dash.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    }
                }
            }
            .contentShape(Rectangle())
            .onTapGesture(perform: select)
            expanded
                .padding(.leading, 26)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(isSelected ? Dash.accent.opacity(0.08) : (hovering ? Dash.fieldHover : Dash.field))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(isSelected ? Dash.accent.opacity(0.55) : Dash.hairline)
        )
        .onHover { hovering = $0 }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
        .accessibilityValue(detail ?? "")
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction(.default, select)
    }

    private var radio: some View {
        ZStack {
            Circle()
                .strokeBorder(isSelected ? Dash.accent : Dash.textTertiary, lineWidth: 1.5)
            if isSelected {
                Circle().fill(Dash.accent).padding(3.5)
            }
        }
        .frame(width: 15, height: 15)
        .accessibilityHidden(true)
    }
}
