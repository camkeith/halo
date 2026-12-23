import Foundation
import GRDB
import HaloCore

/// What an attendance relation rests on. An invitation says who was asked to come, never who came.
public enum GraphAttendanceBasis: String, Sendable {
    /// A calendar invitation. A surface that shows this relation says "Invited".
    case invited
    /// The finished meeting itself names the person as one of its speakers.
    case present
}

extension LocalStore {
    /// Projects one page of the current calendar refresh: events, who was invited and which recordings belong to
    /// them. Reads only what the owner's consent already stored, never the calendar.
    func advanceGraphCalendarWork(mayProceed: @escaping @Sendable () -> Bool) async throws -> RetrievalBackfillStep {
        try Task.checkCancellation()
        guard mayProceed() else { throw CancellationError() }
        guard try await read({ db in try GraphCalendarWork.next(db) }) != nil else { return .idle }
        // The same recovery confirmation that every other calendar write waits for.
        do { try await requireNotesWriteAccess() } catch { return .idle }
        let generation = try await vaultExportGeneration()
        let page = try await read { db -> GraphCalendarWork.Page? in
            guard mayProceed() else { throw CancellationError() }
            guard let work = try GraphCalendarWork.next(db) else { return nil }
            return try GraphCalendarWork.Page(db, work: work, mayProceed: mayProceed)
        }
        guard let page else { return .idle }
        return try await exclusive {
            let session = self.vaultExportSession
            return try await self.writeNote { db in
                guard mayProceed() else { throw CancellationError() }
                guard try VaultExportGeneration(db, session: session) == generation else { return .stale }
                try page.publish(db, mayProceed: mayProceed)
                return .projected
            }
        }
    }
}

private struct GraphCalendarWork: Equatable, Sendable {
    /// `''` in the table is the occurrences, read first.
    enum Phase: String {
        case occurrences = ""
        case recordings, stale
    }

    let generation: String
    let phase: Phase
    let cursor: Int64

    static func next(_ db: Database) throws -> Self? {
        guard try db.tableExists("graph_event_series"),
            let row = try Row.fetchOne(
                db,
                sql: "SELECT revision,block_id,cursor FROM graph_work WHERE kind='calendar' AND source_id='calendar'"),
            let phase = Phase(rawValue: row["block_id"])
        else { return nil }
        return Self(generation: row["revision"], phase: phase, cursor: row["cursor"])
    }

    func advance(_ db: Database, to phase: Phase?, cursor: Int64 = 0) throws {
        if let phase {
            try db.execute(
                sql: "UPDATE graph_work SET block_id=?,cursor=? WHERE kind='calendar' AND source_id='calendar'",
                arguments: [phase.rawValue, cursor])
        } else {
            try db.execute(sql: "DELETE FROM graph_work WHERE kind='calendar' AND source_id='calendar'")
        }
    }

    /// Everything one step needs, read before the write so a dictation can save meanwhile.
    struct Page: Sendable {
        private static let occurrenceLimit = 8
        private static let recordingLimit = 32
        private static let staleLimit = 16

        private struct Occurrence: Sendable {
            let id: Int64
            let place: GraphAttendance.Place
            let start: Date
            /// The people the names on the invitation resolve to.
            let people: [String]
        }

        private let work: GraphCalendarWork
        private var occurrences: [Occurrence] = []

        init(_ db: Database, work: GraphCalendarWork, mayProceed: () -> Bool) throws {
            self.work = work
            guard work.phase == .occurrences else { return }
            let roster = try GraphMentionRoster.load(db, mayProceed: mayProceed)
            for row in try Row.fetchAll(
                db, sql: "SELECT * FROM calendar_graph_occurrence WHERE generation=? AND id>? ORDER BY id LIMIT ?",
                arguments: [work.generation, work.cursor, Self.occurrenceLimit])
            {
                guard mayProceed() else { throw CancellationError() }
                let event = try graphOccurrence(db, row: row)
                occurrences.append(
                    Occurrence(
                        id: row["id"], place: GraphAttendance.Place(row), start: event.interval.start,
                        people: GraphAttendance.people(event.inviteeNames, in: roster)))
            }
        }

