import Foundation

public enum DomainRules {
    /// Subdomains added for every blocked domain, because /etc/hosts has no wildcards.
    public static let subdomainPrefixes = ["www", "m", "mobile"]

    /// Turns user input ("https://www.YouTube.com/watch?v=1", "*.x.com", "reddit.com:443")
    /// into a bare lowercase domain ("youtube.com"), or nil when it isn't a website.
    public static func normalize(_ input: String) -> String? {
        // Saved domains are already normalized, and this runs for every visit shown.
        if isNormalized(input) { return input }
        var host = input.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let scheme = host.range(of: "://") {
            host = String(host[scheme.upperBound...])
        }
        if let end = host.firstIndex(where: { "/?#".contains($0) }) {
            host = String(host[..<end])
        }
        if let at = host.lastIndex(of: "@") {
            host = String(host[host.index(after: at)...])
        }
        if let colon = host.firstIndex(of: ":") {
            host = String(host[..<colon])
        }
        while host.hasPrefix("*.") {
            host.removeFirst(2)
        }
        host = host.trimmingCharacters(in: CharacterSet(charactersIn: "."))
        if host.hasPrefix("www."), host.dropFirst(4).contains(".") {
            host.removeFirst(4)
        }
        return isValidHostname(host) ? host : nil
    }

    /// Lowercased, de-duplicated, valid domains in their original order.
    public static func normalizedList(_ inputs: [String]) -> [String] {
        var seen = Set<String>()
        return inputs.compactMap(normalize).filter { seen.insert($0).inserted }
    }

    /// Every hostname written to /etc/hosts for the given domains.
    public static func hostsToBlock(for domains: [String]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for domain in domains {
            for host in [domain] + subdomainPrefixes.map({ "\($0).\(domain)" }) where seen.insert(host).inserted {
                result.append(host)
            }
        }
        return result
    }

    /// The domain in `domains` that covers `host` (same domain or a subdomain of it).
    public static func matchingDomain(for host: String, in domains: [String]) -> String? {
        let host = host.lowercased()
        return domains.first { covers($0, host) }
    }

    /// Whether `host` is `domain` or a subdomain of it.
    private static func covers(_ domain: String, _ host: String) -> Bool {
        let extra = host.utf8.count - domain.utf8.count
        guard extra != 0 else { return host == domain }
        guard extra > 0 else { return false }
        let start = host.utf8.index(host.utf8.startIndex, offsetBy: extra)
        return host.utf8[host.utf8.index(before: start)] == UInt8(ascii: ".")
            && host.utf8[start...].elementsEqual(domain.utf8)
    }

    /// Work pages that stay open while the site they belong to is blocked. The block writes
    /// only the bare domain and a few prefixes to /etc/hosts, so these still load.
    public static let alwaysOpen = ["studio.youtube.com"]

    /// The blocked domain in `domains` that covers `host`, unless `host` is always open.
    public static func blockedDomain(for host: String, in domains: [String]) -> String? {
        if matchingDomain(for: host, in: alwaysOpen) != nil { return nil }
        return matchingDomain(for: host, in: domains)
    }

    /// Extracts a hostname from text that is *entirely* a URL or a bare host
    /// ("youtube.com", "https://www.youtube.com/watch?v=1"). Text with spaces returns nil,
    /// so a page titled "youtube.com - Google Search" never counts as youtube.com.
    public static func host(inAddress text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains(where: \.isWhitespace) else { return nil }
        var candidate = trimmed.lowercased()
        if let scheme = candidate.range(of: "://") {
            candidate = String(candidate[scheme.upperBound...])
        }
        if let end = candidate.firstIndex(where: { "/?#".contains($0) }) {
            candidate = String(candidate[..<end])
        }
        if let colon = candidate.firstIndex(of: ":") {
            candidate = String(candidate[..<colon])
        }
        return isValidHostname(candidate) ? candidate : nil
    }

    static func isValidHostname(_ host: String) -> Bool {
        hostnameShape(of: host) != nil
    }

    /// A valid hostname that `normalize` would return unchanged.
    private static func isNormalized(_ host: String) -> Bool {
        guard let shape = hostnameShape(of: host), !shape.hasUppercase else { return false }
        return !(shape.labels > 2 && host.utf8.starts(with: "www.".utf8))
    }

    /// Two or more labels of 1 to 63 ASCII letters, digits and inner hyphens, 253 characters
    /// at most. A real top-level domain is never all digits, so IP addresses are rejected.
    private static func hostnameShape(of host: String) -> (labels: Int, hasUppercase: Bool)? {
        guard host.utf8.count <= 253 else { return nil }
        let hyphen = UInt8(ascii: "-")
        var labels = 1
        var length = 0
        var previous: UInt8 = 0
        var hasUppercase = false
        var isNumeric = true
        for byte in host.utf8 {
            switch byte {
            case UInt8(ascii: "."):
                guard length > 0, previous != hyphen else { return nil }
                labels += 1
                length = 0
                isNumeric = true
                previous = byte
                continue
            case UInt8(ascii: "a")...UInt8(ascii: "z"): isNumeric = false
            case UInt8(ascii: "A")...UInt8(ascii: "Z"): isNumeric = false; hasUppercase = true
            case UInt8(ascii: "0")...UInt8(ascii: "9"): break
            case hyphen:
                guard length > 0 else { return nil }
                isNumeric = false
            default: return nil
            }
            length += 1
            guard length <= 63 else { return nil }
            previous = byte
        }
        guard labels >= 2, length > 0, previous != hyphen, !isNumeric else { return nil }
        return (labels, hasUppercase)
    }
}
