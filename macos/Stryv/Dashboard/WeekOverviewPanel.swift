import SwiftUI
import StryvCore

/// What the week chart shows on its own instead of every category stacked.
enum WeekChartFocus {
    case category(ActivityCategory)
    /// An app or website, within one category when `category` is set, drawn in `tone`: its
    /// category's, or its key tone in the Apps & Sites ranking.
    case item(ActivityUsage, category: ActivityCategory?, tone: CategoryTone)

    var name: String {
        switch self {
        case .category(let category): category.name
        case .item(let item, _, _): item.name
        }
    }

    var tone: CategoryTone {
        switch self {
        case .category(let category): category.tone
        case .item(_, _, let tone): tone
        }
    }

    var color: Color { tone.base }

    /// "Work", "github.com", or "github.com in Work".
    var title: String {
        switch self {
        case .category(let category): category.name
        case .item(let item, let category?, _): "\(item.name) in \(category.name)"
        case .item(let item, nil, _): item.name
        }
    }
}

/// One column of the week chart, with the stack it draws. The bar and the day list's meter
/// draw the same segments; the readout and VoiceOver also have the day's exact `totals`.
private struct WeekColumn: Identifiable {
    /// One color band. Categories too small to see on their own share a band with others and
    /// take the color of its largest member, the `name` it leads with.
    struct Segment: Identifiable {
        let id: String
        let name: String
        let tone: CategoryTone
        /// The time `name` itself has, never the band's whole time.
        let ownSeconds: TimeInterval
        /// Smaller categories drawn in this band, largest first.
        let others: [ActivityCategoryTotal]
        var color: Color { tone.base }
        var isGrouped: Bool { !others.isEmpty }
        var seconds: TimeInterval { others.reduce(ownSeconds) { $0 + $1.seconds } }

        init(id: String, name: String, tone: CategoryTone, seconds: TimeInterval) {
            self.id = id
            self.name = name
            self.tone = tone
            ownSeconds = seconds
            others = []
        }

        init(_ group: ActivityWeek.Day.ChartGroup) {
            let lead = group.totals.first { $0.category.id == group.representative.id }
            id = group.representative.id
            name = group.representative.name
            tone = group.representative.tone
            ownSeconds = lead?.seconds ?? 0
            others = group.totals.filter { $0.category.id != group.representative.id }
        }

        /// "Work 2h", or "Email 9m + 3 smaller 13m": each figure is the time of exactly what it
        /// names. The smaller ones are named in the readout's help and in VoiceOver.
        var label: String {
            let own = "\(name) \(DashFormat.duration(ownSeconds))"
            guard isGrouped else { return own }
            let rest = others.reduce(0) { $0 + $1.seconds }
            return "\(own) + \(others.count) smaller \(DashFormat.duration(rest))"
        }
    }

    let date: Date
    let isToday: Bool
    /// After today: nothing can be recorded yet.
    let isFuture: Bool
    /// Bottom to top, largest first.
    let segments: [Segment]
    /// Every category that day with its exact time, largest first.
    let totals: [ActivityCategoryTotal]
    /// All active time that day, whatever the chart shows.
    let activeSeconds: TimeInterval
    var id: Date { date }
    var seconds: TimeInterval { segments.reduce(0) { $0 + $1.seconds } }
    var hasGroupedSegments: Bool { segments.contains(where: \.isGrouped) }

    /// Where each segment starts and ends along `length`, from the base: snapped to whole
    /// pixels so neighbors meet exactly, with no seam and no gap between them.
    func edges(along length: CGFloat, displayScale: CGFloat) -> [CGFloat] {
        let total = seconds
        guard total > 0, length > 0 else { return Array(repeating: 0, count: segments.count + 1) }
        let scale = max(1, displayScale)
        var edges: [CGFloat] = [0]
        var running: TimeInterval = 0
        for segment in segments {
            running += segment.seconds
            edges.append((length * CGFloat(running / total) * scale).rounded() / scale)
        }
        edges[edges.count - 1] = length
        return edges
    }
}

