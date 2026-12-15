import SwiftUI
import StryvCore

/// A place to sort apps and websites that nothing categorizes yet, most used first across all
/// recorded history, in the order the tracker ranks them. Pick a category on a row, then apply:
/// all of its uncategorized history moves there, and a rule sorts its new activity too.
struct UncategorizedReviewView: View {
    @EnvironmentObject private var tracking: TrackingModel

    private struct LoadKey: Equatable {
        let revision: Int
        let retry: Int
    }

    private struct Notice: Identifiable, Equatable {
        let id = UUID()
        let text: String
    }

    /// The loaded queue, kept on screen while it refreshes. Nil until the first load lands.
    @State private var items: [ActivityReviewItem]?
    @State private var loadError: String?
    @State private var retry = 0

    @State private var query = ""
    @FocusState private var searchFocused: Bool

    /// Category IDs picked per row, waiting for Apply. They survive refreshes, so the queue can
    /// update under a half-made choice without losing it.
    @State private var choices: [ActivityUsageID: String] = [:]
    /// The row Return applies and Escape cancels: the one picked last.
    @State private var activeID: ActivityUsageID?
    /// Rows whose change is being saved.
    @State private var applying: Set<ActivityUsageID> = []
    /// A failed apply, shown under its row with the choice kept.
    @State private var rowErrors: [ActivityUsageID: String] = [:]
    @State private var notice: Notice?

    private var destinations: [ActivityCategory] {
        tracking.categories.filter { $0.id != ActivityDefaults.breakID && $0.id != ActivityDefaults.uncategorizedID }
    }

    private var uncategorizedColor: Color {
        tracking.categories.first { $0.id == ActivityDefaults.uncategorizedID }?.color ?? Dash.textSecondary
    }

    private var trimmedQuery: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                SettingsPageHeader(
                    title: "Uncategorized",
                    subtitle: "Apps and sites ranked by uncategorized time. Apply a category to sort their uncategorized history and future visits."
                ) {
                    EmptyView()
                }

                if let notice {
                    NoticeBanner(text: notice.text) { self.notice = nil }
                        .transition(.opacity)
                }
                if let loadError, items?.isEmpty == false {
                    DashErrorBanner(message: "Couldn't refresh: \(loadError)") { self.loadError = nil }
                }

