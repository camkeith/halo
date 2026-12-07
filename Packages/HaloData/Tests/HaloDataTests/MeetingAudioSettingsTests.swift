import Foundation
import HaloCore
import Testing

@testable import HaloData

/// Settings › Privacy's meeting rows and the first-use window's late Calendar grant (add-meeting-capture D14, D17).
@Suite struct MeetingAudioSettingsTests {
    @Test func audioCountNamesFinishedMeetingsOlderThanTheWindow() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let now = Date()
        _ = try await finishedMeeting(store, at: now.addingTimeInterval(-10 * 86_400), title: "Old")
        _ = try await finishedMeeting(store, at: now.addingTimeInterval(-2 * 86_400), title: "Recent")
        _ = try await finishedMeeting(
            store, at: now.addingTimeInterval(-20 * 86_400), title: "Waiting", state: .processing)
        #expect(try await store.meetingAudioCount(createdBefore: now.addingTimeInterval(-7 * 86_400)) == 1)
        #expect(try await store.meetingAudioCount(createdBefore: now.addingTimeInterval(-86_400)) == 2)
        // Until transcribed: every finished meeting with audio.
        #expect(try await store.meetingAudioCount(createdBefore: nil) == 2)
        await store.close()
    }

    @Test func deleteAllMeetingAudioKeepsTextAndPendingPasses() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let done = try await finishedMeeting(store, at: Date(), title: "Vendor call")
        try await store.replaceSegments(
            meetingID: done, track: .others,
            with: [MeetingSegmentDraft(startMs: 0, endMs: 1_000, text: "The invoice is attached")],
            engine: "ultra", ms: 100)
        try await store.setMeetingState(id: done, .done)
        let waiting = try await finishedMeeting(store, at: Date(), title: "Waiting", state: .processing)
        let files = try #require(try await store.meeting(id: done)).recordings.map {
            fixture.root.appending(path: "Audio/\($0.id).haloaudio")
        }

        try await store.deleteAllMeetingAudio()

        #expect(try await store.recordingCount(subject: .meeting, subjectID: done) == 0)
        #expect(files.allSatisfy { !FileManager.default.fileExists(atPath: $0.path) })
        #expect(try await store.recordingCount(subject: .meeting, subjectID: waiting) == 2)
        let record = try #require(try await store.meeting(id: done))
        #expect(!record.hasAudio)
        #expect(!record.audioErasedByDelete)
        #expect(record.title == "Vendor call")
        #expect(try await store.search(.meeting, query: "invoice") == [done])
        await store.close()
    }

    @Test func lateCalendarLinkSetsOnlyADefaultTitle() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let untitled = try await startMeeting(store, at: Date(), title: nil)
        let named = try await startMeeting(store, at: Date(), title: "Mine")
        let occurrence = Date(timeIntervalSince1970: 1_800_000_000)
        for id in [untitled, named] {
            try await store.linkMeetingCalendar(
                id: id, title: "Weekly sync", seriesKey: "series-1", occurrenceDate: occurrence)
        }
        let linked = try #require(try await store.meeting(id: untitled))
        #expect(linked.title == "Weekly sync")
        #expect(linked.calendarSeriesKey == "series-1")
        #expect(try await store.meeting(id: named)?.title == "Mine")
        #expect(try await store.search(.meeting, query: "weekly") == [untitled])
        await store.close()
    }
}
