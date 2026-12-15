import Foundation

/// Browser-owned accessibility labels. Never pass values from the address field or page content.
public enum BrowserPrivacy {
    public static func isPrivateWindowTitle(_ title: String?) -> Bool {
        guard let title else { return false }
        let label = normalize(title)
        if privateLabels.contains(label) { return true }
        // Gecko appends a private-browsing suffix to a page's normal window title.
        return [" — ", " – ", " - ", ", ", " ("].contains { delimiter in
            guard let boundary = label.range(of: delimiter, options: .backwards) else { return false }
            return privateLabels.contains(String(label[boundary.upperBound...]).trimmingCharacters(in: CharacterSet(charactersIn: ")")))
        }
    }

    public static func isPrivateControl(_ label: String) -> Bool {
        let label = normalize(label)
        if privateLabels.contains(label) || privateIdentifiers.contains(label) { return true }
        // Chromium's profile badge can include the number of open private windows.
        return ["incognito", "inprivate", "private", "private browsing"].contains { name in
            guard label.hasPrefix(name + " ("), label.hasSuffix(")") else { return false }
            let count = label.dropFirst(name.count + 2).dropLast()
            return !count.isEmpty && count.allSatisfy(\.isNumber)
        }
    }

    private static let privateLabels: Set<String> = [
        "incognito", "incognito mode", "incognito window", "incognito profile",
        "inprivate", "inprivate browsing", "inprivate window", "inprivate mode",
        "private browsing", "private browsing info", "private browsing is locked",
        "private window", "private mode", "private", "private with tor", "tor window",
        "smart search field in a private window",
    ]

    private static let privateIdentifiers: Set<String> = [
        "private-browsing-indicator", "private-browsing-indicator-button",
        "private-browsing-indicator-icon", "private-browsing-indicator-label",
        "private-browsing-indicator-with-label", "incognito-avatar-button",
    ]

    private static func normalize(_ label: String) -> String {
        label.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}