                toolbar
                content
            }
            .padding(.horizontal, 28)
            .padding(.top, 34)
            .padding(.bottom, 28)
            .frame(maxWidth: 880, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollIndicators(.automatic)
        .task(id: LoadKey(revision: tracking.revision, retry: retry)) {
            await load()
        }
        .task(id: notice?.id) {
            guard notice != nil else { return }
            try? await Task.sleep(for: .seconds(6))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.2)) { notice = nil }
        }
        .background {
            // ⌘F searches without a visible button.
            Button("Search") { searchFocused = true }
                .keyboardShortcut("f", modifiers: .command)
                .opacity(0)
                .frame(width: 0, height: 0)
                .accessibilityHidden(true)
        }
    }

    // MARK: Header

    private var toolbar: some View {
        HStack(spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Dash.textTertiary)
                    .accessibilityHidden(true)
                TextField("Search apps and sites", text: $query)
                    .textFieldStyle(.plain)
                    .font(DashFont.body)
                    .focused($searchFocused)
                    .onExitCommand { query = "" }
                if !query.isEmpty {
                    DashIconButton(systemImage: "xmark.circle.fill", label: "Clear search", size: 18) { query = "" }
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .frame(maxWidth: 300)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Dash.field))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(searchFocused ? Dash.accent.opacity(0.5) : Dash.hairline)
            )
            .help("Search (⌘F)")

            Spacer(minLength: 8)

            if let items, !items.isEmpty {
                Text(summary(items))
                    .font(DashFont.caption.monospacedDigit())
                    .foregroundStyle(Dash.textSecondary)
            }
        }
    }

    private func summary(_ items: [ActivityReviewItem]) -> String {
        let total = items.reduce(0) { $0 + $1.seconds }
        let count = items.count == 1 ? "1 app or site" : "\(items.count) apps and sites"
        return "\(count) · \(DashFormat.duration(total))"
    }

    // MARK: Content

    @ViewBuilder
    private var content: some View {
        if let items {
            if items.isEmpty {
                if let loadError {
                    errorState(loadError)
                } else {
                    emptyState
                }
            } else {
                let shown = filtered(items)
                if shown.isEmpty {
                    noResultsState
                } else {
                    queue(shown, maxSeconds: items.first?.seconds ?? 1)
                }
            }
        } else if let loadError {
            errorState(loadError)
        } else {
            loadingState
        }
    }

    private func filtered(_ items: [ActivityReviewItem]) -> [ActivityReviewItem] {
        let query = trimmedQuery
        guard !query.isEmpty else { return items }
        return items.filter { item in
            item.name.localizedCaseInsensitiveContains(query) || Self.key(item.id).localizedCaseInsensitiveContains(query)
        }
    }

    private func queue(_ items: [ActivityReviewItem], maxSeconds: TimeInterval) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Text("App or site").frame(maxWidth: .infinity, alignment: .leading)
                Text("Time").frame(width: 118, alignment: .leading)
                Text("Move to").frame(width: 176, alignment: .leading)
            }
            .font(DashFont.captionStrong)
            .foregroundStyle(Dash.textTertiary)
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .accessibilityHidden(true)

            DashHairline()

            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                if index > 0 { DashHairline().padding(.leading, 14) }
                ReviewRow(
                    item: item,
                    maxSeconds: maxSeconds,
                    tileColor: uncategorizedColor,
                    categories: destinations,
                    chosenID: choices[item.id],
                    isActive: activeID == item.id,
                    isApplying: applying.contains(item.id),
                    error: rowErrors[item.id],
                    choose: { categoryID in choose(categoryID, for: item) },
                    cancel: { cancel(item.id) },
                    apply: { apply(item) }
                )
            }
        }
        .background(RoundedRectangle(cornerRadius: Dash.corner, style: .continuous).fill(Dash.surface))
        .overlay(RoundedRectangle(cornerRadius: Dash.corner, style: .continuous).strokeBorder(Dash.hairline))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Uncategorized apps and sites")
    }

    private var loadingState: some View {
        DashPanel {
            HStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text("Finding uncategorized apps and sites…")
                    .font(DashFont.body)
                    .foregroundStyle(Dash.textSecondary)
            }
            .frame(maxWidth: .infinity, minHeight: 120)
        }
    }

    private var emptyState: some View {
        StatePanel(
            systemImage: "checkmark.circle.fill",
            tint: Dash.positive,
            title: "All sorted",
            message: "Everything you've used has a category. New apps and sites show up here as you use them."
        ) {
            EmptyView()
        }
    }

    private var noResultsState: some View {
        StatePanel(
            systemImage: "magnifyingglass",
            tint: Dash.textSecondary,
            title: "No matches",
            message: "No uncategorized app or site matches “\(trimmedQuery)”."
        ) {
            Button("Clear search") { query = "" }
                .buttonStyle(DashButtonStyle(compact: true))
        }
    }

    private func errorState(_ message: String) -> some View {
        StatePanel(
            systemImage: "exclamationmark.triangle.fill",
            tint: Color(hex: 0xFF7A6B),
            title: "Couldn't load uncategorized activity",
            message: message
        ) {
            Button("Try again") {
                loadError = nil
                retry &+= 1
            }
            .buttonStyle(DashButtonStyle(compact: true))
        }
    }

    // MARK: Loading

    /// Loads the queue. A refresh waits briefly, since tracking updates arrive in bursts, and
    /// keeps the current rows until it lands. A newer load cancels this one.
    private func load() async {
        let isRefresh = items != nil
        if isRefresh {
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
        } else {
            loadError = nil
        }
        do {
            // Already ranked by total uncategorized time; shown in that order.
            let result = try await tracking.uncategorizedItems()
            guard !Task.isCancelled else { return }
            items = result
            loadError = nil
            prune()
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled else { return }
            if !isRefresh { items = nil }
            loadError = error.localizedDescription
        }
    }

    /// Drops picks for rows that left the queue, unless they're still being saved.
    private func prune() {
        let present = Set((items ?? []).map(\.id))
        for id in choices.keys where !present.contains(id) && !applying.contains(id) {
            choices[id] = nil
            rowErrors[id] = nil
        }
        if let activeID, choices[activeID] == nil { self.activeID = nil }
    }

    // MARK: Actions

    private func choose(_ categoryID: String, for item: ActivityReviewItem) {
        guard item.canSaveRule else { return }
        choices[item.id] = categoryID
        rowErrors[item.id] = nil
        activeID = item.id
    }

    private func cancel(_ id: ActivityUsageID) {
        guard !applying.contains(id) else { return }
        choices[id] = nil
        rowErrors[id] = nil
        if activeID == id { activeID = nil }
    }

    /// Moves one row's whole uncategorized history to its pick and saves a rule for new
    /// activity. The item and category are fixed when Apply is pressed, so a refresh while it
    /// saves can't redirect it.
    private func apply(_ item: ActivityReviewItem) {
        guard item.canSaveRule, let categoryID = choices[item.id], !applying.contains(item.id),
              let category = destinations.first(where: { $0.id == categoryID }) else { return }
        let id = item.id
        applying.insert(id)
        rowErrors[id] = nil
        Task { @MainActor in
            defer { applying.remove(id) }
            do {
                let moved = try tracking.categorizeReviewItem(item, as: category.id)
                choices[id] = nil
                if activeID == id { activeID = nil }
                withAnimation(.easeOut(duration: 0.2)) {
                    items?.removeAll { $0.id == id }
                    notice = Notice(text: Self.successText(name: item.name, category: category.name, moved: moved))
                }
            } catch {
                rowErrors[id] = error.localizedDescription
            }
        }
    }

    static func successText(name: String, category: String, moved: Int) -> String {
        if moved == 0 { return "Saved a rule to count new \(name) activity as \(category)." }
        let visits = moved == 1 ? "1 visit" : "\(moved) visits"
        return "Moved \(visits) of \(name) to \(category). New \(name) activity counts as \(category) too."
    }

    /// The bundle identifier or host behind an item, for search.
    static func key(_ id: ActivityUsageID) -> String {
        switch id {
        case .appBundle(let bundle): bundle
        case .appName(let name): name
        case .website(let host): host
        }
    }
}

