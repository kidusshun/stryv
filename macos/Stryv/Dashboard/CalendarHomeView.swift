import SwiftUI
import StryvCore

/// Home: one day or one week at a time. A header with Day/Week and date navigation, then the
/// day's timeline or the week's chart, with the same screen-time report beside either.
struct CalendarHomeView: View {
    @EnvironmentObject private var tracking: TrackingModel
    @EnvironmentObject private var phone: PhoneSync
    @EnvironmentObject private var navigation: DashboardNavigation

    @State private var layout: DayLayout?
    @State private var loadedDate: Date?
    @State private var loadError: String?
    @State private var focusedCategoryID: String?
    /// A category to highlight once a day opened from the week has loaded.
    @State private var carriedCategoryID: String?
    @State private var ruleDraft: RuleDraft?
    @State private var week: ActivityWeek?

    private struct LoadKey: Hashable {
        let date: Date
        let scope: CalendarScope
        let devices: ActivityDeviceFilter
    }

    /// The filter only appears once there's iPhone activity to filter. Until then it counts the Mac.
    private var hasPhoneActivity: Bool { phone.isEnabled || phone.summary.visits > 0 }

    private var devices: ActivityDeviceFilter { hasPhoneActivity ? navigation.deviceFilter : .all }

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

            if navigation.calendarScope == .week {
                weekReport
            } else if navigation.usageDetail != nil {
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
        .reloads(on: tracking.changes, key: LoadKey(date: navigation.date, scope: navigation.calendarScope, devices: devices)) {
            switch navigation.calendarScope {
            case .day: await load()
            case .week: await loadWeek()
            }
            MemoryRelief.soon()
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

    /// The day's timeline beside its screen-time report, or beside a selected block's visits.
    private var report: some View {
        let isToday = Calendar.current.isDateInToday(navigation.date)
        return HStack(alignment: .top, spacing: 16) {
            TimelinePanel(
                layout: layout,
                isToday: isToday,
                isLoading: layout == nil,
                status: tracking.status,
                selectedBlockID: $navigation.selectedBlockID,
                focusedCategoryID: focusedCategoryID,
                devices: devices
            )
            .frame(maxWidth: .infinity)

            // Outside the scroll view, so the report can bring a category it opens into view.
            ScrollViewReader { proxy in
                ScrollView {
                    Group {
                        if let block = selectedBlock {
                            BlockDetailPanel(
                                block: block, layout: layout,
                                close: { navigation.selectedBlockID = nil },
                                makeRule: { ruleDraft = $0 }, changeCategory: changeCategory
                            )
                            .id(block.id)
                        } else {
                            DailyReportPanel(
                                report: layout?.report, isCurrent: isToday, status: tracking.status,
                                mode: $navigation.reportMode, focusedCategoryID: $focusedCategoryID,
                                open: openUsage,
                                scrollTo: { id in withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(id, anchor: nil) } },
                                reviewUncategorized: { navigation.page = .uncategorized }
                            )
                        }
                    }
                    .padding(.bottom, 24)
                }
                .scrollIndicators(.never)
            }
            .frame(width: 340)
        }
        .padding(.horizontal, 28)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private var selectedBlock: TimelineBlock? {
        guard let id = navigation.selectedBlockID else { return nil }
        return layout?.blocks.first { $0.id == id }
    }

    private func openUsage(_ id: ActivityUsageID) {
        navigation.usageDetail = id
    }

    // MARK: Header

    private var header: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(DashFont.title)
                    .accessibilityAddTraits(.isHeader)
                Text(subtitle)
                    .font(DashFont.body)
                    .foregroundStyle(Dash.textSecondary)
            }
            Spacer()
            if hasPhoneActivity {
                DevicePicker(devices: deviceBinding)
            }
            ScopePicker(scope: scopeBinding)
            DayNavigator(date: $navigation.date, scope: navigation.calendarScope)
        }
    }

    private var scopeBinding: Binding<CalendarScope> {
        Binding(
            get: { navigation.calendarScope },
            set: { scope in
                guard scope != navigation.calendarScope else { return }
                navigation.usageDetail = nil
                navigation.selectedBlockID = nil
                loadError = nil
                navigation.calendarScope = scope
            }
        )
    }

    private var deviceBinding: Binding<ActivityDeviceFilter> {
        Binding(
            get: { navigation.deviceFilter },
            set: { devices in
                guard devices != navigation.deviceFilter else { return }
                // Blocks and visits differ between devices, so nothing selected carries over.
                navigation.usageDetail = nil
                navigation.selectedBlockID = nil
                navigation.weekItemID = nil
                loadError = nil
                navigation.deviceFilter = devices
            }
        )
    }

    private var title: String {
        switch navigation.calendarScope {
        case .day: DashFormat.dayTitle(navigation.date)
        case .week: shownWeek.map(DashFormat.weekTitle) ?? ""
        }
    }

    private var subtitle: String {
        switch navigation.calendarScope {
        case .day: DashFormat.daySubtitle(navigation.date)
        case .week: shownWeek.map(DashFormat.weekSubtitle) ?? ""
        }
    }

    /// The calendar week around the shown date, in the user's calendar.
    private var shownWeek: DateInterval? {
        Calendar.current.dateInterval(of: .weekOfYear, for: navigation.date)
    }

    // MARK: Loading

    private func load() async {
        let date = navigation.date
        if loadedDate != date {
            // A different day: clear stale state so nothing from yesterday is shown as today.
            // A day opened from the week keeps the category the week was showing.
            layout = nil
            navigation.selectedBlockID = nil
            focusedCategoryID = carriedCategoryID
        }
        carriedCategoryID = nil
        do {
            let day = try await tracking.day(for: date, devices: devices)
            guard !Task.isCancelled else { return }
            let next = await TrackingModel.offMain { DayLayout(day: day) }
            guard !Task.isCancelled else { return }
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

    private func loadWeek() async {
        guard let interval = shownWeek else { return }
        if week?.interval.start != interval.start {
            // Another week: don't show last week's bars under this week's title.
            week = nil
        }
        do {
            let next = try await tracking.week(containing: navigation.date, devices: devices)
            guard !Task.isCancelled else { return }
            week = next
            loadError = nil
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled else { return }
            loadError = "Couldn't load this week. \(error.localizedDescription)"
            if week == nil { week = ActivityWeek(interval: interval, sessions: [], asOf: Date()) }
        }
    }

    // MARK: Week

    /// The week's chart beside the same report the day uses, counted over the whole week.
    private var weekReport: some View {
        let shown = week.flatMap { $0.interval.start == shownWeek?.start ? $0 : nil }
        let focus = shown.flatMap { weekFocus(in: $0) }
        let isCurrentWeek = shownWeek?.contains(Date()) ?? false
        return HStack(alignment: .top, spacing: 16) {
            ScrollView {
                WeekOverviewPanel(
                    week: shown,
                    focus: focus,
                    focusIsMissing: shown != nil && focus == nil && hasWeekFocus,
                    clearFocus: clearWeekFocus,
                    openDay: openDay
                )
                .padding(.bottom, 24)
            }
            .scrollIndicators(.never)
            .frame(maxWidth: .infinity)

            ScrollViewReader { proxy in
                ScrollView {
                    DailyReportPanel(
                        report: shown.map {
                            ScreenTimeReport(scope: .week, start: $0.interval.start, usage: $0.usage, activeSeconds: $0.activeSeconds)
                        },
                        isCurrent: isCurrentWeek, status: tracking.status,
                        mode: weekReportModeBinding,
                        focusedCategoryID: weekCategoryBinding,
                        selectedItemID: navigation.weekItemID,
                        open: toggleWeekItem,
                        scrollTo: { id in withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(id, anchor: nil) } },
                        reviewUncategorized: { navigation.page = .uncategorized }
                    )
                    .padding(.bottom, 24)
                }
                .scrollIndicators(.never)
            }
            .frame(width: 340)
        }
        .padding(.horizontal, 28)
        .frame(maxHeight: .infinity, alignment: .top)
        .background {
            // Esc goes back from one category, app or website to the whole week.
            if hasWeekFocus {
                Button("Show the whole week", action: clearWeekFocus)
                    .keyboardShortcut(.cancelAction)
                    .opacity(0)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }

    private var hasWeekFocus: Bool {
        navigation.weekCategoryID != nil || navigation.weekItemID != nil
    }

    private var weekReportModeBinding: Binding<DailyReportMode> {
        Binding(
            get: { navigation.reportMode },
            set: { mode in
                guard mode != navigation.reportMode else { return }
                clearWeekFocus()
                navigation.reportMode = mode
            }
        )
    }

    /// The open category in the week's report. Closing or changing it also lets go of an app
    /// or website picked inside it.
    private var weekCategoryBinding: Binding<String?> {
        Binding(
            get: { navigation.weekCategoryID },
            set: { next in
                guard next != navigation.weekCategoryID else { return }
                withAnimation(.easeOut(duration: 0.2)) {
                    navigation.weekCategoryID = next
                    navigation.weekItemID = nil
                }
            }
        )
    }

    /// Shows an app or website day by day on the chart, or the whole week again.
    private func toggleWeekItem(_ id: ActivityUsageID) {
        withAnimation(.easeOut(duration: 0.2)) {
            navigation.weekItemID = navigation.weekItemID == id ? nil : id
        }
    }

    private func clearWeekFocus() {
        withAnimation(.easeOut(duration: 0.2)) {
            navigation.weekCategoryID = nil
            navigation.weekItemID = nil
        }
    }

    /// What the chart shows on its own, as the week's report counts it: an app or website
    /// within its open category, or across the week; else the open category.
    private func weekFocus(in week: ActivityWeek) -> WeekChartFocus? {
        let categoryID = navigation.reportMode == .categories ? navigation.weekCategoryID : nil
        let category = categoryID.flatMap { id in week.usage.activeTotals.first { $0.category.id == id }?.category }
        if let itemID = navigation.weekItemID {
            if let categoryID {
                let items = week.usage.topItems(in: categoryID, limit: .max)
                return items.first { $0.id == itemID }.map { .item($0, category: category, tone: category?.tone ?? $0.category.tone) }
            }
            // Drawn in the color its row and slice have in Apps & Sites.
            guard let rank = week.usage.combined.firstIndex(where: { $0.id == itemID }) else { return nil }
            return .item(week.usage.combined[rank], category: nil, tone: DailyReportPanel.keyTone(at: rank))
        }
        return category.map { .category($0) }
    }

    /// Opens a day from the week. With an app or website shown, opens its visits that day; with
    /// a category shown, highlights it on the day's timeline.
    private func openDay(_ date: Date) {
        let day = Calendar.current.startOfDay(for: date)
        guard day <= Calendar.current.startOfDay(for: Date()) else { return }
        let shown = week.flatMap { weekFocus(in: $0) }
        var usageDetail: ActivityUsageID?
        var categoryID: String?
        switch shown {
        case .item(let item, _, _):
            // Only where it has time that day; otherwise the day opens on its timeline.
            let end = Calendar.current.date(byAdding: .day, value: 1, to: day) ?? day.addingTimeInterval(86_400)
            if item.sessions.contains(where: { $0.startedAt < end && $0.endedAt > day }) {
                usageDetail = item.id
            }
        case .category(let category):
            categoryID = category.id
        case nil:
            break
        }
        carriedCategoryID = categoryID
        if loadedDate == day { focusedCategoryID = categoryID }
        loadError = nil
        navigation.selectedBlockID = nil
        navigation.date = day
        navigation.usageDetail = usageDetail
        navigation.calendarScope = .day
    }
}

/// All devices, the Mac, or the iPhone, as a compact native segmented control.
private struct DevicePicker: View {
    @Binding var devices: ActivityDeviceFilter

    var body: some View {
        Picker("Devices", selection: $devices) {
            ForEach(ActivityDeviceFilter.allCases) { option in
                Text(option.title).tag(option)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .controlSize(.small)
        .fixedSize()
        .help("Count every device, only this Mac, or only your iPhone. In All, overlapping time counts once. iPhone Mirroring counts as Mac time.")
        .accessibilityLabel("Devices")
    }
}

extension ActivityDeviceFilter {
    var title: String {
        switch self {
        case .all: "All"
        case .mac: "Mac"
        case .phone: "iPhone"
        }
    }
}

/// Day or Week, as a compact native segmented control.
private struct ScopePicker: View {
    @Binding var scope: CalendarScope

    var body: some View {
        Picker("View", selection: $scope) {
            ForEach(CalendarScope.allCases) { option in
                Text(option.title).tag(option)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .controlSize(.small)
        .fixedSize()
        .help("Show one day, or the week with each day's screen time")
        .accessibilityLabel("Calendar view")
    }
}

// MARK: - Day navigation

/// Steps a day or a week at a time, never past today, with a way back to today or this week.
private struct DayNavigator: View {
    @Binding var date: Date
    let scope: CalendarScope
    @State private var showsPicker = false

    private var calendar: Calendar { .current }
    private var unit: String { scope == .day ? "day" : "week" }

    /// Showing today, or the week that includes it: there is nothing later to go to.
    private var isCurrent: Bool {
        switch scope {
        case .day: calendar.isDateInToday(date)
        case .week: calendar.dateInterval(of: .weekOfYear, for: date)?.contains(Date()) ?? true
        }
    }

    var body: some View {
        HStack(spacing: 6) {
            HStack(spacing: 0) {
                DashIconButton(systemImage: "chevron.left", label: "Previous \(unit)", size: 28) { step(-1) }
                    .keyboardShortcut("[", modifiers: .command)
                DashHairline(vertical: true).frame(height: 16)
                DashIconButton(systemImage: "chevron.right", label: "Next \(unit)", size: 28) { step(1) }
                    .keyboardShortcut("]", modifiers: .command)
                    .disabled(isCurrent)
            }
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Dash.field))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Dash.hairline))

            Button(scope == .day ? "Today" : "This Week") { date = calendar.startOfDay(for: Date()) }
                .buttonStyle(DashButtonStyle())
                .keyboardShortcut("t", modifiers: .command)
                .disabled(isCurrent)
                .help(scope == .day ? "Go to today (⌘T)" : "Go to this week (⌘T)")

            Button {
                showsPicker.toggle()
            } label: {
                Label(scope == .day ? "Pick a day" : "Pick a week", systemImage: "calendar")
                    .labelStyle(.iconOnly)
                    .font(.system(size: 12, weight: .semibold))
                    .frame(width: 14, height: 15)
            }
            .buttonStyle(DashButtonStyle())
            .help(scope == .day ? "Pick a day" : "Pick a day in the week to show")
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

    private func step(_ direction: Int) {
        let today = calendar.startOfDay(for: Date())
        guard let next = calendar.date(byAdding: scope == .day ? .day : .weekOfYear, value: direction, to: date) else { return }
        let start = calendar.startOfDay(for: next)
        switch scope {
        case .day:
            if start <= today { date = start }
        case .week:
            // Into this week from a later weekday of last week lands on today, not a future day.
            if start <= today {
                date = start
            } else if calendar.dateInterval(of: .weekOfYear, for: start)?.contains(today) == true {
                date = today
            }
        }
    }
}

// MARK: - Selected block

/// A timeline block's visits, shown in place of the daily report until closed.
private struct BlockDetailPanel: View {
    let block: TimelineBlock
    let layout: DayLayout?
    let close: () -> Void
    let makeRule: (RuleDraft) -> Void
    let changeCategory: (CategoryChangeRequest) -> Void

    var body: some View {
        DashPanel {
            VStack(alignment: .leading, spacing: 14) {
                Button(action: close) {
                    Label("Daily report", systemImage: "chevron.left")
                }
                .buttonStyle(DashButtonStyle(kind: .quiet, compact: true))
                .keyboardShortcut(.cancelAction)
                .help("Back to the daily report (Esc)")
                .accessibilityLabel("Back to the daily report")
                .padding(.leading, -8)
                .padding(.top, -6)

                PanelHeader(title: block.isMixed ? "Mixed activity" : block.category.name)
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
                    if session.device == .phone {
                        Image(systemName: "iphone")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(Dash.textTertiary)
                            .help("On iPhone")
                            .accessibilityLabel("on iPhone")
                    }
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
