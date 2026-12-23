import CryptoKit
import Foundation
import GRDB
import HaloCore

public struct GraphEvidenceLocation: Equatable, Sendable {
    public enum Source: Equatable, Sendable {
        public enum Kind: Equatable, Sendable { case note, meeting, owner, calendar }

        case note(id: String, version: String, range: Range<Int>)
        case meeting(id: String, revision: Int, block: String, range: Range<Int>)
        case owner(relationshipID: String, revision: String)
        /// One occurrence of a calendar event the owner let Halo read. `original` is nil when it does not repeat.
        case calendar(event: String, original: Date?)

        var kind: Kind {
            switch self {
            case .note: .note
            case .meeting: .meeting
            case .owner: .owner
            case .calendar: .calendar
            }
        }

        /// The graph node of the note or meeting that holds the text.
        public var nodeKey: String? {
            switch self {
            case .note(let id, _, _): NoteGraph.noteKey(id)
            case .meeting(let id, _, _, _): "meeting:\(id)"
            case .owner, .calendar: nil
            }
        }

        var range: Range<Int>? {
            switch self {
            case .note(_, _, let range), .meeting(_, _, _, let range): range
            case .owner, .calendar: nil
            }
        }
    }

    public let source: Source
    public let time: GraphEvidenceTime
    /// The source anchor's instant. A relationship may state a different validity interval.
    public let observedAt: Date
    public let taint: TaintLabel
}

/// The exact source text for an explicitly opened graph citation.
public struct GraphCitedSource: Equatable, Sendable {
    public let location: GraphEvidenceLocation
    public let title: String?
    public let date: Date
    public let text: String

    /// UTF-16 offsets into text.
    public let range: Range<Int>
}

extension LocalStore {
    public func observeGraphCitedSource(id: String, scope: GraphEvidenceScope, time: GraphTimeFilter) throws
        -> AsyncThrowingStream<GraphCitedSource?, Error>
    {
        try observeLibrary { db in try GraphEvidenceReader.citedSource(db, id: id, scope: scope, time: time) }
    }

    /// Read a citation against the exact generation that supplied its live source scope.
    public func graphCitedSource(
        id: String, scope: GraphEvidenceScope, time: GraphTimeFilter, generation: VaultExportGeneration
    ) async throws -> GraphCitedSource? {
        guard try await vaultExportGeneration() == generation else { throw StoreError.conflict }
        let result = try await read { db in
            try GraphEvidenceReader.citedSource(db, id: id, scope: scope, time: time)
        }
        guard try await vaultExportGeneration() == generation else { throw StoreError.conflict }
        try Task.checkCancellation()
        return result
    }

    /// Resolve an exact note version, final transcript block or structured owner assertion.
    /// Only text-backed evidence may be opened as a cited source.
    public func graphEvidence(id: String, scope: GraphEvidenceScope, time: GraphTimeFilter) async throws
        -> GraphEvidenceLocation?
    {
        try Task.checkCancellation()
        let generation = try await vaultExportGeneration()
        let location = try await read { db in
            try GraphEvidenceReader.location(db, id: id, scope: scope, time: time)
        }
        try Task.checkCancellation()
        guard let location, try await vaultExportGeneration() == generation else { return nil }
        try Task.checkCancellation()
        return location
    }
}

/// A graph read runs these statements once per proof, so each is compiled once per connection. `+?` keeps SQLite from
/// compiling it again for every new value: a bare `?` is compared with the conditions of the partial indexes.
enum GraphEvidenceReader {
    private struct Resolved {
        let source: GraphEvidenceLocation.Source
        let time: GraphEvidenceTime
        let start: Date
        let taint: TaintLabel
        let quoteHash: String
        let text: String
        /// The live calendar row, for one occurrence only.
        var occurrence: Int64?
    }

    static func location(
        _ db: Database, id: String, scope: GraphEvidenceScope, time: GraphTimeFilter,
        mentionNames: GraphMentionValidation.ReadNames = .init()
    ) throws -> GraphEvidenceLocation? {
        try resolveEvidence(db, id: id, scope: scope, time: time, mentionNames: mentionNames)?.location
    }

