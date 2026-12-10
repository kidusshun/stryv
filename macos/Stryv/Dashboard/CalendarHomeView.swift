import Charts
import SwiftUI
import StryvCore

/// Home: one day at a time. A header with day navigation, a band of headline figures, the
/// day's timeline, and the category breakdown beside it.
struct CalendarHomeView: View {
    @EnvironmentObject private var tracking: TrackingModel
    @EnvironmentObject private var navigation: DashboardNavigation

    @State private var layout: DayLayout?
    @State private var loadedDate: Date?
    @State private var loadError: String?
    @State private var focusedCategoryID: String?
    @State private var ruleDraft: RuleDraft?

    private struct LoadKey: Equatable {
        let date: Date
        let revision: Int
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
                .padding(.horizontal, 28)
                .padding(.top, 34)
                .padding(.bottom, 20)

            if let loadError {
                DashErrorBanner(message: loadError) { self.loadError = nil }
                    .padding(.horizontal, 28)
                    .padding(.bottom, 14)
            }

            if navigation.usageDetail != nil {
                UsageBrowser(
                    layout: layout, date: navigation.date, selection: $navigation.usageDetail,
                    makeRule: { ruleDraft = $0 }, changeCategory: changeCategory
                )
                .padding(.horizontal, 28)
                .frame(maxHeight: .infinity, alignment: .top)
            } else {
                report
            }
        }
        .task(id: LoadKey(date: navigation.date, revision: tracking.revision)) {
            await load()
        }
        .sheet(item: $ruleDraft) { draft in
            RuleEditorView(draft: draft)
                .environmentObject(tracking)
                .preferredColorScheme(.dark)
        }
        .sheet(item: $navigation.categoryChange) { request in
            CategoryChangeView(request: request) { ruleDraft = $0 }
                .environmentObject(tracking)
                .preferredColorScheme(.dark)
        }
        .modifier(DebugRowActions(navigation: navigation))
    }

    private func changeCategory(_ request: CategoryChangeRequest) {
        navigation.categoryChange = request
    }

    // MARK: Report

    /// The day's figures, timeline, categories, and top apps and websites.
    private var report: some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(spacing: 16) {
                StatsBand(layout: layout)
                TimelinePanel(
                    layout: layout,
                    isToday: Calendar.current.isDateInToday(navigation.date),
                    isLoading: layout == nil,
                    status: tracking.status,
                    selectedBlockID: $navigation.selectedBlockID,
                    focusedCategoryID: focusedCategoryID
                )
            }
            .frame(maxWidth: .infinity)

            ScrollView {
                VStack(spacing: 16) {
                    CategoryBreakdownPanel(layout: layout, focusedCategoryID: $focusedCategoryID)
                    DetailPanel(
                        layout: layout, selectedBlockID: $navigation.selectedBlockID, openUsage: openUsage,
                        makeRule: { ruleDraft = $0 }, changeCategory: changeCategory
                    )
                    DashPanel {
                        UsageReportList(
                            title: "Top websites",
                            systemImage: "globe",
                            items: layout?.usage.websites,
                            emptyText: tracking.status == .needsAccessibility
                                ? "Websites need Accessibility access."
                                : "Websites you visit will show up here.",
                            open: openUsage
                        )
                    }
                }
                .padding(.bottom, 24)
            }
            .scrollIndicators(.never)
            .frame(width: 320)
        }
        .padding(.horizontal, 28)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private func openUsage(_ id: ActivityUsageID) {
        navigation.usageDetail = id
    }

    // MARK: Header

    private var header: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(DashFormat.dayTitle(navigation.date))
                    .font(DashFont.title)
                    .accessibilityAddTraits(.isHeader)
                Text(DashFormat.daySubtitle(navigation.date))
                    .font(DashFont.body)
                    .foregroundStyle(Dash.textSecondary)
            }
            Spacer()
            DayNavigator(date: $navigation.date)
        }
    }

    // MARK: Loading

    private func load() async {
        let date = navigation.date
        if loadedDate != date {
            // A different day: clear stale state so nothing from yesterday is shown as today.
            layout = nil
            navigation.selectedBlockID = nil
            focusedCategoryID = nil
        }
        do {
            let day = try await tracking.day(for: date)
            guard !Task.isCancelled else { return }
            let next = DayLayout(day: day)
            layout = next
            loadedDate = date
            loadError = nil
            if let selectedBlockID = navigation.selectedBlockID, !next.blocks.contains(where: { $0.id == selectedBlockID }) {
                navigation.selectedBlockID = nil
            }
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled else { return }
            loadError = "Couldn't load this day. \(error.localizedDescription)"
            if layout == nil { layout = .empty(date) }
        }
    }
}

