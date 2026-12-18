import Foundation
import HaloCore
import HaloData
import HaloUI
import Testing

@testable import Halo

@Suite @MainActor struct GraphCanvasSceneTests {
    private actor Frames {
        var values: [GraphCanvasScene] = []
        func append(_ scene: GraphCanvasScene) { values.append(scene) }
    }

    @Test func layoutSwitchRetiresEvenAnEarlierVisitToTheSameLayout() {
        let settings = GraphWindowSettings()
        let instant = Date(timeIntervalSince1970: 1_800_000_000)
        settings.asOf = instant
        #expect(settings.layout == .strata)
        let first = settings.layoutID
        settings.layout = .web
        let web = settings.layoutID
        #expect(web != first)
        settings.layout = .strata
        #expect(settings.layoutID != first)
        #expect(settings.layoutID != web)
        #expect(settings.asOf == instant)
        #expect(settings.showsCanvas)
    }

    @Test func webUsesBothAxesWithoutReusingStrataRows() async throws {
        let fixture = try await LibraryTestStore()
        defer { fixture.remove() }
        let store = fixture.store
        await store.setNoteIndexer(NoteIndexAdapter())
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let a = try await store.createNote(title: "Alpha", body: "Outline", at: start)
        let b = try await store.createNote(title: "Bravo", body: "[[Alpha]]", at: start)
        let scope = GraphEvidenceScope(notes: .only([a, b]), meetings: .only([]))
        let snapshot = try await GraphStore(store: store).load(scope: scope, time: .asOf(start.addingTimeInterval(1)))
        let id = UUID()
        let strata = try await GraphCanvasScene.build(snapshot: snapshot, calendar: .current, presentationID: id)
        let web = try await GraphCanvasScene.build(
            snapshot: snapshot, calendar: .current, presentationID: id, layout: .web, previous: strata.strata)
        #expect(web.nodes == strata.nodes)
        #expect(web.edges.map(\.id) == strata.edges.map(\.id))
        #expect(web.presentationID == id)
        #expect(web.strata == nil)
        #expect(strata.positions.allSatisfy { $0.y == 0 })
        #expect(Set(web.positions.map(\.y)).count == 2)
        #expect(web.positions.allSatisfy { $0.x.isFinite && $0.y.isFinite })

        let first = try #require(web.nodes.first)
        let pin = SIMD2<Double>(-23, 37)
        let webFrames = Frames()
        let pinned = try await GraphCanvasScene.build(
            snapshot: snapshot, calendar: .current, presentationID: id, layout: .web, webPins: [first.id: pin],
            onProgress: { await webFrames.append($0) })
        let provisional = await webFrames.values
        #expect(provisional.count == 2)
        #expect(provisional.allSatisfy { $0.positions.first == pin && $0.strata == nil && $0.webPositions == nil })
        #expect(pinned.positions.first == pin)
        #expect(pinned.webPositions?[first.id] == pin)
        let stillStrata = try await GraphCanvasScene.build(
            snapshot: snapshot, calendar: .current, presentationID: id, webPins: [first.id: pin])
        #expect(stillStrata.positions == strata.positions)
        let pinnedStrata = try await GraphCanvasScene.build(
            snapshot: snapshot, calendar: .current, presentationID: id, webPins: [first.id: pin],
            strataPins: [first.id: 51], strataPositions: [first.id: SIMD2(-10, 900)])
        #expect(pinnedStrata.positions.first == SIMD2(51, 0))
    }

