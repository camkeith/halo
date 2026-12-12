import Foundation

/// A call link found in an event: its host from `CallLinkHost.hosts` and the link alone.
public struct CallLink: Hashable, Sendable {
    public var host: String
    /// The validated join URL, if available.
    public var url: URL?

    public init(host: String, url: URL?) {
        self.host = host
        self.url = url
    }
}

/// Detects meeting mentions and finds join URLs (add-calendar-views D8, D9). The event URL is checked first, then
/// the location, then the notes; only the link is returned, never the text around it (review E8).
public enum CallLinkHost {
    /// The same hosts, in the same order, as add-meeting-capture's `CalendarLink.meetingHosts`.
    public static let hosts = ["zoom.us", "meet.google.com", "teams.microsoft.com", "webex.com"]

    /// Whether `field` holds a call link host: `CalendarLink.hasMeetingLink`'s rule for one field.
    public static func contains(_ field: String) -> Bool {
        let lowercased = field.lowercased()
        return hosts.contains { lowercased.contains($0) }
    }

    /// The supported provider for an HTTP(S) URL whose parsed host is the provider's domain or a subdomain.
    public static func provider(for url: URL) -> String? {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
            let host = url.host(percentEncoded: true)?.lowercased()
        else { return nil }
        return hosts.first { host == $0 || host.hasSuffix(".\($0)") }
    }

    /// The first call link in the URL, location or notes, or nil.
    public static func find(url: URL?, location: String?, notes: String?) -> CallLink? {
        if let url, let host = provider(for: url) {
            return CallLink(host: host, url: url)
        }
        for text in [location, notes].compactMap({ $0 }) {
            if let found = link(in: text) { return found }
        }
        return nil
    }

    /// The first valid join URL in a whitespace-separated word, cut to the link: from its `http` scheme when it has one,
    /// up to a quote or angle bracket, without trailing punctuation, and given `https://` when it has no scheme.
    private static func link(in text: String) -> CallLink? {
        for word in text.split(whereSeparator: \.isWhitespace) {
            guard contains(String(word)) else { continue }
            var candidate = Substring(word)
            if let scheme = candidate.range(of: "http", options: .caseInsensitive),
                candidate[scheme.lowerBound...].range(of: "://") != nil
            {
                candidate = candidate[scheme.lowerBound...]
            }
            if let stop = candidate.firstIndex(where: { "\"'<>".contains($0) }) {
                candidate = candidate[..<stop]
            }
            let link = String(candidate).trimmingCharacters(in: CharacterSet(charactersIn: "([{\"'<>.,;:!?)]}"))
            let spelled = link.range(of: "://") == nil ? "https://\(link)" : link
            guard let url = URL(string: spelled), let host = provider(for: url) else { continue }
            return CallLink(host: host, url: url)
        }
        return nil
    }
}
