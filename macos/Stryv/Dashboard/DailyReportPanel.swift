import SwiftUI
import StryvCore

/// What the daily report ranks under its donut.
enum DailyReportMode: String, CaseIterable, Identifiable {
    case categories
    case appsAndSites

    var id: String { rawValue }

    var title: String {
        switch self {
        case .categories: "Categories"
        case .appsAndSites: "Apps & Sites"
        }
    }
}

/// What the screen-time report ranks: one day, or one week. Both count active time only;
/// breaks are left out.
struct ScreenTimeReport {
    enum Scope: Equatable {
        case day
        case week
    }

    let scope: Scope
    /// The first day covered, so the report can tell when it moved to another day or week.
    let start: Date
    let usage: ActivityUsageDay
    let activeSeconds: TimeInterval
    /// Something was recorded, but all of it was breaks.
    var hasOnlyBreaks = false

    var activeTotals: [ActivityCategoryTotal] { usage.activeTotals }

    struct ID: Hashable {
        let scope: Scope
        let start: Date
    }

    var id: ID { ID(scope: scope, start: start) }
}

extension DayLayout {
    var report: ScreenTimeReport {
        ScreenTimeReport(
            scope: .day, start: dayStart, usage: usage, activeSeconds: activeSeconds,
            hasOnlyBreaks: activeSeconds == 0 && trackedSeconds > 0
        )
    }
}

/// Screen time as a donut over a ranked list, by category or by app and website, for a day
/// or a week. Both views add up to the same active time. Breaks are left out.
///
/// For a day, a category highlights on the timeline and an app or website opens its visits.
/// For a week, both select what the week chart shows day by day.
struct DailyReportPanel: View {
    let report: ScreenTimeReport?
    /// The report covers today, or the week that includes it.
    let isCurrent: Bool
    let status: TrackingStatus
    @Binding var mode: DailyReportMode
    @Binding var focusedCategoryID: String?
    /// The app or website the week chart shows. Always nil for a day.
    var selectedItemID: ActivityUsageID?
    let open: (ActivityUsageID) -> Void
    /// Scrolls the report column, with no anchor, to a view in this panel by its id.
    var scrollTo: (String) -> Void = { _ in }
    /// Opens the Uncategorized page, offered under the open Uncategorized category.
    var reviewUncategorized: (() -> Void)?

    @State private var showsAllItems = false
    /// The donut slice under the pointer. Transient: it only emphasizes a slice and its rows,
    /// and never changes the category highlighted on the timeline or opens one.
    @State private var hoveredKey: SliceKey?
    private static let itemLimit = 8
    /// Apps and websites listed under an open category.
    private static let categoryItemLimit = 5
    /// A category just opened from the donut, to bring into view once it has laid out.
    @State private var revealedCategoryID: String?
    /// The donut's hole, as a share of its radius.
    private static let innerRatio: CGFloat = 0.7
    /// Apps and websites drawn as their own slices, one per color. The rest share one "Other" slice.
    private static let sliceLimit = CategoryPalette.rankTones.count

    /// An app or website's tone in the Apps & Sites donut and rows, by its rank.
    static func keyTone(at index: Int) -> CategoryTone {
        let tones = CategoryPalette.rankTones
        return tones.indices.contains(index) ? tones[index] : CategoryPalette.otherTone
    }

    static func keyColor(at index: Int) -> Color { keyTone(at: index).base }

    private var isWeek: Bool { report?.scope == .week }

    private var focusedTotal: ActivityCategoryTotal? {
        guard mode == .categories, let focusedCategoryID else { return nil }
        return report?.activeTotals.first { $0.category.id == focusedCategoryID }
    }

    var body: some View {
        panel.onChange(of: revealedCategoryID) { _, id in
            guard let id else { return }
            // After the open list has laid out. With no anchor the column scrolls only as far as
            // the open group needs, and not at all when it already shows.
            DispatchQueue.main.async {
                scrollTo(Self.groupID(id))
                revealedCategoryID = nil
            }
        }
    }

    private static func groupID(_ categoryID: String) -> String { "category-group-\(categoryID)" }

