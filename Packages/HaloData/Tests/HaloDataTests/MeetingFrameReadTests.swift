import Foundation
import Testing

@testable import HaloData

/// `readFrames` streams a finished meeting track a few frames at a time with the same checks as `readSamples`, so
/// the post pass never holds a whole track (add-meeting-capture D11).
@Suite struct MeetingFrameReadTests {
    /// A finished Me track of 3.5 s: three full frames and a half frame.
    private func finishedTrack(_ store: LocalStore) async throws -> (recordingID: String, samples: [Float]) {
        let id = try await startMeeting(store)
        try await store.beginMeetingJournal(
            id: id, track: .me, startOffsetMs: 0, createdAt: Date(), audioExpiresAt: nil)
        let input = sineSamples(56_000)
        try await appendMeetingInChunks(store, id: id, track: .me, samples: input)
        try await store.finishMeetingJournal(id: id, track: .me)
        let recording = try #require(try await store.meeting(id: id)?.recordings.first)
        #expect(recording.frameCount == 4)
        return (recording.id, pcm16(input))
    }

    @Test func framesReadInPiecesMatchTheWholeTrack() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let (recordingID, expected) = try await finishedTrack(store)
        #expect(try await store.readSamples(recordingID: recordingID) == expected)

        var pieces: [Float] = []
        for first in 0..<4 {
            pieces += try await store.readFrames(recordingID: recordingID, first: first, count: 1)
        }
        #expect(pieces == expected)
        #expect(
            try await store.readFrames(recordingID: recordingID, first: 1, count: 2) == Array(expected[16_000..<48_000])
        )
        // A count past the end stops at the last frame.
        #expect(try await store.readFrames(recordingID: recordingID, first: 2, count: 30) == Array(expected[32_000...]))
        await #expect(throws: StoreError.invalidAudio) {
            try await store.readFrames(recordingID: recordingID, first: 4, count: 1)
        }
        await #expect(throws: StoreError.invalidAudio) {
            try await store.readFrames(recordingID: "missing", first: 0, count: 1)
        }
    }

    @Test func aDamagedFrameOrATrailingByteFailsTheRead() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let (recordingID, expected) = try await finishedTrack(store)
        let url = fixture.root.appending(path: "Audio/\(recordingID).haloaudio")

        let handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data([0]))
        try handle.close()
        // The frames before the last still read; the last must end the file.
        #expect(try await store.readFrames(recordingID: recordingID, first: 0, count: 1) == Array(expected[..<16_000]))
        await #expect(throws: StoreError.invalidAudio) {
            try await store.readFrames(recordingID: recordingID, first: 3, count: 1)
        }

        let frameStart = AudioFile.headerLength + AudioFile.frameLength(samples: 16_000, format: .int16)
        try flipByte(url, at: frameStart + 20)
        await #expect(throws: StoreError.invalidAudio) {
            try await store.readFrames(recordingID: recordingID, first: 1, count: 1)
        }
    }
}
