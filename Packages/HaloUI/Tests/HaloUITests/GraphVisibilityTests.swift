import Testing

@testable import HaloUI

struct GraphVisibilityTests {
    @Test func ownerIsHiddenByDefaultAndOtherHubsAreOptIn() {
        let nodes: [GraphVisibility.Node] = [
            .init(id: "owner", isOwner: true, isHub: true), .init(id: "hub", isHub: true), .init(id: "peer"),
        ]
        let links: [GraphVisibility.Edge] = [
            .init(id: "strong", from: "hub", to: "peer", layer: .c),
            .init(id: "owner-edge", from: "owner", to: "peer", layer: .e),
        ]
        let defaults = GraphVisibility.global(nodes: nodes, edges: links)
        #expect(defaults.nodeIDs == ["hub", "peer"])
        #expect(defaults.edgeIDs == ["strong"])
        let showOwner = GraphVisibility.global(nodes: nodes, edges: links, showOwner: true)
        #expect(showOwner.nodeIDs == ["owner", "hub", "peer"])
        #expect(showOwner.edgeIDs == ["owner-edge", "strong"])
        let hideHubs = GraphVisibility.global(nodes: nodes, edges: links, showOwner: true, hideHubs: true)
        #expect(hideHubs.nodeIDs == ["owner", "peer"])
        #expect(hideHubs.edgeIDs == ["owner-edge"])
    }

    @Test func focusRevealsWeakHubEdgesWithoutExpandingScope() {
        let nodes: [GraphVisibility.Node] = [.init(id: "hub", isHub: true), .init(id: "peer")]
        let edges: [GraphVisibility.Edge] = [
            .init(id: "weak", from: "hub", to: "peer", layer: .b, isWeak: true),
            .init(id: "outside", from: "peer", to: "out", layer: .a),
            .init(id: "draft", from: "hub", to: "peer", layer: .c, status: .draft),
            .init(id: "inferred", from: "hub", to: "peer", layer: .d),
            .init(id: "history", from: "hub", to: "peer", layer: .a, status: .historical),
        ]
        let idle = GraphVisibility.global(nodes: nodes, edges: edges)
        let focus = GraphVisibility.global(nodes: nodes, edges: edges, emphasizedIDs: ["peer", "out"])
        #expect(idle.edgeIDs == ["history"])
        #expect(focus.edgeIDs == ["history", "weak"])
        #expect(idle.nodeIDs == focus.nodeIDs)
        #expect(idle == GraphVisibility.global(nodes: nodes, edges: edges))
    }

    @Test func localUsesOnlyBoundedExplicitMembershipAndBIsOptional() {
        let ranked = ["hub", "other-scope"] + (0...151).map { "node-\($0)" }
        let nodes = (0...151).map { GraphVisibility.Node(id: "node-\($0)") } + [.init(id: "hub", isHub: true)]
        let edges: [GraphVisibility.Edge] = [
            .init(id: "authored", from: "node-0", to: "node-1", layer: .a),
            .init(id: "derived", from: "node-0", to: "node-1", layer: .b),
            .init(id: "expansion", from: "node-0", to: "node-151", layer: .b),
            .init(id: "old", from: "node-0", to: "node-1", layer: .e, status: .historical),
        ]
        let explicit = GraphVisibility.local(nodes: nodes, edges: edges, rankedIDs: ranked)
        let withB = GraphVisibility.local(nodes: nodes, edges: edges, rankedIDs: ranked, showLayerB: true)
        #expect(explicit.nodeIDs == Set((0..<150).map { "node-\($0)" }))
        #expect(explicit.nodeIDs == withB.nodeIDs)
        #expect(explicit.edgeIDs == ["authored"])
        #expect(withB.edgeIDs == ["authored", "derived"])
    }

    /// add-graph-view O2: degree 20 and four times the median, measured on nodes with at least one accepted edge.
    @Test func hubsNeedBothTheFloorAndFourTimesTheMedian() {
        // Median 5 among the connected nodes, so the bar is exactly 20.
        let median5 = [0, 5, 5, 5, 5, 19, 20, 21]
        #expect(GraphVisibility.hubIndices(acceptedDegrees: median5) == [6, 7])
        // Median 6 raises the bar to 24, so a degree of 20 is no longer a hub.
        let median6 = [6, 6, 6, 6, 20, 23, 24]
        #expect(GraphVisibility.hubIndices(acceptedDegrees: median6) == [6])
        // A uniformly dense small library has no hub: nothing is four times its neighbours.
        #expect(GraphVisibility.hubIndices(acceptedDegrees: [30, 30, 30, 31]).isEmpty)
        // One very connected node in a sparse library is a hub.
        #expect(GraphVisibility.hubIndices(acceptedDegrees: [1, 1, 1, 40]) == [3])
        // Below the floor, however lopsided.
        #expect(GraphVisibility.hubIndices(acceptedDegrees: [1, 1, 1, 19]).isEmpty)
        #expect(GraphVisibility.hubIndices(acceptedDegrees: []).isEmpty)
        #expect(GraphVisibility.hubIndices(acceptedDegrees: [0, 0]).isEmpty)
    }

    /// The indexed frame is the same rule as the keyed form: one implementation, two shapes.
    @Test func theIndexedFrameMatchesTheKeyedRule() {
        let nodes: [GraphVisibility.Node] = [
            .init(id: "owner", isOwner: true, isHub: true), .init(id: "hub", isHub: true), .init(id: "peer"),
        ]
        let edges: [GraphVisibility.Edge] = [
            .init(id: "weak", from: "hub", to: "peer", layer: .b, isWeak: true),
            .init(id: "strong", from: "hub", to: "peer", layer: .c),
            .init(id: "owner-edge", from: "owner", to: "peer", layer: .e),
        ]
        let frame = GraphVisibility.Frame(
            nodeCount: 3, owners: [0], hubs: [0, 1],
            edges: [
                .init(source: 1, target: 2, layer: .b, isWeak: true),
                .init(source: 1, target: 2, layer: .c),
                .init(source: 0, target: 2, layer: .e),
            ])
        for (showOwner, hideHubs) in [(false, false), (true, false), (false, true), (true, true)] {
            let keyed = GraphVisibility.global(
                nodes: nodes, edges: edges, showOwner: showOwner, hideHubs: hideHubs)
            let mask = GraphVisibility.global(frame, showOwner: showOwner, hideHubs: hideHubs)
            #expect(Set(nodes.indices.filter { mask.nodes[$0] }.map { nodes[$0].id }) == keyed.nodeIDs)
            #expect(Set(edges.indices.filter { mask.edges[$0] }.map { edges[$0].id }) == keyed.edgeIDs)
        }
        // Emphasis reveals the weak hub edge without adding a node.
        let revealed = GraphVisibility.global(frame, emphasized: [2])
        #expect(revealed.edges == [true, true, false])
        #expect(revealed.nodes == [false, true, true])
    }

    /// Hiding hubs removes their edges too, and an out-of-range endpoint is never drawn.
    @Test func hidingAHubRemovesItsEdgesAndBoundsAreChecked() {
        let frame = GraphVisibility.Frame(
            nodeCount: 2, hubs: [0],
            edges: [.init(source: 0, target: 1, layer: .a), .init(source: 1, target: 9, layer: .a)])
        let shown = GraphVisibility.global(frame)
        #expect(shown.nodes == [true, true])
        #expect(shown.edges == [true, false])
        let hidden = GraphVisibility.global(frame, hideHubs: true)
        #expect(hidden.nodes == [false, true])
        #expect(hidden.edges == [false, false])
    }
}