    private var panel: some View {
        DashPanel {
            VStack(alignment: .leading, spacing: 16) {
                PanelHeader(title: "Screen time", systemImage: "chart.pie") {
                    HStack(spacing: 4) {
                        if mode == .categories, focusedCategoryID != nil {
                            Button {
                                focusedCategoryID = nil
                            } label: {
                                Image(systemName: "line.3.horizontal.decrease.circle.fill")
                                    .font(.system(size: 13))
                                    .foregroundStyle(Dash.textSecondary)
                                    .frame(width: 22, height: 22)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .help(isWeek ? "Show all categories on the week chart" : "Show all categories on the timeline")
                            .accessibilityLabel("Show all categories")
                            .accessibilityHint(
                                isWeek ? "Stops showing one category on the week chart" : "Stops highlighting a category on the timeline"
                            )
                        }
                        ReportModePicker(mode: $mode)
                    }
                }

                donut
                    .frame(height: 176)
                    .frame(maxWidth: .infinity)

                switch mode {
                case .categories: categories
                case .appsAndSites: appsAndSites
                }
            }
        }
        .onChange(of: report?.id) { _, _ in
            showsAllItems = false
            hoveredKey = nil
        }
        // A category highlight belongs to the category view; don't leave the timeline dimmed.
        .onChange(of: mode) { _, _ in
            focusedCategoryID = nil
            hoveredKey = nil
        }
    }

    // MARK: Slices

    /// What a slice stands for, so a hovered slice can find its rows.
    private enum SliceKey: Hashable {
        case category(String)
        /// An app or website by its rank.
        case item(Int)
        /// Every app and website ranked below the colored slices.
        case other
    }

    private struct Slice: Identifiable {
        let key: SliceKey
        let name: String
        let seconds: TimeInterval
        let tone: CategoryTone
        var color: Color { tone.base }
        var id: SliceKey { key }

        /// Set for a category slice, so it can follow the highlight.
        var categoryID: String? {
            if case .category(let id) = key { return id }
            return nil
        }
    }

    private func chartSlices(_ report: ScreenTimeReport) -> [Slice] {
        switch mode {
        case .categories:
            return report.activeTotals.map {
                Slice(key: .category($0.category.id), name: $0.category.name, seconds: $0.seconds, tone: $0.category.tone)
            }
        case .appsAndSites:
            let items = report.usage.combined
            var slices = items.prefix(Self.sliceLimit).enumerated().map { index, item in
                Slice(key: .item(index), name: item.name, seconds: item.seconds, tone: Self.keyTone(at: index))
            }
            let rest = items.dropFirst(Self.sliceLimit).reduce(0) { $0 + $1.seconds }
            if rest > 0 {
                slices.append(Slice(key: .other, name: "Other", seconds: rest, tone: CategoryPalette.otherTone))
            }
            return slices
        }
    }

    /// The slice drawn at a clockwise turn from 12 o'clock. The donut lays slices out in data
    /// order, clockwise from the top, each spanning its share of the total.
    private static func slice(atTurn turn: Double, in slices: [Slice]) -> Slice? {
        let total = slices.reduce(0) { $0 + $1.seconds }
        guard total > 0 else { return nil }
        var end: Double = 0
        for slice in slices {
            end += slice.seconds / total
            if turn < end { return slice }
        }
        return slices.last
    }

    /// Whether an app or website row at this rank belongs to the hovered slice.
    private static func isHovered(rank index: Int, by hoveredKey: SliceKey?) -> Bool {
        switch hoveredKey {
        case .item(let rank): rank == index
        case .other: index >= Self.sliceLimit
        default: false
        }
    }

    /// The color an app or website has in the donut, by its rank: its own, or Other's gray.
    private func keyColor(at index: Int) -> Color {
        Self.keyColor(at: index)
    }

    // MARK: Donut

    @ViewBuilder
    private var donut: some View {
        if let report, report.activeSeconds > 0 {
            let slices = chartSlices(report)
            let hovered = hoveredKey.flatMap { key in slices.first { $0.key == key } }
            ZStack {
                DonutSlices(pieces: donutPieces(slices, hovered: hovered), innerRatio: Self.innerRatio)
                    .equatable()
                center(report, hovered: hovered)
                pointerTracker(slices: slices)
            }
            // One soft halo in the leading slice's tone, the panel's only bloom.
            .background { if let lead = slices.first?.tone { CategoryBloom(tone: lead, opacity: 0.17).frame(width: 270, height: 270) } }
            .accessibilityElement()
            .accessibilityLabel(mode == .categories ? "Screen time by category" : "Screen time by app and website")
            .accessibilityValue(
                "\(DashFormat.spoken(report.activeSeconds)) in all. "
                    + slices.map { "\($0.name) \(DashFormat.spoken($0.seconds))" }.joined(separator: ", ")
            )
        } else {
            // An empty ring keeps the panel's shape while loading or on a day with no activity.
            ZStack {
                Circle()
                    .strokeBorder(Color.white.opacity(0.06), lineWidth: 26)
                    .frame(width: 176, height: 176)
                VStack(spacing: 2) {
                    Text(report == nil ? "–" : DashFormat.duration(0))
                        .font(DashFont.figure(22))
                        .foregroundStyle(Dash.textSecondary)
                    Text(report == nil ? "Loading…" : centerCaption)
                        .font(DashFont.caption)
                        .foregroundStyle(Dash.textTertiary)
                }
            }
            .accessibilityElement(children: .combine)
        }
    }

    /// The slices in data order, clockwise from 12 o'clock, each spanning its share of the total.
    private func donutPieces(_ slices: [Slice], hovered: Slice?) -> [DonutSlices.Piece] {
        let total = slices.reduce(0) { $0 + $1.seconds }
        guard total > 0 else { return [] }
        var start: Double = 0
        return slices.map { slice in
            let end = start + slice.seconds / total
            defer { start = end }
            return DonutSlices.Piece(start: start, end: end, color: slice.color, opacity: sliceOpacity(slice, hovered: hovered))
        }
    }

    /// A hovered slice stands out on its own. Otherwise the timeline's category highlight shows.
    private func sliceOpacity(_ slice: Slice, hovered: Slice?) -> Double {
        if let hovered { return slice.key == hovered.key ? 1 : 0.3 }
        return focusedCategoryID == nil || slice.categoryID == nil || focusedCategoryID == slice.categoryID ? 1 : 0.25
    }

    /// Follows the pointer over the chart's actual ring: the plot area's inscribed circle,
    /// less the hole. Off the ring (in the hole, past the edge, or away) nothing is hovered.
    /// A click finds its slice the same way; in the category view it opens or closes that
    /// category, as its row does. Hovering alone never opens one.
    private func pointerTracker(slices: [Slice]) -> some View {
        GeometryReader { geometry in
            let ring = DonutRing(plot: CGRect(origin: .zero, size: geometry.size), innerRatio: Self.innerRatio)
            Rectangle()
                .fill(.clear)
                .contentShape(Rectangle())
                .onContinuousHover { phase in
                    switch phase {
                    case .active(let location): setHovered(Self.sliceKey(at: location, on: ring, in: slices))
                    case .ended: setHovered(nil)
                    }
                }
                .onTapGesture(coordinateSpace: .local) { location in
                    guard mode == .categories,
                          case .category(let id)? = Self.sliceKey(at: location, on: ring, in: slices) else { return }
                    let opens = focusedCategoryID != id
                    toggleCategory(id)
                    // A slice's row can be below the fold. A row is already in view when clicked.
                    if opens { revealedCategoryID = id }
                }
        }
        // The rows below offer the same action to the keyboard and VoiceOver.
        .accessibilityHidden(true)
    }

    /// The slice at a point in the chart, or nil off the ring. Hover and click share it.
    private static func sliceKey(at location: CGPoint, on ring: DonutRing, in slices: [Slice]) -> SliceKey? {
        ring.turn(at: location).flatMap { slice(atTurn: $0, in: slices)?.key }
    }

    /// Opens a category under its row and highlights it on the timeline, or closes it when it's
    /// already open. Only one category is open at a time.
    private func toggleCategory(_ id: String) {
        focusedCategoryID = focusedCategoryID == id ? nil : id
    }

    /// Pointer moves within one slice change nothing, so they don't redraw the panel.
    private func setHovered(_ key: SliceKey?) {
        if hoveredKey != key { hoveredKey = key }
    }

    private func center(_ report: ScreenTimeReport, hovered: Slice?) -> some View {
        VStack(spacing: 2) {
            if let hovered {
                Text(DashFormat.duration(hovered.seconds))
                    .font(DashFont.figure(24))
                Text(hovered.name)
                    .font(DashFont.caption)
                    .foregroundStyle(Dash.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(DashFormat.percent(hovered.seconds / report.activeSeconds))
                    .font(DashFont.caption.monospacedDigit())
                    .foregroundStyle(Dash.textTertiary)
            } else {
                focusCenter(report)
            }
        }
        .frame(maxWidth: 104)
    }

    @ViewBuilder
    private func focusCenter(_ report: ScreenTimeReport) -> some View {
        Text(DashFormat.duration(focusedTotal?.seconds ?? report.activeSeconds))
            .font(DashFont.figure(24))
        if let focusedTotal {
            Text(focusedTotal.category.name)
                .font(DashFont.caption)
                .foregroundStyle(Dash.textSecondary)
                .lineLimit(1)
            Text(DashFormat.percent(focusedTotal.seconds / report.activeSeconds))
                .font(DashFont.caption.monospacedDigit())
                .foregroundStyle(Dash.textTertiary)
        } else {
            Text(centerCaption)
                .font(DashFont.caption)
                .foregroundStyle(Dash.textSecondary)
        }
    }

    private var centerCaption: String { isWeek ? "this week" : "screen time" }

    // MARK: Categories

    @ViewBuilder
    private var categories: some View {
        if let report, !report.activeTotals.isEmpty {
            let hovered = hoveredKey
            VStack(spacing: 2) {
                ForEach(report.activeTotals) { total in
                    let isOpen = focusedCategoryID == total.category.id
                    VStack(spacing: 2) {
                        ReportCategoryRow(
                            total: total,
                            share: total.seconds / report.activeSeconds,
                            isChartHovered: hovered == .category(total.category.id),
                            isOpen: isOpen,
                            isDimmed: focusedCategoryID != nil && !isOpen,
                            scope: report.scope
                        ) { toggleCategory(total.category.id) }
                            .equatable()
                        if isOpen {
                            CategoryItemsList(
                                total: total,
                                items: report.usage.topItems(in: total.category.id, limit: Self.categoryItemLimit),
                                isOutsideSites: { isOutsideSites($0, in: report) },
                                scope: report.scope,
                                selectedItemID: selectedItemID,
                                open: open,
                                review: total.category.id == ActivityDefaults.uncategorizedID ? reviewUncategorized : nil
                            )
                        }
                    }
                    .id(Self.groupID(total.category.id))
                }
            }
            .padding(.horizontal, -8)
            footnote(
                isWeek
                    ? "Select a category for its top apps and sites and its time on each day. Breaks aren't counted."
                    : "Select a category for its top apps and sites, highlighted on the timeline. Breaks aren't counted."
            )
        } else {
            emptyText
        }
    }

    // MARK: Apps and websites

    @ViewBuilder
    private var appsAndSites: some View {
        if let report, !report.usage.combined.isEmpty {
            let items = report.usage.combined
            let maxSeconds = items.first?.seconds ?? 1
            let ranked = Array(items.enumerated())
            let shown = showsAllItems ? ranked[...] : ranked.prefix(Self.itemLimit)
            let hovered = hoveredKey
            VStack(spacing: 2) {
                ForEach(shown, id: \.element.id) { index, item in
                    ReportUsageRow(
                        item: item,
                        share: item.seconds / report.activeSeconds,
                        maxSeconds: maxSeconds,
                        keyColor: keyColor(at: index),
                        isOutsideSites: isOutsideSites(item, in: report),
                        isChartHovered: Self.isHovered(rank: index, by: hovered),
                        scope: report.scope,
                        isSelected: selectedItemID == item.id
                    ) { open(item.id) }
                        .equatable()
                }
            }
            .padding(.horizontal, -8)
            if items.count > Self.itemLimit {
                Button(showsAllItems ? "Show less" : "Show all \(items.count)") { showsAllItems.toggle() }
                    .buttonStyle(DashButtonStyle(kind: .quiet, compact: true))
                    .padding(.leading, -8)
            }
            footnote(appsFootnote(report))
        } else {
            emptyText
        }
    }

    /// A browser's row that holds only its time away from a known website. Compares the app's
    /// whole day with its report row, so a row narrowed to one category reads the same way.
    private func isOutsideSites(_ item: ActivityUsage, in report: ScreenTimeReport) -> Bool {
        guard !item.id.isWebsite, let whole = report.usage.item(for: item.id),
              let row = report.usage.combined.first(where: { $0.id == item.id }) else { return false }
        return whole.sessions.count > row.sessions.count
    }

    private func appsFootnote(_ report: ScreenTimeReport) -> String {
        var text = "Time on a website counts toward that site, not its browser. "
            + (isWeek ? "Select a row for its time on each day." : "Select a row for each visit.")
        if report.usage.combined.count > Self.sliceLimit {
            text = "Gray rows share the chart's Other slice. " + text
        }
        guard status == .needsAccessibility else { return text }
        return "Websites need Accessibility access, so browsing counts toward the browser. " + text
    }

    // MARK: Shared

    private var emptyText: some View {
        Text(emptyMessage)
            .font(DashFont.body)
            .foregroundStyle(Dash.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, minHeight: 56, alignment: .topLeading)
    }

    private var emptyMessage: String {
        guard let report else { return "Loading…" }
        if report.hasOnlyBreaks { return isWeek ? "Only breaks were recorded this week." : "Only breaks were recorded on this day." }
        if isCurrent { return "Your apps and sites show up here as you use your Mac." }
        return isWeek ? "No screen time this week." : "No screen time on this day."
    }

    private func footnote(_ text: String) -> some View {
        Text(text)
            .font(DashFont.caption)
            .foregroundStyle(Dash.textTertiary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// Chooses whether the report ranks categories or apps and websites. A native pop-up menu
/// that shows the current choice and takes little room in the panel header.
private struct ReportModePicker: View {
    @Binding var mode: DailyReportMode

    var body: some View {
        Picker("Breakdown", selection: $mode.animation(.easeOut(duration: 0.12))) {
            ForEach(DailyReportMode.allCases) { option in
                Text(option.title).tag(option)
            }
        }
        .pickerStyle(.menu)
        .labelsHidden()
        .controlSize(.small)
        .fixedSize()
        .help("Show screen time by category or by app and website")
        .accessibilityLabel("Breakdown")
    }
}

/// The highlight a row gets while its slice is hovered in the donut: a wash and an outline in
/// the slice's color, distinct from the row's own hover and from the timeline highlight.
private struct ChartHoverHighlight: ViewModifier {
    let isActive: Bool
    let color: Color

    func body(content: Content) -> some View {
        content.overlay {
            if isActive {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(color.opacity(0.1))
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(color.opacity(0.55), lineWidth: 1)
                    )
                    .allowsHitTesting(false)
            }
        }
    }
}

/// One category's share of the day's screen time. Opens its top apps and sites below it and
/// highlights it on the timeline.
private struct ReportCategoryRow: View, Equatable {
    static func == (left: Self, right: Self) -> Bool {
        left.total.category == right.total.category && left.total.seconds == right.total.seconds
            && left.share == right.share && left.isChartHovered == right.isChartHovered
            && left.isOpen == right.isOpen && left.isDimmed == right.isDimmed && left.scope == right.scope
    }

    let total: ActivityCategoryTotal
    let share: Double
    /// Its slice is under the pointer in the donut.
    let isChartHovered: Bool
    /// Open, with its apps and sites listed below and the category highlighted on the timeline.
    let isOpen: Bool
    /// Another category is open.
    let isDimmed: Bool
    let scope: ScreenTimeReport.Scope
    let toggle: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: toggle) {
            VStack(spacing: 6) {
                HStack(spacing: 8) {
                    CategorySwatch(color: total.category.color)
                    Text(total.category.name)
                        .font(isOpen ? DashFont.bodyStrong : DashFont.body)
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    Text(DashFormat.duration(total.seconds))
                        .font(DashFont.body.monospacedDigit())
                    Text(DashFormat.percent(share))
                        .font(DashFont.caption.monospacedDigit())
                        .foregroundStyle(Dash.textTertiary)
                        .frame(width: 34, alignment: .trailing)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(isOpen ? Dash.textSecondary : Dash.textTertiary)
                        .rotationEffect(.degrees(isOpen ? 90 : 0))
                        .opacity(isOpen || hovering ? 1 : 0.45)
                        .accessibilityHidden(true)
                }
                ReportMeter(fraction: share, color: total.category.color)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(isOpen ? Color.white.opacity(0.07) : (hovering ? Color.white.opacity(0.035) : .clear))
            )
            .modifier(ChartHoverHighlight(isActive: isChartHovered, color: total.category.color))
            .opacity(isDimmed && !isChartHovered ? 0.55 : 1)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(
            isOpen
                ? "Close \(total.category.name)"
                : "Show \(total.category.name)'s top apps and sites\(scope == .week ? " and its time on each day" : "")"
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(total.category.name)
        .accessibilityValue("\(DashFormat.spoken(total.seconds)), \(DashFormat.percent(share)), \(isOpen ? "expanded" : "collapsed")")
        .accessibilityHint(hint)
        .accessibilityAddTraits(isOpen ? [.isButton, .isSelected] : .isButton)
    }

    private var hint: String {
        switch (scope, isOpen) {
        case (.day, true): "Hides its apps and sites and shows all categories on the timeline"
        case (.day, false): "Lists its top apps and sites and highlights it on the timeline"
        case (.week, true): "Hides its apps and sites and shows all categories on the week chart"
        case (.week, false): "Lists its top apps and sites and shows its time on each day on the week chart"
        }
    }
}

/// An open category's most-used apps and websites, by their time in that category only. A
/// website is counted on its own and not again under its browser. Each opens its whole day.
private struct CategoryItemsList: View {
    let total: ActivityCategoryTotal
    let items: [ActivityUsage]
    let isOutsideSites: (ActivityUsage) -> Bool
    let scope: ScreenTimeReport.Scope
    /// The app or website the week chart shows.
    let selectedItemID: ActivityUsageID?
    let open: (ActivityUsageID) -> Void
    /// Opens the Uncategorized page. Only set for the Uncategorized category.
    var review: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(items) { item in
                CategoryItemRow(
                    item: item,
                    category: total.category,
                    share: total.seconds > 0 ? item.seconds / total.seconds : 0,
                    isOutsideSites: isOutsideSites(item),
                    scope: scope,
                    isSelected: selectedItemID == item.id
                ) { open(item.id) }
            }
            if let review {
                Button(action: review) {
                    Label("Sort uncategorized apps and sites", systemImage: "tray")
                }
                .buttonStyle(DashButtonStyle(kind: .secondary, compact: true))
                .help("Open the Uncategorized page (⌘U)")
                .padding(.horizontal, 8)
                .padding(.top, 6)
            }
            Text(
                scope == .week
                    ? "Time in \(total.category.name) only. Select one for its time on each day."
                    : "Time in \(total.category.name) only. Open one for its whole day."
            )
                .font(DashFont.caption)
                .foregroundStyle(Dash.textTertiary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 8)
                .padding(.top, 3)
                .padding(.bottom, 4)
        }
        // A guide in the category's color ties the list to its row.
        .padding(.leading, 12)
        .overlay(alignment: .leading) {
            Capsule()
                .fill(total.category.color.opacity(0.45))
                .frame(width: 2)
                .padding(.leading, 11)
                .padding(.vertical, 4)
                .accessibilityHidden(true)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Top apps and sites in \(total.category.name)")
    }
}

/// One app or website in an open category: a single compact line, so the list stays in view
/// beside the timeline. Its time and share are within the category; it opens the item's day.
private struct CategoryItemRow: View {
    let item: ActivityUsage
    let category: ActivityCategory
    /// Its share of the category's time.
    let share: Double
    /// A browser row that holds only its time away from a known website.
    let isOutsideSites: Bool
    let scope: ScreenTimeReport.Scope
    /// Shown day by day on the week chart.
    let isSelected: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                UsageTile(item: item, size: 16)
                HStack(spacing: 5) {
                    Text(item.name)
                        .font(DashFont.body)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if isOutsideSites {
                        Text("outside websites")
                            .font(DashFont.caption)
                            .foregroundStyle(Dash.textTertiary)
                            .lineLimit(1)
                            .layoutPriority(-1)
                    }
                }
                Spacer(minLength: 8)
                Text(DashFormat.duration(item.seconds))
                    .font(DashFont.body.monospacedDigit())
                    .foregroundStyle(isSelected ? Dash.textPrimary : Dash.textSecondary)
                Text(DashFormat.percent(share))
                    .font(DashFont.caption.monospacedDigit())
                    .foregroundStyle(Dash.textTertiary)
                    .frame(width: 34, alignment: .trailing)
                RowDisclosure(scope: scope, isSelected: isSelected, hovering: hovering)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(isSelected ? Color.white.opacity(0.08) : (hovering ? Color.white.opacity(0.04) : .clear))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(helpText)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(isOutsideSites ? "\(item.spokenName), outside websites" : item.spokenName)
        .accessibilityValue(
            "\(DashFormat.spoken(item.seconds)) in \(category.name)\(scope == .week ? " this week" : ""), "
                + "\(DashFormat.percent(share)) of the category"
        )
        .accessibilityHint(
            scope == .week
                ? (isSelected ? "Stops showing it on the week chart" : "Shows its time in \(category.name) on each day of the week")
                : "Shows each visit on this day, in every category"
        )
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }

    private var helpText: String {
        let time = "\(DashFormat.duration(item.seconds)) in \(category.name)"
        if scope == .week {
            return isSelected
                ? "\(time) this week. Click to show the whole category again."
                : "\(time) this week. Show its time on each day."
        }
        if item.id.isWebsite { return "\(time). See each page and visit on \(item.name) today." }
        if isOutsideSites { return "\(time). See \(item.name) time that wasn't on a website today." }
        return "\(time). See each \(item.name) window and visit today."
    }
}

/// One app or website in the ranked breakdown. Opens its visits.
private struct ReportUsageRow: View, Equatable {
    static func == (left: Self, right: Self) -> Bool {
        left.item.id == right.item.id && left.item.name == right.item.name && left.item.seconds == right.item.seconds
            && left.item.category == right.item.category && left.item.device == right.item.device
            && left.share == right.share && left.maxSeconds == right.maxSeconds && left.keyColor == right.keyColor
            && left.isOutsideSites == right.isOutsideSites && left.isChartHovered == right.isChartHovered
            && left.scope == right.scope && left.isSelected == right.isSelected
    }

    let item: ActivityUsage
    let share: Double
    let maxSeconds: TimeInterval
    /// This row's color in the donut: its own slice, or the shared "Other" gray.
    let keyColor: Color
    /// A browser row that holds only its time away from a known website.
    let isOutsideSites: Bool
    /// Its slice, or the Other slice it shares, is under the pointer in the donut.
    let isChartHovered: Bool
    let scope: ScreenTimeReport.Scope
    /// Shown day by day on the week chart.
    let isSelected: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                HStack(spacing: 8) {
                    CategorySwatch(color: keyColor)
                    UsageTile(item: item)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(item.name)
                            .font(DashFont.body)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        if isOutsideSites {
                            Text("Outside websites")
                                .font(DashFont.caption)
                                .foregroundStyle(Dash.textTertiary)
                                .lineLimit(1)
                        }
                    }
                    Spacer(minLength: 8)
                    Text(DashFormat.duration(item.seconds))
                        .font(isSelected ? DashFont.bodyStrong.monospacedDigit() : DashFont.body.monospacedDigit())
                    Text(DashFormat.percent(share))
                        .font(DashFont.caption.monospacedDigit())
                        .foregroundStyle(Dash.textTertiary)
                        .frame(width: 34, alignment: .trailing)
                    RowDisclosure(scope: scope, isSelected: isSelected, hovering: hovering)
                }
                // Scaled to the top row so the ranking reads at a glance.
                ReportMeter(fraction: item.seconds / max(1, maxSeconds), color: keyColor)
                    .padding(.leading, 45)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(isSelected ? Color.white.opacity(0.07) : (hovering ? Color.white.opacity(0.04) : .clear))
            )
            .modifier(ChartHoverHighlight(isActive: isChartHovered, color: keyColor))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(helpText)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(isOutsideSites ? "\(item.spokenName), outside websites" : item.spokenName)
        .accessibilityValue(
            "\(DashFormat.spoken(item.seconds))\(scope == .week ? " this week" : ""), "
                + "\(DashFormat.percent(share)), \(item.category.name)"
        )
        .accessibilityHint(
            scope == .week
                ? (isSelected ? "Stops showing it on the week chart" : "Shows its time on each day of the week")
                : "Shows each visit on this day"
        )
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }

    private var helpText: String {
        if scope == .week {
            return isSelected
                ? "Click to show all screen time on the week chart again"
                : "Show \(item.name)'s time on each day of the week"
        }
        if item.id.isWebsite { return "See each page and visit on \(item.name)" }
        if isOutsideSites { return "See \(item.name) time that wasn't on a website" }
        return "See each \(item.name) window and visit"
    }
}

