import Foundation
import HaloCore
import HaloData
import HaloUI
import Synchronization

nonisolated struct GraphSnapshot: Sendable, GraphLocalRankSource {
    struct Edge: Sendable {
        let id: String
        let source: Int
        let target: Int
        let layer: GraphNeighbor.Layer
        let predicate: GraphNeighbor.Predicate
        let status: GraphNeighbor.Status

        var rankEdge: GraphLocalRank.Edge {
            GraphLocalRank.Edge(id: id, source: source, target: target, layer: layer, status: status)
        }
    }

    struct Proof: Sendable {
        let id: String
        let edge: Int
        let source: GraphEvidenceLocation.Source.Kind?
        let observedAt: Date
        let time: GraphEvidenceTime
        let taint: TaintLabel

        var invitation: GraphInvitationProof? = nil

        var start: Date {
            switch time {
            case .point(let start), .interval(let start, _): start
            }
        }
    }

    struct EdgeDetail: Sendable {
        let source: GraphNodeSummary
        let target: GraphNodeSummary
        let predicate: GraphNeighbor.Predicate
        let status: GraphNeighbor.Status
        let proof: Proof
        let proofCount: Int
    }

    private struct EdgeProofIndex: Sendable {
        var first: Int = 0
        var count: Int = 0
    }

    struct Visibility: Equatable, Sendable {
        var nodes: [Bool]
        var edges: [Bool]

        /// What both masks show.
        func intersection(_ other: Self) -> Self {
            Self(
                nodes: zip(nodes, other.nodes).map { $0 && $1 }, edges: zip(edges, other.edges).map { $0 && $1 })
        }
    }

    let generation: VaultExportGeneration
    let time: GraphTimeFilter
    let nodes: [GraphNodeSummary]
    let edges: [Edge]
    /// Accepted authored, meeting and owner edges in this scope, counted once per endpoint.
    let acceptedDegrees: [Int]
    /// Ordered by start, then proof ID. The complete interval remains on each proof.
    let proofs: [Proof]
    private let edgeProofs: [EdgeProofIndex]
    private let offsets: [Int]
    private let incident: [Int]

    func nodeID(at index: Int) -> String? {
        nodes.indices.contains(index) ? nodes[index].id : nil
    }

    func edge(at index: Int) -> GraphLocalRank.Edge? {
        guard edges.indices.contains(index) else { return nil }
        return edges[index].rankEdge
    }

    func edgeDetail(at index: Int) -> EdgeDetail? {
        guard edges.indices.contains(index) else { return nil }
        let edge = edges[index]
        let evidence = edgeProofs[index]
        guard evidence.count > 0 else { return nil }
        return EdgeDetail(
            source: nodes[edge.source], target: nodes[edge.target], predicate: edge.predicate,
            status: edge.status, proof: proofs[evidence.first], proofCount: evidence.count)
    }

    func incidentEdges(at node: Int) -> ArraySlice<Int> {
        incident[offsets[node]..<offsets[node + 1]]
    }

    func hasRecordingLink(_ id: String) -> Bool {
        guard let slot = nodes.firstIndex(where: { $0.id == id && $0.kind == .meeting }) else { return false }
        return incidentEdges(at: slot).contains { edges[$0].predicate == .occurrenceOf && edges[$0].source == slot }
    }

    func connectedIDs(to id: String) -> Set<String> {
        guard let index = nodes.firstIndex(where: { $0.id == id }) else { return [] }
        return Set(
            incidentEdges(at: index).map { slot in
                let edge = edges[slot]
                return nodes[edge.source == index ? edge.target : edge.source].id
            })
    }

    /// Hubs of this committed frame, by `GraphVisibility`'s degree rule (add-graph-view O2). Presentation only:
    /// it never changes eligibility, and the producer still decides membership.
    var hubIDs: Set<String> {
        Set(GraphVisibility.hubIndices(acceptedDegrees: acceptedDegrees).lazy.map { nodes[$0].id })
    }

    /// Which nodes and edges the canvas draws. `hubIDs` are measured in the frame whose degrees they came from,
    /// so a compacted local neighbourhood still knows the hubs of its full scope. No node is flagged as the
    /// owner anywhere yet, so `showOwner` stays at its default and no You hidden chip is drawn (O2b).
    func presentationMask(hubIDs: Set<String>, hideHubs: Bool) -> Visibility {
        var hubs = Set<Int>()
        if !hubIDs.isEmpty {
            for (index, node) in nodes.enumerated() where hubIDs.contains(node.id) { hubs.insert(index) }
        }
        var slots: [GraphVisibility.Slot] = []
        slots.reserveCapacity(edges.count)
        for edge in edges {
            slots.append(
                GraphVisibility.Slot(
                    source: edge.source, target: edge.target, layer: Self.layer(edge.layer),
                    status: edge.status == .accepted ? .accepted : .historical,
                    isWeak: edge.layer == .mention || edge.predicate == .coOccurs))
        }
        let mask = GraphVisibility.global(
            GraphVisibility.Frame(nodeCount: nodes.count, hubs: hubs, edges: slots), hideHubs: hideHubs)
        return Visibility(nodes: mask.nodes, edges: mask.edges)
    }

    /// Reveals the culled edges between an emphasized node and other drawn nodes, inside an already computed
    /// presentation mask (D4). With both ends drawn an edge is absent from that mask only because it is a weak
    /// edge at a hub, or because its end is a selected item past its band's cap: this projection carries no
    /// layer D and no draft status. It adds no node and never crosses the committed scope.
    func revealing(_ emphasized: [Int], in mask: Visibility) -> Visibility {
        guard !emphasized.isEmpty else { return mask }
        var result = mask
        for index in emphasized where nodes.indices.contains(index) && mask.nodes[index] {
            for slot in incidentEdges(at: index) where !result.edges[slot] {
                let edge = edges[slot]
                if mask.nodes[edge.source], mask.nodes[edge.target] { result.edges[slot] = true }
            }
        }
        return result
    }

    private static func layer(_ layer: GraphNeighbor.Layer) -> GraphVisibility.Layer {
        switch layer {
        case .authored: .a
        case .mention: .b
        case .meeting: .c
        case .owner: .e
        }
    }

    /// A finite During projection already proved historical links and endpoint eligibility.
    func canPreview(_ filter: GraphTimeFilter) -> Bool {
        if case .during(.some) = time, case .during(.some) = filter { return true }
        return false
    }

    /// Masks retained evidence only. A commit still needs a projection for the exact time and source scope.
    func preview(_ filter: GraphTimeFilter) -> Visibility {
        preview(filter, checking: {})
    }

    func preview(_ filter: GraphTimeFilter, checking check: () throws -> Void) rethrows -> Visibility {
        let end: Date? =
            switch filter {
            case .during(let range): range?.end
            case .asOf(let instant): instant
            }
        var visibleNodes = [Bool](repeating: false, count: nodes.count)
        var visibleEdges = [Bool](repeating: false, count: edges.count)
        for (i, proof) in proofs.enumerated() {
            if i.isMultiple(of: 1024) { try check() }
            if let end, proof.start > end { break }
            guard !visibleEdges[proof.edge], filter.includes(proof.time) else { continue }
            let edge = edges[proof.edge]
            visibleEdges[proof.edge] = true
            visibleNodes[edge.source] = true
            visibleNodes[edge.target] = true
        }
        return Visibility(nodes: visibleNodes, edges: visibleEdges)
    }

    /// True when a During read of `filter` admits a subset of this snapshot's proofs and differs in nothing else.
    /// Within two finite ranges only `GraphTimeFilter.includes` depends on the bounds: node eligibility, titles,
    /// names and upstream revisions depend on the instant of an As of read, and all time also admits links whose
    /// historical target cannot be proven. So As of and all time are refused on either side, and so is any widening.
    func covers(_ filter: GraphTimeFilter) -> Bool {
        guard case .during(let loaded?) = time, case .during(let range?) = filter else { return false }
        return loaded.start <= range.start && range.end <= loaded.end
    }

    /// The committed snapshot of a covered range, without reading the library (add-graph-view O8). It is rebuilt
    /// from the admitted proofs instead of masked, because degrees, hubs, adjacency and the first proof of each
    /// connection all describe the narrower range.
    @concurrent func narrowed(
        to filter: GraphTimeFilter, wait: @Sendable () async throws -> Void = {}
    ) async throws -> Self? {
        guard covers(filter) else { return nil }
        var builder = Builder()
        try await builder.retain(admitting: filter, from: self, wait: wait)
        return try builder.finish(generation: generation, time: filter)
    }

    /// The same evidence under the generation a layout checkpoint left behind.
    func advanced(to generation: VaultExportGeneration) -> Self {
        Self(
            generation: generation, time: time, nodes: nodes, edges: edges, acceptedDegrees: acceptedDegrees,
            proofs: proofs, edgeProofs: edgeProofs, offsets: offsets, incident: incident)
    }

    @concurrent func including(
        _ invitations: [GraphInvitationProof], recordings: [GraphInvitationCitation: [GraphNodeSummary]] = [:]
    ) async throws -> Self {
        guard !invitations.isEmpty else { return self }
        var builder = Builder()
        try builder.appendInvitations(invitations, recordings: recordings, to: self)
        return try builder.finish(generation: generation, time: time)
    }

    fileprivate struct Builder {
        private var nodes: [GraphNodeSummary] = []
        private var edges: [Edge] = []
        private var proofs: [Proof] = []
        private var nodeIndices: [String: Int] = [:]
        private var edgeIndices: [String: Int] = [:]

        struct Variant: Hashable {
            let id: String
            let source: Int
            let target: Int
            let layer: GraphNeighbor.Layer
            let predicate: GraphNeighbor.Predicate
            let status: GraphNeighbor.Status
        }

        /// A single logical edge can have different endpoints or presentation across historical projections.
        mutating func merge(
            _ frame: GraphSnapshot, variants: inout [Variant: Int], wait: @Sendable () async throws -> Void
        ) async throws -> [Int] {
            var slots = [Int]()
            for (i, edge) in frame.edges.enumerated() {
                if i.isMultiple(of: 512) {
                    try Task.checkCancellation()
                    try await wait()
                }
                let source = index(frame.nodes[edge.source])
                let target = index(frame.nodes[edge.target])
                let key = Variant(
                    id: edge.id, source: source, target: target, layer: edge.layer, predicate: edge.predicate,
                    status: edge.status)
                if let slot = variants[key] {
                    slots.append(slot)
                } else {
                    variants[key] = edges.count
                    slots.append(edges.count)
                    edges.append(
                        Edge(
                            id: edge.id, source: source, target: target, layer: edge.layer,
                            predicate: edge.predicate, status: edge.status))
                }
            }
            for (i, proof) in frame.proofs.enumerated() {
                if i.isMultiple(of: 1024) {
                    try Task.checkCancellation()
                    try await wait()
                }
                proofs.append(
                    Proof(
                        id: proof.id, edge: slots[proof.edge], source: proof.source, observedAt: proof.observedAt,
                        time: proof.time, taint: proof.taint, invitation: proof.invitation))
            }
            return slots
        }

        mutating func appendInvitations(
            _ invitations: [GraphInvitationProof], recordings: [GraphInvitationCitation: [GraphNodeSummary]],
            to base: GraphSnapshot
        ) throws {
            nodes = base.nodes
            for (slot, node) in nodes.enumerated() where node.kind == .meeting { nodeIndices[node.id] = slot }
            edges = base.edges
            proofs = base.proofs
            for proof in invitations {
                try Task.checkCancellation()
                let event = proof.event
                let citation = proof.citation
                let series = GraphCalendarProjection.seriesID(citation)
                let target = index(GraphNodeSummary(id: series, kind: .event, title: event.title, taint: .mixed))
                let interval = event.interval
                let prefix = "calendar:\(citation.generation):\(citation.rowID)"
                func append(_ node: GraphNodeSummary, id: String, predicate: GraphNeighbor.Predicate) {
                    let source = index(node)
                    proofs.append(
                        Proof(
                            id: id, edge: edges.count, source: nil, observedAt: interval.start,
                            time: proof.evidenceTime, taint: .mixed, invitation: proof))
                    edges.append(
                        Edge(
                            id: id, source: source, target: target,
                            layer: predicate == .attended ? .mention : .meeting, predicate: predicate,
                            status: .accepted))
                }
                for (position, name) in event.inviteeNames.enumerated() {
                    let id = "\(prefix):\(position)"
                    append(
                        GraphNodeSummary(id: id, kind: .person, title: name, taint: .mixed), id: id,
                        predicate: .attended)
                }
                for meeting in recordings[citation] ?? [] {
                    append(meeting, id: "\(prefix):\(meeting.id)", predicate: .occurrenceOf)
                }
            }
        }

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
                proofs.append(
                    Proof(
                        id: row.evidenceID, edge: edge, source: row.evidenceKind, observedAt: row.observedAt,
                        time: row.time, taint: row.taint))
            }
        }

        /// Ranking admits nodes. Keep every already-scoped proof between them, including non-ranking layers.
        mutating func retain(_ ids: Set<String>, from snapshot: GraphSnapshot) throws {
            for (slot, node) in snapshot.nodes.enumerated() {
                if slot.isMultiple(of: 1024) { try Task.checkCancellation() }
                if ids.contains(node.id) { _ = index(node) }
            }
            for (slot, edge) in snapshot.edges.enumerated() {
                if slot.isMultiple(of: 1024) { try Task.checkCancellation() }
                guard let source = nodeIndices[snapshot.nodes[edge.source].id],
                    let target = nodeIndices[snapshot.nodes[edge.target].id]
                else { continue }
                edgeIndices[edge.id] = edges.count
                edges.append(
                    Edge(
                        id: edge.id, source: source, target: target, layer: edge.layer,
                        predicate: edge.predicate, status: edge.status))
            }
            for (slot, proof) in snapshot.proofs.enumerated() {
                if slot.isMultiple(of: 1024) { try Task.checkCancellation() }
                guard let edge = edgeIndices[snapshot.edges[proof.edge].id] else { continue }
                proofs.append(
                    Proof(
                        id: proof.id, edge: edge, source: proof.source, observedAt: proof.observedAt,
                        time: proof.time, taint: proof.taint, invitation: proof.invitation))
            }
        }

        /// Keeps the proofs a filter admits, with the edges and nodes they still support.
        mutating func retain(
            admitting filter: GraphTimeFilter, from snapshot: GraphSnapshot, wait: @Sendable () async throws -> Void
        ) async throws {
            var slots = [Int?](repeating: nil, count: snapshot.edges.count)
            for (position, proof) in snapshot.proofs.enumerated() {
                if position.isMultiple(of: 1024) {
                    try Task.checkCancellation()
                    try await wait()
                }
                guard filter.includes(proof.time) else { continue }
                let slot: Int
                if let existing = slots[proof.edge] {
                    slot = existing
                } else {
                    let edge = snapshot.edges[proof.edge]
                    let source = index(snapshot.nodes[edge.source])
                    let target = index(snapshot.nodes[edge.target])
                    slot = edges.count
                    slots[proof.edge] = slot
                    edges.append(
                        Edge(
                            id: edge.id, source: source, target: target, layer: edge.layer,
                            predicate: edge.predicate, status: edge.status))
                }
                proofs.append(
                    Proof(
                        id: proof.id, edge: slot, source: proof.source, observedAt: proof.observedAt,
                        time: proof.time, taint: proof.taint, invitation: proof.invitation))
            }
        }

        fileprivate mutating func index(_ node: GraphNodeSummary) -> Int {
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
            var edgeProofs = [EdgeProofIndex](repeating: EdgeProofIndex(), count: edges.count)
            for (index, proof) in proofs.enumerated() {
                if index.isMultiple(of: 1024) { try Task.checkCancellation() }
                if edgeProofs[proof.edge].count == 0 {
                    edgeProofs[proof.edge].first = index
                }
                edgeProofs[proof.edge].count += 1
            }
            var offsets = [Int](repeating: 0, count: nodes.count + 1)
            var acceptedDegrees = [Int](repeating: 0, count: nodes.count)
            for (index, edge) in edges.enumerated() {
                if index.isMultiple(of: 1024) { try Task.checkCancellation() }
                offsets[edge.source + 1] += 1
                offsets[edge.target + 1] += 1
                if edge.rankEdge.isRankEligible {
                    acceptedDegrees[edge.source] += 1
                    acceptedDegrees[edge.target] += 1
                }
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
                generation: generation, time: time, nodes: nodes, edges: edges, acceptedDegrees: acceptedDegrees,
                proofs: proofs, edgeProofs: edgeProofs, offsets: offsets, incident: incident)
        }
    }
}

