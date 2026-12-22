import AppKit
import SwiftUI
import StryvCore

// MARK: - Rows and tiles

/// An app's initial, or a globe for a website, on its category's color.
struct UsageTile: View {
    let item: ActivityUsage
    var size: CGFloat = 20

    var body: some View {
        if item.id.isWebsite {
            Image(systemName: "globe")
                .font(.system(size: size * 0.5, weight: .semibold))
                .foregroundStyle(item.category.color)
                .frame(width: size, height: size)
                .background(RoundedRectangle(cornerRadius: size * 0.28, style: .continuous).fill(item.category.color.opacity(0.16)))
                .accessibilityHidden(true)
        } else {
            AppInitial(name: item.name, color: item.category.color, size: size)
                .overlay(alignment: .bottomTrailing) {
                    if item.device == .phone { PhoneBadge(size: size) }
                }
        }
    }
}

extension ActivityUsage {
    /// The name as VoiceOver reads it, saying when the app was used on an iPhone.
    var spokenName: String { device == .phone ? "\(name), on iPhone" : name }
}

/// A small phone on a tile: this app was used on an iPhone or iPad, not on the Mac.
struct PhoneBadge: View {
    var size: CGFloat = 20

    var body: some View {
        let side = max(12, size * 0.6)
        Image(systemName: "iphone")
            .font(.system(size: side * 0.66, weight: .semibold))
            .foregroundStyle(Dash.textPrimary)
            .frame(width: side, height: side)
            .background(Circle().fill(Color(hex: 0x3A3A40)))
            .overlay(Circle().strokeBorder(Dash.canvas, lineWidth: 1.5))
            .offset(x: side * 0.35, y: side * 0.35)
            .help("Used on iPhone")
            .accessibilityHidden(true)
    }
}

/// One app or website with its time and a meter. Opens that item's sessions.
struct UsageRow: View {
    let item: ActivityUsage
    let maxSeconds: TimeInterval
    var isSelected = false
    var showsChevron = true
    /// A second line under the name, such as "Outside websites" for a browser.
    var caption: String?
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 5) {
                HStack(spacing: 8) {
                    UsageTile(item: item)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(item.name)
                            .font(isSelected ? DashFont.bodyStrong : DashFont.body)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        if let caption {
                            Text(caption)
                                .font(DashFont.caption)
                                .foregroundStyle(Dash.textTertiary)
                                .lineLimit(1)
                        }
                    }
                    Spacer(minLength: 8)
                    Text(DashFormat.duration(item.seconds))
                        .font(DashFont.body.monospacedDigit())
                        .foregroundStyle(isSelected ? Dash.textPrimary : Dash.textSecondary)
                    if showsChevron {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(Dash.textTertiary)
                            .opacity(hovering ? 1 : 0.45)
                            .accessibilityHidden(true)
                    }
                }
                GeometryReader { geometry in
                    Capsule()
                        .fill(item.category.color.opacity(0.7))
                        .frame(width: max(2, geometry.size.width * min(1, item.seconds / max(1, maxSeconds))))
                }
                .frame(height: 2)
                .padding(.leading, 28)
                .padding(.trailing, showsChevron ? 15 : 0)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(isSelected ? Color.white.opacity(0.08) : (hovering ? Color.white.opacity(0.04) : .clear))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(item.id.isWebsite ? "See each page and visit on \(item.name)" : "See each \(item.name) window and visit")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(caption.map { "\(item.spokenName), \($0)" } ?? item.spokenName)
        .accessibilityValue("\(DashFormat.spoken(item.seconds)), \(item.category.name)")
        .accessibilityHint("Shows each visit on this day")
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }
}

// MARK: - Browser: the day's apps and websites beside one item's sessions

/// Shown in place of the timeline when an app or website is opened from the day report.
/// Lists the same ranking as the report's Apps & Sites, so a row's time matches its detail.
struct UsageBrowser: View {
    let layout: DayLayout?
    let date: Date
    @Binding var selection: ActivityUsageID?
    let makeRule: (RuleDraft) -> Void
    let changeCategory: (CategoryChangeRequest) -> Void

    /// The last item shown, so a day without it can still say what's missing.
    @State private var lastShown: ActivityUsage?
    /// For a browser, show all of its time, websites included, instead of only the rest.
    @State private var includesSites = false

    /// The selection as the report counts it. A browser keeps only its time away from websites.
    private var reportItem: ActivityUsage? {
        guard let selection, let usage = layout?.usage else { return nil }
        return usage.combined.first { $0.id == selection } ?? usage.item(for: selection)
    }

