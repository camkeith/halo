import Foundation
import GRDB

public struct GraphOwnerIdentity: Equatable, Identifiable, Sendable {
    public enum Kind: String, Sendable {
        case person
        case company = "organization"
    }

    public let id: String
    public let kind: Kind
    public let displayName: String
    public let revision: String
}

public struct TrashedGraphIdentity: Equatable, Sendable {
    public let identity: GraphOwnerIdentity
    public let trashedAt: Date
    public var eraseAt: Date { trashedAt.addingTimeInterval(StoreTime.retentionSeconds) }
}

public struct GraphIdentityEdit: Equatable, Sendable {
    public let identity: GraphOwnerIdentity
    public let changeSetID: String
}

extension LocalStore {
    /// Records an identity explicitly created by the owner. Names need not be unique.
    public func createGraphIdentity(
        kind: GraphOwnerIdentity.Kind, displayName: String, at time: Date
    ) async throws -> GraphIdentityEdit {
        let name = try GraphIdentityJournal.validatedName(displayName)
        let stamp = StoreTime.retrievalStamp(from: time)
        return try await exclusive {
            try await self.write { db in
                let edit = try GraphIdentityJournal.create(db, kind: kind, name: name, stamp: stamp)
                try GraphWorkPriority.raise(db, matching: [name])
                return edit
            }
        }
    }

    /// Compare the revision shown by the editor before applying a name change.
    public func renameGraphIdentity(
        id: String, expectedRevision: String, to displayName: String, at time: Date
    ) async throws -> GraphIdentityEdit? {
        let name = try GraphIdentityJournal.validatedName(displayName)
        let stamp = StoreTime.retrievalStamp(from: time)
        return try await exclusive {
            try await self.write { db in
                let edit = try GraphIdentityJournal.rename(
                    db, nodeKey: id, expected: expectedRevision, name: name, stamp: stamp)
                if edit != nil { try GraphWorkPriority.raise(db, matching: [name]) }
                return edit
            }
        }
    }

    /// Keep the returned revision for an explicit restore.
    public func trashGraphIdentity(id: String, expectedRevision: String, at time: Date) async throws
        -> GraphIdentityEdit
    {
        try await setGraphIdentityVisibility(id: id, expectedRevision: expectedRevision, visible: false, at: time)
    }

    public func restoreGraphIdentity(id: String, expectedRevision: String, at time: Date) async throws
        -> GraphIdentityEdit
    {
        try await setGraphIdentityVisibility(id: id, expectedRevision: expectedRevision, visible: true, at: time)
    }

    private func setGraphIdentityVisibility(
        id: String, expectedRevision: String, visible: Bool, at time: Date
    ) async throws -> GraphIdentityEdit {
        let stamp = StoreTime.retrievalStamp(from: time)
        return try await exclusiveWithGraphWithdrawal(when: !visible) {
            try await self.write { db in
                try GraphIdentityJournal.setVisibility(
                    db, nodeKey: id, expected: expectedRevision, visible: visible, stamp: stamp)
            }
        }
    }

    public func trashedGraphIdentities() async throws -> [TrashedGraphIdentity] {
        guard let presentation = await graphPresentationFence.presentationID else { throw StoreError.conflict }
        let generation = try await vaultExportGeneration()
        let rows = try await read { db in try GraphIdentityJournal.trash(db) }
        guard try await vaultExportGeneration() == generation,
            await graphPresentationFence.presentationID == presentation
        else { throw StoreError.conflict }
        try Task.checkCancellation()
        return rows
    }

    public func deleteGraphIdentityNow(
        id: String, expectedRevision: String, onErase: (@MainActor @Sendable () -> Void)? = nil
    ) async throws {
        try await exclusiveWithGraphWithdrawal {
            try await self.write { db in
                try GraphIdentityJournal.erase(db, nodeKey: id, expected: expectedRevision)
            }
            await onErase?()
            try await self.requireFullTruncate()
        }
    }

    public func ownerGraphIdentity(id: String, asOf instant: Date? = nil) async throws -> GraphOwnerIdentity? {
        let generation = try await vaultExportGeneration()
        let identity = try await read { db in
            try GraphIdentityJournal.visibleOwner(db, nodeKey: id, asOf: instant)
        }
        try Task.checkCancellation()
        guard try await vaultExportGeneration() == generation else { throw StoreError.conflict }
        try Task.checkCancellation()
        return identity
    }
    public func observeOwnerGraphIdentity(id: String) throws -> AsyncThrowingStream<GraphOwnerIdentity?, Error> {
        try observeLibrary { db in try GraphIdentityJournal.visibleOwner(db, nodeKey: id, asOf: nil) }
    }
}

