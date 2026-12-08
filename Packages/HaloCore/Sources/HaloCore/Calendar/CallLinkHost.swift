import Foundation

/// A call link found in an event: its host from `CallLinkHost.hosts` and the link alone.
public struct CallLink: Hashable, Sendable {
    public var host: String
    /// The link; nil only when the text around the host is not a valid URL.
    public var url: URL?

    public init(host: String, url: URL?) {
        self.host = host
        self.url = url
    }
}

/// Finds an event's call link (add-calendar-views D8, D9). The test is add-meeting-capture's
/// `CalendarLink.hasMeetingLink`: a field's lowercased text contains one of the hosts, so "zoom.us/j/1" without a
/// scheme counts. The URL is checked first, then the location, then the notes; only the link is returned, never the
/// text around it (review E8).
public enum CallLinkHost {
    /// The same hosts, in the same order, as add-meeting-capture's `CalendarLink.meetingHosts`.
    public static let hosts = ["zoom.us", "meet.google.com", "teams.microsoft.com", "webex.com"]

    /// Whether `field` holds a call link host: `CalendarLink.hasMeetingLink`'s rule for one field.
    public static func contains(_ field: String) -> Bool {
        host(in: field.lowercased()) != nil
    }

    /// The first call link in the URL, location or notes, or nil.
    public static func find(url: URL?, location: String?, notes: String?) -> CallLink? {
        if let url, let host = host(in: url.absoluteString.lowercased()) {
            return CallLink(host: host, url: url)
        }
        for text in [location, notes].compactMap({ $0 }) {
            if let found = link(in: text) { return found }
        }
        return nil
    }

    private static func host(in lowercased: String) -> String? {
        hosts.first { lowercased.contains($0) }
    }

    /// The first whitespace-separated word holding a host, cut to the link: from its `http` scheme when it has one,
    /// up to a quote or angle bracket, without trailing punctuation, and given `https://` when it has no scheme.
    private static func link(in text: String) -> CallLink? {
        for word in text.split(whereSeparator: \.isWhitespace) {
            guard let host = host(in: word.lowercased()) else { continue }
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
            return CallLink(host: host, url: URL(string: spelled))
        }
        return nil
    }
}
