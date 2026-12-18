import Foundation
import GRDB
import HaloCore

public struct CalendarGraphOccurrence: Equatable, Sendable {
    public let itemID: String
    /// Nil only for a nonrecurring event. Never substitute the edited start.
    public let original: Date?
    public let title: String
    public let interval: DateInterval
    public let timeZone: TimeZone?
    public let inviteeNames: [String]

    public init(
        itemID: String, original: Date?, title: String, interval: DateInterval, timeZone: TimeZone?,
        inviteeNames: [String]
    ) {
        self.itemID = itemID
        self.original = original
        self.title = title
        self.interval = interval
        self.timeZone = timeZone
        self.inviteeNames = inviteeNames
    }
}

/// One refresh per source. A new refresh supersedes any results still in flight.
public struct GraphSourcePermit: Sendable {
    let gate: CalendarGraphReadGate
    let generation: UUID
    let revision: UUID
    let calendar: CalendarGraphGrant?
    public let calendarWindow: DateInterval?

    public func check() throws {
        try Task.checkCancellation()
        guard gate.current == generation else { throw StoreError.conflict }
    }
}

private func contactsRevision(_ db: Database) throws -> UUID? {
    guard let value = try String.fetchOne(db, sql: "SELECT revision FROM contacts_graph_grant WHERE id = 1")
    else { return nil }
    guard let revision = UUID(uuidString: value) else { throw StoreError.conflict }
    return revision
}

private func validName(_ name: String) -> Bool {
    name.utf8.count <= 1024 && !name.contains("@") && !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
}

extension LocalStore {
    public func contactsGraphGrant() async throws -> UUID? {
        try await read(contactsRevision)
    }

    public func grantContactsGraphAccess() async throws -> UUID {
        try await exclusive {
            try await self.writeNote { db in
                if let current = try contactsRevision(db) { return current }
                let revision = UUID()
                try db.execute(sql: "INSERT INTO contacts_graph_grant VALUES (1, ?)", arguments: [revision.uuidString])
                return revision
            }
        }
    }

    @discardableResult public func revokeContactsGraphAccess(revision: UUID) async throws -> Bool {
        try await withdrawGraphSource(.contacts, revision: revision, forget: true)
    }

    public func beginCalendarGraphRefresh(
        grant: CalendarGraphGrant, endingAt cutoff: Date? = nil, calendar: Calendar = .current,
        mayProceed: @Sendable () -> Bool
    ) async throws -> GraphSourcePermit {
        let window: DateInterval
        if let cutoff {
            guard cutoff.timeIntervalSinceReferenceDate.isFinite,
                let start = calendar.date(byAdding: .month, value: -12, to: cutoff), start < cutoff
            else { throw CalendarGraphGrantError.invalidSelection }
            window = DateInterval(start: start, end: cutoff)
        } else {
            window = grant.interval
        }
        return try await beginGraphRefresh(
            revision: grant.revision, calendar: grant, window: window, mayProceed: mayProceed)
    }

    public func beginContactsGraphRefresh(
        revision: UUID, mayProceed: @Sendable () -> Bool
    ) async throws -> GraphSourcePermit {
        try await beginGraphRefresh(revision: revision, calendar: nil, mayProceed: mayProceed)
    }

    private func beginGraphRefresh(
        revision: UUID, calendar: CalendarGraphGrant?, window: DateInterval? = nil,
        mayProceed: @Sendable () -> Bool
    ) async throws -> GraphSourcePermit {
        try checkGraphWork(mayProceed)
        let source: GraphImportSource = calendar == nil ? .contacts : .calendar
        let generation = UUID()
        return try await exclusive {
            try await self.writeNote { db in
                try checkGraphWork(mayProceed)
                if let calendar {
                    guard try CalendarGraphGrant.read(db) == calendar else { throw StoreError.conflict }
                } else {
                    guard try contactsRevision(db) == revision else { throw StoreError.conflict }
                }
                try db.execute(
                    sql: "UPDATE graph_source_generation SET state='retired' WHERE source=? AND state='staging'",
                    arguments: [source.rawValue])
                try db.execute(
                    sql: """
                        INSERT INTO graph_source_generation(id, source, revision, state, remaining)
                        VALUES (?, ?, ?, 'staging', ?)
                        """,
                    arguments: [
                        generation.uuidString, source.rawValue, revision.uuidString, calendar?.scopes.count ?? 0,
                    ])
                try checkGraphWork(mayProceed)
            }
            let gate = calendar == nil ? self.contactsGraphReadGate : self.calendarGraphReadGate
            gate.replace(with: generation)
            return GraphSourcePermit(
                gate: gate, generation: generation, revision: revision, calendar: calendar, calendarWindow: window)
        }
    }

