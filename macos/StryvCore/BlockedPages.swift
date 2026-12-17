import Foundation

/// What the website blocker is covering, so tracking can leave it out. Time in front of the
/// blocked screen isn't time spent on the site.
public struct BlockedPages: Equatable, Sendable {
    /// Sites in the running block. Empty without one.
    public var domains: [String]
    /// The browser behind the blocked screen while it's showing.
    public var coveredBrowser: String?

    public init(domains: [String] = [], coveredBrowser: String? = nil) {
        self.domains = domains
        self.coveredBrowser = coveredBrowser
    }

    public func covers(_ activity: ActivityIdentity) -> Bool {
        if let host = activity.domain.flatMap(DomainRules.normalize) {
            return DomainRules.matchingDomain(for: host, in: domains) != nil
        }
        // A blocked site can load as an error page without an address. The blocked screen
        // still knows which browser it is covering.
        return !domains.isEmpty && coveredBrowser != nil && activity.bundleIdentifier == coveredBrowser
    }
}
