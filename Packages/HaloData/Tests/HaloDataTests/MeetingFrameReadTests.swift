import CryptoKit
import Foundation
import Synchronization
import Testing

@testable import HaloData

/// `readFrames` streams a finished meeting track a few frames at a time with the same checks as `readSamples`, so
/// the post pass never holds a whole track (add-meeting-capture D11).
@Suite struct MeetingFrameReadTests {
    /// A finished Me track of 3.5 s: three full frames and a half frame.
    private func finishedTrack(_ store: LocalStore) async throws -> (
        meetingID: String, recordingID: String, samples: [Float]
    ) {
        let id = try await startMeeting(store)
        try await store.beginMeetingJournal(
            id: id, track: .me, startOffsetMs: 0, createdAt: Date(), audioExpiresAt: nil)
        let input = sineSamples(56_000)
        try await appendMeetingInChunks(store, id: id, track: .me, samples: input)
        try await store.finishMeetingJournal(id: id, track: .me)
        let recording = try #require(try await store.meeting(id: id)?.recordings.first)
        #expect(recording.frameCount == 4)
        return (id, recording.id, pcm16(input))
    }

    @Test func framesReadInPiecesMatchTheWholeTrack() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let (_, recordingID, expected) = try await finishedTrack(store)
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
        let (_, recordingID, expected) = try await finishedTrack(store)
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

    @Test(arguments: [AudioFile.SampleFormat.int16, .float32])
    func boundedBufferReadsBothFormatsAndZerosItsScratch(_ format: AudioFile.SampleFormat) throws {
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let key = SymmetricKey(size: .bits256)
        let id = UUID()
        let prefix = Data(repeating: 7, count: 4)
        let frames = [sineSamples(16_000), rampSamples(16_000), [Float(0.5), -0.25, 0.75]]
        var file = AudioFile.header(recordingID: id, noncePrefix: prefix, format: format)
        for (index, frame) in frames.enumerated() {
            try file.append(
                AudioFile.frame(
                    index: UInt32(index), samples: frame, recordingID: id,
                    noncePrefix: prefix, fileKey: key, format: format))
        }
        try file.write(to: url)
        let zeroedFrames = Mutex(0)
        let observeScratch: @Sendable (Data) -> Void = { scratch in
            #expect(scratch.allSatisfy { $0 == 0 })
            zeroedFrames.withLock { $0 += 1 }
        }
        let buffer = try AudioFile.$scratchObserver.withValue(observeScratch) {
            try AudioFile.readFrameBuffer(from: url, fileKey: key, context: .meeting, first: 1, count: 10, total: 3)
        }
        let full = try AudioFile.readSamples(from: url, fileKey: key, context: .meeting)
        #expect(buffer.count == 16_003)
        #expect(buffer.withSamples(in: 0..<buffer.count) { Array($0) } == Array(full[16_000...]))
        #expect(zeroedFrames.withLock { $0 } == 2)
        buffer.zero()
        #expect(buffer.isUnloaded && buffer.storageSnapshot().allSatisfy { $0 == 0 })
    }

    @Test func playbackRequiresAStoppedMeetingAndCurrentOwnedAudio() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let (meeting, recording, expected) = try await finishedTrack(store)
        await #expect(throws: StoreError.invalidAudio) {
            try await store.readMeetingPlaybackFrames(
                meetingID: meeting, recordingID: recording,
                redactionGeneration: 0, first: 0, count: 1)
        }
        try await store.setMeetingState(id: meeting, .done)
        await #expect(throws: StoreError.invalidAudio) {
            try await store.readMeetingPlaybackFrames(
                meetingID: meeting, recordingID: recording,
                redactionGeneration: 0, first: 0, count: 11)
        }
        let other = try await store.insertMeeting(title: "Other", createdAt: Date())
        await #expect(throws: StoreError.invalidAudio) {
            try await store.readMeetingPlaybackFrames(
                meetingID: other, recordingID: recording,
                redactionGeneration: 0, first: 0, count: 1)
        }
        let tail = try await store.readMeetingPlaybackFrames(
            meetingID: meeting, recordingID: recording,
            redactionGeneration: 0, first: 3, count: 10)
        #expect(tail.count == 8_000 && tail.withSamples(in: 0..<tail.count) { Array($0) } == Array(expected[48_000...]))
        tail.zero()

        try await store.replaceSegments(
            meetingID: meeting, track: .me,
            with: [.init(startMs: 100, endMs: 200, text: "Remove this")], engine: "test", ms: 1)
        let selected = try #require(try await store.meetingSegments(id: meeting).first)
        try await store.redactMeetingSegment(meetingID: meeting, segmentID: selected.id)
        let replacement = try #require(try await store.meeting(id: meeting)?.recordings.first)
        await #expect(throws: StoreError.conflict) {
            try await store.readMeetingPlaybackFrames(
                meetingID: meeting, recordingID: replacement.id,
                redactionGeneration: 0, first: 0, count: 1)
        }
        let current = try await store.readMeetingPlaybackFrames(
            meetingID: meeting, recordingID: replacement.id,
            redactionGeneration: 1, first: 0, count: 1)
        #expect(current.withSamples(in: 1_600..<3_200) { $0.allSatisfy { $0 == 0 } } == true)
        current.zero()
        await store.close()
    }
}
