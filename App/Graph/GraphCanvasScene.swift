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

        /// Each occupied band with one of its items, oldest first and Undated last: where its name is drawn.
        func rows(of nodes: [GraphNodeSummary]) -> [(band: GraphLayout.Band, node: Int)] {
            var seen: [GraphLayout.Band: Int] = [:]
            for (index, node) in nodes.enumerated() {
                if let band = bands[node.id], seen[band] == nil { seen[band] = index }
            }
            return seen.map { (band: $0.key, node: $0.value) }.sorted {
                switch ($0.band, $1.band) {
                case (.month(let first), .month(let second)): first < second
                case (.month, .undated): true
                case (.undated, _): false
                }
            }
        }
    }

    var strata: Strata? = nil
    var webPositions: [String: SIMD2<Double>]? = nil

    @concurrent static func build(
        snapshot: GraphSnapshot, calendar: Calendar, presentationID: UUID, layout: Layout = .strata,
        previous: Strata? = nil, webPins: [String: SIMD2<Double>] = [:],
        webPositions: [String: SIMD2<Double>] = [:],
        strataPins: [String: Double] = [:], strataPositions: [String: SIMD2<Double>] = [:],
        onProgress: (@Sendable (GraphCanvasScene) async throws -> Void)? = nil,
        wait: @escaping @Sendable () async throws -> Void = {}
    ) async throws -> Self {
        try await checkpoint(wait)
        var links: [GraphLayout.Link] = []
        links.reserveCapacity(snapshot.edges.count)
        for (index, edge) in snapshot.edges.enumerated() {
            if index.isMultiple(of: 1024) { try await checkpoint(wait) }
            links.append(GraphLayout.Link(snapshot.nodes[edge.source].id, snapshot.nodes[edge.target].id))
        }
        let progress: GraphLayout.Progress?
        if let onProgress {
            progress = { points in
                let frame = try await scene(
                    snapshot: snapshot, presentationID: presentationID, solved: points, strata: nil, wait: wait)
                try await onProgress(frame)
            }
        } else {
            progress = nil
        }
        let strata: Strata?
        let solved: [String: SIMD2<Double>]
        switch layout {
        case .web:
            strata = nil
            var nodes: [GraphLayout.Node] = []
            nodes.reserveCapacity(snapshot.nodes.count)
            for (index, node) in snapshot.nodes.enumerated() {
                if index.isMultiple(of: 256) { try await checkpoint(wait) }
                nodes.append(GraphLayout.Node(id: node.id, webPin: webPins[node.id]))
            }
            solved = try await GraphLayout.solve(
                nodes: nodes, links: links, mode: .web, warm: webPositions, onProgress: progress, wait: wait)
        case .strata:
            let result = try await solveStrata(
                snapshot: snapshot, calendar: calendar, links: links, previous: previous,
                pins: strataPins, warm: strataPositions, onProgress: progress,
                wait: wait)
            strata = result
            solved = result.points
        }
        return try await scene(
            snapshot: snapshot, presentationID: presentationID, solved: solved, strata: strata,
            webPositions: layout == .web ? solved : nil, wait: wait)
    }

    private static func scene(
        snapshot: GraphSnapshot, presentationID: UUID, solved: [String: SIMD2<Double>], strata: Strata?,
        webPositions: [String: SIMD2<Double>]? = nil, wait: @Sendable () async throws -> Void
    ) async throws -> Self {
        var positions: [SIMD2<Double>] = []
        positions.reserveCapacity(snapshot.nodes.count)
        for (index, node) in snapshot.nodes.enumerated() {
            if index.isMultiple(of: 1024) { try await checkpoint(wait) }
            guard let point = solved[node.id], point.x.isFinite, point.y.isFinite else {
                throw LayoutError.invalidPoint
            }
            positions.append(point)
        }
        try await checkpoint(wait)
        return Self(
            presentationID: presentationID, nodes: snapshot.nodes, positions: positions, edges: snapshot.edges,
            strata: strata, webPositions: webPositions)
    }

    private static func checkpoint(_ wait: @Sendable () async throws -> Void) async throws {
        try Task.checkCancellation()
        try await wait()
        try Task.checkCancellation()
    }

    private static func solveStrata(
        snapshot: GraphSnapshot, calendar: Calendar, links: [GraphLayout.Link], previous: Strata?,
        pins: [String: Double], warm: [String: SIMD2<Double>], onProgress: GraphLayout.Progress?,
        wait: @escaping @Sendable () async throws -> Void
    ) async throws -> Strata {
        let end: Date? =
            switch snapshot.time {
            case .during(let range): range?.end
            case .asOf(let instant): instant
            }
        // The cited anchor counts as activity. A relationship's stated validity is a separate clock.
        var latest = [Date?](repeating: nil, count: snapshot.nodes.count)
        for (index, proof) in snapshot.proofs.enumerated() {
            if index.isMultiple(of: 1024) { try await checkpoint(wait) }
            if let end, proof.observedAt > end { continue }
            let edge = snapshot.edges[proof.edge]
            latest[edge.source] = max(latest[edge.source] ?? proof.observedAt, proof.observedAt)
            latest[edge.target] = max(latest[edge.target] ?? proof.observedAt, proof.observedAt)
        }
        var nodes: [GraphLayout.Node] = []
        nodes.reserveCapacity(snapshot.nodes.count)
        for (index, node) in snapshot.nodes.enumerated() {
            if index.isMultiple(of: 256) { try await checkpoint(wait) }
            nodes.append(
                GraphLayout.Node(
                    id: node.id, activity: latest[index].map { [$0] } ?? [], strataPinX: pins[node.id]))
        }
        try await checkpoint(wait)
        let bandEnd = end ?? latest.compactMap { $0 }.max() ?? .distantPast
        let bands = GraphLayout.bands(nodes: nodes, end: bandEnd, calendar: calendar)
        try await checkpoint(wait)
        let rows = GraphLayout.rows(for: bands)
        try await checkpoint(wait)
        let pairs = Set(links.lazy.map(Pair.init))
        let solved: [String: SIMD2<Double>]
        try await checkpoint(wait)
        if let previous {
            // Treat changed link endpoints as unsettled, including surviving neighbors of removed nodes.
            // Expand only genuine band changes by one hop so link edits don't move a second ring.
            var stable = previous.bands
            for (index, pair) in previous.pairs.symmetricDifference(pairs).enumerated() {
                if index.isMultiple(of: 1024) { try await checkpoint(wait) }
                // Keep disappeared IDs in the comparison so empty months collapse and old points drop.
                if bands[pair.source] != nil { stable[pair.source] = nil }
                if bands[pair.target] != nil { stable[pair.target] = nil }
            }
            try await checkpoint(wait)
            let neighbors = links.filter {
                previous.bands[$0.source] != bands[$0.source] || previous.bands[$0.target] != bands[$0.target]
            }
            try await checkpoint(wait)
            if let plan = GraphLayout.settlePlan(from: stable, to: bands, links: neighbors, phase: .commit) {
                solved = try await GraphLayout.solve(
                    nodes: nodes, links: links, mode: .strata(rows: rows),
                    warm: previous.points.merging(warm) { old, _ in old }, plan: plan, wait: wait
                )
            } else {
                solved = previous.points
            }
        } else {
            solved = try await GraphLayout.solve(
                nodes: nodes, links: links, mode: .strata(rows: rows), warm: warm, onProgress: onProgress, wait: wait)
        }
        return Strata(pairs: pairs, bands: bands, points: solved)
    }

    private enum LayoutError: Error { case invalidPoint }
}