// MARK: - Day navigation

private struct DayNavigator: View {
    @Binding var date: Date
    @State private var showsPicker = false

    private var calendar: Calendar { .current }
    private var isToday: Bool { calendar.isDateInToday(date) }

    var body: some View {
        HStack(spacing: 6) {
            HStack(spacing: 0) {
                DashIconButton(systemImage: "chevron.left", label: "Previous day", size: 28) { step(-1) }
                    .keyboardShortcut("[", modifiers: .command)
                DashHairline(vertical: true).frame(height: 16)
                DashIconButton(systemImage: "chevron.right", label: "Next day", size: 28) { step(1) }
                    .keyboardShortcut("]", modifiers: .command)
                    .disabled(isToday)
            }
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Dash.field))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Dash.hairline))

            Button("Today") { date = calendar.startOfDay(for: Date()) }
                .buttonStyle(DashButtonStyle())
                .keyboardShortcut("t", modifiers: .command)
                .disabled(isToday)

            Button {
                showsPicker.toggle()
            } label: {
                Label("Pick a day", systemImage: "calendar")
                    .labelStyle(.iconOnly)
                    .font(.system(size: 12, weight: .semibold))
                    .frame(width: 14, height: 15)
            }
            .buttonStyle(DashButtonStyle())
            .help("Pick a day")
            .popover(isPresented: $showsPicker, arrowEdge: .bottom) {
                DatePicker(
                    "Day",
                    selection: Binding(
                        get: { date },
                        set: {
                            date = calendar.startOfDay(for: $0)
                            showsPicker = false
                        }
                    ),
                    in: ...Date(),
                    displayedComponents: .date
                )
                .datePickerStyle(.graphical)
                .labelsHidden()
                .padding(12)
                .preferredColorScheme(.dark)
            }
        }
    }

    private func step(_ days: Int) {
        guard let next = calendar.date(byAdding: .day, value: days, to: date) else { return }
        let start = calendar.startOfDay(for: next)
        if start <= calendar.startOfDay(for: Date()) { date = start }
    }
}

// MARK: - Headline figures

private struct StatsBand: View {
    let layout: DayLayout?

    var body: some View {
        HStack(spacing: 0) {
            stat(
                title: "Tracked",
                systemImage: "clock",
                value: layout.map { DashFormat.duration($0.trackedSeconds) } ?? "–",
                detail: layout.map { "\($0.sessionCount) sessions" } ?? " "
            )
            divider
            stat(
                title: "Top category",
                systemImage: "square.stack.3d.up",
                value: layout?.totals.first?.category.name ?? "–",
                detail: topCategoryDetail,
                swatch: layout?.totals.first?.category.color
            )
            divider
            stat(
                title: "Longest stretch",
                systemImage: "arrow.left.and.right",
                value: layout?.longest.map { DashFormat.duration($0.endedAt.timeIntervalSince($0.startedAt)) } ?? "–",
                detail: layout?.longest.map { "\($0.appName), \(DashFormat.time($0.startedAt))" } ?? " "
            )
            divider
            stat(
                title: "Top app",
                systemImage: "app",
                value: layout?.usage.apps.first?.name ?? "–",
                detail: layout?.usage.apps.first.map { DashFormat.duration($0.seconds) } ?? " "
            )
        }
        .padding(.vertical, 16)
        .fixedSize(horizontal: false, vertical: true)
        .background(RoundedRectangle(cornerRadius: Dash.corner, style: .continuous).fill(Dash.surface))
        .overlay(RoundedRectangle(cornerRadius: Dash.corner, style: .continuous).strokeBorder(Dash.hairline))
    }

