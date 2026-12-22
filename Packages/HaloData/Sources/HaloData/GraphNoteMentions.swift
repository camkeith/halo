import Foundation
import GRDB
import HaloCore
import os

public struct GraphNoteMentionSnapshot: Sendable {
    public let noteID: String
    public let versionID: String
    public let body: String
    /// The spellings to look for.
    public var names: [GraphMentionName] { roster.names }
    /// The people and companies those spellings belong to.
    public var people: [GraphOwnerIdentity] { roster.people }
    let roster: GraphMentionRoster
    fileprivate let generation: VaultExportGeneration
}

public struct GraphNoteMentionMatch: Equatable, Sendable {
    public let personID: String
    public let range: Range<Int>

    public init(personID: String, range: Range<Int>) {
        self.personID = personID
        self.range = range
    }
}

extension LocalStore {
    public func snapshotGraphNoteMentions(
        id: String, mayProceed: @escaping @Sendable () -> Bool = { true }
    ) async throws -> GraphNoteMentionSnapshot? {
        try await graphNoteSnapshot(id: id, includeTies: false, mayProceed: mayProceed)
    }

    func graphNoteSnapshot(id: String, includeTies: Bool, mayProceed: @escaping @Sendable () -> Bool) async throws
        -> GraphNoteMentionSnapshot?
    {
        try Task.checkCancellation()
        guard mayProceed() else { throw CancellationError() }
        let generation = try await vaultExportGeneration()
        let snapshot = try await read { db -> GraphNoteMentionSnapshot? in
            guard mayProceed() else { throw CancellationError() }
            guard
                let version = try String.fetchOne(
                    db, sql: "SELECT current_version_id FROM note WHERE id=? AND trashed_at IS NULL AND is_template=0",
                    arguments: [id])
            else { return nil }
            let body = try SectionManifest.body(db, versionID: version)
            let roster = try GraphMentionRoster.load(db, mayProceed: mayProceed)
            return GraphNoteMentionSnapshot(
                noteID: id, versionID: version, body: body, roster: includeTies ? roster : roster.withoutTies(),
                generation: generation)
        }
        try Task.checkCancellation()
        guard mayProceed() else { throw CancellationError() }
        guard try await vaultExportGeneration() == generation else { throw StoreError.conflict }
        return snapshot
    }

    public func publishGraphNoteMentions(
        _ snapshot: GraphNoteMentionSnapshot, matches: [GraphNoteMentionMatch],
        mayProceed: @escaping @Sendable () -> Bool = { true }
    ) async throws {
        guard matches.count <= 64 else { throw StoreError.invalidText }
        let cancelled = OSAllocatedUnfairLock(initialState: false)
        let check: @Sendable () throws -> Void = {
            guard !cancelled.withLock({ $0 }), mayProceed() else { throw CancellationError() }
        }
        try await withTaskCancellationHandler {
            try check()
            let count = snapshot.body.utf16.count
            let texts = try snapshot.roster.texts(of: matches, in: snapshot.body, check: check)
            try await exclusive {
                let session = vaultExportSession
                try check()
                try await self.write { db in
                    try check()
                    guard try VaultExportGeneration(db, session: session) == snapshot.generation,
                        let row = try RetrievalNoteProjection.source(
                            db, noteID: snapshot.noteID, versionID: snapshot.versionID),
                        row["current_version_id"] as String? == snapshot.versionID
                    else { throw StoreError.conflict }
                    let runs = try TaintRuns.load(db, versionID: snapshot.versionID)
                    let key = NoteGraph.noteKey(snapshot.noteID)
                    let answers = try GraphNameAnswers.load(db, source: key)
                    for (match, text) in zip(matches, texts) {
                        try check()
                        let taint = try TaintRuns.maximum(in: match.range, count: count, runs: runs)
                        // The indexer may return any one of the tied IDs for an overlapping span.
                        // The complete roster and the owner's answer for this note decide whether it links.
                        switch snapshot.roster.resolve(text, answers: answers, source: key) {
                        case .none:
                            continue
                        case .tie(let group):
                            if group.count <= 20 {
                                try GraphInboxItem(
                                    source: .note(
                                        id: snapshot.noteID, version: snapshot.versionID, range: match.range),
                                    name: text, candidates: group, stamp: row["created_at"]
                                ).enqueue(db, stamp: row["created_at"], taint: taint)
                            }
                        case .owner(let id):
                            try snapshot.insert(
                                db, match: GraphNoteMentionMatch(personID: id, range: match.range),
                                stamp: row["created_at"], hash: GraphMentionRoster.quoteHash(text), taint: taint)
                        }
                    }
                    try GraphCooccurrence.rebuild(
                        db, source: .note(id: snapshot.noteID, version: snapshot.versionID, range: 0..<0),
                        roster: snapshot.roster, answers: answers)
                    try check()
                }
            }
        } onCancel: {
            cancelled.withLock { $0 = true }
        }
    }
}

extension GraphNoteMentionSnapshot {
    fileprivate func insert(
        _ db: Database, match: GraphNoteMentionMatch, stamp: String, hash: String, taint: TaintLabel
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
        if try Bool.fetchOne(
            db,
            sql: """
                SELECT EXISTS(SELECT 1 FROM graph_membership m JOIN mention t ON t.member_id=m.id
                    WHERE m.kind='note' AND m.source_id=? AND m.revision=? AND m.start_utf16=? AND m.end_utf16=?
                    AND t.entity_id=? AND t.resolved=1)
                """, arguments: [noteID, versionID, start, end, entity]) == true
        {
            return
        }
        let member = LocalStore.newID()
        let lineage = LocalStore.newID()
        let edge = LocalStore.newID()
        let evidence = LocalStore.newID()
        try db.execute(
            sql: """
                INSERT INTO graph_membership(id,kind,source_id,revision,start_utf16,end_utf16,observed_at,taint)
                VALUES (?,'note',?,?,?,?,?,?)
                """, arguments: [member, noteID, versionID, start, end, stamp, taint.rawValue])
        try db.execute(sql: "INSERT INTO graph_lineage VALUES (?,?,0)", arguments: [lineage, member])
        try db.execute(
            sql: "INSERT INTO graph_dependency VALUES (?,?)", arguments: [lineage, owner["primary_member"] as String])
        try db.execute(
            sql: "INSERT INTO mention VALUES (?,?,?,'note',?,?,1)",
            arguments: [LocalStore.newID(), lineage, member, taint.rawValue, entity])
        try db.execute(
            sql: """
                INSERT INTO edge(id,src_key,dst_key,type,layer,recorded_at,status,author)
                VALUES (?,?,?,'MENTIONS','B',?,'accepted','system')
                """, arguments: [edge, NoteGraph.noteKey(noteID), match.personID, stamp])
        try db.execute(
            sql: """
                INSERT INTO edge_evidence(id,edge_id,episode_kind,episode_id,chunk_id,span_start,span_end,
                    observed_at,quote_hash,taint) VALUES (?,?,'note',?,?,?,?,?,?,?)
                """, arguments: [evidence, edge, noteID, versionID, start, end, stamp, hash, taint.rawValue])
        try db.execute(sql: "INSERT INTO graph_edge_lineage VALUES (?,?)", arguments: [evidence, lineage])
        try GraphActivity.mark(db, [match.personID])
    }
}
