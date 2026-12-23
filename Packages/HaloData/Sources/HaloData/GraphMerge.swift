import Foundation
import GRDB

/// A record the owner merged into another. Its names and workplaces answer to the survivor until it is separated.
public struct GraphMergedIdentity: Identifiable, Equatable, Sendable {
    public let id: String
    public let displayName: String
    public let mergedAt: Date
}

extension LocalStore {
    /// Keeps `survivor` and folds `other` into it: names become aliases, workplaces are copied, and answers about
    /// shared names move. One undo puts everything back. Both must be people, or both companies.
    public func mergeGraphIdentity(
        _ other: GraphOwnerIdentity, into survivor: GraphOwnerIdentity, at time: Date
    ) async throws -> String {
        let stamp = StoreTime.retrievalStamp(from: time)
        return try await exclusiveWithGraphWithdrawal {
            try await self.write { db in
                try GraphBundleJournal.merge(db, other, into: survivor, stamp: stamp)
            }
        }
    }

    public func mergedGraphIdentities(into id: String) async throws -> [GraphMergedIdentity] {
        let generation = try await vaultExportGeneration()
        let result = try await read { db in try GraphIdentityJournal.merged(db, into: id) }
        guard try await vaultExportGeneration() == generation else { throw StoreError.conflict }
        return result
    }

    /// Takes one merged record out again, with the names and workplaces it brought.
    public func separateGraphIdentity(_ id: String, from survivor: GraphOwnerIdentity, at time: Date) async throws
        -> String
    {
        let stamp = StoreTime.retrievalStamp(from: time)
        return try await exclusiveWithGraphWithdrawal {
            try await self.write { db in
                try GraphBundleJournal.separate(
                    db, id, from: survivor, createdAt: StoreTime.string(from: time), stamp: stamp)
            }
        }
    }

    /// Erases a person or company now, with everything Halo derived about it. Notes and meetings keep their words.
    public func forgetGraphIdentity(
        id: String, expectedRevision: String, at time: Date, onErase: (@MainActor @Sendable () -> Void)? = nil
    ) async throws {
        let stamp = StoreTime.retrievalStamp(from: time)
        try await exclusiveWithGraphWithdrawal {
            try await self.write { db in
                let hidden = try GraphIdentityJournal.setVisibility(
                    db, nodeKey: id, expected: expectedRevision, visible: false, stamp: stamp)
                try GraphIdentityJournal.erase(db, nodeKey: id, expected: hidden.identity.revision)
            }
            await onErase?()
            try await self.requireFullTruncate()
        }
    }
}

/// Several journaled edits that the owner made as one. The bundle holds their identifiers only.
enum GraphBundleJournal {
    static let objectKind = "graphBundle"

    /// A merge also names the survivor, so erasing either record withdraws the undo of the merge and nothing else.
    static func record(
        _ db: Database, sets: [String], subject: String, survivor: String? = nil, message: String, stamp: String
    ) throws -> String {
        let id = String(subject.dropFirst("entity:".count))
        let set = try ChangeJournal.insertSet(
            db, refs: "[{\"kind\":\"\(objectKind)\",\"id\":\"\(id)\"}]", author: .owner, turnID: nil,
            messageKey: message, createdAt: stamp,
            fields: [
                ChangeJournal.Field(
                    kind: objectKind, objectID: id, name: "changes", beforeValue: nil,
                    afterValue: String(decoding: try JSONEncoder().encode(sets), as: UTF8.self))
            ])
        if let survivor {
            try db.execute(
                sql: """
                    INSERT INTO graph_identity_revision(change_id,ordinal,operation,entity_id,other_id,status,lineage_id)
                    SELECT ?1,0,?2,e.id,s.id,NULL,e.lineage_id FROM entity e, entity s
                    WHERE e.node_key=?3 AND s.node_key=?4
                    """, arguments: [set, message == "graph.merge" ? "merge" : "split", subject, survivor])
            guard db.changesCount == 1 else { throw StoreError.conflict }
        }
        return set
    }

