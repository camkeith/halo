import Foundation
import GRDB
import HaloCore

public struct GraphOwnerAlias: Equatable, Identifiable, Sendable {
    public let id: String
    public let ownerID: String
    public let spelling: String
    public let revision: String
}

extension LocalStore {
    /// Owner names only. This never confirms an address or grants recipient authority.
    public func confirmGraphAlias(_ spelling: String, for owner: GraphOwnerIdentity, at time: Date) async throws
        -> GraphOwnerAlias
    {
        let name = try GraphIdentityJournal.validatedName(spelling)
        guard !GraphResolver.nameKey(name).isEmpty else { throw StoreError.invalidText }
        let alias = GraphOwnerAlias(id: UUID().uuidString, ownerID: owner.id, spelling: name, revision: "")
        return try await exclusive {
            try await self.write { db in
                let edit = try GraphAliasJournal.apply(
                    db, owner: owner, alias: alias, active: true,
                    stamp: StoreTime.retrievalStamp(from: time))
                try GraphWorkPriority.raise(db, matching: [name])
                return edit
            }
        }
    }

    public func removeGraphAlias(_ alias: GraphOwnerAlias, from owner: GraphOwnerIdentity, at time: Date) async throws
        -> String
    {
        try await exclusiveWithGraphWithdrawal {
            try await self.write { db in
                try GraphAliasJournal.apply(
                    db, owner: owner, alias: alias, active: false,
                    stamp: StoreTime.retrievalStamp(from: time)
                ).revision
            }
        }
    }

    public func graphAliases(for ids: Set<String>, scope: GraphEvidenceScope, time: GraphTimeFilter) async throws
        -> [GraphOwnerAlias]
    {
        guard scope.ownerIdentities, !ids.isEmpty else { return [] }
        let instant: Date? = if case .asOf(let date) = time { date } else { nil }
        guard let presentation = await graphPresentationFence.presentationID else { throw StoreError.conflict }
        let generation = try await vaultExportGeneration()
        let aliases = try await read { db -> [GraphOwnerAlias] in
            guard try db.tableExists("graph_alias_revision"),
                try Int.fetchOne(db, sql: "SELECT 1 FROM graph_alias_revision LIMIT 1") != nil
            else { return [] }
            let keys = String(decoding: try JSONEncoder().encode(ids), as: UTF8.self)
            // Only resolve identity state for scoped nodes that have alias history.
            let candidates = try String.fetchCursor(
                db,
                sql: """
                    SELECT e.node_key FROM entity e WHERE e.node_key IN (SELECT value FROM json_each(?))
                        AND EXISTS (SELECT 1 FROM graph_alias_revision a WHERE a.entity_id=e.id)
                    ORDER BY e.node_key
                    """, arguments: [keys])
            var result = [GraphOwnerAlias]()
            while let id = try candidates.next() {
                try Task.checkCancellation()
                guard let owner = try GraphIdentityJournal.visibleOwner(db, nodeKey: id, asOf: instant),
                    let node = try GraphNeighborReader.node(db, id: id, scope: scope, time: time),
                    node.title == owner.displayName, node.kind.rawValue == owner.kind.rawValue
                else { continue }
                result += try GraphAliasJournal.visible(db, id: id, time: time)
            }
            return result
        }
        guard try await vaultExportGeneration() == generation,
            await graphPresentationFence.presentationID == presentation
        else { throw StoreError.conflict }
        try Task.checkCancellation()
        return aliases
    }
}

enum GraphAliasJournal {
    static let objectKind = "graphAlias"

    private static let revisions = """
        SELECT r.*,e.node_key,c.seq,c.created_at FROM graph_alias_revision r
        JOIN entity e ON e.id=r.entity_id AND e.lineage_id=r.lineage_id
        JOIN change_set c ON c.id=r.change_id WHERE c.undo_state<>'tombstone'
        """

    private static func alias(_ row: Row) -> GraphOwnerAlias {
        GraphOwnerAlias(
            id: row["alias_id"], ownerID: row["node_key"], spelling: row["spelling"],
            revision: row["change_id"])
    }