    static func citedSource(_ db: Database, id: String, scope: GraphEvidenceScope, time: GraphTimeFilter) throws
        -> GraphCitedSource?
    {
        guard let (location, anchor) = try resolveEvidence(db, id: id, scope: scope, time: time, mentionNames: .init()),
            let anchor, let range = location.source.range
        else { return nil }
        let title: String?
        switch location.source {
        case .owner, .calendar: return nil
        case .note(let noteID, _, _):
            let current = try String.fetchOne(db, sql: "SELECT title FROM note WHERE id=?", arguments: [noteID])
            title = try titleAt(db, current: current, noteID: noteID, at: anchor.start)
        case .meeting(let meetingID, _, _, _):
            title = try String.fetchOne(db, sql: "SELECT title FROM meeting WHERE id=?", arguments: [meetingID])
        }
        let label = title?.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let safeTitle = label.flatMap { title in
            title.isEmpty || title.precomposedStringWithCompatibilityMapping.contains("@")
                || title.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
                ? nil : String(title.prefix(160))
        }
        return GraphCitedSource(
            location: location, title: safeTitle, date: anchor.start, text: anchor.text, range: range)
    }

    private static func resolveEvidence(
        _ db: Database, id: String, scope: GraphEvidenceScope, time: GraphTimeFilter,
        mentionNames: GraphMentionValidation.ReadNames
    ) throws -> (location: GraphEvidenceLocation, anchor: Resolved?)? {
        let hasLineage = try db.tableExists("graph_edge_lineage")
        let evidence =
            try hasLineage
            ? Row.fetchOne(
                db.cachedStatement(
                    sql: """
                        SELECT ev.span_start, ev.span_end, ev.taint, ev.quote_hash, e.layer, e.status, e.scope_key,
                               ev.episode_kind, e.id AS edge_id,e.src_key,e.dst_key,e.type,
                               e.valid_from,e.valid_to,e.recorded_at,link.lineage_id,lineage.primary_member,
                               CASE WHEN e.layer='B' AND e.type='MENTIONS' AND e.author='system'
                                   AND ev.episode_kind IN ('note','meeting') THEN EXISTS (
                                   SELECT 1 FROM mention t JOIN entity p ON p.id=t.entity_id
                                   JOIN graph_lineage owning ON owning.id=p.lineage_id
                                   JOIN graph_dependency d ON d.lineage_id=lineage.id AND d.member_id=owning.primary_member
                                   JOIN graph_membership m ON m.id=d.member_id
                                   WHERE t.lineage_id=lineage.id AND t.member_id=lineage.primary_member AND t.resolved=1
                                     AND p.node_key=e.dst_key AND m.kind='owner' AND m.scope='owner'
                               ) END AS mention_target_valid
                        FROM edge_evidence ev JOIN edge e ON e.id=ev.edge_id
                        JOIN graph_edge_lineage link ON link.evidence_id=ev.id
                        JOIN graph_lineage lineage ON lineage.id=link.lineage_id
                        WHERE ev.id=+?
                        """), arguments: [id])
            : nil
        guard let evidence else { return try authoredLocation(db, id: id, scope: scope, time: time) }
        if evidence["episode_kind"] as String == "owner_assertion" {
            // The journal validates the unique evidence row, original edit, both dependencies,
            // current visibility and the latest relationship revision in this same read.
            guard scope.ownerIdentities, scope.relationScopes.contains("owner"),
                let (assertion, taint, _) = try GraphRelationshipJournal.assertion(db, id: evidence["edge_id"]),
                let recorded = graphDate(evidence["recorded_at"])
            else { return nil }
            let validity = GraphEvidenceTime.interval(start: assertion.start.instant, end: assertion.end?.instant)
            guard time.includes(validity) else { return nil }
            if case .asOf(let instant) = time {
                guard try GraphIdentityJournal.visibleOwner(db, nodeKey: assertion.personID, asOf: instant) != nil,
                    try GraphIdentityJournal.visibleOwner(db, nodeKey: assertion.companyID, asOf: instant) != nil
                else { return nil }
            }
            return (
                GraphEvidenceLocation(
                    source: .owner(relationshipID: assertion.id, revision: assertion.revision),
                    time: validity, observedAt: recorded, taint: taint),
                nil
            )
        }
        if evidence["episode_kind"] as String == GraphAttendance.scope {
            return try calendarLocation(db, evidence: evidence, scope: scope, time: time, mentionNames: mentionNames)
        }
        let status: String = evidence["status"]
        let from: String? = evidence["valid_from"]
        let to: String? = evidence["valid_to"]
        guard ["A", "B", "C", "E"].contains(evidence["layer"] as String),
            status == "accepted" || (["ended", "superseded"].contains(status) && to != nil),
            let range = span(evidence, start: "span_start", end: "span_end"),
            let recorded = TaintLabel(rawValue: evidence["taint"]),
            let expectedHash: String = evidence["quote_hash"],
            (evidence["scope_key"] as String?).map(scope.relationScopes.contains) != false
        else { return nil }
        let stated: GraphEvidenceTime?
        if from != nil || to != nil {
            guard let start = graphDate(from ?? evidence["recorded_at"]),
                to == nil || to.flatMap(graphDate) != nil
            else { return nil }
            stated = .interval(start: start, end: to.flatMap(graphDate))
            guard stated.map(time.includes) == true else { return nil }
        } else {
            stated = nil
        }
        guard
            let (anchor, taint) = try resolveLineage(
                db, id: evidence["lineage_id"], primary: evidence["primary_member"], scope: scope,
                time: stated == nil ? time : .during(nil)),
            range == anchor.source.range, expectedHash == anchor.quoteHash,
            stated != nil || time.includes(anchor.time)
        else { return nil }
        if let targetValid: Bool = evidence["mention_target_valid"] {
            guard targetValid, let destination: String = evidence["dst_key"],
                let indices = Range(NSRange(range), in: anchor.text),
                let source = anchor.source.nodeKey,
                try mentionNames.matches(
                    db, name: String(anchor.text[indices]), source: source, destination: destination, time: time)
            else { return nil }
        }
        return (
            GraphEvidenceLocation(
                source: anchor.source, time: stated ?? anchor.time, observedAt: anchor.start,
                taint: TaintRuns.maximum(recorded, taint)),
            anchor
        )
    }

