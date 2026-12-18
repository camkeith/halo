import CryptoKit
import Foundation
import GRDB
import HaloCore

/// Local owner review only. No mention, edge or address authority is created.
public struct GraphInboxItem: Identifiable, Equatable, Sendable {
    public let id: String
    public let noteID: String
    public let versionID: String
    public let range: Range<Int>
    public let candidates: [GraphOwnerIdentity]

    public let observedAt: Date
    fileprivate let receipt: String?

    init(
        noteID: String, versionID: String, range: Range<Int>, candidates: [GraphOwnerIdentity], stamp: String,
        receipt: String? = nil
    ) throws {
        guard let date = StoreTime.retrievalDate(from: stamp) ?? StoreTime.date(from: stamp) else {
            throw StoreError.invalidText
        }
        self.observedAt = date
        self.receipt = receipt
        self.noteID = noteID
        self.versionID = versionID
        self.range = range
        self.candidates = candidates.sorted { $0.id < $1.id }
        let fields =
            [noteID, versionID, String(range.lowerBound), String(range.upperBound)]
            + self.candidates.flatMap { [$0.id, $0.revision] }
        let bytes = try JSONEncoder().encode(fields)
        id = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }

    func enqueue(_ db: Database, stamp: String, taint: TaintLabel) throws {
        if try String.fetchOne(db, sql: "SELECT dedup_key FROM graph_review WHERE dedup_key=?", arguments: [id]) != nil
        {
            return
        }
        let member = LocalStore.newID()
        let lineage = LocalStore.newID()
        try db.execute(
            sql: """
                INSERT INTO graph_membership(id,kind,source_id,revision,start_utf16,end_utf16,observed_at,taint)
                VALUES (?,'note',?,?,?,?,?,?)
                """, arguments: [member, noteID, versionID, range.lowerBound, range.upperBound, stamp, taint.rawValue])
        try db.execute(sql: "INSERT INTO graph_lineage VALUES (?,?,0)", arguments: [lineage, member])
        for candidate in candidates {
            try db.execute(
                sql: """
                    INSERT INTO graph_dependency SELECT ?,l.primary_member FROM entity e
                    JOIN graph_lineage l ON e.lineage_id=l.id WHERE e.node_key=?
                    """, arguments: [lineage, candidate.id])
            guard db.changesCount == 1 else { throw StoreError.conflict }
        }
        try db.execute(sql: "INSERT INTO graph_review VALUES (?,'note-name',?)", arguments: [id, lineage])
    }
}

extension LocalStore {
    public func graphInbox(scope: GraphEvidenceScope, time: GraphTimeFilter = .during(nil), limit: Int = 20)
        async throws -> [GraphInboxItem]
    {
        guard case .during = time, scope.ownerIdentities, limit > 0 else { return [] }
        let generation = try await vaultExportGeneration()
        let items = try await read { db -> [GraphInboxItem] in
            try GraphInboxJournal.items(db, scope: scope, time: time, limit: limit)
        }
        guard try await vaultExportGeneration() == generation else { throw StoreError.conflict }
        return items
    }

    public func ignoreGraphInboxItem(
        _ item: GraphInboxItem, scope: GraphEvidenceScope, generation: VaultExportGeneration? = nil, at time: Date
    ) async throws
        -> String
    {
        try await exclusive {
            let session = self.vaultExportSession
            return try await self.write { db in
                if let generation, try VaultExportGeneration(db, session: session) != generation {
                    throw StoreError.conflict
                }
                guard scope.ownerIdentities, scope.notes.contains(item.noteID),
                    try GraphInboxJournal.items(db, scope: scope, key: item.id).first == item
                else { throw StoreError.conflict }
                return try GraphInboxJournal.record(
                    db, id: item.id, ignored: true, stamp: StoreTime.retrievalStamp(from: time))
            }
        }
    }
}

