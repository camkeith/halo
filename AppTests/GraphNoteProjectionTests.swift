import Foundation
import HaloCore
import Testing

@testable import Halo
@testable import HaloData

@Suite @MainActor struct GraphNoteProjectionTests {
    @Test func committedMarkdownProjectsOnlyTheLiteralFullName() async throws {
        let fixture = try await LibraryTestStore()
        defer { fixture.remove() }
        let store = fixture.store
        await store.setNoteIndexer(NoteIndexAdapter())
        let date = Date.now
        let body = """
            ---
            person: Zoë Zane
            ---

            🚀 Zoe Zane wrote back.

            `Zoë Zane` and [[Zoë Zane]] and [Zoë Zane](https://example.test).

            ```plain
            Zoë Zane
            ```

            <!-- Zoë Zane -->
            """
        let note = try await store.createNote(title: "Journal", body: body, at: date)
        let adapter = GraphMentionAdapter()
        for _ in 0..<8 {
            if try await store.advanceGraphNoteWork(indexer: adapter, mayProceed: { true }) == .idle { break }
        }
        let person = try await store.createGraphIdentity(kind: .person, displayName: "Zoë Zane", at: date).identity
        for _ in 0..<8 {
            if try await store.advanceGraphNoteWork(indexer: adapter, mayProceed: { true }) == .idle { break }
        }
        let scope = GraphEvidenceScope(notes: .all, meetings: .all, ownerIdentities: true)
        let query = GraphNeighborQuery(nodeID: person.id, scope: scope, time: .during(nil), includeMentions: true)
        let rows = try await store.graphTimeline(query).rows
        let mention = try #require(rows.first)
        #expect(rows.count == 1)
        #expect(mention.layer == .mention && mention.source.id == "note:\(note)")
        let snapshot = try await GraphStore(store: store).load(scope: scope, time: .during(nil))
        #expect(snapshot.edges.contains { $0.id == mention.id })
        let personIndex = try #require(snapshot.nodes.firstIndex { $0.id == person.id })
        #expect(snapshot.acceptedDegrees[personIndex] == 0)
        let anchor = try #require(
            try await store.graphEvidence(id: mention.evidenceID, scope: scope, time: .during(nil)))
        guard case .note(let source, _, let range) = anchor.source else {
            Issue.record("Expected a note span")
            return
        }
        #expect(source == note)
        let expected = (body as NSString).range(of: "Zoe Zane")
        #expect(range == expected.location..<NSMaxRange(expected))
    }
}
