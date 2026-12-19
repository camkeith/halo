import Foundation
import GRDB
import HaloCore
import Testing

@testable import HaloData

@Suite struct MeetingRedactionTests {
    @Test func redactionRotatesBothTracksAndInvalidatesTheWholeSplitAnchor() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let now = Date()
        let id = try await finishedMeeting(store, at: now, seconds: 2, audioExpiresAt: now.addingTimeInterval(86_400))
        let secret = "repealableorchid"
        let otherSecret = "neighboringorchid"
        try await replace(
            store, meeting: id, track: .me, drafts: [.init(startMs: 900, endMs: 1_100, text: "Keep \(secret)")])
        let original = try #require(try await store.meetingSegments(id: id).first)
        try await replace(
            store, meeting: id, track: .me,
            drafts: [
                .init(startMs: 900, endMs: 995, text: "Keep"),
                .init(startMs: 995, endMs: 1_005, text: secret),
                .init(startMs: 1_200, endMs: 1_350, text: "Later"),
            ])
        try await replace(
            store, meeting: id, track: .others,
            drafts: [
                .init(startMs: 990, endMs: 1_010, text: otherSecret)
            ])
        let segments = try await store.meetingSegments(id: id)
        let selected = try #require(segments.first { $0.text == secret })
        let kept = try #require(segments.first { $0.text == "Keep" })
        #expect(try await store.transcriptBlockParts(meetingID: id, blockID: original.id) == [kept.id, selected.id])
        let before = try #require(try await store.meeting(id: id)).recordings
        var originalSamples: [MeetingTrack: [Float]] = [:]
        for track in before {
            originalSamples[track.track] = try await store.readSamples(recordingID: track.id)
        }

