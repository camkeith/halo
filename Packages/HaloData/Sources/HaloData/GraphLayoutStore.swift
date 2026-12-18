import Foundation
import GRDB
import HaloCore
import os

public enum GraphLayoutKind: String, Sendable {
    case web, strata
}

public struct GraphLayoutAccess: Sendable {
    let scope: GraphEvidenceScope
    let time: GraphTimeFilter
    let generation: VaultExportGeneration
    let presentationID: UUID

    public init(
        scope: GraphEvidenceScope, time: GraphTimeFilter, generation: VaultExportGeneration, presentationID: UUID
    ) {
        self.scope = scope
        self.time = time
        self.generation = generation
        self.presentationID = presentationID
    }

    func requireNode(_ db: Database, id: String) throws {
        guard try GraphNeighborReader.node(db, id: id, scope: scope, time: time) != nil else {
            throw StoreError.conflict
        }
    }
}

public struct GraphLayoutPosition: Equatable, Sendable {
    public let id: String
    public let x: Double
    public let y: Double?
    public let pinned: Bool

    public init(id: String, x: Double, y: Double?, pinned: Bool) {
        self.id = id
        self.x = x
        self.y = y
        self.pinned = pinned
    }

    fileprivate func validate(_ layout: GraphLayoutKind) throws {
        guard abs(x) <= 1e9, abs(y ?? 0) <= 1e9, (layout == .web) == (y != nil) else {
            throw StoreError.conflict
        }
    }
}

extension LocalStore {
    public func graphLayout(_ layout: GraphLayoutKind, ids: Set<String>, access: GraphLayoutAccess) async throws
        -> [GraphLayoutPosition]
    {
        try Task.checkCancellation()
        guard ids.count <= 64, await graphPresentationFence.presentationID == access.presentationID,
            try await vaultExportGeneration() == access.generation
        else { throw StoreError.conflict }
        let result = try await read { db in
            try ids.sorted().compactMap { id -> GraphLayoutPosition? in
                guard
                    let row = try Row.fetchOne(
                        db, sql: "SELECT x,y,pinned FROM graph_layout WHERE node_key=? AND layout=?",
                        arguments: [id, layout.rawValue])
                else { return nil }
                try access.requireNode(db, id: id)
                return GraphLayoutPosition(id: id, x: row["x"], y: row["y"], pinned: row["pinned"])
            }
        }
        guard try await vaultExportGeneration() == access.generation,
            await graphPresentationFence.presentationID == access.presentationID
        else { throw StoreError.conflict }
        try Task.checkCancellation()
        return result
    }

    public func checkpointGraphLayout(
        _ layout: GraphLayoutKind, positions: [GraphLayoutPosition], access: GraphLayoutAccess
    ) async throws -> VaultExportGeneration {
        guard positions.count <= 64 else { throw StoreError.conflict }
        return try await layoutTransaction(access) { db in
            for position in positions where !position.pinned {
                try position.validate(layout)
                try access.requireNode(db, id: position.id)
                try db.execute(
                    sql: """
                        INSERT INTO graph_layout(node_key,layout,id,pin_revision,x,y,pinned)
                        VALUES (?,?,?,?,?,?,0)
                        ON CONFLICT(node_key,layout) DO UPDATE SET x=excluded.x,y=excluded.y
                        WHERE pinned=0 AND (x IS NOT excluded.x OR y IS NOT excluded.y)
                        """,
                    arguments: [
                        position.id, layout.rawValue, UUID().uuidString, UUID().uuidString, position.x, position.y,
                    ])
            }
        }.generation
    }

    public func setGraphPin(
        _ layout: GraphLayoutKind, position: GraphLayoutPosition, access: GraphLayoutAccess, at time: Date
    ) async throws -> (changeSetID: String, generation: VaultExportGeneration) {
        try position.validate(layout)
        let result = try await layoutTransaction(access) { db in
            try access.requireNode(db, id: position.id)
            return try GraphPinJournal.apply(
                db, layout: layout, position: position, stamp: StoreTime.string(from: time))
        }
        return (result.value, result.generation)
    }