/// Lets a background read stop as soon as the Mac is needed for something else, unless a person opened Graph
/// meanwhile and now waits for it.
nonisolated private final class GraphWarmPermit: Sendable {
    private let adopted = Mutex(false)
    private let mayProceed: @Sendable () async -> Bool

    init(_ mayProceed: @escaping @Sendable () async -> Bool) { self.mayProceed = mayProceed }

    func adopt() { adopted.withLock { $0 = true } }

    func check(orWait wait: @Sendable () async throws -> Void) async throws {
        if !adopted.withLock({ $0 }), await mayProceed() { return }
        guard adopted.withLock({ $0 }) else { throw CancellationError() }
        try await wait()
    }
}

actor GraphStore {
    private struct Key: Equatable, Sendable {
        let scope: GraphEvidenceScope
        let time: GraphTimeFilter
    }

    private struct Flight: Sendable {
        let key: Key
        let id: UUID
        let task: Task<GraphSnapshot, Error>
        /// Set on a read nobody asked for yet.
        var permit: GraphWarmPermit? = nil
    }

    private let store: LocalStore
    /// Awaited before each page, so a long read stops while someone dictates.
    private let wait: @Sendable () async throws -> Void
    private var revision = UUID()
    private var resident: (key: Key, id: UUID, snapshot: GraphSnapshot)?
    /// The last range taken out of the resident snapshot. The wider one stays, so the next change inside it is as fast.
    private var narrowed: (key: Key, snapshot: GraphSnapshot)?
    private let reusesRange: Bool
    private var flights: [Flight] = []
    private var observer: (id: UUID, task: Task<Void, Never>)?
    private var observationReady = false
    private var observationWaiters: [CheckedContinuation<Void, Error>] = []
    private var snapshotListeners: [UUID: AsyncThrowingStream<Void, Error>.Continuation] = [:]

    init(
        store: LocalStore, reusesRange: Bool = GraphStore.reusesNarrowerRange(),
        wait: @escaping @Sendable () async throws -> Void = {}
    ) {
        self.store = store
        self.reusesRange = reusesRange
        self.wait = wait
    }

    /// On by default, with a kill switch that works in every build: `-HaloGraphFastRangeCommit NO` at launch, or the
    /// same key written to the app's defaults, makes each date change read the library again.
    nonisolated static func reusesNarrowerRange(_ defaults: UserDefaults = .standard) -> Bool {
        let key = "HaloGraphFastRangeCommit"
        return defaults.object(forKey: key) == nil || defaults.bool(forKey: key)
    }

    deinit {
        observer?.task.cancel()
        for flight in flights { flight.task.cancel() }
        for listener in snapshotListeners.values { listener.finish() }
    }

    func invalidate() {
        revision = UUID()
        evict()
        for flight in flights { flight.task.cancel() }
        flights.removeAll()
        for listener in snapshotListeners.values { listener.yield() }
    }

    /// Shares the cache's read invalidation stream with the active presentation.
    func snapshotUpdates() async throws -> AsyncThrowingStream<Void, Error> {
        try await waitForObservation()
        try Task.checkCancellation()
        let (stream, listener) = AsyncThrowingStream<Void, Error>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let id = UUID()
        snapshotListeners[id] = listener
        listener.onTermination = { [weak self] _ in
            Task { await self?.removeSnapshotListener(id) }
        }
        listener.yield()
        return stream
    }

    private func removeSnapshotListener(_ id: UUID) {
        snapshotListeners[id] = nil
    }

    func load(
        scope: GraphEvidenceScope, time: GraphTimeFilter,
        beforeValidation: (@Sendable () async throws -> Void)? = nil,
        didJoin: (@Sendable () -> Void)? = nil
    ) async throws -> GraphSnapshot {
        let request = revision
        try Task.checkCancellation()
        try await waitForObservation()
        try check(request)
        let key = Key(scope: scope, time: time)
        if let cached = resident,
            cached.key == key || (reusesRange && cached.key.scope == scope && cached.snapshot.covers(time))
        {
            let current = try await store.vaultExportGeneration()
            try check(request)
            if cached.snapshot.generation == current {
                if cached.key == key { return cached.snapshot }
                return try await narrow(cached.snapshot, to: key, request: request)
            }
            if resident?.id == cached.id { evict() }
        }

        let flight: Flight
        if let existing = flights.first(where: { $0.key == key }) {
            existing.permit?.adopt()
            didJoin?()
            flight = existing
        } else {
            flight = startBuild(key, revision: request, beforeValidation: beforeValidation)
        }
        let snapshot: GraphSnapshot
        do {
            snapshot = try await flight.task.value
        } catch {
            try check(request)
            // The background read had already stopped when this one joined it. Read again, this time for a person.
            if flight.permit != nil, error is CancellationError {
                return try await load(scope: scope, time: time, beforeValidation: beforeValidation, didJoin: didJoin)
            }
            throw error
        }
        try check(request)
        let latest = try await store.vaultExportGeneration()
        try check(request)
        guard latest == snapshot.generation else {
            if resident?.id == flight.id { evict() }
            throw StoreError.conflict
        }
        return snapshot
    }

    private func narrow(_ wider: GraphSnapshot, to key: Key, request: UUID) async throws -> GraphSnapshot {
        if let narrowed, narrowed.key == key, narrowed.snapshot.generation == wider.generation {
            return narrowed.snapshot
        }
        guard let snapshot = try await wider.narrowed(to: key.time, wait: wait) else { throw StoreError.conflict }
        try await validate(snapshot, request: request)
        narrowed = (key, snapshot)
        return snapshot
    }

    /// A layout checkpoint moves the library's generation without touching evidence. The store wrote it only while
    /// the library was still at `before`, so a snapshot of that generation is also exact at `next`.
    func advance(from before: VaultExportGeneration, to next: VaultExportGeneration) {
        if let cached = resident, cached.snapshot.generation == before {
            resident = (cached.key, cached.id, cached.snapshot.advanced(to: next))
        }
        if let cached = narrowed, cached.snapshot.generation == before {
            narrowed = (cached.key, cached.snapshot.advanced(to: next))
        }
    }

    /// Reads the resident snapshot before anyone asks for it. A read in flight or a resident snapshot wins, so this
    /// never competes with an open Graph, and `mayProceed` is asked before each page: a refusal drops the work.
    /// Returns false when there was nothing to do.
    func warm(
        scope: GraphEvidenceScope, time: GraphTimeFilter, mayProceed: @escaping @Sendable () async -> Bool
    ) async throws -> Bool {
        let request = revision
        try await waitForObservation()
        try check(request)
        guard resident == nil, flights.isEmpty else { return false }
        let flight = startBuild(
            Key(scope: scope, time: time), revision: request, permit: GraphWarmPermit(mayProceed),
            beforeValidation: nil)
        _ = try await flight.task.value
        return true
    }

    /// Drops the retained snapshots. A mounted Graph keeps its own.
    func evict() {
        resident = nil
        narrowed = nil
    }

    /// Rank only committed scope and time. The caller supplies the projection's owner and hub exclusions.
    func localRanking(
        focusID: String, depth: GraphLocalRank.Depth, excluding excludedIDs: Set<String>,
        scope: GraphEvidenceScope, time: GraphTimeFilter
    ) async throws -> GraphLocalRank.Result? {
        let request = revision
        let snapshot = try await load(scope: scope, time: time)
        let result = try await Self.rank(snapshot, focusID: focusID, depth: depth, excluding: excludedIDs)
        try await validate(snapshot, request: request)
        return result
    }

    struct Neighborhood: Sendable {
        let focusID: String
        let ranking: GraphLocalRank.Result
        let snapshot: GraphSnapshot
        /// Hubs of the full scope frame the rank was taken in. The compacted snapshot recomputes its degrees
        /// over the retained edges only, so a hub has to be carried, not derived again.
        var hubIDs: Set<String> = []
        /// Hubs within the depth that the rank left out, so the view can say so.
        var leftOutHubs = 0
    }

    /// An absent or explicitly excluded focus cannot be resolved outside this projection.
    func localNeighborhood(
        focusID: String, depth: GraphLocalRank.Depth, excluding excludedIDs: Set<String>,
        scope: GraphEvidenceScope, time: GraphTimeFilter
    ) async throws -> Neighborhood? {
        let request = revision
        let snapshot = try await load(scope: scope, time: time)
        // Hubs come from the full scope frame, before ranking compacts it (spec: local rank excludes hubs).
        // The focus itself is never excluded, or its own page would report it unavailable.
        let hubIDs = snapshot.hubIDs
        let excludedIDs = excludedIDs.union(hubIDs.subtracting([focusID]))
        if var result = try await Self.neighborhood(
            snapshot, focusID: focusID, depth: depth, excluding: excludedIDs)
        {
            result.hubIDs = hubIDs
            result.leftOutHubs = await Self.leftOut(hubIDs, depth: depth, from: result, in: snapshot)
            try await validate(snapshot, request: request)
            return result
        }
        // Registered sources can be eligible before they have a retained edge.
        let node =
            excludedIDs.contains(focusID)
            ? nil : try await store.graphNode(id: focusID, scope: scope, time: time)
        try await validate(snapshot, request: request)
        guard let node,
            node.kind == .note || node.kind == .meeting
                || (node.kind == .person && scope.relationScopes.contains("owner"))
        else { return nil }
        var builder = GraphSnapshot.Builder()
        _ = builder.index(node)
        let singleton = try builder.finish(generation: snapshot.generation, time: time)
        guard let ranking = try GraphLocalRank.rank(from: 0, depth: depth, excluding: excludedIDs, in: singleton)
        else { return nil }
        return Neighborhood(focusID: focusID, ranking: ranking, snapshot: singleton, hubIDs: hubIDs)
    }

    @concurrent private nonisolated static func neighborhood(
        _ snapshot: GraphSnapshot, focusID: String, depth: GraphLocalRank.Depth, excluding excludedIDs: Set<String>
    ) async throws -> Neighborhood? {
        guard let ranking = try await rank(snapshot, focusID: focusID, depth: depth, excluding: excludedIDs) else {
            return nil
        }
        var builder = GraphSnapshot.Builder()
        try builder.retain(Set(ranking.nodeIDs), from: snapshot)
        let compact = try builder.finish(generation: snapshot.generation, time: snapshot.time)
        return Neighborhood(focusID: focusID, ranking: ranking, snapshot: compact)
    }

    /// Counts the hubs an accepted connection reaches within `depth` steps of the focus that the neighborhood does
    /// not hold.
    @concurrent private nonisolated static func leftOut(
        _ hubIDs: Set<String>, depth: GraphLocalRank.Depth, from local: Neighborhood, in snapshot: GraphSnapshot
    ) async -> Int {
        guard !hubIDs.isEmpty else { return 0 }
        let returned = Set(local.ranking.nodeIDs)
        var ring = Set(snapshot.nodes.indices.filter { snapshot.nodes[$0].id == local.focusID })
        var seen = ring
        var hubs = Set<Int>()
        for _ in 0..<depth.rawValue {
            var next = Set<Int>()
            for index in ring {
                for slot in snapshot.incidentEdges(at: index) where snapshot.edges[slot].rankEdge.isRankEligible {
                    let edge = snapshot.edges[slot]
                    let other = edge.source == index ? edge.target : edge.source
                    let id = snapshot.nodes[other].id
                    if returned.contains(id) {
                        next.insert(other)
                    } else if hubIDs.contains(id) {
                        hubs.insert(other)
                    }
                }
            }
            ring = next.subtracting(seen)
            seen.formUnion(ring)
        }
        return hubs.count
    }

    private func validate(_ snapshot: GraphSnapshot, request: UUID) async throws {
        try check(request)
        let latest = try await store.vaultExportGeneration()
        try check(request)
        guard latest == snapshot.generation else { throw StoreError.conflict }
    }

    @concurrent private nonisolated static func rank(
        _ snapshot: GraphSnapshot, focusID: String, depth: GraphLocalRank.Depth, excluding excludedIDs: Set<String>
    ) async throws -> GraphLocalRank.Result? {
        guard let focus = snapshot.nodes.firstIndex(where: { $0.id == focusID }) else { return nil }
        return try GraphLocalRank.rank(from: focus, depth: depth, excluding: excludedIDs, in: snapshot)
    }

    private func startBuild(
        _ key: Key, revision request: UUID, permit: GraphWarmPermit? = nil,
        beforeValidation: (@Sendable () async throws -> Void)?
    ) -> Flight {
        let id = UUID()
        let pace: @Sendable () async throws -> Void
        if let permit {
            pace = { [wait] in try await permit.check(orWait: wait) }
        } else {
            pace = wait
        }
        let task = Task.detached(priority: .utility) { [weak self, store, pace] in
            do {
                let snapshot = try await Self.build(store: store, key: key, wait: pace)
                try await beforeValidation?()
                guard let self else { throw CancellationError() }
                try await self.publish(snapshot, key: key, id: id, revision: request)
                return snapshot
            } catch {
                await self?.removeFlight(id)
                throw error
            }
        }
        let flight = Flight(key: key, id: id, task: task, permit: permit)
        flights.append(flight)
        return flight
    }

    private func publish(_ snapshot: GraphSnapshot, key: Key, id: UUID, revision request: UUID) async throws {
        try check(request)
        let latest = try await store.vaultExportGeneration()
        try check(request)
        guard latest == snapshot.generation else { throw StoreError.conflict }
        resident = (key, id, snapshot)
        narrowed = nil
        removeFlight(id)
    }

    private func removeFlight(_ id: UUID) {
        flights.removeAll { $0.id == id }
    }

    private nonisolated static func build(
        store: LocalStore, key: Key, wait: @Sendable () async throws -> Void
    ) async throws -> GraphSnapshot {
        var builder = GraphSnapshot.Builder()
        try await wait()
        var page = try await store.graphViewProjection(scope: key.scope, time: key.time)
        let generation = page.generation
        while true {
            try Task.checkCancellation()
            guard page.generation == generation else { throw StoreError.conflict }
            builder.append(page.rows)
            guard let next = page.next else { break }
            try await wait()
            page = try await store.graphViewProjection(scope: key.scope, time: key.time, after: next)
        }
        return try builder.finish(generation: generation, time: key.time)
    }

    private func waitForObservation() async throws {
        guard !observationReady else { return }
        if observer == nil {
            let id = UUID()
            let task = Task.detached(priority: .utility) { [weak self, store] in
                do {
                    let changes = try await store.observeGraphTimelineChanges()
                    var iterator = changes.makeAsyncIterator()
                    guard try await iterator.next() != nil else { throw StoreError.notOpen }
                    await self?.observationStarted(id)
                    while try await iterator.next() != nil {
                        await self?.observationChanged(id)
                    }
                    await self?.observationEnded(id, error: StoreError.notOpen)
                } catch {
                    await self?.observationEnded(id, error: error)
                }
            }
            observer = (id, task)
        }
        try await withCheckedThrowingContinuation { observationWaiters.append($0) }
    }

    private func observationStarted(_ id: UUID) {
        guard observer?.id == id else { return }
        observationReady = true
        let waiters = observationWaiters
        observationWaiters.removeAll()
        for waiter in waiters { waiter.resume() }
    }

    private func observationChanged(_ id: UUID) {
        guard observer?.id == id else { return }
        invalidate()
    }

    private func observationEnded(_ id: UUID, error: Error) {
        guard observer?.id == id else { return }
        observer = nil
        observationReady = false
        let listeners = snapshotListeners.values
        snapshotListeners.removeAll()
        invalidate()
        for listener in listeners { listener.finish(throwing: error) }
        let waiters = observationWaiters
        observationWaiters.removeAll()
        for waiter in waiters { waiter.resume(throwing: error) }
    }

    private func check(_ request: UUID) throws {
        try Task.checkCancellation()
        guard request == revision else { throw StoreError.conflict }
    }

    var hasResidentSnapshot: Bool { resident != nil }
    /// The dates of the last read that reached the library, and the generation it is known to be exact at.
    var residentTime: GraphTimeFilter? { resident?.key.time }
    var residentGeneration: VaultExportGeneration? { resident?.snapshot.generation }
}

