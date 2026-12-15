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

/// One column of the week chart, with the stack it draws.
private struct WeekColumn: Identifiable {
    struct Segment: Identifiable {
        let id: String
        let name: String
        let tone: CategoryTone
        let seconds: TimeInterval
        var color: Color { tone.base }
    }

    let date: Date
    let isToday: Bool
    /// After today: nothing can be recorded yet.
    let isFuture: Bool
    /// Bottom to top.
    let segments: [Segment]
    /// All active time that day, whatever the chart shows.
    let activeSeconds: TimeInterval
    var id: Date { date }
    var seconds: TimeInterval { segments.reduce(0) { $0 + $1.seconds } }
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
                    footnote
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
        // One stacking order for the whole week, largest category at the bottom.
        let order = week.usage.activeTotals.map(\.category)
        return week.days.map { day in
            let segments: [WeekColumn.Segment]
            switch focus {
            case nil:
                segments = order.compactMap { category in
                    guard let seconds = day.totals.first(where: { $0.category.id == category.id })?.seconds,
                          seconds > 0 else { return nil }
                    return .init(id: category.id, name: category.name, tone: category.tone, seconds: seconds)
                }
            case .category(let category):
                let seconds = day.totals.first { $0.category.id == category.id }?.seconds ?? 0
                segments = seconds > 0 ? [.init(id: category.id, name: category.name, tone: category.tone, seconds: seconds)] : []
            case .item(let item, _, _):
                let seconds = Self.seconds(of: item, on: day.date, calendar: calendar)
                segments = seconds > 0 ? [.init(id: "item", name: item.name, tone: focus?.tone ?? CategoryPalette.coral, seconds: seconds)] : []
            }
            return WeekColumn(
                date: day.date, isToday: day.date == today, isFuture: day.date > today,
                segments: segments, activeSeconds: day.activeSeconds
            )
        }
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
        .animation(.easeOut(duration: 0.2), value: total)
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
            if column.isFuture {
                Text("Not yet")
                    .font(DashFont.caption)
                    .foregroundStyle(Dash.textTertiary)
            } else {
                Text(DashFormat.duration(column.seconds))
                    .font(DashFont.captionStrong.monospacedDigit())
                    .foregroundStyle(Dash.textPrimary)
                if focus != nil, column.activeSeconds > 0 {
                    Text("of \(DashFormat.duration(column.activeSeconds))")
                        .font(DashFont.caption.monospacedDigit())
                        .foregroundStyle(Dash.textTertiary)
                } else {
                    ForEach(column.segments.prefix(3)) { segment in
                        HStack(spacing: 4) {
                            CategorySwatch(color: segment.color, size: 7)
                            Text("\(segment.name) \(DashFormat.duration(segment.seconds))")
                                .font(DashFont.caption.monospacedDigit())
                                .foregroundStyle(Dash.textSecondary)
                                .lineLimit(1)
                        }
                    }
                }
            }
            Spacer(minLength: 0)
        }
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

    private var footnote: some View {
        Text(footnoteText)
            .font(DashFont.caption)
            .foregroundStyle(Dash.textTertiary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var footnoteText: String {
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
        return "\(average) Breaks aren't counted. \(action)"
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

    private static let gap: CGFloat = 1.5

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
        VStack(spacing: Self.gap) {
            ForEach(column.segments.reversed()) { segment in
                // Solid at the core so stacked days compare cleanly, with a quiet top-lit depth.
                Rectangle()
                    .fill(segment.tone.sheen)
                    .frame(height: height(for: segment.seconds))
            }
        }
        .frame(height: barHeight, alignment: .bottom)
        .clipShape(UnevenRoundedRectangle(
            topLeadingRadius: 4, bottomLeadingRadius: 1.5, bottomTrailingRadius: 1.5, topTrailingRadius: 4,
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
        let gaps = CGFloat(max(0, column.segments.count - 1)) * Self.gap
        return max(3, plotHeight * CGFloat(column.seconds / scale)) + gaps
    }

    private func height(for seconds: TimeInterval) -> CGFloat {
        guard scale > 0 else { return 0 }
        return max(1, plotHeight * CGFloat(seconds / scale))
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
        let parts = column.segments.reversed().map { "\($0.name) \(DashFormat.spoken($0.seconds))" }
        return ([DashFormat.spoken(column.seconds)] + parts.reversed()).joined(separator: ", ")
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
        return "\(dayName): \(total). Click to open the day."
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

    /// The day's stack, scaled to the busiest day shown.
    private var meter: some View {
        GeometryReader { geometry in
            let width = geometry.size.width * CGFloat(min(1, column.seconds / max(1, maxSeconds)))
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.05))
                HStack(spacing: 1) {
                    ForEach(column.segments) { segment in
                        Rectangle()
                            .fill(segment.color.opacity(0.85))
                            .frame(width: max(1, width * CGFloat(segment.seconds / max(1, column.seconds))))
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
