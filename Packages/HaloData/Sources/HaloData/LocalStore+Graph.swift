import CryptoKit
import Foundation
import GRDB
import HaloCore

public struct GraphEvidenceScope: Equatable, Sendable {
    public enum Sources: Equatable, Sendable {
        case all
        case only(Set<String>)

        fileprivate func contains(_ id: String) -> Bool {
            switch self {
            case .all: true
            case .only(let ids): ids.contains(id)
            }
        }
    }

    public let notes: Sources
    public let meetings: Sources
    public let relationScopes: Set<String>

    public init(notes: Sources, meetings: Sources, relationScopes: Set<String> = []) {
        self.notes = notes
        self.meetings = meetings
        self.relationScopes = relationScopes
    }
}

public struct GraphEvidenceLocation: Equatable, Sendable {
    public enum Source: Equatable, Sendable {
        case note(id: String, version: String, range: Range<Int>)
        case meeting(id: String, revision: Int, block: String, range: Range<Int>)
    }

    public let source: Source
    public let time: GraphEvidenceTime
    public let taint: TaintLabel
}

extension LocalStore {
    /// Open an accepted citation from its current lineage. The returned anchor refers to the exact
    /// retained note or final transcript block. The read does not expose copied text or addresses.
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

private enum GraphEvidenceReader {
    private struct Resolved {
        let source: GraphEvidenceLocation.Source
        let time: GraphEvidenceTime
        let start: Date
        let taint: TaintLabel
        let quoteHash: String
    }

    static func location(_ db: Database, id: String, scope: GraphEvidenceScope, time: GraphTimeFilter) throws
        -> GraphEvidenceLocation?
    {
        guard try db.tableExists("graph_edge_lineage"),
            let evidence = try Row.fetchOne(
                db,
                sql: """
                    SELECT ev.span_start, ev.span_end, ev.taint, ev.quote_hash, e.scope_key,
                           link.lineage_id, lineage.primary_member
                    FROM edge_evidence ev JOIN edge e ON e.id=ev.edge_id
                    JOIN graph_edge_lineage link ON link.evidence_id=ev.id
                    JOIN graph_lineage lineage ON lineage.id=link.lineage_id
                    WHERE ev.id=? AND e.layer IN ('A','B','C','E') AND e.status='accepted'
                    """, arguments: [id]),
            let range = span(evidence, start: "span_start", end: "span_end"),
            let recorded = TaintLabel(rawValue: evidence["taint"]),
            let expectedHash: String = evidence["quote_hash"],
            (evidence["scope_key"] as String?).map(scope.relationScopes.contains) != false
        else { return nil }

        let lineage: String = evidence["lineage_id"]
        let primary: String = evidence["primary_member"]
        let members = try Row.fetchAll(
            db,
            sql: """
                WITH members(id) AS (
                    SELECT ? UNION SELECT member_id FROM graph_dependency WHERE lineage_id=?
                ) SELECT m.* FROM members JOIN graph_membership m ON m.id=members.id LIMIT 33
                """, arguments: [primary, lineage])
        guard members.count <= 32 else { return nil }

        var taint = recorded
        var anchor: Resolved?
        for member in members {
            try Task.checkCancellation()
            guard let location = try resolve(db, member: member, scope: scope) else { return nil }
            if case .asOf(let snapshot) = time, location.start > snapshot { return nil }
            taint = TaintRuns.maximum(taint, location.taint)
            if member["id"] as String == primary {
                guard span(member, start: "start_utf16", end: "end_utf16") == range,
                    expectedHash == location.quoteHash, time.includes(location.time)
                else { return nil }
                anchor = location
            }
        }
        guard let anchor else { return nil }
        return GraphEvidenceLocation(source: anchor.source, time: anchor.time, taint: taint)
    }

    private static func resolve(_ db: Database, member: Row, scope: GraphEvidenceScope) throws -> Resolved? {
        let id: String = member["source_id"]
        let revision: String = member["revision"]
        guard let recorded = TaintLabel(rawValue: member["taint"]),
            let range = span(member, start: "start_utf16", end: "end_utf16")
        else { return nil }
        switch member["kind"] as String {
        case "note" where scope.notes.contains(id):
            return try note(db, id: id, version: revision, range: range, recorded: recorded)
        case "meeting" where scope.meetings.contains(id):
            guard let generation = Int(revision), let block: String = member["block_id"] else { return nil }
            return try meeting(db, id: id, revision: generation, block: block, range: range, recorded: recorded)
        default:
            // Calendar, Contacts and structured owner assertions need their respective live-source adapters.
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
            start: start, taint: TaintRuns.maximum(recorded, provenance), quoteHash: hash)
    }

    private static func meeting(
        _ db: Database, id: String, revision: Int, block: String, range: Range<Int>, recorded: TaintLabel
    ) throws -> Resolved? {
        guard
            let row = try Row.fetchOne(
                db,
                sql: """
                    SELECT m.started_at,s.start_ms,s.end_ms,s.text,s.taint
                    FROM transcript_segment s JOIN meeting m ON m.id=s.meeting_id
                    \(RetrievalMeetingProjection.originalBlockJoin)
                    WHERE m.id=? AND m.state='done' AND m.trashed_at IS NULL
                      AND m.retrieval_revision=? AND s.pass='final' AND b.id=?
                    """, arguments: [id, revision, block]),
            let stamp: String = row["started_at"], let meetingStart = StoreTime.date(from: stamp),
            let provenance = TaintLabel(rawValue: row["taint"]),
            let hash = quoteHash(row["text"], range: range)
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
            taint: TaintRuns.maximum(recorded, provenance), quoteHash: hash)
    }

    private static func span(_ row: Row, start: String, end: String) -> Range<Int>? {
        guard let start: Int = row[start], let end: Int = row[end], start >= 0, start < end else { return nil }
        return start..<end
    }

    private static func quoteHash(_ text: String, range: Range<Int>) -> String? {
        guard range.upperBound <= text.utf16.count, let indices = Range(NSRange(range), in: text) else { return nil }
        return SHA256.hash(data: Data(text[indices].utf8)).map { String(format: "%02x", $0) }.joined()
    }
}
