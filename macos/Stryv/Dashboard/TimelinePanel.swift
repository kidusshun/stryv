import SwiftUI
import StryvCore

/// The day as a calendar column: a 24-hour ribbon for the overview, then an hour grid with
/// each stretch of activity as a block in its category's color.
struct TimelinePanel: View {
    let layout: DayLayout?
    let isToday: Bool
    let isLoading: Bool
    let status: TrackingStatus
    @Binding var selectedBlockID: String?
    let focusedCategoryID: String?
    var devices: ActivityDeviceFilter = .mac

    static let hourHeight: CGFloat = 60
    /// The phone's share of the width when the Mac and the phone each have a lane.
    private static let phoneLaneShare: CGFloat = 0.38
    private static let laneSpacing: CGFloat = 8
    /// Shortest a block is drawn, so a brief one stays visible and clickable.
    fileprivate static let minimumBlockHeight: CGFloat = 5
    private static let gutter: CGFloat = 52

    @State private var scrolledDay: Date?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            PanelHeader(title: "Timeline", systemImage: "calendar.day.timeline.left") {
                if isToday {
                    TimelineView(.everyMinute) { context in
                        Text("Now \(DashFormat.time(context.date))")
                            .font(DashFont.caption.monospacedDigit())
                            .foregroundStyle(Dash.textSecondary)
                    }
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 16)

            DayRibbon(layout: layout, isToday: isToday, focusedCategoryID: focusedCategoryID, selectedBlockID: $selectedBlockID)
                .padding(.horizontal, 18)
                .padding(.top, 14)
                .padding(.bottom, showsLaneTitles ? 8 : 12)

            if let layout, showsLaneTitles {
                laneTitles(layout)
                    .padding(.leading, Self.gutter + 8)
                    .padding(.trailing, 14)
                    .padding(.bottom, 8)
            }

            DashHairline()

            GeometryReader { viewport in
                ScrollViewReader { proxy in
                    ScrollView {
                        ZStack(alignment: .topLeading) {
                            HourGrid(gutter: Self.gutter, hourHeight: Self.hourHeight)
                            if let layout {
                                BlockLanes(
                                    layout: layout, opening: opening(layout, height: viewport.size.height),
                                    selectedBlockID: $selectedBlockID, focusedCategoryID: focusedCategoryID
                                )
                                .padding(.leading, Self.gutter + 8)
                                .padding(.trailing, 14)
                                if isToday {
                                    NowLine(dayStart: layout.dayStart, gutter: Self.gutter, hourHeight: Self.hourHeight)
                                }
                            }
                        }
                        .frame(height: Self.hourHeight * 24 + 16)
                        .padding(.top, 8)
                    }
                    .scrollIndicators(.automatic)
                    .overlay { emptyState }
                    .onChange(of: layout?.dayStart) { _, _ in scrollIfNeeded(proxy) }
                    .onAppear { scrollIfNeeded(proxy) }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(RoundedRectangle(cornerRadius: Dash.corner, style: .continuous).fill(Dash.surface))
        .overlay(RoundedRectangle(cornerRadius: Dash.corner, style: .continuous).strokeBorder(Dash.hairline))
        .clipShape(RoundedRectangle(cornerRadius: Dash.corner, style: .continuous))
        .padding(.bottom, 24)
    }

    private var showsLaneTitles: Bool { (layout?.lanes.count ?? 0) > 1 }

    /// Where each lane sits across the width: the Mac wide on the left, the phone narrower on the right.
    fileprivate static func laneFrames(count: Int, width: CGFloat) -> [(x: CGFloat, width: CGFloat)] {
        guard count > 1 else { return [(0, width)] }
        let phone = ((width - laneSpacing) * phoneLaneShare).rounded()
        return [(0, width - laneSpacing - phone), (width - phone, phone)]
    }

    private func laneTitles(_ layout: DayLayout) -> some View {
        GeometryReader { geometry in
            let frames = Self.laneFrames(count: layout.lanes.count, width: geometry.size.width)
            ForEach(Array(layout.lanes.enumerated()), id: \.element.id) { index, lane in
                Label(lane.title, systemImage: lane.device == .phone ? "iphone" : "laptopcomputer")
                    .font(DashFont.captionStrong)
                    .foregroundStyle(Dash.textSecondary)
                    .frame(width: frames[index].width, alignment: .leading)
                    .offset(x: frames[index].x)
            }
        }
        .frame(height: 14)
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private var emptyState: some View {
        if let layout, layout.blocks.isEmpty, !isLoading {
            VStack(spacing: 6) {
                Image(systemName: emptySymbol)
                    .font(.system(size: 20, weight: .light))
                    .foregroundStyle(Dash.textTertiary)
                Text(emptyTitle)
                    .font(DashFont.bodyStrong)
                Text(emptyMessage)
                    .font(DashFont.caption)
                    .foregroundStyle(Dash.textSecondary)
                    .multilineTextAlignment(.center)
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 18)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Dash.surfaceRaised))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Dash.hairline))
            .accessibilityElement(children: .combine)
        }
    }

    private var emptySymbol: String {
        status == .paused ? "pause.circle" : "clock"
    }

    private var emptyTitle: String {
        if devices == .phone { return isToday ? "No iPhone activity yet today" : "No iPhone activity on this day" }
        return isToday ? "Nothing tracked yet today" : "Nothing tracked on this day"
    }

    private var emptyMessage: String {
        if devices == .phone {
            return "iPhone Screen Time reaches this Mac through iCloud, sometimes hours later."
        }
        guard isToday else { return "Stryv wasn't recording, or you were away from the Mac." }
        switch status {
        case .paused: return "Tracking is paused. Resume it from the sidebar."
        case .unavailable: return "Tracking isn't available right now."
        default: return "Your apps and sites show up here as you work."
        }
    }

    /// Today opens with the current hour in the middle; another day at its first activity.
    private func openingHour(_ layout: DayLayout) -> Int {
        isToday ? Calendar.current.component(.hour, from: Date()) : layout.firstActiveHour ?? 8
    }

    /// The part of the day in view once it has scrolled to its opening hour.
    private func opening(_ layout: DayLayout, height: CGFloat) -> ClosedRange<CGFloat> {
        let target = CGFloat(openingHour(layout)) * Self.hourHeight - (isToday ? height / 2 : 0)
        let top = max(0, min(target, Self.hourHeight * 24 - height))
        return top...(top + height)
    }

    private func scrollIfNeeded(_ proxy: ScrollViewProxy) {
        guard let layout, scrolledDay != layout.dayStart else { return }
        scrolledDay = layout.dayStart
        // Scrolled once per day shown, so it costs nothing while the dashboard stays open.
        let hour = openingHour(layout)
        let anchor = isToday ? UnitPoint.center : UnitPoint(x: 0, y: 0.06)
        DispatchQueue.main.async {
            proxy.scrollTo(HourGrid.anchorID(hour), anchor: anchor)
        }
    }
}

