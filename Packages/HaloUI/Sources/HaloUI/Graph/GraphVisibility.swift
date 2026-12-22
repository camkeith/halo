/// Presentation rules over scoped projection values; never derives eligibility or ranks nodes.
public enum GraphVisibility {
    public struct Node: Sendable {
        public let id: String
        public let isOwner: Bool
        public let isHub: Bool

        public init(id: String, isOwner: Bool = false, isHub: Bool = false) {
            self.id = id
            self.isOwner = isOwner
            self.isHub = isHub
        }
    }

    public enum Layer: Sendable { case a, b, c, d, e }
    public enum Status: Sendable { case accepted, historical, draft }

    public struct Edge: Sendable {
        public let id: String
        public let from: String
        public let to: String
        public let layer: Layer
        public let status: Status
        public let isWeak: Bool

        public init(
            id: String, from: String, to: String, layer: Layer, status: Status = .accepted, isWeak: Bool = false
        ) {
            self.id = id
            self.from = from
            self.to = to
            self.layer = layer
            self.status = status
            self.isWeak = isWeak
        }
    }

    public struct Membership: Equatable, Sendable {
        public let nodeIDs: Set<String>
        public let edgeIDs: Set<String>
    }

    /// One edge of a struct-of-arrays frame, by node index.
    public struct Slot: Sendable {
        public let source: Int
        public let target: Int
        public let layer: Layer
        public let status: Status
        public let isWeak: Bool

        public init(source: Int, target: Int, layer: Layer, status: Status = .accepted, isWeak: Bool = false) {
            self.source = source
            self.target = target
            self.layer = layer
            self.status = status
            self.isWeak = isWeak
        }
    }

    /// A committed projection as parallel arrays, so a large snapshot needs no per-node or per-edge value.
    public struct Frame: Sendable {
        public let nodeCount: Int
        public let owners: Set<Int>
        public let hubs: Set<Int>
        public let edges: [Slot]

        public init(nodeCount: Int, owners: Set<Int> = [], hubs: Set<Int> = [], edges: [Slot]) {
            self.nodeCount = nodeCount
            self.owners = owners
            self.hubs = hubs
            self.edges = edges
        }
    }

    /// What a frame draws: one flag per node and per edge, in the frame's own order.
    public struct Mask: Equatable, Sendable {
        public var nodes: [Bool]
        public var edges: [Bool]

        public init(nodes: [Bool], edges: [Bool]) {
            self.nodes = nodes
            self.edges = edges
        }
    }

    /// A node is a hub when its accepted degree is at least `hubDegreeFloor` and at least `hubMedianMultiple`
    /// times the median accepted degree among nodes with at least one accepted edge (add-graph-view O2). The
    /// relative clause keeps a uniformly dense small library from calling ordinary people hubs.
    public static let hubDegreeFloor = 20
    public static let hubMedianMultiple = 4

    /// Hub indices for one committed snapshot's accepted degrees. Presentation only: it never changes
    /// eligibility, and the producer still supplies the ranked membership.
    public static func hubIndices(acceptedDegrees: [Int]) -> Set<Int> {
        let connected = acceptedDegrees.filter { $0 > 0 }.sorted()
        guard !connected.isEmpty else { return [] }
        let middle = connected.count / 2
        let median =
            connected.count.isMultiple(of: 2)
            ? Double(connected[middle - 1] + connected[middle]) / 2 : Double(connected[middle])
        let bar = max(Double(hubDegreeFloor), median * Double(hubMedianMultiple))
        return Set(acceptedDegrees.indices.filter { Double(acceptedDegrees[$0]) >= bar })
    }

    /// The global rule over a frame. Hubs stay visible unless `hideHubs`; their weak mention and co-occurrence
    /// edges stay culled until one of their endpoints is emphasized by hover or selection.
    public static func global(
        _ frame: Frame, showOwner: Bool = false, hideHubs: Bool = false, emphasized: Set<Int> = []
    ) -> Mask {
        var nodes = [Bool](repeating: true, count: frame.nodeCount)
        for index in nodes.indices {
            nodes[index] =
                frame.owners.contains(index) ? showOwner : !(hideHubs && frame.hubs.contains(index))
        }
        var edges = [Bool](repeating: false, count: frame.edges.count)
        for (slot, edge) in frame.edges.enumerated() {
            guard nodes.indices.contains(edge.source), nodes.indices.contains(edge.target),
                nodes[edge.source], nodes[edge.target], edge.layer != .d, edge.status != .draft
            else { continue }
            let atHub = frame.hubs.contains(edge.source) || frame.hubs.contains(edge.target)
            let shown = emphasized.contains(edge.source) || emphasized.contains(edge.target)
            edges[slot] = !edge.isWeak || !atHub || shown
        }
        return Mask(nodes: nodes, edges: edges)
    }

    public static func global(
        nodes: [Node], edges: [Edge], showOwner: Bool = false, hideHubs: Bool = false,
        emphasizedIDs: Set<String> = []
    ) -> Membership {
        var indices = [String: Int](minimumCapacity: nodes.count)
        for (index, node) in nodes.enumerated() { indices[node.id] = index }
        var slots: [Slot] = []
        var ids: [String] = []
        for edge in edges {
            guard let source = indices[edge.from], let target = indices[edge.to] else { continue }
            slots.append(
                Slot(source: source, target: target, layer: edge.layer, status: edge.status, isWeak: edge.isWeak))
            ids.append(edge.id)
        }
        let frame = Frame(
            nodeCount: nodes.count, owners: Set(nodes.indices.filter { nodes[$0].isOwner }),
            hubs: Set(nodes.indices.filter { nodes[$0].isHub }), edges: slots)
        let mask = global(
            frame, showOwner: showOwner, hideHubs: hideHubs,
            emphasized: Set(emphasizedIDs.compactMap { indices[$0] }))
        return Membership(
            nodeIDs: Set(nodes.indices.lazy.filter { mask.nodes[$0] }.map { nodes[$0].id }),
            edgeIDs: Set(ids.indices.lazy.filter { mask.edges[$0] }.map { ids[$0] }))
    }

    /// `rankedIDs` must come from the producer's scoped, depth-bounded explicit PPR result.
    /// B can decorate that result but cannot add to membership or influence the cap.
    public static func local(
        nodes: [Node], edges: [Edge], rankedIDs: [String], showLayerB: Bool = false
    ) -> Membership {
        let eligible = Set(nodes.lazy.filter { !$0.isHub && !$0.isOwner }.map(\.id))
        var visible = Set<String>()
        for id in rankedIDs where eligible.contains(id) {
            visible.insert(id)
            if visible.count == 150 { break }
        }
        return membership(visible, edges: edges) { edge in
            guard edge.status == .accepted else { return false }
            switch edge.layer {
            case .a, .c, .e: return true
            case .b: return showLayerB
            case .d: return false
            }
        }
    }

    private static func membership(_ visible: Set<String>, edges: [Edge], allows: (Edge) -> Bool) -> Membership {
        var ids = Set<String>()
        for edge in edges where visible.contains(edge.from) && visible.contains(edge.to) && allows(edge) {
            ids.insert(edge.id)
        }
        return Membership(nodeIDs: visible, edgeIDs: ids)
    }
}
