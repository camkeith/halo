import Foundation
import HaloCore

/// A task the model found is `suggested`, and an action item only once the person adds it.
public enum ActionItemStatus: String, Sendable, Equatable, CaseIterable {
    case suggested
    case dismissed
    case open
    case waiting
    case done
}

/// The finished transcript one summary is written from, read in one snapshot. A summary commits only while
/// `transcriptKey` and the record's `redactionGeneration` still hold.
public struct MeetingSummaryInput: Equatable, Sendable {
    public let record: MeetingRecord
    public let segments: [MeetingSegment]
    /// Read with the segments, so every line has the name it has in the transcript.
    public let speakers: [MeetingSpeakerRecord]
    /// A hash of every segment's id, words, trust label and, once people were told apart, speaker.
    public let transcriptKey: String
}

/// One cited transcript block. `segmentIDs` is empty when a redo left no unique verified match: the citation is
/// unavailable, with no quote and no jump.
public struct TranscriptCitation: Equatable, Sendable {
    public let blockID: String
    public let track: MeetingTrack
    public let startMs: Int
    public let endMs: Int
    public let segmentIDs: [String]
    /// The cited words as the transcript holds them now.
    public let quote: String?
    /// The speaker of every cited segment, so the quote is labelled as the transcript labels it; nil when the segments
    /// have none or not the same one.
    public let speakerID: String?

    public var isAvailable: Bool { !segmentIDs.isEmpty }
}

public struct MeetingSummaryLine: Equatable, Sendable, Identifiable {
    public let id: String
    public let kind: MeetingSummaryLineKind
    public let heading: String?
    public let text: String
    public let owner: String?
    public let duePhrase: String?
    public let dueDay: String?
    public let status: ActionItemStatus?
    public let taint: TaintLabel
    /// The person edited this line or set its status.
    public let isTouched: Bool
    /// The words are the person's now, not the model's.
    public let isReworded: Bool
    public let citations: [TranscriptCitation]
}

public struct MeetingSummaryRecord: Equatable, Sendable, Identifiable {
    public let id: String
    public let meetingID: String
    public let createdAt: Date
    public let template: String
    public let modelID: String
    public let milliseconds: Int
    public let droppedLines: Int
    /// The transcript changed after this summary was written.
    public let isStale: Bool
    /// The person edited, removed or checked off something.
    public let isTouched: Bool
    public let lines: [MeetingSummaryLine]
}

/// One added action item of a current summary, with the meeting it came from.
public struct ActionItemRecord: Equatable, Sendable, Identifiable {
    public var id: String { line.id }
    public let meetingID: String
    public let meetingTitle: String?
    public let meetingDate: Date
    /// The renamed call audio label.
    public let othersLabel: String?
    public let inPerson: Bool
    /// The meeting's speakers, so a quote reads the name the transcript shows.
    public let speakers: [MeetingSpeakerRecord]
    public let line: MeetingSummaryLine
}

/// One edit to a summary line. `due` keeps the spoken phrase beside the day.
public enum MeetingSummaryEdit: Equatable, Sendable {
    case text(String)
    case owner(String?)
    case dueDay(String?)
    case status(ActionItemStatus)
    case remove
}
