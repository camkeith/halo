import Foundation
import HaloCore
import HaloData
import HaloUI

/// Nodes and positions share the snapshot's edge indices, independently of the list's sort order.
nonisolated struct GraphCanvasScene: Sendable {
    let presentationID: UUID
    let nodes: [GraphNodeSummary]
    let positions: [SIMD2<Double>]
    let edges: [GraphSnapshot.Edge]

    enum Layout: Hashable, Sendable { case strata, web }

    struct Pair: Hashable, Sendable {
        let source: String
        let target: String

        init(_ link: GraphLayout.Link) {
            source = link.source
            target = link.target
        }
    }

    struct Strata: Sendable {
        let pairs: Set<Pair>
        let bands: [String: GraphLayout.Band]
        let points: [String: SIMD2<Double>]
    }

    var strata: Strata? = nil

    @concurrent static func build(
        snapshot: GraphSnapshot, calendar: Calendar, presentationID: UUID, layout: Layout = .strata,
        previous: Strata? = nil, webPins: [String: SIMD2<Double>] = [:]
    ) async throws -> Self {
        try Task.checkCancellation()
        let links = try snapshot.edges.enumerated().map { index, edge in
            if index.isMultiple(of: 1024) { try Task.checkCancellation() }
            return GraphLayout.Link(snapshot.nodes[edge.source].id, snapshot.nodes[edge.target].id)
        }
        let strata: Strata?
        let solved: [String: SIMD2<Double>]
        switch layout {
        case .web:
            strata = nil
            let nodes = try snapshot.nodes.enumerated().map { index, node in
                if index.isMultiple(of: 256) { try Task.checkCancellation() }
                return GraphLayout.Node(id: node.id, webPin: webPins[node.id])
            }
            solved = try await GraphLayout.solve(nodes: nodes, links: links, mode: .web)
        case .strata:
            let result = try await solveStrata(snapshot: snapshot, calendar: calendar, links: links, previous: previous)
            strata = result
            solved = result.points
        }
        let positions = try snapshot.nodes.enumerated().map { index, node in
            if index.isMultiple(of: 1024) { try Task.checkCancellation() }
            guard let point = solved[node.id], point.x.isFinite, point.y.isFinite else {
                throw LayoutError.invalidPoint
            }
            return point
        }
        return Self(
            presentationID: presentationID, nodes: snapshot.nodes, positions: positions, edges: snapshot.edges,
            strata: strata)
    }

    private static func solveStrata(
        snapshot: GraphSnapshot, calendar: Calendar, links: [GraphLayout.Link], previous: Strata?
    ) async throws -> Strata {
        let end: Date? =
            switch snapshot.time {
            case .during(let range): range?.end
            case .asOf(let instant): instant
            }
        // The cited anchor counts as activity. A relationship's stated validity is a separate clock.
        var latest = [Date?](repeating: nil, count: snapshot.nodes.count)
        for (index, proof) in snapshot.proofs.enumerated() {
            if index.isMultiple(of: 1024) { try Task.checkCancellation() }
            if let end, proof.observedAt > end { continue }
            let edge = snapshot.edges[proof.edge]
            latest[edge.source] = max(latest[edge.source] ?? proof.observedAt, proof.observedAt)
            latest[edge.target] = max(latest[edge.target] ?? proof.observedAt, proof.observedAt)
        }
        let nodes = try snapshot.nodes.enumerated().map { index, node in
            if index.isMultiple(of: 256) { try Task.checkCancellation() }
            return GraphLayout.Node(id: node.id, activity: latest[index].map { [$0] } ?? [])
        }
        let bandEnd = end ?? latest.compactMap { $0 }.max() ?? .distantPast
        let bands = GraphLayout.bands(nodes: nodes, end: bandEnd, calendar: calendar)
        let rows = GraphLayout.rows(for: bands)
        let pairs = Set(links.lazy.map(Pair.init))
        let solved: [String: SIMD2<Double>]
        if let previous {
            // Treat changed link endpoints as unsettled, including surviving neighbors of removed nodes.
            // Expand only genuine band changes by one hop so link edits don't move a second ring.
            var stable = previous.bands
            for (index, pair) in previous.pairs.symmetricDifference(pairs).enumerated() {
                if index.isMultiple(of: 1024) { try Task.checkCancellation() }
                // Keep disappeared IDs in the comparison so empty months collapse and old points drop.
                if bands[pair.source] != nil { stable[pair.source] = nil }
                if bands[pair.target] != nil { stable[pair.target] = nil }
            }
            let neighbors = links.filter {
                previous.bands[$0.source] != bands[$0.source] || previous.bands[$0.target] != bands[$0.target]
            }
            if let plan = GraphLayout.settlePlan(from: stable, to: bands, links: neighbors, phase: .commit) {
                solved = try await GraphLayout.solve(
                    nodes: nodes, links: links, mode: .strata(rows: rows), warm: previous.points, plan: plan)
            } else {
                solved = previous.points
            }
        } else {
            solved = try await GraphLayout.solve(nodes: nodes, links: links, mode: .strata(rows: rows))
        }
        return Strata(pairs: pairs, bands: bands, points: solved)
    }

    private enum LayoutError: Error { case invalidPoint }
}