enum GraphIdentityJournal {
    static let objectKind = "graph_identity"
    private static let fieldName = "state"

    private struct State: Codable, Equatable {
        let name: String
        let revision: String
        let visible: Bool
        // Undo Create also hides an identity, but only explicit Trash carries a date.
        let trashedAt: String?
        /// The node key of the record the owner merged this one into. Older states have none.
        let mergedInto: String?

        init(
            name: String, revision: String = LocalStore.newID(), visible: Bool = true, trashedAt: String? = nil,
            mergedInto: String? = nil
        ) {
            self.mergedInto = mergedInto
            self.name = name
            self.revision = revision
            self.visible = visible
            self.trashedAt = trashedAt
        }
    }

    private struct Owner {
        let id: String
        let key: String
        let kind: GraphOwnerIdentity.Kind
        let lineage: String
        let member: String
        let state: State
        let stamp: String

        var trashEntry: TrashedGraphIdentity? {
            guard !state.visible, let date = state.trashedAt.flatMap({ StoreTime.retrievalDate(from: $0) })
            else { return nil }
            return TrashedGraphIdentity(identity: identity(state), trashedAt: date)
        }

        /// When the owner took it back with Undo right after adding it: hidden, but not in Trash and not merged.
        var takenBackAt: Date? {
            guard !state.visible, state.trashedAt == nil, state.mergedInto == nil else { return nil }
            return StoreTime.retrievalDate(from: stamp)
        }

        func identity(_ state: State) -> GraphOwnerIdentity {
            GraphOwnerIdentity(id: key, kind: kind, displayName: state.name, revision: state.revision)
        }
    }

    static func validatedName(_ input: String) throws -> String {
        let name = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= 160, name.utf8.count <= 1_024,
            !name.precomposedStringWithCompatibilityMapping.contains("@"),
            !name.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
        else { throw StoreError.invalidText }
        return name
    }

    static func create(_ db: Database, kind: GraphOwnerIdentity.Kind, name: String, stamp: String) throws
        -> GraphIdentityEdit
    {
        guard try db.tableExists("entity") else { throw StoreError.invalidJournal }
        let id = LocalStore.newID()
        let key = "entity:" + id
        let lineage = LocalStore.newID()
        let member = LocalStore.newID()
        let state = State(name: name)
        let set = try change(db, id: id, from: nil, to: state, message: "graph.identity.create", stamp: stamp)
        try db.execute(
            sql: """
                INSERT INTO graph_membership(id,kind,source_id,revision,scope,occurrence,observed_at,taint)
                VALUES (?1,'owner',?2,?3,'owner',?2,?4,'first-party')
                """, arguments: [member, id, set, stamp])
        try db.execute(sql: "INSERT INTO graph_lineage VALUES (?,?,0)", arguments: [lineage, member])
        try db.execute(
            sql: "INSERT INTO graph_node(key,kind,created_at) VALUES (?,?,?)",
            arguments: [key, kind.rawValue, stamp])
        try db.execute(
            sql: "INSERT INTO entity VALUES (?,?,?,?,?)", arguments: [id, key, kind.rawValue, name, lineage])
        try revision(db, set: set, id: id, lineage: lineage, state: state)
        return GraphIdentityEdit(
            identity: GraphOwnerIdentity(id: key, kind: kind, displayName: name, revision: state.revision),
            changeSetID: set)
    }

    static func rename(_ db: Database, nodeKey: String, expected: String, name: String, stamp: String) throws
        -> GraphIdentityEdit?
    {
        guard let owner = try owner(db, key: nodeKey), owner.state.visible,
            owner.state.revision == expected, stamp >= owner.stamp
        else { throw StoreError.conflict }
        guard name != owner.state.name else { return nil }
        let next = State(name: name)
        let set = try apply(db, owner: owner, next: next, message: "graph.identity.rename", stamp: stamp)
        return GraphIdentityEdit(identity: owner.identity(next), changeSetID: set)
    }

    static func setVisibility(_ db: Database, nodeKey: String, expected: String, visible: Bool, stamp: String) throws
        -> GraphIdentityEdit
    {
        guard let owner = try owner(db, key: nodeKey), owner.state.visible != visible,
            !visible || owner.trashEntry != nil,
            owner.state.revision == expected, stamp >= owner.stamp
        else { throw StoreError.conflict }
        let next = State(name: owner.state.name, visible: visible, trashedAt: visible ? nil : stamp)
        let message = visible ? "graph.identity.restore" : "graph.identity.trash"
        let set = try apply(db, owner: owner, next: next, message: message, stamp: stamp)
        return GraphIdentityEdit(identity: owner.identity(next), changeSetID: set)
    }

