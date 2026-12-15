import Foundation
import Synchronization
import Testing

@testable import HaloData

extension LocalStore {
    /// The first `written` frame writes land; every later one stops halfway and throws what `FileHandle` throws on a
    /// full disk.
    fileprivate func failFrameWrites(after written: Int) {
        let landed = Mutex(0)
        journalFrameWriter = { handle, data in
            let index = landed.withLock { count in
                defer { count += 1 }
                return count
            }
            guard index >= written else { return try handle.write(contentsOf: data) }
            try handle.write(contentsOf: data.prefix(data.count / 2))
            throw NSError(
                domain: NSCocoaErrorDomain, code: CocoaError.fileWriteUnknown.rawValue,
                userInfo: [NSUnderlyingErrorKey: NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC))])
        }
    }
}

/// A meeting track whose journal write fails keeps every complete frame written before the failure, as crash
/// recovery does, instead of losing the whole track.
@Suite struct MeetingJournalFailureTests {
    private let fullFrame = AudioFile.frameLength(samples: AudioFile.samplesPerFrame, format: .int16)

    /// Journals `seconds` whole seconds of the Me track; frame `failing` (counting from 1) fails halfway.
    private func failedTrack(_ store: LocalStore, seconds: Int, failing: Int) async throws -> (String, [Float]) {
        let id = try await startMeeting(store)
        try await store.beginMeetingJournal(
            id: id, track: .me, startOffsetMs: 0, createdAt: Date(), audioExpiresAt: nil)
        await store.failFrameWrites(after: failing - 1)
        let input = sineSamples(seconds * AudioFile.samplesPerFrame)
        await #expect(throws: StoreError.diskFull) {
            try await appendMeetingInChunks(store, id: id, track: .me, samples: input, chunk: 16_000)
        }
        return (id, input)
    }

    @Test func aFailedFrameKeepsTheFramesBeforeIt() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let (id, input) = try await failedTrack(store, seconds: 6, failing: 5)
        try await store.finishMeetingJournal(id: id, track: .me)

        let record = try #require(try await store.meeting(id: id))
        let recording = try #require(record.recordings.first)
        #expect(record.recordings.count == 1)
        #expect(recording.frameCount == 4)
        let audio = fixture.root.appending(path: "Audio/\(recording.id).haloaudio")
        // The half-written fifth frame is cut.
        #expect(fileSize(audio) == AudioFile.headerLength + 4 * fullFrame)
        #expect(regularFiles(under: fixture.root.appending(path: "Staging")).isEmpty)
        let kept = try await store.readSamples(recordingID: recording.id)
        #expect(kept == pcm16(Array(input.prefix(4 * AudioFile.samplesPerFrame))))
    }

    @Test func aFailedFirstFrameKeepsNoRecording() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let (id, _) = try await failedTrack(store, seconds: 2, failing: 1)
        try await store.finishMeetingJournal(id: id, track: .me)
        #expect(try await store.meeting(id: id)?.recordings.isEmpty == true)
        #expect(regularFiles(under: fixture.root.appending(path: "Staging")).isEmpty)
    }

    /// The salvage at the finish cannot move the file (a file is in its place); the recording stays with no frame
    /// count, and the next open keeps its complete frames without changing the meeting's state.
    @Test func aSalvageThatFailsAtTheFinishIsDoneAtTheNextOpen() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let (id, input) = try await failedTrack(store, seconds: 4, failing: 3)
        let recordingID = try #require(try await store.meeting(id: id)?.recordings.first?.id)
        let blocker = fixture.root.appending(path: "Audio/\(recordingID).haloaudio")
        try Data().write(to: blocker)
        await #expect(throws: StoreError.fileSystem) { try await store.finishMeetingJournal(id: id, track: .me) }
        try FileManager.default.removeItem(at: blocker)
        try await store.setMeetingState(id: id, .processing, endedAt: Date(), durationMs: 4_000)
        #expect(try await store.meeting(id: id)?.recordings.map(\.frameCount) == [0])
        await store.close()

        let reopened = fixture.store()
        try await reopened.open()
        let record = try #require(try await reopened.meeting(id: id))
        #expect(record.state == .processing)
        #expect(record.recordings.map(\.frameCount) == [2])
        #expect(regularFiles(under: fixture.root.appending(path: "Staging")).isEmpty)
        let kept = try await reopened.readSamples(recordingID: recordingID)
        #expect(kept == pcm16(Array(input.prefix(2 * AudioFile.samplesPerFrame))))
    }
}
