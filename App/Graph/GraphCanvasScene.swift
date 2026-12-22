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
    /// What the canvas draws of the committed projection by default. It leaves out hubs' weak mention and
    /// co-occurrence edges, the nodes Hide hubs hides, and the items past a dense Strata band's cap. Graph as
    /// list stays complete over the same scope, so nothing here removes an item from the list, Find or
    /// Connections (D5, add-graph-view O2).
    let presentation: GraphSnapshot.Visibility
    /// The items past a dense band's cap, by node. Selecting one in Find or the list draws it. Empty when no band
    /// is over its cap.
    var capped: [Bool] = []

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
        /// Bands of the drawn nodes only, so an empty row is never named.
        let bands: [String: GraphLayout.Band]
        /// Settled points of the drawn nodes only. An item past the cap has no place of its own to keep.
        let points: [String: SIMD2<Double>]
        /// Items each band holds past its cap, reachable through Graph as list and Find.
        var more: [GraphLayout.Band: Int] = [:]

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
    /// Settled Web coordinates of the drawn nodes.
    var webPositions: [String: SIMD2<Double>]? = nil

    func isCapped(_ index: Int) -> Bool { capped.indices.contains(index) && capped[index] }

    /// A node the canvas draws, or draws once it is selected.
    func isPlaced(_ index: Int) -> Bool { presentation.nodes[index] || isCapped(index) }

    /// Fits what the canvas can draw. A node hidden by Hide hubs must not leave an empty margin for itself.
    func fit(in size: CGSize) -> GraphFit { GraphFit(positions, size: size, including: isPlaced) }

    /// What one frame draws: the default picture, a selected item past its band's cap, and the weak hub edges of
    /// the emphasized nodes (D4). It never adds an item outside the committed scope or a hidden hub.
    func visibility(
        selected: Int?, emphasized: [Int], in snapshot: GraphSnapshot
    ) -> GraphSnapshot.Visibility {
        var mask = presentation
        if let selected, isCapped(selected) { mask.nodes[selected] = true }
        return snapshot.revealing((selected.map { [$0] } ?? []) + emphasized, in: mask)
    }

    @concurrent static func build(
        snapshot: GraphSnapshot, calendar: Calendar, presentationID: UUID, layout: Layout = .strata,
        previous: Strata? = nil, hubIDs: Set<String> = [], hideHubs: Bool = false, focusID: String? = nil,
        webPins: [String: SIMD2<Double>] = [:],
        webPositions: [String: SIMD2<Double>] = [:],
        strataPins: [String: Double] = [:], strataPositions: [String: SIMD2<Double>] = [:],
        onProgress: (@Sendable (GraphCanvasScene) async throws -> Void)? = nil,
        wait: @escaping @Sendable () async throws -> Void = {}
    ) async throws -> Self {
        try await checkpoint(wait)
        var mask = snapshot.presentationMask(hubIDs: hubIDs, hideHubs: hideHubs)
        try await checkpoint(wait)
        switch layout {
        case .web:
            let links = try await Self.links(snapshot, mask: mask, wait: wait)
            var nodes: [GraphLayout.Node] = []
            nodes.reserveCapacity(snapshot.nodes.count)
            for (index, node) in snapshot.nodes.enumerated() {
                if index.isMultiple(of: 256) { try await checkpoint(wait) }
                guard mask.nodes[index] else { continue }
                nodes.append(GraphLayout.Node(id: node.id, webPin: webPins[node.id]))
            }
            let frame = Frame(snapshot: snapshot, presentationID: presentationID, presentation: mask)
            let solved = try await GraphLayout.solve(
                nodes: nodes, links: links, mode: .web, warm: webPositions,
                onProgress: progress(onProgress, frame: frame, wait: wait), wait: wait)
            var result = try await scene(frame, solved: solved, wait: wait)
            result.webPositions = solved
            return result
        case .strata:
            return try await buildStrata(
                snapshot: snapshot, calendar: calendar, mask: &mask, previous: previous, focusID: focusID,
                pins: strataPins, warm: strataPositions, onProgress: onProgress, presentationID: presentationID,
                wait: wait)
        }
    }

    /// Everything about a scene except its positions, which arrive in steps while the layout settles.
    private struct Frame: Sendable {
        let snapshot: GraphSnapshot
        let presentationID: UUID
        let presentation: GraphSnapshot.Visibility
        var capped: [Bool] = []
        /// Bands of the drawn nodes and of the items past the cap, for placing the second beside the first.
        var drawn: [String: GraphLayout.Band] = [:]
        var hidden: [String: GraphLayout.Band] = [:]
    }

    /// The links the layout pulls on: the drawn ones. A culled weak hub edge or a hidden node cannot move the
    /// picture it is not in.
    private static func links(
        _ snapshot: GraphSnapshot, mask: GraphSnapshot.Visibility, wait: @Sendable () async throws -> Void
    ) async throws -> [GraphLayout.Link] {
        var links: [GraphLayout.Link] = []
        links.reserveCapacity(snapshot.edges.count)
        for (index, edge) in snapshot.edges.enumerated() {
            if index.isMultiple(of: 1024) { try await checkpoint(wait) }
            guard mask.edges[index] else { continue }
            links.append(GraphLayout.Link(snapshot.nodes[edge.source].id, snapshot.nodes[edge.target].id))
        }
        return links
    }

    private static func progress(
        _ onProgress: (@Sendable (GraphCanvasScene) async throws -> Void)?, frame: Frame,
        wait: @escaping @Sendable () async throws -> Void
    ) -> GraphLayout.Progress? {
        guard let onProgress else { return nil }
        return { points in try await onProgress(scene(frame, solved: points, wait: wait)) }
    }

    /// Positions stay index-aligned with the snapshot. An item past the cap stands at the end of its row, and a
    /// hidden hub, which no selection draws, takes the origin and is left out of the fit.
    private static func scene(
        _ frame: Frame, solved: [String: SIMD2<Double>], wait: @Sendable () async throws -> Void
    ) async throws -> Self {
        let overflow = GraphLayout.overflowPoints(frame.hidden, drawn: frame.drawn, points: solved)
        var positions: [SIMD2<Double>] = []
        positions.reserveCapacity(frame.snapshot.nodes.count)
        for (index, node) in frame.snapshot.nodes.enumerated() {
            if index.isMultiple(of: 1024) { try await checkpoint(wait) }
            let undrawn: SIMD2<Double>? = frame.presentation.nodes[index] ? nil : SIMD2.zero
            guard let point = solved[node.id] ?? overflow[node.id] ?? undrawn, point.x.isFinite, point.y.isFinite
            else { throw LayoutError.invalidPoint }
            positions.append(point)
        }
        try await checkpoint(wait)
        return Self(
            presentationID: frame.presentationID, nodes: frame.snapshot.nodes, positions: positions,
            edges: frame.snapshot.edges, presentation: frame.presentation, capped: frame.capped)
    }

    private static func checkpoint(_ wait: @Sendable () async throws -> Void) async throws {
        try Task.checkCancellation()
        try await wait()
        try Task.checkCancellation()
    }

    private static func buildStrata(
        snapshot: GraphSnapshot, calendar: Calendar, mask: inout GraphSnapshot.Visibility, previous: Strata?,
        focusID: String?, pins: [String: Double], warm: [String: SIMD2<Double>],
        onProgress: (@Sendable (GraphCanvasScene) async throws -> Void)?, presentationID: UUID,
        wait: @escaping @Sendable () async throws -> Void
    ) async throws -> Self {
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
        // Only a drawn node names a row, fills a cap or takes part in the layout.
        let allBands = GraphLayout.bands(nodes: nodes, end: bandEnd, calendar: calendar)
        try await checkpoint(wait)
        var bands: [String: GraphLayout.Band] = [:]
        for (index, node) in snapshot.nodes.enumerated() where mask.nodes[index] {
            bands[node.id] = allBands[node.id]
        }
        try await checkpoint(wait)
        let cap = try await Self.cap(
            snapshot, mask: &mask, bands: &bands, first: Set(pins.keys).union(focusID.map { [$0] } ?? []), wait: wait)
        nodes.removeAll { bands[$0.id] == nil }
        try await checkpoint(wait)
        let frame = Frame(
            snapshot: snapshot, presentationID: presentationID, presentation: mask, capped: cap.nodes,
            drawn: bands, hidden: cap.bands)
        let rows = GraphLayout.rows(for: bands)
        try await checkpoint(wait)
        let links = try await Self.links(snapshot, mask: mask, wait: wait)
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
                nodes: nodes, links: links, mode: .strata(rows: rows), warm: warm,
                onProgress: progress(onProgress, frame: frame, wait: wait), wait: wait)
        }
        var result = try await scene(frame, solved: solved, wait: wait)
        result.strata = Strata(pairs: pairs, bands: bands, points: solved, more: cap.more)
        return result
    }

    /// What the cap took off the canvas.
    private struct Cap {
        var more: [GraphLayout.Band: Int] = [:]
        var nodes: [Bool] = []
        var bands: [String: GraphLayout.Band] = [:]
    }

    /// Caps each band at `GraphLayout.bandLimit`. Pinned items and the focus of a local Graph come first, then the
    /// most connected, with ties by id. Mentions count here, although they never make a hub: they are all that
    /// connects a person or a company to the notes and meetings that name them. The rest leave the canvas with the
    /// edges that would dangle.
    private static func cap(
        _ snapshot: GraphSnapshot, mask: inout GraphSnapshot.Visibility, bands: inout [String: GraphLayout.Band],
        first: Set<String>, wait: @Sendable () async throws -> Void
    ) async throws -> Cap {
        let visible = snapshot.nodes.indices.filter { mask.nodes[$0] }
        guard visible.count > GraphLayout.bandLimit else { return Cap() }
        let connections = snapshot.nodes.indices.map { snapshot.incidentEdges(at: $0).count }
        let kept = snapshot.nodes.map { first.contains($0.id) }
        try await checkpoint(wait)
        let ranked = visible.sorted { left, right in
            if kept[left] != kept[right] { return kept[left] }
            if connections[left] != connections[right] { return connections[left] > connections[right] }
            return snapshot.nodes[left].id < snapshot.nodes[right].id
        }
        try await checkpoint(wait)
        let contents = GraphLayout.bandContents(order: ranked.map { snapshot.nodes[$0].id }, bands: bands)
        guard contents.hiddenCount > 0 else { return Cap() }
        var cap = Cap(more: contents.more, nodes: [Bool](repeating: false, count: snapshot.nodes.count))
        for index in visible where !contents.shown.contains(snapshot.nodes[index].id) {
            mask.nodes[index] = false
            cap.nodes[index] = true
            cap.bands[snapshot.nodes[index].id] = bands.removeValue(forKey: snapshot.nodes[index].id)
        }
        try await checkpoint(wait)
        for (slot, edge) in snapshot.edges.enumerated() where mask.edges[slot] {
            if !mask.nodes[edge.source] || !mask.nodes[edge.target] { mask.edges[slot] = false }
        }
        return cap
    }

    private enum LayoutError: Error { case invalidPoint }
}
