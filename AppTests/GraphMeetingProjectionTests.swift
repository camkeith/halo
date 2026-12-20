import AppKit
import Foundation
import HaloCore
import HaloUI
import Testing

@testable import Halo
@testable import HaloData

@Suite @MainActor struct GraphMeetingProjectionTests {
    @Test(.timeLimit(.minutes(1))) func finalMentionOpensTheOriginalBlockAndRedactWithdrawsIt() async throws {
        let fixture = try await LibraryTestStore()
        defer { fixture.remove() }
        let store = fixture.store
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let person = try await store.createGraphIdentity(kind: .person, displayName: "Taylor Example", at: start)
            .identity
        let meeting = try await store.createMeeting(
            createdAt: start, title: "Planning", sourceApp: nil, inPerson: false, language: "en",
            calendarSeriesKey: nil, occurrenceDate: nil)
        try await store.setMeetingState(id: meeting, .processing)
        let text = "🚀 [Taylor Example] offered an update."
        try await store.replaceSegments(
            meetingID: meeting, track: .others, with: [.init(startMs: 500, endMs: 1000, text: text)], engine: "fixture",
            ms: 10)
        let adapter = GraphMentionAdapter()
        for _ in 0..<8 {
            if try await store.advanceGraphMeetingWork(indexer: adapter, mayProceed: { true }) == .idle { break }
        }
        let scope = GraphOwnerTimelineModel.scope
        let time = GraphTimeFilter.asOf(start.addingTimeInterval(0.75))
        let query = GraphNeighborQuery(nodeID: person.id, scope: scope, time: time, includeMentions: true)
        #expect(try await store.graphTimeline(query).rows.isEmpty)
        try await store.markFinalDone(id: meeting)
        for _ in 0..<8 {
            if try await store.advanceGraphMeetingWork(indexer: adapter, mayProceed: { true }) == .idle { break }
        }
        let rows = try await store.graphTimeline(query).rows
        let proof = try #require(rows.first)
        #expect(rows.count == 1)
        #expect(proof.layer == .mention && proof.predicate == .mentions && proof.taint == .mixed)
        let block = try #require(try await store.meetingSegments(id: meeting).first?.id)
        let route = LibraryRoute.graphCitation(evidenceID: proof.evidenceID, scope: scope, time: time)
        let registry = LibrarySectionRegistry(shipped: LibrarySectionRegistry.shipping.shipped.union([.people]))
        let model = LibraryWindowModel(store: store, registry: registry, defaults: LibraryTestStore.defaults())
        await model.storeOpened()
        let controller = MainWindowController(model: model, graphStore: store)
        model.state.select(.section(.people))
        model.state.open(route)
        let window = controller.window
        window.orderFront(nil)
        defer { window.close() }
        let content = try #require(window.contentView)
        func editor() -> HaloTextView? {
            content.layoutSubtreeIfNeeded()
            return allViews(in: content).compactMap { $0 as? HaloTextView }.first {
                $0.accessibilityLabel() == "Graph cited transcript block"
            }
        }
        try await waitUntil { editor()?.string == text }
        let source = try #require(editor())
        #expect(!source.isEditable)
        #expect(source.selectedRange() == NSRange(location: 4, length: 14))
        try await store.redactMeetingSegment(meetingID: meeting, segmentID: block)
        try await waitUntil { editor() == nil && source.string.isEmpty }
        for _ in 0..<8 {
            if try await store.advanceGraphMeetingWork(indexer: adapter, mayProceed: { true }) == .idle { break }
        }
        #expect(try await store.graphTimeline(query).rows.isEmpty)
        #expect(try await store.ownerGraphIdentity(id: person.id)?.id == person.id)
    }
}