// MARK: - Row

/// One app or website: what it is, how much time it has, and a category menu. Picking a
/// category opens a confirm line with Apply. A row no rule can match reliably can't be sorted
/// here, so it shows that in place of the menu.
private struct ReviewRow: View {
    let item: ActivityReviewItem
    let maxSeconds: TimeInterval
    let tileColor: Color
    let categories: [ActivityCategory]
    let chosenID: String?
    let isActive: Bool
    let isApplying: Bool
    let error: String?
    let choose: (String) -> Void
    let cancel: () -> Void
    let apply: () -> Void
    @State private var hovering = false

    private var chosen: ActivityCategory? {
        chosenID.flatMap { id in categories.first { $0.id == id } }
    }

    /// A browser's row that holds only its time away from websites.
    private var isOutsideSites: Bool {
        if case .appBundle(let bundle) = item.id { return ActivityBrowser.isBrowser(bundleIdentifier: bundle) }
        return false
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                identity
                    .frame(maxWidth: .infinity, alignment: .leading)
                time
                    .frame(width: 118, alignment: .leading)
                Group {
                    if item.canSaveRule { categoryMenu } else { unsortable }
                }
                .frame(width: 176, alignment: .leading)
            }
            if let chosen {
                confirm(chosen)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
            if let error {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: "exclamationmark.circle.fill")
                        .foregroundStyle(Color(hex: 0xFF7A6B))
                        .accessibilityHidden(true)
                    Text(error)
                        .foregroundStyle(Dash.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .font(DashFont.caption)
                .padding(.leading, 34)
                .accessibilityElement(children: .combine)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(rowBackground)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.15), value: chosenID)
        .accessibilityElement(children: .contain)
    }

    private var rowBackground: Color {
        if chosenID != nil { return Color.white.opacity(isActive ? 0.05 : 0.035) }
        return hovering && item.canSaveRule ? Color.white.opacity(0.025) : .clear
    }

    private var identity: some View {
        HStack(spacing: 10) {
            tile
            VStack(alignment: .leading, spacing: 2) {
                Text(item.name)
                    .font(DashFont.bodyStrong)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(caption)
                    .font(DashFont.caption)
                    .foregroundStyle(Dash.textTertiary)
                    .lineLimit(1)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(isOutsideSites ? "\(item.name), outside websites" : item.name)
        .accessibilityValue("\(DashFormat.spoken(item.seconds)), \(visitsText), last used \(lastUsedText)")
    }

    @ViewBuilder
    private var tile: some View {
        if item.id.isWebsite {
            Image(systemName: "globe")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(tileColor)
                .frame(width: 24, height: 24)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(tileColor.opacity(0.16)))
                .accessibilityHidden(true)
        } else {
            AppInitial(name: item.name, color: tileColor, size: 24)
        }
    }

    private var caption: String {
        var parts = [item.id.isWebsite ? "Website" : (isOutsideSites ? "App, outside websites" : "App")]
        parts.append(visitsText)
        parts.append("Last used \(lastUsedText)")
        return parts.joined(separator: " · ")
    }

    private var visitsText: String { item.visits == 1 ? "1 visit" : "\(item.visits) visits" }

    private var lastUsedText: String {
        let calendar = Calendar.current
        if calendar.isDateInToday(item.lastUsed) { return DashFormat.time(item.lastUsed) }
        if calendar.isDateInYesterday(item.lastUsed) { return "yesterday" }
        if calendar.isDate(item.lastUsed, equalTo: Date(), toGranularity: .year) {
            return item.lastUsed.formatted(.dateTime.month(.abbreviated).day())
        }
        return item.lastUsed.formatted(.dateTime.month(.abbreviated).day().year())
    }

    private var time: some View {
        HStack(spacing: 8) {
            Text(DashFormat.duration(item.seconds))
                .font(DashFont.body.monospacedDigit())
                .frame(width: 52, alignment: .leading)
            Capsule()
                .fill(Color.white.opacity(0.06))
                .frame(width: 52, height: 4)
                .overlay(alignment: .leading) {
                    Capsule()
                        .fill(tileColor.opacity(0.8))
                        .frame(width: max(3, 52 * min(1, item.seconds / max(1, maxSeconds))), height: 4)
                }
                .accessibilityHidden(true)
        }
    }

    /// Stands in for the menu when no rule can match the item, so nothing here can sort it.
    private var unsortable: some View {
        HStack(spacing: 7) {
            Image(systemName: "nosign")
                .font(.system(size: 10, weight: .semibold))
                .accessibilityHidden(true)
            Text("Can't sort here")
        }
        .font(DashFont.body)
        .foregroundStyle(Dash.textTertiary)
        .lineLimit(1)
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .frame(width: 168, alignment: .leading)
        .help("No rule can match \(item.name) reliably, so it can't be sorted from this page")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Category for \(item.name)")
        .accessibilityValue("Can't be sorted here. No rule can match it reliably.")
    }

    private var categoryMenu: some View {
        Menu {
            ForEach(categories) { category in
                Button {
                    choose(category.id)
                } label: {
                    Label {
                        Text(category.name)
                    } icon: {
                        Image(nsImage: CategoryPicker.swatchImage(category.colorHex))
                    }
                }
            }
        } label: {
            HStack(spacing: 7) {
                if let chosen {
                    CategorySwatch(color: chosen.color)
                    Text(chosen.name)
                        .foregroundStyle(Dash.textPrimary)
                } else {
                    Image(systemName: "tag")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Dash.textTertiary)
                        .accessibilityHidden(true)
                    Text("Choose category")
                        .foregroundStyle(Dash.textSecondary)
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(Dash.textTertiary)
                    .accessibilityHidden(true)
            }
            .font(DashFont.body)
            .lineLimit(1)
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .frame(width: 168, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(chosen == nil ? Dash.field : Dash.fieldHover))
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(chosen == nil ? Dash.hairline : (chosen?.color.opacity(0.45) ?? Dash.hairline))
            )
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .disabled(isApplying || categories.isEmpty)
        .help(categories.isEmpty ? "Add a category first" : "Choose where \(item.name) belongs")
        .accessibilityLabel("Category for \(item.name)")
        .accessibilityValue(chosen?.name ?? "None chosen")
    }

    private func confirm(_ category: ActivityCategory) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                HStack(spacing: 5) {
                    Text("Move \(visitsText) (\(DashFormat.duration(item.seconds))) to")
                        .foregroundStyle(Dash.textSecondary)
                    CategorySwatch(color: category.color, size: 8)
                    Text(category.name)
                        .fontWeight(.semibold)
                }
                .font(DashFont.body)
                .lineLimit(1)
                .accessibilityElement(children: .combine)

                Spacer(minLength: 8)

                Button("Cancel", action: cancel)
                    .buttonStyle(DashButtonStyle(kind: .quiet, compact: true))
                    .disabled(isApplying)
                    .modifier(ShortcutIf(isActive, .cancelAction))
                    .accessibilityLabel("Cancel moving \(item.name)")

                Button(action: apply) {
                    ZStack {
                        Text("Apply").opacity(isApplying ? 0 : 1)
                        if isApplying { ProgressView().controlSize(.mini) }
                    }
                    .frame(minWidth: 38)
                }
                .buttonStyle(DashButtonStyle(kind: .primary, compact: true))
                .disabled(isApplying)
                .modifier(ShortcutIf(isActive, .defaultAction))
                .help(isActive ? "Apply (Return)" : "Apply")
                .accessibilityLabel(isApplying ? "Applying" : "Apply: move \(item.name) to \(category.name)")
                .accessibilityHint("Moves all of its uncategorized history and sorts new activity there too")
            }
            Text("All of its uncategorized history moves to \(category.name), and a new rule sorts \(item.name) there from now on.")
                .font(DashFont.caption)
                .foregroundStyle(Dash.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.leading, 34)
    }
}

