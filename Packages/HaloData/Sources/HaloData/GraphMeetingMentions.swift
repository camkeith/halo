import Foundation
import GRDB
import HaloCore
import os

public struct GraphMeetingMentionSnapshot: Sendable {
    public let meetingID: String
    public let blockID: String
    public let revision: Int
    public let text: String
    /// The spellings to look for.
    public var names: [GraphMentionName] { roster.names }
    /// The people and companies those spellings belong to.
    public var people: [GraphOwnerIdentity] { roster.people }
    let roster: GraphMentionRoster
    fileprivate let generation: VaultExportGeneration
    fileprivate let redactionGeneration: Int
    fileprivate let startedAt: String
    fileprivate let start: Int
    fileprivate let end: Int
    fileprivate let stamp: String
    fileprivate let taint: TaintLabel

    static func block(_ db: Database, id: String, afterBlock: String, resume: Bool) throws -> Row? {
        try Row.fetchOne(
            db,
            sql: """
                SELECT m.started_at,m.retrieval_revision,m.redaction_generation,s.id,s.text,s.taint,s.start_ms,s.end_ms
                FROM transcript_segment s JOIN meeting m ON m.id=s.meeting_id
                \(RetrievalMeetingProjection.originalBlockJoin)
                WHERE m.id=? AND m.state='done' AND m.trashed_at IS NULL AND s.pass='final'
                  AND b.id IS NOT NULL AND s.id \(resume ? "=" : ">") ?
                ORDER BY s.id LIMIT 1
                """, arguments: [id, afterBlock])
    }
}

extension LocalStore {
    public func snapshotGraphMeetingMentions(
        id: String, afterBlock: String = "", offset: Int = 0, mayProceed: @escaping @Sendable () -> Bool = { true }
    ) async throws -> GraphMeetingMentionSnapshot? {
        try await graphMeetingSnapshot(
            id: id, afterBlock: afterBlock, offset: offset, includeTies: false, mayProceed: mayProceed)
    }

    func graphMeetingSnapshot(
        id: String, afterBlock: String, offset: Int, includeTies: Bool, mayProceed: @escaping @Sendable () -> Bool
    ) async throws -> GraphMeetingMentionSnapshot? {
        try Task.checkCancellation()
        guard mayProceed() else { throw CancellationError() }
        let generation = try await vaultExportGeneration()
        let snapshot = try await read { db -> GraphMeetingMentionSnapshot? in
            guard mayProceed() else { throw CancellationError() }
            guard
                let row = try GraphMeetingMentionSnapshot.block(
                    db, id: id, afterBlock: afterBlock, resume: offset > 0),
                let stamp: String = row["started_at"], let date = StoreTime.date(from: stamp)
            else { return nil }
            let start: Int = row["start_ms"]
            let end: Int = row["end_ms"]
            guard start >= 0, end >= start, let taint = TaintLabel(rawValue: row["taint"])
            else { throw StoreError.invalidJournal }
            let roster = try GraphMentionRoster.load(db, mayProceed: mayProceed)
            return GraphMeetingMentionSnapshot(
                meetingID: id, blockID: row["id"], revision: row["retrieval_revision"], text: row["text"],
                roster: includeTies ? roster : roster.withoutTies(), generation: generation,
                redactionGeneration: row["redaction_generation"], startedAt: stamp, start: start, end: end,
                stamp: StoreTime.retrievalStamp(from: date.addingTimeInterval(Double(start) / 1_000)), taint: taint)
        }
        try Task.checkCancellation()
        guard mayProceed() else { throw CancellationError() }
        guard try await vaultExportGeneration() == generation else { throw StoreError.conflict }
        return snapshot
    }

