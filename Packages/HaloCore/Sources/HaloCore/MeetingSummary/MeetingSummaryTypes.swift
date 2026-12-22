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
    /// The separated speaker the line shows, after joins (add-meeting-speakers); nil where the track's own label shows.
    public let speakerID: String?
    /// The known name of whoever speaks: the speaker's, or the renamed call audio's. Nil for you, "Others" and
    /// "Speaker 2".
    public let speaker: String?
    /// What the transcript calls whoever speaks: "Me", "Jon", "Speaker 2", "Others" or "In the room".
    public let speakerLabel: String
    /// Your own words: the microphone's track, or in a room whose people were told apart the speaker marked as Me.
    public let isMe: Bool

    /// A line of a track whose people were not told apart. `speaker` is the renamed call audio.
    public init(
        id: String, track: MeetingTrack, startMs: Int, endMs: Int, text: String, speaker: String? = nil
    ) {
        let isMe = track == .me
        self.init(
            id: id, track: track, startMs: startMs, endMs: endMs, text: text, speakerID: nil,
            speaker: isMe ? nil : speaker,
            speakerLabel: isMe ? MeetingSpeakerNames.me : speaker ?? MeetingSpeakerNames.others, isMe: isMe)
    }

    /// A line as the transcript labels it. In a room whose people were not told apart every line counts as yours, as
    /// it did before Halo could tell them apart.
    public init(
        id: String, track: MeetingTrack, startMs: Int, endMs: Int, text: String, speakerID: String?,
        speakers: [MeetingSpeakerNames.Speaker], callLabel: String?, inPerson: Bool
    ) {
        let label = MeetingSpeakerNames.label(
            speakerID: speakerID, track: track, speakers: speakers, callLabel: callLabel, inPerson: inPerson)
        guard track == .others || inPerson, speakers.contains(where: { $0.track == track }) else {
            // "Others" is no name, and `storedName` knows it.
            self.init(
                id: id, track: track, startMs: startMs, endMs: endMs, text: text,
                speaker: MeetingSpeakerNames.storedName(label.text))
            return
        }
        let shown = label.speakerID.flatMap { MeetingSpeakerNames.resolve($0, in: speakers) }
        let isMe = shown?.isOwner == true
        self.init(
            id: id, track: track, startMs: startMs, endMs: endMs, text: text, speakerID: shown?.id,
            speaker: isMe ? nil : shown.flatMap(MeetingSpeakerNames.name(of:)), speakerLabel: label.text, isMe: isMe)
    }

    private init(
        id: String, track: MeetingTrack, startMs: Int, endMs: Int, text: String, speakerID: String?, speaker: String?,
        speakerLabel: String, isMe: Bool
    ) {
        self.id = id
        self.track = track
        self.startMs = startMs
        self.endMs = endMs
        self.text = text
        self.speakerID = speakerID
        self.speaker = speaker
        self.speakerLabel = speakerLabel
        self.isMe = isMe
    }

    /// Whoever speaks, for the checks: two speakers without a name are two people.
    var party: MeetingCommitments.Party { isMe ? .me : .others(id: speakerID, name: speaker) }

    /// The label in front of the line in a prompt.
    var promptLabel: String { MeetingSpeakerNames.short(speakerLabel) }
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
