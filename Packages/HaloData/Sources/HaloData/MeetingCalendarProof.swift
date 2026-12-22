import Foundation
import GRDB
import HaloCore

/// A capture-only authorization. Never authorizes reading invitations or attendees.
public struct MeetingCalendarPermit: Sendable {
    fileprivate let grant: CalendarGraphGrant
    fileprivate let gate: CalendarGraphReadGate
    fileprivate let generation: UUID

    public func allows(_ scope: CalendarGraphScope) -> Bool {
        gate.current == generation && grant.scopes.contains(scope)
    }
}

public struct MeetingCalendarProof: Sendable, Equatable {
    private let permit: MeetingCalendarPermit
    private let scope: CalendarGraphScope
    private let itemID: String
    private let original: Date?

    public init?(permit: MeetingCalendarPermit, scope: CalendarGraphScope, itemID: String, original: Date?) {
        guard permit.allows(scope), !itemID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            original?.timeIntervalSinceReferenceDate.isFinite != false
        else { return nil }
        self.permit = permit
        self.scope = scope
        self.itemID = itemID
        self.original = original
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.permit.grant.revision == rhs.permit.grant.revision && lhs.scope == rhs.scope
            && lhs.itemID == rhs.itemID && lhs.original == rhs.original
    }

    func insertIfCurrent(_ db: Database, meetingID: String) throws {
        guard permit.allows(scope) else { return }
        try db.execute(
            sql: """
                INSERT INTO meeting_calendar_proof
                SELECT ?, g.id, g.revision, s.source_id, s.calendar_id, ?, ?
                FROM calendar_graph_grant g JOIN calendar_graph_grant_scope s ON s.grant_id=g.id
                WHERE g.revision=? AND s.source_id=? AND s.calendar_id=?
                """,
            arguments: [
                meetingID, itemID, original?.timeIntervalSinceReferenceDate, permit.grant.revision.uuidString,
                scope.sourceID, scope.calendarID,
            ])
    }
}

extension LocalStore {
    public func meetingCalendarPermit() async throws -> MeetingCalendarPermit? {
        try await exclusive {
            guard let grant = try await self.readForNotesWrite(CalendarGraphGrant.read) else { return nil }
            return MeetingCalendarPermit(
                grant: grant, gate: self.calendarGraphReadGate, generation: self.calendarGraphReadGate.current)
        }
    }

    /// Only a published invitation can corroborate a recording. Never expose provider keys to the consumer.
    public func recordedMeetingIDs(
        generation: UUID, occurrenceID: Int64, scope: GraphEvidenceScope, limit: Int,
        mayProceed: @Sendable () -> Bool
    ) async throws -> [String] {
        try checkGraphWork(mayProceed)
        let meetingIDs: String?
        switch scope.meetings {
        case .all: meetingIDs = nil
        case .only(let ids): meetingIDs = String(decoding: try JSONEncoder().encode(ids.sorted()), as: UTF8.self)
        }
        let ids = try await read { db in
            try checkGraphWork(mayProceed)
            try GraphImportSource.calendar.requireActive(db, generation: generation)
            return try String.fetchAll(
                db,
                sql: """
                    SELECT m.id FROM calendar_graph_occurrence o
                    JOIN graph_source_generation g ON g.id=o.generation
                    JOIN calendar_graph_grant a ON a.revision=g.revision
                    JOIN meeting_calendar_proof p ON p.revision=a.revision AND p.source_id=o.source_id
                      AND p.calendar_id=o.calendar_id AND p.item_id=o.item_id AND p.original IS o.original
                    JOIN meeting m ON m.id=p.meeting_id
                    WHERE o.generation=? AND o.id=? AND m.trashed_at IS NULL AND m.state='done' AND m.origin='meeting'
                      AND (? IS NULL OR m.id IN (SELECT value FROM json_each(?)))
                    ORDER BY m.id LIMIT ?
                    """, arguments: [generation.uuidString, occurrenceID, meetingIDs, meetingIDs, max(0, limit)]
            )
        }
        try checkGraphWork(mayProceed)
        return ids
    }
}