/// The trailing affordance of a ranked row. A day's row opens its visits, so it points on. A
/// week's row shows its days on the chart beside it: a dot marks the one shown.
private struct RowDisclosure: View {
    let scope: ScreenTimeReport.Scope
    let isSelected: Bool
    let hovering: Bool

    var body: some View {
        Group {
            if scope == .week {
                Image(systemName: isSelected ? "chart.bar.fill" : "chart.bar")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(isSelected ? Dash.textPrimary : Dash.textTertiary)
                    .opacity(isSelected || hovering ? 1 : 0.45)
            } else {
                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(Dash.textTertiary)
                    .opacity(hovering ? 1 : 0.45)
            }
        }
        .frame(width: 10)
        .accessibilityHidden(true)
    }
}

/// A thin share meter on a faint track.
private struct ReportMeter: View {
    let fraction: Double
    let color: Color

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.05))
                Capsule().fill(color.opacity(0.85))
                    .frame(width: max(2, geometry.size.width * min(1, max(0, fraction))))
            }
        }
        .frame(height: 3)
        .accessibilityHidden(true)
    }
}

/// The donut's ring: centered in its frame, as wide as the shorter side, with the hole as a
/// share of that radius.
private struct DonutRing {
    let center: CGPoint
    let outerRadius: CGFloat
    let innerRadius: CGFloat

