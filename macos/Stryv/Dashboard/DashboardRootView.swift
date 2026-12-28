import Combine
import SwiftUI
import StryvCore

/// The dashboard: a compact sidebar and one page at a time.
struct DashboardRootView: View {
    @EnvironmentObject private var tracking: TrackingModel
    @EnvironmentObject private var navigation: DashboardNavigation
    let lockInSites: @MainActor () -> [String]
    /// Last known answer; kept as-is when a check fails or is cancelled.
    @State private var hasUncategorizedActivity = false
    /// The throttled revision the next review check runs for; `nil` until the first one arrives.
    @State private var reviewCheckRevision: Int?

    /// Revision bumps arrive in bursts while tracking writes. One check per window keeps the
    /// dot within this much of the data without re-querying on every bump.
    private static let reviewCheckInterval: DispatchQueue.SchedulerTimeType.Stride = .seconds(2)

    var body: some View {
        HStack(spacing: 0) {
            DashboardSidebar(hasUncategorizedActivity: hasUncategorizedActivity)
                .frame(width: 216)
            DashHairline(vertical: true)
            Group {
                switch navigation.page {
                case .today: CalendarHomeView()
                case .uncategorized: UncategorizedReviewView()
                case .categories: CategoriesSettingsView()
                case .rules: RulesSettingsView()
                case .iphone: PhoneSettingsView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Dash.canvas)
        }
        .background(Dash.canvas)
        .ignoresSafeArea()
        .foregroundStyle(Dash.textPrimary)
        .tint(Dash.accent)
        .sheet(isPresented: $navigation.isComposingIntent) {
            IntentComposerView(siteOptions: lockInSites()) { navigation.isComposingIntent = false }
                .environmentObject(tracking)
                .preferredColorScheme(.dark)
        }
        .task {
            // Runs only while the dashboard is mounted. `throttle(latest:)` emits the current
            // revision at once, then the newest one at most once per interval, so a steady
            // stream of bumps still yields a check every interval instead of starving it.
            let revisions = tracking.changes.$revision
                .throttle(for: Self.reviewCheckInterval, scheduler: DispatchQueue.main, latest: true)
                .values
            for await revision in revisions {
                reviewCheckRevision = revision
            }
        }
        .task(id: reviewCheckRevision) {
            guard reviewCheckRevision != nil else { return }
            await refreshUncategorizedActivity()
        }
    }

    private func refreshUncategorizedActivity() async {
        do {
            let hasActivity = try await tracking.hasUncategorizedActivity()
            guard !Task.isCancelled else { return }
            if hasActivity != hasUncategorizedActivity {
                withAnimation(.easeOut(duration: 0.2)) { hasUncategorizedActivity = hasActivity }
            }
        } catch {
            // Keep the last known value; the next revision retries.
        }
    }
}

private struct DashboardSidebar: View {
    @EnvironmentObject private var tracking: TrackingModel
    @EnvironmentObject private var navigation: DashboardNavigation
    let hasUncategorizedActivity: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Room for the window's traffic lights.
            Color.clear.frame(height: 40)

            HStack(spacing: 8) {
                Image(systemName: "shield.lefthalf.filled")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 24, height: 24)
                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Theme.lockGradient))
                    .accessibilityHidden(true)
                Text("Stryv")
                    .font(.system(size: 15, weight: .semibold, design: .rounded))
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 22)

            VStack(alignment: .leading, spacing: 2) {
                SidebarItem(page: .today, shortcut: "1")
                SidebarItem(page: .uncategorized, shortcut: "u", showsReviewDot: hasUncategorizedActivity)
            }
            .padding(.horizontal, 10)

            Text("Settings")
                .font(DashFont.captionStrong)
                .foregroundStyle(Dash.textTertiary)
                .padding(.horizontal, 18)
                .padding(.top, 20)
                .padding(.bottom, 6)
                .accessibilityAddTraits(.isHeader)

            VStack(alignment: .leading, spacing: 2) {
                SidebarItem(page: .categories, shortcut: "2")
                SidebarItem(page: .rules, shortcut: "3")
                SidebarItem(page: .iphone, shortcut: "4")
            }
            .padding(.horizontal, 10)

            Spacer(minLength: 16)

            IntentSidebarCard()
                .padding(.horizontal, 12)
                .padding(.bottom, 12)

            DashHairline()
            TrackingStatusRow()
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Dash.sidebar)
    }
}

