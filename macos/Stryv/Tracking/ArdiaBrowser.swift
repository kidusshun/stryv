import AppKit
import StryvCore

/// Reads Ardia's front window with Apple events. Ardia draws its own interface, so macOS
/// Accessibility doesn't reliably tell which windows are incognito or what page they show.
/// macOS asks once whether Stryv may control Ardia.
@MainActor
enum ArdiaBrowser {
    private nonisolated static let target = AppleEventTarget(bundleID: ArdiaWindow.bundleIdentifier)
    private nonisolated static let timeout: TimeInterval = 1
    /// Apple events wait for Ardia's answer, so they're sent off the main thread, in order.
    private static let queue = DispatchQueue(label: "com.stryv.mac.ardia", qos: .userInitiated)
    private static var hasAsked = false

    static func isArdia(_ bundleID: String?) -> Bool {
        bundleID?.caseInsensitiveCompare(ArdiaWindow.bundleIdentifier) == .orderedSame
    }

    /// Nil when Ardia doesn't answer or Stryv isn't allowed to ask it. The title and address of
    /// an incognito window are only read when `readsIncognito` is set.
    static func frontWindow(readsIncognito: Bool) async -> ArdiaWindow? {
        let result: Result<ArdiaWindow, Error> = await withCheckedContinuation { continuation in
            queue.async {
                continuation.resume(returning: Result { try read(readsIncognito: readsIncognito) })
            }
        }
        if case .failure(AppleEventTarget.Failure.notAllowed) = result { askOnce() }
        return try? result.get()
    }

    /// The question stays up until it's answered, so it can't hold up the queue.
    private static func askOnce() {
        guard !hasAsked else { return }
        hasAsked = true
        DispatchQueue.global(qos: .userInitiated).async { try? target.checkPermission(asking: true) }
    }

    /// The codes come from Ardia's scripting dictionary (`sdef /Applications/Ardia.app`).
    private nonisolated static func read(readsIncognito: Bool) throws -> ArdiaWindow {
        try target.checkPermission(asking: false)
        let front = AppleEventTarget.object("cwin", form: "indx", key: NSAppleEventDescriptor(int32: 1))
        // Keep to one window by its id, in case another comes to the front between events.
        let id = try target.get("ID  ", of: front, timeout: timeout)
        let window = AppleEventTarget.object("cwin", form: "ID  ", key: id)
        let isIncognito = try flag(target.get("NNin", of: window, timeout: timeout))

        var all = AppleEventTarget.code("all ")
        guard let every = NSAppleEventDescriptor(
            descriptorType: AppleEventTarget.code("abso"), bytes: &all, length: MemoryLayout.size(ofValue: all)
        ) else { throw AppleEventTarget.Failure.notResponding }
        let windows = AppleEventTarget.object("cwin", form: "indx", key: every)
        let flags = try target.get("NNin", of: windows, timeout: timeout)
        // A list that can't be read counts as having an incognito window.
        let hasIncognitoWindow = try flags.numberOfItems == 0
            || (1...flags.numberOfItems).contains { try flags.atIndex($0).map(flag) ?? true }

        var result = ArdiaWindow(isIncognito: isIncognito, hasIncognitoWindow: isIncognito || hasIncognitoWindow)
        guard !isIncognito || readsIncognito else { return result }
        let tab = AppleEventTarget.property("acTa", of: window)
        result.titles = [
            try target.get("pnam", of: tab, timeout: timeout).stringValue,
            try target.get("pnam", of: window, timeout: timeout).stringValue,
        ].compactMap { $0 }
        result.address = try target.get("URL ", of: window, timeout: timeout).stringValue
        return result
    }

    /// `booleanValue` reads anything unexpected as false, which would pass for a regular window.
    private nonisolated static func flag(_ value: NSAppleEventDescriptor) throws -> Bool {
        switch value.descriptorType {
        case typeTrue: return true
        case typeFalse: return false
        case typeBoolean: return value.booleanValue
        default: throw AppleEventTarget.Failure.notResponding
        }
    }
}
