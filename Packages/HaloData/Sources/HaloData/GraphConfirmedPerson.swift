import GRDB

public enum GraphConfirmedPerson: Equatable, Sendable {
    case confirmed(GraphOwnerIdentity)
    case ambiguous
    case unavailable
}

extension LocalStore {
    public func confirmedPerson(id: String) async throws -> GraphConfirmedPerson {
        guard let identity = try await ownerGraphIdentity(id: id), identity.kind == .person else {
            return .unavailable
        }
        return .confirmed(identity)
    }

    /// Resolves an exact normalized name against current owner-created People.
    public func confirmedPerson(name: String) async throws -> GraphConfirmedPerson {
        guard let name = try? GraphIdentityJournal.validatedName(name) else { return .unavailable }
        let nameKey = GraphResolver.nameKey(name)
        try Task.checkCancellation()
        let generation = try await vaultExportGeneration()
        let result = try await read { db -> GraphConfirmedPerson in
            guard try db.tableExists("entity") else { return .unavailable }
            let candidates = try Row.fetchCursor(
                db,
                sql: """
                    SELECT e.node_key,e.display_name
                    FROM entity e
                    JOIN graph_lineage l ON l.id=e.lineage_id
                    JOIN graph_membership m ON m.id=l.primary_member
                    WHERE e.kind='person' AND m.kind='owner' AND m.scope='owner' AND m.source_id=e.id
                    """)
            var confirmed: GraphOwnerIdentity?
            var scanned = 0
            while let row = try candidates.next() {
                if scanned.isMultiple(of: 64) { try Task.checkCancellation() }
                scanned += 1
                let name: String = row["display_name"]
                guard GraphResolver.nameKey(name) == nameKey,
                    let identity = try GraphIdentityJournal.visibleOwner(db, nodeKey: row["node_key"], asOf: nil)
                else { continue }
                if confirmed != nil { return .ambiguous }
                confirmed = identity
            }
            return confirmed.map(GraphConfirmedPerson.confirmed) ?? .unavailable
        }
        try Task.checkCancellation()
        guard try await vaultExportGeneration() == generation else { throw StoreError.conflict }
        try Task.checkCancellation()
        return result
    }
}