private struct SidebarItem: View {
    @EnvironmentObject private var navigation: DashboardNavigation
    let page: DashboardPage
    let shortcut: KeyEquivalent
    /// A small accent dot after the title: there is something on this page to review.
    var showsReviewDot = false
    @State private var hovering = false

    private var isSelected: Bool { navigation.page == page }

    var body: some View {
        Button {
            navigation.page = page
        } label: {
            HStack(spacing: 8) {
                Image(systemName: page.systemImage)
                    .font(.system(size: 12, weight: .medium))
                    .frame(width: 16)
                    .foregroundStyle(isSelected ? Dash.textPrimary : Dash.textSecondary)
                Text(page.title)
                    .font(.system(size: 13, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? Dash.textPrimary : Dash.textSecondary)
                    .lineLimit(1)
                    .layoutPriority(1)
                if showsReviewDot {
                    Circle()
                        .fill(Dash.accent)
                        .frame(width: 6, height: 6)
                        .shadow(color: Dash.accent.opacity(0.6), radius: 3)
                        .transition(.opacity)
                        .accessibilityHidden(true)
                }
                Spacer(minLength: 0)
                Text("⌘\(String(shortcut.character).uppercased())")
                    .font(DashFont.caption)
                    .foregroundStyle(Dash.textTertiary)
                    .opacity(hovering || isSelected ? 1 : 0)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(isSelected ? Color.white.opacity(0.08) : (hovering ? Color.white.opacity(0.04) : .clear))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .keyboardShortcut(shortcut, modifiers: .command)
        .onHover { hovering = $0 }
        .help(showsReviewDot ? "Activity to review" : "")
        .accessibilityValue(showsReviewDot ? "Activity to review" : "")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// Start an intent session, or see and stop the running one.
private struct IntentSidebarCard: View {
    @EnvironmentObject private var tracking: TrackingModel
    @EnvironmentObject private var navigation: DashboardNavigation
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let intent = tracking.activeIntent {
                ActiveIntentSummary(intent: intent, category: category(for: intent)) {
                    Task {
                        do { try await tracking.stopIntent() } catch { self.error = error.localizedDescription }
                    }
                }
            } else {
                Button {
                    navigation.isComposingIntent = true
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "scope")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Dash.accent)
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Start intent session")
                                .font(DashFont.bodyStrong)
                                .lineLimit(1)
                            Text("Count time on purpose")
                                .font(DashFont.caption)
                                .foregroundStyle(Dash.textSecondary)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Dash.field))
                    .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Dash.hairline))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .keyboardShortcut("i", modifiers: .command)
                .help("Start an intent session (⌘I)")
                .disabled(tracking.categories.isEmpty)
                .accessibilityHint("Opens a form to pick a category and set how long the session lasts.")
            }
            if let error {
                Text(error)
                    .font(DashFont.caption)
                    .foregroundStyle(Color(hex: 0xFF7A6B))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func category(for intent: ActivityIntent) -> ActivityCategory? {
        tracking.categories.first { $0.id == intent.categoryID }
    }
}

/// The running intent with its time left. Ticks once a second only while it's on screen.
struct ActiveIntentSummary: View {
    let intent: ActivityIntent
    let category: ActivityCategory?
    var compact = false
    let stop: () -> Void