    private var topCategoryDetail: String {
        guard let layout, let top = layout.totals.first, layout.trackedSeconds > 0 else { return " " }
        let share = Int((top.seconds / layout.trackedSeconds * 100).rounded())
        return "\(DashFormat.duration(top.seconds)) · \(share)%"
    }

    private var divider: some View {
        DashHairline(vertical: true).padding(.vertical, 2)
    }

    private func stat(title: String, systemImage: String, value: String, detail: String, swatch: Color? = nil) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(title, systemImage: systemImage)
                .font(DashFont.caption)
                .foregroundStyle(Dash.textSecondary)
                .labelStyle(StatLabelStyle())
            HStack(spacing: 7) {
                if let swatch { CategorySwatch(color: swatch, size: 10) }
                Text(value)
                    .font(DashFont.figure(22))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            Text(detail)
                .font(DashFont.caption)
                .foregroundStyle(Dash.textTertiary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 18)
        .accessibilityElement(children: .combine)
    }
}

private struct StatLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 5) {
            configuration.icon.font(.system(size: 10, weight: .medium))
            configuration.title
        }
    }
}

// MARK: - Category breakdown

private struct CategoryBreakdownPanel: View {
    let layout: DayLayout?
    @Binding var focusedCategoryID: String?

    var body: some View {
        DashPanel {
            VStack(alignment: .leading, spacing: 16) {
                PanelHeader(title: "Categories", systemImage: "chart.pie") {
                    if focusedCategoryID != nil {
                        Button("Show all") { focusedCategoryID = nil }
                            .buttonStyle(DashButtonStyle(kind: .quiet, compact: true))
                    }
                }

                if let layout, !layout.totals.isEmpty {
                    donut(layout)
                        .frame(height: 168)
                        .frame(maxWidth: .infinity)

                    VStack(spacing: 2) {
                        ForEach(layout.totals) { total in
                            row(total, of: layout.trackedSeconds)
                        }
                    }
                } else {
                    Text(layout == nil ? "Loading…" : "No tracked time on this day.")
                        .font(DashFont.body)
                        .foregroundStyle(Dash.textSecondary)
                        .frame(maxWidth: .infinity, minHeight: 80)
                }
            }
        }
    }

    private func donut(_ layout: DayLayout) -> some View {
        Chart(layout.totals) { total in
            SectorMark(
                angle: .value("Time", total.seconds),
                innerRadius: .ratio(0.7),
                angularInset: 1.5
            )
            .cornerRadius(3)
            .foregroundStyle(total.category.color)
            .opacity(focusedCategoryID == nil || focusedCategoryID == total.category.id ? 1 : 0.25)
        }
        .chartLegend(.hidden)
        .chartBackground { _ in
            VStack(spacing: 2) {
                Text(DashFormat.duration(focusedTotal(layout)?.seconds ?? layout.trackedSeconds))
                    .font(DashFont.figure(20))
                Text(focusedTotal(layout)?.category.name ?? "tracked")
                    .font(DashFont.caption)
                    .foregroundStyle(Dash.textSecondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: 110)
        }
        .accessibilityElement()
        .accessibilityLabel("Time by category")
        .accessibilityValue(layout.totals.map { "\($0.category.name) \(DashFormat.spoken($0.seconds))" }.joined(separator: ", "))
    }

    private func focusedTotal(_ layout: DayLayout) -> ActivityCategoryTotal? {
        guard let focusedCategoryID else { return nil }
        return layout.totals.first { $0.category.id == focusedCategoryID }
    }

    private func row(_ total: ActivityCategoryTotal, of tracked: TimeInterval) -> some View {
        let share = tracked > 0 ? total.seconds / tracked : 0
        let isFocused = focusedCategoryID == total.category.id
        return Button {
            focusedCategoryID = isFocused ? nil : total.category.id
        } label: {
            VStack(spacing: 6) {
                HStack(spacing: 8) {
                    CategorySwatch(color: total.category.color)
                    Text(total.category.name)
                        .font(DashFont.body)
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    Text(DashFormat.duration(total.seconds))
                        .font(DashFont.body.monospacedDigit())
                    Text("\(Int((share * 100).rounded()))%")
                        .font(DashFont.caption.monospacedDigit())
                        .foregroundStyle(Dash.textTertiary)
                        .frame(width: 34, alignment: .trailing)
                }
                GeometryReader { geometry in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.white.opacity(0.05))
                        Capsule().fill(total.category.color.opacity(0.85))
                            .frame(width: max(2, geometry.size.width * share))
                    }
                }
                .frame(height: 3)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(isFocused ? Color.white.opacity(0.07) : .clear)
            )
            .opacity(focusedCategoryID == nil || isFocused ? 1 : 0.55)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, -8)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(total.category.name)
        .accessibilityValue("\(DashFormat.spoken(total.seconds)), \(Int((share * 100).rounded())) percent")
        .accessibilityHint(isFocused ? "Shows all categories on the timeline" : "Highlights this category on the timeline")
        .accessibilityAddTraits(isFocused ? .isSelected : [])
    }
}

