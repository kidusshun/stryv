import SwiftUI
import StryvCore

/// Everything in the menu bar popover. Sections are separated by space and one hairline,
/// on the popover's own translucent background.
struct MenuContentView: View {
    @EnvironmentObject private var model: BlockModel
    @EnvironmentObject private var overlay: BlockedOverlayController
    let openDashboard: () -> Void
    let composeIntent: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
                .padding(.bottom, 18)

            VStack(alignment: .leading, spacing: 18) {
                HelperNotice()
                if let block = model.activeBlock {
                    ActiveBlockView(block: block)
                } else {
                    BlockSetupView()
                }
                if let error = model.errorMessage {
                    Text(error)
                        .font(TypeScale.meta)
                        .foregroundStyle(Theme.ember)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Hairline().padding(.vertical, 18)

            FocusMusicView()

            Hairline().padding(.vertical, 18)

            ActivityShortcuts(openDashboard: openDashboard, composeIntent: composeIntent)

            footer
                .padding(.top, 18)
        }
        .padding(18)
        .frame(width: 380)
        .task { await model.refresh() }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            Text("Stryv")
                .font(.system(size: 17, weight: .bold, design: .rounded))
            Spacer()
            HStack(spacing: 6) {
                Circle()
                    .fill(statusColor)
                    .frame(width: 7, height: 7)
                    .shadow(color: model.activeBlock == nil ? .clear : Theme.ember.opacity(0.8), radius: 4)
                Text(statusText)
                    .font(TypeScale.metaStrong)
                    .foregroundStyle(model.activeBlock == nil ? Color.secondary : Theme.ember)
            }
        }
    }

    private var statusText: String {
        if let block = model.activeBlock {
            return "Locked in until \(Format.endTime(block.endsAt))"
        }
        switch model.helperState {
        case .ready: return "Ready"
        case .checking: return "Connecting"
        default: return "Needs setup"
        }
    }

    private var statusColor: Color {
        if model.activeBlock != nil { return Theme.ember }
        return model.helperState == .ready ? Color.green : Color.secondary.opacity(0.6)
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !overlay.isAccessibilityTrusted {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text("Turn on Accessibility for Stryv to cover blocked sites in your browser.")
                        .font(TypeScale.meta)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    Button("Turn on") { overlay.requestAccessibility() }
                        .buttonStyle(TextActionStyle())
                }
            }
            HStack {
                Toggle(isOn: Binding(get: { model.launchAtLogin }, set: { model.setLaunchAtLogin($0) })) {
                    Text("Open at login")
                        .font(TypeScale.meta)
                        .foregroundStyle(.secondary)
                }
                .toggleStyle(DashSwitchStyle(tint: Theme.ember, track: Color.primary.opacity(0.18)))
                Spacer()
                Button {
                    NSApp.terminate(nil)
                } label: {
                    Text("Quit")
                        .font(TypeScale.meta)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .keyboardShortcut("q")
                .help(model.activeBlock == nil ? "Quit Stryv" : "Quitting doesn't end the block.")
            }
        }
    }
}

/// Shown only when the blocking helper needs installing or repairing.
private struct HelperNotice: View {
    @EnvironmentObject private var model: BlockModel

    var body: some View {
        switch model.helperState {
        case .ready, .checking:
            EmptyView()
        case .notInstalled, .notResponding, .outdated:
            VStack(alignment: .leading, spacing: 10) {
                Text(title)
                    .font(TypeScale.title)
                Text(message)
                    .font(TypeScale.body)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button(buttonTitle) {
                    Task { await model.installHelper() }
                }
                .buttonStyle(EmberButtonStyle())
                .disabled(model.isWorking)
            }
        }
    }

    private var title: String {
        switch model.helperState {
        case .outdated: "Update the blocker"
        case .notResponding: "The blocker isn't responding"
        default: "Install the blocker"
        }
    }

    private var message: String {
        switch model.helperState {
        case .outdated: "This version of Stryv needs a newer blocker. Updating keeps any running block."
        case .notResponding: "Reinstall it to fix this. Any running block is kept."
        default: "Stryv blocks sites with a small system helper. You'll enter your password once, and blocks keep running even if Stryv quits or the Mac restarts."
        }
    }

    private var buttonTitle: String {
        model.helperState == .notInstalled ? "Install blocker" : "Reinstall blocker"
    }
}

/// The way into the dashboard, and intent sessions, from the menu bar.
private struct ActivityShortcuts: View {
    @EnvironmentObject private var tracking: TrackingModel
    let openDashboard: () -> Void
    let composeIntent: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let intent = tracking.activeIntent {
                ActiveIntentCard(intent: intent, category: tracking.categories.first { $0.id == intent.categoryID }) {
                    Task { try? await tracking.stopIntent() }
                }
            }
            HStack(spacing: 8) {
                Button(action: openDashboard) {
                    Label("Dashboard", systemImage: "calendar")
                }
                .buttonStyle(QuietButtonStyle())
                .keyboardShortcut("d")
                .help("Open the dashboard (⌘D)")

                if tracking.activeIntent == nil {
                    Button(action: composeIntent) {
                        Label("Intent session", systemImage: "scope")
                    }
                    .buttonStyle(QuietButtonStyle())
                    .disabled(tracking.categories.isEmpty)
                    .help("Count a stretch of time toward a category on purpose")
                }
            }
        }
    }
}

/// The running session, on a card in its category's color so it stands apart from the
/// neutral controls around it.
private struct ActiveIntentCard: View {
    let intent: ActivityIntent
    let category: ActivityCategory?
    let stop: () -> Void

    var body: some View {
        let tint = category?.color ?? Theme.ember
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        TimelineView(.periodic(from: .now, by: 15)) { context in
            let remaining = max(0, intent.endsAt.timeIntervalSince(context.date))
            let length = max(1, intent.endsAt.timeIntervalSince(intent.startedAt))
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    Image(systemName: "scope")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(Color.black.opacity(0.75))
                        .frame(width: 30, height: 30)
                        .background(Circle().fill(tint))
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(intent.name)
                            .font(TypeScale.title)
                            .lineLimit(1)
                        Text(detail)
                            .font(TypeScale.meta)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    Text("\(Format.menuBarRemaining(remaining)) left")
                        .font(TypeScale.numerals(15))
                        .fixedSize()
                    Button("End", action: stop)
                        .buttonStyle(EndSessionButtonStyle())
                        .accessibilityLabel("End intent session")
                }
                GeometryReader { geometry in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Theme.washStrong)
                        Capsule()
                            .fill(tint)
                            .frame(width: max(4, geometry.size.width * min(1, max(0, 1 - remaining / length))))
                    }
                }
                .frame(height: 4)
                .accessibilityHidden(true)
            }
            .padding(12)
            .background(shape.fill(tint.opacity(0.2)))
            .overlay(shape.strokeBorder(tint.opacity(0.6)))
            .accessibilityElement(children: .contain)
        }
    }

    /// Sessions without their own name already show the category as their title.
    private var detail: String {
        let end = "until \(Format.endTime(intent.endsAt))"
        guard let category, category.name != intent.name else { return "Intent \(end)" }
        return "\(category.name) \(end)"
    }
}

private struct EndSessionButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .semibold))
            .padding(.horizontal, 11)
            .padding(.vertical, 6)
            .background(Capsule().fill(Color.primary.opacity(configuration.isPressed ? 0.2 : 0.12)))
            .contentShape(Capsule())
    }
}