    /// The adapter advances its enumeration only after each batch commits.
    public func stageContactsGraph(
        _ names: [String], startingAt: Int, refresh: GraphSourcePermit, mayProceed: @Sendable () -> Bool
    ) async throws {
        guard refresh.gate === contactsGraphReadGate, !names.isEmpty, names.count <= 32,
            names.allSatisfy(validName)
        else { throw StoreError.conflict }
        try await stageGraphWork(refresh, mayProceed: mayProceed) { db in
            try db.execute(
                sql: "UPDATE graph_source_generation SET contact_count=contact_count+? WHERE id=? AND contact_count=?",
                arguments: [names.count, refresh.generation.uuidString, startingAt])
            guard db.changesCount == 1 else { throw StoreError.conflict }
            let insert = try db.makeStatement(sql: "INSERT INTO contacts_graph_name VALUES (?, ?, ?)")
            for (offset, name) in names.enumerated() {
                try checkGraphWork(mayProceed)
                try insert.execute(arguments: [refresh.generation.uuidString, startingAt + offset, name])
            }
        }
    }

    /// A Calendar refresh is complete only after every scope reached the cutoff. Contacts supplies
    /// the final authorized enumeration count, including zero, only upon successful exhaustion.
    public func publishGraphSource(
        _ refresh: GraphSourcePermit, completedContactCount: Int? = nil, mayProceed: @Sendable () -> Bool
    ) async throws {
        let source: GraphImportSource = refresh.calendar == nil ? .contacts : .calendar
        guard refresh.gate === (source == .calendar ? calendarGraphReadGate : contactsGraphReadGate),
            (completedContactCount != nil) == (source == .contacts)
        else { throw StoreError.conflict }
        try refresh.check()
        try checkGraphWork(mayProceed)
        try await exclusiveWithGraphWithdrawal {
            try await self.writeNote { db in
                try refresh.validate(db, mayProceed: mayProceed)
                // The v30 grant window and scope set are immutable under its revision.
                // Every authorized scope must also have advanced its cursor to the cutoff.
                try db.execute(
                    sql: "UPDATE graph_source_generation SET state='retired' WHERE source=? AND state='active'",
                    arguments: [source.rawValue])
                try db.execute(
                    sql: """
                        UPDATE graph_source_generation SET state='active'
                        WHERE id=? AND state='staging' AND remaining=0 AND contact_count=?
                        """, arguments: [refresh.generation.uuidString, completedContactCount ?? 0])
                guard db.changesCount == 1 else { throw StoreError.conflict }
                try refresh.check()
                try checkGraphWork(mayProceed)
            }
            refresh.gate.invalidate()
        }
    }

    private func stageGraphWork<T: Sendable>(
        _ refresh: GraphSourcePermit, mayProceed: @Sendable () -> Bool,
        writePage: @Sendable (Database) throws -> T
    ) async throws -> T {
        try refresh.check()
        try checkGraphWork(mayProceed)
        return try await exclusive {
            try await self.writeNote { db in
                try refresh.validate(db, mayProceed: mayProceed)
                let value = try writePage(db)
                try refresh.check()
                try checkGraphWork(mayProceed)
                return value
            }
        }
    }
}

func checkGraphWork(_ mayProceed: @Sendable () -> Bool) throws {
    try Task.checkCancellation()
    guard mayProceed() else { throw CancellationError() }
}

enum GraphImportSource: String, Sendable {
    case calendar, contacts