    /// An invitation covers its own occurrence and nothing between two of them.
    private static func calendarLocation(
        _ db: Database, evidence: Row, scope: GraphEvidenceScope, time: GraphTimeFilter,
        mentionNames: GraphMentionValidation.ReadNames
    ) throws -> (location: GraphEvidenceLocation, anchor: Resolved?)? {
        guard evidence["status"] as String == "accepted", evidence["scope_key"] as String? == GraphAttendance.scope,
            scope.relationScopes.contains(GraphAttendance.scope),
            let (anchor, taint) = try resolveLineage(
                db, id: evidence["lineage_id"], primary: evidence["primary_member"], scope: scope, time: time),
            let occurrence = anchor.occurrence, time.includes(anchor.time),
            try GraphAttendance.supports(
                db, occurrence: occurrence, type: evidence["type"], source: evidence["src_key"], scope: scope,
                time: time, names: mentionNames)
        else { return nil }
        return (
            GraphEvidenceLocation(source: anchor.source, time: anchor.time, observedAt: anchor.start, taint: taint), nil
        )
    }

    static func entityTaint(_ db: Database, lineage: String, scope: GraphEvidenceScope, time: GraphTimeFilter)
        throws -> TaintLabel?
    {
        guard
            let primary = try String.fetchOne(
                db, sql: "SELECT primary_member FROM graph_lineage WHERE id=?", arguments: [lineage])
        else { return nil }
        return try resolveLineage(db, id: lineage, primary: primary, scope: scope, time: time)?.1
    }

    private static func resolveLineage(
        _ db: Database, id: String, primary: String, scope: GraphEvidenceScope, time: GraphTimeFilter
    ) throws -> (Resolved, TaintLabel)? {
        let members = try Row.fetchAll(
            db.cachedStatement(
                sql: """
                    WITH members(id) AS (
                        SELECT ? UNION SELECT member_id FROM graph_dependency WHERE lineage_id=?
                    ) SELECT m.* FROM members JOIN graph_membership m ON m.id=members.id LIMIT 33
                    """), arguments: [primary, id])
        guard members.count <= 32 else { return nil }

        var taint = TaintLabel.firstParty
        var anchor: Resolved?
        for member in members {
            try Task.checkCancellation()
            if member["kind"] as String == "owner", member["id"] as String != primary {
                let instant: Date? = if case .asOf(let date) = time { date } else { nil }
                guard scope.ownerIdentities, member["scope"] as String? == "owner",
                    member["taint"] as String == "first-party",
                    let key = try String.fetchOne(
                        db.cachedStatement(
                            sql: """
                                SELECT e.node_key FROM entity e JOIN graph_lineage l ON e.lineage_id=l.id
                                WHERE e.id=? AND l.primary_member=?
                                """), arguments: [member["source_id"] as String, member["id"] as String]),
                    try GraphIdentityJournal.visibleOwner(db, nodeKey: key, asOf: instant) != nil
                else { return nil }
                continue
            }
            guard let location = try resolve(db, member: member, scope: scope) else { return nil }
            if case .asOf(let snapshot) = time, location.start > snapshot { return nil }
            taint = TaintRuns.maximum(taint, location.taint)
            if member["id"] as String == primary { anchor = location }
        }
        return anchor.map { ($0, taint) }
    }

