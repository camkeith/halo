import AppKit
import HaloCore
import HaloData
import HaloUI
import Testing

@testable import Halo

@Suite @MainActor struct GraphLibraryRouteTests {
    @Test func graphOwnsItsRootAndCitationWithoutPeople() async throws {
        let fixture = try await LibraryTestStore()
        defer { fixture.remove() }
        let store = fixture.store
        await store.setNoteIndexer(NoteIndexAdapter())
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let plan = try await store.createNote(title: "Plan", body: "Outline", at: start)
        let journal = try await store.createNote(title: "Journal", body: "🚀 [[Plan]]", at: start)
        let scope = GraphEvidenceScope(notes: .only([plan, journal]), meetings: .only([]))
        let time = GraphTimeFilter.asOf(start.addingTimeInterval(1))
        let registry = LibrarySectionRegistry(
            shipped: LibrarySectionRegistry.shipping.shipped.subtracting([.people]).union([.graph]))
        let library = LibraryWindowModel(store: store, registry: registry, defaults: LibraryTestStore.defaults())
        await library.storeOpened()
        let controller = MainWindowController(model: library, graphStore: store)
        let window = controller.window
        defer { window.close() }
        #expect(library.state.ownedSections.contains(.graph))
        #expect(!library.state.ownedSections.contains(.people))
        let owners = LibraryOwnerViews.make(library: library, dictations: nil, graphStore: store)
        #expect(owners(.section(.graph)) != nil)
        #expect(owners(.section(.people)) == nil)

        let connections = GraphOwnerTimelineModel(scope: scope, time: time)
        let observation = Task { await connections.observe(store) }
        defer { observation.cancel() }
        try await waitUntil { connections.observing }
        await connections.load(connections.request, from: store, identityID: "note:\(journal)")
        let proof = try #require(connections.rows.first)
        let route = try #require(connections.citation(for: proof.evidenceID))
        #expect(route == .graphCitation(evidenceID: proof.evidenceID, scope: scope, time: time))
        library.state.select(.section(.graph))
        library.state.open(route)
        window.orderFront(nil)
        let content = try #require(window.contentView)
        try await waitUntil {
            content.layoutSubtreeIfNeeded()
            return allViews(in: content).compactMap { $0 as? HaloTextView }.contains {
                $0.accessibilityLabel() == "Graph cited note version" && $0.string == "🚀 [[Plan]]"
            }
        }
        library.state.back()
        #expect(library.state.destination == .section(.graph) && library.state.path.isEmpty)
    }

    @Test func dateAndSourceChangesReplaceTheListWithoutShowingTheOldRequest() async throws {
        let fixture = try await LibraryTestStore()
        defer { fixture.remove() }
        let store = fixture.store
        await store.setNoteIndexer(NoteIndexAdapter())
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let end = start.addingTimeInterval(60)
        _ = try await store.createNote(title: "Plan", body: "Outline", at: start)
        let journal = try await store.createNote(title: "Journal", body: "[[Plan]]", at: start)
        try await store.commitNote(id: journal, title: "Journal", body: "New draft", author: .owner, at: end)
        let model = GraphSectionModel(store: store, reader: GraphStore(store: store))

        func request(time: GraphTimeFilter, query: String = "") -> GraphSectionModel.Request {
            GraphSectionModel.Request(
                query: query, tagPaths: [], includeNotes: true, includeMeetings: false, ownerIdentities: false,
                calendar: .current, time: time)
        }
        func content(_ request: GraphSectionModel.Request) -> GraphSectionModel.Content? {
            guard case .ready(let result) = model.phase(for: request) else { return nil }
            return result
        }
        func titles(_ request: GraphSectionModel.Request) -> [String]? { content(request)?.nodes.map(\.title) }

        let retained = request(time: .asOf(end.addingTimeInterval(-1)))
        let readingRetained = Task { await model.observe(retained) }
        defer { readingRetained.cancel() }
        try await waitUntil { titles(retained) == ["Journal", "Plan"] }
        let initial = try #require(content(retained))
        let pinned = try #require(initial.nodes.first?.id)
        #expect(model.commitWebPin(node: pinned, position: SIMD2(8, 4), presentationID: initial.presentationID))

        let narrow = request(time: retained.time, query: "Outline")
        #expect(titles(narrow) == nil)
        readingRetained.cancel()
        let readingNarrow = Task { await model.observe(narrow) }
        defer { readingNarrow.cancel() }
        try await waitUntil { titles(narrow) == [] }
        #expect(model.webPins.isEmpty)

        let exactEnd = request(time: .asOf(end))
        readingNarrow.cancel()
        let readingEnd = Task { await model.observe(exactEnd) }
        defer { readingEnd.cancel() }
        try await waitUntil { titles(exactEnd) == [] }

        readingEnd.cancel()
        let observingDeletion = Task { await model.observe(retained) }
        defer { observingDeletion.cancel() }
        try await waitUntil { titles(retained) == ["Journal", "Plan"] }
        _ = try await store.trashNote(id: journal, at: end.addingTimeInterval(60))
        try await waitUntil { titles(retained) == [] }

        await store.close()
        try await waitUntil {
            if case .failed = model.phase(for: retained) { return true }
            return false
        }
        #expect(titles(retained) == nil)
    }
}
