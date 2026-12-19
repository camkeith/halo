import Foundation

/// Where a summary line stands in the summary. Raw values are stored.
public enum MeetingSummaryLineKind: String, Sendable, Equatable, CaseIterable {
    case overview
    case decision
    case action
    case topic
}

/// One transcript line a summary may cite. `id` is the stored segment's id.
public struct MeetingSummaryTurn: Equatable, Sendable {
    public let id: String
    public let track: MeetingTrack
    public let startMs: Int
    public let endMs: Int
    public let text: String

    public init(id: String, track: MeetingTrack, startMs: Int, endMs: Int, text: String) {
        self.id = id
        self.track = track
        self.startMs = startMs
        self.endMs = endMs
        self.text = text
    }
}

/// What a sentence cannot stand without: the one it points back to, and the next one when it goes on about the same
/// thing and may change it.
struct MeetingSummaryPart: Equatable, Sendable {
    var after: String?
    var before: String?
}

/// A checked line on its way into the store. `segmentIDs` are segments of the input the summary was written from.
public struct MeetingSummaryLineDraft: Equatable, Sendable {
    public var kind: MeetingSummaryLineKind
    public var heading: String?
    public var text: String
    public var owner: String?
    public var duePhrase: String?
    /// `yyyy-MM-dd` in the meeting's calendar; nil when the phrase names no single day.
    public var dueDay: String?
    public var segmentIDs: [String]
    /// Set for one sentence of an opening that had several.
    var part: MeetingSummaryPart?

    public init(
        kind: MeetingSummaryLineKind, heading: String? = nil, text: String, owner: String? = nil,
        duePhrase: String? = nil, dueDay: String? = nil, segmentIDs: [String]
    ) {
        self.kind = kind
        self.heading = heading
        self.text = text
        self.owner = owner
        self.duePhrase = duePhrase
        self.dueDay = dueDay
        self.segmentIDs = segmentIDs
    }
}

public struct MeetingSummaryDraft: Equatable, Sendable {
    public var template: String
    public var modelID: String
    public var milliseconds: Int
    /// Lines the model wrote that had no support in the transcript.
    public var droppedLines: Int
    public var lines: [MeetingSummaryLineDraft]

    public init(
        template: String, modelID: String, milliseconds: Int, droppedLines: Int, lines: [MeetingSummaryLineDraft]
    ) {
        self.template = template
        self.modelID = modelID
        self.milliseconds = milliseconds
        self.droppedLines = droppedLines
        self.lines = lines
    }
}