    /// A browser's time away from websites beside all of its time, when the two differ.
    private var browserSplit: UsageBrowserSplit? {
        guard let reportItem, !reportItem.id.isWebsite,
              let whole = layout?.usage.item(for: reportItem.id),
              whole.sessions.count > reportItem.sessions.count else { return nil }
        return UsageBrowserSplit(outsideSites: reportItem, whole: whole)
    }

    private var item: ActivityUsage? {
        if includesSites, let browserSplit { return browserSplit.whole }
        return reportItem
    }

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            UsageListPanel(layout: layout, selection: $selection)
                .frame(width: 244)

            VStack(alignment: .leading, spacing: 14) {
                Button {
                    selection = nil
                } label: {
                    Label("Calendar", systemImage: "chevron.left")
                }
                .buttonStyle(DashButtonStyle(kind: .quiet, compact: true))
                .keyboardShortcut(.cancelAction)
                .help("Back to the calendar (Esc)")
                .accessibilityLabel("Back to the calendar")
                .padding(.leading, -8)

                if let layout, let item {
                    UsageDetail(
                        item: item, layout: layout, date: date, split: browserSplit, includesSites: $includesSites,
                        makeRule: makeRule, changeCategory: changeCategory
                    )
                    .id(item.id)
                } else {
                    missing
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .onAppear { if let item { lastShown = item } }
        .onChange(of: item?.id) { _, _ in if let item { lastShown = item } }
        // Each app opens on the time the report gave it.
        .onChange(of: selection) { _, _ in includesSites = false }
    }

    private var missing: some View {
        VStack(alignment: .leading, spacing: 6) {
            if layout == nil {
                Text("Loading…")
                    .font(DashFont.body)
                    .foregroundStyle(Dash.textSecondary)
            } else {
                Text(missingTitle)
                    .font(DashFont.section)
                Text("Pick something from the list, or go to another day.")
                    .font(DashFont.body)
                    .foregroundStyle(Dash.textSecondary)
            }
        }
        .padding(.top, 8)
    }

    private var missingTitle: String {
        let day = DashFormat.dayTitle(date)
        let name = lastShown.flatMap { $0.id == selection ? $0.name : nil }
        let when = Calendar.current.isDateInToday(date) || Calendar.current.isDateInYesterday(date) ? day.lowercased() : "on \(day)"
        if let name { return "No time in \(name) \(when)" }
        return "Nothing recorded \(when)"
    }
}

/// Every app and website of the day, ranked as in the report, with the open one selected. ↑ and ↓ move.
private struct UsageListPanel: View {
    let layout: DayLayout?
    @Binding var selection: ActivityUsageID?

    private var ordered: [ActivityUsage] {
        layout?.usage.combined ?? []
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        if let layout {
                            summary(layout)
                            rows(layout)
                            if layout.usage.combined.isEmpty {
                                Text("Nothing tracked on this day.")
                                    .font(DashFont.body)
                                    .foregroundStyle(Dash.textSecondary)
                                    .padding(.top, 6)
                            }
                        } else {
                            Text("Loading…")
                                .font(DashFont.body)
                                .foregroundStyle(Dash.textSecondary)
                        }
                    }
                    .padding(10)
                }
                .scrollIndicators(.automatic)
                .onAppear { if let selection { proxy.scrollTo(selection, anchor: .center) } }
                .onChange(of: selection) { _, next in
                    guard let next else { return }
                    withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo(next) }
                }
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .background(RoundedRectangle(cornerRadius: Dash.corner, style: .continuous).fill(Dash.surface))
        .overlay(RoundedRectangle(cornerRadius: Dash.corner, style: .continuous).strokeBorder(Dash.hairline))
        .clipShape(RoundedRectangle(cornerRadius: Dash.corner, style: .continuous))
        .padding(.bottom, 24)
        .background {
            // Arrow keys step through the list while it's on screen.
            Group {
                Button("Previous") { step(-1) }.keyboardShortcut(.upArrow, modifiers: [])
                Button("Next") { step(1) }.keyboardShortcut(.downArrow, modifiers: [])
            }
            .opacity(0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Apps and websites")
    }

    private func summary(_ layout: DayLayout) -> some View {
        let count = layout.usage.combined.count
        return Text("\(DashFormat.duration(layout.activeSeconds)) screen time · \(count) \(count == 1 ? "app or website" : "apps and websites")")
            .font(DashFont.caption)
            .foregroundStyle(Dash.textTertiary)
            .padding(.horizontal, 8)
            .padding(.top, 4)
            .padding(.bottom, 4)
    }

    @ViewBuilder
    private func rows(_ layout: DayLayout) -> some View {
        let items = layout.usage.combined
        if !items.isEmpty {
            Text("Apps & Sites")
                .font(DashFont.captionStrong)
                .foregroundStyle(Dash.textSecondary)
                .padding(.horizontal, 8)
                .padding(.top, 10)
                .padding(.bottom, 4)
                .accessibilityAddTraits(.isHeader)
            let maxSeconds = items.first?.seconds ?? 1
            ForEach(items) { item in
                UsageRow(
                    item: item, maxSeconds: maxSeconds, isSelected: selection == item.id, showsChevron: false,
                    caption: isOutsideSites(item, in: layout) ? "Outside websites" : nil
                ) {
                    selection = item.id
                }
                .id(item.id)
            }
        }
    }

    private func isOutsideSites(_ item: ActivityUsage, in layout: DayLayout) -> Bool {
        guard !item.id.isWebsite, let whole = layout.usage.item(for: item.id) else { return false }
        return whole.sessions.count > item.sessions.count
    }

    private func step(_ offset: Int) {
        let items = ordered
        guard !items.isEmpty else { return }
        guard let selection, let index = items.firstIndex(where: { $0.id == selection }) else {
            self.selection = items.first?.id
            return
        }
        let next = min(max(0, index + offset), items.count - 1)
        self.selection = items[next].id
    }
}

