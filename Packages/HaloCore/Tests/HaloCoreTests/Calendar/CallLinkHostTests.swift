import Foundation
import HaloCore
import Testing

@Suite struct CallLinkHostTests {
    /// add-meeting-capture's `CalendarLink.hasMeetingLink`, copied from its worktree as the reference (review E7).
    static let meetingHosts = ["zoom.us", "meet.google.com", "teams.microsoft.com", "webex.com"]
    static func hasMeetingLink(url: URL?, location: String?, notes: String?) -> Bool {
        let fields = [url?.absoluteString, location, notes].compactMap { $0?.lowercased() }
        return fields.contains { field in meetingHosts.contains { field.contains($0) } }
    }

    @Test func theHostListMatchesMeetingCapture() {
        #expect(CallLinkHost.hosts == Self.meetingHosts)
    }

    @Test func findsTheLinkInTheURLLocationAndNotes() {
        let url = URL(string: "https://zoom.us/j/123")!
        #expect(CallLinkHost.find(url: url, location: nil, notes: nil) == CallLink(host: "zoom.us", url: url))
        #expect(
            CallLinkHost.find(url: nil, location: "Room 2, MEET.GOOGLE.COM/xyz", notes: nil)
                == CallLink(host: "meet.google.com", url: URL(string: "https://MEET.GOOGLE.COM/xyz")))
        #expect(
            CallLinkHost.find(url: nil, location: nil, notes: "Join at https://teams.microsoft.com/l/meetup.")
                == CallLink(host: "teams.microsoft.com", url: URL(string: "https://teams.microsoft.com/l/meetup")))
        #expect(
            CallLinkHost.find(url: nil, location: nil, notes: "Dial in\n<https://acme.webex.com/meet/x>\nThanks")
                == CallLink(host: "webex.com", url: URL(string: "https://acme.webex.com/meet/x")))
        #expect(
            CallLinkHost.find(url: nil, location: nil, notes: "Zoom:https://zoom.us/j/9?pwd=Ab1")
                == CallLink(host: "zoom.us", url: URL(string: "https://zoom.us/j/9?pwd=Ab1")))
    }

    @Test func aLinkWithoutASchemeIsFound() {
        #expect(
            CallLinkHost.find(url: nil, location: "zoom.us/j/1", notes: nil)
                == CallLink(host: "zoom.us", url: URL(string: "https://zoom.us/j/1")))
    }

    @Test func theURLComesBeforeTheLocationAndTheLocationBeforeTheNotes() {
        let url = URL(string: "https://webex.com/meet/a")!
        #expect(
            CallLinkHost.find(url: url, location: "zoom.us/j/1", notes: "https://meet.google.com/b")?.host
                == "webex.com")
        #expect(
            CallLinkHost.find(
                url: URL(string: "https://example.com"), location: "zoom.us/j/1", notes: "meet.google.com/b")?
                .host == "zoom.us")
    }

    @Test(arguments: [
        "https://example.invalid/?provider=zoom.us",
        "https://notzoom.us/j/1",
        "https://zoom.us.example.invalid/j/1",
        "ftp://zoom.us/j/1",
    ]) func rejectsUntrustedJoinDestinations(_ address: String) throws {
        let url = try #require(URL(string: address))
        #expect(CallLinkHost.find(url: url, location: nil, notes: nil) == nil)
        #expect(CallLinkHost.find(url: nil, location: address, notes: nil) == nil)
        #expect(CallLinkHost.find(url: nil, location: nil, notes: address) == nil)
    }

    @Test func skipsRejectedCandidatesBeforeAValidLink() {
        let valid = URL(string: "http://us02web.zoom.us/j/1")!
        let unrelated = URL(string: "https://example.invalid/?provider=zoom.us")!
        #expect(
            CallLinkHost.find(url: unrelated, location: "\(unrelated) then \(valid)", notes: nil)
                == CallLink(host: "zoom.us", url: valid))
    }

    @Test func plainTextHasNoLink() {
        #expect(CallLinkHost.find(url: nil, location: "Conference room 4", notes: "Bring the slides") == nil)
        #expect(CallLinkHost.find(url: URL(string: "https://example.com/agenda"), location: nil, notes: nil) == nil)
        #expect(CallLinkHost.find(url: nil, location: nil, notes: nil) == nil)
        #expect(!CallLinkHost.contains("Lunch with Sam"))
    }

    /// Every case add-meeting-capture's `CalendarLinkTests` gives `hasMeetingLink`, plus the edge cases here, answers
    /// the same.
    @Test func answersAsHasMeetingLinkDoes() {
        let cases: [(URL?, String?, String?)] = [
            (URL(string: "https://zoom.us/j/1"), nil, nil),
            (nil, nil, "Join at https://teams.microsoft.com/l/meetup"),
            (URL(string: "https://zoom.us/j/123"), nil, nil),
            (URL(string: "https://webex.com/meet/x"), nil, nil),
            (nil, "Room 2, MEET.GOOGLE.COM/xyz", nil),
            (nil, nil, nil),
            (nil, "zoom.us/j/1", nil),
            (nil, "Conference room 4", "Bring the slides"),
            (URL(string: "https://example.com/agenda"), "Cafe", "See you"),
            (nil, nil, "Notes mention ZOOM.US/J/7 in capitals"),
        ]
        for (url, location, notes) in cases {
            let expected = Self.hasMeetingLink(url: url, location: location, notes: notes)
            #expect((CallLinkHost.find(url: url, location: location, notes: notes) != nil) == expected)
        }
    }
}