    init(plot: CGRect, innerRatio: CGFloat) {
        center = CGPoint(x: plot.midX, y: plot.midY)
        outerRadius = min(plot.width, plot.height) / 2
        innerRadius = outerRadius * innerRatio
    }

    /// The clockwise turn from 12 o'clock (0..<1) at a point, or nil off the ring.
    func turn(at point: CGPoint) -> Double? {
        let dx = point.x - center.x
        let dy = point.y - center.y
        let distance = (dx * dx + dy * dy).squareRoot()
        guard outerRadius > 0, distance >= innerRadius, distance <= outerRadius else { return nil }
        // y grows downward, so (dx, -dy) measures clockwise from the top.
        let turn = Double(atan2(dx, -dy)) / (2 * .pi)
        return min(turn < 0 ? turn + 1 : turn, 1.0.nextDown)
    }

}

/// The donut's slices: rounded sectors with a thin gap between them, and one light across the
/// whole ring (a lift at the top left, depth toward the bottom right). Slices keep their solid
/// colors, so they still match their rows.
///
/// Drawn into a small picture on the CPU. A Swift Charts chart or a `Canvas` here makes SwiftUI
/// set up GPU drawing for the window, which briefly takes over 100 MB each time it opens.
private struct DonutSlices: View, Equatable {
    static func == (left: Self, right: Self) -> Bool {
        left.pieces == right.pieces && left.innerRatio == right.innerRatio
    }

