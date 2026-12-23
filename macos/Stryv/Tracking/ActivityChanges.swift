import Combine
import Foundation

/// Tells the dashboard that saved activity changed. Apart from `TrackingModel`, so a visit
/// ending reloads the page's data without redrawing everything that reads the model.
///
/// Nothing is published while the dashboard can't be seen: it catches up once it shows again.
@MainActor
final class ActivityChanges: ObservableObject {
    /// Goes up whenever there is something new to show.
    @Published private(set) var revision = 0

    /// Visits can end several times a second. While you use other apps beside the dashboard,
    /// they are shown at most this often.
    private static let visitInterval: TimeInterval = 2

    private var latest = 0
    private var publishedAt = Date.distantPast
    private var pending: DispatchWorkItem?

    /// Whether the dashboard is on screen, so not minimized, covered or on another Space.
    var isVisible = true {
        didSet { if isVisible, !oldValue, latest != revision { publish() } }
    }

    /// Something the user did, shown at once.
    func edited() {
        latest &+= 1
        publish()
    }

    /// A visit started or ended on its own.
    func recorded() {
        latest &+= 1
        guard isVisible, pending == nil else { return }
        let wait = Self.visitInterval - Date().timeIntervalSince(publishedAt)
        guard wait > 0 else { return publish() }
        let work = DispatchWorkItem { [weak self] in
            self?.pending = nil
            self?.publish()
        }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + min(wait, Self.visitInterval), execute: work)
    }

    private func publish() {
        guard isVisible else { return }
        pending?.cancel()
        pending = nil
        publishedAt = Date()
        revision = latest
    }
}