/// Gives the button a keyboard shortcut only on the active row, so Return and Escape act on
/// the pick made last.
private struct ShortcutIf: ViewModifier {
    let isOn: Bool
    let shortcut: KeyboardShortcut

    init(_ isOn: Bool, _ shortcut: KeyboardShortcut) {
        self.isOn = isOn
        self.shortcut = shortcut
    }

    func body(content: Content) -> some View {
        if isOn { content.keyboardShortcut(shortcut) } else { content }
    }
}

// MARK: - States

private struct StatePanel<Actions: View>: View {
    let systemImage: String
    let tint: Color
    let title: String
    let message: String
    @ViewBuilder var actions: Actions

    var body: some View {
        DashPanel(padding: 28) {
            VStack(spacing: 10) {
                Image(systemName: systemImage)
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(tint)
                    .accessibilityHidden(true)
                Text(title)
                    .font(DashFont.section)
                    .accessibilityAddTraits(.isHeader)
                Text(message)
                    .font(DashFont.body)
                    .foregroundStyle(Dash.textSecondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 420)
                actions
                    .padding(.top, 4)
            }
            .frame(maxWidth: .infinity)
        }
    }
}

/// A confirmation line after a change, with the same shape as the error banner.
private struct NoticeBanner: View {
    let text: String
    let dismiss: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(Dash.positive)
                .accessibilityHidden(true)
            Text(text)
                .font(DashFont.caption)
                .foregroundStyle(Dash.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            DashIconButton(systemImage: "xmark", label: "Dismiss", size: 20, action: dismiss)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Dash.positive.opacity(0.1)))
        .accessibilityElement(children: .combine)
    }
}