// MARK: - Grid

private struct HourGrid: View {
    let gutter: CGFloat
    let hourHeight: CGFloat

    static func anchorID(_ hour: Int) -> String { "hour-\(hour)" }

    var body: some View {
        VStack(spacing: 0) {
            ForEach(0..<25, id: \.self) { hour in
                HStack(alignment: .top, spacing: 8) {
                    Text(hour == 24 ? "" : DashFormat.hourLabel(hour))
                        .font(DashFont.caption.monospacedDigit())
                        .foregroundStyle(Dash.textTertiary)
                        .frame(width: gutter - 8, alignment: .trailing)
                        .offset(y: -7)
                    Rectangle()
                        .fill(Dash.grid)
                        .frame(height: 1)
                }
                .frame(height: hour == 24 ? 1 : hourHeight, alignment: .top)
                .id(Self.anchorID(hour))
            }
        }
        .accessibilityHidden(true)
    }
}

private struct NowLine: View {
    let dayStart: Date
    let gutter: CGFloat
    let hourHeight: CGFloat

    var body: some View {
        TimelineView(.everyMinute) { context in
            let y = CGFloat(context.date.timeIntervalSince(dayStart) / 3600) * hourHeight
            HStack(spacing: 0) {
                Circle()
                    .fill(Dash.accent)
                    .frame(width: 7, height: 7)
                Rectangle()
                    .fill(Dash.accent.opacity(0.85))
                    .frame(height: 1.5)
            }
            .padding(.leading, gutter + 1)
            .offset(y: y - 3.5)
            .shadow(color: Dash.accent.opacity(0.6), radius: 4)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}

// MARK: - Blocks

/// Each lane's blocks, placed so they never overlap, even when short ones need their minimum
/// height. Only the blocks near the visible hours are built: a busy day has far more of them
/// than fit on screen, and each one costs memory and layout time.
private struct BlockLanes: View {
    let layout: DayLayout
    /// The part expected to be in view, until the timeline has scrolled.
    let opening: ClosedRange<CGFloat>
    @Binding var selectedBlockID: String?
    let focusedCategoryID: String?

    /// The part of the day being built, moved in steps so scrolling rarely changes it.
    @State private var built: ClosedRange<CGFloat>?
    /// VoiceOver lists the whole day without scrolling through it.
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver

    private static let step: CGFloat = 240

    var body: some View {
        GeometryReader { geometry in
            let laneFrames = TimelinePanel.laneFrames(count: layout.lanes.count, width: geometry.size.width)
            let range = built ?? (opening.lowerBound - Self.step)...(opening.upperBound + Self.step)
            ForEach(Array(layout.lanes.enumerated()), id: \.element.id) { laneIndex, lane in
                ForEach(placed(lane, in: range)) { placed in
                    TimelineBlockView(
                        block: placed.block,
                        width: laneFrames[laneIndex].width,
                        height: placed.height,
                        isSelected: selectedBlockID == placed.id,
                        focusedCategoryID: focusedCategoryID,
                        device: layout.lanes.count > 1 ? lane.title : nil
                    ) {
                        selectedBlockID = selectedBlockID == placed.id ? nil : placed.id
                    }
                    .equatable()
                    .frame(width: laneFrames[laneIndex].width, height: placed.height)
                    .offset(x: laneFrames[laneIndex].x, y: placed.top)
                }
            }
        }
        .background {
            GeometryReader { geometry in
                let range = Self.range(around: geometry.bounds(of: .scrollView))
                Color.clear.onChange(of: range) { _, range in
                    if let range { built = range }
                }
            }
        }
    }

    private struct Placed: Identifiable {
        let block: TimelineBlock
        let top: CGFloat
        let height: CGFloat
        var id: String { block.id }
    }

    private func placed(_ lane: TimelineLane, in range: ClosedRange<CGFloat>) -> [Placed] {
        let frames = ActivityTimeline.frames(
            for: lane.blocks, dayStart: layout.dayStart, pointsPerHour: Double(TimelinePanel.hourHeight),
            minimumHeight: Double(TimelinePanel.minimumBlockHeight), spacing: 1
        )
        return zip(lane.blocks, frames).compactMap { block, frame in
            let top = CGFloat(frame.top), height = CGFloat(frame.height)
            guard voiceOver || (top <= range.upperBound && top + height >= range.lowerBound) else { return nil }
            return Placed(block: block, top: top, height: height)
        }
    }

    /// The visible part and at least one step on either side of it.
    private static func range(around visible: CGRect?) -> ClosedRange<CGFloat>? {
        guard let visible, visible.height > 0 else { return nil }
        let first = (visible.minY / step).rounded(.down) - 1
        let last = (visible.maxY / step).rounded(.up) + 1
        return (first * step)...(last * step)
    }
}

/// One block: a single category, or a mixed cluster of brief stretches with a striped edge
/// showing its makeup. A mixed block is labeled by its longest category, the rest after it.
private struct TimelineBlockView: View, Equatable {
    /// A reload brings the same blocks again, and only the ones that look different redraw.
    static func == (left: Self, right: Self) -> Bool {
        left.width == right.width && left.height == right.height && left.isSelected == right.isSelected
            && left.focusedCategoryID == right.focusedCategoryID && left.device == right.device
            && left.block.looksSame(as: right.block)
    }

    let block: TimelineBlock
    let width: CGFloat
    let height: CGFloat
    let isSelected: Bool
    let focusedCategoryID: String?
    /// The lane's device, spoken when the timeline shows more than one.
    var device: String? = nil
    let action: () -> Void
    @State private var hovering = false

    private var isDimmed: Bool {
        guard let focusedCategoryID else { return false }
        return !block.contains(focusedCategoryID)
    }

    /// The block's category tone. A mixed block takes the focused category's tone while
    /// that category is highlighted, so its share reads as part of the filter.
    private var tint: CategoryTone {
        if let focusedCategoryID, let part = block.composition.first(where: { $0.category.id == focusedCategoryID }) {
            return part.category.tone
        }
        return block.category.tone
    }

    var body: some View {
        let tone = tint
        let color = tone.base
        let corner = min(6, height / 2)
        Button(action: action) {
            HStack(spacing: 0) {
                edge(color: color)
                    .frame(width: 3)
                if height >= 18 {
                    label
                        .padding(.horizontal, 8)
                        .padding(.vertical, height >= 34 ? 6 : 2)
                }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(CategoryWash(tone: tone, opacity: fillOpacity))
            .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
            .overlay {
                if isSelected {
                    RoundedRectangle(cornerRadius: corner, style: .continuous)
                        .strokeBorder(color, lineWidth: 1.5)
                } else if block.isMixed && height >= 10 {
                    RoundedRectangle(cornerRadius: corner, style: .continuous)
                        .strokeBorder(color.opacity(0.35), style: StrokeStyle(lineWidth: 1, dash: [3, 2]))
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(isDimmed ? 0.25 : 1)
        .onHover { hovering = $0 }
        .help(helpText)
        .accessibilityLabel(accessibilityText)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityHint(block.isMixed ? "Shows the categories and sessions in this stretch" : "Shows the sessions in this block")
    }

    private var fillOpacity: Double {
        let base = block.isMixed ? 0.13 : 0.18
        return isSelected ? base + 0.16 : (hovering ? base + 0.08 : base)
    }

    /// A solid category edge, or for a mixed block one stripe per category sized by its time.
    @ViewBuilder
    private func edge(color: Color) -> some View {
        if block.isMixed {
            GeometryReader { geometry in
                VStack(spacing: 0) {
                    ForEach(block.composition) { part in
                        Rectangle()
                            .fill(part.category.color)
                            .opacity(focusedCategoryID == nil || focusedCategoryID == part.category.id ? 1 : 0.3)
                            .frame(height: geometry.size.height * part.seconds / max(1, block.trackedSeconds))
                    }
                }
            }
        } else {
            Rectangle().fill(color)
        }
    }

    @ViewBuilder
    private var label: some View {
        if height >= 34 {
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    headline(size: 11.5)
                    Spacer(minLength: 6)
                    duration
                }
                Text(summary)
                    .font(DashFont.caption)
                    .foregroundStyle(Dash.textSecondary)
                    .lineLimit(height >= 56 && !block.isMixed ? 2 : 1)
                if height >= 56 && block.isMixed && focusedShare != nil {
                    Text(appSummary)
                        .font(DashFont.caption)
                        .foregroundStyle(Dash.textTertiary)
                        .lineLimit(1)
                }
            }
        } else {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                headline(size: 11)
                if !block.isMixed {
                    Text(summary)
                        .font(DashFont.caption)
                        .foregroundStyle(Dash.textSecondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 6)
                duration
            }
        }
    }

    private var duration: some View {
        Text(DashFormat.duration(block.trackedSeconds))
            .font(DashFont.caption.monospacedDigit())
            .foregroundStyle(Dash.textSecondary)
            .layoutPriority(2)
    }

    /// The block's category, and for a mixed block the rest of its categories after it, longest
    /// first, in a smaller and lighter line. The rest drop off the end as "+n" when space runs out.
    private func headline(size: CGFloat) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            Text(block.category.name)
                .font(.system(size: size, weight: .semibold))
                .foregroundStyle(Dash.textPrimary)
                .lineLimit(1)
                .layoutPriority(1)
            if block.isMixed {
                otherCategoriesText(showing: otherCategoriesThatFit(size: size))
                    .font(.system(size: size - 1.5))
                    .lineLimit(1)
            }
        }
    }

    /// How many of the other categories fit beside the block's own and its duration. Measured
    /// from known text widths: laying out a view for every possible count took longer than the
    /// rest of the block.
    private func otherCategoriesThatFit(size: CGFloat) -> Int {
        // The edge, the label's padding, and the gaps around the names and before the duration.
        let fixed: CGFloat = 3 + 16 + 5 + 18
        let available = width - fixed
            - TextWidths.width(of: block.category.name, size: size, weight: .semibold)
            - TextWidths.width(of: DashFormat.duration(block.trackedSeconds), size: 11, digits: true)
        let small = size - 1.5
        let others = otherCategories
        var used: CGFloat = 0
        var fitting = 0
        for (index, category) in others.enumerated() {
            if index > 0 { used += TextWidths.width(of: " · ", size: small) }
            used += TextWidths.width(of: category.name, size: small, weight: category.id == focusedCategoryID ? .medium : .regular)
            let rest = others.count - index - 1
            let more = rest > 0 ? TextWidths.width(of: " +\(rest)", size: small) : 0
            if used + more <= available { fitting = index + 1 }
        }
        return fitting
    }

    /// Every category after the block's own, longest first.
    private var otherCategories: [ActivityCategory] {
        block.composition.dropFirst().map(\.category)
    }

    /// The first `shown` other categories, then "+n" for the rest. The filtered category stays
    /// a step brighter so its place in the block reads at a glance.
    private func otherCategoriesText(showing shown: Int) -> Text {
        let others = otherCategories
        var text = Text("")
        for (index, category) in others.prefix(shown).enumerated() {
            if index > 0 { text = text + Text(" · ").foregroundStyle(Dash.textTertiary) }
            let isFocused = category.id == focusedCategoryID
            text = text + Text(category.name)
                .fontWeight(isFocused ? .medium : .regular)
                .foregroundStyle(isFocused ? Dash.textPrimary : Dash.textSecondary)
        }
        if shown < others.count {
            text = text + Text(shown > 0 ? " +\(others.count - shown)" : "+\(others.count)")
                .foregroundStyle(Dash.textTertiary)
        }
        return text
    }

    /// The filtered category's share of a mixed block, when the filter touches it.
    private var focusedShare: String? {
        guard block.isMixed, let focusedCategoryID,
              let part = block.composition.first(where: { $0.category.id == focusedCategoryID }) else { return nil }
        return "\(part.category.name) \(DashFormat.duration(part.seconds)) of \(DashFormat.duration(block.trackedSeconds))"
    }

    /// Apps in the block, or for a mixed one the filtered category's share of it.
    private var summary: String {
        focusedShare ?? appSummary
    }

    private var appSummary: String {
        block.apps.prefix(3).map(\.name).joined(separator: ", ")
    }

    private var composition: String {
        block.composition.map { "\($0.category.name) \(DashFormat.duration($0.seconds))" }.joined(separator: ", ")
    }

    /// "Work, with Communication and Creative": the visible label in words.
    private var spokenName: String {
        let others = otherCategories.map(\.name)
        guard !others.isEmpty else { return block.category.name }
        let list = others.count == 1 ? others[0]
            : others.dropLast().joined(separator: ", ") + " and " + others[others.count - 1]
        return "\(block.category.name), with \(list)"
    }

    private var helpText: String {
        let range = DashFormat.range(block.start, block.end)
        guard block.isMixed else { return "\(block.category.name), \(range)" }
        return "\(spokenName), \(range): \(composition)"
    }

    private var accessibilityText: String {
        let text = spokenBlock
        return device.map { "\($0): \(text)" } ?? text
    }

    private var spokenBlock: String {
        let range = DashFormat.range(block.start, block.end)
        let tracked = DashFormat.spoken(block.trackedSeconds)
        guard block.isMixed else { return "\(block.category.name), \(range), \(tracked). \(appSummary)" }
        let parts = block.composition.map { "\($0.category.name) \(DashFormat.spoken($0.seconds))" }.joined(separator: ", ")
        return "\(spokenName), \(range), \(tracked) tracked. \(parts). \(appSummary)"
    }
}

/// Widths of the short texts blocks repeat: category names, durations and separators.
@MainActor
private enum TextWidths {
    private struct Key: Hashable {
        let text: String
        let size: CGFloat
        let weight: CGFloat
        let digits: Bool
    }

    private static var known: [Key: CGFloat] = [:]

    static func width(of text: String, size: CGFloat, weight: NSFont.Weight = .regular, digits: Bool = false) -> CGFloat {
        let key = Key(text: text, size: size, weight: weight.rawValue, digits: digits)
        if let width = known[key] { return width }
        let font = digits
            ? NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight) : NSFont.systemFont(ofSize: size, weight: weight)
        let width = (text as NSString).size(withAttributes: [.font: font]).width
        if known.count > 500 { known.removeAll() }
        known[key] = width
        return width
    }
}

private extension TimelineBlock {
    func looksSame(as other: TimelineBlock) -> Bool {
        id == other.id && start == other.start && end == other.end
            && composition.elementsEqual(other.composition) { $0.category == $1.category && $0.seconds == $1.seconds }
            && apps.prefix(3).map(\.name) == other.apps.prefix(3).map(\.name)
    }
}

// MARK: - Ribbon

/// The whole day at a glance, midnight to midnight.
private struct DayRibbon: View {
    let layout: DayLayout?
    let isToday: Bool
    let focusedCategoryID: String?
    @Binding var selectedBlockID: String?

