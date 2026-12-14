import Foundation
import HaloCore
import HaloData
import Synchronization
import Testing

@testable import Halo

/// The post pass streams each track from the store (add-meeting-capture D11): what reaches the service is exactly the
/// track placed on the meeting timeline, recordings at their offsets with zeros between them, a later recording that
/// overlaps an earlier one starting where it ends, both tracks padded to the same length, in pieces of at most 1 s.
@MainActor @Suite(.serialized) struct MeetingPostPassTests {
    /// Keeps every sample a repass session receives, by track.
    private final class CapturingSpeech: MeetingSpeech {
        struct State {
            var tracks: [UUID: MeetingTrack] = [:]
            var audio: [MeetingTrack: [Float]] = [:]
            var reference: [MeetingTrack: [Float]] = [:]
            var largestPiece = 0
        }

        let state = Mutex(State())

        func beginSession(_ request: SpeechSessionRequest) async throws -> SpeechEngineID {
            state.withLock { $0.tracks[request.sessionID] = request.track }
            return .ultra
        }

        func appendAudio(sessionID: UUID, samples: [Float]) async {
            state.withLock { state in
                guard let track = state.tracks[sessionID] else { return }
                state.audio[track, default: []] += samples
                state.largestPiece = max(state.largestPiece, samples.count)
            }
        }

        func appendAudioForUpdate(sessionID: UUID, samples: [Float]) async throws -> LiveTranscriptUpdate {
            LiveTranscriptUpdate(confirmed: [], volatile: "", speech: [])
        }

        func appendMeetingReference(sessionID: UUID, samples: [Float]) async {
            state.withLock { state in
                guard let track = state.tracks[sessionID] else { return }
                state.reference[track, default: []] += samples
                state.largestPiece = max(state.largestPiece, samples.count)
            }
        }

        func setMeetingGate(sessionID: UUID, on: Bool) async {}

        func finishMeetingSession(sessionID: UUID, kind: SpeechSessionKind) async throws -> MeetingTranscript {
            MeetingTranscript(segments: [], engine: .ultra, audioMilliseconds: 0, decodeMilliseconds: 1)
        }

        func cancelSession(sessionID: UUID) async {}
    }

    private func journal(
        _ store: LocalStore, _ id: String, _ track: MeetingTrack, at offsetMs: Int, _ samples: [Float]
    ) async throws {
        try await store.beginMeetingJournal(
            id: id, track: track, startOffsetMs: offsetMs, createdAt: Date(), audioExpiresAt: nil)
        var offset = 0
        while offset < samples.count {
            let end = min(samples.count, offset + 4_000)
            try await store.appendMeetingAudio(id: id, track: track, samples: Array(samples[offset..<end]))
            offset = end
        }
        try await store.finishMeetingJournal(id: id, track: track)
    }

    private func tone(_ count: Int, period: Int) -> [Float] {
        (0..<count).map { Float(($0 % period) + 1) / Float(period + 1) - 0.5 }
    }

    /// The whole-track assembly the pass used before it streamed: the yardstick.
    private func wholeTracks(_ record: MeetingRecord, _ store: LocalStore) async throws -> [MeetingTrack: [Float]] {
        var tracks: [MeetingTrack: [Float]] = [:]
        for recording in record.recordings where recording.frameCount > 0 {
            let samples = try await store.readSamples(recordingID: recording.id)
            let start = recording.startOffsetMs * 16
            var track = tracks[recording.track] ?? []
            if track.count < start { track += repeatElement(0, count: start - track.count) }
            track += samples.dropFirst(track.count - start)
            tracks[recording.track] = track
        }
        let length = tracks.values.map(\.count).max() ?? 0
        for key in tracks.keys { tracks[key]! += repeatElement(0, count: length - tracks[key]!.count) }
        return tracks
    }

    @Test func theStreamedTracksMatchTheWholeTracks() async throws {
        let temporary = try await TemporaryStore()
        defer { temporary.remove() }
        let store = temporary.store
        let id = try await store.createMeeting(
            createdAt: Date(), title: nil, sourceApp: "Zoom", inPerson: false, language: "en",
            calendarSeriesKey: nil, occurrenceDate: nil)
        // Me: 35.5 s from 0.7 s (past one 30-frame block, off the 1 s grid), then a resumed recording that
        // overlaps its end by 0.5 s. Others: 3.2 s from 2.25 s, then a gap, then 1.5 s from 50 s.
        try await journal(store, id, .me, at: 700, tone(568_000, period: 997))
        try await journal(store, id, .others, at: 2_250, tone(51_200, period: 613))
        try await journal(store, id, .me, at: 35_700, tone(40_000, period: 401))
        try await journal(store, id, .others, at: 50_000, tone(24_000, period: 211))
        try await store.addSpan(
            meetingID: id, MeetingSpan(track: nil, startMs: 0, endMs: 1_000, reason: .speakers))
        try await store.setMeetingState(id: id, .processing, endedAt: Date(), durationMs: 52_000, autoStopReason: nil)
        let record = try #require(try await store.meeting(id: id))
        let expected = try await wholeTracks(record, store)

        let speech = CapturingSpeech()
        let pass = MeetingPostPass(store: store, speech: speech)
        #expect(await pass.finished(id))
        let sent = speech.state.withLock { $0 }
        #expect(sent.audio[.me]?.count == expected[.me]?.count)
        #expect(sent.audio[.me] == expected[.me])
        #expect(sent.audio[.others] == expected[.others])
        // The Me track's speaker span takes the Others track as its echo reference, sample for sample.
        #expect(sent.reference[.me] == expected[.others])
        #expect(sent.reference[.others] == nil)
        #expect(sent.largestPiece == 16_000)
        #expect(try await store.meeting(id: id)?.state == .done)
    }
}