    func revision(_ db: Database) throws -> UUID? {
        switch self {
        case .calendar:
            let value = try String.fetchOne(db, sql: "SELECT revision FROM calendar_graph_grant WHERE id=1")
            return value.flatMap { UUID(uuidString: $0) }
        case .contacts:
            return try contactsRevision(db)
        }
    }
}

extension GraphSourcePermit {
    fileprivate func validate(_ db: Database, mayProceed: @Sendable () -> Bool) throws {
        try check()
        try checkGraphWork(mayProceed)
        let source: GraphImportSource = calendar == nil ? .contacts : .calendar
        guard try source.revision(db) == revision,
            try Int.fetchOne(
                db,
                sql: "SELECT 1 FROM graph_source_generation WHERE id=? AND source=? AND revision=? AND state='staging'",
                arguments: [generation.uuidString, source.rawValue, revision.uuidString]) == 1
        else { throw StoreError.conflict }
    }
}

extension LocalStore {
    /// Bind the provider read to a specific refresh and its next half-open interval.
    public func admitCalendarGraphPage(
        refresh: GraphSourcePermit, scope: CalendarGraphScope, interval: DateInterval
    ) async throws -> CalendarGraphReadPermit {
        guard refresh.gate === calendarGraphReadGate, let grant = refresh.calendar, let window = refresh.calendarWindow,
            grant.scopes.contains(scope), interval.start >= window.start,
            interval.end <= window.end, interval.duration > 0, interval.duration <= 31 * 86_400
        else { throw CalendarGraphGrantError.notGranted }
        return try await exclusive {
            try await self.readForNotesWrite { db in
                try refresh.validate(db) { true }
                let next = try Double.fetchOne(
                    db,
                    sql: """
                        SELECT next_start FROM calendar_graph_cursor
                        WHERE generation=? AND source_id=? AND calendar_id=?
                        """, arguments: [refresh.generation.uuidString, scope.sourceID, scope.calendarID])
                let expected = next ?? window.start.timeIntervalSinceReferenceDate
                guard interval.start.timeIntervalSinceReferenceDate == expected,
                    try Int.fetchOne(
                        db,
                        sql: """
                            SELECT 1 FROM calendar_graph_grant_scope
                            WHERE grant_id=1 AND source_id=? AND calendar_id=?
                            """, arguments: [scope.sourceID, scope.calendarID]) == 1
                else { throw StoreError.conflict }
            }
            try refresh.check()
            return CalendarGraphReadPermit(
                scope: scope, interval: interval, gate: refresh.gate, generation: refresh.generation,
                refreshID: refresh.generation)
        }
    }

