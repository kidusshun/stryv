import Charts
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

/// The day's screen time as a donut over a ranked list, by category or by app and website.
/// Both views add up to the same active time. Breaks stay on the timeline and are left out.
struct DailyReportPanel: View {
    let layout: DayLayout?
    let isToday: Bool
    let status: TrackingStatus
    @Binding var mode: DailyReportMode
    @Binding var focusedCategoryID: String?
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
    private static let sliceLimit = sliceColors.count
    /// Slice colors for the largest apps and websites, distinct from one another on the dark canvas.
    private static let sliceColors: [Color] = [
        Color(hex: 0x7C8CFF), Color(hex: 0x4CC3D9), Color(hex: 0x5BC88A),
        Color(hex: 0xF2B35B), Color(hex: 0xE26D9A), Color(hex: 0xB48CFF),
    ]
    private static let otherColor = Color(hex: 0x5E6470)

    private var focusedTotal: ActivityCategoryTotal? {
        guard mode == .categories, let focusedCategoryID else { return nil }
        return layout?.activeTotals.first { $0.category.id == focusedCategoryID }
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
                            .help("Show all categories on the timeline")
                            .accessibilityLabel("Show all categories")
                            .accessibilityHint("Stops highlighting a category on the timeline")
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
        .onChange(of: layout?.dayStart) { _, _ in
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
        let color: Color
        var id: SliceKey { key }

        /// Set for a category slice, so it can follow the highlight.
        var categoryID: String? {
            if case .category(let id) = key { return id }
            return nil
        }
    }

    private func chartSlices(_ layout: DayLayout) -> [Slice] {
        switch mode {
        case .categories:
            return layout.activeTotals.map {
                Slice(key: .category($0.category.id), name: $0.category.name, seconds: $0.seconds, color: $0.category.color)
            }
        case .appsAndSites:
            let items = layout.usage.combined
            var slices = items.prefix(Self.sliceLimit).enumerated().map { index, item in
                Slice(key: .item(index), name: item.name, seconds: item.seconds, color: keyColor(at: index))
            }
            let rest = items.dropFirst(Self.sliceLimit).reduce(0) { $0 + $1.seconds }
            if rest > 0 {
                slices.append(Slice(key: .other, name: "Other", seconds: rest, color: Self.otherColor))
            }
            return slices
        }
    }

    /// The slice drawn at a clockwise turn from 12 o'clock. Swift Charts lays sectors out in
    /// data order, clockwise from the top, each spanning its share of the total.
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
        Self.sliceColors.indices.contains(index) ? Self.sliceColors[index] : Self.otherColor
    }

    // MARK: Donut

