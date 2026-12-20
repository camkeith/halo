import Foundation

/// The label a meeting's transcript shows for each line (add-meeting-speakers task 1.10). Pure: the speakers the
/// final pass told apart in, the call label and the in-person flag; out, the label and the speaker the line belongs to
/// after joins. A turn in the page breaks where that speaker changes.
public enum MeetingSpeakerNames {
    /// One stored speaker, as the page needs it.
    public struct Speaker: Equatable, Sendable {
        public var id: String
        public var track: MeetingTrack
        /// 1 for the first to speak.
        public var ordinal: Int
        public var name: String?
        /// The linked person's name (slice 2).
        public var personName: String?
        /// The owner, in a meeting in person (slice 2).
        public var isOwner: Bool
        /// The speaker this one was joined into (slice 2).
        public var mergedInto: String?

        public init(
            id: String, track: MeetingTrack, ordinal: Int, name: String? = nil, personName: String? = nil,
            isOwner: Bool = false, mergedInto: String? = nil
        ) {
            self.id = id
            self.track = track
            self.ordinal = ordinal
            self.name = name
            self.personName = personName
            self.isOwner = isOwner
            self.mergedInto = mergedInto
        }
    }

    public struct Label: Equatable, Sendable {
        public var text: String
        /// The speaker the line shows after joins; nil where the track's own label shows.
        public var speakerID: String?

        public init(text: String, speakerID: String?) {
            self.text = text
            self.speakerID = speakerID
        }
    }

    public static let me = "Me"
    public static let others = "Others"
    public static let inTheRoom = "In the room"

    /// "Speaker 2".
    public static func numbered(_ ordinal: Int) -> String { "Speaker \(ordinal)" }

    /// The label of a line of `track` that belongs to `speakerID`. Me lines read "Me" whenever the meeting is not in
    /// person, also if it was when it was separated. A line without a speaker, or a track with one speaker and no
    /// name, keeps the track's label: the call label (`callLabel`, "Others" when nil or blank) or "In the room".
    public static func label(
        speakerID: String?, track: MeetingTrack, speakers: [Speaker], callLabel: String?, inPerson: Bool
    ) -> Label {
        if track == .me, !inPerson { return Label(text: me, speakerID: nil) }
        let call = callLabel.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
        let trackLabel = Label(text: track == .me ? inTheRoom : call ?? others, speakerID: nil)
        let byID = index(speakers)
        guard let speakerID, let speaker = shown(byID[speakerID], in: byID), speaker.track == track else {
            return trackLabel
        }
        let named = name(of: speaker)
        if named == nil, listed(speakers, track: track).count <= 1 { return trackLabel }
        return Label(text: named ?? numbered(speaker.ordinal), speakerID: speaker.id)
    }

    /// The name the owner gave: the person's, then the typed one, then "Me" for the owner. Nil for none.
    public static func name(of speaker: Speaker) -> String? {
        func filled(_ text: String?) -> String? {
            text.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
        }
        return filled(speaker.personName) ?? filled(speaker.name) ?? (speaker.isOwner ? me : nil)
    }

    /// The speaker a line of `speakerID` shows after joins; nil for an id the meeting does not have.
    public static func resolve(_ speakerID: String, in speakers: [Speaker]) -> Speaker? {
        let byID = index(speakers)
        return shown(byID[speakerID], in: byID)
    }

    /// The speakers of `track` that lines show, the ones joined into another left out, in the order given.
    public static func listed(_ speakers: [Speaker], track: MeetingTrack) -> [Speaker] {
        let byID = index(speakers)
        return speakers.filter { $0.track == track && shown($0, in: byID)?.id == $0.id }
    }

    private static func index(_ speakers: [Speaker]) -> [String: Speaker] {
        Dictionary(speakers.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    /// Follows joins to the speaker a line shows. A join that leaves the track or the meeting stops where it is; a
    /// join that loops is ignored, so every speaker in the loop shows itself.
    private static func shown(_ speaker: Speaker?, in byID: [String: Speaker]) -> Speaker? {
        guard let speaker else { return nil }
        var current = speaker
        var seen: Set<String> = [current.id]
        while let target = current.mergedInto, let next = byID[target], next.track == current.track {
            guard seen.insert(next.id).inserted else { return speaker }
            current = next
        }
        return current
    }
}