    /// A slice from one clockwise turn from 12 o'clock to another (0...1).
    struct Piece: Equatable {
        let start: Double
        let end: Double
        let color: Color
        let opacity: Double
    }

    let pieces: [Piece]
    let innerRatio: CGFloat
    @Environment(\.displayScale) private var displayScale
    @Environment(\.self) private var environment
    /// The space between two slices, in points.
    private static let gap: CGFloat = 3
    private static let cornerRadius: CGFloat = 3
    /// How wide a slice too small for its share of the ring is drawn. Narrower than the gap, so
    /// it never touches its neighbors.
    private static let sliverWidth: CGFloat = 2

    var body: some View {
        GeometryReader { geometry in
            if let image = render(size: geometry.size) {
                Image(decorative: image, scale: displayScale)
                    .resizable()
                    .frame(width: geometry.size.width, height: geometry.size.height)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func render(size: CGSize) -> CGImage? {
        let ring = DonutRing(plot: CGRect(origin: .zero, size: size), innerRatio: innerRatio)
        guard ring.outerRadius > ring.innerRadius else { return nil }
        let scale = max(1, displayScale)
        let width = Int((size.width * scale).rounded(.up)), height = Int((size.height * scale).rounded(.up))
        guard width > 0, height > 0,
              let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else { return nil }
        // Draw in points, with y growing downward like the view.
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: scale, y: -scale)

        // The light spans the ring's middle circle, corner to corner.
        let reach = (ring.innerRadius + ring.outerRadius) / 2
        let sheen = CGGradient(
            colorsSpace: nil,
            colors: [CGColor(gray: 1, alpha: 0.5), CGColor(gray: 1, alpha: 0), CGColor(gray: 0, alpha: 0.45)] as CFArray,
            locations: [0, 0.5, 1]
        )
        for piece in pieces {
            guard let path = Self.path(for: piece, on: ring, alone: pieces.count == 1)?.cgPath else { continue }
            context.saveGState()
            context.setAlpha(piece.opacity)
            context.addPath(path)
            context.setFillColor(piece.color.resolve(in: environment).cgColor)
            context.fillPath(using: .evenOdd)
            if let sheen {
                context.addPath(path)
                context.clip(using: .evenOdd)
                context.setBlendMode(.softLight)
                context.drawLinearGradient(
                    sheen,
                    start: CGPoint(x: ring.center.x - reach, y: ring.center.y - reach),
                    end: CGPoint(x: ring.center.x + reach, y: ring.center.y + reach),
                    options: []
                )
            }
            context.restoreGState()
        }
        return context.makeImage()
    }

    /// The sector's outline, or nil when the ring is too small to draw. A slice alone is the whole
    /// ring.
    private static func path(for piece: Piece, on ring: DonutRing, alone: Bool) -> Path? {
        let center = ring.center
        if alone {
            var path = Path()
            path.addEllipse(in: CGRect(x: center.x - ring.outerRadius, y: center.y - ring.outerRadius,
                                       width: ring.outerRadius * 2, height: ring.outerRadius * 2))
            path.addEllipse(in: CGRect(x: center.x - ring.innerRadius, y: center.y - ring.innerRadius,
                                       width: ring.innerRadius * 2, height: ring.innerRadius * 2))
            return path
        }
        // Drawn inset by the corner radius, then grown back with a round stroke, which rounds
        // every corner by that radius.
        let corner = cornerRadius
        let outer = ring.outerRadius - corner
        let inner = ring.innerRadius + corner
        guard outer > inner else { return nil }
        let start = piece.start * 2 * .pi - .pi / 2
        let end = piece.end * 2 * .pi - .pi / 2
        // A straight edge stays the same distance from its neighbor's at every radius.
        func inset(at radius: CGFloat) -> Double { Double(asin(min(1, (gap / 2 + corner) / radius))) }
        let outerStart = start + inset(at: outer), outerEnd = end - inset(at: outer)
        func point(_ angle: Double, _ radius: CGFloat) -> CGPoint {
            CGPoint(x: center.x + radius * CGFloat(cos(angle)), y: center.y + radius * CGFloat(sin(angle)))
        }
        guard outerEnd > outerStart else {
            // Too small for a rounded slice: a thin sliver across the ring, so it still shows and
            // its place on the ring isn't left empty.
            let middle = (start + end) / 2
            var sliver = Path()
            sliver.move(to: point(middle, ring.innerRadius + sliverWidth / 2))
            sliver.addLine(to: point(middle, ring.outerRadius - sliverWidth / 2))
            return sliver.strokedPath(StrokeStyle(lineWidth: sliverWidth, lineCap: .round))
        }
        var innerStart = start + inset(at: inner), innerEnd = end - inset(at: inner)
        if innerEnd < innerStart {
            // Too narrow near the hole: the inner edge narrows to a point.
            innerStart = (start + end) / 2
            innerEnd = innerStart
        }
        func arc(_ path: inout Path, from a: Double, to b: Double, radius: CGFloat) {
            let steps = max(1, Int((abs(b - a) / (.pi / 90)).rounded(.up)))
            for step in 0...steps { path.addLine(to: point(a + (b - a) * Double(step) / Double(steps), radius)) }
        }
        var core = Path()
        core.move(to: point(outerStart, outer))
        arc(&core, from: outerStart, to: outerEnd, radius: outer)
        arc(&core, from: innerEnd, to: innerStart, radius: inner)
        core.closeSubpath()
        return core.union(core.strokedPath(StrokeStyle(lineWidth: corner * 2, lineJoin: .round)))
    }
}
