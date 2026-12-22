import Foundation
import GRDB
import HaloCore

/// One exact span of a current note or of a final transcript block, with what graph evidence keeps about it.
struct GraphSourceSpan {
    let source: GraphEvidenceLocation.Source
    let stamp: String
    let taint: TaintLabel
    let text: String

    var hash: String { GraphMentionRoster.quoteHash(text) }

    /// Nil when the source moved on, is in Trash or is not finished.
    static func current(_ db: Database, _ source: GraphEvidenceLocation.Source) throws -> Self? {
        guard let range = source.range, let body = try GraphInboxJournal.text(db, of: source),
            let indices = Range(NSRange(range), in: body)
        else { return nil }
        let stamp: String
        let taint: TaintLabel
        switch source {
        case .owner, .calendar: return nil
        case .note(let id, let version, _):
            guard let row = try RetrievalNoteProjection.source(db, noteID: id, versionID: version),
                row["current_version_id"] as String? == version
            else { return nil }
            stamp = row["created_at"]
            taint = try TaintRuns.maximum(
                in: range, count: body.utf16.count, runs: TaintRuns.load(db, versionID: version))
        case .meeting(let id, _, let block, _):
            guard let row = try GraphMeetingMentionSnapshot.block(db, id: id, afterBlock: block, resume: true),
                let label = TaintLabel(rawValue: row["taint"]),
                let started = (row["started_at"] as String?).flatMap(StoreTime.date(from:))
            else { return nil }
            stamp = StoreTime.retrievalStamp(
                from: started.addingTimeInterval(Double(row["start_ms"] as Int) / 1_000))
            taint = label
        }
        return Self(source: source, stamp: stamp, taint: taint, text: String(body[indices]))
    }

    func insertLineage(_ db: Database, dependencies: [String]) throws -> String {
        let member = try source.insertMember(db, stamp: stamp, taint: taint)
        let lineage = LocalStore.newID()
        try db.execute(sql: "INSERT INTO graph_lineage VALUES (?,?,0)", arguments: [lineage, member])
        for dependency in dependencies {
            try db.execute(sql: "INSERT INTO graph_dependency VALUES (?,?)", arguments: [lineage, dependency])
        }
        return lineage
    }

    func insertEvidence(_ db: Database, edge: String, lineage: String) throws {
        let kind: String
        let episode: String
        let chunk: String
        switch source {
        case .owner, .calendar: throw StoreError.invalidText
        case .note(let id, let version, _): (kind, episode, chunk) = ("note", id, version)
        case .meeting(let id, _, let block, _): (kind, episode, chunk) = ("meeting", id, block)
        }
        guard let range = source.range else { throw StoreError.invalidText }
        let evidence = LocalStore.newID()
        try db.execute(
            sql: """
                INSERT INTO edge_evidence(id,edge_id,episode_kind,episode_id,chunk_id,span_start,span_end,
                    observed_at,quote_hash,taint) VALUES (?,?,?,?,?,?,?,?,?,?)
                """,
            arguments: [
                evidence, edge, kind, episode, chunk, range.lowerBound, range.upperBound, stamp, hash, taint.rawValue,
            ])
        try db.execute(sql: "INSERT INTO graph_edge_lineage VALUES (?,?)", arguments: [evidence, lineage])
    }
}

extension GraphEvidenceLocation.Source {
    /// The membership row of one note or meeting occurrence.
    func insertMember(_ db: Database, stamp: String, taint: TaintLabel) throws -> String {
        let member = LocalStore.newID()
        switch self {
        case .note(let note, let version, let range):
            try db.execute(
                sql: """
                    INSERT INTO graph_membership(id,kind,source_id,revision,start_utf16,end_utf16,observed_at,taint)
                    VALUES (?,'note',?,?,?,?,?,?)
                    """, arguments: [member, note, version, range.lowerBound, range.upperBound, stamp, taint.rawValue])
        case .meeting(let meeting, let revision, let block, let range):
            try db.execute(
                sql: """
                    INSERT INTO graph_membership(id,kind,source_id,revision,block_id,start_utf16,end_utf16,
                        observed_at,taint) VALUES (?,'meeting',?,?,?,?,?,?,?)
                    """,
                arguments: [
                    member, meeting, String(revision), block, range.lowerBound, range.upperBound, stamp, taint.rawValue,
                ])
        case .owner, .calendar: throw StoreError.invalidText
        }
        return member
    }
}