    static func merge(_ db: Database, _ other: GraphOwnerIdentity, into survivor: GraphOwnerIdentity, stamp: String)
        throws -> String
    {
        guard other.id != survivor.id, other.kind == survivor.kind,
            try GraphIdentityJournal.visibleOwner(db, nodeKey: other.id, asOf: nil) == other,
            try GraphIdentityJournal.visibleOwner(db, nodeKey: survivor.id, asOf: nil) == survivor,
            try !GraphRules.keepsApart(db, other.id, survivor.id)
        else { throw StoreError.conflict }
        let workplaces = try GraphRelationshipJournal.assertions(db, of: other.id)
        let spellings =
            [other.displayName] + (try GraphAliasJournal.visible(db, id: other.id, time: .during(nil)).map(\.spelling))
        var sets = [try GraphIdentityJournal.merge(db, other, into: survivor, stamp: stamp)]
        if let answers = try GraphInboxJournal.carry(
            db, from: String(other.id.dropFirst("entity:".count)), to: String(survivor.id.dropFirst("entity:".count)),
            stamp: stamp)
        {
            sets.append(answers)
        }
        var taken = Set(
            try GraphAliasJournal.visible(db, id: survivor.id, time: .during(nil)).map {
                GraphResolver.nameKey($0.spelling)
            })
        if GraphResolver.nameKey(survivor.displayName).contains(" ") || survivor.kind == .company {
            taken.insert(GraphResolver.nameKey(survivor.displayName))
        }
        for spelling in spellings where taken.insert(GraphResolver.nameKey(spelling)).inserted {
            sets.append(try GraphAliasJournal.add(db, spelling, to: survivor, stamp: stamp))
        }
        for workplace in workplaces {
            let stated = workplace.relationship
            let otherEnd = survivor.kind == .person ? stated.companyID : stated.personID
            guard let end = try GraphIdentityJournal.visibleOwner(db, nodeKey: otherEnd, asOf: nil) else { continue }
            let person = survivor.kind == .person ? survivor : end
            let company = survivor.kind == .person ? end : survivor
            do {
                // A source's words do not become the owner's by being copied.
                let copy = try GraphRelationshipJournal.create(
                    db, person: person, company: company, start: stated.start, end: stated.end,
                    superseded: workplace.superseded, taint: workplace.taint, stamp: stamp)
                sets.append(copy.changeSetID)
            } catch StoreError.conflict {
                // The survivor already works there in that time.
                continue
            }
        }
        return try record(
            db, sets: sets, subject: other.id, survivor: survivor.id, message: "graph.merge", stamp: stamp)
    }

    /// What erasing a record also takes from other records: names that are switched off there, and the workplaces
    /// and answers that merges left behind when they ended.
    struct Copies {
        var aliases: [String] = []
        var workplaces: [String] = []
        /// Answers as "source|name hash|entity".
        var answers: [String] = []
    }

    /// A switched-off name came from a merge that ended, from an answer taken back, or from the owner. Names are
    /// matched by spelling, since one can have travelled on through a second merge. Names in use stay: the owner gave
    /// that record the name too. So do names another merge still needs to come apart.
    static func endedCopies(_ db: Database, of id: String, names: Set<String>) throws -> Copies {
        guard try db.tableExists("graph_alias_revision"), try db.tableExists("graph_name_choice") else {
            return .init()
        }
        let moved = """
            WITH moved AS MATERIALIZED (
                SELECT f.object_id AS subject,j.value AS change_id,
                       c.message_key='graph.merge' AND c.undo_state='available' AS in_effect
                FROM change_field f JOIN change_set c ON c.id=f.change_set_id, json_each(f.after_value) j
                WHERE f.object_kind='graphBundle' AND f.field_name='changes'
                  AND c.message_key IN ('graph.merge','graph.separate')
            )
            """
        return Copies(
            aliases: try String.fetchAll(
                db,
                sql: """
                    \(moved)
                    SELECT a.alias_id FROM graph_alias_revision a LEFT JOIN moved m ON m.change_id=a.change_id
                    WHERE a.entity_id<>?1 AND a.lookup_key IN (SELECT value FROM json_each(?2))
                      AND NOT EXISTS (SELECT 1 FROM entity_alias used WHERE used.id=a.alias_id)
                    GROUP BY a.alias_id HAVING coalesce(max(m.in_effect),0)=0
                    """, arguments: [id, String(decoding: try JSONEncoder().encode(names), as: UTF8.self)]),
            workplaces: try String.fetchAll(
                db,
                sql: """
                    \(moved) SELECT DISTINCT e.id FROM moved m JOIN change_field f ON f.change_set_id=m.change_id
                    JOIN edge e ON e.id=f.object_id AND e.layer='E' AND e.expired_at IS NOT NULL
                    WHERE m.subject=?1 AND f.object_kind='\(GraphRelationshipJournal.objectKind)'
                    """, arguments: [id]),
            answers: try String.fetchAll(
                db,
                sql: """
                    \(moved) SELECT DISTINCT f.object_id FROM moved m JOIN change_field f ON f.change_set_id=m.change_id
                    JOIN graph_name_choice c ON c.source_key||'|'||c.name_hash||'|'||c.entity_id=f.object_id
                    WHERE m.subject=?1 AND f.object_kind='\(GraphInboxJournal.objectKind)' AND c.decision=3
                    """, arguments: [id]))
    }