    // Sample on the writer inside the same transaction, including the post-write generation.
    private func layoutTransaction<T: Sendable>(
        _ access: GraphLayoutAccess, body: @Sendable (Database) throws -> T
    ) async throws -> (value: T, generation: VaultExportGeneration) {
        try await exclusive {
            try Task.checkCancellation()
            guard await graphPresentationFence.presentationID == access.presentationID else {
                throw StoreError.conflict
            }
            let session = vaultExportSession
            let cancelled = OSAllocatedUnfairLock(initialState: false)
            return try await withTaskCancellationHandler {
                try await self.write { db in
                    if cancelled.withLock({ $0 }) { throw CancellationError() }
                    guard try VaultExportGeneration(db, session: session) == access.generation else {
                        throw StoreError.conflict
                    }
                    let value = try body(db)
                    let generation = try VaultExportGeneration(db, session: session)
                    if cancelled.withLock({ $0 }) { throw CancellationError() }
                    return (value, generation)
                }
            } onCancel: {
                cancelled.withLock { $0 = true }
            }
        }
    }
}

enum GraphPinJournal {
    static let objectKind = "graphPin"

    // Only explicit edits change this logical revision. A settled unpinned position
    // can move between an unpin and its Undo without obscuring that edit.
    private struct State: Codable, Equatable {
        let revision: String
        let x: Double
        let y: Double?
        let pinned: Bool

        init(_ row: Row) {
            revision = row["pin_revision"]
            x = row["x"]
            y = row["y"]
            pinned = row["pinned"]
        }

        init(_ position: GraphLayoutPosition) {
            revision = UUID().uuidString
            x = position.x
            y = position.y
            pinned = position.pinned
        }

        func encoded() throws -> String {
            String(decoding: try JSONEncoder().encode(self), as: UTF8.self)
        }
    }

    static func apply(_ db: Database, layout: GraphLayoutKind, position: GraphLayoutPosition, stamp: String) throws
        -> String
    {
        if position.pinned {
            try db.execute(
                sql: """
                    INSERT INTO graph_layout(node_key,layout,id,pin_revision,x,y,pinned)
                    VALUES (?,?,?,?,?,?,0) ON CONFLICT(node_key,layout) DO NOTHING
                    """,
                arguments: [position.id, layout.rawValue, UUID().uuidString, UUID().uuidString, position.x, position.y])
        }
        guard
            let row = try Row.fetchOne(
                db, sql: "SELECT * FROM graph_layout WHERE node_key=? AND layout=?",
                arguments: [position.id, layout.rawValue])
        else { throw StoreError.conflict }
        let before = State(row)
        guard
            before.pinned != position.pinned
                || (position.pinned && (before.x != position.x || before.y != position.y))
        else { throw StoreError.conflict }
        return try record(db, id: row["id"], before: before, after: State(position), stamp: stamp)
    }

    private static func record(
        _ db: Database, id: String, before: State, after: State, stamp: String
    ) throws -> String {
        try db.execute(
            sql: "UPDATE graph_layout SET x=?,y=?,pinned=?,pin_revision=? WHERE id=? AND pin_revision=?",
            arguments: [after.x, after.y, after.pinned, after.revision, id, before.revision])
        guard db.changesCount == 1 else { throw StoreError.conflict }
        return try ChangeJournal.insertSet(
            db, refs: "[{\"kind\":\"\(objectKind)\",\"id\":\"\(id)\"}]", author: .owner, turnID: nil,
            messageKey: after.pinned ? "graph.pin" : "graph.unpin", createdAt: stamp,
            fields: [
                ChangeJournal.Field(
                    kind: objectKind, objectID: id, name: "pin",
                    beforeValue: try before.encoded(), afterValue: try after.encoded())
            ])
    }

    static func undo(_ db: Database, set: String, stamp: String) throws -> UndoResult {
        guard
            let row = try Row.fetchOne(
                db,
                sql: """
                    SELECT l.*,f.before_value,f.after_value FROM graph_layout l JOIN change_field f ON l.id=f.object_id
                    WHERE f.change_set_id=? AND f.object_kind=? AND f.field_name='pin'
                    """, arguments: [set, objectKind]),
            let old: String = row["before_value"], let new: String = row["after_value"]
        else { throw StoreError.invalidJournal }
        let before = try JSONDecoder().decode(State.self, from: Data(old.utf8))
        let expected = try JSONDecoder().decode(State.self, from: Data(new.utf8))
        let current = State(row)
        var inverse: String?
        if current.revision == expected.revision, current.pinned == expected.pinned,
            !current.pinned || current == expected
        {
            inverse = try record(db, id: row["id"], before: current, after: before, stamp: stamp)
        }
        try db.execute(sql: "UPDATE change_set SET undo_state='undone' WHERE id=?", arguments: [set])
        return UndoResult(
            changeSetID: set, state: .undone, keptFields: inverse == nil ? ["pin"] : [], recordedChangeSetID: inverse)
    }
}