// MARK: - Details

/// The selected block's sessions, or the day's top apps when nothing is selected.
private struct DetailPanel: View {
    let layout: DayLayout?
    @Binding var selectedBlockID: String?
    let openUsage: (ActivityUsageID) -> Void
    let makeRule: (RuleDraft) -> Void
    let changeCategory: (CategoryChangeRequest) -> Void

    private var block: TimelineBlock? {
        guard let selectedBlockID else { return nil }
        return layout?.blocks.first { $0.id == selectedBlockID }
    }

    var body: some View {
        DashPanel {
            if let block {
                blockDetail(block)
            } else {
                UsageReportList(
                    title: "Top apps",
                    systemImage: "square.grid.2x2",
                    items: layout?.usage.apps,
                    emptyText: "Apps you use will show up here.",
                    footnote: "Select an app for each session, or a block on the timeline.",
                    open: openUsage
                )
            }
        }
    }

    private func blockDetail(_ block: TimelineBlock) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            PanelHeader(title: block.isMixed ? "Mixed activity" : block.category.name) {
                DashIconButton(systemImage: "xmark", label: "Close details", size: 22) { selectedBlockID = nil }
                    .keyboardShortcut(.cancelAction)
            }
            HStack(spacing: 10) {
                CategorySwatch(color: block.category.color, size: 10)
                Text(DashFormat.range(block.start, block.end))
                    .font(DashFont.body.monospacedDigit())
                Spacer()
                Text(DashFormat.duration(block.trackedSeconds))
                    .font(DashFont.bodyStrong.monospacedDigit())
                    .help("Time recorded in this stretch")
            }
            .padding(.bottom, 2)

            if block.isMixed {
                Text("Brief stretches switching between \(block.composition.count) categories, grouped so the timeline stays readable.")
                    .font(DashFont.caption)
                    .foregroundStyle(Dash.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                VStack(spacing: 8) {
                    ForEach(block.composition) { part in
                        CompositionRow(part: part, total: block.trackedSeconds)
                    }
                }
            }

            DashHairline()

            VStack(alignment: .leading, spacing: 12) {
                ForEach(block.sessions.suffix(30).reversed()) { session in
                    SessionRow(
                        session: session,
                        isOngoing: session.id == layout?.ongoingSessionID,
                        day: layout?.dayStart ?? session.startedAt,
                        makeRule: makeRule,
                        changeCategory: changeCategory
                    )
                }
                if block.sessions.count > 30 {
                    Text("And \(block.sessions.count - 30) earlier sessions")
                        .font(DashFont.caption)
                        .foregroundStyle(Dash.textTertiary)
                }
            }
        }
    }
}

/// One category's share of a mixed timeline block.
private struct CompositionRow: View {
    let part: ActivityCategoryTotal
    let total: TimeInterval

