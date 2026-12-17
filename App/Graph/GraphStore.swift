import Foundation
import HaloCore
import HaloData

nonisolated struct GraphSnapshot: Sendable {
    struct Edge: Sendable {
        let id: String
        let source: Int
        let target: Int
        let layer: GraphNeighbor.Layer
        let predicate: GraphNeighbor.Predicate
        let status: GraphNeighbor.Status
    }

    struct Proof: Sendable {
        let id: String
        let edge: Int
        let time: GraphEvidenceTime
        let taint: TaintLabel

        fileprivate var start: Date {
            switch time {
            case .point(let start), .interval(let start, _): start
            }
        }
    }

    struct Visibility: Sendable {
        let nodes: [Bool]
        let edges: [Bool]
    }

    let generation: VaultExportGeneration
    let time: GraphTimeFilter
    let nodes: [GraphNodeSummary]
    let edges: [Edge]
    /// Ordered by start, then proof ID. The complete interval remains on each proof.
    let proofs: [Proof]
    private let offsets: [Int]
    private let incident: [Int]

    func incidentEdges(at node: Int) -> ArraySlice<Int> {
        incident[offsets[node]..<offsets[node + 1]]
    }

    /// Masks retained evidence only. A commit still needs a projection for the exact time and source scope.
    func preview(_ filter: GraphTimeFilter) -> Visibility {
        let end: Date? =
            switch filter {
            case .during(let range): range?.end
            case .asOf(let instant): instant
            }
        var visibleNodes = [Bool](repeating: false, count: nodes.count)
        var visibleEdges = [Bool](repeating: false, count: edges.count)
        for proof in proofs {
            if let end, proof.start > end { break }
            guard !visibleEdges[proof.edge], filter.includes(proof.time) else { continue }
            let edge = edges[proof.edge]
            visibleEdges[proof.edge] = true
            visibleNodes[edge.source] = true
            visibleNodes[edge.target] = true
        }
        return Visibility(nodes: visibleNodes, edges: visibleEdges)
    }

    fileprivate struct Builder {
        private var nodes: [GraphNodeSummary] = []
        private var edges: [Edge] = []
        private var proofs: [Proof] = []
        private var nodeIndices: [String: Int] = [:]
        private var edgeIndices: [String: Int] = [:]

        mutating func append(_ rows: [GraphNeighbor]) {
            for row in rows {
                let edge: Int
                if let existing = edgeIndices[row.id] {
                    edge = existing
                } else {
                    edge = edges.count
                    let source = index(row.source)
                    let target = index(row.target)
                    edgeIndices[row.id] = edge
                    edges.append(
                        Edge(
                            id: row.id, source: source, target: target, layer: row.layer,
                            predicate: row.predicate, status: row.status))
                }
                proofs.append(Proof(id: row.evidenceID, edge: edge, time: row.time, taint: row.taint))
            }
        }

        private mutating func index(_ node: GraphNodeSummary) -> Int {
            if let existing = nodeIndices[node.id] { return existing }
            let index = nodes.count
            nodeIndices[node.id] = index
            nodes.append(node)
            return index
        }

        mutating func finish(generation: VaultExportGeneration, time: GraphTimeFilter) throws -> GraphSnapshot {
            try Task.checkCancellation()
            var comparisons = 0
            try proofs.sort { left, right in
                comparisons += 1
                if comparisons.isMultiple(of: 4096) { try Task.checkCancellation() }
                return (left.start, left.id) < (right.start, right.id)
            }
            var offsets = [Int](repeating: 0, count: nodes.count + 1)
            for (index, edge) in edges.enumerated() {
                if index.isMultiple(of: 1024) { try Task.checkCancellation() }
                offsets[edge.source + 1] += 1
                offsets[edge.target + 1] += 1
            }
            for index in nodes.indices {
                if index.isMultiple(of: 1024) { try Task.checkCancellation() }
                offsets[index + 1] += offsets[index]
            }
            var nextIndex = offsets
            var incident = [Int](repeating: 0, count: offsets[nodes.count])
            for (index, edge) in edges.enumerated() {
                if index.isMultiple(of: 1024) { try Task.checkCancellation() }
                incident[nextIndex[edge.source]] = index
                incident[nextIndex[edge.target]] = index
                nextIndex[edge.source] += 1
                nextIndex[edge.target] += 1
            }
            return GraphSnapshot(
                generation: generation, time: time, nodes: nodes, edges: edges, proofs: proofs,
                offsets: offsets, incident: incident)
        }
    }
}

actor GraphStore {
    private let store: LocalStore
    private var revision = UUID()

    init(store: LocalStore) {
        self.store = store
    }

    func invalidate() {
        revision = UUID()
    }

    func load(
        scope: GraphEvidenceScope, time: GraphTimeFilter,
        beforeValidation: (@Sendable () async throws -> Void)? = nil
    ) async throws -> GraphSnapshot {
        let request = revision
        try check(request)
        var builder = GraphSnapshot.Builder()
        var page = try await store.graphViewProjection(scope: scope, time: time)
        let generation = page.generation
        while true {
            try check(request)
            guard page.generation == generation else { throw StoreError.conflict }
            builder.append(page.rows)
            guard let next = page.next else { break }
            page = try await store.graphViewProjection(scope: scope, time: time, after: next)
        }
        let snapshot = try builder.finish(generation: generation, time: time)
        try await beforeValidation?()
        try check(request)
        let latest = try await store.vaultExportGeneration()
        try check(request)
        guard latest == generation else { throw StoreError.conflict }
        return snapshot
    }

    private func check(_ request: UUID) throws {
        try Task.checkCancellation()
        guard request == revision else { throw StoreError.conflict }
    }
}
