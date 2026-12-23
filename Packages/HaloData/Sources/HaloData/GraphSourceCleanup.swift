import Foundation
import GRDB

extension LocalStore {
    /// Immediately hide both the published data and unfinished work without removing app consent.
    public func quarantineCalendarGraph(revision: UUID) async throws {
        _ = try await withdrawGraphSource(.calendar, revision: revision, forget: false)
    }

    public func quarantineContactsGraph(revision: UUID) async throws {
        _ = try await withdrawGraphSource(.contacts, revision: revision, forget: false)
    }

    func withdrawGraphSource(_ source: GraphImportSource, revision: UUID, forget: Bool) async throws -> Bool {
        let removed = try await exclusive {
            guard let current = try await self.read({ try source.revision($0) }) else { return false }
            guard current == revision else { throw StoreError.conflict }
            let gate = source == .calendar ? self.calendarGraphReadGate : self.contactsGraphReadGate
            gate.invalidate()
            try await self.withGraphPresentationWithdrawal {
                try await self.write { db in
                    guard try source.revision(db) == revision else { throw StoreError.conflict }
                    try db.execute(
                        sql: """
                            UPDATE graph_source_generation SET state='retired'
                            WHERE source=? AND state IN ('active','staging') AND revision=?
                            """, arguments: [source.rawValue, revision.uuidString])
                    guard forget else { return }
                    switch source {
                    case .calendar:
                        try db.execute(sql: "DELETE FROM calendar_graph_grant WHERE id=1")
                    case .contacts:
                        try db.execute(sql: "DELETE FROM contacts_graph_grant WHERE id=1")
                    }
                    guard db.changesCount == 1 else { throw StoreError.conflict }
                }
            }
            return true
        }
        if forget {
            while try await cleanGraphSourceBatch(source: source, revision: revision, mayProceed: { true }) {
                await Task.yield()
            }
            try await exclusive { try await self.requireFullTruncate() }
        }
        return removed
    }

    /// Call after publication or quarantine, and on reopen to resume an interrupted purge. What was projected from a
    /// replaced calendar refresh goes here too: the background pass waits for power and an idle Mac.
    /// The final call retries the WAL checkpoint even if the last row was removed before a crash.
    public func advanceGraphSourceCleanup(mayProceed: @escaping @Sendable () -> Bool) async throws -> Bool {
        if try await cleanGraphSourceBatch(source: nil, revision: nil, mayProceed: mayProceed) { return true }
        if try await read({ db in try GraphAttendance.holdsReplacedRefresh(db) }),
            try await advanceGraphCalendarWork(mayProceed: mayProceed) != .idle
        {
            return true
        }
        try await exclusive {
            try checkGraphWork(mayProceed)
            try await self.requireFullTruncate()
        }
        return false
    }

    private func cleanGraphSourceBatch(
        source: GraphImportSource?, revision: UUID?, mayProceed: @Sendable () -> Bool
    ) async throws -> Bool {
        try checkGraphWork(mayProceed)
        return try await exclusive {
            let calendar = self.calendarGraphReadGate.current.uuidString
            let contacts = self.contactsGraphReadGate.current.uuidString
            return try await self.write { db in
                try checkGraphWork(mayProceed)
                let generation: String?
                if let source, let revision {
                    generation = try String.fetchOne(
                        db,
                        sql: """
                            SELECT id FROM graph_source_generation
                            WHERE state='retired' AND source=? AND revision=? LIMIT 1
                            """, arguments: [source.rawValue, revision.uuidString])
                } else {
                    // No permit survives close or a recovery-key change. Retire abandoned imports
                    // without touching a refresh admitted during this session.
                    try db.execute(
                        sql: """
                            UPDATE graph_source_generation SET state='retired'
                            WHERE state='staging' AND (
                              (source='calendar' AND id<>?) OR (source='contacts' AND id<>?)
                            )
                            """, arguments: [calendar, contacts])
                    generation = try String.fetchOne(
                        db, sql: "SELECT id FROM graph_source_generation WHERE state='retired' LIMIT 1")
                }
                guard let generation else { return false }
                // With no refresh left, everything derived from the calendar goes first. Under a new one the calendar
                // pass keeps what the calendar still lists, and with it the owner's pins, and takes the rest.
                if source != .contacts, try db.tableExists("graph_event_series"),
                    try Int.fetchOne(
                        db, sql: "SELECT 1 FROM graph_source_generation WHERE source='calendar' AND state='active'")
                        == nil,
                    try GraphLifecycle.removeCalendar(db, keeping: nil, limit: 32)
                {
                    return true
                }
                // Each occurrence cascades to at most 128 invitees. All scans use a generation index.
                for sql in [
                    """
                    DELETE FROM calendar_graph_occurrence WHERE id IN (
                      SELECT id FROM calendar_graph_occurrence WHERE generation=? LIMIT 1
                    )
                    """,
                    """
                    DELETE FROM calendar_graph_cursor WHERE rowid IN (
                      SELECT rowid FROM calendar_graph_cursor WHERE generation=? LIMIT 32
                    )
                    """,
                    """
                    DELETE FROM contacts_graph_name WHERE rowid IN (
                      SELECT rowid FROM contacts_graph_name WHERE generation=? LIMIT 32
                    )
                    """,
                    "DELETE FROM graph_source_generation WHERE id=? AND state='retired'",
                ] {
                    try checkGraphWork(mayProceed)
                    try db.execute(sql: sql, arguments: [generation])
                    if db.changesCount > 0 { break }
                }
                return true
            }
        }
    }
}
