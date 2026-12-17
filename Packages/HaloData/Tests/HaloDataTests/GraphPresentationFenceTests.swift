import Foundation
import GRDB
import Synchronization
import Testing

@testable import HaloData

@MainActor struct GraphPresentationFenceTests {
    @Test func nestedHoldsAndLateRegistration() {
        let fence = GraphPresentationFence()
        let first = fence.presentationID
        fence.begin()
        fence.begin()
        var events: [UUID?] = []
        let token = fence.observe { events.append($0) }
        fence.end()
        #expect(events == [nil])
        fence.end()
        #expect(fence.presentationID != nil)
        #expect(first != fence.presentationID)
        #expect(events == [nil, fence.presentationID])
        fence.removeObserver(token)
        fence.begin()
        fence.end()
        #expect(events.count == 2)
    }

    private final class Probe: DerivedDataHandler {
        let kind = "graph-fence-test"
        let withdrawn = Mutex(false)
        enum Failure: Error { case rollback }

        func apply(event: DerivedDataEvent, noteID: String, db: Database) throws {
            #expect(withdrawn.withLock { $0 })
            throw Failure.rollback
        }
    }

    @Test func storeWithdrawsBeforeWriteAndRestoresAfterRollback() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let now = Date()
        let note = try await store.createNote(title: "Plan", body: "Body", at: now)
        let probe = Probe()
        await store.registerDerivedData(probe)
        let fence = store.graphPresentationFence
        let token = fence.observe { id in probe.withdrawn.withLock { $0 = id == nil } }
        defer { fence.removeObserver(token) }
        let original = fence.presentationID
        try await store.runRetention(at: now)
        #expect(fence.presentationID == original)
        _ = try await store.trashNote(id: note, at: now)
        let trashed = fence.presentationID
        #expect(trashed != original)
        await #expect(throws: Probe.Failure.self) { try await store.deleteNoteNow(id: note) }
        #expect(fence.presentationID != trashed)
        #expect(fence.presentationID != nil)
        let restored = fence.presentationID
        await store.close()
        #expect(fence.presentationID != restored)
    }

    @Test func firstMeetingPassKeepsGraphAndReplacingFinalEvidenceWithdrawsIt() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let meeting = try await store.createMeeting(
            createdAt: Date(), title: "Planning", sourceApp: nil, inPerson: false, language: "en",
            calendarSeriesKey: nil, occurrenceDate: nil)
        let fence = store.graphPresentationFence
        let original = fence.presentationID
        try await store.setMeetingState(id: meeting, .paused)
        try await store.setMeetingState(id: meeting, .processing)
        let segments = [MeetingSegmentDraft(startMs: 0, endMs: 100, text: "An update")]
        try await store.replaceSegments(meetingID: meeting, track: .others, with: segments, engine: "fixture", ms: 1)
        try await store.markFinalDone(id: meeting)
        #expect(fence.presentationID == original)
        try await store.replaceSegments(meetingID: meeting, track: .others, with: [], engine: "fixture", ms: 1)
        let replaced = fence.presentationID
        #expect(replaced != original)
        try await store.prepareFinalTranscript(id: meeting, language: nil)
        #expect(fence.presentationID != replaced)
    }
}
