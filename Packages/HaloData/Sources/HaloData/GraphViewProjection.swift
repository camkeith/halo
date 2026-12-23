import GRDB
import HaloCore

public struct GraphViewProjectionCursor: Sendable {
    fileprivate let scope: GraphEvidenceScope
    fileprivate let time: GraphTimeFilter
    fileprivate let generation: VaultExportGeneration
    fileprivate let evidenceID: String
}

public struct GraphViewProjectionPage: Sendable {
    public let generation: VaultExportGeneration
    /// One row per eligible proof. Several rows can share an edge ID.
    public let rows: [GraphNeighbor]
    /// An empty page can have a continuation when a batch contains no eligible proofs.
    public let next: GraphViewProjectionCursor?
}

extension LocalStore {
    public func graphViewProjection(
        scope: GraphEvidenceScope, time: GraphTimeFilter, after cursor: GraphViewProjectionCursor? = nil,
        limit: Int = 64
    ) async throws -> GraphViewProjectionPage {
        try Task.checkCancellation()
        let generation = try await vaultExportGeneration()
        if let cursor, cursor.generation != generation || cursor.scope != scope || cursor.time != time {
            throw StoreError.conflict
        }
        let (rows, next) = try await read { db in
            try GraphViewProjectionPage.read(
                db, scope: scope, time: time, after: cursor?.evidenceID, limit: min(64, max(1, limit)))
        }
        try Task.checkCancellation()
        guard try await vaultExportGeneration() == generation else { throw StoreError.conflict }
        try Task.checkCancellation()
        return GraphViewProjectionPage(
            generation: generation, rows: rows,
            next: next.map {
                GraphViewProjectionCursor(scope: scope, time: time, generation: generation, evidenceID: $0)
            })
    }
}

extension GraphViewProjectionPage {
    fileprivate static func read(
        _ db: Database, scope: GraphEvidenceScope, time: GraphTimeFilter, after: String?, limit: Int
    ) throws -> ([GraphNeighbor], String?) {
        let scanLimit = 64
        // Limit the indexed proof scan before joining and checking eligibility. Filtering first
        // could scan the whole table on a single read when the scope is narrow. Only proofs from the
        // calendar are skipped first: a busy one has more of them than notes and meetings together.
        let calendar = scope.relationScopes.contains(GraphAttendance.scope)
        let candidates = try Row.fetchAll(
            db.cachedStatement(
                sql: """
                    SELECT proof.id AS evidence_id,e.id,e.src_key,e.dst_key,e.layer,e.type,e.status,e.scope_key,e.basis
                    FROM (
                        SELECT id,edge_id FROM edge_evidence
                        WHERE id>? AND (? OR episode_kind<>'calendar') ORDER BY id LIMIT ?
                    ) proof JOIN edge e ON e.id=proof.edge_id ORDER BY proof.id
                    """), arguments: [after ?? "", calendar, scanLimit + 1])
        var rows: [GraphNeighbor] = []
        var scanned = after
        let mentionNames = GraphMentionValidation.ReadNames()
        for (index, candidate) in candidates.enumerated() {
            try Task.checkCancellation()
            if index == scanLimit || rows.count == limit { return (rows, scanned) }
            let evidenceID: String = candidate["evidence_id"]
            scanned = evidenceID
            let sourceID: String = candidate["src_key"]
            guard let targetID: String = candidate["dst_key"], sourceID != targetID,
                (candidate["scope_key"] as String?).map(scope.relationScopes.contains) != false,
                let layer = GraphNeighbor.Layer(rawValue: candidate["layer"]),
                let predicate = GraphNeighbor.Predicate(stored: candidate["type"]),
                let status = GraphNeighbor.Status(rawValue: candidate["status"]),
                let evidence = try GraphEvidenceReader.location(
                    db, id: evidenceID, scope: scope, time: time, mentionNames: mentionNames),
                let source = try GraphNeighborReader.node(db, id: sourceID, scope: scope, time: time),
                let target = try GraphNeighborReader.node(db, id: targetID, scope: scope, time: time)
            else { continue }
            rows.append(
                GraphNeighbor(
                    id: candidate["id"], source: source, target: target, layer: layer, predicate: predicate,
                    status: status, evidenceID: evidenceID, evidenceKind: evidence.source.kind,
                    observedAt: evidence.observedAt, time: evidence.time,
                    taint: TaintRuns.maximum(evidence.taint, TaintRuns.maximum(source.taint, target.taint)),
                    attendance: GraphNeighbor.attendance(candidate["basis"], kind: evidence.source.kind)))
        }
        return (rows, nil)
    }
}
