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

    @concurrent static func build(snapshot: GraphSnapshot, calendar: Calendar, presentationID: UUID) async throws
        -> Self
    {
        try Task.checkCancellation()
        let end: Date =
            switch snapshot.time {
            case .during(let range): range?.end ?? snapshot.proofs.last?.start ?? .distantPast
            case .asOf(let instant): instant
            }
        // Proofs arrive in chronological order. An interval's expiry never counts as new activity.
        var latest = [Date?](repeating: nil, count: snapshot.nodes.count)
        for (index, proof) in snapshot.proofs.enumerated() {
            if index.isMultiple(of: 1024) { try Task.checkCancellation() }
            guard proof.start <= end else { break }
            let edge = snapshot.edges[proof.edge]
            latest[edge.source] = proof.start
            latest[edge.target] = proof.start
        }
        let nodes = try snapshot.nodes.enumerated().map { index, node in
            if index.isMultiple(of: 256) { try Task.checkCancellation() }
            return GraphLayout.Node(id: node.id, activity: latest[index].map { [$0] } ?? [])
        }
        let links = try snapshot.edges.enumerated().map { index, edge in
            if index.isMultiple(of: 1024) { try Task.checkCancellation() }
            return GraphLayout.Link(nodes[edge.source].id, nodes[edge.target].id)
        }
        let bands = GraphLayout.bands(nodes: nodes, end: end, calendar: calendar)
        let rows = GraphLayout.rows(for: bands)
        let solved = try await GraphLayout.solve(nodes: nodes, links: links, mode: .strata(rows: rows))
        let positions = try nodes.enumerated().map { index, node in
            if index.isMultiple(of: 1024) { try Task.checkCancellation() }
            guard let point = solved[node.id], point.x.isFinite, point.y.isFinite else {
                throw LayoutError.invalidPoint
            }
            return point
        }
        return Self(presentationID: presentationID, nodes: snapshot.nodes, positions: positions, edges: snapshot.edges)
    }

    private enum LayoutError: Error { case invalidPoint }
}
