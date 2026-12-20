import Foundation
import GRDB
import HaloCore

/// The original instant identifies a recurrence even when the scheduled time changes.
public struct GraphInvitationCitation: Hashable, Sendable {
    public let generation: UUID
    public let scope: CalendarGraphScope
    public let rowID: Int64
    public let itemID: String
    public let original: Date?
}

/// Each invitee position is a separate unresolved mention. An invitation never proves attendance.
public struct GraphInvitationProof: Equatable, Sendable {
    public let citation: GraphInvitationCitation
    public let event: CalendarGraphOccurrence
}

public struct GraphCalendarPage: Sendable {
    public let proofs: [GraphInvitationProof]
    /// Continue until nil, including when every occurrence on this page was outside the time filter.
    public let nextAfterID: Int64?
}

public struct GraphContactCandidate: Hashable, Sendable {
    public let generation: UUID
    public let position: Int
    public let name: String
}

extension LocalStore {
    /// Serialize with publication and withdrawal. The app supplies a live permission check,
    /// including startup reconciliation. Published snapshots remain readable during recovery.
    private func readProjection<T: Sendable>(
        _ source: GraphImportSource, generation: UUID? = nil, scope: CalendarGraphScope? = nil,
        mayProceed: @Sendable () -> Bool, body: @Sendable (Database, UUID) throws -> T
    ) async throws -> T {
        try await exclusive {
            try checkGraphWork(mayProceed)
            let result = try await self.read { db in
                try checkGraphWork(mayProceed)
                guard let revision = try source.revision(db) else { throw StoreError.conflict }
                if let generation {
                    guard try activeGeneration(db, source: source, revision: revision) == generation
                    else { throw StoreError.conflict }
                }
                if let scope {
                    guard
                        try Int.fetchOne(
                            db,
                            sql:
                                "SELECT 1 FROM calendar_graph_grant_scope WHERE grant_id=1 AND source_id=? AND calendar_id=?",
                            arguments: [scope.sourceID, scope.calendarID]) == 1
                    else { throw StoreError.conflict }
                }
                return try body(db, revision)
            }
            try checkGraphWork(mayProceed)
            return result
        }
    }

    public func graphCalendarGeneration(
        grant: CalendarGraphGrant, mayProceed: @Sendable () -> Bool
    ) async throws -> UUID? {
        try await readProjection(.calendar, mayProceed: mayProceed) { db, revision in
            guard try CalendarGraphGrant.read(db) == grant else { throw StoreError.conflict }
            return try activeGeneration(db, source: .calendar, revision: revision)
        }
    }

    public func graphContactsGeneration(revision: UUID, mayProceed: @Sendable () -> Bool) async throws -> UUID? {
        try await readProjection(.contacts, mayProceed: mayProceed) { db, current in
            guard current == revision else { throw StoreError.conflict }
            return try activeGeneration(db, source: .contacts, revision: revision)
        }
    }

    public func graphContactsPage(
        generation: UUID, offset: Int = 0, mayProceed: @Sendable () -> Bool
    ) async throws -> [GraphContactCandidate] {
        try await readProjection(.contacts, generation: generation, mayProceed: mayProceed) { db, _ in
            try Row.fetchAll(
                db,
                sql: """
                    SELECT position, name FROM contacts_graph_name
                    WHERE generation=? AND position>=? ORDER BY position LIMIT 32
                    """, arguments: [generation.uuidString, offset]
            ).map { GraphContactCandidate(generation: generation, position: $0["position"], name: $0["name"]) }
        }
    }

    public func graphCalendarPage(
        generation: UUID, scope: CalendarGraphScope, afterID: Int64 = 0, time: GraphTimeFilter = .during(nil),
        mayProceed: @Sendable () -> Bool
    ) async throws -> GraphCalendarPage {
        try await readProjection(.calendar, generation: generation, scope: scope, mayProceed: mayProceed) { db, _ in
            let rows = try Row.fetchAll(
                db,
                sql: """
                    SELECT * FROM calendar_graph_occurrence
                    WHERE generation=? AND source_id=? AND calendar_id=? AND id>? ORDER BY id LIMIT 9
                    """, arguments: [generation.uuidString, scope.sourceID, scope.calendarID, afterID])
            let proofs = try rows.prefix(8).compactMap { row -> GraphInvitationProof? in
                let event = try graphOccurrence(db, row: row)
                let interval = event.interval
                guard
                    time.includes(
                        interval.duration == 0
                            ? .point(interval.start) : .interval(start: interval.start, end: interval.end))
                else { return nil }
                let citation = GraphInvitationCitation(
                    generation: generation, scope: scope, rowID: row["id"], itemID: event.itemID,
                    original: event.original)
                return GraphInvitationProof(citation: citation, event: event)
            }
            return GraphCalendarPage(proofs: proofs, nextAfterID: rows.count > 8 ? rows[7]["id"] : nil)
        }
    }

    public func resolveGraphInvitation(
        _ citation: GraphInvitationCitation, mayProceed: @Sendable () -> Bool
    ) async throws -> CalendarGraphOccurrence {
        let scope = citation.scope
        return try await readProjection(
            .calendar, generation: citation.generation, scope: scope, mayProceed: mayProceed
        ) { db, _ in
            guard
                let row = try Row.fetchOne(
                    db,
                    sql: """
                        SELECT * FROM calendar_graph_occurrence
                        WHERE id=? AND generation=? AND source_id=? AND calendar_id=? AND item_id=? AND original IS ?
                        """,
                    arguments: [
                        citation.rowID, citation.generation.uuidString, scope.sourceID, scope.calendarID,
                        citation.itemID, citation.original?.timeIntervalSinceReferenceDate,
                    ])
            else { throw StoreError.conflict }
            return try graphOccurrence(db, row: row)
        }
    }
}

private func activeGeneration(_ db: Database, source: GraphImportSource, revision: UUID) throws -> UUID? {
    let value = try String.fetchOne(
        db, sql: "SELECT id FROM graph_source_generation WHERE source=? AND revision=? AND state='active'",
        arguments: [source.rawValue, revision.uuidString])
    return value.flatMap { UUID(uuidString: $0) }
}