    static func visible(_ db: Database, id: String, time: GraphTimeFilter) throws -> [GraphOwnerAlias] {
        if case .during(let range?) = time {
            guard range.start < range.end else { return [] }
            let start = StoreTime.retrievalStamp(from: range.start, rounding: .down)
            let end = StoreTime.retrievalStamp(from: range.end, rounding: .up)
            return try Row.fetchAll(
                db,
                sql: """
                    WITH history AS (
                        SELECT *,lead(created_at) OVER (PARTITION BY alias_id ORDER BY seq) AS ended
                        FROM (\(revisions) AND e.node_key=?1)
                    ),
                    owner_history AS (
                        SELECT r.status,c.undo_state,c.created_at AS started,
                               lead(c.created_at) OVER (ORDER BY c.seq) AS ended
                        FROM graph_identity_revision r
                        JOIN change_set c ON c.id=r.change_id
                        JOIN entity e ON e.id=r.entity_id AND e.lineage_id=r.lineage_id
                        WHERE e.node_key=?1 AND r.operation='status'
                    ),
                    ranked AS (
                        SELECT *,row_number() OVER (PARTITION BY lookup_key ORDER BY seq DESC) AS rank
                        FROM history h WHERE h.active=1 AND EXISTS (
                            SELECT 1 FROM owner_history o
                            WHERE o.status='active' AND o.undo_state<>'tombstone'
                                AND max(o.started,h.created_at)<?3
                                AND (o.ended IS NULL OR (max(o.started,h.created_at)<o.ended AND ?2<o.ended))
                                AND (h.ended IS NULL OR (max(o.started,h.created_at)<h.ended AND ?2<h.ended))
                        )
                    )
                    SELECT * FROM ranked WHERE rank=1 ORDER BY lookup_key
                    """, arguments: [id, start, end]
            ).map(alias)
        }
        let cutoff: String? =
            if case .asOf(let date) = time { StoreTime.retrievalStamp(from: date, rounding: .down) } else { nil }
        return try Row.fetchAll(
            db,
            sql: """
                WITH eligible AS (\(revisions) AND e.node_key=?1 AND (?2 IS NULL OR c.created_at<=?2)),
                ranked AS (SELECT *,row_number() OVER (PARTITION BY lookup_key ORDER BY seq DESC) AS rank FROM eligible)
                SELECT * FROM ranked WHERE rank=1 AND active=1 ORDER BY lookup_key
                """, arguments: [id, cutoff]
        ).map(alias)
    }

    /// Every alias active at one instant, for matching text. Owner visibility is the caller's check.
    static func active(_ db: Database, asOf instant: Date?) throws -> [GraphOwnerAlias] {
        guard try db.tableExists("graph_alias_revision") else { return [] }
        let cutoff = instant.map { StoreTime.retrievalStamp(from: $0, rounding: .down) }
        return try Row.fetchAll(
            db,
            sql: """
                WITH eligible AS (\(revisions) AND (?1 IS NULL OR c.created_at<=?1)),
                ranked AS (
                    SELECT *,row_number() OVER (PARTITION BY entity_id,lookup_key ORDER BY seq DESC) AS rank
                    FROM eligible
                )
                SELECT * FROM ranked WHERE rank=1 AND active=1 ORDER BY node_key,lookup_key
                """, arguments: [cutoff]
        ).map(alias)
    }

    static func apply(
        _ db: Database, owner: GraphOwnerIdentity, alias value: GraphOwnerAlias, active: Bool,
        stamp: String
    ) throws -> GraphOwnerAlias {
        guard owner.id == value.ownerID,
            try GraphIdentityJournal.endpointMember(
                db, key: owner.id, kind: owner.kind, expected: owner,
                stamp: stamp) != nil
        else { throw StoreError.conflict }
        let key = GraphResolver.nameKey(value.spelling)
        let head = try Row.fetchOne(
            db,
            sql: revisions + " AND e.node_key=? AND r.lookup_key=? ORDER BY c.seq DESC LIMIT 1",
            arguments: [owner.id, key])
        if let head {
            guard (head["active"] as Bool) != active, (head["created_at"] as String) <= stamp,
                active ? value.revision.isEmpty : alias(head) == value
            else { throw StoreError.conflict }
        } else if !value.revision.isEmpty || !active {
            throw StoreError.conflict
        }
        let id = head.map { alias($0).id } ?? value.id
        return try record(
            db, owner: owner, id: id, before: head.map(state),
            after: State(revision: UUID().uuidString, spelling: value.spelling, active: active), stamp: stamp)
    }

    static func add(_ db: Database, _ spelling: String, to owner: GraphOwnerIdentity, stamp: String) throws -> String {
        try apply(
            db, owner: owner,
            alias: GraphOwnerAlias(id: UUID().uuidString, ownerID: owner.id, spelling: spelling, revision: ""),
            active: true, stamp: stamp
        ).revision
    }