/// The week as seven stacked day bars with the daily average, then the same days as a list.
/// Every day opens in the calendar; with an app or website shown, it opens that one's visits
/// on that day. Days after today stay empty.
struct WeekOverviewPanel: View {
    let week: ActivityWeek?
    let focus: WeekChartFocus?
    /// The current selection has no time in this week, so the chart shows all activity.
    let focusIsMissing: Bool
    let clearFocus: () -> Void
    let openDay: (Date) -> Void

    @State private var hoveredDay: Date?

    private static let plotHeight: CGFloat = 188
    private static let axisWidth: CGFloat = 34
    /// The bar's floor: a day with any time never draws shorter than this.
    fileprivate static let minimumBarHeight: CGFloat = 3
    /// Categories under this share of a day's time are drawn together.
    private static let minimumShare = 0.05
    /// The thinnest band a category gets on its own; on a short bar it raises the share.
    private static let minimumSegmentHeight: CGFloat = 3
    /// Most categories named in the legend before the rest are left to the report.
    private static let legendLimit = 4

    private var calendar: Calendar { .current }

    var body: some View {
        let columns = week.map(columns(for:)) ?? []
        VStack(alignment: .leading, spacing: 16) {
            DashPanel {
                VStack(alignment: .leading, spacing: 16) {
                    PanelHeader(title: "Week", systemImage: "chart.bar.xaxis") {
                        if let focus { focusChip(focus) }
                    }
                    stats(columns)
                    readout(columns)
                    chart(columns)
                    footnote(columns)
                }
            }
            DashPanel(padding: 10) {
                dayList(columns)
            }
        }
        .onChange(of: week?.interval.start) { _, _ in hoveredDay = nil }
    }

    // MARK: Data

    private func columns(for week: ActivityWeek) -> [WeekColumn] {
        let today = calendar.startOfDay(for: Date())
        // The scale the chart draws all activity at, so a band's share fits its real height.
        let axis = WeekAxis(maxSeconds: max(week.days.map(\.activeSeconds).max() ?? 0, week.averageDailySeconds))
        return week.days.map { day in
            let segments: [WeekColumn.Segment]
            switch focus {
            case nil:
                // Each day stacks its own largest category at the bottom.
                segments = day.chartGroups(minimumShare: Self.minimumShare(for: day.activeSeconds, scale: axis.top))
                    .filter { $0.seconds > 0 }
                    .map(WeekColumn.Segment.init)
            case .category(let category):
                let seconds = day.totals.first { $0.category.id == category.id }?.seconds ?? 0
                segments = seconds > 0 ? [.init(id: category.id, name: category.name, tone: category.tone, seconds: seconds)] : []
            case .item(let item, _, _):
                let seconds = Self.seconds(of: item, on: day.date, calendar: calendar)
                segments = seconds > 0 ? [.init(id: "item", name: item.name, tone: focus?.tone ?? CategoryPalette.coral, seconds: seconds)] : []
            }
            return WeekColumn(
                date: day.date, isToday: day.date == today, isFuture: day.date > today,
                segments: segments, totals: day.totals, activeSeconds: day.activeSeconds
            )
        }
    }

    /// 5% of the day, or more on a short bar so no band is thinner than a few points. A bar
    /// too short to hold two such bands draws as one, in its largest category's color.
    private static func minimumShare(for seconds: TimeInterval, scale: TimeInterval) -> Double {
        guard seconds > 0, scale > 0 else { return minimumShare }
        let height = max(minimumBarHeight, plotHeight * CGFloat(seconds / scale))
        return min(1, max(minimumShare, Double(minimumSegmentHeight / height)))
    }

    /// An item's time within one calendar day. A visit across midnight counts on each side.
    private static func seconds(of item: ActivityUsage, on date: Date, calendar: Calendar) -> TimeInterval {
        guard let day = calendar.dateInterval(of: .day, for: date) else { return 0 }
        return item.sessions.reduce(0) { total, session in
            let start = max(session.startedAt, day.start)
            let end = min(session.endedAt, day.end)
            return end > start ? total + end.timeIntervalSince(start) : total
        }
    }

