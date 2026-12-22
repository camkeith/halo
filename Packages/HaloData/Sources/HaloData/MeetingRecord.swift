import Foundation
import HaloCore

/// A meeting row's state (add-meeting-capture D6). `recording` and `paused` journal audio; `processing` waits for
/// the final pass; `interrupted` was recovered after a crash and also waits for it; `failed` is a final pass that
/// stopped part way.
public enum MeetingState: String, Sendable, Equatable, CaseIterable {
    case recording
    case paused
    case processing
    case done
    case interrupted
    case failed
}

/// What made a `meeting` row (add-always-on D2): a meeting the owner recorded, or one stretch of speech Always-on
/// heard. A conversation uses the meetings' journal, recovery, final pass, playback, search, Redact, Trash and audio
/// retention, and is kept out of the graph, search by meaning, summaries, action items and the calendar (D8).
public enum MeetingOrigin: String, Sendable, Equatable, CaseIterable {
    case meeting
    case heard
}

/// Whether the Others track heard anything: `no` after the silent-tap rule fired, `unknown` before the probe.
public enum OthersCaptured: String, Sendable, Equatable, CaseIterable {
    case yes
    case no
    case unknown
}

/// Why a meeting span exists: a gap in a track (the first five), a stretch on speakers, or a live bleed gate.
/// Raw values match HaloPlatform's `MeetingGapReason` for the gap reasons.
public enum MeetingSpanReason: String, Sendable, Equatable, CaseIterable {
    case rebuild
    case stall
    case paused
    case dictation
    case othersUnavailable
    case speakers
    case bleedGate
}

/// One stored span on the meeting timeline. A nil track covers both tracks.
public struct MeetingSpan: Equatable, Sendable {
    public var track: MeetingTrack?
    public var startMs: Int
    public var endMs: Int
    public var reason: MeetingSpanReason

    public init(track: MeetingTrack?, startMs: Int, endMs: Int, reason: MeetingSpanReason) {
        self.track = track
        self.startMs = startMs
        self.endMs = endMs
        self.reason = reason
    }
}

/// A segment a pass hands to the store. The store sets its taint from the track, the in-person flag and the route.
public struct MeetingSegmentDraft: Equatable, Sendable {
    public var startMs: Int
    public var endMs: Int
    public var text: String
    /// A VAD-gated bleed segment (D10).
    public var gated: Bool
    /// For live captions, whether this segment overlaps a speaker route span.
    public var capturedOnSpeakers: Bool?
    /// The speaker the final pass told apart, an index into its speakers (add-meeting-speakers D4); nil when the
    /// pass did not separate or could not place the line.
    public var speaker: Int?

    public init(
        startMs: Int, endMs: Int, text: String, gated: Bool = false, capturedOnSpeakers: Bool? = nil,
        speaker: Int? = nil
    ) {
        self.startMs = startMs
        self.endMs = endMs
        self.text = text
        self.gated = gated
        self.capturedOnSpeakers = capturedOnSpeakers
        self.speaker = speaker
    }
}

/// One stored transcript segment, times on the meeting timeline.
public struct MeetingSegment: Equatable, Sendable {
    public let id: String
    public let track: MeetingTrack
    public let pass: TranscriptPass
    public let startMs: Int
    public let endMs: Int
    public let text: String
    public let taint: SegmentTaint
    public let gated: Bool
    /// The `meeting_speaker` row the line belongs to, nil when it has none (add-meeting-speakers).
    public internal(set) var speakerID: String? = nil
    /// True when the owner moved the line to its speaker; a Redo applies the move again (D8).
    public internal(set) var speakerMoved = false
}

/// Who named a meeting speaker: the owner, or a voice match (planned, slice 3).
public enum MeetingSpeakerNamer: String, Sendable, Equatable, CaseIterable {
    case owner
    case voice
}

/// One speaker a meeting's final pass told apart on one track (add-meeting-speakers D4). It holds a typed name or a
/// person, never both, and no voice data.
public struct MeetingSpeakerRecord: Equatable, Sendable {
    public let id: String
    public let track: MeetingTrack
    /// 1 for the first to speak; a later Redo numbers new speakers after the highest.
    public let ordinal: Int
    /// A typed name, never logged.
    public let name: String?
    public let personID: String?
    /// The linked person's name, never logged.
    public let personName: String?
    public let isOwner: Bool
    public let namedBy: MeetingSpeakerNamer?
    /// The speaker this one was joined into.
    public let mergedInto: String?

    public init(
        id: String, track: MeetingTrack, ordinal: Int, name: String? = nil, personID: String? = nil,
        personName: String? = nil, isOwner: Bool = false, namedBy: MeetingSpeakerNamer? = nil,
        mergedInto: String? = nil
    ) {
        self.id = id
        self.track = track
        self.ordinal = ordinal
        self.name = name
        self.personID = personID
        self.personName = personName
        self.isOwner = isOwner
        self.namedBy = namedBy
        self.mergedInto = mergedInto
    }
}

/// One journaled recording of a meeting track. A resumed meeting appends a recording per track.
public struct MeetingRecordingInfo: Equatable, Sendable {
    public let id: String
    public let track: MeetingTrack
    public let startOffsetMs: Int
    public let frameCount: Int
    public let audioExpiresAt: Date?
}

/// A meeting with every column, its recordings and its spans.
public struct MeetingRecord: Equatable, Sendable {
    public let id: String
    public let createdAt: Date
    public let title: String?
    public let startedAt: Date?
    public let endedAt: Date?
    public let state: MeetingState
    /// A meeting, or a conversation Always-on heard (add-always-on D2).
    public let origin: MeetingOrigin
    /// When a conversation's words are erased; nil keeps them. Always nil for a meeting.
    public let heardExpiresAt: Date?
    /// A display name, never logged.
    public let sourceApp: String?
    public let inPerson: Bool
    public let calendarSeriesKey: String?
    public let occurrenceDate: Date?
    public let othersCaptured: OthersCaptured
    public let autoStopReason: String?
    public let trashedAt: Date?
    public let language: String?
    public let durationMs: Int?
    public let finalEngine: String?
    public let finalMs: Int?
    /// Where a failed final pass stopped, on the meeting timeline.
    public let finalStoppedMs: Int?
    /// The Others label; nil shows "Others".
    public let speakerOthers: String?
    /// The generation of the audio and transcript used to start an asynchronous pass.
    public let redactionGeneration: Int
    /// The final pass tells this meeting's speakers apart (add-meeting-speakers D11).
    public let comparesVoices: Bool
    public let recordings: [MeetingRecordingInfo]
    public let spans: [MeetingSpan]

    /// True when a finished recording holds at least one frame.
    public var hasAudio: Bool { recordings.contains { $0.frameCount > 0 } }
}

/// Meeting metadata and captions from one database snapshot. Audio still requires a checked frame read.
public struct MeetingPlaybackSnapshot: Equatable, Sendable {
    public let record: MeetingRecord
    public let segments: [MeetingSegment]
    /// The speakers the final pass told apart, by track and ordinal.
    public let speakers: [MeetingSpeakerRecord]

    public init(record: MeetingRecord, segments: [MeetingSegment], speakers: [MeetingSpeakerRecord] = []) {
        self.record = record
        self.segments = segments
        self.speakers = speakers
    }
}
