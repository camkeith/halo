import AppKit
import ApplicationServices
import HaloCore
import HaloData
import HaloUI
import SwiftUI
import Testing

@testable import Halo

@Suite(.serialized) @MainActor struct GraphLibraryRouteTests {
    @Test func localGraphKeepsTheExactItemAndBackRestoresTheOrigin() {
        let registry = LibrarySectionRegistry(
            shipped: LibrarySectionRegistry.shipping.shipped.union([.graph, .people]))
        let time = GraphTimeFilter.asOf(Date(timeIntervalSince1970: 1_800_000_000))
        let settings = GraphWindowSettings()
        for (focus, destination): (GraphFocus, LibraryDestination) in [
            (.note("one"), .folder("work")), (.meeting("one"), .section(.meetings)),
            (.person("one"), .section(.people)),
        ] {
            let selection: Set<String> = ["selected-row"]
            var state = LibraryWindowState(
                registry: registry, destination: destination, path: [focus.origin], selection: selection,
                ownedSections: [.graph, .people])
            state.lens.query = "Planning"
            let local = LocalGraphRoute(focus: focus, time: time)
            let route = LibraryRoute.localGraph(local)
            state.open(.localGraph(LocalGraphRoute(focus: .note("another"), time: time)))
            #expect(state.path == [focus.origin])
            state.open(route)
            #expect(state.path == [focus.origin, route])
            #expect(state.destination == destination && state.selection == selection)
            #expect(state.lens.query == "Planning")
            let changed = GraphTimeFilter.asOf(Date(timeIntervalSince1970: 1_800_000_060))
            settings.localDates[local.id] = changed
            #expect(settings.time(for: local) == changed)
            #expect(settings.time(for: LocalGraphRoute(focus: focus, time: time)) == time)
            state.back()
            #expect(state.path == [focus.origin])
            #expect(state.destination == destination && state.selection == selection)
        }
        var unavailable = LibraryWindowState(path: [.item(.note, "one")])
        unavailable.open(.localGraph(LocalGraphRoute(focus: .note("one"), time: time)))
        #expect(unavailable.path == [.item(.note, "one")])
    }

    @Test func localGraphIntersectsFolderAndSearchAndWithdrawsRemovedFocus() async throws {
        let fixture = try await LibraryTestStore()
        defer { fixture.remove() }
        let store = fixture.store
        await store.setNoteIndexer(NoteIndexAdapter())
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        try await store.createFolder(name: "Plans", parentID: nil, at: start)
        let folder = try #require(try await store.folders().first).id
        let plan = try await store.createNote(title: "Planning", body: "Status", folderID: folder, at: start)
        let journal = try await store.createNote(
            title: "Journal", body: "Status [[Planning]]", folderID: folder, at: start)
        try await store.createFolder(name: "Subfolder", parentID: folder, at: start)
        let subfolder = try #require(try await store.folders().first { $0.id != folder }).id
        let nested = try await store.createNote(
            title: "Nested", body: "Status [[Planning]]", folderID: subfolder, at: start)
        _ = try await store.createNote(title: "Other folder", body: "Status [[Planning]]", at: start)
        let listing = try await store.graphSourceScope(
            query: "", tagPaths: [], includeNotes: true, includeMeetings: true, ownerIdentities: true,
            calendar: .current, folderID: folder)
        #expect(listing.scope.notes == .only([plan, journal]))
        let registry = LibrarySectionRegistry(shipped: LibrarySectionRegistry.shipping.shipped.union([.graph]))
        var state = LibraryWindowState(registry: registry, destination: .folder(folder))
        state.lens.query = "Status"
        let time = GraphTimeFilter.asOf(start)
        let request = GraphSectionModel.Request(state, time: time, focus: .note(plan))
        let model = GraphSectionModel(store: store, reader: GraphStore(store: store))
        let observation = Task { await model.observe(request) }
        defer { observation.cancel() }
        try await waitUntil {
            guard case .ready = model.phase(for: request) else { return false }
            return true
        }
        guard case .ready(let local) = model.phase(for: request) else { return }
        #expect(Set(local.nodes.map(\.id)) == ["note:\(plan)", "note:\(journal)", "note:\(nested)"])
        #expect(local.snapshot.proofs.filter { $0.source == .note }.count == 2)
        #expect(local.snapshot.time == time)
        #expect(local.scope.meetings == .only([]))
        #expect(local.scope.relationScopes.isEmpty)
        _ = try await store.trashNote(id: plan, at: start.addingTimeInterval(1))
        try await waitUntil {
            if case .focusUnavailable = model.phase(for: request) { return true }
            return false
        }
    }

