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

    public init(startMs: Int, endMs: Int, text: String, gated: Bool = false, capturedOnSpeakers: Bool? = nil) {
        self.startMs = startMs
        self.endMs = endMs
        self.text = text
        self.gated = gated
        self.capturedOnSpeakers = capturedOnSpeakers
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
    public let recordings: [MeetingRecordingInfo]
    public let spans: [MeetingSpan]

    /// True when a finished recording holds at least one frame.
    public var hasAudio: Bool { recordings.contains { $0.frameCount > 0 } }
}

/// Meeting metadata and captions from one database snapshot. Audio still requires a checked frame read.
public struct MeetingPlaybackSnapshot: Equatable, Sendable {
    public let record: MeetingRecord
    public let segments: [MeetingSegment]

    public init(record: MeetingRecord, segments: [MeetingSegment]) {
        self.record = record
        self.segments = segments
    }
}
