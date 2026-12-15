import Foundation
import GRDB
import Synchronization
import Testing

@testable import HaloData

/// How many of the next recording finish commits fail, as SQLITE_FULL would after the file already moved.
private final class CommitFailures: Sendable {
    let remaining = Mutex(0)

    func set(_ count: Int) { remaining.withLock { $0 = count } }

    func take() -> Bool {
        remaining.withLock { count in
            guard count > 0 else { return false }
            count -= 1
            return true
        }
    }
}

extension LocalStore {
    /// Every `UPDATE` of a recording's frame count aborts while `failures` has some left. Temporary, so it lives
    /// only on the writer connection until the store closes.
    fileprivate func failFrameCountCommits(_ failures: CommitFailures) async throws {
        let check = DatabaseFunction("halo_test_fail_commit", argumentCount: 0, pure: false) { _ in
            failures.take() ? 1 : 0
        }
        try await write { db in
            db.add(function: check)
            try db.execute(
                sql: """
                    CREATE TEMP TRIGGER halo_test_fail_commit BEFORE UPDATE OF frame_count ON main.recording
                    WHEN halo_test_fail_commit() BEGIN SELECT RAISE(ABORT, 'database or disk is full'); END
                    """)
        }
    }
}

/// A finish moves the file to `Audio/` before the commit that points the row at it. When that commit fails or is
/// cut off, the row still names `Staging/` with no frame count; every recovery finds the file in `Audio/` and keeps
/// the whole recording.
@Suite struct MovedJournalCommitTests {
    /// A meeting with `seconds` of the Me track journaled and still open.
    private func journaledTrack(_ store: LocalStore, seconds: Int) async throws -> (String, [Float]) {
        let id = try await startMeeting(store)
        try await store.beginMeetingJournal(
            id: id, track: .me, startOffsetMs: 0, createdAt: Date(), audioExpiresAt: nil)
        let input = sineSamples(seconds * AudioFile.samplesPerFrame)
        try await appendMeetingInChunks(store, id: id, track: .me, samples: input, chunk: 16_000)
        return (id, input)
    }

    @Test func aFailedFinishCommitIsRepairedInTheSameSession() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let (id, input) = try await journaledTrack(store, seconds: 3)
        let failures = CommitFailures()
        try await store.failFrameCountCommits(failures)
        failures.set(1)
        try await store.finishMeetingJournal(id: id, track: .me)

        let recording = try #require(try await store.meeting(id: id)?.recordings.first)
        #expect(recording.frameCount == 3)
        #expect(regularFiles(under: fixture.root.appending(path: "Staging")).isEmpty)
        #expect(try await store.readSamples(recordingID: recording.id) == pcm16(input))
    }

    /// The repair fails too: the finish throws and the wake recovery (`recoverMeeting`) keeps the track.
    @Test func theWakeRecoveryKeepsAMovedTrack() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let (id, input) = try await journaledTrack(store, seconds: 3)
        let failures = CommitFailures()
        try await store.failFrameCountCommits(failures)
        failures.set(2)
        await #expect(throws: (any Error).self) { try await store.finishMeetingJournal(id: id, track: .me) }
        let recordingID = try #require(try await store.meeting(id: id)?.recordings.first?.id)
        #expect(try await store.meeting(id: id)?.recordings.map(\.frameCount) == [0])
        let audio = fixture.root.appending(path: "Audio/\(recordingID).haloaudio")
        #expect(FileManager.default.fileExists(atPath: audio.path))

        #expect(try await store.recoverMeeting(id: id))
        let record = try #require(try await store.meeting(id: id))
        #expect(record.state == .interrupted)
        #expect(record.recordings.map(\.frameCount) == [3])
        #expect(try await store.readSamples(recordingID: recordingID) == pcm16(input))
    }

    /// The commit was cut off: the next open keeps the track.
    @Test func theNextOpenKeepsAMovedTrack() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let (id, input) = try await journaledTrack(store, seconds: 3)
        let failures = CommitFailures()
        try await store.failFrameCountCommits(failures)
        failures.set(2)
        await #expect(throws: (any Error).self) { try await store.finishMeetingJournal(id: id, track: .me) }
        let recordingID = try #require(try await store.meeting(id: id)?.recordings.first?.id)
        await store.close()

        let reopened = fixture.store()
        try await reopened.open()
        let record = try #require(try await reopened.meeting(id: id))
        #expect(record.state == .interrupted)
        #expect(record.recordings.map(\.frameCount) == [3])
        #expect(try await reopened.readSamples(recordingID: recordingID) == pcm16(input))
        #expect(regularFiles(under: fixture.root.appending(path: "Staging")).isEmpty)
    }

    /// The meeting stopped and its final pass ran without the track the failed finish left behind. Until
    /// transcribed never sweeps that track's audio, and the next open keeps it and queues the final pass again.
    @Test func aDoneMeetingKeepsAMovedTrackAndWritesItsFinalPassAgain() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let (id, input) = try await journaledTrack(store, seconds: 3)
        let failures = CommitFailures()
        try await store.failFrameCountCommits(failures)
        failures.set(2)
        await #expect(throws: (any Error).self) { try await store.finishMeetingJournal(id: id, track: .me) }
        let recordingID = try #require(try await store.meeting(id: id)?.recordings.first?.id)
        try await store.setMeetingState(id: id, .processing, endedAt: Date(), durationMs: 3_000)
        try await store.markFinalDone(id: id)
        try await store.applyMeetingRetention(audioSeconds: nil, untilTranscribed: true, at: Date())
        let audio = fixture.root.appending(path: "Audio/\(recordingID).haloaudio")
        #expect(FileManager.default.fileExists(atPath: audio.path))
        #expect(try await store.meeting(id: id)?.recordings.map(\.frameCount) == [0])
        await store.close()

        let reopened = fixture.store()
        try await reopened.open()
        let record = try #require(try await reopened.meeting(id: id))
        #expect(record.state == .processing)
        #expect(record.recordings.map(\.frameCount) == [3])
        #expect(try await reopened.readSamples(recordingID: recordingID) == pcm16(input))
    }

    /// A dictation whose finish moved the file but did not commit is recovered from `Audio/`.
    @Test func dictationRecoveryKeepsAMovedJournal() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let id = UUID()
        try await beginJournal(store, id: id)
        let input = sineSamples(2 * AudioFile.samplesPerFrame)
        try await appendInChunks(store, id: id, samples: input)
        // The finish's file step, without its commit.
        let end = try await store.endJournal(LocalStore.key(id))
        guard case .audio(let recordingID, _, _, _, _) = end else {
            Issue.record("the journal did not finish")
            return
        }

        let counts = try await store.recoverDictationsNow()
        #expect(counts == DictationRecoveryCounts(recovered: 1, empty: 0))
        let record = try #require(try await store.dictation(id: LocalStore.key(id)))
        #expect(record.state == .untranscribed)
        #expect(record.recordingID == recordingID)
        #expect(try await store.readSamples(recordingID: recordingID) == input)
    }
}