/// Exact global projections only. A local route must rerank at each instant.
nonisolated struct GraphPlay: Sendable {
    static let proofLimit = 125_000
    static let cadence: Duration = .milliseconds(120)
    let presentationID: UUID
    let window: DateInterval
    let union: GraphSnapshot
    let masks: [Date: GraphSnapshot.Visibility]
    fileprivate let frames: [GraphSnapshot]
    private(set) var index = 0
    fileprivate(set) var playing: Bool

    /// Keep both endpoints and the existing 31-frame ceiling. Sample short invitations between daily ticks.
    static func instants(window: DateInterval, invitations: [GraphInvitationProof]) -> [Date] {
        let intervals = max(1, Int(min(30, ceil(window.duration / 86400))))
        var samples: Set<Date> = [window.start, window.end]
        func sample(_ dates: [Date]) {
            let candidates = Set(dates).filter { window.start < $0 && $0 < window.end && !samples.contains($0) }
                .sorted()
            let count = min(31 - samples.count, candidates.count)
            for i in 0..<count { samples.insert(candidates[i * candidates.count / count]) }
        }
        sample(invitations.map { $0.event.interval.start })
        // A recording may have started after its invitation. Sample inside the occurrence too.
        sample(invitations.map { $0.event.interval.start.addingTimeInterval($0.event.interval.duration / 2) })
        sample(invitations.map { $0.event.interval.end })
        sample(
            (1..<intervals).map { window.start.addingTimeInterval(window.duration * Double($0) / Double(intervals)) })
        return samples.sorted()
    }

    var current: GraphSnapshot { frames[index] }
    var atEnd: Bool { index == frames.count - 1 }

    mutating func step(forward: Bool) {
        playing = false
        index = min(frames.count - 1, max(0, index + (forward ? 1 : -1)))
    }

    mutating func tick() {
        guard playing, !atEnd else { return }
        index += 1
        if atEnd { playing = false }
    }

    mutating func toggle() {
        if atEnd { index = 0 }
        playing.toggle()
    }

    init(
        presentationID: UUID, window: DateInterval, frames: [GraphSnapshot], reduceMotion: Bool,
        wait: @Sendable () async throws -> Void
    ) async throws {
        var builder = GraphSnapshot.Builder()
        var variants = [GraphSnapshot.Builder.Variant: Int]()
        var memberships = [Date: [Int]]()
        for frame in frames.reversed() {
            guard case .asOf(let instant) = frame.time else { throw StoreError.conflict }
            memberships[instant] = try await builder.merge(frame, variants: &variants, wait: wait)
        }
        try await wait()
        let union = try builder.finish(generation: frames[0].generation, time: .asOf(window.end))
        var masks = [Date: GraphSnapshot.Visibility]()
        for (instant, slots) in memberships {
            try await wait()
            try Task.checkCancellation()
            var nodes = [Bool](repeating: false, count: union.nodes.count)
            var edges = [Bool](repeating: false, count: union.edges.count)
            for slot in slots {
                let edge = union.edges[slot]
                nodes[edge.source] = true
                nodes[edge.target] = true
                edges[slot] = true
            }
            masks[instant] = GraphSnapshot.Visibility(nodes: nodes, edges: edges)
        }
        self.union = union
        self.masks = masks
        self.presentationID = presentationID
        self.window = window
        self.frames = frames
        playing = !reduceMotion
    }
}