    var body: some View {
        VStack(spacing: 6) {
            GeometryReader { geometry in
                let width = geometry.size.width
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(Color.white.opacity(0.04))
                    if let layout {
                        // With two lanes, the Mac takes the top row and the phone the bottom one.
                        let rows = CGFloat(max(1, layout.lanes.count))
                        let rowHeight = (geometry.size.height - (rows - 1) * 2) / rows
                        ForEach(Array(layout.lanes.enumerated()), id: \.element.id) { row, lane in
                            ForEach(lane.blocks) { block in
                                let x = CGFloat(block.start.timeIntervalSince(layout.dayStart) / 86_400) * width
                                let w = max(1.5, CGFloat(block.span / 86_400) * width)
                                Rectangle()
                                    .fill(color(for: block))
                                    .opacity(opacity(for: block))
                                    .frame(width: w, height: rowHeight)
                                    .offset(x: x, y: CGFloat(row) * (rowHeight + 2) - (geometry.size.height - rowHeight) / 2)
                            }
                        }
                        if isToday {
                            TimelineView(.everyMinute) { context in
                                Rectangle()
                                    .fill(Color.white.opacity(0.9))
                                    .frame(width: 1.5)
                                    .offset(x: CGFloat(context.date.timeIntervalSince(layout.dayStart) / 86_400) * width)
                            }
                        }
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
            }
            .frame(height: 18)

            HStack(spacing: 0) {
                ForEach([0, 6, 12, 18], id: \.self) { hour in
                    Text(DashFormat.hourLabel(hour))
                        .font(DashFont.caption.monospacedDigit())
                        .foregroundStyle(Dash.textTertiary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                Text(DashFormat.hourLabel(0))
                    .font(DashFont.caption.monospacedDigit())
                    .foregroundStyle(Dash.textTertiary)
            }
        }
        .accessibilityElement()
        .accessibilityLabel("Day overview")
        .accessibilityValue(summary)
    }

    /// A block's color, or the focused category's when the block contains some of it.
    private func color(for block: TimelineBlock) -> Color {
        if let focusedCategoryID, let part = block.composition.first(where: { $0.category.id == focusedCategoryID }) {
            return part.category.color
        }
        return block.category.color
    }

    private func opacity(for block: TimelineBlock) -> Double {
        if let selectedBlockID { return block.id == selectedBlockID ? 1 : 0.35 }
        if let focusedCategoryID { return block.contains(focusedCategoryID) ? 1 : 0.2 }
        return 0.9
    }

    private var summary: String {
        guard let layout, let first = layout.blocks.map(\.start).min(), let last = layout.blocks.map(\.end).max() else {
            return "No activity"
        }
        return "Active from \(DashFormat.time(first)) to \(DashFormat.time(last)), \(layout.blocks.count) blocks"
    }
}