// MARK: - Detail

/// A browser's time away from websites, and all of its time.
struct UsageBrowserSplit {
    let outsideSites: ActivityUsage
    let whole: ActivityUsage
}

private struct UsageDetail: View {
    let item: ActivityUsage
    let layout: DayLayout
    let date: Date
    /// Set for a browser whose report row leaves out its websites.
    let split: UsageBrowserSplit?
    @Binding var includesSites: Bool
    let makeRule: (RuleDraft) -> Void
    let changeCategory: (CategoryChangeRequest) -> Void
    @Environment(\.revealsRowActions) private var revealsRowActions

    /// The page, window or single visit under the pointer, lit up on the strip.
    @State private var hovered: UsageHover?
    /// Pages or windows opened to show each visit.
    @State private var expanded: Set<ActivityUsageEntryID> = []

    private var longest: ActivitySession? {
        item.sessions.max { $0.duration < $1.duration }
    }

    /// The raw visits to light up on the strip, or nil to show them all at full strength.
    private var highlightedSessionIDs: Set<String>? {
        switch hovered {
        case .entry(let id):
            return item.entries.first { $0.id == id }.map { Set($0.sessions.map(\.id)) }
        case .visit(let id):
            return [id]
        case nil:
            return nil
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header
                if let split { scopePicker(split) }
                stats
                sessionsPanel
            }
            .padding(.bottom, 24)
        }
        .scrollIndicators(.automatic)
        .onAppear {
            if revealsRowActions, let group = item.entries.first(where: { $0.sessions.count > 1 }) {
                expanded.insert(group.id)
            }
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(alignment: .center, spacing: 12) {
            UsageTile(item: item, size: 40)
            VStack(alignment: .leading, spacing: 5) {
                Text(item.name)
                    .font(DashFont.title)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                    .accessibilityAddTraits(.isHeader)
                HStack(spacing: 8) {
                    CategoryChangeChip(category: item.category, title: categoryText) {
                        changeCategory(.usage(item, day: date))
                    }
                    .help(item.id.isWebsite ? "Change the category for \(item.name)" : "Change the category for \(item.name)")
                    Text(kindText)
                        .font(DashFont.caption)
                        .foregroundStyle(Dash.textSecondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .contain)
    }

    /// "Work", or "Mostly Work" when sessions landed in more than one category.
    private var categoryText: String {
        let ids = Set(item.sessions.map(\.category.id))
        return ids.count > 1 ? "Mostly \(item.category.name)" : item.category.name
    }

    private var kindText: String {
        if split != nil {
            return includesSites ? "Browser · websites included" : "Browser · outside websites"
        }
        if item.id.isWebsite {
            let browsers = Self.unique(item.sessions.map(\.appName))
            return browsers.isEmpty ? "Website" : "Website in \(browsers.formatted(.list(type: .and)))"
        }
        let sites = Set(item.sessions.compactMap { $0.domain?.isEmpty == false ? $0.domain : nil }).count
        if sites > 0 { return "App · \(sites) \(sites == 1 ? "website" : "websites")" }
        return "App"
    }

    /// For a browser: the time the report counts for it, or all of it with its websites.
    private func scopePicker(_ split: UsageBrowserSplit) -> some View {
        HStack(spacing: 2) {
            scopeOption(
                "Outside websites", seconds: split.outsideSites.seconds, isSelected: !includesSites,
                help: "Time in \(split.whole.name) that wasn't on a website, as counted in the daily report"
            ) { includesSites = false }
            scopeOption(
                "All of \(split.whole.name)", seconds: split.whole.seconds, isSelected: includesSites,
                help: "All time in \(split.whole.name), websites included. Websites also count on their own rows."
            ) { includesSites = true }
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Dash.field))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Dash.hairline))
        .fixedSize()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Browser time")
    }