    public func publishGraphMeetingMentions(
        _ snapshot: GraphMeetingMentionSnapshot, matches: [GraphNoteMentionMatch],
        mayProceed: @escaping @Sendable () -> Bool = { true }
    ) async throws {
        guard matches.count <= 64 else { throw StoreError.invalidText }
        let cancelled = OSAllocatedUnfairLock(initialState: false)
        let check: @Sendable () throws -> Void = {
            guard !cancelled.withLock({ $0 }), mayProceed() else { throw CancellationError() }
        }
        try await withTaskCancellationHandler {
            try check()
            let texts = try snapshot.roster.texts(of: matches, in: snapshot.text, check: check)
            try await exclusive {
                let session = vaultExportSession
                try check()
                try await self.write { db in
                    try check()
                    guard try VaultExportGeneration(db, session: session) == snapshot.generation,
                        let row = try GraphMeetingMentionSnapshot.block(
                            db, id: snapshot.meetingID, afterBlock: snapshot.blockID, resume: true),
                        row["retrieval_revision"] as Int == snapshot.revision,
                        row["redaction_generation"] as Int == snapshot.redactionGeneration,
                        row["taint"] as String == snapshot.taint.rawValue,
                        row["started_at"] as String == snapshot.startedAt,
                        row["start_ms"] as Int == snapshot.start, row["end_ms"] as Int == snapshot.end,
                        (row["text"] as String).utf8.elementsEqual(snapshot.text.utf8)
                    else { throw StoreError.conflict }
                    let key = "meeting:\(snapshot.meetingID)"
                    let answers = try GraphNameAnswers.load(db, source: key)
                    for (match, text) in zip(matches, texts) {
                        try check()
                        switch snapshot.roster.resolve(text, answers: answers, source: key) {
                        case .none:
                            continue
                        case .tie(let group):
                            if group.count <= 20 {
                                try GraphInboxItem(
                                    source: .meeting(
                                        id: snapshot.meetingID, revision: snapshot.revision,
                                        block: snapshot.blockID, range: match.range),
                                    name: text, candidates: group, stamp: snapshot.stamp
                                ).enqueue(db, stamp: snapshot.stamp, taint: snapshot.taint)
                            }
                        case .owner(let id):
                            try snapshot.insert(
                                db, match: GraphNoteMentionMatch(personID: id, range: match.range),
                                hash: GraphMentionRoster.quoteHash(text))
                        }
                    }
                    if !matches.isEmpty {
                        try GraphCooccurrence.rebuild(
                            db,
                            source: .meeting(
                                id: snapshot.meetingID, revision: snapshot.revision, block: snapshot.blockID,
                                range: 0..<0), roster: snapshot.roster, answers: answers)
                    }
                    try check()
                }
            }
        } onCancel: {
            cancelled.withLock { $0 = true }
        }
    }
}

extension GraphMeetingMentionSnapshot {
    fileprivate func insert(
        _ db: Database, match: GraphNoteMentionMatch, hash: String
    ) throws {
        guard
            let owner = try Row.fetchOne(
                db,
                sql: """
                    SELECT e.id,l.primary_member FROM entity e JOIN graph_lineage l ON e.lineage_id=l.id
                    WHERE e.node_key=?
                    """, arguments: [match.personID])
        else { throw StoreError.conflict }
        let entity: String = owner["id"]
        let start = match.range.lowerBound
        let end = match.range.upperBound
        if let previous = try Row.fetchOne(
            db,
            sql: """
                SELECT m.id,m.revision FROM graph_membership m
                JOIN mention t ON t.member_id=m.id
                JOIN graph_edge_lineage g ON g.lineage_id=t.lineage_id
                JOIN edge_evidence ev ON ev.id=g.evidence_id
                JOIN edge e ON e.id=ev.edge_id AND e.layer='B' AND e.type='MENTIONS'
                WHERE m.kind='meeting' AND m.source_id=? AND m.block_id=? AND m.start_utf16=? AND m.end_utf16=?
                  AND t.entity_id=? AND t.resolved=1 AND ev.quote_hash=? AND m.taint=? AND m.observed_at=?
                """, arguments: [meetingID, blockID, start, end, entity, hash, taint.rawValue, stamp])
        {
            if previous["revision"] as String != String(revision) {
                try GraphCooccurrence.release(db, member: previous["id"])
                try db.execute(
                    sql: "UPDATE graph_membership SET revision=? WHERE id=?",
                    arguments: [String(revision), previous["id"] as String])
            }
            return
        }
        let member = LocalStore.newID()
        let lineage = LocalStore.newID()
        let edge = LocalStore.newID()
        let evidence = LocalStore.newID()
        try db.execute(
            sql: """
                INSERT INTO graph_membership(id,kind,source_id,revision,block_id,start_utf16,end_utf16,observed_at,taint)
                VALUES (?,'meeting',?,?,?,?,?,?,?)
                """, arguments: [member, meetingID, String(revision), blockID, start, end, stamp, taint.rawValue])
        try db.execute(sql: "INSERT INTO graph_lineage VALUES (?,?,0)", arguments: [lineage, member])
        try db.execute(
            sql: "INSERT INTO graph_dependency VALUES (?,?)", arguments: [lineage, owner["primary_member"] as String])
        try db.execute(
            sql: "INSERT INTO mention VALUES (?,?,?,'meeting',?,?,1)",
            arguments: [LocalStore.newID(), lineage, member, taint.rawValue, entity])
        try db.execute(
            sql: """
                INSERT INTO edge(id,src_key,dst_key,type,layer,recorded_at,status,author)
                VALUES (?,?,?,'MENTIONS','B',?,'accepted','system')
                """, arguments: [edge, "meeting:\(meetingID)", match.personID, stamp])
        try db.execute(
            sql: """
                INSERT INTO edge_evidence(id,edge_id,episode_kind,episode_id,chunk_id,span_start,span_end,
                    observed_at,quote_hash,taint) VALUES (?,?,'meeting',?,?,?,?,?,?,?)
                """, arguments: [evidence, edge, meetingID, blockID, start, end, stamp, hash, taint.rawValue])
        try db.execute(sql: "INSERT INTO graph_edge_lineage VALUES (?,?)", arguments: [evidence, lineage])
        try GraphActivity.mark(db, [match.personID])
    }
}