    var body: some View {
        let share = total > 0 ? part.seconds / total : 0
        VStack(spacing: 5) {
            HStack(spacing: 8) {
                CategorySwatch(color: part.category.color)
                Text(part.category.name)
                    .font(DashFont.body)
                    .lineLimit(1)
                Spacer(minLength: 8)
                Text(DashFormat.duration(part.seconds))
                    .font(DashFont.body.monospacedDigit())
                Text("\(Int((share * 100).rounded()))%")
                    .font(DashFont.caption.monospacedDigit())
                    .foregroundStyle(Dash.textTertiary)
                    .frame(width: 34, alignment: .trailing)
            }
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.05))
                    Capsule().fill(part.category.color.opacity(0.85))
                        .frame(width: max(2, geometry.size.width * share))
                }
            }
            .frame(height: 3)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(part.category.name)
        .accessibilityValue("\(DashFormat.spoken(part.seconds)), \(Int((share * 100).rounded())) percent")
    }
}

private struct SessionRow: View {
    let session: ActivitySession
    let isOngoing: Bool
    let day: Date
    let makeRule: (RuleDraft) -> Void
    let changeCategory: (CategoryChangeRequest) -> Void

    private var request: CategoryChangeRequest? {
        CategoryChangeRequest.visit(session, isOngoing: isOngoing, day: day)
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            AppInitial(name: session.appName, color: session.category.color)
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline) {
                    Text(session.appName)
                        .font(DashFont.bodyStrong)
                        .lineLimit(1)
                    Spacer(minLength: 6)
                    Text(DashFormat.duration(session.endedAt.timeIntervalSince(session.startedAt)))
                        .font(DashFont.caption.monospacedDigit())
                        .foregroundStyle(Dash.textSecondary)
                }
                if let context {
                    Text(context)
                        .font(DashFont.caption)
                        .foregroundStyle(Dash.textSecondary)
                        .lineLimit(2)
                }
                HStack {
                    Text(isOngoing ? "Since \(DashFormat.time(session.startedAt))" : DashFormat.range(session.startedAt, session.endedAt))
                        .font(DashFont.caption.monospacedDigit())
                        .foregroundStyle(Dash.textTertiary)
                    Spacer()
                    // Breaks keep their category: the chip only shows it.
                    CategoryChangeChip(category: session.category, isEnabled: request != nil) {
                        if let request { changeCategory(request) }
                    }
                    .accessibilityHidden(true)
                }
                .padding(.top, 2)
            }
        }
        .contentShape(Rectangle())
        .contextMenu {
            if let request {
                Button("Change Category…") { changeCategory(request) }
                Divider()
            }
            Button("Make a rule for \(session.appName)…") { makeRule(.from(session, field: .appName)) }
            if let domain = session.domain, !domain.isEmpty {
                Button("Make a rule for \(domain)…") { makeRule(.from(session, field: .domain)) }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAction(named: "Change category") { if let request { changeCategory(request) } }
        .accessibilityAction(named: "Make a rule for \(session.appName)") { makeRule(.from(session, field: .appName)) }
    }

    private var context: String? {
        if let domain = session.domain, !domain.isEmpty {
            if let title = session.windowTitle, !title.isEmpty { return "\(domain) · \(title)" }
            return domain
        }
        if let title = session.windowTitle, !title.isEmpty { return title }
        return nil
    }
}

/// An app's initial on its category's color, in place of an icon.
struct AppInitial: View {
    let name: String
    let color: Color
    var size: CGFloat = 20

    var body: some View {
        Text(name.prefix(1).uppercased())
            .font(.system(size: size * 0.5, weight: .bold, design: .rounded))
            .foregroundStyle(color)
            .frame(width: size, height: size)
            .background(RoundedRectangle(cornerRadius: size * 0.28, style: .continuous).fill(color.opacity(0.16)))
            .accessibilityHidden(true)
    }
}

/// Passes the DEBUG snapshot switch for hover-only row actions down the tree.
private struct DebugRowActions: ViewModifier {
    @ObservedObject var navigation: DashboardNavigation

    func body(content: Content) -> some View {
        #if DEBUG
        content.environment(\.revealsRowActions, navigation.revealsRowActions)
        #else
        content
        #endif
    }
}
