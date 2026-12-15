import CryptoKit
import Foundation
import GRDB
import HaloCore
import Testing

@testable import HaloData

@Suite struct MeetingJournalTests {
    private let fullFrame = AudioFile.frameLength(samples: AudioFile.samplesPerFrame, format: .int16)

    @Test func thirtySecondsPerTrackRoundTripByteForByte() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let id = try await startMeeting(store, title: "Weekly sync")
        for track in MeetingTrack.allCases {
            try await store.beginMeetingJournal(
                id: id, track: track, startOffsetMs: 0, createdAt: Date(), audioExpiresAt: nil)
        }
        let me = sineSamples(480_000)
        let others = rampSamples(480_000)
        let staged = try await stagingFiles(fixture, store, id)
        for second in 0..<30 {
            let range = (second * 16_000)..<((second + 1) * 16_000)
            try await store.appendMeetingAudio(id: id, track: .me, samples: Array(me[range]))
            try await store.appendMeetingAudio(id: id, track: .others, samples: Array(others[range]))
            // Each append of a whole second lands one frame on disk.
            for url in staged.values {
                #expect(fileSize(url) == AudioFile.headerLength + (second + 1) * fullFrame)
            }
        }
        for track in MeetingTrack.allCases {
            try await store.finishMeetingJournal(id: id, track: track)
        }
        for url in staged.values {
            #expect(!FileManager.default.fileExists(atPath: url.path))
        }
        let record = try #require(try await store.meeting(id: id))
        #expect(record.recordings.count == 2)
        for recording in record.recordings {
            #expect(recording.frameCount == 30)
            let audio = fixture.root.appending(path: "Audio/\(recording.id).haloaudio")
            #expect(fileSize(audio) == AudioFile.headerLength + 30 * fullFrame)
            let samples = try await store.readSamples(recordingID: recording.id)
            #expect(samples == pcm16(recording.track == .me ? me : others))
        }
        #expect(Set(record.recordings.map(\.track)) == Set(MeetingTrack.allCases))
        #expect(record.state == .recording)
        #expect(record.sourceApp == "Zoom")
        #expect(record.language == "en")
        #expect(record.hasAudio)
    }

    /// Spec "One second at a time": 3 s of one track are 3 frames on disk and each decrypts to its samples.
    @Test func threeSecondsAreThreeFramesThatDecrypt() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let id = try await startMeeting(store)
        try await store.beginMeetingJournal(
            id: id, track: .others, startOffsetMs: 0, createdAt: Date(), audioExpiresAt: nil)
        let input = rampSamples(48_000)
        try await appendMeetingInChunks(store, id: id, track: .others, samples: input, chunk: 4_000)
        let url = try #require(try await stagingFiles(fixture, store, id)[.others])
        #expect(fileSize(url) == AudioFile.headerLength + 3 * fullFrame)
        let wrapped = try await store.withDatabase { db in
            try Data.fetchOne(
                db, sql: "SELECT wrapped_file_key FROM recording WHERE subject_id = ? AND track = 'others'",
                arguments: [id])
        }
        let audioKey = try #require(await fixture.keys.audioKey())
        let key = try unwrapFileKey(try #require(wrapped), audioKey: audioKey)
        let frames = try AudioFile.readCompleteFrames(from: url, fileKey: key)
        #expect(frames.samples == pcm16(input))
        #expect(!frames.tornTail)
        #expect(!frames.corrupt)
    }

    @Test func aFailedMeetingStoresFailedAndWhereItStopped() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let id = try await finishedMeeting(store, at: Date(), state: .processing)
        try await store.markFinalFailed(id: id, stoppedMs: 1_122_000)
        let record = try #require(try await store.meeting(id: id))
        #expect(record.state == .failed)
        #expect(record.finalStoppedMs == 1_122_000)
        #expect(record.hasAudio)
    }

    @Test func stateLanguageSpansAndLiveSegmentsAreStored() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let id = try await startMeeting(store)
        try await store.insertLiveSegments(
            meetingID: id, track: .me,
            segments: [
                MeetingSegmentDraft(startMs: 0, endMs: 1_500, text: "Morning everyone."),
                MeetingSegmentDraft(startMs: 4_000, endMs: 5_000, text: "Let's start.", gated: true),
            ], onSpeakers: false)
        try await store.insertLiveSegments(
            meetingID: id, track: .others,
            segments: [MeetingSegmentDraft(startMs: 2_000, endMs: 3_500, text: "Hi there.")], onSpeakers: false)
        try await store.addSpan(meetingID: id, MeetingSpan(track: nil, startMs: 6_000, endMs: 9_000, reason: .paused))
        try await store.addSpan(
            meetingID: id, MeetingSpan(track: .me, startMs: 10_000, endMs: 14_000, reason: .dictation))
        try await store.setMeetingLanguage(id: id, language: "de")
        try await store.setOthersCaptured(id: id, .no)
        let ended = Date()
        try await store.setMeetingState(
            id: id, .processing, endedAt: ended, durationMs: 15_000, autoStopReason: "callEnded")

        let segments = try await store.meetingSegments(id: id)
        #expect(segments.map(\.text) == ["Morning everyone.", "Hi there.", "Let's start."])
        #expect(segments.map(\.track) == [.me, .others, .me])
        #expect(segments.allSatisfy { $0.pass == .live })
        #expect(segments.map(\.gated) == [false, false, true])
        let record = try #require(try await store.meeting(id: id))
        #expect(record.state == .processing)
        #expect(record.language == "de")
        #expect(record.othersCaptured == .no)
        #expect(record.durationMs == 15_000)
        #expect(record.autoStopReason == "callEnded")
        #expect(record.endedAt.map { abs($0.timeIntervalSince(ended)) < 1 } == true)
        #expect(
            record.spans == [
                MeetingSpan(track: nil, startMs: 6_000, endMs: 9_000, reason: .paused),
                MeetingSpan(track: .me, startMs: 10_000, endMs: 14_000, reason: .dictation),
            ])
        #expect(!record.hasAudio)
        await #expect(throws: StoreError.invalidJournal) {
            try await store.setMeetingState(id: "missing", .done)
        }
    }

    @Test func resumeRollsBackItsStateWhenTheGapCannotBeWritten() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let id = try await startMeeting(store)
        try await store.setMeetingState(id: id, .processing, endedAt: .now, durationMs: 1_000, autoStopReason: "sleep")
        let stopped = try #require(try await store.meeting(id: id))
        try await store.withWrite { db in
            try db.execute(
                sql: """
                    CREATE TRIGGER reject_resume_gap BEFORE INSERT ON meeting_span
                    WHEN NEW.reason = 'paused'
                    BEGIN SELECT RAISE(ABORT, 'test gap failure'); END
                    """)
        }

        await #expect(throws: DatabaseError.self) {
            try await store.resumeMeeting(id: id, gapStartMs: 1_000, gapEndMs: 2_000)
        }
        let afterFailure = try #require(try await store.meeting(id: id))
        #expect(afterFailure.state == .processing)
        #expect(afterFailure.endedAt == stopped.endedAt)
        #expect(afterFailure.durationMs == stopped.durationMs)
        #expect(afterFailure.autoStopReason == stopped.autoStopReason)
        #expect(afterFailure.spans.isEmpty)
        #expect(try await store.meetingIDs(in: [.recording, .paused]).isEmpty)

        try await store.withWrite { db in try db.execute(sql: "DROP TRIGGER reject_resume_gap") }
        try await store.resumeMeeting(id: id, gapStartMs: 1_000, gapEndMs: 2_000)
        let resumed = try #require(try await store.meeting(id: id))
        #expect(resumed.state == .recording)
        #expect(resumed.endedAt == nil && resumed.durationMs == nil && resumed.autoStopReason == nil)
        #expect(resumed.spans == [MeetingSpan(track: nil, startMs: 1_000, endMs: 2_000, reason: .paused)])
    }

    @Test func aJournalNeedsARecordingMeetingAndATrackWithNoAudioKeepsNoRecording() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let id = try await startMeeting(store)
        try await store.beginMeetingJournal(
            id: id, track: .me, startOffsetMs: 0, createdAt: Date(), audioExpiresAt: nil)
        await #expect(throws: StoreError.invalidJournal) {
            try await store.beginMeetingJournal(
                id: id, track: .me, startOffsetMs: 0, createdAt: Date(), audioExpiresAt: nil)
        }
        try await store.finishMeetingJournal(id: id, track: .me)
        #expect(try await store.meeting(id: id)?.recordings.isEmpty == true)
        #expect(regularFiles(under: fixture.root.appending(path: "Staging")).isEmpty)

        try await store.setMeetingState(id: id, .paused)
        await #expect(throws: StoreError.invalidJournal) {
            try await store.beginMeetingJournal(
                id: id, track: .others, startOffsetMs: 0, createdAt: Date(), audioExpiresAt: nil)
        }
        #expect(regularFiles(under: fixture.root.appending(path: "Staging")).isEmpty)

        // A resumed meeting appends a recording placed later on the timeline.
        try await store.setMeetingState(id: id, .recording)
        try await store.beginMeetingJournal(
            id: id, track: .others, startOffsetMs: 40_000, createdAt: Date(), audioExpiresAt: nil)
        try await store.appendMeetingAudio(id: id, track: .others, samples: rampSamples(8_000))
        try await store.finishMeetingJournal(id: id, track: .others)
        let recordings = try #require(try await store.meeting(id: id)).recordings
        #expect(recordings.map(\.startOffsetMs) == [40_000])
        #expect(recordings.map(\.track) == [.others])
    }
}