enum GraphInboxJournal {
    static let objectKind = "graphInbox"
    static func items(
        _ db: Database, scope: GraphEvidenceScope, time: GraphTimeFilter = .during(nil), limit: Int = 1,
        key: String? = nil, ignored: Bool = false
    ) throws -> [GraphInboxItem] {
        let people = try GraphMentionValidation.people(db, includeTies: true) { !Task.isCancelled }
        let groups = Dictionary(grouping: people) { GraphResolver.nameKey($0.displayName) }
        let rows = try Row.fetchCursor(
            db,
            sql: """
                SELECT r.dedup_key,m.observed_at,m.source_id,m.revision,m.start_utf16,m.end_utf16
                FROM graph_review r JOIN graph_lineage l ON l.id=r.lineage_id
                JOIN graph_membership m ON m.id=l.primary_member
                JOIN note n ON n.id=m.source_id AND n.current_version_id=m.revision
                WHERE r.kind='note-name' AND m.kind='note' AND n.trashed_at IS NULL AND n.is_template=0
                  AND (?1 IS NULL OR r.dedup_key=?1)
                  AND EXISTS (SELECT 1 FROM suppression s WHERE s.scope='note-name' AND s.rule_key=r.dedup_key AND s.lineage_id=r.lineage_id)=?2
                ORDER BY m.observed_at DESC,m.source_id,m.start_utf16,r.dedup_key
                """, arguments: [key, ignored])
        var result: [GraphInboxItem] = []
        var lastVersion: String?
        var body = ""
        while let row = try rows.next() {
            try Task.checkCancellation()
            let note: String = row["source_id"]
            let version: String = row["revision"]
            let stamp: String = row["observed_at"]
            guard scope.notes.contains(note),
                let observed = StoreTime.retrievalDate(from: stamp) ?? StoreTime.date(from: stamp),
                time.includes(.point(observed))
            else { continue }
            if lastVersion != version {
                guard try RetrievalNoteProjection.source(db, noteID: note, versionID: version) != nil else {
                    continue
                }
                body = try SectionManifest.body(db, versionID: version)
                lastVersion = version
            }
            let range: Range<Int> = row["start_utf16"]..<row["end_utf16"]
            guard let indices = Range(NSRange(range), in: body),
                let group = groups[GraphResolver.nameKey(String(body[indices]))],
                (2...20).contains(group.count)
            else { continue }
            let item = try GraphInboxItem(
                noteID: note, versionID: version, range: range, candidates: group, stamp: stamp,
                receipt: try String.fetchOne(
                    db,
                    sql: """
                        SELECT f.change_set_id FROM change_field f JOIN change_set c ON c.id=f.change_set_id
                        WHERE f.object_kind=? AND f.object_id=? ORDER BY c.seq DESC LIMIT 1
                        """, arguments: [objectKind, row["dedup_key"] as String]))
            guard item.id == row["dedup_key"] as String else { continue }
            result.append(item)
            if result.count == min(20, limit) { break }
        }
        return result
    }

    static func record(_ db: Database, id: String, ignored: Bool, stamp: String) throws -> String {
        if ignored {
            try db.execute(
                sql: """
                    INSERT INTO suppression(scope,rule_key,lineage_id)
                    SELECT 'note-name',dedup_key,lineage_id FROM graph_review WHERE kind='note-name' AND dedup_key=?
                    """, arguments: [id])
        } else {
            try db.execute(sql: "DELETE FROM suppression WHERE scope='note-name' AND rule_key=?", arguments: [id])
        }
        guard db.changesCount == 1 else { throw StoreError.conflict }
        return try ChangeJournal.insertSet(
            db, refs: "[{\"kind\":\"\(objectKind)\",\"id\":\"\(id)\"}]", author: .owner, turnID: nil,
            messageKey: "graph.inbox.ignore", createdAt: stamp,
            fields: [
                ChangeJournal.Field(
                    kind: objectKind, objectID: id, name: "ignored", beforeValue: ignored ? "0" : "1",
                    afterValue: ignored ? "1" : "0")
            ])
    }

    static func undo(_ db: Database, set: String, stamp: String) throws -> UndoResult {
        guard
            let row = try Row.fetchOne(
                db,
                sql: """
                    SELECT object_id,before_value,after_value FROM change_field
                    WHERE change_set_id=? AND object_kind=? AND field_name='ignored'
                    """, arguments: [set, objectKind]),
            let id: String = row["object_id"], let before: String = row["before_value"],
            let after: String = row["after_value"],
            (before == "0" && after == "1") || (before == "1" && after == "0")
        else { throw StoreError.invalidJournal }
        let scope = GraphEvidenceScope(notes: .all, meetings: .only([]), ownerIdentities: true)
        var inverse: String?
        if try items(db, scope: scope, key: id, ignored: after == "1").first?.receipt == set {
            inverse = try record(db, id: id, ignored: before == "1", stamp: stamp)
        }
        try db.execute(sql: "UPDATE change_set SET undo_state='undone' WHERE id=?", arguments: [set])
        return UndoResult(
            changeSetID: set, state: .undone, keptFields: inverse == nil ? ["ignored"] : [],
            recordedChangeSetID: inverse)
    }
}
