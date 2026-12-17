import AppKit
import CoreGraphics
import IOKit.pwr_mgt
import StryvCore

/// Uses one deadline while the user is active and listens for input only while idle.
/// During hands-off video or calls, it checks playback periodically instead.
@MainActor
final class ActivityPresenceObserver {
    enum State: Equatable {
        case active
        /// `since` is when the user was last present, which can be minutes ago.
        case idle(since: Date)
        case suspended
    }

    private static let inputMask: NSEvent.EventTypeMask = [
        .keyDown, .flagsChanged, .mouseMoved, .leftMouseDown, .rightMouseDown, .otherMouseDown,
        .leftMouseDragged, .rightMouseDragged, .otherMouseDragged, .scrollWheel,
    ]

    var onChange: ((State) -> Void)?
    private var state: State = .suspended
    private var presence = ActivityPresence()
    private var enabled = false
    private var asleep = false
    private var locked = false
    private var sessionResigned = false
    private var timer: Timer?
    private var globalMonitor: Any?
    private var localMonitor: Any?
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []

    func start() {
        guard observers.isEmpty else { return }
        let workspace = NSWorkspace.shared.notificationCenter
        watch(NSWorkspace.willSleepNotification, in: workspace) { $0.asleep = true }
        watch(NSWorkspace.didWakeNotification, in: workspace) { $0.asleep = false }
        watch(NSWorkspace.sessionDidResignActiveNotification, in: workspace) { $0.sessionResigned = true }
        watch(NSWorkspace.sessionDidBecomeActiveNotification, in: workspace) { $0.sessionResigned = false }
        let distributed = DistributedNotificationCenter.default()
        watch(Notification.Name("com.apple.screenIsLocked"), in: distributed) { $0.locked = true }
        watch(Notification.Name("com.apple.screenIsUnlocked"), in: distributed) { $0.locked = false }
    }

    func stop() {
        setEnabled(false)
        for (center, observer) in observers { center.removeObserver(observer) }
        observers.removeAll()
        asleep = false
        locked = false
        sessionResigned = false
    }

    func setEnabled(_ enabled: Bool) {
        guard self.enabled != enabled else { return }
        self.enabled = enabled
        evaluate()
    }

    private func watch(
        _ name: Notification.Name, in center: NotificationCenter,
        change: @escaping (ActivityPresenceObserver) -> Void
    ) {
        let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                change(self)
                self.evaluate()
            }
        }
        observers.append((center, token))
    }

    private func evaluate(justReceivedInput: Bool = false) {
        timer?.invalidate()
        timer = nil
        guard enabled, !asleep, !sessionResigned else {
            removeInputMonitors()
            presence.suspend()
            publish(.suspended)
            return
        }
        let elapsed: TimeInterval
        if justReceivedInput {
            elapsed = 0
        } else if let allInput = CGEventType(rawValue: UInt32.max) {
            elapsed = CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: allInput)
        } else {
            let commonInput: [CGEventType] = [.keyDown, .mouseMoved, .leftMouseDown, .rightMouseDown, .scrollWheel]
            elapsed = commonInput.map { CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: $0) }.min() ?? 0
        }
        let verdict = presence.evaluate(
            at: Date(), secondsSinceInput: elapsed, isLocked: locked, holdsDisplayAwake: Self.frontAppHoldsDisplayAwake
        )
        switch verdict {
        case .idle(let since):
            if locked { removeInputMonitors() } else { installInputMonitors() }
            publish(.idle(since: since))
        case .active(let delay):
            removeInputMonitors()
            publish(.active)
            let timer = Timer(timeInterval: max(0.25, delay), repeats: false) { [weak self] _ in
                MainActor.assumeIsolated { self?.evaluate() }
            }
            timer.tolerance = 1
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
        }
    }

    /// Video players and call apps keep the display awake while they play. Audio on its own
    /// doesn't, and neither does a video in an app the user isn't looking at.
    private static func frontAppHoldsDisplayAwake() -> Bool {
        guard let app = NSWorkspace.shared.frontmostApplication else { return false }
        var copied: Unmanaged<CFDictionary>?
        guard IOPMCopyAssertionsByProcess(&copied) == kIOReturnSuccess,
              let byProcess = copied?.takeRetainedValue() as? [NSNumber: [[String: Any]]] else { return false }
        let displayTypes = [kIOPMAssertPreventUserIdleDisplaySleep, kIOPMAssertionTypeNoDisplaySleep]
        return byProcess[NSNumber(value: app.processIdentifier)]?.contains { assertion in
            guard let type = assertion[kIOPMAssertionTypeKey] as? String, displayTypes.contains(type) else { return false }
            return (assertion[kIOPMAssertionLevelKey] as? Int ?? 0) != kIOPMAssertionLevelOff
        } ?? false
    }

    private func installInputMonitors() {
        guard globalMonitor == nil, localMonitor == nil else { return }
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: Self.inputMask) { [weak self] _ in
            MainActor.assumeIsolated { self?.evaluate(justReceivedInput: true) }
        }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: Self.inputMask) { [weak self] event in
            MainActor.assumeIsolated { self?.evaluate(justReceivedInput: true) }
            return event
        }
    }

    private func removeInputMonitors() {
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        globalMonitor = nil
        localMonitor = nil
    }

    private func publish(_ next: State) {
        // A break that is already running keeps its original start.
        if case .idle = state, case .idle = next { return }
        guard state != next else { return }
        state = next
        onChange?(next)
    }
}
