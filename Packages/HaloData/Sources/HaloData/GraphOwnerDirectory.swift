import Foundation
import GRDB

public struct GraphOwnerDirectoryCursor: Sendable {
    fileprivate let kind: GraphOwnerIdentity.Kind
    fileprivate let query: String
    fileprivate let generation: VaultExportGeneration
    fileprivate let name: String
    fileprivate let key: String
}

public struct GraphOwnerDirectoryPage: Sendable {
    public let entries: [GraphOwnerIdentity]
    public let next: GraphOwnerDirectoryCursor?
}

extension LocalStore {
    /// A cursor is valid only for the original query and unchanged library session.
    public func ownerGraphDirectory(
        kind: GraphOwnerIdentity.Kind, matching query: String = "", after cursor: GraphOwnerDirectoryCursor? = nil,
        limit: Int = 20
    ) async throws -> GraphOwnerDirectoryPage {
        try Task.checkCancellation()
        let generation = try await vaultExportGeneration()
        if let cursor,
            cursor.kind != kind || !cursor.query.utf8.elementsEqual(query.utf8) || cursor.generation != generation
        {
            throw StoreError.conflict
        }
        let count = min(20, max(1, limit))
        let page = try await read { db in
            let candidates = try Row.fetchAll(
                db,
                sql: """
                    SELECT e.node_key,swiftLowercaseString(e.display_name) AS sort_name
                    FROM entity e JOIN graph_lineage l ON l.id=e.lineage_id
                    JOIN graph_membership m ON m.id=l.primary_member
                    WHERE e.kind=? AND m.kind='owner' AND m.scope='owner' AND m.source_id=e.id
                      AND instr(swiftLowercaseString(e.display_name),swiftLowercaseString(?))>0
                      AND (swiftLowercaseString(e.display_name),e.node_key)>(?,?)
                    ORDER BY sort_name,e.node_key LIMIT 81
                    """, arguments: [kind.rawValue, query, cursor?.name ?? "", cursor?.key ?? ""])
            var entries: [GraphOwnerIdentity] = []
            var position = cursor
            // Bound journal validation even when many creations have been undone.
            for (index, row) in candidates.enumerated() {
                if index == 80 { return GraphOwnerDirectoryPage(entries: entries, next: position) }
                let key: String = row["node_key"]
                if let identity = try GraphIdentityJournal.visibleOwner(db, nodeKey: key, asOf: nil),
                    identity.kind == kind
                {
                    if entries.count == count { return GraphOwnerDirectoryPage(entries: entries, next: position) }
                    entries.append(identity)
                }
                position = GraphOwnerDirectoryCursor(
                    kind: kind, query: query, generation: generation, name: row["sort_name"], key: key)
            }
            return GraphOwnerDirectoryPage(entries: entries, next: nil)
        }
        try Task.checkCancellation()
        guard try await vaultExportGeneration() == generation else { throw StoreError.conflict }
        return page
    }

    public func observeOwnerGraphDirectoryChanges() throws -> AsyncThrowingStream<Int64, Error> {
        try observeLibrary { db in
            try Int64.fetchOne(
                db,
                sql: """
                    SELECT max(c.seq) FROM change_set c JOIN graph_identity_revision r ON r.change_id=c.id
                    JOIN graph_lineage l ON l.id=r.lineage_id JOIN graph_membership m ON m.id=l.primary_member
                    WHERE m.kind='owner' AND m.scope='owner' AND r.operation='status'
                    """) ?? 0
        }
    }
}
