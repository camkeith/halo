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

    public static func global(
        nodes: [Node], edges: [Edge], showOwner: Bool = false, hideHubs: Bool = false,
        emphasizedIDs: Set<String> = []
    ) -> Membership {
        let visible = Set(nodes.lazy.filter { $0.isOwner ? showOwner : !(hideHubs && $0.isHub) }.map(\.id))
        let hubs = Set(nodes.lazy.filter(\.isHub).map(\.id))
        return membership(visible, edges: edges) { edge in
            guard edge.layer != .d, edge.status != .draft else { return false }
            let atHub = hubs.contains(edge.from) || hubs.contains(edge.to)
            let emphasized = emphasizedIDs.contains(edge.from) || emphasizedIDs.contains(edge.to)
            return !edge.isWeak || !atHub || emphasized
        }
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
