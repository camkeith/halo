import Foundation
import GRDB
import HaloCore

extension LocalStore {
    /// Bind future projection pages and reviews to one published generation.
    func activeGraphGeneration(_ source: GraphImportSource) async throws -> UUID? {
        try await read { db in
            let value = try String.fetchOne(
                db, sql: "SELECT id FROM graph_source_generation WHERE source=? AND state='active'",
                arguments: [source.rawValue])
            return value.flatMap { UUID(uuidString: $0) }
        }
    }

    func contactsGraphNames(generation: UUID, offset: Int = 0) async throws -> [String] {
        try await read { db in
            try GraphImportSource.contacts.requireActive(db, generation: generation)
            return try String.fetchAll(
                db,
                sql: """
                    SELECT name FROM contacts_graph_name
                    WHERE generation=? AND position>=? ORDER BY position LIMIT 32
                    """, arguments: [generation.uuidString, offset])
        }
    }

    func calendarGraphOccurrences(
        generation: UUID, scope: CalendarGraphScope, afterID: Int64 = 0
    ) async throws -> [(id: Int64, event: CalendarGraphOccurrence)] {
        try await read { db in
            try GraphImportSource.calendar.requireActive(db, generation: generation)
            let rows = try Row.fetchAll(
                db,
                sql: """
                    SELECT * FROM calendar_graph_occurrence
                    WHERE generation=? AND source_id=? AND calendar_id=? AND id>? ORDER BY id LIMIT 8
                    """, arguments: [generation.uuidString, scope.sourceID, scope.calendarID, afterID])
            return try rows.map { row in
                let original: Double? = row["original"]
                let zone: String? = row["time_zone"]
                let id: Int64 = row["id"]
                let names = try String.fetchAll(
                    db, sql: "SELECT name FROM calendar_graph_invitee WHERE occurrence_id = ? ORDER BY position",
                    arguments: [id])
                let event = CalendarGraphOccurrence(
                    itemID: row["item_id"], original: original.map { Date(timeIntervalSinceReferenceDate: $0) },
                    title: row["title"],
                    interval: DateInterval(
                        start: Date(timeIntervalSinceReferenceDate: row["start_at"]),
                        end: Date(timeIntervalSinceReferenceDate: row["end_at"])),
                    timeZone: zone.flatMap { TimeZone(identifier: $0) }, inviteeNames: names)
                return (id, event)
            }
        }
    }
}

extension GraphImportSource {
    func requireActive(_ db: Database, generation: UUID) throws {
        guard
            try Int.fetchOne(
                db, sql: "SELECT 1 FROM graph_source_generation WHERE source=? AND state='active' AND id=?",
                arguments: [rawValue, generation.uuidString]) == 1
        else { throw StoreError.conflict }
    }
}
