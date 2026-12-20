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
}
