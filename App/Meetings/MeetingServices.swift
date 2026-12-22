import Foundation
import HaloCore
import HaloData
import HaloPlatform
import Synchronization

/// The store calls meetings make (add-meeting-capture D6). `LocalStore` conforms; tests wrap a temporary one.
protocol MeetingStore: Sendable {
    var lastMeetingRecoveryBatch: MeetingRecoveryBatch? { get async }
    func meetingCalendarPermit() async throws -> MeetingCalendarPermit?
    func createMeeting(
        createdAt: Date, title: String?, sourceApp: String?, inPerson: Bool, language: String?,
        calendarSeriesKey: String?, occurrenceDate: Date?, calendarProof: MeetingCalendarProof?, comparesVoices: Bool
    ) async throws -> String
    func beginMeetingJournal(
        id: String, track: MeetingTrack, startOffsetMs: Int, createdAt: Date, audioExpiresAt: Date?) async throws
    func appendMeetingAudio(id: String, track: MeetingTrack, samples: [Float]) async throws
    func finishMeetingJournal(id: String, track: MeetingTrack) async throws
    func insertLiveSegments(
        meetingID: String, track: MeetingTrack, segments: [MeetingSegmentDraft], onSpeakers: Bool,
        redactionGeneration: Int) async throws
    func addSpan(meetingID: String, _ span: MeetingSpan) async throws
    func addMeetingMark(meetingID: String, atMs: Int, at time: Date) async throws -> MeetingMark?
    func removeMeetingMark(id: String) async throws
    func resumeMeeting(id: String, gapStartMs: Int, gapEndMs: Int) async throws -> Int
    func setMeetingState(
        id: String, _ state: MeetingState, endedAt: Date?, durationMs: Int?, autoStopReason: String?) async throws
    func setMeetingLanguage(id: String, language: String?) async throws
    func prepareFinalTranscript(id: String, language: String?, comparesVoices: Bool) async throws
    func setOthersCaptured(id: String, _ value: OthersCaptured) async throws
    func markFinalFailed(id: String, stoppedMs: Int, redactionGeneration: Int) async throws
    func commitFinalTranscript(
        id: String, tracks: [MeetingTrack: MeetingTranscript], redactionGeneration: Int) async throws
    func setInPerson(id: String, _ inPerson: Bool, at time: Date) async throws -> String?
    func linkMeetingCalendar(id: String, title: String, seriesKey: String?, occurrenceDate: Date) async throws
    func trashMeeting(id: String, at time: Date) async throws -> String
    func deleteMeetingNow(id: String) async throws
    func recoverMeeting(id: String) async throws -> Bool
    func meeting(id: String) async throws -> MeetingRecord?
    func meetingIDs(in states: [MeetingState]) async throws -> [String]
    func readFrames(recordingID: String, first: Int, count: Int) async throws -> [Float]
}

extension LocalStore: MeetingStore {}

/// The speech calls meetings make (add-meeting-capture D7). `SpeechServiceClient` conforms; tests pass a fake.
protocol MeetingSpeech: Sendable {
    func beginSession(_ request: SpeechSessionRequest) async throws -> SpeechEngineID
    func appendAudio(sessionID: UUID, samples: [Float]) async
    func appendAudioForUpdate(sessionID: UUID, samples: [Float]) async throws -> LiveTranscriptUpdate
    func appendMeetingReference(sessionID: UUID, samples: [Float]) async
    func setMeetingGate(sessionID: UUID, on: Bool) async
    func finishMeetingSession(sessionID: UUID, kind: SpeechSessionKind) async throws -> MeetingTranscript
    func cancelSession(sessionID: UUID) async
}

extension SpeechServiceClient: MeetingSpeech {}

/// The recorder's journal: each track's whole seconds into the store's encrypted meeting journal (D6). `offsetMs`
/// places a resumed meeting's new recordings after the earlier ones. Each track keeps its audio for its own window
/// (Keep my audio and Keep call audio), nil for Forever.
struct MeetingJournalSink: MeetingTrackSink {
    let store: any MeetingStore
    let meetingID: String
    let offsetMs: Int
    let createdAt: Date
    let audioExpiresAt: [MeetingTrack: Date]

    func begin(_ track: MeetingTrack, at index: Int) async throws {
        try await store.beginMeetingJournal(
            id: meetingID, track: track, startOffsetMs: offsetMs + index / 16, createdAt: createdAt,
            audioExpiresAt: audioExpiresAt[track])
    }

    func append(_ samples: [Float], to track: MeetingTrack) async throws {
        try await store.appendMeetingAudio(id: meetingID, track: track, samples: samples)
    }

    func finish(_ track: MeetingTrack) async throws {
        try await store.finishMeetingJournal(id: meetingID, track: track)
    }
}

