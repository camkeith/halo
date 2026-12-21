import Foundation
import HaloCore
import Testing

@testable import HaloData

@Suite struct MeetingPlaybackAudioTests {
    private func append(
        _ samples: [Float], at offset: Int, track: MeetingTrack, meeting: String, store: LocalStore
    ) async throws {
        try await store.beginMeetingJournal(
            id: meeting, track: track, startOffsetMs: offset, createdAt: Date(), audioExpiresAt: nil)
        try await appendMeetingInChunks(store, id: meeting, track: track, samples: samples)
        try await store.finishMeetingJournal(id: meeting, track: track)
    }

    private func read(
        _ playback: MeetingPlaybackAudio, track: MeetingTrack, at start: Int, count: Int
    ) async throws -> [Float] {
        let buffer = try await playback.read(track: track, at: start, count: count)
        defer { buffer.zero() }
        return try #require(buffer.withSamples(in: 0..<buffer.count) { Array($0) })
    }

    @Test func resumedTracksKeepTimeAcrossGapsOverlapAndPartialFrames() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let meeting = try await startMeeting(store)

        let first = sineSamples(20_000)
        let resumed = rampSamples(6_000)
        let later = sineSamples(333)
        let others = rampSamples(8_003)
        try await append(first, at: 250, track: .me, meeting: meeting, store: store)
        try await append(resumed, at: 1_400, track: .me, meeting: meeting, store: store)
        try await append(later, at: 2_000, track: .me, meeting: meeting, store: store)
        try await append(others, at: 500, track: .others, meeting: meeting, store: store)
        try await store.setMeetingState(id: meeting, .done)

        let record = try #require(try await store.meeting(id: meeting))
        let playback = try await MeetingPlaybackAudio(record: record, store: store)
        #expect(playback.sampleCount == 32_333)
        #expect(playback.hasTrack(.me) && playback.hasTrack(.others))

        let me: [Float] =
            Array(repeating: 0, count: 4_000) + pcm16(first) + pcm16(Array(resumed.dropFirst(1_600)))
            + Array(repeating: 0, count: 3_600) + pcm16(later)
        let them: [Float] = Array(repeating: 0, count: 8_000) + pcm16(others) + Array(repeating: 0, count: 16_330)
        let expected = [MeetingTrack.me: me, .others: them]
        for track in MeetingTrack.allCases {
            let full = try #require(expected[track])
            // An unaligned seek straddles original source frames and the overlap with a resumed recording.
            #expect(try await read(playback, track: track, at: 12_577, count: 16_000) == Array(full[12_577..<28_577]))
            #expect(try await read(playback, track: track, at: 29_901, count: 16_000) == Array(full[29_901...]))
            // A clip runs over frame edges and gaps, longer than one read, and stops at the meeting's end.
            for range in [3_000..<30_000, 30_000..<90_000, 0..<1] {
                let clip = try await playback.samples(track: track, in: range)
                defer { clip.zero() }
                #expect(
                    clip.withSamples(in: 0..<clip.count) { Array($0) }
                        == Array(full[range.clamped(to: 0..<full.count)]))
            }
            await #expect(throws: StoreError.invalidAudio) {
                _ = try await playback.samples(track: track, in: 40_000..<50_000)
            }
            var envelope = WaveformEnvelope()
            full.withUnsafeBufferPointer { envelope.append($0) }
            envelope.finish()
            #expect(try await playback.envelope(for: track) == envelope)
        }

        await store.close()
    }

    @Test func unavailableTrackIsSilentAndAReadAfterRedactionFails() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let meeting = try await startMeeting(store)
        try await append(sineSamples(20_000), at: 0, track: .me, meeting: meeting, store: store)
        try await store.setMeetingState(id: meeting, .done)
        try await store.replaceSegments(
            meetingID: meeting, track: .me,
            with: [.init(startMs: 100, endMs: 200, text: "Remove this")], engine: "test", ms: 1)
        let record = try #require(try await store.meeting(id: meeting))
        let playback = try await MeetingPlaybackAudio(record: record, store: store)
        #expect(!playback.hasTrack(.others))
        #expect(try await read(playback, track: .others, at: 19_990, count: 20) == Array(repeating: 0, count: 10))
        #expect(try await playback.envelope(for: .others).peaks.isEmpty)

        let segment = try #require(try await store.meetingSegments(id: meeting).first)
        try await store.redactMeetingSegment(meetingID: meeting, segmentID: segment.id)
        await #expect(throws: StoreError.conflict) {
            _ = try await playback.read(track: .me, at: 0)
        }
        await #expect(throws: StoreError.conflict) {
            _ = try await playback.samples(track: .me, in: 0..<18_000)
        }
        await store.close()
    }
}
