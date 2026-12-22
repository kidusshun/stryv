import SwiftUI
import StryvCore

/// iPhone: bring the phone's Screen Time into the calendar, with the steps it needs.
struct PhoneSettingsView: View {
    @EnvironmentObject private var phone: PhoneSync
    @State private var error: String?
    @State private var confirmsDelete = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                SettingsPageHeader(
                    title: "iPhone",
                    subtitle: "Show your iPhone's Screen Time beside your Mac's. It arrives through iCloud, so it can be minutes or hours behind."
                ) {
                    Toggle("Include iPhone activity", isOn: Binding(get: { phone.isEnabled }, set: { phone.setEnabled($0) }))
                        .toggleStyle(.switch)
                        .controlSize(.small)
                        .labelsHidden()
                        .help(phone.isEnabled ? "Stop bringing in iPhone activity" : "Bring in iPhone activity")
                        .accessibilityLabel("Include iPhone activity")
                }

                if let error {
                    DashErrorBanner(message: error) { self.error = nil }
                }

                if phone.isEnabled {
                    statusPanel
                }
                setupPanel
                if phone.isEnabled || phone.summary.visits > 0 {
                    dataPanel
                }
            }
            .padding(.horizontal, 28)
            .padding(.top, 34)
            .padding(.bottom, 28)
            .frame(maxWidth: 760, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollIndicators(.never)
        .onAppear { phone.sync() }
        .confirmationDialog(
            "Delete all iPhone activity from Stryv?", isPresented: $confirmsDelete, titleVisibility: .visible
        ) {
            Button("Delete iPhone Activity", role: .destructive) {
                do { try phone.deleteImportedActivity() } catch { self.error = error.localizedDescription }
            }
        } message: {
            Text("This also turns iPhone activity off. Your iPhone and its Screen Time aren't affected.")
        }
    }

    // MARK: Status

    private var statusPanel: some View {
        DashPanel {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: statusSymbol)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(statusColor)
                        .frame(width: 22)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(statusTitle)
                            .font(DashFont.bodyStrong)
                        Text(statusMessage)
                            .font(DashFont.caption)
                            .foregroundStyle(Dash.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 8)
                    statusAction
                }
                if phone.status == .ready, !phone.devices.isEmpty {
                    DashHairline()
                    ForEach(phone.devices, id: \.id) { device in
                        HStack(spacing: 10) {
                            Image(systemName: device.name.localizedCaseInsensitiveContains("iPad") ? "ipad" : "iphone")
                                .foregroundStyle(Dash.textSecondary)
                                .frame(width: 22)
                                .accessibilityHidden(true)
                            Text(device.name)
                                .font(DashFont.body)
                            Spacer()
                            if let importedAt = device.importedAt {
                                Text("Updated \(importedAt.formatted(.relative(presentation: .named)))")
                                    .font(DashFont.caption)
                                    .foregroundStyle(Dash.textTertiary)
                            }
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
            }
        }
        .accessibilityElement(children: .contain)
    }

    private var statusSymbol: String {
        switch phone.status {
        case .ready: "checkmark.circle.fill"
        case .checking, .off: "arrow.triangle.2.circlepath"
        case .needsFullDiskAccess: "lock.fill"
        case .notSharing: "icloud.slash"
        case .failed: "exclamationmark.triangle.fill"
        }
    }

    private var statusColor: Color {
        switch phone.status {
        case .ready: Color(hex: 0x95B99B)
        case .failed: Color(hex: 0xFF7A6B)
        default: Dash.accent
        }
    }

    private var statusTitle: String {
        switch phone.status {
        case .off, .checking: "Checking…"
        case .ready: phone.devices.count > 1 ? "Bringing in activity from \(phone.devices.count) devices" : "Bringing in iPhone activity"
        case .needsFullDiskAccess: "Stryv needs Full Disk Access"
        case .notSharing: "No iPhone is sharing Screen Time yet"
        case .failed: "Couldn't read iPhone activity"
        }
    }

    private var statusMessage: String {
        switch phone.status {
        case .off, .checking:
            return "Looking for Screen Time from your iPhone on this Mac."
        case .ready:
            let checked = phone.lastChecked.map { "Checked \($0.formatted(.relative(presentation: .named)))" } ?? "Checked just now"
            return "\(checked). Stryv looks again every 5 minutes while it's open."
        case .needsFullDiskAccess:
            return "macOS keeps Screen Time in a protected folder. Click Open Settings, turn on Stryv under Full Disk Access, then come back here. If this message stays, quit and reopen Stryv. Stryv only reads app use from the folder."
        case .notSharing:
            return "Turn on Share Across Devices on your iPhone and on this Mac (step 1 below). The first sync can take a while."
        case .failed(let message):
            return message
        }
    }

    @ViewBuilder
    private var statusAction: some View {
        switch phone.status {
        case .needsFullDiskAccess:
            HStack(spacing: 8) {
                Button("Check Again") { phone.sync() }
                    .buttonStyle(DashButtonStyle(kind: .secondary, compact: true))
                Button("Open Settings") { phone.openFullDiskAccessSettings() }
                    .buttonStyle(DashButtonStyle(kind: .primary, compact: true))
            }
        case .checking:
            ProgressView().controlSize(.small)
        default:
            Button("Check Now") { phone.sync() }
                .buttonStyle(DashButtonStyle(kind: .secondary, compact: true))
        }
    }

    // MARK: Setup

    private var setupPanel: some View {
        DashPanel {
            VStack(alignment: .leading, spacing: 14) {
                PanelHeader(title: "How it works", systemImage: "iphone.and.arrow.forward")
                SetupStep(
                    number: 1,
                    title: "Share Screen Time from your iPhone",
                    detail: "On your iPhone, open Settings → Screen Time and turn on Share Across Devices. Do the same on this Mac in System Settings → Screen Time. Both need the same Apple Account."
                )
                SetupStep(
                    number: 2,
                    title: "Let Stryv read it",
                    detail: "Turn on Include iPhone activity above, then give Stryv Full Disk Access when asked. Stryv reads which app was on screen and when. It doesn't see what you did in it, or which websites you visited."
                )
                SetupStep(
                    number: 3,
                    title: "See it in the calendar",
                    detail: "Use All, Mac or iPhone at the top of the calendar. iPhone time gets its own lane on the timeline. With All, time on both at once counts once, as iPhone time."
                )
                Text("Apple keeps about four weeks of iPhone history. Stryv keeps what it brings in after that, on this Mac only.")
                    .font(DashFont.caption)
                    .foregroundStyle(Dash.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: Data

    private var dataPanel: some View {
        DashPanel {
            VStack(alignment: .leading, spacing: 14) {
                PanelHeader(title: "Your iPhone activity", systemImage: "internaldrive")
                HStack {
                    Text(summaryText)
                        .font(DashFont.body)
                        .foregroundStyle(Dash.textSecondary)
                    Spacer()
                    Button("Delete iPhone Activity…") { confirmsDelete = true }
                        .buttonStyle(DashButtonStyle(kind: .destructive, compact: true))
                        .disabled(phone.summary.visits == 0)
                }
                DashHairline()
                Toggle(isOn: Binding(get: { phone.looksUpNames }, set: { phone.setLooksUpNames($0) })) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Look up app names on the App Store")
                            .font(DashFont.body)
                        Text("Screen Time only records an app's bundle id, like com.burbn.instagram. For apps Stryv doesn't know, it asks Apple's App Store for the name. Only the bundle id and your region are sent.")
                            .font(DashFont.caption)
                            .foregroundStyle(Dash.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .toggleStyle(.switch)
                .controlSize(.small)
            }
        }
    }

    private var summaryText: String {
        let visits = phone.summary.visits
        guard visits > 0 else { return "Nothing brought in yet." }
        let count = visits == 1 ? "1 app session" : "\(visits.formatted()) app sessions"
        guard let latest = phone.summary.latest else { return count }
        return "\(count), the latest \(latest.formatted(.relative(presentation: .named)))."
    }
}

private struct SetupStep: View {
    let number: Int
    let title: String
    let detail: String

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Text("\(number)")
                .font(.system(size: 11, weight: .bold, design: .rounded))
                .foregroundStyle(Dash.accent)
                .frame(width: 22, height: 22)
                .background(Circle().fill(Dash.accent.opacity(0.14)))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(DashFont.bodyStrong)
                Text(detail)
                    .font(DashFont.caption)
                    .foregroundStyle(Dash.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Step \(number): \(title)")
        .accessibilityValue(detail)
    }
}
