import ApplicationServices
import Carbon.HIToolbox
import Foundation
import StryvCore

/// Reads browser-owned accessibility state before the tracker records a visit.
/// Never descends into a web area, examines address values, or logs the inspected labels.
enum BrowserWindowPrivacy {
    enum Mode: Equatable {
        case regular, privateBrowsing, unknown
    }

    private static let safari = ["com.apple.safari", "com.apple.safaritechnologypreview"]
    private static let gecko = [
        "org.mozilla.firefox", "org.mozilla.firefoxdeveloperedition", "org.mozilla.nightly", "app.zen-browser.zen",
    ]
    private static let menuModifierShift = 1 << 0 // AXMenuItemCmdModifiers uses its own modifier bits.
    private static let menuShortcutAttributes = [kAXMenuItemCmdVirtualKeyAttribute, kAXMenuItemCmdModifiersAttribute]

    // These browser families expose a window-level private indicator in their native chrome.
    // Known browsers without a readable privacy signal are skipped by the tracker.
    private static let chromium = [
        "com.google.chrome", "org.chromium.chromium", "com.brave.browser", "com.microsoft.edgemac",
    ]

    private static let labelAttributes = [
        kAXIdentifierAttribute, kAXTitleAttribute, kAXDescriptionAttribute, kAXHelpAttribute,
    ]
    private static let indicatorRoles: Set<String> = [
        kAXButtonRole, kAXMenuButtonRole, kAXPopUpButtonRole, kAXCheckBoxRole,
        kAXImageRole, kAXStaticTextRole, kAXTextFieldRole, kAXComboBoxRole, kAXToolbarRole,
    ]
    private static let ignoredRoles: Set<String> = [
        "AXWebArea", kAXMenuRole, kAXMenuBarRole, kAXMenuItemRole, kAXTabGroupRole,
    ]
    private static let safariLabels: (regular: String, privateBrowsing: String) = {
        let resources = Bundle(path: "/System/Library/PrivateFrameworks/Safari.framework")
        return (resources?.localizedString(forKey: "smart search field", value: nil, table: nil) ?? "smart search field",
                resources?.localizedString(forKey: "smart search field in a private window", value: nil, table: nil)
                    ?? "smart search field in a private window")
    }()

    static func mode(of window: AXUIElement, in app: AXUIElement, bundleID: String) -> Mode {
        if let isPrivate = AX.bool(window, "AXIsPrivateBrowsing") {
            return isPrivate ? .privateBrowsing : .regular
        }
        let bundleID = bundleID.lowercased()
        if gecko.contains(bundleID) {
            return geckoMode(of: window, in: app)
        }
        let isSafari = safari.contains(bundleID)
        guard isSafari || chromium.contains(where: { bundleID == $0 || bundleID.hasPrefix($0 + ".") }) else {
            return .unknown
        }
        let descriptions = [AX.string(window, kAXDescriptionAttribute), AX.string(window, kAXTitleAttribute)]
        if descriptions.contains(where: BrowserPrivacy.isPrivateWindowTitle) {
            return .privateBrowsing
        }
        // Without a complete scan and recognizable browser chrome, we cannot treat the
        // absence of a private indicator as a regular window.
        guard let children = AX.value(window, kAXChildrenAttribute) as? [AXUIElement], !children.isEmpty else {
            return .unknown
        }
        let deadline = DispatchTime.now() + .milliseconds(90)
        let limit = 180
        var queue = children
        var next = 0
        var foundAddressField = false
        while next < queue.count {
            guard next < limit, DispatchTime.now() < deadline else { return .unknown }
            let element = queue[next]
            next += 1
            guard let role = AX.string(element, kAXRoleAttribute) else { return .unknown }
            if ignoredRoles.contains(role) { continue }

            let isTextField = role == kAXTextFieldRole || role == kAXComboBoxRole
            if indicatorRoles.contains(role) {
                let labels = labels(of: element)
                if labels.contains(where: BrowserPrivacy.isPrivateControl)
                    || (isSafari && isTextField && labels.contains(safariLabels.privateBrowsing)) {
                    return .privateBrowsing
                }
                if isTextField {
                    let isAddress = labels.contains { label in
                        isSafari ? isSafariAddressLabel(label) : isAddressLabel(label)
                    }
                    if isAddress { foundAddressField = true }
                    continue
                }
            }
            var rawChildren: CFTypeRef?
            switch AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &rawChildren) {
            case .success:
                guard let children = rawChildren as? [AXUIElement] else { return .unknown }
                guard queue.count + children.count <= limit else { return .unknown }
                queue.append(contentsOf: children)
            case .attributeUnsupported, .noValue:
                break
            default:
                return .unknown
            }
        }
        return foundAddressField ? .regular : .unknown
    }

    private static func geckoMode(of window: AXUIElement, in app: AXUIElement) -> Mode {
        if BrowserPrivacy.isPrivateWindowTitle(AX.string(window, kAXTitleAttribute)) {
            return .privateBrowsing
        }
        // Gecko disables its Clear Recent History command for the active private window,
        // including in always-private profiles. Its native menu works with the toolbar hidden.
        guard AX.bool(window, kAXMainAttribute) == true,
              let menuBar = AX.element(app, kAXMenuBarAttribute) else { return .unknown }
        let deadline = DispatchTime.now() + .milliseconds(75)
        var historyCommand: AXUIElement?
        for topLevelItem in AX.elements(menuBar, kAXChildrenAttribute) {
            for menu in AX.elements(topLevelItem, kAXChildrenAttribute) {
                for item in AX.elements(menu, kAXChildrenAttribute).prefix(40) {
                    guard DispatchTime.now() < deadline else { return .unknown }
                    // The command's shortcut identifies it independently of the menu language.
                    guard let shortcut = values(of: item, for: menuShortcutAttributes),
                          shortcut.count == 2, shortcut[0] as? Int == kVK_ForwardDelete,
                          shortcut[1] as? Int == menuModifierShift else { continue }
                    guard historyCommand == nil else { return .unknown }
                    historyCommand = item
                }
            }
        }
        guard let historyCommand,
              let enabled = AX.bool(historyCommand, kAXEnabledAttribute),
              AX.element(app, kAXFocusedWindowAttribute) == window else { return .unknown }
        return enabled ? .regular : .privateBrowsing
    }

    static func isAddressField(_ element: AXUIElement, role: String) -> Bool {
        guard role == kAXTextFieldRole || role == kAXComboBoxRole else { return false }
        return labels(of: element).contains { isSafariAddressLabel($0) || isAddressLabel($0) }
    }

    private static func isSafariAddressLabel(_ value: String) -> Bool {
        value == safariLabels.regular || value.lowercased() == "smart search field"
    }

    private static func isAddressLabel(_ value: String) -> Bool {
        let label = value.lowercased()
        return label.contains("address") || label.contains("urlbar") || label.contains("omnibox")
    }

    private static func labels(of element: AXUIElement) -> [String] {
        values(of: element, for: labelAttributes)?.compactMap { $0 as? String } ?? []
    }

    private static func values(of element: AXUIElement, for attributes: [String]) -> [Any]? {
        var values: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(element, attributes as CFArray, [], &values) == .success else { return nil }
        return values as? [Any]
    }
}
