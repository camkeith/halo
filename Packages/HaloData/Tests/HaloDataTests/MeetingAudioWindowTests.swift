import Foundation
import HaloCore
import Testing

@testable import HaloData

/// #193: every finished recording follows its audio window. A failed final pass keeps the audio for a grace
/// after the meeting ended so it can be retried, and a meeting in Trash is never waiting for a pass.
@Suite struct MeetingAudioWindowTests {
    private let start = Date(timeIntervalSince1970: 1_772_355_600)  // 2026-03-01 09:00 UTC
    private let day: TimeInterval = 86_400

    @Test func aFailedMeetingKeepsItsAudioThroughTheGraceThenLosesIt() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let failed = try await finishedMeeting(
            store, at: start, title: "Failed", state: .processing, audioExpiresAt: start.addingTimeInterval(day))
        try await store.markFinalFailed(id: failed, stoppedMs: 0)
        let forever = try await finishedMeeting(store, at: start, title: "Kept", state: .processing)
        try await store.markFinalFailed(id: forever, stoppedMs: 0)

        let record = try #require(try await store.meeting(id: failed))
        let deletion = try #require(LocalStore.failedMeetingAudioDeletion(record))
        #expect(deletion == start.addingTimeInterval(1 + LocalStore.failedMeetingAudioGrace))

        try await store.runRetention(at: start.addingTimeInterval(3 * day))
        #expect(try await store.recordingCount(subject: .meeting, subjectID: failed) == 2)
        try await store.runRetention(at: deletion.addingTimeInterval(1))
        #expect(try await store.recordingCount(subject: .meeting, subjectID: failed) == 0)
        #expect(try await store.recordingCount(subject: .meeting, subjectID: forever) == 2)
        #expect(LocalStore.failedMeetingAudioDeletion(try #require(try await store.meeting(id: forever))) == nil)
        await store.close()
    }

    @Test func aMeetingInTrashFollowsItsWindowEvenBeforeItsFinalPass() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let trashed = try await finishedMeeting(store, at: start, title: "Trashed", state: .processing)
        let waiting = try await finishedMeeting(store, at: start, title: "Waiting", state: .processing)
        try await store.trashMeeting(id: trashed, at: start.addingTimeInterval(day))
        try await store.applyMeetingRetention(audioSeconds: 7 * day, untilTranscribed: false, at: start)

        try await store.runRetention(at: start.addingTimeInterval(8 * day))

        #expect(try await store.recordingCount(subject: .meeting, subjectID: trashed) == 0)
        #expect(try await store.recordingCount(subject: .meeting, subjectID: waiting) == 2)
        await store.close()
    }

    @Test func deleteAllMeetingAudioTakesTrashedMeetingsWaitingForAPass() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let trashed = try await finishedMeeting(store, at: start, title: "Trashed", state: .processing)
        let waiting = try await finishedMeeting(store, at: start, title: "Waiting", state: .processing)
        try await store.trashMeeting(id: trashed, at: start.addingTimeInterval(day))

        try await store.deleteAllMeetingAudio()

        #expect(try await store.recordingCount(subject: .meeting, subjectID: trashed) == 0)
        #expect(try await store.recordingCount(subject: .meeting, subjectID: waiting) == 2)
        await store.close()
    }
}