        func publish(_ db: Database, mayProceed: () -> Bool) throws {
            guard try GraphAttendance.isActive(db, generation: work.generation) else {
                return try work.advance(db, to: nil)
            }
            switch work.phase {
            case .occurrences:
                for occurrence in occurrences {
                    guard mayProceed() else { throw CancellationError() }
                    try GraphAttendance.publish(
                        db, occurrence.place, start: occurrence.start, people: occurrence.people,
                        generation: work.generation)
                }
                try work.advance(
                    db, to: occurrences.count < Self.occurrenceLimit ? .recordings : .occurrences,
                    cursor: occurrences.count < Self.occurrenceLimit ? 0 : occurrences.last?.id ?? 0)
            case .recordings:
                let rows = try Row.fetchAll(
                    db,
                    sql: """
                        SELECT p.rowid AS place,p.meeting_id,o.* FROM meeting_calendar_proof p
                        JOIN calendar_graph_occurrence o ON o.generation=?1 AND o.source_id=p.source_id
                          AND o.calendar_id=p.calendar_id AND o.item_id=p.item_id AND o.original IS p.original
                        WHERE p.rowid>?2 AND \(GraphAttendance.onlyRecording) ORDER BY p.rowid LIMIT ?3
                        """, arguments: [work.generation, work.cursor, Self.recordingLimit])
                for row in rows {
                    guard mayProceed() else { throw CancellationError() }
                    try GraphAttendance.publishRecording(
                        db, meeting: row["meeting_id"], of: GraphAttendance.Place(row),
                        start: Date(timeIntervalSinceReferenceDate: row["start_at"]), generation: work.generation)
                }
                try work.advance(
                    db, to: rows.count < Self.recordingLimit ? .stale : .recordings,
                    cursor: rows.count < Self.recordingLimit ? 0 : rows.last?["place"] ?? 0)
            case .stale:
                // What this refresh did not see again is gone from the calendar or older than the consent window.
                if try !GraphLifecycle.removeCalendar(db, keeping: work.generation, limit: Self.staleLimit) {
                    try work.advance(db, to: nil)
                }
            }
        }
    }
}

/// Event nodes, invitations and recordings on the shared graph. Every row belongs to one published calendar refresh
/// and is read only while that refresh is the active one, so quarantine and Forget hide it at once.
enum GraphAttendance {
    /// The relation scope. A reader sees calendar relations only when it asks for them, which it does while it holds
    /// live calendar access.
    static let scope = "calendar"
    private static let seriesOccurrence = "series"

    /// One occurrence of one series of one calendar in one account.
    struct Place: Sendable {
        let source: String
        let calendar: String
        let item: String
        /// Reference seconds of the instant the series first gave it. A moved occurrence keeps it.
        let original: Double?

        init(_ row: Row) {
            source = row["source_id"]
            calendar = row["calendar_id"]
            item = row["item_id"]
            original = row["original"]
        }

        var occurrence: String { original.map { "\($0)" } ?? "single" }
    }

    private struct Series {
        let id: String
        let node: String
        let member: String
    }

    /// People only, and only by a full name or a name the owner confirmed. A name that fits two people fits nobody.
    static func people(_ names: [String], in roster: GraphMentionRoster) -> [String] {
        var seen = Set<String>()
        return names.compactMap { name in
            guard case .owner(let id) = roster.resolve(name, answers: GraphNameAnswers()),
                roster.owners[id]?.kind == .person, seen.insert(id).inserted
            else { return nil }
            return id
        }
    }

    static func isActive(_ db: Database, generation: String) throws -> Bool {
        try Int.fetchOne(
            db.cachedStatement(
                sql: """
                    SELECT 1 FROM graph_source_generation g JOIN calendar_graph_grant a ON a.revision=g.revision
                    WHERE g.id=? AND g.source='calendar' AND g.state='active'
                    """), arguments: [generation]) == 1
    }

    /// Whether anything projected from an earlier refresh still stands beside the active one.
    static func holdsReplacedRefresh(_ db: Database) throws -> Bool {
        guard try db.tableExists("graph_event_series") else { return false }
        return try Int.fetchOne(
            db,
            sql: """
                SELECT 1 FROM graph_source_generation g JOIN graph_membership m ON m.kind='calendar' AND m.revision<>g.id
                WHERE g.source='calendar' AND g.state='active' LIMIT 1
                """) != nil
    }

    /// Two recordings of one occurrence leave it open which one is the recording, so neither is linked.
    static let onlyRecording = """
        1=(SELECT count(*) FROM meeting_calendar_proof same JOIN meeting m ON m.id=same.meeting_id
          JOIN calendar_graph_grant g ON g.revision=same.revision
          WHERE same.source_id=p.source_id AND same.calendar_id=p.calendar_id AND same.item_id=p.item_id
            AND same.original IS p.original AND m.state='done' AND m.trashed_at IS NULL)
        AND EXISTS (SELECT 1 FROM meeting m JOIN calendar_graph_grant g ON g.revision=p.revision
          WHERE m.id=p.meeting_id AND m.state='done' AND m.trashed_at IS NULL)
        """