    @ViewBuilder
    private var donut: some View {
        if let layout, layout.activeSeconds > 0 {
            let slices = chartSlices(layout)
            let hovered = hoveredKey.flatMap { key in slices.first { $0.key == key } }
            Chart(slices) { slice in
                SectorMark(
                    angle: .value("Time", slice.seconds),
                    innerRadius: .ratio(Self.innerRatio),
                    angularInset: 1.5
                )
                .cornerRadius(3)
                .foregroundStyle(slice.color)
                .opacity(sliceOpacity(slice, hovered: hovered))
            }
            .chartLegend(.hidden)
            .chartBackground { _ in center(layout, hovered: hovered) }
            .chartOverlay { proxy in pointerTracker(proxy, slices: slices) }
            .accessibilityElement()
            .accessibilityLabel(mode == .categories ? "Screen time by category" : "Screen time by app and website")
            .accessibilityValue(
                "\(DashFormat.spoken(layout.activeSeconds)) in all. "
                    + slices.map { "\($0.name) \(DashFormat.spoken($0.seconds))" }.joined(separator: ", ")
            )
        } else {
            // An empty ring keeps the panel's shape while loading or on a day with no activity.
            ZStack {
                Circle()
                    .strokeBorder(Color.white.opacity(0.06), lineWidth: 26)
                    .frame(width: 176, height: 176)
                VStack(spacing: 2) {
                    Text(layout == nil ? "–" : DashFormat.duration(0))
                        .font(DashFont.figure(22))
                        .foregroundStyle(Dash.textSecondary)
                    Text(layout == nil ? "Loading…" : "screen time")
                        .font(DashFont.caption)
                        .foregroundStyle(Dash.textTertiary)
                }
            }
            .accessibilityElement(children: .combine)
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
    private func pointerTracker(_ proxy: ChartProxy, slices: [Slice]) -> some View {
        GeometryReader { geometry in
            let ring = DonutRing(
                plot: proxy.plotFrame.map { geometry[$0] } ?? CGRect(origin: .zero, size: geometry.size),
                innerRatio: Self.innerRatio
            )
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

    private func center(_ layout: DayLayout, hovered: Slice?) -> some View {
        VStack(spacing: 2) {
            if let hovered {
                Text(DashFormat.duration(hovered.seconds))
                    .font(DashFont.figure(24))
                Text(hovered.name)
                    .font(DashFont.caption)
                    .foregroundStyle(Dash.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(DashFormat.percent(hovered.seconds / layout.activeSeconds))
                    .font(DashFont.caption.monospacedDigit())
                    .foregroundStyle(Dash.textTertiary)
            } else {
                focusCenter(layout)
            }
        }
        .frame(maxWidth: 104)
    }

    @ViewBuilder
    private func focusCenter(_ layout: DayLayout) -> some View {
        Text(DashFormat.duration(focusedTotal?.seconds ?? layout.activeSeconds))
            .font(DashFont.figure(24))
        if let focusedTotal {
            Text(focusedTotal.category.name)
                .font(DashFont.caption)
                .foregroundStyle(Dash.textSecondary)
                .lineLimit(1)
            Text(DashFormat.percent(focusedTotal.seconds / layout.activeSeconds))
                .font(DashFont.caption.monospacedDigit())
                .foregroundStyle(Dash.textTertiary)
        } else {
            Text("screen time")
                .font(DashFont.caption)
                .foregroundStyle(Dash.textSecondary)
        }
    }

    // MARK: Categories

    @ViewBuilder
    private var categories: some View {
        if let layout, !layout.activeTotals.isEmpty {
            let hovered = hoveredKey
            VStack(spacing: 2) {
                ForEach(layout.activeTotals) { total in
                    let isOpen = focusedCategoryID == total.category.id
                    VStack(spacing: 2) {
                        ReportCategoryRow(
                            total: total,
                            share: total.seconds / layout.activeSeconds,
                            isChartHovered: hovered == .category(total.category.id),
                            isOpen: isOpen,
                            isDimmed: focusedCategoryID != nil && !isOpen
                        ) { toggleCategory(total.category.id) }
                        if isOpen {
                            CategoryItemsList(
                                total: total,
                                items: layout.usage.topItems(in: total.category.id, limit: Self.categoryItemLimit),
                                isOutsideSites: { isOutsideSites($0, in: layout) },
                                open: open,
                                review: total.category.id == ActivityDefaults.uncategorizedID ? reviewUncategorized : nil
                            )
                        }
                    }
                    .id(Self.groupID(total.category.id))
                }
            }
            .padding(.horizontal, -8)
            footnote("Select a category for its top apps and sites, highlighted on the timeline. Breaks show on the timeline but aren't counted.")
        } else {
            emptyText
        }
    }

    // MARK: Apps and websites

    @ViewBuilder
    private var appsAndSites: some View {
        if let layout, !layout.usage.combined.isEmpty {
            let items = layout.usage.combined
            let maxSeconds = items.first?.seconds ?? 1
            let shown = showsAllItems ? items[...] : items.prefix(Self.itemLimit)
            let hovered = hoveredKey
            VStack(spacing: 2) {
                ForEach(Array(shown.enumerated()), id: \.element.id) { index, item in
                    ReportUsageRow(
                        item: item,
                        share: item.seconds / layout.activeSeconds,
                        maxSeconds: maxSeconds,
                        keyColor: keyColor(at: index),
                        isOutsideSites: isOutsideSites(item, in: layout),
                        isChartHovered: Self.isHovered(rank: index, by: hovered)
                    ) { open(item.id) }
                }
            }
            .padding(.horizontal, -8)
            if items.count > Self.itemLimit {
                Button(showsAllItems ? "Show less" : "Show all \(items.count)") { showsAllItems.toggle() }
                    .buttonStyle(DashButtonStyle(kind: .quiet, compact: true))
                    .padding(.leading, -8)
            }
            footnote(appsFootnote(layout))
        } else {
            emptyText
        }
    }

    /// A browser's row that holds only its time away from a known website. Compares the app's
    /// whole day with its report row, so a row narrowed to one category reads the same way.
    private func isOutsideSites(_ item: ActivityUsage, in layout: DayLayout) -> Bool {
        guard !item.id.isWebsite, let whole = layout.usage.item(for: item.id),
              let row = layout.usage.combined.first(where: { $0.id == item.id }) else { return false }
        return whole.sessions.count > row.sessions.count
    }

    private func appsFootnote(_ layout: DayLayout) -> String {
        var text = "Time on a website counts toward that site, not its browser. Select a row for each visit."
        if layout.usage.combined.count > Self.sliceLimit {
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
        guard let layout else { return "Loading…" }
        if layout.trackedSeconds > 0 { return "Only breaks were recorded on this day." }
        if isToday { return "Your apps and sites show up here as you use your Mac." }
        return "No screen time on this day."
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
private struct ReportCategoryRow: View {
    let total: ActivityCategoryTotal
    let share: Double
    /// Its slice is under the pointer in the donut.
    let isChartHovered: Bool
    /// Open, with its apps and sites listed below and the category highlighted on the timeline.
    let isOpen: Bool
    /// Another category is open.
    let isDimmed: Bool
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
        .help(isOpen ? "Close \(total.category.name)" : "Show \(total.category.name)'s top apps and sites")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(total.category.name)
        .accessibilityValue("\(DashFormat.spoken(total.seconds)), \(DashFormat.percent(share)), \(isOpen ? "expanded" : "collapsed")")
        .accessibilityHint(
            isOpen
                ? "Hides its apps and sites and shows all categories on the timeline"
                : "Lists its top apps and sites and highlights it on the timeline"
        )
        .accessibilityAddTraits(isOpen ? [.isButton, .isSelected] : .isButton)
    }
}

/// An open category's most-used apps and websites, by their time in that category only. A
/// website is counted on its own and not again under its browser. Each opens its whole day.
private struct CategoryItemsList: View {
    let total: ActivityCategoryTotal
    let items: [ActivityUsage]
    let isOutsideSites: (ActivityUsage) -> Bool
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
                    isOutsideSites: isOutsideSites(item)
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
            Text("Time in \(total.category.name) only. Open one for its whole day.")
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
                    .foregroundStyle(Dash.textSecondary)
                Text(DashFormat.percent(share))
                    .font(DashFont.caption.monospacedDigit())
                    .foregroundStyle(Dash.textTertiary)
                    .frame(width: 34, alignment: .trailing)
                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(Dash.textTertiary)
                    .opacity(hovering ? 1 : 0.45)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(hovering ? Color.white.opacity(0.04) : .clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(helpText)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(isOutsideSites ? "\(item.name), outside websites" : item.name)
        .accessibilityValue("\(DashFormat.spoken(item.seconds)) in \(category.name), \(DashFormat.percent(share)) of the category")
        .accessibilityHint("Shows each visit on this day, in every category")
        .accessibilityAddTraits(.isButton)
    }

    private var helpText: String {
        let scope = "\(DashFormat.duration(item.seconds)) in \(category.name)."
        if item.id.isWebsite { return "\(scope) See each page and visit on \(item.name) today." }
        if isOutsideSites { return "\(scope) See \(item.name) time that wasn't on a website today." }
        return "\(scope) See each \(item.name) window and visit today."
    }
}

/// One app or website in the ranked breakdown. Opens its visits.
private struct ReportUsageRow: View {
    let item: ActivityUsage
    let share: Double
    let maxSeconds: TimeInterval
    /// This row's color in the donut: its own slice, or the shared "Other" gray.
    let keyColor: Color
    /// A browser row that holds only its time away from a known website.
    let isOutsideSites: Bool
    /// Its slice, or the Other slice it shares, is under the pointer in the donut.
    let isChartHovered: Bool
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
                        .font(DashFont.body.monospacedDigit())
                    Text(DashFormat.percent(share))
                        .font(DashFont.caption.monospacedDigit())
                        .foregroundStyle(Dash.textTertiary)
                        .frame(width: 34, alignment: .trailing)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(Dash.textTertiary)
                        .opacity(hovering ? 1 : 0.45)
                        .accessibilityHidden(true)
                }
                // Scaled to the top row so the ranking reads at a glance.
                ReportMeter(fraction: item.seconds / max(1, maxSeconds), color: keyColor)
                    .padding(.leading, 45)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(hovering ? Color.white.opacity(0.04) : .clear)
            )
            .modifier(ChartHoverHighlight(isActive: isChartHovered, color: keyColor))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(helpText)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(isOutsideSites ? "\(item.name), outside websites" : item.name)
        .accessibilityValue("\(DashFormat.spoken(item.seconds)), \(DashFormat.percent(share)), \(item.category.name)")
        .accessibilityHint("Shows each visit on this day")
        .accessibilityAddTraits(.isButton)
    }

    private var helpText: String {
        if item.id.isWebsite { return "See each page and visit on \(item.name)" }
        if isOutsideSites { return "See \(item.name) time that wasn't on a website" }
        return "See each \(item.name) window and visit"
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

/// The ring Swift Charts draws a full-circle `SectorMark` chart in: centered in the plot area,
/// as wide as its shorter side, with the hole as a share of that radius.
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
