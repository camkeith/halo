import Foundation
import HaloData
import HaloUI
import Testing

@testable import Halo

@Suite @MainActor struct GraphOwnerViewTests {
    @Test(.timeLimit(.minutes(1))) func peopleOwnsTheIdentityRouteAndUndoTracksTheOriginalID() async throws {
        let fixture = try await LibraryTestStore()
        defer { fixture.remove() }
        let store = fixture.store
        let model = LibraryWindowModel(
            store: store, registry: .init(shipped: LibrarySectionRegistry.shipping.shipped.union([.people])),
            defaults: LibraryTestStore.defaults())
        let window = MainWindowController(model: model, graphStore: store)
        defer { window.window.close() }
        #expect(model.state.ownedSections.contains(.people))
        var shipping = LibraryWindowState(registry: .shipping)
        shipping.open(.graphIdentity("unavailable"))
        #expect(shipping.path.isEmpty)
        #expect(!LibrarySectionRegistry.shipping.shipped.contains(.people))
        let owner = LibraryOwnerViews.make(library: model, dictations: nil, graphStore: store)
        #expect(owner(.section(.people)) != nil)

        let edit = try await store.createGraphIdentity(kind: .company, displayName: "River Labs", at: Date())
        #expect(owner(.graphIdentity(edit.identity.id)) != nil)
        model.state.open(.graphIdentity(edit.identity.id))
        #expect(model.state.destination == .section(.people))
        #expect(model.state.path == [.graphIdentity(edit.identity.id)])
        model.state.back()
        #expect(model.state.destination == .section(.people))
        #expect(model.state.path.isEmpty)

        let undo = try #require(window.window.undoManager)
        let updates = try await store.observeOwnerGraphIdentity(id: edit.identity.id)
        var observer = updates.makeAsyncIterator()
        #expect(try await observer.next() == .some(edit.identity))
        model.registerGraphIdentityUndo(changeSetID: edit.changeSetID, name: "New Company")
        undo.undo()
        #expect(try await observer.next() == .some(nil))
        undo.redo()
        let restored = try await observer.next()
        #expect(restored.flatMap { $0 }?.id == edit.identity.id)
    }

    @Test func directoryFollowsEmptyPagesFiltersPagesAndObservesChanges() async throws {
        let fixture = try await LibraryTestStore()
        defer { fixture.remove() }
        let store = fixture.store
        let time = Date()
        // These hidden records fill an entire candidate scan before the first visible page.
        for _ in 0..<81 {
            let edit = try await store.createGraphIdentity(kind: .person, displayName: "Avery", at: time)
            _ = try await store.undoChangeSet(id: edit.changeSetID, at: time.addingTimeInterval(1))
        }
        for _ in 0..<21 {
            _ = try await store.createGraphIdentity(kind: .person, displayName: "River", at: time)
        }
        let company = try await store.createGraphIdentity(kind: .company, displayName: "River Labs", at: time)
        let emptyFirstPage = try await store.ownerGraphDirectory(kind: .person)
        #expect(emptyFirstPage.entries.isEmpty)
        #expect(emptyFirstPage.next != nil)

        let model = GraphOwnerDirectoryModel()
        let observation = Task { await model.observe(store) }
        defer { observation.cancel() }
        try await waitUntil { model.observing }
        await model.load(model.request, from: store)
        #expect(model.entries.count == 20)
        #expect(model.hasMore)
        model.loadMore()
        await model.load(model.request, from: store)
        #expect(Set(model.entries.map(\.id)).count == 21)
        #expect(!model.hasMore)

        model.query = "LABS"
        let previousRequest = model.request
        model.kind = .company
        #expect(model.entries.isEmpty)
        await model.load(previousRequest, from: store)
        #expect(model.loading)
        await model.load(model.request, from: store)
        #expect(model.entries == [company.identity])

        let requestBeforeRename = model.request
        let renamed = try #require(
            await store.renameGraphIdentity(
                id: company.identity.id, expectedRevision: company.identity.revision, to: "Riverside",
                at: time.addingTimeInterval(2)))
        try await waitUntil { model.request != requestBeforeRename }
        await model.load(model.request, from: store)
        #expect(model.entries.isEmpty)
        #expect(!model.loading)
        model.query = ""
        await model.load(model.request, from: store)
        #expect(model.entries == [renamed.identity])

        await store.close()
        try await waitUntil { model.failed }
        #expect(model.entries.isEmpty)
        #expect(!model.hasMore)
    }
}