    private func scopeOption(
        _ title: String, seconds: TimeInterval, isSelected: Bool, help: String, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Text(title)
                    .lineLimit(1)
                Text(DashFormat.duration(seconds))
                    .monospacedDigit()
                    .foregroundStyle(isSelected ? Dash.textSecondary : Dash.textTertiary)
            }
            .font(DashFont.captionStrong)
            .foregroundStyle(isSelected ? Dash.textPrimary : Dash.textSecondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(isSelected ? Color.white.opacity(0.1) : .clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityValue(DashFormat.spoken(seconds))
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }

    // MARK: Figures

    private var stats: some View {
        let isToday = Calendar.current.isDateInToday(date)
        let share = layout.activeSeconds > 0 ? DashFormat.percent(item.seconds / layout.activeSeconds) : "0%"
        let first = item.sessions.first
        let last = item.sessions.max { $0.endedAt < $1.endedAt }
        return HStack(spacing: 0) {
            stat("Total", systemImage: "sum", value: DashFormat.duration(item.seconds),
                 detail: "\(share) of screen time")
            divider
            stat("First used", systemImage: "arrow.right.to.line", value: DashFormat.time(item.firstUsed),
                 detail: first.map { "for \(DashFormat.duration($0.duration))" } ?? " ")
            divider
            stat("Last used", systemImage: "arrow.left.to.line", value: DashFormat.time(item.lastUsed),
                 detail: (isToday ? Self.ago(item.lastUsed) : nil) ?? last.map { "for \(DashFormat.duration($0.duration))" } ?? " ")
            divider
            stat("Visits", systemImage: "list.bullet", value: "\(item.sessions.count)",
                 detail: longest.map { "Longest \(DashFormat.duration($0.duration))" } ?? " ")
        }
        .padding(.vertical, 14)
        .fixedSize(horizontal: false, vertical: true)
        .background(RoundedRectangle(cornerRadius: Dash.corner, style: .continuous).fill(Dash.surface))
        .overlay(RoundedRectangle(cornerRadius: Dash.corner, style: .continuous).strokeBorder(Dash.hairline))
    }

    private var divider: some View {
        DashHairline(vertical: true).padding(.vertical, 2)
    }

    private func stat(_ title: String, systemImage: String, value: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                Image(systemName: systemImage).font(.system(size: 10, weight: .medium))
                Text(title)
            }
            .font(DashFont.caption)
            .foregroundStyle(Dash.textSecondary)
            .lineLimit(1)
            Text(value)
                .font(DashFont.figure(20))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(detail)
                .font(DashFont.caption)
                .foregroundStyle(Dash.textTertiary)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 14)
        .accessibilityElement(children: .combine)
    }

    // MARK: Pages and windows

    private var sessionsPanel: some View {
        DashPanel {
            VStack(alignment: .leading, spacing: 14) {
                PanelHeader(title: listTitle, systemImage: item.id.isWebsite ? "doc.text" : "macwindow") {
                    Text(countText)
                        .font(DashFont.caption.monospacedDigit())
                        .foregroundStyle(Dash.textTertiary)
                        .lineLimit(1)
                }
                UsageStrip(item: item, layout: layout, date: date, highlightedSessionIDs: highlightedSessionIDs)
                DashHairline()
                // Entries come longest first, so every meter shares the top entry's scale.
                let maxSeconds = max(1, item.entries.first?.seconds ?? 1)
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(item.entries) { entry in
                        UsageEntryRow(
                            entry: entry,
                            item: item,
                            maxSeconds: maxSeconds,
                            isExpanded: expanded.contains(entry.id),
                            hovered: hovered,
                            toggle: { toggle(entry.id) },
                            hover: setHover,
                            makeRule: makeRule,
                            changeCategory: changeCategory,
                            ongoingSessionID: layout.ongoingSessionID,
                            day: layout.dayStart
                        )
                    }
                }
                .padding(.horizontal, -8)
                Text(footnote)
                    .font(DashFont.caption)
                    .foregroundStyle(Dash.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// "Pages" for a website, "Windows" for an app, or "Activity" for an app that never showed a title.
    private var listTitle: String {
        if item.id.isWebsite { return "Pages" }
        return item.entries.contains { $0.title != nil } ? "Windows" : "Activity"
    }

    /// "4 pages · 9 visits", or just "3 visits" when nothing had a title to group by.
    private var countText: String {
        let visits = Self.count(item.sessions.count, "visit")
        let titledEntries = item.entries.lazy.filter { $0.title != nil }.count
        guard titledEntries > 0 else { return visits }
        let noun = item.id.isWebsite ? "page" : "window"
        return "\(Self.count(titledEntries, noun)) · \(visits)"
    }

    private var footnote: String {
        let recorded = item.id.isWebsite
            ? "Stryv records the site's domain and the page title your browser shows, when there is one."
            : "Stryv records the window title the app shows, when there is one."
        let change = " Point at a page, window or visit to change its category."
        guard item.entries.contains(where: { $0.sessions.count > 1 }) else { return recorded + change }
        return recorded + " Open a page or window to see its visits." + change
    }

    private func toggle(_ id: ActivityUsageEntryID) {
        withAnimation(.easeOut(duration: 0.15)) {
            if expanded.remove(id) == nil { expanded.insert(id) }
        }
    }

    private func setHover(_ target: UsageHover, _ inside: Bool) {
        if inside { hovered = target } else if hovered == target { hovered = nil }
    }

    // MARK: Helpers

    static func unique(_ values: [String]) -> [String] {
        var seen = Set<String>()
        return values.filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    /// "1 visit", "3 visits".
    static func count(_ value: Int, _ noun: String) -> String {
        "\(value) \(value == 1 ? noun : noun + "s")"
    }

    /// "Just now" or "12m ago". Nil for a time that hasn't happened yet, like demo data.
    static func ago(_ date: Date) -> String? {
        let seconds = Date().timeIntervalSince(date)
        guard seconds >= 0 else { return nil }
        if seconds < 60 { return "Just now" }
        return "\(DashFormat.duration(seconds)) ago"
    }
}

/// The day's active span with each of this item's visits in color over everything else, faint.
private struct UsageStrip: View {
    let item: ActivityUsage
    let layout: DayLayout
    let date: Date
    /// Visits to keep bright while the rest dim. Nil shows every visit at full strength.
    let highlightedSessionIDs: Set<String>?

    private var isToday: Bool { Calendar.current.isDateInToday(date) }

    /// Whole hours from the first to the last activity of the day, at least six.
    private var span: (start: Date, end: Date) {
        let calendar = Calendar.current
        let firstActivity = min(layout.blocks.first?.start ?? item.firstUsed, item.firstUsed)
        var lastActivity = max(layout.blocks.last?.end ?? item.lastUsed, item.lastUsed)
        if isToday { lastActivity = max(lastActivity, min(Date(), layout.dayEnd)) }
        let startHour = calendar.dateInterval(of: .hour, for: max(firstActivity, layout.dayStart))?.start ?? layout.dayStart
        var end = calendar.dateInterval(of: .hour, for: min(lastActivity, layout.dayEnd))?.end ?? layout.dayEnd
        end = min(end, layout.dayEnd)
        var start = startHour
        if end.timeIntervalSince(start) < 6 * 3600 {
            end = min(layout.dayEnd, start.addingTimeInterval(6 * 3600))
            start = max(layout.dayStart, end.addingTimeInterval(-6 * 3600))
        }
        return (start, end)
    }

    var body: some View {
        let span = self.span
        let length = max(1, span.end.timeIntervalSince(span.start))
        VStack(spacing: 6) {
            GeometryReader { geometry in
                let width = geometry.size.width
                let x = { (date: Date) in CGFloat(max(0, min(1, date.timeIntervalSince(span.start) / length))) * width }
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(Color.white.opacity(0.04))
                    ForEach(layout.blocks) { block in
                        Rectangle()
                            .fill(Color.white.opacity(0.09))
                            .frame(width: max(1, x(block.end) - x(block.start)))
                            .offset(x: x(block.start))
                    }
                    ForEach(item.sessions) { session in
                        Rectangle()
                            .fill(session.category.color)
                            .opacity(highlightedSessionIDs.map { $0.contains(session.id) } ?? true ? 1 : 0.3)
                            .frame(width: max(2, x(session.endedAt) - x(session.startedAt)))
                            .offset(x: x(session.startedAt))
                    }
                    if isToday {
                        TimelineView(.everyMinute) { context in
                            if context.date < span.end {
                                Rectangle()
                                    .fill(Color.white.opacity(0.9))
                                    .frame(width: 1.5)
                                    .offset(x: x(context.date))
                            }
                        }
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
            }
            .frame(height: 22)

            GeometryReader { geometry in
                let width = geometry.size.width
                let hours = Int((length / 3600).rounded())
                let stepHours = max(1, Int((Double(hours) / 4).rounded(.up)))
                let startHour = Calendar.current.component(.hour, from: span.start)
                ZStack(alignment: .topLeading) {
                    ForEach(Array(stride(from: 0, to: hours, by: stepHours)), id: \.self) { offset in
                        let position = CGFloat(Double(offset) / Double(max(1, hours))) * width
                        if position < width - 36 {
                            Text(DashFormat.hourLabel(startHour + offset))
                                .font(DashFont.caption.monospacedDigit())
                                .foregroundStyle(Dash.textTertiary)
                                .fixedSize()
                                .offset(x: position)
                        }
                    }
                }
            }
            .frame(height: 14)
        }
        .accessibilityElement()
        .accessibilityLabel("\(item.name) through the day")
        .accessibilityValue("\(UsageDetail.count(item.sessions.count, "visit")) between \(DashFormat.time(item.firstUsed)) and \(DashFormat.time(item.lastUsed))")
    }
}


/// What the pointer is over in the list: a whole page or window, or one of its visits.
private enum UsageHover: Hashable {
    case entry(ActivityUsageEntryID)
    case visit(String)
}

/// One page or window with its total time. When it was visited more than once, it opens to
/// list each visit with its own time range.
private struct UsageEntryRow: View {
    let entry: ActivityUsageEntry
    let item: ActivityUsage
    let maxSeconds: TimeInterval
    let isExpanded: Bool
    let hovered: UsageHover?
    let toggle: () -> Void
    let hover: (UsageHover, Bool) -> Void
    let makeRule: (RuleDraft) -> Void
    let changeCategory: (CategoryChangeRequest) -> Void
    let ongoingSessionID: String?
    let day: Date
    @Environment(\.revealsRowActions) private var revealsRowActions

    @State private var showsAllVisits = false
    private static let visitLimit = 12

    private var isGroup: Bool { entry.sessions.count > 1 }
    private var isHighlighted: Bool { hovered == .entry(entry.id) }

    /// A single visit moves on its own; a page or window with several visits changes by matching.
    private var request: CategoryChangeRequest? {
        if isGroup { return .entry(entry, in: item, day: day) }
        let session = entry.sessions[0]
        return .visit(session, isOngoing: session.id == ongoingSessionID, day: day)
    }

    private var title: String {
        entry.title ?? (item.id.isWebsite ? "No page title recorded" : "No window title recorded")
    }

    private var visitCount: String { UsageDetail.count(entry.sessions.count, "visit") }

    /// When it happened for a group, then the browser for a website or the site for an app,
    /// and the category when it counted somewhere other than the item's main category.
    private var context: String? {
        var parts: [String] = []
        if isGroup {
            parts.append("Between \(DashFormat.time(entry.firstUsed)) and \(DashFormat.time(entry.lastUsed))")
        }
        if item.id.isWebsite {
            let browsers = UsageDetail.unique(entry.sessions.map(\.appName))
            if !browsers.isEmpty { parts.append("in \(browsers.formatted(.list(type: .and)))") }
        } else if let domain = entry.domain, !domain.isEmpty {
            parts.append(domain)
        }
        if entry.category.id != item.category.id { parts.append(entry.category.name) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if isGroup {
                Button(action: toggle) { summary }
                    .buttonStyle(.plain)
                    .help(isExpanded ? "Hide each visit" : "Show each visit")
                    .overlay(alignment: .trailing) { changeChip }
                    .onHover { hover(.entry(entry.id), $0) }
                if isExpanded { visits }
            } else {
                summary
                    .overlay(alignment: .trailing) { changeChip }
                    .onHover { hover(.entry(entry.id), $0) }
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(isGroup && isExpanded ? Color.white.opacity(0.025) : .clear)
        )
    }

    /// Shown over the end of the title while the row is under the pointer. Kept outside the
    /// disclosure button so its click isn't taken as a toggle.
    @ViewBuilder
    private var changeChip: some View {
        if let request, isHighlighted || (revealsRowActions && entry.id == item.entries.first?.id) {
            let isSplit = Set(entry.sessions.map(\.category.id)).count > 1
            CategoryChangeChip(category: isSplit ? nil : entry.category) { changeCategory(request) }
                .shadow(color: .black.opacity(0.35), radius: 6)
                // Clear of the duration meter and the row's padding.
                .padding(.trailing, 8 + 44 + 12)
        }
    }

    // MARK: Summary

    private var summary: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            leading
                .frame(width: 128, alignment: .leading)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(DashFont.body)
                    .foregroundStyle(entry.title == nil ? Dash.textTertiary : Dash.textPrimary)
                    .lineLimit(2)
                    .modifier(SelectableUnless(disabled: isGroup))
                if let context {
                    HStack(spacing: 5) {
                        if entry.category.id != item.category.id {
                            CategorySwatch(color: entry.category.color, size: 7)
                        }
                        Text(context)
                            .font(DashFont.caption)
                            .foregroundStyle(Dash.textSecondary)
                            .lineLimit(2)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            UsageDurationMeter(seconds: entry.seconds, maxSeconds: maxSeconds, color: entry.category.color)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 9)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(isHighlighted ? Color.white.opacity(0.04) : .clear)
        )
        .contentShape(Rectangle())
        .contextMenu {
            if let request {
                Button(isGroup ? "Change Category for All Visits…" : "Change Category…") { changeCategory(request) }
                Divider()
            }
            UsageRuleMenu(sessions: entry.sessions, title: entry.title, makeRule: makeRule)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(spokenValue)
        .accessibilityHint(isGroup ? (isExpanded ? "Hides each visit" : "Shows each visit") : "")
        .accessibilityAddTraits(isGroup ? .isButton : [])
        .accessibilityAction(named: "Change category") { if let request { changeCategory(request) } }
        .accessibilityAction(named: "Make a rule for \(entry.sessions[0].appName)") {
            makeRule(.from(entry.sessions[0], field: .appName))
        }
    }

    /// The visit's time range, or a disclosure with the visit count for a group.
    @ViewBuilder
    private var leading: some View {
        if isGroup {
            HStack(spacing: 5) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(Dash.textTertiary)
                    .rotationEffect(.degrees(isExpanded ? 90 : 0))
                    .frame(width: 9)
                    .accessibilityHidden(true)
                Text(visitCount)
                    .font(DashFont.captionStrong.monospacedDigit())
                    .foregroundStyle(Dash.textSecondary)
            }
        } else {
            Text(DashFormat.range(entry.sessions[0].startedAt, entry.sessions[0].endedAt))
                .font(DashFont.caption.monospacedDigit())
                .foregroundStyle(Dash.textSecondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
    }

    private var spokenValue: String {
        var parts: [String] = []
        if isGroup {
            parts.append("\(visitCount), \(DashFormat.spoken(entry.seconds)) in all")
        } else {
            let session = entry.sessions[0]
            parts.append("\(DashFormat.time(session.startedAt)) to \(DashFormat.time(session.endedAt))")
            parts.append(DashFormat.spoken(entry.seconds))
        }
        if let context { parts.append(context) }
        if isGroup { parts.append(isExpanded ? "expanded" : "collapsed") }
        return parts.joined(separator: ", ")
    }

    // MARK: Visits

    private var visits: some View {
        let all = entry.sessions
        let shown = showsAllVisits ? all[...] : all.prefix(Self.visitLimit)
        let hidden = all.count - shown.count
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(shown.enumerated()), id: \.element.id) { index, session in
                UsageVisitRow(
                    session: session,
                    number: index + 1,
                    entry: entry,
                    item: item,
                    maxSeconds: maxSeconds,
                    isHighlighted: hovered == .visit(session.id),
                    hover: hover,
                    makeRule: makeRule,
                    request: .visit(session, isOngoing: session.id == ongoingSessionID, day: day),
                    revealsAction: revealsRowActions && index == 0,
                    changeCategory: changeCategory
                )
            }
            if hidden > 0 {
                Button("Show \(UsageDetail.count(hidden, "more visit"))") { showsAllVisits = true }
                    .buttonStyle(DashButtonStyle(kind: .quiet, compact: true))
                    .padding(.leading, 6)
                    .padding(.vertical, 4)
            }
        }
        .padding(.leading, 14)
        .padding(.bottom, 4)
        .overlay(alignment: .leading) {
            // A guide under the disclosure ties each visit to its page or window.
            Rectangle()
                .fill(Dash.hairline)
                .frame(width: 1)
                .padding(.leading, 12)
                .padding(.vertical, 6)
                .accessibilityHidden(true)
        }
    }
}

/// One visit inside a page or window: when it ran and for how long.
private struct UsageVisitRow: View {
    let session: ActivitySession
    let number: Int
    let entry: ActivityUsageEntry
    let item: ActivityUsage
    let maxSeconds: TimeInterval
    let isHighlighted: Bool
    let hover: (UsageHover, Bool) -> Void
    let makeRule: (RuleDraft) -> Void
    let request: CategoryChangeRequest?
    var revealsAction = false
    let changeCategory: (CategoryChangeRequest) -> Void

    /// The browser for a website, and the category when this visit counted somewhere else.
    private var context: String? {
        var parts: [String] = []
        if item.id.isWebsite { parts.append("in \(session.appName)") }
        if session.category.id != entry.category.id { parts.append(session.category.name) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(DashFormat.range(session.startedAt, session.endedAt))
                .font(DashFont.caption.monospacedDigit())
                .foregroundStyle(Dash.textSecondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .frame(width: 114, alignment: .leading)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("Visit \(number)")
                    .font(DashFont.caption)
                    .foregroundStyle(Dash.textTertiary)
                if let context {
                    if session.category.id != entry.category.id {
                        CategorySwatch(color: session.category.color, size: 7)
                    }
                    Text(context)
                        .font(DashFont.caption)
                        .foregroundStyle(Dash.textSecondary)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .trailing) {
                if let request, isHighlighted || revealsAction {
                    CategoryChangeChip(category: session.category) { changeCategory(request) }
                        .shadow(color: .black.opacity(0.35), radius: 6)
                }
            }
            UsageDurationMeter(seconds: session.duration, maxSeconds: maxSeconds, color: session.category.color, isSecondary: true)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(isHighlighted ? Color.white.opacity(0.04) : .clear)
        )
        .contentShape(Rectangle())
        .onHover { hover(.visit(session.id), $0) }
        .contextMenu {
            if let request {
                Button("Change Category…") { changeCategory(request) }
                Divider()
            }
            UsageRuleMenu(sessions: [session], title: entry.title, makeRule: makeRule)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Visit \(number) of \(entry.sessions.count)")
        .accessibilityValue(spokenValue)
        .accessibilityAction(named: "Change category") { if let request { changeCategory(request) } }
        .accessibilityAction(named: "Make a rule for \(session.appName)") { makeRule(.from(session, field: .appName)) }
    }

    private var spokenValue: String {
        var parts = ["\(DashFormat.time(session.startedAt)) to \(DashFormat.time(session.endedAt))", DashFormat.spoken(session.duration)]
        if let context { parts.append(context) }
        return parts.joined(separator: ", ")
    }
}

/// A duration over a short meter on the shared scale of the list.
private struct UsageDurationMeter: View {
    let seconds: TimeInterval
    let maxSeconds: TimeInterval
    let color: Color
    var isSecondary = false

    var body: some View {
        VStack(alignment: .trailing, spacing: 5) {
            Text(DashFormat.duration(seconds))
                .font((isSecondary ? DashFont.caption : DashFont.body).monospacedDigit())
                .foregroundStyle(isSecondary ? Dash.textSecondary : Dash.textPrimary)
            GeometryReader { geometry in
                Capsule()
                    .fill(color.opacity(isSecondary ? 0.5 : 0.75))
                    .frame(width: max(2, geometry.size.width * min(1, seconds / max(1, maxSeconds))))
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .frame(width: 44, height: 2)
        }
    }
}

/// "Make a rule" for each app the visits ran in and for their site, plus copying the title.
private struct UsageRuleMenu: View {
    let sessions: [ActivitySession]
    let title: String?
    let makeRule: (RuleDraft) -> Void

    private var appSessions: [ActivitySession] {
        var seen = Set<String>()
        return sessions.filter { !$0.appName.isEmpty && seen.insert($0.appName).inserted }
    }

    var body: some View {
        ForEach(appSessions) { session in
            Button("Make a rule for \(session.appName)…") { makeRule(.from(session, field: .appName)) }
        }
        if let session = sessions.first(where: { $0.domain?.isEmpty == false }), let domain = session.domain {
            Button("Make a rule for \(domain)…") { makeRule(.from(session, field: .domain)) }
        }
        if let title {
            Divider()
            Button("Copy Title") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(title, forType: .string)
            }
        }
    }
}

/// Text selection, except inside a button where a drag to select would swallow the click.
private struct SelectableUnless: ViewModifier {
    let disabled: Bool

    func body(content: Content) -> some View {
        if disabled { content } else { content.textSelection(.enabled) }
    }
}

private extension ActivitySession {
    var duration: TimeInterval { endedAt.timeIntervalSince(startedAt) }
}
