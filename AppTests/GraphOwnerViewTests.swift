import AppKit
import CryptoKit
import Foundation
import HaloCore
import HaloUI
import Testing

@testable import Halo
@testable import HaloData

@Suite @MainActor struct GraphOwnerViewTests {
    @Test func workplaceUsesTheDisplayedMinuteWhenTimeIsEnabledWithoutEditing() throws {
        let iso = Date.ISO8601FormatStyle()
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "America/Los_Angeles"))
        // Use the second occurrence of 1:07 AM when the clock falls back.
        let clock = try iso.parse("2026-11-01T09:07:42Z")
        let minute = try iso.parse("2026-11-01T09:07:00Z")
        let midnight = try iso.parse("2026-11-01T07:00:00Z")
        let bound = try #require(GraphRelationshipBound(displayedDate: clock, includesTime: true, calendar: calendar))
        #expect(bound.instant == minute)
        #expect(bound.precision == .instant)
        #expect(bound.zone == calendar.timeZone.identifier)
        let day = try #require(GraphRelationshipBound(displayedDate: clock, includesTime: false, calendar: calendar))
        #expect(day.instant == midnight)
        #expect(day.precision == .day)
    }

    @Test(.timeLimit(.minutes(1))) func peopleTrashSupportsPutBackAndRejectsAnOldDelete() async throws {
        let fixture = try await LibraryTestStore()
        defer { fixture.remove() }
        let store = fixture.store
        let model = LibraryWindowModel(
            store: store, registry: .init(shipped: LibrarySectionRegistry.shipping.shipped.union([.people])),
            defaults: LibraryTestStore.defaults())
        let controller = MainWindowController(model: model, graphStore: store)
        defer { controller.window.close() }
        await model.storeOpened()
        let person = try await store.createGraphIdentity(kind: .person, displayName: "River", at: Date()).identity
        let company = try await store.createGraphIdentity(kind: .company, displayName: "River", at: Date()).identity

        model.state.open(.graphIdentity(person.id))
        model.moveGraphIdentityToTrash(person)
        try await waitUntil { model.state.path.isEmpty && model.state.trashRows.contains { $0.itemID == person.id } }
        let first = try #require(model.state.trashRows.first { $0.itemID == person.id })
        #expect(first.target.ownerRevision != nil)
        #expect(first.target.usesPutBack)
        #expect(model.state.trashNotice?.text == "Moved to Trash")
        #expect(try await store.ownerGraphIdentity(id: person.id) == nil)

        let note = try await store.createNote(title: "Old plan", body: "", at: Date())
        _ = try await store.trashNote(id: note, at: Date())
        let standard = LibraryWindowModel(store: store, defaults: LibraryTestStore.defaults())
        await standard.storeOpened()
        #expect(standard.state.trashRows.map(\.itemID) == [note])
        standard.emptyTrash()
        try await waitUntil { standard.state.trashRows.isEmpty }
        #expect(try await store.trashedGraphIdentities().first?.identity.revision == first.target.ownerRevision)
        await model.reload()
        try await waitUntil { model.state.trashRows.contains { $0.id == first.id } }

        model.makeActions().restore([first.id])
        try await waitUntil { !model.state.trashRows.contains { $0.itemID == person.id } }
        let restored = try #require(try await store.ownerGraphIdentity(id: person.id))
        model.state.open(.graphIdentity(person.id))
        model.moveGraphIdentityToTrash(restored)
        try await waitUntil {
            model.state.trashRows.contains { $0.itemID == person.id && $0.id != first.id }
        }
        let current = try #require(model.state.trashRows.first { $0.itemID == person.id })
        model.makeActions().deleteNow(first.id)
        #expect(try await store.trashedGraphIdentities().first?.identity.revision == current.target.ownerRevision)

        model.makeActions().deleteNow(current.id)
        try await waitUntil {
            store.graphPresentationFence.presentationID != nil
                && !model.state.trashRows.contains { $0.itemID == person.id }
        }
        #expect(try await store.trashedGraphIdentities().isEmpty)
        #expect(try await store.ownerGraphIdentity(id: company.id) == company)
    }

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

    @Test(.timeLimit(.minutes(1))) func opensTheRelationshipCitationAndWithdrawsItAfterTrash() async throws {
        let fixture = try await LibraryTestStore()
        defer { fixture.remove() }
        let store = fixture.store
        await store.setNoteIndexer(NoteIndexAdapter())
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        let identity = try await store.createGraphIdentity(kind: .person, displayName: "Taylor", at: date).identity
        let note = try await store.createNote(title: "Journal", body: "🚀 Rail", at: date)
        let version = try #require(try await store.noteVersionID(id: note))
        let stamp = StoreTime.retrievalStamp(from: date)
        let digest = SHA256.hash(data: Data("Rail".utf8)).map { String(format: "%02x", $0) }.joined()
        try await store.withWrite { db in
            try db.execute(
                sql: """
                    INSERT INTO graph_membership(
                        id,kind,source_id,revision,start_utf16,end_utf16,observed_at,taint
                    ) VALUES ('proof','note',?,?,3,7,?,'first-party')
                    """, arguments: [note, version, stamp])
            try db.execute(sql: "INSERT INTO graph_lineage VALUES ('proof','proof',1)")
            try db.execute(
                sql: """
                    INSERT INTO edge(id,src_key,dst_key,type,layer,recorded_at,status,author)
                    VALUES ('relation',?,?,'ABOUT','E',?,'accepted','owner')
                    """, arguments: [identity.id, NoteGraph.noteKey(note), stamp])
            try db.execute(
                sql: """
                    INSERT INTO edge_evidence(
                        id,edge_id,episode_kind,episode_id,span_start,span_end,observed_at,quote_hash,taint
                    ) VALUES ('proof','relation','note_version',?,3,7,?,?,'first-party')
                    """, arguments: [version, stamp, digest])
            try db.execute(sql: "INSERT INTO graph_edge_lineage VALUES ('proof','proof')")
        }

        let timeline = GraphOwnerTimelineModel()
        let observation = Task { await timeline.observe(store) }
        defer { observation.cancel() }
        try await waitUntil { timeline.observing }
        let time = GraphTimeFilter.asOf(date.addingTimeInterval(0.25))
        timeline.apply(time)
        await timeline.load(timeline.request, from: store, identityID: identity.id)
        let route = try #require(timeline.citation(for: "proof"))
        #expect(route == .graphCitation(evidenceID: "proof", scope: GraphOwnerTimelineModel.scope, time: time))

        let library = LibraryWindowModel(
            store: store, registry: .init(shipped: LibrarySectionRegistry.shipping.shipped.union([.people])),
            defaults: LibraryTestStore.defaults())
        await library.storeOpened()
        let controller = MainWindowController(model: library, graphStore: store)
        library.state.select(.section(.people))
        library.state.open(.graphIdentity(identity.id))
        library.state.open(route)
        let window = controller.window
        window.orderFront(nil)
        defer { window.close() }
        let content = try #require(window.contentView)
        func sourceEditor() -> HaloTextView? {
            allViews(in: content).compactMap { $0 as? HaloTextView }.first {
                $0.accessibilityLabel() == "Graph cited note version"
            }
        }
        try await waitUntil { sourceEditor()?.string == "🚀 Rail" }
        let source = try #require(sourceEditor())
        #expect(source.selectedRange() == NSRange(location: 3, length: 4))
        #expect(library.state.path.last == route)
        _ = try await store.trashNote(id: note, at: date.addingTimeInterval(60))
        try await waitUntil { sourceEditor() == nil && source.string.isEmpty && timeline.citation(for: "proof") == nil }
        await timeline.load(timeline.request, from: store, identityID: identity.id)
        #expect(timeline.rows.isEmpty && !timeline.loading)
        library.state.back()
        #expect(library.state.path.last == .graphIdentity(identity.id))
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