    /// Notes writes exact occurrences before v23 existed. Only its authored links use these version-only receipts.
    private static func authoredLocation(_ db: Database, id: String, scope: GraphEvidenceScope, time: GraphTimeFilter)
        throws -> (location: GraphEvidenceLocation, anchor: Resolved?)?
    {
        guard
            let row = try Row.fetchOne(
                db.cachedStatement(
                    sql: """
                        SELECT edge.dst_key,edge.dst_text_key,edge.scope_key,
                               ev.episode_id,ev.span_start,ev.span_end,ev.taint,v.note_id
                        FROM edge_evidence ev JOIN edge ON edge.id=ev.edge_id JOIN note_version v ON v.id=ev.episode_id
                        WHERE ev.id=+? AND ev.episode_kind='note_version' AND \(NoteGraph.authoredLink)
                            AND edge.status='accepted' AND edge.src_key='note:' || v.note_id
                        """), arguments: [id]),
            let range = span(row, start: "span_start", end: "span_end"),
            let taint = TaintLabel(rawValue: row["taint"]),
            (row["scope_key"] as String?).map(scope.relationScopes.contains) != false,
            scope.notes.contains(row["note_id"]),
            let anchor = try note(db, id: row["note_id"], version: row["episode_id"], range: range, recorded: taint),
            time.includes(anchor.time)
        else { return nil }
        let destination: String? = row["dst_key"]
        let decision = try VaultImportProvenance.decisions(db, versionID: row["episode_id"])[NSRange(range)]
        if let decision {
            let target =
                decision.targetNoteID.map(NoteGraph.noteKey)
                ?? decision.targetAttachmentID.map(NoteGraph.attachmentKey)
            guard let target, destination == target else { return nil }
        }
        if let destination, destination.hasPrefix("note:") {
            let noteID = String(destination.dropFirst("note:".count))
            guard scope.notes.contains(noteID),
                let target = try Row.fetchOne(
                    db.cachedStatement(
                        sql: "SELECT title,created_at FROM note WHERE id=? AND trashed_at IS NULL AND is_template=0"),
                    arguments: [noteID]),
                let created = graphDate(target["created_at"])
            else { return nil }
            if case .asOf(let instant) = time, created > instant { return nil }
            if time != .during(nil), decision == nil {
                // A recently adopted ghost cannot prove where an earlier authored occurrence pointed.
                // An exact title at the source revision can. Unproven historical aliases stay hidden.
                guard created <= anchor.start,
                    let title = try titleAt(db, current: target["title"], noteID: noteID, at: anchor.start),
                    TitleKey.make(title) == (row["dst_text_key"] as String?)
                else { return nil }
            }
        }
        return (
            GraphEvidenceLocation(
                source: anchor.source, time: anchor.time, observedAt: anchor.start, taint: anchor.taint),
            anchor
        )
    }

    private static func titleAt(_ db: Database, current: String?, noteID: String, at instant: Date) throws -> String? {
        let later = try Row.fetchOne(
            db.cachedStatement(
                sql: """
                    SELECT f.before_value,c.undo_state FROM change_field f JOIN change_set c ON c.id=f.change_set_id
                    WHERE f.object_kind='note' AND f.object_id=+? AND f.field_name='title' AND c.created_at>+?
                    ORDER BY c.created_at,c.seq LIMIT 1
                    """), arguments: [noteID, StoreTime.string(from: instant)])
        guard let later else { return current }
        return (later["undo_state"] as String) == "tombstone" ? nil : later["before_value"]
    }