    @Test func localCitationWithdrawsWhenAnEndpointLeavesTheFolder() async throws {
        let fixture = try await LibraryTestStore()
        defer { fixture.remove() }
        let store = fixture.store
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        await store.setNoteIndexer(NoteIndexAdapter())
        try await store.createFolder(name: "Plans", parentID: nil, at: start)
        let folder = try #require(try await store.folders().first).id
        let plan = try await store.createNote(title: "Plan", body: "Outline", folderID: folder, at: start)
        let journal = try await store.createNote(
            title: "Journal", body: "[[Plan]]", folderID: folder, at: start)
        let scope = GraphEvidenceScope(notes: .only([plan, journal]), meetings: .only([]))
        let time = GraphTimeFilter.asOf(start)
        let projection = try await store.graphViewProjection(scope: scope, time: time)
        let evidence = try #require(projection.rows.first).evidenceID
        let registry = LibrarySectionRegistry(shipped: LibrarySectionRegistry.shipping.shipped.union([.graph]))
        let library = LibraryWindowModel(store: store, registry: registry, defaults: LibraryTestStore.defaults())
        await library.storeOpened()
        let controller = MainWindowController(model: library, graphStore: store)
        library.state.select(.folder(folder))
        let local = LocalGraphRoute(focus: .note(plan), time: time)
        library.state.path = [local.focus.origin]
        library.state.open(.localGraph(local))
        let citation = LibraryRoute.graphCitation(evidenceID: evidence, scope: scope, time: time)
        library.state.open(citation)
        let window = controller.window
        defer { window.close() }
        window.orderFront(nil)
        let content = try #require(window.contentView)
        func editor() -> HaloTextView? {
            content.layoutSubtreeIfNeeded()
            return allViews(in: content).compactMap { $0 as? HaloTextView }.first {
                $0.accessibilityLabel() == "Graph cited note version"
            }
        }
        try await waitUntil { editor()?.string == "[[Plan]]" }
        _ = try await store.fileNotes(ids: [plan], folderID: nil, at: start.addingTimeInterval(1))
        try await waitUntil { editor() == nil }
        #expect(library.state.path.last == citation)
    }

    @Test(.enabled(if: AXIsProcessTrusted())) func protectedMiniGraphOpensItsExactFocusAndCleansUpOnBack() async throws
    {
        let fixture = try await LibraryTestStore()
        defer { fixture.remove() }
        let store = fixture.store
        await store.setNoteIndexer(NoteIndexAdapter())
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let note = try await store.createNote(title: "Plan", body: "Outline", at: start)
        _ = try await store.createNote(title: "Journal", body: "[[Plan]]", at: start)
        let registry = LibrarySectionRegistry(shipped: LibrarySectionRegistry.shipping.shipped.union([.graph]))
        let library = LibraryWindowModel(store: store, registry: registry, defaults: LibraryTestStore.defaults())
        await library.storeOpened()
        let origin = LibraryRoute.item(.note, note)
        let focus = GraphFocus.note(note)
        let time = GraphTimeFilter.asOf(start)
        library.state.ownedSections.insert(.graph)
        library.state.select(.section(.notes))
        library.state.open(origin)
        let content = GraphProtectedPresentation(fence: store.graphPresentationFence) {
            AnyView(
                GraphLocalInspector(
                    library: library, store: store, reader: GraphStore(store: store), settings: GraphWindowSettings(),
                    focus: focus, time: time, admission: nil))
        }
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 520, height: 360), styleMask: [.titled, .resizable],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: content)
        let identifier = "graph-local-mini-\(UUID())"
        window.setAccessibilityIdentifier(identifier)
        defer { window.close() }
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        func button() -> AXUIElement? {
            AXFrames.read(windowIdentifier: identifier).first {
                $0.role == "AXButton" && $0.label == "Show in Graph" && !$0.frame.isEmpty
            }?.element
        }
        try await waitUntil { button() != nil }
        let open = try #require(button())
        try #require(AXUIElementPerformAction(open, kAXPressAction as CFString) == .success)
        try await waitUntil { library.state.path.count == 2 }
        guard case .localGraph(let local)? = library.state.path.last else {
            Issue.record("Show in Graph did not push a local route")
            return
        }
        #expect(library.state.path == [origin, .localGraph(local)])
        #expect(local.focus == focus && local.time == time)
        let owners = LibraryOwnerViews.make(library: library, dictations: nil, graphStore: store)
        #expect(owners(.localGraph(local)) != nil)
        library.state.back()
        #expect(library.state.path == [origin])
        _ = try await store.trashNote(id: note, at: start.addingTimeInterval(1))
        try await waitUntil { button() == nil }
        #expect(library.state.path == [origin])
    }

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
        func titles(_ request: GraphSectionModel.Request) -> [String]? {
            guard case .ready(let result) = model.phase(for: request) else { return nil }
            return result.nodes.map(\.title)
        }

        let retained = request(time: .asOf(end.addingTimeInterval(-1)))
        let readingRetained = Task { await model.observe(retained) }
        defer { readingRetained.cancel() }
        try await waitUntil { titles(retained) == ["Journal", "Plan"] }

        let narrow = request(time: retained.time, query: "Outline")
        #expect(titles(narrow) == nil)
        readingRetained.cancel()
        let readingNarrow = Task { await model.observe(narrow) }
        defer { readingNarrow.cancel() }
        try await waitUntil { titles(narrow) == [] }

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
