import Foundation
import HaloCore

public enum GraphEntityResult: Equatable, Sendable {
    case found(GraphNodeSummary)
    case ambiguous
    case unavailable
}

extension LocalStore {
    /// Resolves an exact normalized name among scoped owner identities at the current head or an As of instant.
    public func graphEntity(
        named name: String, kind: GraphNodeSummary.Kind, scope: GraphEvidenceScope,
        time: GraphTimeFilter
    ) async throws -> GraphEntityResult {
        guard scope.ownerIdentities, let ownerKind = GraphOwnerIdentity.Kind(rawValue: kind.rawValue),
            let name = try? GraphIdentityJournal.validatedName(name)
        else { return .unavailable }

        let instant: Date?
        switch time {
        case .during(nil): instant = nil
        case .asOf(let date): instant = date
        case .during(.some): return .unavailable
        }
        let nameKey = GraphResolver.nameKey(name)
        try Task.checkCancellation()
        let generation = try await vaultExportGeneration()
        let result = try await read { db -> GraphEntityResult in
            guard try db.tableExists("entity") else { return .unavailable }
            let owners = try GraphIdentityJournal.visibleOwners(db, kind: ownerKind, asOf: instant) {
                !Task.isCancelled
            }
            var match: GraphNodeSummary?
            for owner in owners {
                try Task.checkCancellation()
                guard GraphResolver.nameKey(owner.displayName) == nameKey,
                    let node = try GraphNeighborReader.node(db, id: owner.id, scope: scope, time: time),
                    node.kind == kind, node.title == owner.displayName
                else { continue }
                if match != nil { return .ambiguous }
                match = node
            }
            return match.map(GraphEntityResult.found) ?? .unavailable
        }
        try Task.checkCancellation()
        guard try await vaultExportGeneration() == generation else { throw StoreError.conflict }
        try Task.checkCancellation()
        return result
    }
}