    /// A failed page leaves its in-progress rows hidden. Retry from the same lower bound,
    /// clearing only those rows before accepting the new page. Completed pages stay staged.
    public func stageCalendarGraph(
        _ events: [CalendarGraphOccurrence], page: CalendarGraphReadPermit, refresh: GraphSourcePermit,
        mayProceed: @Sendable () -> Bool
    ) async throws {
        guard refresh.gate === calendarGraphReadGate, page.gate === refresh.gate,
            page.refreshID == refresh.generation, let window = refresh.calendarWindow, events.count <= 512
        else { throw StoreError.conflict }
        try page.check()
        let batch = UUID().uuidString
        let generation = refresh.generation.uuidString
        let scope = page.scope
        let start = page.interval.start.timeIntervalSinceReferenceDate
        let end = page.interval.end.timeIntervalSinceReferenceDate
        // Take ownership before removing an incomplete page. A superseded writer cannot
        // commit its cursor after a retry deletes any of its rows.
        try await stageGraphWork(refresh, mayProceed: mayProceed) { db in
            try db.execute(
                sql: """
                    INSERT OR IGNORE INTO calendar_graph_cursor(generation, source_id, calendar_id, next_start)
                    VALUES (?, ?, ?, ?)
                    """,
                arguments: [
                    generation, scope.sourceID, scope.calendarID, window.start.timeIntervalSinceReferenceDate,
                ])
            try db.execute(
                sql: """
                    UPDATE calendar_graph_cursor SET pending_page=?
                    WHERE generation=? AND source_id=? AND calendar_id=? AND next_start=?
                    """, arguments: [batch, generation, scope.sourceID, scope.calendarID, start])
            guard db.changesCount == 1 else { throw StoreError.conflict }
        }
        @Sendable func requirePage(_ db: Database) throws {
            guard
                try Int.fetchOne(
                    db,
                    sql: """
                        SELECT 1 FROM calendar_graph_cursor
                        WHERE generation=? AND source_id=? AND calendar_id=? AND pending_page=?
                        """, arguments: [generation, scope.sourceID, scope.calendarID, batch]) == 1
            else { throw StoreError.conflict }
        }
        while true {
            let deleted = try await stageGraphWork(refresh, mayProceed: mayProceed) { db in
                try requirePage(db)
                try db.execute(
                    sql: """
                        DELETE FROM calendar_graph_occurrence WHERE id IN (
                          SELECT id FROM calendar_graph_occurrence
                          WHERE generation=? AND source_id=? AND calendar_id=? AND start_at>=? LIMIT 1
                        )
                        """, arguments: [generation, scope.sourceID, scope.calendarID, start])
                return db.changesCount > 0
            }
            if !deleted { break }
            await Task.yield()
        }

        var offset = 0
        while offset < events.count {
            var endIndex = offset
            var invitees = 0
            while endIndex < min(offset + 8, events.count) {
                try checkGraphWork(mayProceed)
                let event = events[endIndex]
                try event.validate(in: page.interval)
                if endIndex > offset && invitees + event.inviteeNames.count > 32 { break }
                invitees += event.inviteeNames.count
                endIndex += 1
            }
            let chunk = events[offset..<endIndex]
            try await stageGraphWork(refresh, mayProceed: mayProceed) { db in
                try requirePage(db)
                for event in chunk {
                    try checkGraphWork(mayProceed)
                    try event.insert(db, generation: generation, scope: scope, mayProceed: mayProceed)
                }
            }
            offset = endIndex
            await Task.yield()
        }

        try await stageGraphWork(refresh, mayProceed: mayProceed) { db in
            try db.execute(
                sql: """
                    UPDATE calendar_graph_cursor SET next_start=?, pending_page=NULL
                    WHERE generation=? AND source_id=? AND calendar_id=? AND pending_page=? AND next_start=?
                    """, arguments: [end, generation, scope.sourceID, scope.calendarID, batch, start])
            guard db.changesCount == 1 else { throw StoreError.conflict }
            if page.interval.end == window.end {
                try db.execute(
                    sql: "UPDATE graph_source_generation SET remaining=remaining-1 WHERE id=?",
                    arguments: [generation])
            }
        }
    }
}

extension CalendarGraphOccurrence {
    fileprivate func validate(in page: DateInterval) throws {
        guard itemID.utf8.count <= 4096, !itemID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            title.utf8.count <= 8192, original?.timeIntervalSinceReferenceDate.isFinite != false,
            interval.start >= page.start, interval.start < page.end,
            interval.end.timeIntervalSinceReferenceDate.isFinite,
            !inviteeNames.isEmpty, inviteeNames.count <= 128, inviteeNames.allSatisfy(validName)
        else { throw StoreError.conflict }
    }

    fileprivate func insert(
        _ db: Database, generation: String, scope: CalendarGraphScope,
        mayProceed: @Sendable () -> Bool
    ) throws {
        try db.execute(
            sql: """
                INSERT INTO calendar_graph_occurrence
                  (generation, source_id, calendar_id, item_id, original, title, start_at, end_at, time_zone)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
                """,
            arguments: [
                generation, scope.sourceID, scope.calendarID, itemID, original?.timeIntervalSinceReferenceDate,
                title, interval.start.timeIntervalSinceReferenceDate, interval.end.timeIntervalSinceReferenceDate,
                timeZone?.identifier,
            ])
        let id = db.lastInsertedRowID
        let invitee = try db.makeStatement(sql: "INSERT INTO calendar_graph_invitee VALUES (?, ?, ?)")
        for (position, name) in inviteeNames.enumerated() {
            try checkGraphWork(mayProceed)
            try invitee.execute(arguments: [id, position, name])
        }
    }
}