    var body: some View {
        let color = category?.color ?? Dash.accent
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 7) {
                Circle()
                    .fill(color)
                    .frame(width: 7, height: 7)
                    .shadow(color: color.opacity(0.8), radius: 4)
                Text(intent.name)
                    .font(DashFont.bodyStrong)
                    .lineLimit(1)
                Spacer(minLength: 4)
                // Only the time left and its bar change every second. Both sit in a fixed space,
                // so a new second redraws them without laying out the rest of the window again.
                Text(Format.countdown(intent.endsAt.timeIntervalSince(intent.startedAt)))
                    .font(DashFont.mono)
                    .hidden()
                    .overlay {
                        GeometryReader { geometry in
                            ticking { remaining in
                                Text(Format.countdown(remaining))
                                    .font(DashFont.mono)
                                    .foregroundStyle(Dash.textSecondary)
                                    .fixedSize()
                                    .frame(width: geometry.size.width, height: geometry.size.height, alignment: .trailing)
                            }
                        }
                    }
            }
            Text(scopeText)
                .font(DashFont.caption)
                .foregroundStyle(Dash.textSecondary)
                .lineLimit(2)
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.08))
                    ticking { remaining in
                        let progress = min(1, max(0, 1 - remaining / max(1, intent.endsAt.timeIntervalSince(intent.startedAt))))
                        Capsule()
                            .fill(color)
                            .frame(width: max(3, geometry.size.width * progress), height: geometry.size.height)
                    }
                }
            }
            .frame(height: 3)
            .accessibilityHidden(true)
            HStack {
                Text("Until \(DashFormat.time(intent.endsAt))")
                    .font(DashFont.caption)
                    .foregroundStyle(Dash.textTertiary)
                Spacer()
                Button("End session", action: stop)
                    .buttonStyle(DashButtonStyle(kind: .secondary, compact: true))
            }
        }
        .padding(compact ? 0 : 11)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(compact ? Color.clear : Dash.field)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(compact ? Color.clear : Dash.hairline)
        )
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Intent session \(intent.name), until \(DashFormat.time(intent.endsAt))")
    }

    private func ticking(@ViewBuilder _ content: @escaping (TimeInterval) -> some View) -> some View {
        // Counted from the same moment, so everything that ticks redraws together.
        TimelineView(.periodic(from: intent.startedAt, by: 1)) { context in
            content(max(0, intent.endsAt.timeIntervalSince(context.date)))
        }
    }

    private var scopeText: String {
        let categoryName = category?.name ?? "its category"
        if let domains = intent.websiteDomains {
            return "Only \(domains.joined(separator: ", "))"
        }
        if let field = intent.field, let pattern = intent.pattern, !pattern.isEmpty {
            return "\(field.label) matching “\(pattern)” counts as \(categoryName)"
        }
        return "Everything counts as \(categoryName)"
    }
}

/// Recording state, with pause and the opt-in Accessibility affordance.
private struct TrackingStatusRow: View {
    @EnvironmentObject private var tracking: TrackingModel
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if tracking.status == .needsAccessibility {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Window titles and sites need Accessibility access. Apps are still tracked.")
                        .font(DashFont.caption)
                        .foregroundStyle(Dash.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Open Accessibility settings") { tracking.openAccessibilitySettings() }
                        .buttonStyle(DashButtonStyle(kind: .secondary, compact: true))
                }
            }
            HStack(spacing: 8) {
                Circle()
                    .fill(dotColor)
                    .frame(width: 7, height: 7)
                    .accessibilityHidden(true)
                Text(statusText)
                    .font(DashFont.captionStrong)
                    .foregroundStyle(Dash.textSecondary)
                Spacer()
                if canPause {
                    Button(tracking.status == .paused ? "Resume" : "Pause") {
                        let pause = tracking.status != .paused
                        Task {
                            do { try await tracking.setPaused(pause) } catch { self.error = error.localizedDescription }
                        }
                    }
                    .buttonStyle(DashButtonStyle(kind: .quiet, compact: true))
                    .accessibilityLabel(tracking.status == .paused ? "Resume tracking" : "Pause tracking")
                }
            }
            .accessibilityElement(children: .contain)
            if let error {
                Text(error)
                    .font(DashFont.caption)
                    .foregroundStyle(Color(hex: 0xFF7A6B))
            }
        }
    }

    private var canPause: Bool {
        switch tracking.status {
        case .recording, .paused, .needsAccessibility: true
        default: false
        }
    }

    private var statusText: String {
        switch tracking.status {
        case .recording: "Recording"
        case .paused: "Paused"
        case .needsAccessibility: "Recording apps only"
        case .demo: "Demo data"
        case .unavailable: "Tracking unavailable"
        }
    }

    private var dotColor: Color {
        switch tracking.status {
        case .recording: Dash.positive
        case .needsAccessibility: Dash.warning
        case .demo: Color(hex: 0x7C8CFF)
        case .paused, .unavailable: Dash.textTertiary
        }
    }
}
