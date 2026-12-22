import AppKit
import HaloCore
import HaloModels
import HaloUI
import SwiftUI
import Testing

@testable import Halo
@testable import HaloData

/// Hub presentation metadata and the Hide hubs control (add-graph-view 2.3, 3.3, spec "Hide the owner and hubs").
/// Nothing here changes eligibility: the committed projection decides membership and these rules decide the
/// picture. Graph as list, Find and Connections stay complete over the same scope (D5).
@Suite(.timeLimit(.minutes(2))) @MainActor struct GraphHubVisibilityTests {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private let scope = GraphEvidenceScope(notes: .all, meetings: .all, ownerIdentities: true)

    /// `sources` notes each link to one Plan note, which also mentions Jon Rivera, so Plan's accepted degree is
    /// `sources` and its only weak edge is the mention. `body` can give the notes other words.
    private func makeLibrary(
        sources: Int, body: (Int) -> String = { _ in "See [[Plan]]" }
    ) async throws -> (fixture: LibraryTestStore, plan: String, person: String, others: [String]) {
        let fixture = try await LibraryTestStore()
        let store = fixture.store
        await store.setNoteIndexer(NoteIndexAdapter())
        let person = try await store.createGraphIdentity(kind: .person, displayName: "Jon Rivera", at: start)
            .identity
        let plan = try await store.createNote(title: "Plan", body: "Jon Rivera owns the rollout.", at: start)
        var others: [String] = []
        for index in 0..<sources {
            others.append(
                try await store.createNote(
                    title: "Source \(index)", body: body(index), at: start.addingTimeInterval(Double(index + 1))))
        }
        let adapter = GraphMentionAdapter(detect: { _ in [] })
        for _ in 0..<(sources * 4 + 32) {
            if try await store.advanceGraphNoteWork(indexer: adapter, mayProceed: { true }) == .idle { break }
        }
        return (fixture, NoteGraph.noteKey(plan), person.id, others.map(NoteGraph.noteKey))
    }

    @Test func aDenseNodeIsAHubAndASparseLibraryHasNone() async throws {
        let dense = try await makeLibrary(sources: 25)
        defer { dense.fixture.remove() }
        let snapshot = try await GraphStore(store: dense.fixture.store).load(scope: scope, time: .during(nil))
        let planIndex = try #require(snapshot.nodes.firstIndex { $0.id == dense.plan })
        #expect(snapshot.acceptedDegrees[planIndex] == 25)
        #expect(snapshot.hubIDs == [dense.plan])

        let sparse = try await makeLibrary(sources: 3)
        defer { sparse.fixture.remove() }
        let small = try await GraphStore(store: sparse.fixture.store).load(scope: scope, time: .during(nil))
        // Nothing clears the degree floor, so there is no hub and the Hide hubs chip is not drawn at all.
        #expect(small.hubIDs.isEmpty)
        #expect(small.presentationMask(hubIDs: [], hideHubs: false).nodes.allSatisfy { $0 })
    }

    @Test func aHubStaysVisibleWithItsWeakEdgesCulledUntilSelection() async throws {
        let library = try await makeLibrary(sources: 25)
        defer { library.fixture.remove() }
        let snapshot = try await GraphStore(store: library.fixture.store).load(scope: scope, time: .during(nil))
        let planIndex = try #require(snapshot.nodes.firstIndex { $0.id == library.plan })
        let personIndex = try #require(snapshot.nodes.firstIndex { $0.id == library.person })
        let mention = try #require(snapshot.edges.firstIndex { $0.layer == .mention })
        #expect(snapshot.edges[mention].source == planIndex)
        #expect(snapshot.edges[mention].target == personIndex)

        let mask = snapshot.presentationMask(hubIDs: snapshot.hubIDs, hideHubs: false)
        // The hub and the mentioned person stay nodes; only the weak edge at the hub is culled.
        #expect(mask.nodes.allSatisfy { $0 })
        #expect(!mask.edges[mention])
        #expect(snapshot.edges.indices.filter { !mask.edges[$0] } == [mention])

        // Hover or selection on either endpoint reveals it, and nothing else changes.
        for emphasis in [planIndex, personIndex] {
            let revealed = snapshot.revealing([emphasis], in: mask)
            #expect(revealed.edges.allSatisfy { $0 })
            #expect(revealed.nodes == mask.nodes)
        }
        #expect(snapshot.revealing([], in: mask).edges == mask.edges)

        // Hiding hubs removes the hub and the edges that would dangle, and keeps every other node.
        let hidden = snapshot.presentationMask(hubIDs: snapshot.hubIDs, hideHubs: true)
        #expect(!hidden.nodes[planIndex])
        #expect(hidden.nodes.indices.filter { !hidden.nodes[$0] } == [planIndex])
        #expect(!hidden.edges.contains(true))
        // A hidden hub cannot be revealed by emphasis: the rule adds no node.
        #expect(snapshot.revealing([planIndex, personIndex], in: hidden).edges == hidden.edges)
    }

    /// Reviewer O2-local: hubs are measured in the full scope frame, not in the compacted neighbourhood whose
    /// degrees are recomputed over the retained edges only.
    @Test func localRankExcludesHubsButNeverTheFocus() async throws {
        let library = try await makeLibrary(sources: 25)
        defer { library.fixture.remove() }
        let reader = GraphStore(store: library.fixture.store)
        let source = try #require(library.others.first)

        let fromSource = try await reader.localNeighborhood(
            focusID: source, depth: .three, excluding: [], scope: scope, time: .during(nil))
        let neighbourhood = try #require(fromSource)
        #expect(neighbourhood.hubIDs == [library.plan])
        #expect(!neighbourhood.ranking.nodeIDs.contains(library.plan))
        #expect(neighbourhood.ranking.nodeIDs == [source])
        // The compacted snapshot measures its own degrees, so it cannot name the hub. The carried set can.
        #expect(neighbourhood.snapshot.hubIDs.isEmpty)
        #expect(neighbourhood.leftOutHubs == 1)
        // What a local Graph cannot offer: the hub is in neither its list nor its Find. The page names the way there.
        #expect(!neighbourhood.snapshot.nodes.contains { $0.id == library.plan })

        // Its own page still opens: the focus is never excluded by the hub rule.
        let fromHub = try await reader.localNeighborhood(
            focusID: library.plan, depth: .one, excluding: [], scope: scope, time: .during(nil))
        let hub = try #require(fromHub)
        #expect(hub.focusID == library.plan)
        #expect(hub.ranking.nodeIDs.contains(library.plan))
        #expect(hub.hubIDs == [library.plan])
        #expect(hub.leftOutHubs == 0)
        // The global snapshot and the compacted one agree about which node is the hub.
        let global = try await reader.load(scope: scope, time: .during(nil))
        #expect(global.hubIDs == hub.hubIDs)
        // The carried set drives the canvas rule after compaction: the weak edge at the focus stays culled, and
        // the focus itself is drawn.
        #expect(hub.snapshot.nodes.contains { $0.id == library.plan })
        let mask = hub.snapshot.presentationMask(hubIDs: hub.hubIDs, hideHubs: false)
        #expect(mask.nodes.allSatisfy { $0 })
    }

    private final class Resources: LanguageModelInstalls {
        var readiness: [ModelSpec.ID: ModelReadiness] { [:] }
        var isGuardHeld: Bool { false }
        func register(_ specs: [ModelSpec]) {}
        func guardChanges() -> AsyncStream<Bool> { AsyncStream { _ in } }
    }

    /// The buttons of a window by name. SwiftUI draws a plain one without an `NSButton` and lists it only in the tree it
    /// publishes to an assistive client, so the app is told that one is running before the window is made, until `close`.
    @MainActor private struct Page {
        let window: NSWindow

        init(_ makeWindow: () -> NSWindow) {
            let app = NSApplication.shared
            app.setValue(true, forKey: "accessibilityEnabled")
            app.perform(NSSelectorFromString("setAccessibilityEnhancedUserInterface:"), with: NSNumber(value: true))
            window = makeWindow()
            window.orderFront(nil)
        }

        func close() {
            window.close()
            let app = NSApplication.shared
            app.perform(NSSelectorFromString("setAccessibilityEnhancedUserInterface:"), with: NSNumber(value: false))
            app.setValue(false, forKey: "accessibilityEnabled")
        }

        private var buttons: [(title: String, node: NSObject)] {
            guard let content = window.contentView else { return [] }
            content.layoutSubtreeIfNeeded()
            var found: [(title: String, node: NSObject)] = []
            var pending: [NSObject] = [content]
            var visited = Set<ObjectIdentifier>()
            while let node = pending.popLast() {
                guard visited.insert(ObjectIdentifier(node)).inserted else { continue }
                func read(_ name: String) -> Any? {
                    let selector = NSSelectorFromString(name)
                    return node.responds(to: selector) ? node.perform(selector)?.takeUnretainedValue() : nil
                }
                if read("accessibilityRole") as? String == NSAccessibility.Role.button.rawValue {
                    let label = read("accessibilityLabel") as? String ?? ""
                    found.append((label.isEmpty ? read("accessibilityTitle") as? String ?? "" : label, node))
                }
                pending += (read("accessibilityChildren") as? [Any] ?? []).compactMap { $0 as? NSObject }
            }
            return found
        }

        func offers(_ title: String) -> Bool { buttons.contains { $0.title == title } }

        func press(_ title: String) throws {
            let buttons = buttons
            let node = try #require(
                buttons.first { $0.title == title }?.node, "The window has \(buttons.map(\.title))")
            _ = node.perform(NSSelectorFromString("accessibilityPerformPress"))
        }
    }

    /// A window that shows `focus` in the inspector of its own page, or in the local Graph opened from there.
    private func localWindow(
        _ focus: GraphFocus, time: GraphTimeFilter, fullPage: Bool, library: LibraryWindowModel, store: LocalStore,
        settings: GraphWindowSettings, admission: GraphCanvasAdmission? = nil
    ) -> Page {
        library.state.ownedSections.insert(.graph)
        library.state.select(.section(.notes))
        library.state.open(focus.origin)
        let local = LocalGraphRoute(focus: focus, time: time)
        if fullPage { library.state.open(.localGraph(local)) }
        let reader = GraphStore(store: store)
        let content = GraphProtectedPresentation(fence: store.graphPresentationFence) {
            fullPage
                ? AnyView(
                    GraphSectionRoot(
                        library: library, store: store, reader: reader, settings: settings, admission: admission,
                        local: local))
                : AnyView(
                    GraphLocalInspector(
                        library: library, store: store, reader: reader, settings: settings, focus: focus, time: time,
                        admission: admission))
        }
        return Page {
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 900, height: 600), styleMask: [.titled, .resizable],
                backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: content)
            return window
        }
    }

    private func openedLibrary(_ store: LocalStore) async -> LibraryWindowModel {
        let library = LibraryWindowModel(
            store: store, registry: .init(shipped: LibrarySectionRegistry.shipping.shipped.union([.notes, .graph])),
            defaults: LibraryTestStore.defaults())
        await library.storeOpened()
        return library
    }

    /// The page that leaves out a hub says to open Graph, and its own button does that. Graph opens on the page's dates
    /// and has the hub, which Hide hubs no longer hides.
    @Test(arguments: [false, true]) func theGraphWithALeftOutHubIsOneClickAway(_ fullPage: Bool) async throws {
        let made = try await makeLibrary(sources: 25)
        defer { made.fixture.remove() }
        let store = made.fixture.store
        let library = await openedLibrary(store)
        let settings = GraphWindowSettings()
        settings.hideHubs = true
        let time = GraphTimeFilter.asOf(start.addingTimeInterval(60))
        let note = GraphFocus.note(String(made.others[0].dropFirst("note:".count)))
        let page = localWindow(
            note, time: time, fullPage: fullPage, library: library, store: store, settings: settings)
        defer { page.close() }
        try await waitUntil { page.offers("Open Graph") }
        try page.press("Open Graph")
        try await waitUntil { library.state.destination == .section(.graph) }
        #expect(library.state.path.isEmpty)
        #expect(!settings.hideHubs)
        #expect(settings.globalTime(in: library.state) == time)

        let model = GraphSectionModel(store: store, reader: GraphStore(store: store))
        let request = GraphSectionModel.Request(
            library.state, time: settings.globalTime(in: library.state), focus: nil)
        let reading = Task { await model.observe(request) }
        defer { reading.cancel() }
        var loaded: GraphSectionModel.Content?
        try await waitUntil {
            if case .ready(let content) = model.phase(for: request) { loaded = content }
            return loaded != nil
        }
        let content = try #require(loaded)
        #expect(content.hubIDs == [made.plan])
        #expect(content.nodes.contains { $0.id == made.plan })
        let found = try await GraphFind("Plan", presentationID: UUID()).matches(in: content.nodes, admit: {})
        #expect(found.map(\.id) == [made.plan])
    }

    /// Going to the global Graph takes the page's dates along and leaves a Lens that has them alone.
    @Test func openingGraphFromAPageKeepsItsDates() async throws {
        let fixture = try await LibraryTestStore()
        defer { fixture.remove() }
        let library = await openedLibrary(fixture.store)
        library.state.ownedSections = [.notes]
        let settings = GraphWindowSettings()
        library.state.select(.section(.notes))
        library.state.lens.rangePreset = .last7Days
        settings.openGraph(at: settings.globalTime(in: library.state), in: library)
        #expect(library.state.destination == .section(.notes))

        library.state.ownedSections.insert(.graph)
        settings.openGraph(at: settings.globalTime(in: library.state), in: library)
        #expect(library.state.destination == .section(.graph) && library.state.lens.rangePreset == .last7Days)

        settings.openGraph(at: .asOf(start), in: library)
        #expect(settings.asOf == start && library.state.lens.rangePreset == .last7Days)

        let range = DateInterval(start: start, duration: 60)
        settings.openGraph(at: .during(range), in: library)
        #expect(settings.asOf == nil && library.state.lens.range == range)
        settings.openGraph(at: .during(nil), in: library)
        #expect(settings.globalTime(in: library.state) == .during(nil))
    }

    /// Show List in an inspector has a way back. Only the full page has the Canvas and List control.
    @Test func anInspectorReturnsFromItsListToTheCanvas() async throws {
        let made = try await makeLibrary(sources: 45)
        defer { made.fixture.remove() }
        let store = made.fixture.store
        let library = await openedLibrary(store)
        let plan = GraphFocus.note(String(made.plan.dropFirst("note:".count)))
        let page = localWindow(
            plan, time: .during(nil), fullPage: false, library: library, store: store, settings: GraphWindowSettings(),
            admission: GraphCanvasAdmission(gate: NotesWorkGate(), resources: Resources()))
        defer { page.close() }
        try await waitUntil { page.offers("Show List") }
        #expect(!page.offers("Show Canvas"))
        try page.press("Show List")
        try await waitUntil { page.offers("Show Canvas") }
        #expect(!page.offers("Show List"))
        try page.press("Show Canvas")
        try await waitUntil { page.offers("Show List") }
        #expect(!page.offers("Show Canvas"))
    }

    /// The rule leaves out a hub only where the depth would have reached it.
    @Test func aHubPastTheDepthIsNotCountedAsLeftOut() async throws {
        // Source 25 reaches Plan through Source 24, in two steps.
        let library = try await makeLibrary(sources: 26) { $0 == 25 ? "See [[Source 24]]" : "See [[Plan]]" }
        defer { library.fixture.remove() }
        let reader = GraphStore(store: library.fixture.store)
        let far = try #require(library.others.last)
        for (depth, count) in [(GraphLocalRank.Depth.one, 0), (.two, 1), (.three, 1)] {
            let found = try await reader.localNeighborhood(
                focusID: far, depth: depth, excluding: [], scope: scope, time: .during(nil))
            let local = try #require(found)
            #expect(local.hubIDs == [library.plan])
            #expect(Set(local.ranking.nodeIDs) == Set(library.others.suffix(2)))
            #expect(local.leftOutHubs == count, "depth \(depth.rawValue)")
        }
    }

    /// Mentions are all that connects a person to the notes that name them. In a month past the cap the person every
    /// note names is the most connected item, and an item with a link or two is what goes (spec: the global Graph keeps
    /// a frequent attendee).
    @Test func aFullRowKeepsThePersonEveryNoteNames() async throws {
        let library = try await makeLibrary(sources: 44) { index in
            "Jon Rivera agreed. See [[\(index == 0 ? "Plan" : "Source \(index - 1)")]]"
        }
        defer { library.fixture.remove() }
        let snapshot = try await GraphStore(store: library.fixture.store).load(scope: scope, time: .during(nil))
        let person = try #require(snapshot.nodes.firstIndex { $0.id == library.person })
        #expect(snapshot.nodes.count == 46)
        #expect(snapshot.acceptedDegrees[person] == 0 && snapshot.acceptedDegrees.max() == 2)
        #expect(snapshot.incidentEdges(at: person).count == 45)
        // Being named often makes nobody a hub.
        #expect(snapshot.hubIDs.isEmpty)
        let scene = try await GraphCanvasScene.build(
            snapshot: snapshot, calendar: .current, presentationID: UUID(), hubIDs: snapshot.hubIDs)
        #expect(scene.presentation.nodes.count { $0 } == GraphLayout.bandLimit)
        #expect(scene.strata?.more.values.reduce(0, +) == 6)
        #expect(scene.presentation.nodes[person])
        // Every other item the row draws keeps its mention, so the picture shows why Jon is in it.
        let drawn = snapshot.incidentEdges(at: person).filter { scene.presentation.edges[$0] }
        #expect(drawn.count == GraphLayout.bandLimit - 1)
    }

    /// O2: a dense Strata band draws forty items and counts the rest. The rest stay in the list and in Find, and
    /// selecting one draws it at the end of its own row.
    @Test func aDenseBandDrawsFortyAndASelectionRevealsAnotherItem() async throws {
        let library = try await makeLibrary(sources: 45)
        defer { library.fixture.remove() }
        let snapshot = try await GraphStore(store: library.fixture.store).load(scope: scope, time: .during(nil))
        // Plan, its 45 sources and the mentioned person, all in one month.
        #expect(snapshot.nodes.count == 47)
        let pinned = try #require(library.others.max())
        func build(_ layout: GraphCanvasScene.Layout, hideHubs: Bool = false) async throws -> GraphCanvasScene {
            try await GraphCanvasScene.build(
                snapshot: snapshot, calendar: .current, presentationID: UUID(), layout: layout,
                hubIDs: snapshot.hubIDs, hideHubs: hideHubs, strataPins: [pinned: 12])
        }
        let scene = try await build(.strata)
        let planIndex = try #require(snapshot.nodes.firstIndex { $0.id == library.plan })
        let pinnedIndex = try #require(snapshot.nodes.firstIndex { $0.id == pinned })
        // Every item but Plan has one connection, so ids decide which seven go.
        let leftOut = snapshot.nodes.indices.filter(scene.isCapped)
        let cappedIndex = try #require(leftOut.first { snapshot.nodes[$0].id != library.person })
        let capped = snapshot.nodes[cappedIndex]
        #expect(scene.presentation.nodes.count { $0 } == GraphLayout.bandLimit)
        #expect(scene.strata?.more.values.reduce(0, +) == 7)
        #expect(scene.strata?.bands.count == GraphLayout.bandLimit)
        #expect(scene.strata?.points.count == GraphLayout.bandLimit)
        // The most connected item and a pinned one are kept.
        #expect(leftOut.count == 7)
        #expect(scene.presentation.nodes[planIndex])
        #expect(scene.presentation.nodes[pinnedIndex])
        #expect(scene.positions[pinnedIndex].x == 12)
        #expect(leftOut.allSatisfy { !scene.presentation.nodes[$0] })
        #expect(scene.positions.allSatisfy { $0.x.isFinite && $0.y == 0 })
        for (slot, edge) in scene.edges.enumerated() where scene.presentation.edges[slot] {
            #expect(scene.presentation.nodes[edge.source] && scene.presentation.nodes[edge.target])
        }

        // Nothing is dropped from the scene's items: the list and Find read the same complete snapshot.
        #expect(scene.nodes.map(\.id) == snapshot.nodes.map(\.id))
        let found = try await GraphFind(capped.title, presentationID: UUID()).matches(in: snapshot.nodes, admit: {})
        #expect(found.contains { $0.id == capped.id })
        let revealed = scene.visibility(selected: cappedIndex, emphasized: [], in: snapshot)
        #expect(revealed.nodes[cappedIndex])
        #expect(revealed.nodes.count { $0 } == GraphLayout.bandLimit + 1)
        let link = try #require(snapshot.incidentEdges(at: cappedIndex).first)
        #expect(!scene.presentation.edges[link] && revealed.edges[link])
        let rowEnd = try #require(
            scene.positions.indices.filter { scene.presentation.nodes[$0] }.map { scene.positions[$0].x }.max())
        #expect(scene.positions[cappedIndex].x == rowEnd + GraphLayout.restingDistance)
        // Hovering or focusing cannot draw it, and clearing the selection restores the default picture.
        #expect(scene.visibility(selected: nil, emphasized: [cappedIndex], in: snapshot) == scene.presentation)

        // The focus of a local Graph keeps its place in a full row. Without its pin this item ranks last.
        for (focus, drawn) in [(nil, false), (pinned, true)] as [(String?, Bool)] {
            let local = try await GraphCanvasScene.build(
                snapshot: snapshot, calendar: .current, presentationID: UUID(), hubIDs: snapshot.hubIDs,
                focusID: focus)
            #expect(local.presentation.nodes[pinnedIndex] == drawn)
            #expect(local.presentation.nodes.count { $0 } == GraphLayout.bandLimit)
        }

        // Web has no rows, so it has no cap.
        let web = try await build(.web)
        #expect(web.presentation.nodes.allSatisfy { $0 })
        #expect(web.capped.isEmpty)

        // A hidden hub takes no part in the layout, leaves no margin in the fit, and no selection draws it.
        let hidden = try await build(.web, hideHubs: true)
        #expect(!hidden.isPlaced(planIndex))
        #expect(hidden.webPositions?.count == 46 && hidden.webPositions?[library.plan] == nil)
        #expect(!hidden.visibility(selected: planIndex, emphasized: [], in: snapshot).nodes[planIndex])
        let size = CGSize(width: 400, height: 300)
        let drawn = GraphFit(hidden.nodes.indices.filter(hidden.isPlaced).map { hidden.positions[$0] }, size: size)
        #expect(hidden.fit(in: size).center == drawn.center && hidden.fit(in: size).scale == drawn.scale)

        // The hidden hub stands at the origin. With everything else pinned far from there, a fit that counted it would
        // show an empty margin and a crowd at the edge.
        var pins: [String: SIMD2<Double>] = [:]
        for (index, node) in snapshot.nodes.enumerated() where node.id != library.plan {
            pins[node.id] = SIMD2(5_000 + Double(index), 5_000)
        }
        let far = try await GraphCanvasScene.build(
            snapshot: snapshot, calendar: .current, presentationID: UUID(), layout: .web, hubIDs: snapshot.hubIDs,
            hideHubs: true, webPins: pins)
        #expect(far.positions[planIndex] == .zero)
        #expect(far.fit(in: size).center.x >= 5_000)
    }

    /// A culled edge or an item past the cap is not on screen, so the pointer must not find it.
    @Test func pointerHitsIgnoreWhatTheFrameDoesNotDraw() async throws {
        let size = CGSize(width: 232, height: 232)
        let points: [SIMD2<Double>] = [SIMD2(-1, 0), SIMD2(1, 0), SIMD2(0, -1), SIMD2(0, 1)]
        let edges = [(0, 1), (2, 3)].map { source, target in
            GraphSnapshot.Edge(
                id: "\(source)-\(target)", source: source, target: target, layer: .mention, predicate: .mentions,
                status: .accepted)
        }
        let everything = GraphCanvasViewport(points: points, size: size)
        let partial = GraphCanvasViewport(
            points: points, size: size, drawn: .init(nodes: [true, true, false, true], edges: [true, false]))
        #expect(everything.hit(at: everything.point(at: 2)) == 2)
        #expect(partial.hit(at: partial.point(at: 2)) == nil)
        #expect(partial.hit(at: partial.point(at: 0)) == 0)
        let center = CGPoint(x: 116, y: 116)
        #expect(try await everything.edgeHit(at: center, edges: edges, wait: {}) == .nearby(2))
        #expect(try await partial.edgeHit(at: center, edges: edges, wait: {}) == .single(0))
    }

    /// The preference rides the saved descriptor and retires the presented layout, because it changes which
    /// links the solver pulls on.
    @Test func theHideHubsPreferenceRetiresTheLayoutAndIsSaved() {
        let settings = GraphWindowSettings()
        let first = settings.layoutID
        settings.hideHubs = false
        #expect(settings.layoutID == first)
        settings.hideHubs = true
        let second = settings.layoutID
        #expect(second != first)
        settings.hideHubs = true
        #expect(settings.layoutID == second)

        let saved = GraphNamedViewSettings(name: "Without hubs", lens: Lens(), window: settings)
        #expect(saved.hideHubs)
        let off = GraphNamedViewSettings(name: "Everything", lens: Lens(), window: GraphWindowSettings())
        #expect(!off.hideHubs)

        // Opening a saved view brings the choice back, in either direction.
        let window = GraphWindowSettings()
        window.open(saved)
        #expect(window.hideHubs && window.layoutChosen && window.showsCanvas)
        window.open(off)
        #expect(!window.hideHubs)
    }

    #if DEBUG
        /// An item past the cap has no place of its own, so settling saves none for it.
        @Test func onlyDrawnItemsSaveASettledPlace() async throws {
            let library = try await makeLibrary(sources: 45)
            defer { library.fixture.remove() }
            let store = library.fixture.store
            let model = GraphSectionModel(store: store, reader: GraphStore(store: store))
            let request = GraphSectionModel.Request(
                query: "", tagPaths: [], includeNotes: true, includeMeetings: true, ownerIdentities: true,
                calendar: .current, time: .during(nil))
            let reading = Task { await model.observe(request) }
            defer {
                reading.cancel()
                model.clear()
            }
            var loaded: GraphSectionModel.Content?
            try await waitUntil {
                if case .ready(let content) = model.phase(for: request) { loaded = content }
                return loaded != nil
            }
            let content = try #require(loaded)
            let scene = try await GraphCanvasScene.build(
                snapshot: content.snapshot, calendar: .current, presentationID: content.presentationID,
                hubIDs: content.hubIDs)
            #expect(scene.nodes.count == 47)
            model.remember(scene)
            model.saveSettled(scene) { true }
            var saved: Int?
            try await waitUntil {
                saved = GraphSectionModel.measuredStrataRows(
                    store: store, scope: content.presentationID, checkpoint: true)
                return saved != nil
            }
            #expect(saved == GraphLayout.bandLimit)
        }

        /// The snapshot entries claim a hub and a row with more items than it draws. This is the library they show.
        @Test func theDenseFixtureHasAHubAndAClippedRow() async throws {
            let window = GraphFixtures.window(.dense)
            defer { GraphFixtures.removeStores() }
            try await GraphFixtures.prepare(window)
            let store = try #require(GraphFixtures.store(of: window))
            let snapshot = try await GraphStore(store: store).load(
                scope: GraphOwnerTimelineModel.scope, time: .during(nil))
            let hub = try #require(snapshot.nodes.first { $0.title == "Team handbook" })
            #expect(snapshot.hubIDs == [hub.id])
            let scene = try await GraphCanvasScene.build(
                snapshot: snapshot, calendar: LibraryFixtures.calendar, presentationID: UUID(),
                hubIDs: snapshot.hubIDs)
            #expect(scene.strata?.more.count == 1)
            #expect((scene.strata?.more.values.first ?? 0) > 5)
            #expect(Set((scene.strata?.bands ?? [:]).values).count == 3)
        }

        /// The entry of a local Graph shows the button that leads to the hub it leaves out.
        @Test func theLocalFixtureLeavesOutItsHub() async throws {
            let page = Page { GraphFixtures.window(.localHub) }
            defer {
                page.close()
                GraphFixtures.removeStores()
            }
            try await GraphFixtures.prepare(page.window)
            try await waitUntil { page.offers("Open Graph") }
        }
    #endif
}
