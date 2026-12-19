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
    public func forgetGraphIdentity(id: String, expectedRevision: String, at time: Date) async throws {
        let stamp = StoreTime.retrievalStamp(from: time)
        try await exclusiveWithGraphWithdrawal {
            try await self.write { db in
                let hidden = try GraphIdentityJournal.setVisibility(
                    db, nodeKey: id, expected: expectedRevision, visible: false, stamp: stamp)
                try GraphIdentityJournal.erase(db, nodeKey: id, expected: hidden.identity.revision)
            }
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
            try GraphIdentityJournal.visibleOwner(db, nodeKey: survivor.id, asOf: nil) == survivor
        else { throw StoreError.conflict }
        let workplaces = try GraphRelationshipJournal.relationships(db, of: other.id)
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
            let otherEnd = survivor.kind == .person ? workplace.companyID : workplace.personID
            guard let end = try GraphIdentityJournal.visibleOwner(db, nodeKey: otherEnd, asOf: nil) else { continue }
            let person = survivor.kind == .person ? survivor : end
            let company = survivor.kind == .person ? end : survivor
            do {
                let copy = try GraphRelationshipJournal.create(
                    db, person: person, company: company, start: workplace.start, end: workplace.end, stamp: stamp)
                sets.append(copy.changeSetID)
            } catch StoreError.conflict {
                // The survivor already works there in that time.
                continue
            }
        }
        return try record(
            db, sets: sets, subject: other.id, survivor: survivor.id, message: "graph.merge", stamp: stamp)
    }

    static func separate(
        _ db: Database, _ id: String, from survivor: GraphOwnerIdentity, createdAt: String, stamp: String
    ) throws -> String {
        guard try GraphIdentityJournal.visibleOwner(db, nodeKey: survivor.id, asOf: nil) == survivor,
            try GraphIdentityJournal.merged(db, into: survivor.id).contains(where: { $0.id == id }),
            let set = try String.fetchOne(
                db,
                sql: """
                    SELECT c.id FROM change_set c JOIN change_field f ON f.change_set_id=c.id
                    WHERE f.object_kind='graphBundle' AND f.object_id=? AND c.undo_state='available'
                      AND c.message_key='graph.merge' ORDER BY c.seq DESC LIMIT 1
                    """, arguments: [String(id.dropFirst("entity:".count))]),
            let inverse = try undo(db, set: set, createdAt: createdAt, graphCreatedAt: stamp).recordedChangeSetID
        else { throw StoreError.conflict }
        return inverse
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
        guard states.count == sets.count, !states.contains(UndoState.tombstone.rawValue) else {
            try db.execute(sql: "UPDATE change_set SET undo_state='tombstone' WHERE id=?", arguments: [set])
            return UndoResult(changeSetID: set, state: .tombstone, keptFields: [], recordedChangeSetID: nil)
        }
        var inverses: [String] = []
        var kept: [String] = []
        for id in sets.reversed() {
            let result = try ChangeJournal.undo(
                db, changeSetID: id, createdAt: createdAt, graphCreatedAt: graphCreatedAt)
            kept += result.keptFields
            if let inverse = result.recordedChangeSetID { inverses.append(inverse) }
        }
        try db.execute(sql: "UPDATE change_set SET undo_state='undone' WHERE id=?", arguments: [set])
        guard !inverses.isEmpty else {
            return UndoResult(changeSetID: set, state: .undone, keptFields: kept, recordedChangeSetID: nil)
        }
        let opposite = [
            "graph.merge": "graph.separate", "graph.separate": "graph.merge",
        ]
        let message: String = row["message_key"]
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
