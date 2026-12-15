import SwiftUI
import StryvCore

/// Home: one day at a time. A header with day navigation, the day's timeline, and its
/// screen-time report beside it.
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
                focusedCategoryID: focusedCategoryID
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
                                layout: layout, isToday: isToday, status: tracking.status,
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