/// Live captions for one recording (D7, D9): one `meetingLive` session per track, opened at the track's first
/// second, fed one `appendAudioForUpdate` per second. Segment times come back on the recorder's timeline. A
/// language change finishes both sessions at the next second and opens new ones; the finished sessions' last
/// segments come with that second's update. A track whose session cannot open (no engine) gets no captions; a
/// session lost mid-meeting (the service restarted) is reopened at the next second.
actor LiveCaptions: MeetingCaptioner {
    private struct Track {
        var session: UUID?
        /// Recorder timeline sample of the session's first sample.
        var base = 0
        var unavailable = false
        var reopen = false
    }

    private let speech: any MeetingSpeech
    private var language: DictationLanguage
    private var tracks: [MeetingTrack: Track] = [:]
    private var gate = false

    init(speech: any MeetingSpeech, language: DictationLanguage) {
        self.speech = speech
        self.language = language
    }

    func update(_ track: MeetingTrack, samples: [Float], at index: Int) async -> LiveTranscriptUpdate? {
        var carried: [LiveTranscriptSegment] = []
        if tracks[track]?.reopen == true {
            tracks[track]?.reopen = false
            carried = await finish(track)
        }
        if tracks[track] == nil || (tracks[track]?.session == nil && tracks[track]?.unavailable == false) {
            await open(track, at: index)
        }
        guard let session = tracks[track]?.session, let base = tracks[track]?.base else {
            return carried.isEmpty ? nil : LiveTranscriptUpdate(confirmed: carried, volatile: "", speech: [])
        }
        guard var update = try? await speech.appendAudioForUpdate(sessionID: session, samples: samples) else {
            // The session is gone (the service restarted, or it dropped the session): the next second opens a new
            // one at its own index, so captions and speech flags resume.
            if tracks[track]?.session == session { tracks[track]?.session = nil }
            await speech.cancelSession(sessionID: session)
            return carried.isEmpty ? nil : LiveTranscriptUpdate(confirmed: carried, volatile: "", speech: [])
        }
        update.confirmed = carried + update.confirmed.map { Self.shifted($0, by: base) }
        update.transcribed = base / 16 + update.transcribed.lowerBound..<base / 16 + update.transcribed.upperBound
        update.volatileStartMilliseconds = update.volatileStartMilliseconds.map { base / 16 + $0 }
        return update
    }

    /// Reopens both sessions in `language` at their next second (D9).
    func reopen(in language: DictationLanguage) {
        self.language = language
        for track in tracks.keys {
            tracks[track]?.reopen = true
            tracks[track]?.unavailable = false
        }
    }

    /// VAD gating of the Me session (D10).
    func setGate(_ on: Bool) async {
        gate = on
        guard let session = tracks[.me]?.session else { return }
        await speech.setMeetingGate(sessionID: session, on: on)
    }

    /// Finishes every open session and returns its last segments, on the recorder's timeline.
    func finishAll() async -> [MeetingTrack: [LiveTranscriptSegment]] {
        var tails: [MeetingTrack: [LiveTranscriptSegment]] = [:]
        for track in MeetingTrack.allCases where tracks[track]?.session != nil {
            tails[track] = await finish(track)
        }
        return tails
    }

    private func open(_ track: MeetingTrack, at index: Int) async {
        let id = UUID()
        let request = SpeechSessionRequest(sessionID: id, language: language, kind: .meetingLive, track: track)
        var state = Track()
        state.base = index
        tracks[track] = state
        do {
            _ = try await speech.beginSession(request)
            tracks[track]?.session = id
            if track == .me, gate { await speech.setMeetingGate(sessionID: id, on: true) }
        } catch {
            // The service releases a session that failed to open; the cancel also covers a dropped reply (D8).
            await speech.cancelSession(sessionID: id)
            tracks[track]?.unavailable = true
        }
    }

    private func finish(_ track: MeetingTrack) async -> [LiveTranscriptSegment] {
        guard let session = tracks[track]?.session, let base = tracks[track]?.base else { return [] }
        tracks[track]?.session = nil
        let last = try? await speech.finishMeetingSession(sessionID: session, kind: .meetingLive)
        return (last?.segments ?? []).map { Self.shifted($0, by: base) }
    }

    private static func shifted(_ segment: LiveTranscriptSegment, by index: Int) -> LiveTranscriptSegment {
        var segment = segment
        segment.startMilliseconds += index / 16
        segment.endMilliseconds += index / 16
        return segment
    }
}

/// Free bytes on the volume that holds `url`, for important usage (what Finder shows), or nil when unknown.
func freeSpace(at url: URL) -> Int64? {
    let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
    return values?.volumeAvailableCapacityForImportantUsage
}
