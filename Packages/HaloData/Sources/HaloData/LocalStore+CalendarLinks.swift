import Foundation
import GRDB

/// What Halo keeps from one calendar event (add-small-requests D1): the meetings recorded from it and the notes that
/// link to one of those meetings. Titles stay in memory and are never logged.
public struct CalendarEventLinks: Equatable, Sendable {
    public struct Meeting: Equatable, Sendable, Identifiable {
        public var id: String
        public var startedAt: Date
        public var state: MeetingState
        /// The recorded length, nil while it records or when it was never stored.
        public var durationMs: Int?

        public init(id: String, startedAt: Date, state: MeetingState, durationMs: Int?) {
            self.id = id
            self.startedAt = startedAt
            self.state = state
            self.durationMs = durationMs
        }
    }

    public struct Note: Equatable, Sendable, Identifiable {
        public var id: String
        public var title: String

        public init(id: String, title: String) {
            self.id = id
            self.title = title
        }
    }

    /// Newest first.
    public var meetings: [Meeting]
    /// Newest first.
    public var notes: [Note]

    public init(meetings: [Meeting] = [], notes: [Note] = []) {
        self.meetings = meetings
        self.notes = notes
    }

    public var isEmpty: Bool { meetings.isEmpty && notes.isEmpty }
}

extension LocalStore {
    /// The address a note uses to link to a meeting; `calendarLinks` finds notes by it.
    public static func meetingLink(_ id: String) -> String { "halo://meeting/\(id)" }

    /// The address of a note whose title cannot be a wikilink (add-small-requests D3).
    public static func noteLink(_ id: String) -> String { "halo://note/\(id)" }

    /// The meeting a `halo:` link names, or nil for any other link.
    public static func meetingID(link: URL) -> String? { itemID(link, address: meetingLink) }

    /// The note a `halo:` link names, or nil for any other link.
    public static func noteID(link: URL) -> String? { itemID(link, address: noteLink) }

    private static func itemID(_ link: URL, address: (String) -> String) -> String? {
        let id = link.lastPathComponent
        guard UUID(uuidString: id) != nil, address(id) == link.absoluteString else { return nil }
        return id
    }

    /// The meetings linked to a calendar event and the notes that link to them, Trash excluded. `occurrence` is the
    /// repeating event's original date; nil matches every meeting of an event that does not repeat. A meeting with no
    /// calendar link is never guessed at.
    public func calendarLinks(seriesKey: String, occurrence: Date?) async throws -> CalendarEventLinks {
        let stamp = occurrence.map { StoreTime.string(from: $0) }
        return try await exclusive {
            try await self.read { db in
                let meetings = try Row.fetchAll(
                    db,
                    sql: """
                        SELECT id, COALESCE(started_at, created_at) AS started, state, duration_ms FROM meeting
                        WHERE calendar_series_key = ? AND (? IS NULL OR occurrence_date = ?) AND trashed_at IS NULL
                          AND origin = 'meeting'
                        ORDER BY started DESC, id DESC
                        """,
                    arguments: [seriesKey, stamp, stamp]
                ).map { row in
                    let started: String = row["started"]
                    let state: String = row["state"]
                    guard let startedAt = StoreTime.date(from: started) else { throw StoreError.fileSystem }
                    return CalendarEventLinks.Meeting(
                        id: row["id"], startedAt: startedAt, state: MeetingState(rawValue: state) ?? .done,
                        durationMs: row["duration_ms"])
                }
                var notes: [CalendarEventLinks.Note] = []
                for meeting in meetings {
                    notes += try Row.fetchAll(
                        db,
                        sql: """
                            SELECT id, CASE WHEN title IS NULL OR trim(title) = '' THEN 'Note' ELSE title END AS title
                            FROM note WHERE trashed_at IS NULL AND instr(body, ?) > 0
                            ORDER BY created_at DESC, id DESC
                            """,
                        arguments: [Self.meetingLink(meeting.id)]
                    ).map { CalendarEventLinks.Note(id: $0["id"], title: $0["title"]) }
                }
                var seen: Set<String> = []
                return CalendarEventLinks(meetings: meetings, notes: notes.filter { seen.insert($0.id).inserted })
            }
        }
    }
}