@Suite struct MeetingRecoveryTests {
    private let fullFrame = AudioFile.frameLength(samples: AudioFile.samplesPerFrame, format: .int16)

    /// Journals `seconds` on both tracks plus live captions, then closes without finishing.
    private func interrupted(_ fixture: StoreFixture, seconds: Int) async throws -> (String, [MeetingTrack: URL]) {
        let store = fixture.store()
        try await store.open()
        let id = try await startMeeting(store, title: "Interrupted")
        for track in MeetingTrack.allCases {
            try await store.beginMeetingJournal(
                id: id, track: track, startOffsetMs: 0, createdAt: Date(), audioExpiresAt: nil)
        }
        try await appendMeetingInChunks(store, id: id, track: .me, samples: sineSamples(seconds * 16_000))
        try await appendMeetingInChunks(store, id: id, track: .others, samples: rampSamples(seconds * 16_000))
        try await store.insertLiveSegments(
            meetingID: id, track: .others,
            segments: [MeetingSegmentDraft(startMs: 1_000, endMs: 2_000, text: "Can you hear me")], onSpeakers: false)
        let staged = try await stagingFiles(fixture, store, id)
        await store.close()
        return (id, staged)
    }

    enum LegacyAudioCase: CaseIterable {
        case float32, int16, ambiguous, mismatched
    }