    static func trash(_ db: Database) throws -> [TrashedGraphIdentity] {
        try hidden(db).compactMap(\.trashEntry).sorted { $0.trashedAt > $1.trashedAt }
    }

    static func takenBack(_ db: Database) throws -> Set<String> {
        Set(try hidden(db).filter { $0.takenBackAt != nil }.map(\.id))
    }

    /// Due for erasure: in Trash since the cutoff, or taken back since then. Redo can bring back a record that was
    /// taken back, but nothing shows it, so it does not stay longer than Trash would keep it.
    static func expired(_ db: Database, cutoff: Date) throws -> [GraphOwnerIdentity] {
        try hidden(db).filter { owner in
            if let trashed = owner.trashEntry { return trashed.trashedAt <= cutoff }
            guard let date = owner.takenBackAt, date <= cutoff else { return false }
            return try merged(db, into: owner.key).isEmpty
        }.map { $0.identity($0.state) }
    }

    private static func hidden(_ db: Database) throws -> [Owner] {
        guard try db.tableExists("entity") else { return [] }
        let keys = try String.fetchAll(
            db,
            sql: """
                SELECT e.node_key FROM entity e JOIN graph_lineage l ON l.id=e.lineage_id
                JOIN graph_membership m ON m.id=l.primary_member
                WHERE m.kind='owner' AND m.source_id=e.id AND (
                    SELECT r.status FROM graph_identity_revision r JOIN change_set c ON c.id=r.change_id
                    WHERE r.entity_id=e.id AND r.lineage_id=l.id AND r.operation='status'
                    ORDER BY c.seq DESC LIMIT 1
                )='trashed'
                ORDER BY e.node_key
                """)
        return try keys.compactMap { try owner(db, key: $0) }.filter { !$0.state.visible }
    }

    static func purgeTrash(_ db: Database, expired: [GraphOwnerIdentity]? = nil) throws -> Int {
        let targets = try expired ?? trash(db).map(\.identity)
        var count = 0
        for target in targets {
            do {
                try db.inSavepoint {
                    try erase(db, nodeKey: target.id, expected: target.revision)
                    return .commit
                }
                count += 1
            } catch StoreError.conflict where expired != nil {
                // A stale or shared identity changes nothing. Leave it in Trash so maintenance
                // can still open the library and purge unrelated items. Explicit Empty Trash reports it.
                continue
            }
        }
        return count
    }

    static func erase(_ db: Database, nodeKey: String, expected: String) throws {
        guard let owner = try owner(db, key: nodeKey), owner.trashEntry != nil || owner.takenBackAt != nil,
            owner.state.revision == expected
        else { throw StoreError.conflict }
        try remove(db, owner)
    }

    /// Records merged into this one hold its other names, so they go with it. So does everything taken back that
    /// still spells one of its names: records the owner added and undid, and undone edits of other records.
    private static func remove(_ db: Database, _ owner: Owner) throws {
        let names = try names(db, id: owner.id)
        for record in try merged(db, into: owner.key) {
            if let other = try Self.owner(db, key: record.id) { try remove(db, other) }
        }
        try GraphLifecycle.removeOwner(db, id: owner.id, member: owner.member, names: names)
        try removeUndoneEdits(db) { names.contains(GraphResolver.nameKey($0.name)) }
        try removeUndoneEdits(db) { $0.mergedInto == owner.key }
        for other in try hidden(db) where other.takenBackAt != nil {
            // Removing one can remove another. One that still holds a merged record keeps that record's only way back.
            guard let other = try Self.owner(db, key: other.key), try merged(db, into: other.key).isEmpty,
                try !names.isDisjoint(with: Self.names(db, id: other.id))
            else { continue }
            try remove(db, other)
        }
    }

    /// Every name the record has or had, as lookup keys.
    private static func names(_ db: Database, id: String) throws -> Set<String> {
        let states = try Row.fetchAll(
            db, sql: "SELECT before_value,after_value FROM change_field WHERE object_kind=? AND object_id=?",
            arguments: [objectKind, id])
        var names = Set(
            try states.flatMap { try [decode($0["before_value"]), decode($0["after_value"])] }
                .compactMap { $0.map { GraphResolver.nameKey($0.name) } })
        if try db.tableExists("graph_alias_revision") {
            names.formUnion(
                try String.fetchAll(
                    db, sql: "SELECT lookup_key FROM graph_alias_revision WHERE entity_id=?", arguments: [id]))
        }
        return names
    }

