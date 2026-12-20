import AppKit
import ApplicationServices
import HaloCore
import HaloData
import HaloUI
import SwiftUI
import Testing

@testable import Halo

@Suite(.serialized) @MainActor struct GraphLibraryRouteTests {
    @Test func anInboxSourceOpensOverTheInboxAndAPersonOpensInPeople() {
        let library = LibraryWindowModel(store: nil, registry: .shipping, defaults: LibraryTestStore.defaults())
        library.state.ownedSections = [.inbox, .people]
        library.state.select(.section(.inbox))
        library.openGraphSource("person:1")
        #expect(library.state.path.isEmpty)
        library.openGraphSource("note:one")
        #expect(library.state.destination == .section(.inbox) && library.state.path == [.item(.note, "one")])
        library.state.back()
        #expect(library.state.destination == .section(.inbox) && library.state.path.isEmpty)
        library.openGraphSource("meeting:two")
        #expect(library.state.path == [.item(.meeting, "two")])
        library.state.open(.graphIdentity("candidate"))
        #expect(library.state.destination == .section(.people))
    }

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
            #expect(settings.time(for: local, lensRange: nil) == changed)
            #expect(settings.time(for: LocalGraphRoute(focus: focus, time: time), lensRange: nil) == time)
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

    @Test func localGraphOnlyFollowsDatesInheritedFromTheLens() {
        let settings = GraphWindowSettings()
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let range = DateInterval(start: start, duration: 60)
        let next = DateInterval(start: start.addingTimeInterval(60), duration: 60)
        let focus = GraphFocus.note("one")
        let inherited = LocalGraphRoute(focus: focus, time: .during(range), followsLens: true)
        let explicit = LocalGraphRoute(focus: focus, time: .during(range))
        #expect(settings.time(for: inherited, lensRange: next) == .during(next))
        #expect(settings.time(for: explicit, lensRange: next) == .during(range))
        settings.localDates[inherited.id] = .asOf(start)
        #expect(settings.time(for: inherited, lensRange: next) == .asOf(start))
        settings.localDates[explicit.id] = .during(range)
        #expect(settings.time(for: explicit, lensRange: next) == .during(next))
    }

    @Test(arguments: ["endpoint", "focus", "date", "origin"])
    func localCitationWithdrawsWhenItsNeighborhoodChanges(_ change: String) async throws {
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
        let focus = try await store.createNote(
            title: "Focus", body: "[[Journal]]", folderID: folder, at: start)
        let scope = GraphEvidenceScope(notes: .only([plan, journal, focus]), meetings: .only([]))
        let time = GraphTimeFilter.during(nil)
        let projection = try await store.graphViewProjection(scope: scope, time: time)
        let evidence = try #require(projection.rows.first { $0.source.id == "note:\(journal)" }).evidenceID
        let registry = LibrarySectionRegistry(shipped: LibrarySectionRegistry.shipping.shipped.union([.graph]))
        let library = LibraryWindowModel(store: store, registry: registry, defaults: LibraryTestStore.defaults())
        await library.storeOpened()
        let controller = MainWindowController(model: library, graphStore: store)
        library.state.select(.folder(folder))
        let local = LocalGraphRoute(focus: .note(focus), time: time, followsLens: true)
        library.state.path = [local.focus.origin]
        library.state.open(.localGraph(local))
        let citation = LibraryRoute.localGraphCitation(
            LocalGraphCitation(
                route: local, depth: 2, evidenceID: evidence, scope: scope, time: time))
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
        let after = start.addingTimeInterval(1)
        switch change {
        case "date": library.state.lens.range = DateInterval(start: after, duration: 60)
        case "origin": library.state.path.removeAll { $0 == local.focus.origin }
        default: _ = try await store.fileNotes(ids: [change == "focus" ? focus : plan], folderID: nil, at: after)
        }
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

    @Test func aCompanyInspectorShowsWhoWorksThere() async throws {
        let fixture = try await LibraryTestStore()
        defer { fixture.remove() }
        let store = fixture.store
        let start = Date(timeIntervalSince1970: 1_790_000_000)
        let jon = try await store.createGraphIdentity(kind: .person, displayName: "Jon Rivera", at: start).identity
        let acme = try await store.createGraphIdentity(kind: .company, displayName: "Acme", at: start).identity
        _ = try await store.createWorksAt(
            person: jon, company: acme, start: GraphRelationshipBound(instant: start, zone: "UTC", precision: .instant),
            at: start)
        let library = LibraryWindowModel(store: store, registry: .shipping, defaults: LibraryTestStore.defaults())
        library.state.ownedSections = [.people, .graph, .inbox]
        await library.storeOpened()
        let model = GraphSectionModel(store: store, reader: GraphStore(store: store))
        let request = GraphSectionModel.Request(library.state, time: .during(nil), focus: .company(acme.id))
        let read = Task { await model.observe(request) }
        defer { read.cancel() }
        try await waitUntil { if case .ready = model.phase(for: request) { true } else { false } }
        guard case .ready(let result) = model.phase(for: request) else { return }
        #expect(result.focusID == acme.id)
        #expect(Set(result.nodes.map(\.id)) == [acme.id, jon.id])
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
