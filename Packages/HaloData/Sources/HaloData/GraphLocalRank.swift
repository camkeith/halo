/// Indexed adjacency from one committed projection. The producer supplies only current scope/time evidence,
/// or returns nil for ineligible nodes and edges. Incident lists must have stable order for clipped traversals.
public protocol GraphLocalRankSource: Sendable {
    associatedtype IncidentEdges: Collection where IncidentEdges.Element == Int

    func nodeID(at index: Int) -> String?
    func edge(at index: Int) -> GraphLocalRank.Edge?
    func incidentEdges(at node: Int) -> IncidentEdges
}

public enum GraphLocalRank {
    public enum Depth: Int, Sendable {
        case one = 1
        case two
        case three
    }

    public struct Edge: Sendable {
        public let id: String
        public let source: Int
        public let target: Int
        public let layer: GraphNeighbor.Layer
        public let status: GraphNeighbor.Status

        public init(id: String, source: Int, target: Int, layer: GraphNeighbor.Layer, status: GraphNeighbor.Status) {
            self.id = id
            self.source = source
            self.target = target
            self.layer = layer
            self.status = status
        }

        fileprivate var participates: Bool {
            guard status == .accepted else { return false }
            switch layer {
            case .authored, .meeting, .owner: return true
            case .mention: return false
            }
        }
    }

    public struct Result: Equatable, Sendable {
        public let nodeIDs: [String]
        public let edgeVisitsTruncated: Bool
        public let inspectionsTruncated: Bool
        public let resultsTruncated: Bool
    }

    private static let edgeLimit = 5_000
    private static let inspectionLimit = 20_000
    private static let resultLimit = 150
    private static let damping = 0.85
    private static let iterations = 20

    /// Rank the scoped neighborhood of one focus. The caller must supply the scoped hub and owner exclusions.
    /// Local connectivity is undirected. The source retains the direction of each evidence edge.
    public static func rank(
        from focus: Int, depth: Depth, excluding excludedNodeIDs: Set<String>, in graph: some GraphLocalRankSource
    ) throws -> Result? {
        try Task.checkCancellation()
        guard let focusID = graph.nodeID(at: focus), !excludedNodeIDs.contains(focusID) else { return nil }

        var reached = [focus: focusID]
        var frontier = [focus]
        var edges: [String: Edge] = [:]
        var inspections = 0
        var edgeVisitsTruncated = false
        var inspectionsTruncated = false
        traversal: for distance in 0...depth.rawValue {
            var next: [Int] = []
            for node in frontier {
                try Task.checkCancellation()
                for index in graph.incidentEdges(at: node) {
                    if inspections == inspectionLimit {
                        inspectionsTruncated = true
                        break traversal
                    }
                    inspections += 1
                    if inspections.isMultiple(of: 32) { try Task.checkCancellation() }
                    guard let edge = graph.edge(at: index), edge.participates, edges[edge.id] == nil,
                        let other = opposite(node, in: edge),
                        let id = graph.nodeID(at: other), !excludedNodeIDs.contains(id),
                        distance < depth.rawValue || reached[other] != nil
                    else { continue }
                    if edges.count == edgeLimit {
                        edgeVisitsTruncated = true
                        break traversal
                    }
                    edges[edge.id] = edge
                    if reached.updateValue(id, forKey: other) == nil { next.append(other) }
                }
            }
            if next.isEmpty { break }
            frontier = next.sorted { reached[$0, default: ""] < reached[$1, default: ""] }
        }

        let ranked = try scores(from: focus, reached: reached, edges: edges)
        var visible = Array(ranked.prefix(resultLimit))
        if !visible.contains(focus) { visible[visible.count - 1] = focus }
        return Result(
            nodeIDs: visible.compactMap { reached[$0] }, edgeVisitsTruncated: edgeVisitsTruncated,
            inspectionsTruncated: inspectionsTruncated, resultsTruncated: ranked.count > resultLimit)
    }

    private static func opposite(_ node: Int, in edge: Edge) -> Int? {
        guard edge.source != edge.target else { return nil }
        if edge.source == node { return edge.target }
        if edge.target == node { return edge.source }
        return nil
    }

    private static func scores(from focus: Int, reached: [Int: String], edges: [String: Edge]) throws -> [Int] {
        let nodes = reached.keys.sorted { reached[$0, default: ""] < reached[$1, default: ""] }
        var adjacency: [Int: [Int]] = [:]
        for (_, edge) in edges.sorted(by: { $0.key < $1.key }) {
            adjacency[edge.source, default: []].append(edge.target)
            adjacency[edge.target, default: []].append(edge.source)
        }

        var weights = [focus: 1.0]
        for _ in 0..<iterations {
            try Task.checkCancellation()
            var next = [focus: 1 - damping]
            for node in nodes {
                let mass = weights[node, default: 0] * damping
                if let neighbors = adjacency[node] {
                    let share = mass / Double(neighbors.count)
                    for target in neighbors { next[target, default: 0] += share }
                } else {
                    next[focus, default: 0] += mass
                }
            }
            weights = next
        }
        try Task.checkCancellation()
        return nodes.sorted { lhs, rhs in
            let left = weights[lhs, default: 0]
            let right = weights[rhs, default: 0]
            return left == right ? reached[lhs, default: ""] < reached[rhs, default: ""] : left > right
        }
    }
}
