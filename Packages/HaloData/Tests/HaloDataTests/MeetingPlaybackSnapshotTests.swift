import Foundation
import HaloCore
import Testing

@testable import HaloData

@Suite struct MeetingPlaybackSnapshotTests {
    @Test func visibleMetadataFollowsRedactionAndAudioRemovalWhileTrashRemainsReadable() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let now = Date()
        let live = try await startMeeting(store)
        #expect(try await store.meetingPlaybackSnapshot(id: live)?.record.state == .recording)
        try await store.setMeetingState(id: live, .done)

        let id = try await finishedMeeting(store, at: now)
        let span = MeetingSpan(track: .me, startMs: 50, endMs: 75, reason: .stall)
        try await store.addSpan(meetingID: id, span)
        try await store.replaceSegments(
            meetingID: id, track: .others, with: [.init(startMs: 300, endMs: 400, text: "Later")],
            engine: "test", ms: 1)
        try await store.replaceSegments(
            meetingID: id, track: .me, with: [.init(startMs: 100, endMs: 200, text: "Earlier")],
            engine: "test", ms: 1)
        let before = try #require(try await store.meetingPlaybackSnapshot(id: id))
        #expect(before.segments.map(\.text) == ["Earlier", "Later"])
        #expect(before.record.spans == [span])
        #expect(before.record.recordings.count == 2)
        let selected = try #require(before.segments.first)
        try await store.redactMeetingSegment(meetingID: id, segmentID: selected.id)
        let after = try #require(try await store.meetingPlaybackSnapshot(id: id))
        #expect(after.record.redactionGeneration == before.record.redactionGeneration + 1)
        #expect(after.record.recordings.count == 2)
        #expect(Set(after.record.recordings.map(\.id)).isDisjoint(with: before.record.recordings.map(\.id)))
        #expect(after.segments.map(\.text) == ["Later"])

        try await store.deleteAllMeetingAudio()
        let expired = try #require(try await store.meetingPlaybackSnapshot(id: id))
        #expect(expired.record.recordings.isEmpty)
        #expect(expired.segments == after.segments)
        try await store.trashMeeting(id: id, at: now)
        #expect(try await store.meetingPlaybackSnapshot(id: id) == nil)
        #expect(try await store.meeting(id: id)?.trashedAt != nil)
        #expect(try await store.meetingSegments(id: id) == after.segments)
        try await store.deleteMeetingNow(id: id)
        #expect(try await store.meetingPlaybackSnapshot(id: id) == nil)
        await store.close()
    }
}