    static func publish(_ db: Database, _ place: Place, start: Date, people: [String], generation: String) throws {
        let series = try ensureSeries(db, place, generation: generation)
        let known = try Row.fetchOne(
            db, sql: "SELECT id,revision FROM graph_membership WHERE \(memberKey)",
            arguments: [series.id, place.occurrence])
        guard known != nil || !people.isEmpty else { return }
        let member = try ensureOccurrence(db, place, of: series, start: start, generation: generation)
        if let known, known["revision"] as String != generation {
            try withdraw(db, from: member, keeping: Set(people))
        }
        for person in people {
            guard
                let owner = try String.fetchOne(
                    db,
                    sql: """
                        SELECT l.primary_member FROM entity e JOIN graph_lineage l ON l.id=e.lineage_id
                        WHERE e.node_key=?
                        """, arguments: [person])
            else { throw StoreError.conflict }
            try ensureEdge(
                db, from: person, to: series, type: .attended, basis: .invited, member: member,
                dependencies: [owner, series.member], place: place, start: start)
        }
    }

    static func publishRecording(_ db: Database, meeting: String, of place: Place, start: Date, generation: String)
        throws
    {
        let series = try ensureSeries(db, place, generation: generation)
        let member = try ensureOccurrence(db, place, of: series, start: start, generation: generation)
        try ensureEdge(
            db, from: "meeting:\(meeting)", to: series, type: .occurrenceOf, basis: nil, member: member,
            dependencies: [series.member], place: place, start: start)
    }

    private static let memberKey = "kind='calendar' AND scope='calendar' AND source_id=?1 AND occurrence=?2"

    /// The Event of this series, renewed once per refresh with its newest title and its first occurrence.
    private static func ensureSeries(_ db: Database, _ place: Place, generation: String) throws -> Series {
        let row = try Row.fetchOne(
            db,
            sql: """
                SELECT s.id,e.id AS entity,e.node_key,l.primary_member,m.revision FROM graph_event_series s
                JOIN entity e ON e.id=s.entity_id JOIN graph_lineage l ON l.id=e.lineage_id
                JOIN graph_membership m ON m.id=l.primary_member
                WHERE s.source_id=? AND s.calendar_id=? AND s.item_id=?
                """, arguments: [place.source, place.calendar, place.item])
        if let row, row["revision"] as String == generation {
            return Series(id: row["id"], node: row["node_key"], member: row["primary_member"])
        }
        let key = "generation=? AND source_id=? AND calendar_id=? AND item_id=?"
        let arguments: StatementArguments = [generation, place.source, place.calendar, place.item]
        guard
            let title = try String.fetchOne(
                db,
                sql: "SELECT title FROM calendar_graph_occurrence WHERE \(key) ORDER BY start_at DESC,id DESC LIMIT 1",
                arguments: arguments),
            let first = try Double.fetchOne(
                db, sql: "SELECT min(start_at) FROM calendar_graph_occurrence WHERE \(key)", arguments: arguments)
        else { throw StoreError.conflict }
        let stamp = StoreTime.retrievalStamp(from: Date(timeIntervalSinceReferenceDate: first))
        if let row {
            let member: String = row["primary_member"]
            try db.execute(
                sql: "UPDATE graph_membership SET revision=?,observed_at=? WHERE id=?",
                arguments: [generation, stamp, member])
            try db.execute(
                sql: "UPDATE entity SET display_name=? WHERE id=?", arguments: [title, row["entity"] as String])
            return Series(id: row["id"], node: row["node_key"], member: member)
        }
        let id = LocalStore.newID()
        let entity = LocalStore.newID()
        let node = "entity:\(entity)"
        let member = LocalStore.newID()
        let lineage = LocalStore.newID()
        try insertMember(db, id: member, series: id, occurrence: seriesOccurrence, generation: generation, stamp: stamp)
        try db.execute(sql: "INSERT INTO graph_lineage VALUES (?,?,0)", arguments: [lineage, member])
        try db.execute(
            sql: "INSERT INTO graph_node(key,kind,created_at) VALUES (?,'event',?)", arguments: [node, stamp])
        try db.execute(
            sql: "INSERT INTO entity VALUES (?,?,'event',?,?)", arguments: [entity, node, title, lineage])
        try db.execute(
            sql: "INSERT INTO graph_event_series VALUES (?,?,?,?,?)",
            arguments: [id, place.source, place.calendar, place.item, entity])
        return Series(id: id, node: node, member: member)
    }

