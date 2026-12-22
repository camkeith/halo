import Foundation
import GRDB
import HaloCore

/// One occurrence of a calendar event that a question named, such as "the last planning meeting".
public struct GraphEventOccurrence: Equatable, Sendable {
    public let event: GraphNodeSummary
    public let interval: DateInterval
    /// Nil for an event that does not repeat.
    public let original: Date?
    /// The one finished meeting recorded from it, when there is exactly one and it is in scope.
    public let meetingID: String?
}

/// Which occurrence of a uniquely named event is meant.
public enum GraphEventPlace: Equatable, Sendable {
    /// The latest one that ended by this instant.
    case last(before: Date)
    /// The only one that touches this range.
    case during(DateInterval)
}

public enum GraphEventResult: Equatable, Sendable {
    case found(GraphEventOccurrence)
    /// Several events have the name, or several occurrences fit. The caller must not search a wider range instead.
    case ambiguous
    case unavailable
}

extension LocalStore {
    /// Resolves an exact event title and a place in time to one occurrence, or says that it cannot. Reads only the
    /// current calendar refresh, and only for a scope that asks for calendar relations.
    public func graphEventOccurrence(
        named title: String, _ place: GraphEventPlace, scope: GraphEvidenceScope
    ) async throws -> GraphEventResult {
        let key = GraphResolver.nameKey(title)
        guard !key.isEmpty, scope.relationScopes.contains(GraphAttendance.scope) else { return .unavailable }
        try Task.checkCancellation()
        let generation = try await vaultExportGeneration()
        let result = try await read { db in try GraphAttendance.occurrence(db, named: key, place, scope: scope) }
        try Task.checkCancellation()
        guard try await vaultExportGeneration() == generation else { throw StoreError.conflict }
        return result
    }
}

extension GraphAttendance {
    fileprivate static func occurrence(
        _ db: Database, named key: String, _ place: GraphEventPlace, scope: GraphEvidenceScope
    ) throws -> GraphEventResult {
        guard
            let generation = try String.fetchOne(
                db,
                sql: """
                    SELECT g.id FROM graph_source_generation g JOIN calendar_graph_grant a ON a.revision=g.revision
                    WHERE g.source='calendar' AND g.state='active'
                    """)
        else { return .unavailable }
        // Titles come from the refresh itself: an event the background pass has not reached yet still makes the name
        // ambiguous.
        let series = try Row.fetchAll(
            db,
            sql: """
                SELECT source_id,calendar_id,item_id,title,max(start_at) FROM calendar_graph_occurrence
                WHERE generation=? GROUP BY source_id,calendar_id,item_id
                """, arguments: [generation]
        ).filter { GraphResolver.nameKey($0["title"]) == key }
        guard let only = series.first else { return .unavailable }
        guard series.count == 1 else { return .ambiguous }
        guard
            let node = try String.fetchOne(
                db,
                sql: """
                    SELECT e.node_key FROM graph_event_series s JOIN entity e ON e.id=s.entity_id
                    WHERE s.source_id=? AND s.calendar_id=? AND s.item_id=?
                    """,
                arguments: [only["source_id"] as String, only["calendar_id"] as String, only["item_id"] as String]),
            let event = try GraphNeighborReader.node(db, id: node, scope: scope, time: .during(nil))
        else { return .unavailable }

        let filter: String
        let bounds: StatementArguments
        switch place {
        case .last(let instant):
            filter = "end_at<=? ORDER BY start_at DESC,id DESC LIMIT 1"
            bounds = [instant.timeIntervalSinceReferenceDate]
        case .during(let range):
            // Half open, and an event without a length counts at its instant.
            filter = "start_at<? AND (end_at>? OR (start_at=end_at AND start_at>=?)) ORDER BY start_at,id LIMIT 2"
            bounds = [
                range.end.timeIntervalSinceReferenceDate, range.start.timeIntervalSinceReferenceDate,
                range.start.timeIntervalSinceReferenceDate,
            ]
        }
        let rows = try Row.fetchAll(
            db,
            sql: """
                SELECT id,original,start_at,end_at FROM calendar_graph_occurrence
                WHERE generation=? AND source_id=? AND calendar_id=? AND item_id=? AND \(filter)
                """,
            arguments: [
                generation, only["source_id"] as String, only["calendar_id"] as String, only["item_id"] as String,
            ] + bounds)
        guard let row = rows.first else { return .unavailable }
        guard rows.count == 1 else { return .ambiguous }
        let recording = try String.fetchOne(
            db,
            sql: """
                SELECT p.meeting_id FROM meeting_calendar_proof p JOIN calendar_graph_occurrence o ON o.id=?
                  AND o.source_id=p.source_id AND o.calendar_id=p.calendar_id AND o.item_id=p.item_id
                  AND o.original IS p.original
                WHERE \(onlyRecording)
                """, arguments: [row["id"] as Int64])
        return .found(
            GraphEventOccurrence(
                event: event,
                interval: DateInterval(
                    start: Date(timeIntervalSinceReferenceDate: row["start_at"]),
                    end: Date(timeIntervalSinceReferenceDate: row["end_at"])),
                original: (row["original"] as Double?).map { Date(timeIntervalSinceReferenceDate: $0) },
                meetingID: recording.flatMap { scope.meetings.contains($0) ? $0 : nil }))
    }
}