    @Test(arguments: LegacyAudioCase.allCases)
    func legacyMeetingAudioRequiresAnUnambiguousFormat(scenario: LegacyAudioCase) async throws {
        let format: AudioFile.SampleFormat = scenario == .float32 ? .float32 : .int16
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let meeting = try await startMeeting(store)
        try await store.beginMeetingJournal(
            id: meeting, track: .me, startOffsetMs: 500, createdAt: Date(), audioExpiresAt: nil)
        let url = try #require(try await stagingFiles(fixture, store, meeting)[.me])
        let id = url.deletingPathExtension().lastPathComponent
        let wrapped = try #require(try await wrappedKey(store, recordingID: id))
        let key = try unwrapFileKey(wrapped, audioKey: #require(await fixture.keys.audioKey()))
        await store.close()

        let uuid = try #require(UUID(uuidString: id))
        let prefix = Data([3, 8, 2, 9])
        var file = AudioFile.header(recordingID: uuid, noncePrefix: prefix)
        file[34] = UInt8(scenario == .mismatched ? AudioFile.SampleFormat.float32.rawValue : format.rawValue)
        let input = sineSamples(16_000)
        // Both prior writers used Float32's AAD. Pass the historical PCM bytes through that writer.
        let bytes = AudioFile.encode(input, format: format)
        let words = try SpeechAudioFormat.samples(from: bytes)
        for index in 0..<(scenario == .ambiguous ? 1 : 2) {
            file += try AudioFile.frame(
                index: UInt32(index), samples: words, recordingID: uuid, noncePrefix: prefix, fileKey: key)
        }
        try file.write(to: url)
        let reopened = fixture.store()
        try await reopened.open()
        let record = try #require(try await reopened.meeting(id: meeting))
        if scenario == .ambiguous || scenario == .mismatched {
            #expect(record.durationMs == nil)
            #expect(record.recordings.map(\.frameCount) == [0])
            #expect(try await wrappedKey(reopened, recordingID: id) == wrapped)
            #expect(try Data(contentsOf: url) == file)
            await #expect(throws: (any Error).self) { try await reopened.readSamples(recordingID: id) }
            return
        }
        #expect(record.durationMs == 2500)
        #expect(record.recordings.map(\.frameCount) == [2])
        let expected = format == .int16 ? pcm16(input) : input
        #expect(try await reopened.readSamples(recordingID: id) == expected + expected)
    }

    @Test(arguments: [false, true])
    func meetingRecoveryRetainsUnauthenticatedRecording(changeHeader: Bool) async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let (meeting, staged) = try await interrupted(fixture, seconds: 1)
        let url = try #require(staged[.me])
        let id = url.deletingPathExtension().lastPathComponent
        try flipByte(url, at: changeHeader ? 34 : AudioFile.headerLength + 16)
        let original = try Data(contentsOf: url)
        let reopened = fixture.store()
        try await reopened.open()
        let record = try #require(try await reopened.meeting(id: meeting))
        #expect(record.recordings.first { $0.id == id }?.frameCount == 0)
        #expect(try await wrappedKey(reopened, recordingID: id) != nil)
        #expect(try Data(contentsOf: url) == original)
        await #expect(throws: (any Error).self) { try await reopened.readSamples(recordingID: id) }
    }

