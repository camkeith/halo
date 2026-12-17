import CryptoKit
import Foundation
import GRDB
import HaloCore
import os

public struct GraphNoteMentionSnapshot: Sendable {
    public let noteID: String
    public let versionID: String
    public let body: String
    public let people: [GraphOwnerIdentity]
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
            return GraphNoteMentionSnapshot(
                noteID: id, versionID: version, body: body,
                people: try GraphMentionValidation.people(db, mayProceed: mayProceed), generation: generation)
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
            let hashes = try GraphMentionValidation.hashes(
                matches, text: snapshot.body, people: snapshot.people, check: check)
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
                    for (match, hash) in zip(matches, hashes) {
                        try check()
                        let taint = try TaintRuns.maximum(in: match.range, count: count, runs: runs)
                        try snapshot.insert(db, match: match, stamp: row["created_at"], hash: hash, taint: taint)
                    }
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
    }
}

enum GraphMentionValidation {
    /// Reuse the roster for the proofs in one read at the same committed time.
    final class ReadNames {
        private var destinations: [String: String]?

        func matches(_ db: Database, name: String, destination: String, time: GraphTimeFilter) throws -> Bool {
            if destinations == nil {
                let instant: Date? = if case .asOf(let date) = time { date } else { nil }
                let people = try GraphMentionValidation.people(db, asOf: instant) { !Task.isCancelled }
                destinations = Dictionary(
                    uniqueKeysWithValues: people.map { (GraphResolver.nameKey($0.displayName), $0.id) })
            }
            return destinations?[GraphResolver.nameKey(name)] == destination
        }
    }

    static func people(_ db: Database, asOf instant: Date? = nil, mayProceed: () -> Bool) throws -> [GraphOwnerIdentity]
    {
        let keys = try String.fetchCursor(
            db,
            sql: """
                SELECT e.node_key FROM entity e JOIN graph_lineage l ON e.lineage_id=l.id
                JOIN graph_membership m ON m.id=l.primary_member
                WHERE e.kind='person' AND m.kind='owner' AND m.scope='owner' AND m.source_id=e.id
                ORDER BY e.node_key
                """)
        var people: [GraphOwnerIdentity] = []
        var counts: [String: Int] = [:]
        while let key = try keys.next() {
            guard mayProceed() else { throw CancellationError() }
            guard let person = try GraphIdentityJournal.visibleOwner(db, nodeKey: key, asOf: instant) else { continue }
            let name = GraphResolver.nameKey(person.displayName)
            guard name.contains(" ") else { continue }
            counts[name, default: 0] += 1
            people.append(person)
        }
        return people.filter { counts[GraphResolver.nameKey($0.displayName)] == 1 }
    }

    static func hashes(
        _ matches: [GraphNoteMentionMatch], text: String, people: [GraphOwnerIdentity], check: () throws -> Void
    ) throws -> [String] {
        let count = text.utf16.count
        return try matches.map { match in
            try check()
            guard match.range.lowerBound >= 0, match.range.upperBound <= count, !match.range.isEmpty,
                let indices = Range(NSRange(match.range), in: text),
                let person = people.first(where: { $0.id == match.personID }),
                GraphResolver.nameKey(String(text[indices])) == GraphResolver.nameKey(person.displayName)
            else { throw StoreError.invalidText }
            return SHA256.hash(data: Data(text[indices].utf8)).map { String(format: "%02x", $0) }.joined()
        }
    }
}