    /// Another record that was renamed to this name, or merged into this record, and then put back, is exactly what
    /// it was before. The edits between hold the name or the identifier, so they go. A rename that was not undone
    /// stays: that name is part of the other record's own history.
    private static func removeUndoneEdits(_ db: Database, where matches: (State) -> Bool) throws {
        let edits = try Row.fetchAll(
            db,
            sql: """
                SELECT f.object_id,f.change_set_id,f.before_value,f.after_value
                FROM change_field f JOIN change_set c ON c.id=f.change_set_id
                WHERE f.object_kind=?1 AND f.field_name=?2 AND f.object_id IN (
                    SELECT u.object_id FROM change_field u JOIN change_set s ON s.id=u.change_set_id
                    WHERE u.object_kind=?1 AND s.undo_state='undone'
                      AND s.message_key IN ('graph.identity.rename','graph.identity.merge')
                ) ORDER BY f.object_id,c.seq
                """, arguments: [objectKind, fieldName])
        var removed = Set<String>()
        var run: (object: String, origin: State, sets: [String])?
        for edit in edits {
            let object: String = edit["object_id"]
            guard let before = try decode(edit["before_value"]), let after = try decode(edit["after_value"]) else {
                run = nil
                continue
            }
            if run?.object != object { run = nil }
            if run == nil, !matches(before), matches(after) { run = (object, before, []) }
            run?.sets.append(edit["change_set_id"])
            if let ended = run, !matches(after) {
                if after == ended.origin { removed.formUnion(ended.sets) }
                run = nil
            }
        }
        try GraphLifecycle.removeIdentityEdits(db, sets: removed)
    }

    static func merge(
        _ db: Database, _ other: GraphOwnerIdentity, into survivor: GraphOwnerIdentity, stamp: String
    ) throws -> String {
        guard let owner = try owner(db, key: other.id), owner.state.visible,
            owner.state.revision == other.revision, stamp >= owner.stamp
        else { throw StoreError.conflict }
        return try apply(
            db, owner: owner, next: State(name: owner.state.name, visible: false, mergedInto: survivor.id),
            message: "graph.identity.merge", stamp: stamp)
    }

    static func merged(_ db: Database, into key: String) throws -> [GraphMergedIdentity] {
        guard try db.tableExists("entity") else { return [] }
        let keys = try String.fetchAll(
            db,
            sql: """
                SELECT DISTINCT e.node_key FROM graph_identity_revision r JOIN entity e ON e.id=r.entity_id
                JOIN entity s ON s.id=r.other_id WHERE r.operation='merge' AND s.node_key=? ORDER BY e.node_key
                """, arguments: [key])
        return try keys.compactMap { candidate in
            guard let owner = try owner(db, key: candidate), owner.state.mergedInto == key,
                let date = StoreTime.retrievalDate(from: owner.stamp)
            else { return nil }
            return GraphMergedIdentity(id: candidate, displayName: owner.state.name, mergedAt: date)
        }
    }

    static func endpointMember(
        _ db: Database, key: String, kind: GraphOwnerIdentity.Kind, expected: GraphOwnerIdentity? = nil,
        stamp: String? = nil
    ) throws -> String? {
        guard let owner = try owner(db, key: key), owner.kind == kind, owner.state.visible,
            expected == nil || expected == owner.identity(owner.state),
            stamp.map({ $0 >= owner.stamp }) != false
        else { return nil }
        return owner.member
    }

    static func visibleOwner(_ db: Database, nodeKey: String, asOf instant: Date?) throws -> GraphOwnerIdentity? {
        guard let owner = try owner(db, key: nodeKey), owner.state.visible else { return nil }
        guard let instant else { return owner.identity(owner.state) }
        guard
            let row = try stateRow(
                db, id: owner.id, lineage: owner.lineage,
                before: StoreTime.retrievalStamp(from: instant, rounding: .down)),
            let state = try state(row), state.visible
        else { return nil }
        return owner.identity(state)
    }