    private static func insertMember(
        _ db: Database, id: String, series: String, occurrence: String, generation: String, stamp: String
    ) throws {
        try db.execute(
            sql: """
                INSERT INTO graph_membership(id,kind,source_id,revision,scope,occurrence,observed_at,taint)
                VALUES (?,'calendar',?,?,'calendar',?,?,'mixed')
                """, arguments: [id, series, generation, occurrence, stamp])
    }

    /// The occurrence keeps its row through a refresh and a move, so what was drawn from it stays where it is.
    private static func ensureOccurrence(
        _ db: Database, _ place: Place, of series: Series, start: Date, generation: String
    ) throws -> String {
        let stamp = StoreTime.retrievalStamp(from: start)
        guard
            let row = try Row.fetchOne(
                db, sql: "SELECT id,revision,observed_at FROM graph_membership WHERE \(memberKey)",
                arguments: [series.id, place.occurrence])
        else {
            let member = LocalStore.newID()
            try insertMember(
                db, id: member, series: series.id, occurrence: place.occurrence, generation: generation, stamp: stamp)
            return member
        }
        let member: String = row["id"]
        let moved = row["observed_at"] as String != stamp
        if moved || row["revision"] as String != generation {
            let proofs =
                try moved
                ? String.fetchAll(
                    db,
                    sql: """
                        SELECT g.evidence_id FROM graph_edge_lineage g JOIN graph_lineage l ON l.id=g.lineage_id
                        WHERE l.primary_member=?
                        """, arguments: [member]) : []
            // The day it leaves is counted again with it. The day it moves to can wait for the background pass.
            let left = try GraphActivity.buckets(db, evidence: GraphLifecycle.json(proofs))
            try db.execute(
                sql: "UPDATE graph_membership SET revision=?,observed_at=? WHERE id=?",
                arguments: [generation, stamp, member])
            try db.execute(
                sql: """
                    UPDATE edge_evidence SET observed_at=?1 WHERE observed_at<>?1 AND id IN (
                      SELECT g.evidence_id FROM graph_edge_lineage g JOIN graph_lineage l ON l.id=g.lineage_id
                      WHERE l.primary_member=?2)
                    """, arguments: [stamp, member])
            try GraphActivity.settle(db, left)
            try GraphActivity.mark(db, Set(left.map(\.node)))
        }
        return member
    }

    private static func ensureEdge(
        _ db: Database, from source: String, to series: Series, type: GraphNeighbor.Predicate,
        basis: GraphAttendanceBasis?, member: String, dependencies: [String], place: Place, start: Date
    ) throws {
        let stamp = StoreTime.retrievalStamp(from: start)
        let edge: String
        if let known = try String.fetchOne(
            db,
            sql: """
                SELECT id FROM edge WHERE src_key=? AND dst_key=? AND type=? AND scope_key='calendar'
                  AND expired_at IS NULL
                """, arguments: [source, series.node, type.rawValue])
        {
            edge = known
            guard
                try Int.fetchOne(
                    db,
                    sql: """
                        SELECT 1 FROM edge_evidence ev JOIN graph_edge_lineage g ON g.evidence_id=ev.id
                        JOIN graph_lineage l ON l.id=g.lineage_id WHERE ev.edge_id=? AND l.primary_member=?
                        """, arguments: [edge, member]) == nil
            else { return }
        } else {
            edge = LocalStore.newID()
            try db.execute(
                sql: """
                    INSERT INTO edge(id,src_key,dst_key,type,layer,recorded_at,status,author,scope_key,basis)
                    VALUES (?,?,?,?,'A',?,'accepted','system','calendar',?)
                    """, arguments: [edge, source, series.node, type.rawValue, stamp, basis?.rawValue])
        }
        let lineage = LocalStore.newID()
        let evidence = LocalStore.newID()
        try db.execute(sql: "INSERT INTO graph_lineage VALUES (?,?,0)", arguments: [lineage, member])
        for dependency in dependencies {
            try db.execute(sql: "INSERT INTO graph_dependency VALUES (?,?)", arguments: [lineage, dependency])
        }
        try db.execute(
            sql: """
                INSERT INTO edge_evidence(id,edge_id,episode_kind,episode_id,chunk_id,observed_at,taint)
                VALUES (?,?,'calendar',?,?,?,'mixed')
                """, arguments: [evidence, edge, series.id, place.occurrence, stamp])
        try db.execute(sql: "INSERT INTO graph_edge_lineage VALUES (?,?)", arguments: [evidence, lineage])
        try GraphActivity.mark(db, [source, series.node])
    }