    private static func resolve(_ db: Database, member: Row, scope: GraphEvidenceScope) throws -> Resolved? {
        let id: String = member["source_id"]
        let revision: String = member["revision"]
        guard let recorded = TaintLabel(rawValue: member["taint"]) else { return nil }
        if member["kind"] as String == GraphAttendance.scope {
            guard scope.relationScopes.contains(GraphAttendance.scope),
                let found = try GraphAttendance.resolve(db, member: member)
            else { return nil }
            return Resolved(
                source: .calendar(event: id, original: found.original), time: found.time, start: found.start,
                taint: recorded, quoteHash: "", text: "", occurrence: found.row)
        }
        guard let range = span(member, start: "start_utf16", end: "end_utf16") else { return nil }
        switch member["kind"] as String {
        case "note" where scope.notes.contains(id):
            return try note(db, id: id, version: revision, range: range, recorded: recorded)
        case "meeting" where scope.meetings.contains(id):
            guard let generation = Int(revision), let block: String = member["block_id"] else { return nil }
            return try meeting(db, id: id, revision: generation, block: block, range: range, recorded: recorded)
        default:
            // Contacts hold names to add by hand, and an owner assertion is checked by its own journal.
            return nil
        }
    }

    private static func note(_ db: Database, id: String, version: String, range: Range<Int>, recorded: TaintLabel)
        throws -> Resolved?
    {
        guard let source = try RetrievalNoteProjection.source(db, noteID: id, versionID: version),
            let stamp: String = source["created_at"], let start = StoreTime.date(from: stamp)
        else { return nil }
        let end: Date?
        if source["current_version_id"] as String? == version {
            end = nil
        } else {
            guard let successor = try NoteHistory.directSuccessor(db, noteID: id, versionID: version, createdAt: stamp),
                let date = StoreTime.date(from: successor)
            else { return nil }
            end = date
        }
        let body = try SectionManifest.body(db, versionID: version)
        guard let hash = quoteHash(body, range: range) else { return nil }
        let runs = try TaintRuns.load(db, versionID: version)
        let provenance = try TaintRuns.maximum(in: range, count: body.utf16.count, runs: runs)
        return Resolved(
            source: .note(id: id, version: version, range: range), time: .interval(start: start, end: end),
            start: start, taint: TaintRuns.maximum(recorded, provenance), quoteHash: hash, text: body)
    }

    private static func meeting(
        _ db: Database, id: String, revision: Int, block: String, range: Range<Int>, recorded: TaintLabel
    ) throws -> Resolved? {
        guard
            let row = try Row.fetchOne(
                db.cachedStatement(
                    sql: """
                        SELECT m.started_at,s.start_ms,s.end_ms,s.text,s.taint
                        FROM transcript_segment s JOIN meeting m ON m.id=s.meeting_id
                        \(RetrievalMeetingProjection.originalBlockJoin)
                        WHERE m.id=? AND m.state='done' AND m.trashed_at IS NULL
                          AND m.retrieval_revision=? AND s.pass='final' AND b.id=?
                        """), arguments: [id, revision, block]),
            let stamp: String = row["started_at"], let meetingStart = StoreTime.date(from: stamp),
            let provenance = TaintLabel(rawValue: row["taint"]),
            let text: String = row["text"], let hash = quoteHash(text, range: range)
        else { return nil }
        let lower: Int = row["start_ms"]
        let upper: Int = row["end_ms"]
        guard lower >= 0, lower <= upper else { return nil }
        let start = meetingStart.addingTimeInterval(Double(lower) / 1_000)
        let time: GraphEvidenceTime =
            lower == upper
            ? .point(start)
            : .interval(start: start, end: meetingStart.addingTimeInterval(Double(upper) / 1_000))
        return Resolved(
            source: .meeting(id: id, revision: revision, block: block, range: range), time: time, start: start,
            taint: TaintRuns.maximum(recorded, provenance), quoteHash: hash, text: text)
    }

    private static func span(_ row: Row, start: String, end: String) -> Range<Int>? {
        guard let start: Int = row[start], let end: Int = row[end], start >= 0, start < end else { return nil }
        return start..<end
    }

    static func graphDate(_ stamp: String) -> Date? {
        StoreTime.retrievalDate(from: stamp) ?? StoreTime.date(from: stamp)
    }

    private static func quoteHash(_ text: String, range: Range<Int>) -> String? {
        guard range.upperBound <= text.utf16.count, let indices = Range(NSRange(range), in: text) else { return nil }
        return SHA256.hash(data: Data(text[indices].utf8)).map { String(format: "%02x", $0) }.joined()
    }
}