    @Test func settledCheckpointAllowsPinAndUndoAcrossPresentationChanges() async throws {
        let fixture = try await LibraryTestStore()
        defer { fixture.remove() }
        let store = fixture.store
        await store.setNoteIndexer(NoteIndexAdapter())
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        _ = try await store.createNote(title: "Alpha", body: "Outline", at: start)
        _ = try await store.createNote(title: "Bravo", body: "[[Alpha]]", at: start)
        let model = GraphSectionModel(store: store, reader: GraphStore(store: store))
        let request = GraphSectionModel.Request(
            query: "", tagPaths: [], includeNotes: true, includeMeetings: false, ownerIdentities: false,
            calendar: .current, time: .during(nil))
        func content() -> GraphSectionModel.Content? {
            guard case .ready(let result) = model.phase(for: request) else { return nil }
            return result
        }
        let reading = Task { await model.observe(request) }
        defer {
            reading.cancel()
            model.clear()
        }
        try await waitUntil { content() != nil }
        let initial = try #require(content())
        let id = try #require(initial.nodes.first?.id)
        let peer = GraphSectionModel(store: store, reader: GraphStore(store: store))
        let readingPeer = Task { await peer.observe(request) }
        defer {
            readingPeer.cancel()
            peer.clear()
        }
        func peerContent() -> GraphSectionModel.Content? {
            guard case .ready(let result) = peer.phase(for: request) else { return nil }
            return result
        }
        try await waitUntil { peerContent() != nil }
        let peerBefore = try #require(peerContent())
        let scene = try await GraphCanvasScene.build(
            snapshot: initial.snapshot, calendar: request.calendar, presentationID: initial.presentationID)
        model.remember(scene)
        model.saveSettled(scene) { true }
        try await waitUntil { try await store.vaultExportGeneration() != initial.snapshot.generation }
        #expect(content()?.presentationID == initial.presentationID)
        try await peer.restore(.strata, content: peerBefore, selection: id)
        #expect(peer.strataPositions[id]?.x == scene.strata?.points[id]?.x)
        #expect(peer.strataPositions.count == 1)
        #expect(peer.webPositions.isEmpty)
        var changes = [String]()
        #expect(
            model.savePin(
                .strata, node: id, position: SIMD2(101, 999), presentationID: initial.presentationID,
                current: { true }, undo: { change, _ in changes.append(change) }))
        try await waitUntil {
            changes.count == 1 && content() != nil && content()?.presentationID != initial.presentationID
        }
        let second = try #require(content())
        #expect(model.strataPins.isEmpty)
        try await model.restore(.strata, content: second, selection: id)
        #expect(model.strataPins[id] == 101)
        #expect(model.webPins.isEmpty)
        #expect(
            !model.savePin(
                .strata, node: id, position: nil, presentationID: initial.presentationID,
                current: { true }, undo: { _, _ in Issue.record("Stale pin was committed") }))
        #expect(
            model.savePin(
                .web, node: id, position: SIMD2(14, 9), presentationID: second.presentationID,
                current: { true }, undo: { change, _ in changes.append(change) }))
        try await waitUntil {
            changes.count == 2 && content() != nil && content()?.presentationID != second.presentationID
        }
        let third = try #require(content())
        try await model.restore(.web, content: third)
        #expect(model.strataPins.isEmpty)
        try await model.restore(.strata, content: third)
        #expect(model.webPins[id] == SIMD2(14, 9))
        #expect(model.strataPins[id] == 101)
        let change = try #require(changes.last)
        _ = try await store.undoChangeSet(id: change, at: Date())
        try await waitUntil { content() != nil && content()?.presentationID != third.presentationID }
        let undone = try #require(content())
        try await model.restore(.web, content: undone)
        try await model.restore(.strata, content: undone)
        #expect(model.webPins.isEmpty)
        #expect(model.strataPins[id] == 101)
    }

    @Test func occupiedMonthsUseScopedProofStartsInTheViewingZone() async throws {
        let fixture = try await LibraryTestStore()
        defer { fixture.remove() }
        let store = fixture.store
        await store.setNoteIndexer(NoteIndexAdapter())
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "America/Los_Angeles"))
        let march = try #require(calendar.date(from: DateComponents(year: 2026, month: 3, day: 1)))
        let before = march.addingTimeInterval(-60)
        let after = march.addingTimeInterval(60)
        let cutoff = try #require(calendar.date(from: DateComponents(year: 2026, month: 6, day: 1)))
        let target = try await store.createNote(title: "Alpha", body: "Outline", at: before)
        let early = try await store.createNote(title: "Zulu", body: "[[Alpha]]", at: before)
        let late = try await store.createNote(title: "Later", body: "[[Alpha]]", at: after)
        _ = try await store.createNote(title: "Private", body: "[[Zulu]]", at: after)
        let scope = GraphEvidenceScope(notes: .only([target, early, late]), meetings: .only([]))
        let graph = GraphStore(store: store)
        let snapshot = try await graph.load(scope: scope, time: .asOf(cutoff))
        let id = UUID()
        let frames = Frames()
        let scene = try await GraphCanvasScene.build(
            snapshot: snapshot, calendar: calendar, presentationID: id, onProgress: { await frames.append($0) })
        let provisional = await frames.values
        #expect(provisional.count == 2)
        #expect(scene.strata != nil)
        for frame in provisional {
            #expect(frame.strata == nil)
            #expect(frame.presentationID == id)
            #expect(frame.nodes == snapshot.nodes)
            #expect(frame.edges.map(\.id) == snapshot.edges.map(\.id))
            #expect(frame.positions.map(\.y) == scene.positions.map(\.y))
        }
        #expect(scene.presentationID == id)
        #expect(scene.nodes == snapshot.nodes)
        #expect(scene.nodes.count == 3)
        #expect(scene.edges.count == 2)
        #expect(scene.edges.allSatisfy { scene.nodes[$0.target].title == "Alpha" && $0.predicate == .linksTo })
        #expect(Set(scene.edges.map { scene.nodes[$0.source].title }) == ["Zulu", "Later"])
        let heights = Dictionary(uniqueKeysWithValues: zip(scene.nodes.map(\.title), scene.positions.map(\.y)))
        #expect(heights == ["Zulu": 0, "Alpha": GraphLayout.bandSpacing, "Later": GraphLayout.bandSpacing])
        let activity = try await GraphActivityTimeline.build(snapshot: snapshot, calendar: calendar)
        #expect(activity.buckets.map(\.notes) == [1, 1])
        #expect(activity.buckets.map(\.meetings) == [0, 0])

        // The same instants fall in one UTC month. The presentation must respect the viewing calendar.
        calendar.timeZone = try #require(TimeZone(secondsFromGMT: 0))
        let utc = try await GraphCanvasScene.build(snapshot: snapshot, calendar: calendar, presentationID: UUID())
        #expect(utc.positions.allSatisfy { $0.y == 0 })
        let utcActivity = try await GraphActivityTimeline.build(snapshot: snapshot, calendar: calendar)
        #expect(utcActivity.buckets.map(\.notes) == [2])
        let earlier = try await graph.load(scope: scope, time: .during(DateInterval(start: before, end: after)))
        let range = try await GraphCanvasScene.build(snapshot: earlier, calendar: calendar, presentationID: UUID())
        #expect(Set(range.nodes.map(\.title)) == ["Zulu", "Alpha"])
        #expect(range.edges.count == 1)
        #expect(!snapshot.canPreview(earlier.time))
        #expect(!earlier.canPreview(.asOf(before)))
        let emptyDraft = GraphTimeFilter.during(
            DateInterval(start: before.addingTimeInterval(-60), end: before))
        #expect(earlier.canPreview(emptyDraft))
        #expect(earlier.preview(emptyDraft).nodes == [false, false])
        #expect(earlier.preview(emptyDraft).edges == [false])
    }

    @Test func timeCommitSettlesOnlyChangedBandsAndTheirNeighbors() async throws {
        let fixture = try await LibraryTestStore()
        defer { fixture.remove() }
        let store = fixture.store
        await store.setNoteIndexer(NoteIndexAdapter())
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let later = start.addingTimeInterval(40 * 86400)
        _ = try await store.createNote(title: "Alpha", body: "Outline", at: start)
        _ = try await store.createNote(title: "Neighbor", body: "[[Alpha]]", at: start)
        let other = try await store.createNote(title: "Other", body: "Outline", at: start)
        _ = try await store.createNote(title: "Stable", body: "[[Other]]", at: start)
        _ = try await store.createNote(title: "New", body: "[[Alpha]]", at: later)
        let model = GraphSectionModel(store: store, reader: GraphStore(store: store))
        let first = GraphSectionModel.Request(
            query: "", tagPaths: [], includeNotes: true, includeMeetings: false, ownerIdentities: false,
            calendar: .current, time: .asOf(start.addingTimeInterval(1)))
        func content(_ request: GraphSectionModel.Request) -> GraphSectionModel.Content? {
            guard case .ready(let result) = model.phase(for: request) else { return nil }
            return result
        }
        let initial = Task { await model.observe(first) }
        defer { initial.cancel() }
        try await waitUntil { content(first) != nil }
        let before = try #require(content(first))
        let pinTarget = try #require(before.nodes.first?.id)
        let pin = SIMD2<Double>(8, 4)
        #expect(model.commitWebPin(node: pinTarget, position: pin, presentationID: before.presentationID))
        #expect(
            !model.commitWebPin(node: pinTarget, position: SIMD2(.infinity, 0), presentationID: before.presentationID))
        #expect(!model.commitWebPin(node: "unscoped", position: pin, presentationID: before.presentationID))
        #expect(model.webPins == [pinTarget: pin])
        #expect(model.commitWebPin(node: pinTarget, position: nil, presentationID: before.presentationID))
        #expect(model.webPins.isEmpty)
        #expect(!model.commitWebPin(node: pinTarget, position: nil, presentationID: before.presentationID))
        #expect(model.commitWebPin(node: pinTarget, position: pin, presentationID: before.presentationID))
        let oldWeb = try await GraphCanvasScene.build(
            snapshot: before.snapshot, calendar: first.calendar, presentationID: before.presentationID, layout: .web)
        let oldWebPositions = try #require(oldWeb.webPositions)
        model.remember(oldWeb)
        let old = try await GraphCanvasScene.build(
            snapshot: before.snapshot, calendar: first.calendar, presentationID: before.presentationID)
        model.remember(old)
        #expect(model.webPositions == oldWebPositions)
        initial.cancel()

        var next = first
        next.time = .asOf(later.addingTimeInterval(1))
        let committed = Task { await model.observe(next) }
        defer { committed.cancel() }
        try await waitUntil { content(next) != nil }
        let after = try #require(content(next))
        #expect(model.webPins == [pinTarget: pin])
        #expect(model.webPositions == oldWebPositions)
        let webFrames = Frames()
        let web = try await GraphCanvasScene.build(
            snapshot: after.snapshot, calendar: next.calendar, presentationID: after.presentationID,
            layout: .web, webPins: model.webPins, webPositions: model.webPositions,
            onProgress: { await webFrames.append($0) })
        let provisional = await webFrames.values
        let firstFrame = try #require(provisional.first)
        let firstPoints = Dictionary(uniqueKeysWithValues: zip(firstFrame.nodes.map(\.id), firstFrame.positions))
        for (node, point) in oldWebPositions where node != pinTarget {
            #expect(firstPoints[node] == point)
        }
        #expect(firstPoints[pinTarget] == pin)
        model.remember(firstFrame)
        #expect(model.webPositions == oldWebPositions)
        model.remember(web)
        #expect(model.webPositions == web.webPositions)
        let pinned = try #require(web.nodes.firstIndex { $0.id == pinTarget })
        #expect(web.positions[pinned] == pin)
        #expect(!model.commitWebPin(node: pinTarget, position: pin, presentationID: before.presentationID))
        #expect(!model.commitWebPin(node: pinTarget, position: nil, presentationID: before.presentationID))
        let previous = try #require(model.previous)
        let scene = try await GraphCanvasScene.build(
            snapshot: after.snapshot, calendar: next.calendar, presentationID: after.presentationID, previous: previous)
        let original = Dictionary(uniqueKeysWithValues: zip(old.nodes.map(\.title), old.positions))
        let points = Dictionary(uniqueKeysWithValues: zip(scene.nodes.map(\.title), scene.positions))
        #expect(points.count == 5)
        #expect(points["Stable"] == original["Stable"])
        #expect(points["Other"] == original["Other"])
        #expect(points["Alpha"]?.y == GraphLayout.bandSpacing)
        #expect(points["New"]?.y == GraphLayout.bandSpacing)
        #expect(points["Neighbor"]?.x != original["Neighbor"]?.x)
        model.remember(scene)
        committed.cancel()
        await committed.value

        // The same source IDs and time-only request change must still respect a new store generation.
        try await store.commitNote(
            id: other, title: "Other", body: "Revised outline", author: .owner, at: later.addingTimeInterval(2))
        #expect(content(next)?.presentationID == after.presentationID)
        var revised = next
        revised.time = .asOf(later.addingTimeInterval(3))
        let updated = Task { await model.observe(revised) }
        defer { updated.cancel() }
        try await waitUntil { content(revised) != nil }
        let current = try #require(content(revised))
        #expect(current.scope == after.scope)
        #expect(Set(current.nodes.map(\.id)) == Set(after.nodes.map(\.id)))
        #expect(current.snapshot.generation != after.snapshot.generation)
        #expect(model.previous == nil)
        #expect(model.webPins.isEmpty)
        #expect(model.webPositions.isEmpty)

        model.clear()
        model.remember(web)
        #expect(model.previous == nil)
        #expect(model.webPositions.isEmpty)
        #expect(content(revised) == nil)
    }

    @Test func sameMonthRemovalMovesOnlySurvivingLinkEndpoints() async throws {
        let fixture = try await LibraryTestStore()
        defer { fixture.remove() }
        let store = fixture.store
        await store.setNoteIndexer(NoteIndexAdapter())
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let edit = start.addingTimeInterval(60)
        let a = try await store.createNote(title: "Alpha", body: "Outline", at: start)
        let b = try await store.createNote(title: "Bravo", body: "[[Alpha]]", at: start)
        let c = try await store.createNote(title: "Charlie", body: "[[Bravo]] [[Alpha]]", at: start)
        let d = try await store.createNote(title: "Delta", body: "[[Bravo]]", at: start)
        let e = try await store.createNote(title: "Echo", body: "[[Delta]]", at: start)
        try await store.commitNote(id: c, title: "Charlie", body: "[[Bravo]]", author: .owner, at: edit)
        try await store.commitNote(id: e, title: "Echo", body: "Outline", author: .owner, at: edit)
        let scope = GraphEvidenceScope(notes: .only([a, b, c, d, e]), meetings: .only([]))
        let graph = GraphStore(store: store)
        let before = try await graph.load(scope: scope, time: .asOf(edit.addingTimeInterval(-1)))
        let after = try await graph.load(scope: scope, time: .asOf(edit.addingTimeInterval(1)))
        let old = try await GraphCanvasScene.build(snapshot: before, calendar: .current, presentationID: UUID())
        let scene = try await GraphCanvasScene.build(
            snapshot: after, calendar: .current, presentationID: UUID(), previous: old.strata,
            onProgress: { _ in Issue.record("Warm Strata should only return a settled scene") })
        let original = Dictionary(uniqueKeysWithValues: zip(old.nodes.map(\.title), old.positions))
        let points = Dictionary(uniqueKeysWithValues: zip(scene.nodes.map(\.title), scene.positions))
        #expect(original.count == 5)
        #expect(points.count == 4)
        #expect(points["Echo"] == nil)
        #expect(points["Bravo"] == original["Bravo"])
        for title in ["Alpha", "Charlie", "Delta"] {
            #expect(points[title]?.y == original[title]?.y)
            #expect(points[title]?.x != original[title]?.x)
        }
    }

    @Test func removingAnEntireEarlierMonthCompactsRowsAndDropsOldPoints() async throws {
        let fixture = try await LibraryTestStore()
        defer { fixture.remove() }
        let store = fixture.store
        await store.setNoteIndexer(NoteIndexAdapter())
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let later = start.addingTimeInterval(40 * 86400)
        let a = try await store.createNote(title: "Alpha", body: "Outline", at: start)
        let b = try await store.createNote(title: "Bravo", body: "[[Alpha]]", at: start)
        let c = try await store.createNote(title: "Charlie", body: "Outline", at: later)
        let d = try await store.createNote(title: "Delta", body: "[[Charlie]]", at: later)
        try await store.commitNote(
            id: b, title: "Bravo", body: "Outline", author: .owner, at: later.addingTimeInterval(60))
        let scope = GraphEvidenceScope(notes: .only([a, b, c, d]), meetings: .only([]))
        let graph = GraphStore(store: store)
        let before = try await graph.load(scope: scope, time: .asOf(later.addingTimeInterval(1)))
        let after = try await graph.load(scope: scope, time: .asOf(later.addingTimeInterval(61)))
        let old = try await GraphCanvasScene.build(snapshot: before, calendar: .current, presentationID: UUID())
        let scene = try await GraphCanvasScene.build(
            snapshot: after, calendar: .current, presentationID: UUID(), previous: old.strata)
        let previous = try #require(old.strata)
        let current = try #require(scene.strata)
        #expect(previous.points.count == 4)
        #expect(Set(current.points.keys) == Set(after.nodes.map(\.id)))
        #expect(current.points.count == 2)
        for (id, point) in current.points {
            #expect(previous.points[id]?.y == GraphLayout.bandSpacing)
            #expect(point.y == 0)
            #expect(point.x == previous.points[id]?.x)
        }
    }
}