    /// Days counted in the average: through today in this week, all seven in a past week.
    private func elapsedDays(_ columns: [WeekColumn]) -> Int {
        columns.filter { !$0.isFuture }.count
    }

    private func average(_ columns: [WeekColumn]) -> TimeInterval {
        if focus == nil, let week { return week.averageDailySeconds }
        let days = elapsedDays(columns)
        return days > 0 ? columns.reduce(0) { $0 + $1.seconds } / Double(days) : 0
    }

    // MARK: Stats

    private func stats(_ columns: [WeekColumn]) -> some View {
        let total = columns.reduce(0) { $0 + $1.seconds }
        let busiest = columns.filter { $0.seconds > 0 }.max { $0.seconds < $1.seconds }
        return HStack(alignment: .lastTextBaseline, spacing: 24) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Daily average")
                    .font(DashFont.captionStrong)
                    .foregroundStyle(Dash.textSecondary)
                Text(week == nil ? "–" : DashFormat.duration(average(columns)))
                    .font(DashFont.figure(30))
                    .contentTransition(.numericText())
            }
            .accessibilityElement(children: .combine)
            stat("Total", value: week == nil ? "–" : DashFormat.duration(total))
            stat(
                "Busiest day",
                value: busiest.map { "\($0.date.formatted(.dateTime.weekday(.abbreviated))) · \(DashFormat.duration($0.seconds))" } ?? "–"
            )
            Spacer(minLength: 0)
        }
        // The figures roll only when the chart is narrowed or widened. Rolling them as a week loads
        // redraws the page for about a second.
        .animation(.easeOut(duration: 0.2), value: focus.map(\.title))
    }

    private func stat(_ title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(DashFont.caption)
                .foregroundStyle(Dash.textTertiary)
            Text(value)
                .font(DashFont.bodyStrong.monospacedDigit())
                .foregroundStyle(Dash.textPrimary)
                .lineLimit(1)
        }
        .accessibilityElement(children: .combine)
    }

    /// What the chart is narrowed to, with a way back to every category.
    private func focusChip(_ focus: WeekChartFocus) -> some View {
        HStack(spacing: 6) {
            CategorySwatch(color: focus.color, size: 8)
            Text(focus.title)
                .font(DashFont.captionStrong)
                .lineLimit(1)
                .truncationMode(.middle)
            Button(action: clearFocus) {
                Image(systemName: "xmark")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(Dash.textSecondary)
                    .frame(width: 14, height: 14)
                    .background(Circle().fill(Color.white.opacity(0.08)))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help("Show all screen time (Esc)")
            .accessibilityLabel("Show all screen time")
        }
        .padding(.leading, 8)
        .padding(.trailing, 4)
        .padding(.vertical, 3)
        .background(Capsule().fill(focus.color.opacity(0.14)))
        .overlay(Capsule().strokeBorder(focus.color.opacity(0.35)))
        .frame(maxWidth: 240, alignment: .trailing)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Showing \(focus.title)")
    }

    // MARK: Readout

    /// The hovered day's breakdown, or a key to the chart's colors. Keeps its height either way
    /// so hovering doesn't move the bars.
    @ViewBuilder
    private func readout(_ columns: [WeekColumn]) -> some View {
        Group {
            if let hoveredDay, let column = columns.first(where: { $0.date == hoveredDay }) {
                dayReadout(column)
            } else if focusIsMissing {
                HStack(spacing: 8) {
                    Text("No time for this selection. Showing the whole week.")
                        .font(DashFont.caption)
                        .foregroundStyle(Dash.textSecondary)
                    Button("Clear", action: clearFocus)
                        .buttonStyle(.plain)
                        .font(DashFont.captionStrong)
                        .foregroundStyle(Dash.accent)
                        .accessibilityLabel("Clear weekly selection")
                }
            } else {
                legend
            }
        }
        .frame(maxWidth: .infinity, minHeight: 18, alignment: .leading)
    }

    private func dayReadout(_ column: WeekColumn) -> some View {
        HStack(spacing: 12) {
            Text(column.date.formatted(.dateTime.weekday(.wide).month(.abbreviated).day()))
                .font(DashFont.captionStrong)
                .fixedSize()
            if column.isFuture {
                Text("Not yet")
                    .font(DashFont.caption)
                    .foregroundStyle(Dash.textTertiary)
            } else {
                Text(DashFormat.duration(column.seconds))
                    .font(DashFont.captionStrong.monospacedDigit())
                    .foregroundStyle(Dash.textPrimary)
                    .fixedSize()
                if focus != nil, column.activeSeconds > 0 {
                    Text("of \(DashFormat.duration(column.activeSeconds))")
                        .font(DashFont.caption.monospacedDigit())
                        .foregroundStyle(Dash.textTertiary)
                } else {
                    // As many bands as fit, largest first, always including a shared one.
                    ViewThatFits(in: .horizontal) {
                        ForEach(Array(stride(from: column.segments.count, to: 0, by: -1)), id: \.self) { limit in
                            segmentReadout(column, limit: limit)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .layoutPriority(1)
                }
            }
            Spacer(minLength: 0)
        }
    }

    private func segmentReadout(_ column: WeekColumn, limit: Int) -> some View {
        let shown = Self.readoutSegments(column.segments, limit: limit)
        return HStack(spacing: 12) {
            ForEach(shown) { segment in
                HStack(spacing: 4) {
                    CategorySwatch(color: segment.color, size: 7)
                    Text(segment.label)
                        .font(DashFont.caption.monospacedDigit())
                        .foregroundStyle(Dash.textSecondary)
                        .lineLimit(1)
                }
            }
            if column.segments.count > shown.count {
                Text("+\(column.segments.count - shown.count) more")
                    .font(DashFont.caption)
                    .foregroundStyle(Dash.textTertiary)
                    .lineLimit(1)
            }
        }
        .fixedSize()
    }

    /// The first `limit` bands in stacking order. A shared band is the smallest, so when it
    /// wouldn't make the cut it takes the last place: the readout always says what it holds.
    private static func readoutSegments(_ segments: [WeekColumn.Segment], limit: Int) -> [WeekColumn.Segment] {
        let first = Array(segments.prefix(limit))
        guard limit > 0, !first.contains(where: \.isGrouped),
              let grouped = segments.dropFirst(limit).first(where: \.isGrouped) else { return first }
        return first.dropLast() + [grouped]
    }

    @ViewBuilder
    private var legend: some View {
        if focus == nil, let totals = week?.usage.activeTotals, !totals.isEmpty {
            HStack(spacing: 12) {
                ForEach(totals.prefix(Self.legendLimit)) { total in
                    HStack(spacing: 4) {
                        CategorySwatch(color: total.category.color, size: 7)
                        Text(total.category.name)
                            .font(DashFont.caption)
                            .foregroundStyle(Dash.textSecondary)
                            .lineLimit(1)
                    }
                }
                if totals.count > Self.legendLimit {
                    Text("+\(totals.count - Self.legendLimit) more")
                        .font(DashFont.caption)
                        .foregroundStyle(Dash.textTertiary)
                }
            }
            .accessibilityHidden(true)
        } else if let focus {
            Text("\(focus.title) on each day. Point at a day for its time.")
                .font(DashFont.caption)
                .foregroundStyle(Dash.textTertiary)
        } else {
            Text(" ").font(DashFont.caption)
        }
    }

    // MARK: Chart

    private func chart(_ columns: [WeekColumn]) -> some View {
        let maxSeconds = max(columns.map(\.seconds).max() ?? 0, average(columns))
        let axis = WeekAxis(maxSeconds: maxSeconds)
        let average = average(columns)
        return VStack(spacing: 6) {
            ZStack(alignment: .topLeading) {
                grid(axis, average: average)
                HStack(alignment: .bottom, spacing: 8) {
                    if columns.isEmpty {
                        // Loading: seven empty slots keep the chart's shape.
                        ForEach(0..<7, id: \.self) { _ in
                            Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                    } else {
                        ForEach(columns) { column in
                            WeekBar(
                                column: column,
                                scale: axis.top,
                                plotHeight: Self.plotHeight,
                                isHovered: hoveredDay == column.date,
                                isDimmed: hoveredDay != nil && hoveredDay != column.date,
                                focus: focus,
                                open: { openDay(column.date) }
                            )
                            .onHover { inside in
                                if inside { hoveredDay = column.date } else if hoveredDay == column.date { hoveredDay = nil }
                            }
                        }
                    }
                }
                .padding(.trailing, Self.axisWidth)
                if average > 0 {
                    averageLine(average, axis: axis)
                }
            }
            .frame(height: Self.plotHeight)
            .animation(.spring(response: 0.35, dampingFraction: 0.85), value: focus.map(\.title))

            HStack(spacing: 8) {
                ForEach(columns.isEmpty ? placeholderDays : columns.map(\.date), id: \.self) { date in
                    dayLabel(date)
                }
            }
            .padding(.trailing, Self.axisWidth)
            .accessibilityHidden(true)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(focus.map { "\($0.title) by day" } ?? "Screen time by day")
    }

    /// Weekday slots for the loading chart, from the calendar's first weekday.
    private var placeholderDays: [Date] {
        guard let start = calendar.dateInterval(of: .weekOfYear, for: Date())?.start else { return [] }
        return (0..<7).compactMap { calendar.date(byAdding: .day, value: $0, to: start) }
    }

    private func dayLabel(_ date: Date) -> some View {
        let today = calendar.isDateInToday(date)
        let isFuture = calendar.startOfDay(for: date) > calendar.startOfDay(for: Date())
        let hovered = hoveredDay == date
        return VStack(spacing: 1) {
            Text(date.formatted(.dateTime.weekday(.abbreviated)))
                .font(today ? DashFont.captionStrong : DashFont.caption)
                .foregroundStyle(today || hovered ? Dash.textPrimary : (isFuture ? Dash.textTertiary : Dash.textSecondary))
            Text(date.formatted(.dateTime.day()))
                .font(DashFont.caption.monospacedDigit())
                .foregroundStyle(today ? Dash.accent : Dash.textTertiary)
        }
        .frame(maxWidth: .infinity)
    }

    /// Hour lines with their labels. A label that would sit under the average's is left out.
    private func grid(_ axis: WeekAxis, average: TimeInterval) -> some View {
        let averageY = Self.plotHeight * (1 - CGFloat(min(average, axis.top) / axis.top))
        return ZStack(alignment: .topLeading) {
            ForEach(axis.ticks, id: \.self) { tick in
                let y = Self.plotHeight * (1 - CGFloat(tick / axis.top))
                let hidesLabel = average > 0 && abs(y - averageY) < 13
                HStack(spacing: 6) {
                    Rectangle()
                        .fill(tick == 0 ? Dash.hairline : Dash.grid)
                        .frame(height: 1)
                    Text(tick == 0 ? "0" : DashFormat.duration(tick))
                        .font(DashFont.caption.monospacedDigit())
                        .foregroundStyle(Dash.textTertiary)
                        .opacity(hidesLabel ? 0 : 1)
                        .frame(width: Self.axisWidth - 6, alignment: .leading)
                }
                .frame(height: 12)
                .offset(y: y - 6)
            }
        }
        .accessibilityHidden(true)
    }

    private func averageLine(_ average: TimeInterval, axis: WeekAxis) -> some View {
        let y = Self.plotHeight * (1 - CGFloat(min(average, axis.top) / axis.top))
        return HStack(spacing: 6) {
            Line()
                .stroke(Dash.positive.opacity(0.85), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                .frame(height: 1)
            Text("avg")
                .font(DashFont.captionStrong)
                .foregroundStyle(Dash.positive)
                .fixedSize()
                .frame(width: Self.axisWidth - 6, alignment: .leading)
        }
        .frame(height: 12)
        .offset(y: y - 6)
        .allowsHitTesting(false)
        .help("Daily average \(DashFormat.duration(average))")
        .accessibilityHidden(true)
    }

    private func footnote(_ columns: [WeekColumn]) -> some View {
        Text(footnoteText(columns))
            .font(DashFont.caption)
            .foregroundStyle(Dash.textTertiary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func footnoteText(_ columns: [WeekColumn]) -> String {
        guard let week else { return "Loading…" }
        let today = calendar.startOfDay(for: Date())
        let elapsed = week.days.filter { $0.date <= today }.count
        let average = elapsed < week.days.count
            ? "The average counts the \(elapsed) \(elapsed == 1 ? "day" : "days") so far, today included."
            : "The average counts all \(week.days.count) days."
        let action = focus.map { focus -> String in
            if case .item(let item, _, _) = focus { return "Select a day to see each \(item.name) visit then." }
            return "Select a day to open it with \(focus.name) highlighted."
        } ?? "Select a day to open it in the calendar."
        let grouping = focus == nil && columns.contains(where: \.hasGroupedSegments)
            ? " Categories too small to see on a day share a band in the color of the largest of them; point at the day for each one's time."
            : ""
        return "\(average) Breaks aren't counted.\(grouping) \(action)"
    }

    // MARK: Day list

    private func dayList(_ columns: [WeekColumn]) -> some View {
        let maxSeconds = max(1, columns.map(\.seconds).max() ?? 1)
        return VStack(alignment: .leading, spacing: 2) {
            Text("Days")
                .font(DashFont.captionStrong)
                .foregroundStyle(Dash.textSecondary)
                .padding(.horizontal, 8)
                .padding(.top, 2)
                .padding(.bottom, 4)
                .accessibilityAddTraits(.isHeader)
            if columns.isEmpty {
                Text("Loading…")
                    .font(DashFont.body)
                    .foregroundStyle(Dash.textSecondary)
                    .padding(.horizontal, 8)
                    .padding(.bottom, 6)
            }
            ForEach(columns.reversed()) { column in
                WeekDayRow(
                    column: column, maxSeconds: maxSeconds, focus: focus,
                    isHovered: hoveredDay == column.date
                ) { openDay(column.date) }
                .onHover { inside in
                    if inside { hoveredDay = column.date } else if hoveredDay == column.date { hoveredDay = nil }
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Days of the week")
    }
}

// MARK: - Axis

/// Round hour or minute steps for the chart, with room above the busiest day.
private struct WeekAxis {
    let step: TimeInterval
    let top: TimeInterval

    init(maxSeconds: TimeInterval) {
        let steps: [TimeInterval] = [15, 30, 60, 120, 180, 240, 360, 480].map { $0 * 60 }
        let target = max(maxSeconds, 60 * 60)
        let step = steps.first { (target / $0).rounded(.up) <= 4 } ?? 12 * 3600
        self.step = step
        top = max(step, (target / step).rounded(.up) * step)
    }

    var ticks: [TimeInterval] {
        stride(from: 0, through: top, by: step).map { $0 }
    }
}

private struct Line: Shape {
    func path(in rect: CGRect) -> Path {
        Path { path in
            path.move(to: CGPoint(x: rect.minX, y: rect.midY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
        }
    }
}

// MARK: - Bar

/// One day's stacked bar. Opens the day in the calendar.
private struct WeekBar: View {
    let column: WeekColumn
    let scale: TimeInterval
    let plotHeight: CGFloat
    let isHovered: Bool
    let isDimmed: Bool
    let focus: WeekChartFocus?
    let open: () -> Void

    @Environment(\.displayScale) private var displayScale

    var body: some View {
        Button(action: open) {
            ZStack(alignment: .bottom) {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(isHovered ? Color.white.opacity(0.05) : .clear)
                if column.isFuture {
                    // A day still to come: an outline on the baseline, never a zero bar.
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .strokeBorder(Dash.textTertiary.opacity(0.5), style: StrokeStyle(lineWidth: 1, dash: [2, 2]))
                        .frame(height: 6)
                        .frame(maxWidth: 40)
                        .padding(.horizontal, 6)
                } else {
                    stack
                        .frame(maxWidth: 40)
                        .padding(.horizontal, 6)
                        .opacity(isDimmed ? 0.5 : 1)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(column.isFuture)
        .help(helpText)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityValue(accessibilityValue)
        .accessibilityHint(column.isFuture ? "" : hint)
    }

    private var stack: some View {
        let height = barHeight
        let edges = column.edges(along: height, displayScale: displayScale)
        let radius = min(4, height / 2)
        return ZStack(alignment: .bottom) {
            ForEach(Array(column.segments.enumerated()), id: \.element.id) { index, segment in
                // Solid at the core so stacked days compare cleanly, with a quiet top-lit depth
                // whose lift marks where one band meets the next.
                Rectangle()
                    .fill(segment.tone.sheen)
                    .frame(height: edges[index + 1] - edges[index])
                    .offset(y: -edges[index])
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: height, alignment: .bottom)
        // One silhouette for the whole bar: its bands meet edge to edge inside it.
        .clipShape(UnevenRoundedRectangle(
            topLeadingRadius: radius, bottomLeadingRadius: min(1.5, radius),
            bottomTrailingRadius: min(1.5, radius), topTrailingRadius: radius,
            style: .continuous
        ))
        .overlay(alignment: .bottom) {
            if column.seconds == 0 {
                // No time: a hairline so the day doesn't read as missing.
                Capsule().fill(Color.white.opacity(0.12)).frame(height: 2)
            }
        }
    }

    private var barHeight: CGFloat {
        guard column.seconds > 0, scale > 0 else { return 0 }
        let height = max(WeekOverviewPanel.minimumBarHeight, plotHeight * CGFloat(column.seconds / scale))
        return (height * displayScale).rounded() / max(1, displayScale)
    }

    private var dayName: String {
        column.date.formatted(.dateTime.weekday(.wide).month(.wide).day())
    }

    private var accessibilityLabel: String {
        column.isToday ? "\(dayName), today" : dayName
    }

    private var accessibilityValue: String {
        if column.isFuture { return "Not yet" }
        if let focus {
            return "\(focus.title) \(DashFormat.spoken(column.seconds)), of \(DashFormat.spoken(column.activeSeconds)) in all"
        }
        // Each category's own time, whether or not the chart draws it apart.
        let parts = column.totals.map { "\($0.category.name) \(DashFormat.spoken($0.seconds))" }
        return ([DashFormat.spoken(column.seconds)] + parts).joined(separator: ", ")
    }

    private var hint: String {
        if case .item(let item, _, _) = focus, column.seconds > 0 { return "Shows each \(item.name) visit on this day" }
        return "Opens this day in the calendar"
    }

    private var helpText: String {
        if column.isFuture { return "\(dayName) hasn't happened yet" }
        let total = DashFormat.duration(column.seconds)
        if case .item(let item, _, _) = focus, column.seconds > 0 {
            return "\(dayName): \(total) in \(item.name). Click to see each visit."
        }
        if let focus { return "\(dayName): \(total) in \(focus.name). Click to open the day." }
        let shared = column.segments.filter(\.isGrouped).map(Self.sharedBandHelp)
        return (["\(dayName): \(total)."] + shared + ["Click to open the day."]).joined(separator: " ")
    }

    /// "Email 9m, Chat 3m and Notes 1m share Email's color, too small to draw apart." Each
    /// category keeps its own time; only the color is shared.
    private static func sharedBandHelp(_ segment: WeekColumn.Segment) -> String {
        let parts = [(segment.name, segment.ownSeconds)] + segment.others.map { ($0.category.name, $0.seconds) }
        let named = parts.map { "\($0.0) \(DashFormat.duration($0.1))" }
        let list = named.count > 1 ? named.dropLast().joined(separator: ", ") + " and " + named[named.count - 1] : named.joined()
        return "\(list) share \(segment.name)'s color, too small to draw apart."
    }
}

// MARK: - Day row

/// One day in the list under the chart: its date, its time as the chart shows it, and a way
/// into that day. Names the day in full so a weekly figure never reads as a daily one.
private struct WeekDayRow: View {
    let column: WeekColumn
    let maxSeconds: TimeInterval
    let focus: WeekChartFocus?
    let isHovered: Bool
    let action: () -> Void
    @State private var hovering = false
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                HStack(spacing: 6) {
                    Text(column.date.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day()))
                        .font(column.isToday ? DashFont.bodyStrong : DashFont.body)
                        .foregroundStyle(column.isFuture ? Dash.textTertiary : Dash.textPrimary)
                        .lineLimit(1)
                    if column.isToday {
                        Text("Today")
                            .font(DashFont.captionStrong)
                            .foregroundStyle(Dash.accent)
                    }
                }
                .frame(width: 150, alignment: .leading)
                meter
                Text(column.isFuture ? "–" : DashFormat.duration(column.seconds))
                    .font(DashFont.body.monospacedDigit())
                    .foregroundStyle(column.seconds > 0 ? Dash.textPrimary : Dash.textTertiary)
                    .frame(width: 64, alignment: .trailing)
                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(Dash.textTertiary)
                    .opacity(column.isFuture ? 0 : (hovering ? 1 : 0.45))
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(hovering || isHovered ? Color.white.opacity(0.045) : .clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(column.isFuture)
        .onHover { hovering = $0 }
        .help(helpText)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(column.date.formatted(.dateTime.weekday(.wide).month(.wide).day()) + (column.isToday ? ", today" : ""))
        .accessibilityValue(column.isFuture ? "Not yet" : valueText)
        .accessibilityHint(column.isFuture ? "" : hintText)
        .accessibilityAddTraits(.isButton)
    }

    /// The day's stack, scaled to the busiest day shown, in the chart's own bands.
    private var meter: some View {
        GeometryReader { geometry in
            let width = geometry.size.width * CGFloat(min(1, column.seconds / max(1, maxSeconds)))
            let edges = column.edges(along: width, displayScale: displayScale)
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.05))
                ZStack(alignment: .leading) {
                    ForEach(Array(column.segments.enumerated()), id: \.element.id) { index, segment in
                        Rectangle()
                            .fill(segment.color.opacity(0.85))
                            .frame(width: edges[index + 1] - edges[index])
                            .offset(x: edges[index])
                    }
                }
                .frame(width: width, alignment: .leading)
                .clipShape(Capsule())
            }
        }
        .frame(height: 4)
        .accessibilityHidden(true)
    }

    private var valueText: String {
        guard let focus else { return DashFormat.spoken(column.seconds) }
        return "\(DashFormat.spoken(column.seconds)) in \(focus.title)"
    }

    private var isItemDay: Bool {
        if case .item = focus { return column.seconds > 0 }
        return false
    }

    private var hintText: String {
        if isItemDay, let focus { return "Shows each \(focus.name) visit on this day" }
        return "Opens this day in the calendar"
    }

    private var helpText: String {
        let day = column.date.formatted(.dateTime.weekday(.wide).month(.wide).day())
        if column.isFuture { return "\(day) hasn't happened yet" }
        if isItemDay, let focus { return "See each \(focus.name) visit on \(day)" }
        if let focus { return "Open \(day) with \(focus.name) highlighted" }
        return "Open \(day) in the calendar"
    }
}

// MARK: - Formatting

extension DashFormat {
    /// "This Week", "Last Week", or "Nov 29 – Dec 5".
    static func weekTitle(_ interval: DateInterval) -> String {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        if interval.contains(today) { return "This Week" }
        if let lastWeek = calendar.date(byAdding: .day, value: -7, to: today), interval.contains(lastWeek) { return "Last Week" }
        return weekRange(interval, wide: false)
    }

    /// "November 29 – December 5, 2026".
    static func weekSubtitle(_ interval: DateInterval) -> String {
        weekRange(interval, wide: true)
    }

    /// The week's first and last day. Wide adds the year.
    private static func weekRange(_ interval: DateInterval, wide: Bool) -> String {
        let calendar = Calendar.current
        let lastDay = calendar.date(byAdding: .day, value: -1, to: interval.end) ?? interval.end
        let range = interval.start..<lastDay
        if wide { return range.formatted(.interval.month(.wide).day().year()) }
        return range.formatted(.interval.month(.abbreviated).day())
    }
}