    // Undo restores the logical state. Direct editor operations still compare the physical change ID.
    private struct State: Codable, Equatable {
        let revision: String
        let spelling: String
        let active: Bool
    }

    private static func state(_ row: Row) -> State {
        State(revision: row["logical_revision"], spelling: row["spelling"], active: row["active"])
    }

    private static func record(
        _ db: Database, owner: GraphOwnerIdentity, id: String, before: State?,
        after: State, stamp: String
    ) throws -> GraphOwnerAlias {
        func encode(_ state: State) throws -> String {
            String(decoding: try JSONEncoder().encode(state), as: UTF8.self)
        }
        let set = try ChangeJournal.insertSet(
            db,
            refs: "[{\"kind\":\"\(objectKind)\",\"id\":\"\(id)\"}]", author: .owner, turnID: nil,
            messageKey: "graph.alias.edit", createdAt: stamp,
            fields: [
                ChangeJournal.Field(
                    kind: objectKind, objectID: id, name: "alias",
                    beforeValue: try before.map(encode), afterValue: try encode(after))
            ])
        try db.execute(
            sql: """
                INSERT INTO graph_alias_revision(change_id,logical_revision,alias_id,entity_id,lineage_id,
                                                 spelling,lookup_key,active)
                SELECT ?,?,?,id,lineage_id,?,?,? FROM entity WHERE node_key=?
                """,
            arguments: [
                set, after.revision, id, after.spelling, GraphResolver.nameKey(after.spelling),
                after.active, owner.id,
            ])
        if after.active {
            try db.execute(
                sql: """
                    INSERT INTO entity_alias(id,entity_id,kind,spelling,lookup_key,scope,confirmed,lineage_id)
                    SELECT alias_id,entity_id,'alias',spelling,lookup_key,'owner',1,lineage_id
                    FROM graph_alias_revision WHERE change_id=?
                    """, arguments: [set])
        } else {
            try db.execute(sql: "DELETE FROM entity_alias WHERE id=?", arguments: [id])
            guard db.changesCount == 1 else { throw StoreError.conflict }
        }
        return GraphOwnerAlias(id: id, ownerID: owner.id, spelling: after.spelling, revision: set)
    }

    static func undo(_ db: Database, set: String, stamp: String) throws -> UndoResult {
        guard let row = try Row.fetchOne(db, sql: revisions + " AND r.change_id=?", arguments: [set])
        else { throw StoreError.invalidJournal }
        let value = alias(row)
        let expected = state(row)
        var inverse: String?
        if let owner = try GraphIdentityJournal.visibleOwner(db, nodeKey: value.ownerID, asOf: nil),
            let head = try Row.fetchOne(
                db,
                sql: revisions + " AND e.node_key=? AND r.alias_id=? ORDER BY c.seq DESC LIMIT 1",
                arguments: [owner.id, value.id]), state(head) == expected
        {
            guard (head["created_at"] as String) <= stamp,
                try GraphIdentityJournal.endpointMember(
                    db, key: owner.id, kind: owner.kind, expected: owner,
                    stamp: stamp) != nil
            else { throw StoreError.conflict }
            guard
                let field = try Row.fetchOne(
                    db,
                    sql: """
                        SELECT before_value,after_value FROM change_field
                        WHERE change_set_id=? AND object_kind=? AND object_id=? AND field_name='alias'
                        """, arguments: [set, objectKind, value.id]),
                let encoded: String = field["after_value"],
                try JSONDecoder().decode(State.self, from: Data(encoded.utf8)) == expected
            else { throw StoreError.invalidJournal }
            let before: String? = field["before_value"]
            let previous =
                try before.map { try JSONDecoder().decode(State.self, from: Data($0.utf8)) }
                ?? State(revision: UUID().uuidString, spelling: expected.spelling, active: false)
            guard previous.active != expected.active,
                GraphResolver.nameKey(previous.spelling) == GraphResolver.nameKey(expected.spelling)
            else { throw StoreError.invalidJournal }
            inverse = try record(db, owner: owner, id: value.id, before: expected, after: previous, stamp: stamp)
                .revision
        }
        try db.execute(sql: "UPDATE change_set SET undo_state='undone' WHERE id=?", arguments: [set])
        return UndoResult(
            changeSetID: set, state: .undone, keptFields: inverse == nil ? ["alias"] : [],
            recordedChangeSetID: inverse)
    }
}
