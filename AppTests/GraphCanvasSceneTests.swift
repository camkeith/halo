import Foundation
import HaloCore
import HaloData
import HaloUI
import Testing

@testable import Halo

@Suite @MainActor struct GraphCanvasSceneTests {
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
        let scene = try await GraphCanvasScene.build(snapshot: snapshot, calendar: calendar, presentationID: id)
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
}
