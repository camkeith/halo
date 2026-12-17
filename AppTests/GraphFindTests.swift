import Foundation
import Testing

@testable import Halo
@testable import HaloData

@Suite @MainActor struct GraphFindTests {
    @Test func retainsEveryScopedDuplicateInOrder() async throws {
        let nodes = (0...200).map { index in
            GraphNodeSummary(
                id: String(index), kind: index == 200 ? .person : .note, title: "Café", taint: .firstParty)
        }
        let request = GraphFind("  AFÉ\n", presentationID: UUID())
        let results = try await request.matches(in: nodes) {}
        #expect(results == nodes)
        let narrowed = GraphFind("cafe", presentationID: request.presentationID)
        let scoped = try await narrowed.matches(in: [nodes[200]]) {}
        #expect(scoped == [nodes[200]])
    }

    @Test func staleOrClearedResultsCannotReplaceSelection() async throws {
        let id = UUID()
        let request = GraphFind("Ada", presentationID: id)
        #expect(request.accepts(request, isCurrent: true, hasPreview: false))
        #expect(!request.accepts(request, isCurrent: false, hasPreview: false))
        #expect(!request.accepts(request, isCurrent: true, hasPreview: true))
        let replaced = GraphFind("Ada", presentationID: UUID())
        #expect(!request.accepts(replaced, isCurrent: true, hasPreview: false))
        let cleared = GraphFind("  ", presentationID: id)
        #expect(!request.accepts(cleared, isCurrent: true, hasPreview: false))
        #expect(!cleared.accepts(cleared, isCurrent: true, hasPreview: false))
        let results = try await cleared.matches(in: []) { Issue.record("Clearing should skip work") }
        #expect(results.isEmpty)
    }
}