    /// Whether taking this edit back merges a record that is still as the edit left it into one that is still shown.
    /// Edits of anything else do not matter here.
    static func canMergeAgain(_ db: Database, set: String) throws -> Bool {
        guard
            let field = try Row.fetchOne(
                db,
                sql: """
                    SELECT object_id,before_value,after_value FROM change_field
                    WHERE change_set_id=? AND object_kind=?
                    """, arguments: [set, objectKind]),
            let survivor = try decode(field["before_value"])?.mergedInto
        else { return true }
        return try owner(db, key: "entity:" + (field["object_id"] as String))?.state == decode(field["after_value"])
            && visibleOwner(db, nodeKey: survivor, asOf: nil) != nil
    }

    static func undo(_ db: Database, set: String, stamp: String) throws -> UndoResult {
        let fields = try Row.fetchAll(
            db,
            sql: """
                SELECT object_id,before_value,after_value FROM change_field
                WHERE change_set_id=? AND object_kind=? AND field_name=?
                """, arguments: [set, objectKind, fieldName])
        guard fields.count == 1, let field = fields.first,
            let expected = try decode(field["after_value"])
        else { throw StoreError.invalidJournal }
        let id: String = field["object_id"]
        let owner = try owner(db, key: "entity:" + id)
        var inverse: String?
        if let owner, owner.state == expected {
            guard stamp >= owner.stamp else { throw StoreError.conflict }
            let previous = try decode(field["before_value"]) ?? State(name: expected.name, visible: false)
            inverse = try apply(db, owner: owner, next: previous, message: "graph.identity.undo", stamp: stamp)
        }
        try db.execute(sql: "UPDATE change_set SET undo_state='undone' WHERE id=?", arguments: [set])
        return UndoResult(
            changeSetID: set, state: .undone, keptFields: inverse == nil ? [fieldName] : [],
            recordedChangeSetID: inverse)
    }

    private static let ownerOrigins = """
        SELECT e.id,e.node_key,e.kind,e.lineage_id,e.display_name,l.primary_member FROM entity e
        JOIN graph_lineage l ON l.id=e.lineage_id JOIN graph_membership m ON m.id=l.primary_member
        JOIN graph_identity_revision r ON r.change_id=m.revision AND r.entity_id=e.id AND r.lineage_id=l.id
        JOIN change_set c ON c.id=r.change_id
        WHERE m.kind='owner' AND m.source_id=e.id AND m.occurrence=e.id
          AND m.scope='owner' AND m.taint='first-party' AND r.operation='status' AND r.status='active'
          AND c.message_key='graph.identity.create' AND c.author='owner' AND c.undo_state<>'tombstone'
          AND NOT EXISTS (SELECT 1 FROM graph_dependency d WHERE d.lineage_id=l.id)
        """

    /// The same owner and visibility checks as visibleOwner, with revision heads selected in a batch.
    static func visibleOwners(
        _ db: Database, kind: GraphOwnerIdentity.Kind, asOf instant: Date?, mayProceed: () -> Bool
    ) throws
        -> [GraphOwnerIdentity]
    {
        guard mayProceed() else { throw CancellationError() }
        let cutoff = instant.map { StoreTime.retrievalStamp(from: $0, rounding: .down) }
        let rows = try Row.fetchCursor(
            db,
            sql: """
                WITH owners AS MATERIALIZED (\(ownerOrigins) AND e.kind=:ownerKind),
                revisions AS (
                    SELECT r.entity_id, MAX(c.seq) AS current_seq,
                           MAX(CASE WHEN c.created_at<=:cutoff THEN c.seq END) AS historical_seq
                    FROM graph_identity_revision r
                    JOIN owners o ON o.id=r.entity_id AND o.lineage_id=r.lineage_id
                    JOIN change_set c ON c.id=r.change_id
                    WHERE r.operation='status' GROUP BY r.entity_id
                )
                SELECT o.node_key,o.display_name,c.undo_state,r.status,f.after_value,
                       hc.undo_state AS historical_undo_state,hr.status AS historical_status,
                       hf.after_value AS historical_after_value
                FROM owners o JOIN revisions h ON h.entity_id=o.id
                JOIN change_set c ON c.seq=h.current_seq
                JOIN graph_identity_revision r ON r.change_id=c.id AND r.entity_id=o.id
                   AND r.lineage_id=o.lineage_id AND r.operation='status'
                LEFT JOIN change_field f ON f.change_set_id=c.id AND f.object_id=o.id
                   AND f.object_kind=:kind AND f.field_name=:field
                LEFT JOIN change_set hc ON hc.seq=h.historical_seq
                LEFT JOIN graph_identity_revision hr ON hr.change_id=hc.id AND hr.entity_id=o.id
                   AND hr.lineage_id=o.lineage_id AND hr.operation='status'
                LEFT JOIN change_field hf ON hf.change_set_id=hc.id AND hf.object_id=o.id
                   AND hf.object_kind=:kind AND hf.field_name=:field
                ORDER BY o.node_key
                """, arguments: ["cutoff": cutoff, "ownerKind": kind.rawValue, "kind": objectKind, "field": fieldName])
        var visible: [GraphOwnerIdentity] = []
        while let row = try rows.next() {
            guard mayProceed() else { throw CancellationError() }
            guard let current = try state(row), current.visible, current.name == row["display_name"] as String,
                let selected = try (instant == nil ? current : state(row, prefix: "historical_")), selected.visible
            else { continue }
            visible.append(
                GraphOwnerIdentity(
                    id: row["node_key"], kind: kind, displayName: selected.name, revision: selected.revision))
        }
        return visible
    }