    static func separate(
        _ db: Database, _ id: String, from survivor: GraphOwnerIdentity, createdAt: String, stamp: String
    ) throws -> String {
        guard try GraphIdentityJournal.visibleOwner(db, nodeKey: survivor.id, asOf: nil) == survivor,
            try GraphIdentityJournal.merged(db, into: survivor.id).contains(where: { $0.id == id }),
            let set = try String.fetchOne(
                db,
                sql: """
                    SELECT c.id FROM change_set c JOIN graph_identity_revision r ON r.change_id=c.id
                    JOIN entity e ON e.id=r.entity_id JOIN entity s ON s.id=r.other_id
                    WHERE r.operation='merge' AND e.node_key=? AND s.node_key=? AND c.undo_state='available'
                    ORDER BY c.seq DESC LIMIT 1
                    """, arguments: [id, survivor.id]),
            let inverse = try undo(db, set: set, createdAt: createdAt, graphCreatedAt: stamp).recordedChangeSetID
        else { throw StoreError.conflict }
        return inverse
    }

    /// The merge of the same two records that holds now, for a merge that was already undone. Undoing a Separate merges
    /// again under a new change, while the window's older Undo still names the first one.
    static func standing(_ db: Database, for set: String) throws -> String? {
        try String.fetchOne(
            db,
            sql: """
                SELECT later.id FROM change_set c
                JOIN graph_identity_revision r ON r.change_id=c.id AND r.operation='merge'
                JOIN graph_identity_revision again ON again.operation='merge'
                  AND again.entity_id=r.entity_id AND again.other_id=r.other_id
                JOIN change_set later ON later.id=again.change_id AND later.undo_state='available'
                WHERE c.id=? ORDER BY later.seq DESC LIMIT 1
                """, arguments: [set])
    }

    /// The edits of earlier merges of the same two records, newest first. A Separate cannot take back what the owner
    /// had removed by hand by then. When Undo of that removal restores it, no later merge holds it, so it is looked
    /// for here when the merge ends. An edit is only taken back while exactly its own result stands.
    private static func earlierEdits(_ db: Database, before set: String) throws -> [String] {
        try String.fetchAll(
            db,
            sql: """
                SELECT f.after_value FROM graph_identity_revision r
                JOIN graph_identity_revision old ON old.operation='merge' AND old.change_id<>r.change_id
                  AND old.entity_id=r.entity_id AND old.other_id=r.other_id
                JOIN change_set c ON c.id=old.change_id AND c.undo_state='undone'
                JOIN change_field f ON f.change_set_id=c.id AND f.object_kind=? AND f.field_name='changes'
                WHERE r.change_id=? AND r.operation='merge' ORDER BY c.seq DESC
                """, arguments: [objectKind, set]
        ).flatMap { try JSONDecoder().decode([String].self, from: Data($0.utf8)).reversed() }
    }

    /// Whether the owner kept the two records of this Separate apart since.
    private static func keptApart(_ db: Database, set: String) throws -> Bool {
        guard
            let row = try Row.fetchOne(
                db,
                sql: """
                    SELECT e.node_key AS other,s.node_key AS survivor FROM graph_identity_revision r
                    JOIN entity e ON e.id=r.entity_id JOIN entity s ON s.id=r.other_id
                    WHERE r.change_id=? AND r.operation='split'
                    """, arguments: [set])
        else { return false }
        return try GraphRules.keepsApart(db, row["other"], row["survivor"])
    }