        try await store.redactMeetingSegment(meetingID: id, segmentID: selected.id)
        #expect(try await store.meetingSegments(id: id).map(\.text) == ["Keep", "Later"])
        #expect(try await store.transcriptBlockParts(meetingID: id, blockID: original.id).isEmpty)
        #expect(try await store.transcriptBlockParts(meetingID: id, blockID: kept.id) == [kept.id])
        let after = try #require(try await store.meeting(id: id)).recordings
        #expect(after.count == 2)
        for replacement in after {
            let prior = try #require(before.first { $0.track == replacement.track })
            #expect(replacement.id != prior.id)
            #expect(replacement.audioExpiresAt == prior.audioExpiresAt && replacement.frameCount == prior.frameCount)
            #expect(try await wrappedKey(store, recordingID: prior.id) == nil)
            #expect(
                !FileManager.default.fileExists(
                    atPath: fixture.root.appending(path: "Audio/\(prior.id).haloaudio").path))
            var expected = try #require(originalSamples[replacement.track])
            for index in (995 * 16)..<(1_005 * 16) { expected[index] = 0 }
            #expect(try await store.readSamples(recordingID: replacement.id) == expected)
        }
        #expect(try await store.search(.meeting, query: secret).isEmpty)
        #expect(try await store.search(.meeting, query: otherSecret).isEmpty)
        #expect(try await store.search(.meeting, query: "Later") == [id])
        let pages = try await decryptedPages(store)
        #expect(!contains(Data(secret.utf8), in: pages) && !contains(Data(otherSecret.utf8), in: pages))
        let wal = try Data(contentsOf: fixture.root.appending(path: "halo.db-wal"))
        #expect(wal.isEmpty)

        await store.close()
        let reopened = fixture.store()
        try await reopened.open()
        #expect(try await reopened.meetingSegments(id: id).map(\.text) == ["Keep", "Later"])
        #expect(try await reopened.meeting(id: id)?.recordings == after)
        await reopened.close()
    }

    @Test func failedPublicationKeepsTheOriginalAudioAndTranscript() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let id = try await finishedMeeting(store, at: Date())
        try await replace(
            store, meeting: id, track: .me, drafts: [.init(startMs: 50, endMs: 75, text: "Keep on failure")])
        let selected = try #require(try await store.meetingSegments(id: id).first)
        let before = try #require(try await store.meeting(id: id)).recordings
        let files = Set(regularFiles(under: fixture.root).filter { $0.pathExtension == "haloaudio" })
        try await store.withWrite { db in
            try db.execute(
                sql: """
                    CREATE TEMP TRIGGER fail_redaction BEFORE UPDATE OF wrapped_file_key ON recording
                    WHEN (SELECT COUNT(*) FROM meeting_purge_pending WHERE relative_path <> '') > 2
                    BEGIN SELECT RAISE(ABORT, 'test rollback'); END;
                    """)
        }
        await #expect(throws: DatabaseError.self) {
            try await store.redactMeetingSegment(meetingID: id, segmentID: selected.id)
        }
        #expect(try await store.meeting(id: id)?.recordings == before)
        #expect(try await store.meetingSegments(id: id) == [selected])
        #expect(Set(regularFiles(under: fixture.root).filter { $0.pathExtension == "haloaudio" }) == files)
        #expect(
            try await store.withDatabase { db in try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM meeting_purge_pending")
            } == 0)
        await store.close()
    }

    /// A new final transcript hears a line differently and gives it a new id. The old id is gone and nothing was erased.
    @Test func aRedactionOfAReplacedSegmentNeverSaysItErased() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let id = try await finishedMeeting(store, at: Date())
        try await replace(store, meeting: id, track: .me, drafts: [.init(startMs: 50, endMs: 75, text: "Keep this")])
        let old = try #require(try await store.meetingSegments(id: id).first)
        try await replace(
            store, meeting: id, track: .me, drafts: [.init(startMs: 50, endMs: 75, text: "Keep this secret")])
        #expect(try await store.meetingSegments(id: id).allSatisfy { $0.id != old.id })
        await #expect(throws: StoreError.conflict) {
            try await store.redactMeetingSegment(meetingID: id, segmentID: old.id)
        }
        #expect(try await store.meetingSegments(id: id).map(\.text) == ["Keep this secret"])
        #expect(try await store.meeting(id: id)?.redactionGeneration == 0)
        await store.close()
    }

    /// Something else reaches the meeting between the read and the write. A new transcript is a conflict. When the store
    /// cannot say afterwards what became of the write, it says so and never claims success.
    @Test(arguments: [true, false]) func aMeetingThatChangesBeforeTheWriteIsNeverCalledErased(isGone: Bool) async throws
    {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let id = try await finishedMeeting(store, at: Date())
        try await replace(store, meeting: id, track: .me, drafts: [.init(startMs: 50, endMs: 75, text: "Keep this")])
        let old = try #require(try await store.meetingSegments(id: id).first)
        let peer = fixture.store()
        try await peer.open()
        // The store calls this right before its write. The main actor waits here, so the peer writes without it.
        await store.setMeetingPlaybackInvalidationHandler { _ in
            let done = DispatchSemaphore(value: 0)
            Task.detached {
                try? await peer.withWrite { db in
                    try db.execute(
                        sql: isGone
                            ? "DELETE FROM meeting WHERE id=?" : "DELETE FROM transcript_segment WHERE meeting_id=?",
                        arguments: [id])
                }
                done.signal()
            }
            #expect(done.wait(timeout: .now() + 20) == .success)
        }
        if isGone {
            await #expect(throws: MeetingRedactionFailure.unknown) {
                try await store.redactMeetingSegment(meetingID: id, segmentID: old.id)
            }
        } else {
            await #expect(throws: StoreError.conflict) {
                try await store.redactMeetingSegment(meetingID: id, segmentID: old.id)
            }
            #expect(try await store.meeting(id: id)?.redactionGeneration == 0)
        }
        await peer.close()
        await store.close()
    }

    @Test func reopenFinishesAnInterruptedRedactionCleanup() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let id = try await finishedMeeting(store, at: Date())
        try await replace(store, meeting: id, track: .me, drafts: [.init(startMs: 50, endMs: 75, text: "Remove this")])
        let selected = try #require(try await store.meetingSegments(id: id).first)
        let prior = try #require(try await store.meeting(id: id)).recordings
        let blockedPath = "Staging/\(try #require(prior.first).id).haloaudio"
        let blocker = fixture.root.appending(path: blockedPath)
        try FileManager.default.createDirectory(at: blocker, withIntermediateDirectories: false)

        // The write committed, and the store says so.
        await #expect(throws: MeetingRedactionFailure.cleanupLeft) {
            try await store.redactMeetingSegment(meetingID: id, segmentID: selected.id)
        }
        #expect(try await store.meetingSegments(id: id).isEmpty)
        let replacements = try #require(try await store.meeting(id: id)).recordings
        #expect(Set(replacements.map(\.id)).isDisjoint(with: prior.map(\.id)))
        #expect(
            try await store.withDatabase { db in
                try Bool.fetchOne(
                    db, sql: "SELECT EXISTS(SELECT 1 FROM meeting_purge_pending WHERE relative_path = ?)",
                    arguments: [blockedPath])
            } == true)
        await store.close()

        try FileManager.default.removeItem(at: blocker)
        let reopened = fixture.store()
        try await reopened.open()
        #expect(try await reopened.meetingSegments(id: id).isEmpty)
        #expect(try await reopened.meeting(id: id)?.recordings == replacements)
        for track in prior {
            #expect(try await wrappedKey(reopened, recordingID: track.id) == nil)
            #expect(
                !FileManager.default.fileExists(
                    atPath: fixture.root.appending(path: "Audio/\(track.id).haloaudio").path))
        }
        for track in replacements {
            #expect(try await reopened.readSamples(recordingID: track.id)[(50 * 16)..<(75 * 16)].allSatisfy { $0 == 0 })
        }
        #expect(
            try await reopened.withDatabase { db in
                try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM meeting_purge_pending")
            } == 0)
        await reopened.close()
    }

    @Test func redactionClipsToTheSamplesOfAResumedRecording() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let now = Date()
        let id = try await startMeeting(store, at: now)
        for (offset, count) in [(0, 16_000), (1_000, 100)] {
            try await store.beginMeetingJournal(
                id: id, track: .me, startOffsetMs: offset, createdAt: now, audioExpiresAt: nil)
            try await store.appendMeetingAudio(id: id, track: .me, samples: rampSamples(count))
            try await store.finishMeetingJournal(id: id, track: .me)
        }
        try await store.setMeetingState(id: id, .done, endedAt: now, durationMs: 1_011)
        try await replace(
            store, meeting: id, track: .me,
            drafts: [
                .init(startMs: 1_004, endMs: 1_008, text: "Overlaps final samples"),
                .init(startMs: 1_009, endMs: 1_011, text: "Starts after audio"),
            ])
        let segments = try await store.meetingSegments(id: id)
        let prior = try #require(try await store.meeting(id: id)).recordings
        let first = try #require(prior.first)
        let resumed = try #require(prior.last)
        var expected = try await store.readSamples(recordingID: resumed.id)
        let afterAudio = try #require(segments.last)
        try await store.redactMeetingSegment(meetingID: id, segmentID: afterAudio.id)
        #expect(try await store.meeting(id: id)?.recordings == prior)

        let overlap = try #require(segments.first)
        try await store.redactMeetingSegment(meetingID: id, segmentID: overlap.id)
        let next = try #require(try await store.meeting(id: id)).recordings
        let replacement = try #require(next.last)
        #expect(next.count == 2 && next.first == first && replacement.id != resumed.id)
        #expect(replacement.startOffsetMs == 1_000)
        for index in 64..<100 { expected[index] = 0 }
        #expect(try await store.readSamples(recordingID: replacement.id) == expected)
        await store.close()
    }

    @Test func supersededCaptionsCannotReturnAndNewPassesHonorTheRangeAfterReopen() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let id = try await store.insertMeeting(title: nil, createdAt: Date())
        try await replace(
            store, meeting: id, track: .me,
            drafts: [
                .init(startMs: 100, endMs: 200, text: "secret"),
                .init(startMs: 200, endMs: 201, text: "after"),
            ])
        let initial = try #require(try await store.meeting(id: id))
        let selected = try #require(try await store.meetingSegments(id: id).first)
        try await store.insertLiveSegments(
            meetingID: id, track: .others, segments: [.init(startMs: 100, endMs: 100, text: "zero")],
            onSpeakers: false, redactionGeneration: initial.redactionGeneration)
        // An older pass can timestamp the same speech differently. Its entire result must be refused.
        let stale = MeetingTranscript(
            segments: [.init(startMilliseconds: 300, endMilliseconds: 305, text: "stale")],
            engine: .ultra, audioMilliseconds: 400, decodeMilliseconds: 10)
        try await store.prepareFinalTranscript(id: id, language: nil)
        try await store.redactMeetingSegment(meetingID: id, segmentID: selected.id)
        #expect(try await store.meetingSegments(id: id).map(\.text) == ["after"])
        await #expect(throws: StoreError.conflict) {
            try await store.commitFinalTranscript(
                id: id, tracks: [.me: stale], redactionGeneration: initial.redactionGeneration)
        }
        await #expect(throws: StoreError.conflict) {
            try await store.insertLiveSegments(
                meetingID: id, track: .me, segments: [.init(startMs: 300, endMs: 305, text: "stale live")],
                onSpeakers: false, redactionGeneration: initial.redactionGeneration)
        }
        await #expect(throws: StoreError.invalidJournal) {
            try await store.markFinalFailed(id: id, stoppedMs: 0, redactionGeneration: initial.redactionGeneration)
        }
        await store.close()

        let reopened = fixture.store()
        try await reopened.open()
        let generation = try #require(try await reopened.meeting(id: id)?.redactionGeneration)
        #expect(generation == initial.redactionGeneration + 1)
        await #expect(throws: StoreError.conflict) {
            try await reopened.commitFinalTranscript(
                id: id, tracks: [.me: stale], redactionGeneration: initial.redactionGeneration)
        }
        let fresh = MeetingTranscript(
            segments: [
                .init(startMilliseconds: 90, endMilliseconds: 100, text: "before"),
                .init(startMilliseconds: 99, endMilliseconds: 101, text: "straddles"),
                .init(startMilliseconds: 100, endMilliseconds: 100, text: "zero"),
                .init(startMilliseconds: 200, endMilliseconds: 201, text: "after"),
            ], engine: .ultra, audioMilliseconds: 400, decodeMilliseconds: 10)
        try await reopened.commitFinalTranscript(id: id, tracks: [.me: fresh], redactionGeneration: generation)
        #expect(try await reopened.meetingSegments(id: id).map(\.text) == ["before", "after"])
        #expect(try await reopened.resumeMeeting(id: id, gapStartMs: 400, gapEndMs: 500) == generation)
        await #expect(throws: StoreError.invalidJournal) {
            try await reopened.prepareFinalTranscript(id: id, language: "fr")
        }
        #expect(try await reopened.meeting(id: id)?.state == .recording)
        #expect(try await reopened.meeting(id: id)?.language == initial.language)
        try await reopened.insertLiveSegments(
            meetingID: id, track: .others,
            segments: [
                .init(startMs: 99, endMs: 101, text: "straddles"),
                .init(startMs: 500, endMs: 600, text: "resumed"),
            ], onSpeakers: false, redactionGeneration: generation)
        #expect(try await reopened.meetingSegments(id: id).map(\.text) == ["before", "after", "resumed"])
        await reopened.close()
    }

    @Test func aPointCaptionCanBeRedactedWithoutRemovingTheNextPoint() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let id = try await store.insertMeeting(title: nil, createdAt: Date())
        try await replace(
            store, meeting: id, track: .me,
            drafts: [
                .init(startMs: 10, endMs: 10, text: "first"),
                .init(startMs: 11, endMs: 11, text: "second"),
            ])
        let captions = try await store.meetingSegments(id: id)
        let first = try #require(captions.first)
        let second = try #require(captions.last)
        try await store.redactMeetingSegment(meetingID: id, segmentID: first.id)
        #expect(try await store.meetingSegments(id: id) == [second])
        try await store.redactMeetingSegment(meetingID: id, segmentID: second.id)
        #expect(try await store.meetingSegments(id: id).isEmpty)
        #expect(try await store.meeting(id: id)?.redactionGeneration == 2)
        await store.close()
    }

    private func replace(_ store: LocalStore, meeting: String, track: MeetingTrack, drafts: [MeetingSegmentDraft])
        async throws
    {
        try await store.replaceSegments(meetingID: meeting, track: track, with: drafts, engine: "test", ms: 1)
    }
}