extension GraphStore {
    /// Keep playback out of the committed snapshot cache. Reject oversized timelines as a unit.
    func preparePlay(
        scope: GraphEvidenceScope, generation: VaultExportGeneration, presentationID: UUID,
        window: DateInterval, reduceMotion: Bool, calendarAccess: GraphCalendarSourceAccess? = nil,
        wait: @Sendable () async throws -> Void
    ) async throws -> GraphPlay {
        let request = revision
        try await wait()
        try await waitForObservation()
        try check(request)
        guard window.duration.isFinite, window.duration > 0 else { throw StoreError.conflict }
        let invitations: [GraphInvitationProof]
        if let calendarAccess {
            // The final frame is inclusive, while During uses a half-open range.
            let end = Date(timeIntervalSinceReferenceDate: window.end.timeIntervalSinceReferenceDate.nextUp)
            invitations = try await GraphCalendarProjection.read(
                store: store, access: calendarAccess, time: .during(DateInterval(start: window.start, end: end)),
                wait: wait)
        } else {
            invitations = []
        }
        var frames = [GraphSnapshot]()
        var budget = GraphCalendarProjection.Budget()
        for instant in GraphPlay.instants(window: window, invitations: invitations) {
            let time = GraphTimeFilter.asOf(instant)
            var builder = GraphSnapshot.Builder()
            var cursor: GraphViewProjectionCursor?
            repeat {
                try await wait()
                try check(request)
                let page = try await store.graphViewProjection(scope: scope, time: time, after: cursor)
                try check(request)
                guard page.generation == generation else { throw StoreError.conflict }
                try budget.consume(page.rows.count)
                builder.append(page.rows)
                cursor = page.next
            } while cursor != nil
            try await wait()
            try check(request)
            var frame = try builder.finish(generation: generation, time: time)
            if let calendarAccess {
                let visible = invitations.filter { time.includes($0.evidenceTime) }
                let recordings = try await GraphCalendarProjection.recordings(
                    for: visible, store: store, access: calendarAccess, scope: scope, time: time,
                    budget: &budget, wait: wait)
                guard calendarAccess.mayProceed() else { throw StoreError.conflict }
                frame = try await frame.including(visible, recordings: recordings)
            }
            frames.append(frame)
        }
        let play = try await GraphPlay(
            presentationID: presentationID, window: window, frames: frames, reduceMotion: reduceMotion, wait: wait)
        try await wait()
        try check(request)
        guard try await store.vaultExportGeneration() == generation else { throw StoreError.conflict }
        try check(request)
        guard calendarAccess?.mayProceed() != false else { throw CancellationError() }
        return play
    }
}