    /// Spec "Killed mid-meeting".
    @Test func killedMidMeeting() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let (id, staged) = try await interrupted(fixture, seconds: 30)
        let store = fixture.store()
        try await store.open()
        #expect(await store.lastMeetingRecoveryCount == 1)
        let record = try #require(try await store.meeting(id: id))
        #expect(record.state == .interrupted)
        #expect(record.durationMs == 30_000)
        #expect(record.recordings.count == 2)
        for recording in record.recordings {
            #expect(recording.frameCount >= 29)
            let samples = try await store.readSamples(recordingID: recording.id)
            #expect(samples.count >= 29 * 16_000)
            #expect(samples == pcm16(recording.track == .me ? sineSamples(480_000) : rampSamples(480_000)))
            #expect(
                FileManager.default.fileExists(
                    atPath: fixture.root.appending(path: "Audio/\(recording.id).haloaudio").path))
        }
        for url in staged.values {
            #expect(!FileManager.default.fileExists(atPath: url.path))
        }
        #expect(try await store.meetingSegments(id: id).map(\.text) == ["Can you hear me"])
        await store.close()

        // A second open finds nothing left to recover.
        let again = fixture.store()
        try await again.open()
        #expect(await again.lastMeetingRecoveryCount == 0)
        #expect(await again.lastMeetingRecoveryBatch == nil)
        #expect(try await again.meeting(id: id)?.state == .interrupted)
    }

    /// Spec "Torn tail".
    @Test func aTornTailIsDropped() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let (id, staged) = try await interrupted(fixture, seconds: 5)
        let others = try #require(staged[.others])
        #expect(fileSize(others) == AudioFile.headerLength + 5 * fullFrame)
        try truncateFile(others, to: AudioFile.headerLength + 4 * fullFrame + 1_000)

        let store = fixture.store()
        try await store.open()
        #expect(await store.lastMeetingRecoveryCount == 1)
        let record = try #require(try await store.meeting(id: id))
        let recovered = try #require(record.recordings.first { $0.track == .others })
        #expect(recovered.frameCount == 4)
        #expect(
            try await store.readSamples(recordingID: recovered.id) == pcm16(Array(rampSamples(80_000).prefix(64_000))))
        let me = try #require(record.recordings.first { $0.track == .me })
        #expect(me.frameCount == 5)
        #expect(record.durationMs == 5_000)
    }

    @Test func dictationAndMeetingRecoveryRunInTheSameOpen() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let dictation = UUID()
        try await beginJournal(store, id: dictation)
        try await appendInChunks(store, id: dictation, samples: sineSamples(32_000))
        let meetingStart = Date()
        let meeting = try await startMeeting(store, at: meetingStart)
        try await store.beginMeetingJournal(
            id: meeting, track: .me, startOffsetMs: 0, createdAt: Date(), audioExpiresAt: nil)
        try await appendMeetingInChunks(store, id: meeting, track: .me, samples: sineSamples(32_000))
        try await store.setMeetingState(id: meeting, .paused)
        // An empty meeting journal leaves no recording, and the meeting still recovers.
        let empty = try await startMeeting(store, at: meetingStart)
        try await store.beginMeetingJournal(
            id: empty, track: .others, startOffsetMs: 0, createdAt: Date(), audioExpiresAt: nil)
        await store.close()

        let reopened = fixture.store()
        try await reopened.open()
        #expect(await reopened.lastRecoveryCounts == DictationRecoveryCounts(recovered: 1, empty: 0))
        let newestID = max(meeting, empty)
        #expect(await reopened.lastMeetingRecoveryBatch == MeetingRecoveryBatch(count: 2, newestID: newestID))
        #expect(try await reopened.dictation(id: LocalStore.key(dictation))?.state == .untranscribed)
        let recovered = try #require(try await reopened.meeting(id: meeting))
        #expect(recovered.state == .interrupted)
        #expect(recovered.recordings.map(\.frameCount) == [2])
        let bare = try #require(try await reopened.meeting(id: empty))
        #expect(bare.state == .interrupted)
        #expect(bare.recordings.isEmpty)
        #expect(regularFiles(under: fixture.root.appending(path: "Staging")).isEmpty)
    }

    @Test func recoverOneMeetingOnAnOpenStore() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let id = try await startMeeting(store)
        try await store.beginMeetingJournal(
            id: id, track: .me, startOffsetMs: 0, createdAt: Date(), audioExpiresAt: nil)
        try await store.beginMeetingJournal(
            id: id, track: .others, startOffsetMs: 0, createdAt: Date(), audioExpiresAt: nil)
        try await appendMeetingInChunks(store, id: id, track: .me, samples: sineSamples(40_000))
        try await appendMeetingInChunks(store, id: id, track: .others, samples: rampSamples(40_000))

        #expect(try await store.recoverMeeting(id: id))
        let record = try #require(try await store.meeting(id: id))
        #expect(record.state == .interrupted)
        // The journal's open file closed: the 8,000 samples never sealed into a frame are not kept.
        #expect(record.recordings.map(\.frameCount) == [2, 2])
        await #expect(throws: StoreError.invalidJournal) {
            try await store.appendMeetingAudio(id: id, track: .me, samples: [0.1])
        }
        #expect(!(try await store.recoverMeeting(id: id)))
    }

    /// Resume after an automatic stop clears the first stop's duration, end and reason, so recovery measures every
    /// recording: 2 s, a resume at 10 s and 3 s more recover as 13 s.
    @Test func aResumedMeetingRecoversItsWholeDuration() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let id = try await startMeeting(store)
        try await store.beginMeetingJournal(
            id: id, track: .me, startOffsetMs: 0, createdAt: Date(), audioExpiresAt: nil)
        try await store.appendMeetingAudio(id: id, track: .me, samples: sineSamples(32_000))
        try await store.finishMeetingJournal(id: id, track: .me)
        try await store.setMeetingState(
            id: id, .processing, endedAt: Date(), durationMs: 2_000, autoStopReason: "callEnded")

        try await store.setMeetingState(id: id, .recording)
        let reopened = try #require(try await store.meeting(id: id))
        #expect(reopened.durationMs == nil)
        #expect(reopened.endedAt == nil)
        #expect(reopened.autoStopReason == nil)
        try await store.beginMeetingJournal(
            id: id, track: .me, startOffsetMs: 10_000, createdAt: Date(), audioExpiresAt: nil)
        try await store.appendMeetingAudio(id: id, track: .me, samples: sineSamples(48_000))

        #expect(try await store.recoverMeeting(id: id))
        let record = try #require(try await store.meeting(id: id))
        #expect(record.state == .interrupted)
        #expect(record.durationMs == 13_000)
        #expect(record.autoStopReason == nil)
    }

    /// A final pass that loses the race with Resume never ends the recording meeting.
    @Test func theFinalPassCannotEndAJournalingMeeting() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let id = try await startMeeting(store)
        await #expect(throws: StoreError.invalidJournal) { try await store.markFinalDone(id: id) }
        await #expect(throws: StoreError.invalidJournal) { try await store.markFinalFailed(id: id, stoppedMs: 0) }
        try await store.setMeetingState(id: id, .paused)
        await #expect(throws: StoreError.invalidJournal) { try await store.markFinalDone(id: id) }
        #expect(try await store.meeting(id: id)?.state == .paused)
        try await store.setMeetingState(id: id, .processing)
        try await store.markFinalDone(id: id)
        #expect(try await store.meeting(id: id)?.state == .done)
    }

    /// Launch recovery's list: meetings still waiting for a final pass, oldest first, never trashed ones.
    @Test func meetingIDsByStateSkipTrashedMeetings() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let start = Date()
        let interrupted = try await startMeeting(store, at: start)
        let processing = try await startMeeting(store, at: start.addingTimeInterval(1))
        let done = try await startMeeting(store, at: start.addingTimeInterval(2))
        let trashed = try await startMeeting(store, at: start.addingTimeInterval(3))
        try await store.setMeetingState(id: interrupted, .interrupted)
        try await store.setMeetingState(id: processing, .processing)
        try await store.setMeetingState(id: done, .done)
        try await store.setMeetingState(id: trashed, .processing)
        try await store.trashMeeting(id: trashed, at: start)

        #expect(try await store.meetingIDs(in: [.interrupted, .processing]) == [interrupted, processing])
        #expect(try await store.meetingIDs(in: []) == [])
    }
}

/// The open staging file of each track of a meeting.
private func stagingFiles(_ fixture: StoreFixture, _ store: LocalStore, _ id: String) async throws
    -> [MeetingTrack: URL]
{
    let rows = try await store.withDatabase { db in
        try Row.fetchAll(
            db, sql: "SELECT track, relative_path FROM recording WHERE subject_kind = 'meeting' AND subject_id = ?",
            arguments: [id]
        ).map { row -> (String, String) in (row["track"], row["relative_path"]) }
    }
    var files: [MeetingTrack: URL] = [:]
    for (track, path) in rows {
        guard let track = MeetingTrack(rawValue: track) else { continue }
        files[track] = fixture.root.appending(path: path)
    }
    return files
}