    /// Takes the edits back newest first. A merge undone and redone stays one merge.
    static func undo(_ db: Database, set: String, createdAt: String, graphCreatedAt: String?) throws -> UndoResult {
        guard
            let row = try Row.fetchOne(
                db,
                sql: """
                    SELECT f.object_id,f.after_value,c.message_key FROM change_field f JOIN change_set c ON c.id=f.change_set_id
                    WHERE f.change_set_id=? AND f.object_kind=? AND f.field_name='changes'
                    """, arguments: [set, objectKind]),
            let encoded: String = row["after_value"]
        else { throw StoreError.invalidJournal }
        let sets = try JSONDecoder().decode([String].self, from: Data(encoded.utf8))
        let states = try String.fetchAll(
            db, sql: "SELECT undo_state FROM change_set WHERE id IN (SELECT value FROM json_each(?))",
            arguments: [encoded])
        let message: String = row["message_key"]
        let erased = states.count { $0 == UndoState.tombstone.rawValue }
        // A merge can end without a workplace whose company was erased. Merging again needs every name it brought.
        guard states.count == sets.count, erased == 0 || (message == "graph.merge" && erased < sets.count) else {
            try db.execute(sql: "UPDATE change_set SET undo_state='tombstone' WHERE id=?", arguments: [set])
            return UndoResult(changeSetID: set, state: .tombstone, keptFields: [], recordedChangeSetID: nil)
        }
        // Another window may have changed the record since the Separate, or hidden the survivor. Merging then could put
        // two people inside each other, so nothing is merged.
        if message == "graph.separate",
            try !sets.allSatisfy({ try GraphIdentityJournal.canMergeAgain(db, set: $0) }) || keptApart(db, set: set)
        {
            try db.execute(sql: "UPDATE change_set SET undo_state='undone' WHERE id=?", arguments: [set])
            return UndoResult(changeSetID: set, state: .undone, keptFields: ["state"], recordedChangeSetID: nil)
        }
        var inverses: [String] = []
        var kept: [String] = []
        for id in sets.reversed() {
            let result = try ChangeJournal.undo(
                db, changeSetID: id, createdAt: createdAt, graphCreatedAt: graphCreatedAt)
            kept += result.keptFields
            if let inverse = result.recordedChangeSetID { inverses.append(inverse) }
        }
        for id in try earlierEdits(db, before: set) {
            // An answer has no revision, so one the owner gave by hand looks the same as one a merge brought.
            guard
                try String.fetchOne(
                    db, sql: "SELECT 1 FROM change_field WHERE change_set_id=? AND object_kind=?",
                    arguments: [id, GraphInboxJournal.objectKind]) == nil
            else { continue }
            let result = try ChangeJournal.undo(
                db, changeSetID: id, createdAt: createdAt, graphCreatedAt: graphCreatedAt, again: true)
            if let inverse = result.recordedChangeSetID { inverses.append(inverse) }
        }
        try db.execute(sql: "UPDATE change_set SET undo_state='undone' WHERE id=?", arguments: [set])
        guard !inverses.isEmpty else {
            return UndoResult(changeSetID: set, state: .undone, keptFields: kept, recordedChangeSetID: nil)
        }
        let opposite = [
            "graph.merge": "graph.separate", "graph.separate": "graph.merge",
        ]
        guard let stamp = graphCreatedAt ?? StoreTime.date(from: createdAt).map({ StoreTime.retrievalStamp(from: $0) })
        else { throw StoreError.invalidJournal }
        let survivor = try String.fetchOne(
            db,
            sql: """
                SELECT s.node_key FROM graph_identity_revision r JOIN entity s ON s.id=r.other_id
                WHERE r.change_id=? AND r.operation IN ('merge','split')
                """, arguments: [set])
        let inverse = try record(
            db, sets: inverses, subject: "entity:" + (row["object_id"] as String), survivor: survivor,
            message: opposite[message] ?? message, stamp: stamp)
        return UndoResult(changeSetID: set, state: .undone, keptFields: kept, recordedChangeSetID: inverse)
    }
}