    private static func owner(_ db: Database, key: String) throws -> Owner? {
        guard try db.tableExists("entity"),
            let row = try Row.fetchOne(db.cachedStatement(sql: "\(ownerOrigins) AND e.node_key=?"), arguments: [key]),
            let kind = GraphOwnerIdentity.Kind(rawValue: row["kind"])
        else { return nil }
        let id: String = row["id"]
        let lineage: String = row["lineage_id"]
        guard let entry = try stateRow(db, id: id, lineage: lineage, before: nil),
            let current = try state(entry), current.name == row["display_name"] as String
        else { return nil }
        return Owner(
            id: id, key: key, kind: kind, lineage: lineage, member: row["primary_member"], state: current,
            stamp: entry["created_at"])
    }

    private static func stateRow(_ db: Database, id: String, lineage: String, before: String?) throws -> Row? {
        try Row.fetchOne(
            db.cachedStatement(
                sql: """
                    SELECT c.created_at,c.undo_state,r.status,f.after_value
                    FROM graph_identity_revision r JOIN change_set c ON c.id=r.change_id
                    LEFT JOIN change_field f ON f.change_set_id=c.id AND f.object_id=r.entity_id
                      AND f.object_kind=?1 AND f.field_name=?2
                    WHERE r.entity_id=?3 AND r.lineage_id=?4 AND r.operation='status'
                      AND (?5 IS NULL OR c.created_at<=?5)
                    ORDER BY c.seq DESC LIMIT 1
                    """), arguments: [objectKind, fieldName, id, lineage, before])
    }

    private static func state(_ row: Row, prefix: String = "") throws -> State? {
        guard let undoState: String = row[prefix + "undo_state"], undoState != UndoState.tombstone.rawValue,
            let value = try decode(row[prefix + "after_value"]),
            (try? validatedName(value.name)) == value.name,
            status(value) == (row[prefix + "status"] as String?)
        else { return nil }
        return value
    }

    private static func apply(_ db: Database, owner: Owner, next: State, message: String, stamp: String) throws
        -> String
    {
        let set = try change(db, id: owner.id, from: owner.state, to: next, message: message, stamp: stamp)
        try revision(db, set: set, id: owner.id, lineage: owner.lineage, state: next)
        try db.execute(sql: "UPDATE entity SET display_name=? WHERE id=?", arguments: [next.name, owner.id])
        return set
    }

    private static func change(
        _ db: Database, id: String, from: State?, to: State, message: String, stamp: String
    ) throws -> String {
        let encoder = JSONEncoder()
        func value(_ state: State) throws -> String { String(decoding: try encoder.encode(state), as: UTF8.self) }
        return try ChangeJournal.insertSet(
            db, refs: "[{\"kind\":\"\(objectKind)\",\"id\":\"\(id)\"}]", author: .owner, turnID: nil,
            messageKey: message, createdAt: stamp,
            fields: [
                ChangeJournal.Field(
                    kind: objectKind, objectID: id, name: fieldName, beforeValue: try from.map(value),
                    afterValue: try value(to))
            ])
    }

    private static func revision(_ db: Database, set: String, id: String, lineage: String, state: State) throws {
        try db.execute(
            sql: "INSERT INTO graph_identity_revision VALUES (?,0,'status',?,NULL,?,?)",
            arguments: [set, id, status(state), lineage])
    }

    private static func status(_ state: State) -> String { state.visible ? "active" : "trashed" }

    private static func decode(_ value: String?) throws -> State? {
        guard let value else { return nil }
        return try JSONDecoder().decode(State.self, from: Data(value.utf8))
    }
}
