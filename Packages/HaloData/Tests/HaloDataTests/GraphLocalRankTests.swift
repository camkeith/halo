import Testing

@testable import HaloData

@Suite(.timeLimit(.minutes(1))) struct GraphLocalRankTests {
    private struct Graph: GraphLocalRankSource {
        let nodes: [String?]
        let edges: [GraphLocalRank.Edge?]
        let incident: [[Int]]

        init(_ nodes: [String?], _ edges: [GraphLocalRank.Edge?], incident: [[Int]]? = nil) {
            self.nodes = nodes
            self.edges = edges
            if let incident {
                self.incident = incident
            } else {
                var lists = Array(repeating: [Int](), count: nodes.count)
                for (index, edge) in edges.enumerated() {
                    guard let edge else { continue }
                    lists[edge.source].append(index)
                    lists[edge.target].append(index)
                }
                self.incident = lists
            }
        }

        func nodeID(at index: Int) -> String? { nodes.indices.contains(index) ? nodes[index] : nil }
        func edge(at index: Int) -> GraphLocalRank.Edge? { edges[index] }
        func incidentEdges(at node: Int) -> ArraySlice<Int> { incident[node][...] }
    }

    private func edge(
        _ id: String, _ source: Int, _ target: Int, _ layer: GraphNeighbor.Layer = .authored,
        _ status: GraphNeighbor.Status = .accepted
    ) -> GraphLocalRank.Edge {
        .init(id: id, source: source, target: target, layer: layer, status: status)
    }

    @Test func usesIncidentConnectionsAtEachRequestedDepth() throws {
        let graph = Graph(
            ["focus", "incoming", "meeting", "owner", "beyond"],
            [edge("a", 1, 0), edge("c", 1, 2, .meeting), edge("e", 3, 2, .owner), edge("beyond", 3, 4)])
        let one = try #require(try GraphLocalRank.rank(from: 0, depth: .one, excluding: [], in: graph))
        let two = try #require(try GraphLocalRank.rank(from: 0, depth: .two, excluding: [], in: graph))
        let three = try #require(try GraphLocalRank.rank(from: 0, depth: .three, excluding: [], in: graph))
        #expect(Set(one.nodeIDs) == ["focus", "incoming"])
        #expect(Set(two.nodeIDs) == ["focus", "incoming", "meeting"])
        #expect(Set(three.nodeIDs) == ["focus", "incoming", "meeting", "owner"])
        #expect(!three.resultsTruncated && !three.edgeVisitsTruncated && !three.inspectionsTruncated)
    }

    @Test func scopeAndExclusionsApplyBeforeTraversalAndScoring() throws {
        let clean = Graph(["focus", "kept"], [edge("kept", 0, 1)])
        let noisy = Graph(
            ["focus", "kept", "hub", "behind hub", "owner", nil, "behind scope", "mentions", "ended", "superseded"],
            [
                edge("kept", 0, 1), edge("hub", 0, 2), edge("behind hub", 2, 3), edge("owner", 0, 4, .owner),
                edge("out of scope", 0, 5), edge("behind scope", 5, 6), edge("mention", 1, 7, .mention),
                edge("ended", 0, 8, .meeting, .ended), edge("superseded", 0, 9, .owner, .superseded),
                edge("mention within scope", 0, 1, .mention),
            ])
        let expected = try GraphLocalRank.rank(from: 0, depth: .three, excluding: [], in: clean)
        let actual = try GraphLocalRank.rank(from: 0, depth: .three, excluding: ["hub", "owner"], in: noisy)
        #expect(actual == expected)
        #expect(try GraphLocalRank.rank(from: 2, depth: .one, excluding: ["hub"], in: noisy) == nil)
        #expect(try GraphLocalRank.rank(from: 5, depth: .one, excluding: [], in: noisy) == nil)
    }

    @Test func duplicateProofEdgesDoNotIncreaseRankAndTiesUseStableIDs() throws {
        let baseline = Graph(["focus", "z", "a"], [edge("z-edge", 0, 1), edge("a-edge", 2, 0)])
        let reordered = Graph(
            ["a", "focus", "z"], [edge("a-edge", 0, 1), edge("z-edge", 1, 2), edge("z-edge", 1, 2)])
        let expected = try #require(try GraphLocalRank.rank(from: 0, depth: .two, excluding: [], in: baseline))
        let actual = try GraphLocalRank.rank(from: 1, depth: .two, excluding: [], in: reordered)
        #expect(expected.nodeIDs == ["focus", "a", "z"])
        #expect(actual == expected)
    }

    @Test func keepsEligibleFocusWithoutCurrentEdges() throws {
        let graph = Graph(["focus", "other"], [nil], incident: [[0], [0]])
        let result = try #require(try GraphLocalRank.rank(from: 0, depth: .three, excluding: [], in: graph))
        #expect(result.nodeIDs == ["focus"])
        #expect(!result.resultsTruncated && !result.edgeVisitsTruncated && !result.inspectionsTruncated)
    }

    @Test func distinguishesEdgeVisitAndResultCaps() throws {
        let edges = (0..<5_001).map { edge("edge-\($0)", 0, 1) }
        let exactEdges = Graph(["focus", "target"], Array(edges.prefix(5_000)))
        let extraEdge = Graph(["focus", "target"], edges)
        let exact = try #require(try GraphLocalRank.rank(from: 0, depth: .one, excluding: [], in: exactEdges))
        let clipped = try #require(try GraphLocalRank.rank(from: 0, depth: .one, excluding: [], in: extraEdge))
        #expect(!exact.edgeVisitsTruncated && !exact.resultsTruncated)
        #expect(clipped.edgeVisitsTruncated && !clipped.resultsTruncated && !clipped.inspectionsTruncated)

        let nodes = ["focus"] + (1...150).map { "node-\($0)" }
        let leaves = (1...150).map { edge("edge-\($0)", 0, $0) }
        let full = Graph(Array(nodes.prefix(150)), Array(leaves.prefix(149)))
        let extra = Graph(nodes, leaves)
        let fullRank = try #require(try GraphLocalRank.rank(from: 0, depth: .one, excluding: [], in: full))
        let clippedRank = try #require(try GraphLocalRank.rank(from: 0, depth: .one, excluding: [], in: extra))
        #expect(fullRank.nodeIDs.count == 150 && !fullRank.resultsTruncated)
        #expect(clippedRank.nodeIDs.count == 150 && clippedRank.nodeIDs.contains("focus"))
        #expect(clippedRank.resultsTruncated && !clippedRank.edgeVisitsTruncated && !clippedRank.inspectionsTruncated)
    }

    @Test func boundsScansOfInadmissibleIncidences() throws {
        let graph = Graph(
            ["focus", "mention"], [edge("mention", 0, 1, .mention)],
            incident: [Array(repeating: 0, count: 20_001), []])
        let result = try #require(try GraphLocalRank.rank(from: 0, depth: .one, excluding: [], in: graph))
        #expect(result.nodeIDs == ["focus"])
        #expect(result.inspectionsTruncated && !result.edgeVisitsTruncated && !result.resultsTruncated)
    }

    @Test func cancellationStopsEvenAnIsolatedFocus() async {
        let graph = Graph(["focus"], [])
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try GraphLocalRank.rank(from: 0, depth: .one, excluding: [], in: graph)
        }
        await #expect(throws: CancellationError.self) { try await task.value }
    }
}