    /// A refresh that no longer lists someone on this occurrence takes that proof away, and only that one.
    private static func withdraw(_ db: Database, from member: String, keeping people: Set<String>) throws {
        let rows = try Row.fetchAll(
            db,
            sql: """
                SELECT ev.id,e.src_key FROM edge_evidence ev JOIN edge e ON e.id=ev.edge_id
                JOIN graph_edge_lineage g ON g.evidence_id=ev.id JOIN graph_lineage l ON l.id=g.lineage_id
                WHERE l.primary_member=? AND e.type='ATTENDED'
                """, arguments: [member])
        try GraphLifecycle.removeProofs(
            db, ids: rows.filter { !people.contains($0["src_key"]) }.map { $0["id"] })
    }
}

// MARK: Reading

extension GraphAttendance {
    struct Resolved {
        let time: GraphEvidenceTime
        let start: Date
        let original: Date?
        /// Nil for the series itself.
        let row: Int64?
    }

    /// The live calendar row behind a membership, while its refresh is the active one.
    static func resolve(_ db: Database, member: Row) throws -> Resolved? {
        let occurrence: String = member["occurrence"]
        let generation: String = member["revision"]
        guard try isActive(db, generation: generation) else { return nil }
        let joined = """
            FROM graph_event_series s JOIN calendar_graph_occurrence o ON o.generation=?1 AND o.source_id=s.source_id
              AND o.calendar_id=s.calendar_id AND o.item_id=s.item_id WHERE s.id=?2
            """
        if occurrence == seriesOccurrence {
            guard
                let first = try Double.fetchOne(
                    db.cachedStatement(sql: "SELECT min(o.start_at) \(joined)"),
                    arguments: [generation, member["source_id"] as String])
            else { return nil }
            let start = Date(timeIntervalSinceReferenceDate: first)
            return Resolved(time: .point(start), start: start, original: nil, row: nil)
        }
        let original = Double(occurrence)
        guard occurrence == "single" || original != nil,
            let row = try Row.fetchOne(
                db.cachedStatement(
                    sql:
                        "SELECT o.id,o.start_at,o.end_at \(joined) AND (o.original IS NULL)=?3 AND ifnull(o.original,0)=?4"
                ), arguments: [generation, member["source_id"] as String, original == nil, original ?? 0])
        else { return nil }
        let start = Date(timeIntervalSinceReferenceDate: row["start_at"])
        let end = Date(timeIntervalSinceReferenceDate: row["end_at"])
        return Resolved(
            time: start == end ? .point(start) : .interval(start: start, end: end), start: start,
            original: original.map { Date(timeIntervalSinceReferenceDate: $0) }, row: row["id"])
    }

    /// Whether the occurrence still says so: a name on it means this person, or this meeting is its one recording.
    static func supports(
        _ db: Database, occurrence row: Int64, type: String, source: String, scope: GraphEvidenceScope,
        time: GraphTimeFilter, names: GraphMentionValidation.ReadNames
    ) throws -> Bool {
        switch type {
        case GraphNeighbor.Predicate.attended.rawValue:
            return try String.fetchAll(
                db.cachedStatement(
                    sql: "SELECT name FROM calendar_graph_invitee WHERE occurrence_id=? ORDER BY position"),
                arguments: [row]
            ).contains { try names.matches(db, name: $0, source: "", destination: source, time: time) }
        case GraphNeighbor.Predicate.occurrenceOf.rawValue where source.hasPrefix("meeting:"):
            let meeting = String(source.dropFirst("meeting:".count))
            guard scope.meetings.contains(meeting) else { return false }
            return try Int.fetchOne(
                db.cachedStatement(
                    sql: """
                        SELECT 1 FROM meeting_calendar_proof p JOIN calendar_graph_occurrence o ON o.id=?1
                          AND o.source_id=p.source_id AND o.calendar_id=p.calendar_id AND o.item_id=p.item_id
                          AND o.original IS p.original
                        WHERE p.meeting_id=?2 AND \(onlyRecording)
                        """), arguments: [row, meeting]) == 1
        default:
            return false
        }
    }
}
