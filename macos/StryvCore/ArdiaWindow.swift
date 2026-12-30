import Foundation

/// Ardia's front window, as its scripting interface describes it.
public struct ArdiaWindow: Equatable, Sendable {
    public static let bundleIdentifier = "com.ardia.browser"

    public var isIncognito: Bool
    /// Whether any open window is incognito, in front or not.
    public var hasIncognitoWindow: Bool
    /// The window's own name and its active tab's title. Empty when they weren't read.
    public var titles: [String]
    public var address: String?

    public init(isIncognito: Bool, hasIncognitoWindow: Bool, titles: [String] = [], address: String? = nil) {
        self.isIncognito = isIncognito
        self.hasIncognitoWindow = hasIncognitoWindow
        self.titles = titles
        self.address = address
    }

    /// Whether this is the window macOS shows with `title`.
    public func matches(title: String?) -> Bool {
        guard let title, !title.isEmpty else { return false }
        return titles.contains(title)
    }

    /// Whether the window titled `title` is certainly not incognito. With no incognito window
    /// open that holds for all of them. Otherwise it has to be this one.
    public func isRegular(title: String?) -> Bool {
        if isIncognito { return false }
        return !hasIncognitoWindow || matches(title: title)
    }

    /// The website in the window titled `title`.
    public func host(title: String?) -> String? {
        guard matches(title: title), let address,
              let scheme = URLComponents(string: address)?.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else { return nil }
        return DomainRules.host(inAddress: address).flatMap(DomainRules.normalize)
    }
}
