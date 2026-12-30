import AppKit

/// Sends Apple events to one app, the way AppleScript does. Calls wait for the app's answer,
/// so make them off the main thread.
struct AppleEventTarget: Sendable {
    enum Failure: Error, Equatable {
        case notInstalled
        case notAllowed
        case notResponding
    }

    let bundleID: String

    func checkPermission(asking: Bool) throws {
        let target = try runningApp()
        guard let address = target.aeDesc else { throw Failure.notResponding }
        switch AEDeterminePermissionToAutomateTarget(address, typeWildCard, typeWildCard, asking) {
        case noErr: return
        case OSStatus(errAEEventNotPermitted), OSStatus(errAEEventWouldRequireUserConsent): throw Failure.notAllowed
        default: throw Failure.notResponding
        }
    }

    func get(
        _ property: String, of container: NSAppleEventDescriptor, timeout: TimeInterval = 5
    ) throws -> NSAppleEventDescriptor {
        let reply = try send("core", "getd", [keyDirectObject: Self.property(property, of: container)], timeout: timeout)
        guard let value = reply.paramDescriptor(forKeyword: keyDirectObject) else { throw Failure.notResponding }
        return value
    }

    @discardableResult
    func send(
        _ eventClass: String, _ eventID: String, _ parameters: [AEKeyword: NSAppleEventDescriptor] = [:],
        timeout: TimeInterval = 5
    ) throws -> NSAppleEventDescriptor {
        let event = NSAppleEventDescriptor(
            eventClass: Self.code(eventClass),
            eventID: Self.code(eventID),
            targetDescriptor: try runningApp(),
            returnID: AEReturnID(kAutoGenerateReturnID),
            transactionID: AETransactionID(kAnyTransactionID)
        )
        for (key, value) in parameters { event.setParam(value, forKeyword: key) }
        do {
            return try event.sendEvent(options: [.waitForReply, .neverInteract], timeout: timeout)
        } catch {
            throw (error as NSError).code == errAEEventNotPermitted ? Failure.notAllowed : Failure.notResponding
        }
    }

    /// The app's running process. Its bundle ID isn't a safe address: macOS can keep resolving it
    /// to a copy that has quit, and then the permission check never returns. It would also launch
    /// an app that isn't running, in front.
    private func runningApp() throws -> NSAppleEventDescriptor {
        let apps = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
        guard let app = apps.first(where: { !$0.isTerminated }) else { throw Failure.notResponding }
        return NSAppleEventDescriptor(processIdentifier: app.processIdentifier)
    }

    /// "The property … of …", as an Apple event object.
    static func property(_ property: String, of container: NSAppleEventDescriptor) -> NSAppleEventDescriptor {
        object("prop", form: "prop", key: NSAppleEventDescriptor(typeCode: code(property)), in: container)
    }

    /// An object of a class, picked by `form`: "indx" for its position, "ID  " for its id.
    static func object(
        _ type: String, form: String, key: NSAppleEventDescriptor, in container: NSAppleEventDescriptor = .null()
    ) -> NSAppleEventDescriptor {
        let record = NSAppleEventDescriptor.record()
        record.setDescriptor(NSAppleEventDescriptor(typeCode: code(type)), forKeyword: code("want"))
        record.setDescriptor(NSAppleEventDescriptor(enumCode: code(form)), forKeyword: code("form"))
        record.setDescriptor(key, forKeyword: code("seld"))
        record.setDescriptor(container, forKeyword: code("from"))
        return record.coerce(toDescriptorType: code("obj ")) ?? record
    }

    static func code(_ text: String) -> FourCharCode {
        text.utf8.reduce(0) { $0 << 8 + FourCharCode($1) }
    }
}
