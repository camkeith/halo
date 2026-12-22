import Foundation
import GRDB
import HaloCore

/// Where the owner's correction puts a line: an existing speaker, or a new one of that line's track
/// (add-meeting-speakers task 2.3). Without New Speaker two people heard as one could never be told apart by hand.
public enum MeetingSpeakerTarget: Equatable, Sendable {
    case speaker(String)
    case newSpeaker
}

/// The speaker corrections (add-meeting-speakers slice 2) and the reads that resolve a linked person. The pass itself,
/// Redo and redaction stay in `LocalStore+Meetings.swift`.
extension LocalStore {
    // MARK: Reads

    /// The meeting's speakers with each linked person resolved: a person merged into another in People shows the kept
    /// record's name, and one in Trash, forgotten or taken back shows none, so its lines fall back to "Speaker N"
    /// (D7); so does one renamed in People to a label the transcript keeps, such as "Me". `personID` is that kept record's public id, which opens its page. A speaker no line shows any more, such
    /// as the one an Undo of New Speaker leaves, is left out, so no sheet, menu or label counts it.
    static func meetingSpeakerRecords(_ db: Database, id: String) throws -> [MeetingSpeakerRecord] {
        let records = try storedMeetingSpeakers(db, id: id)
        guard !records.isEmpty else { return [] }
        let targets = Dictionary(records.map { ($0.id, $0.mergedInto) }, uniquingKeysWith: { first, _ in first })
        var heard: Set<String> = []
        let spoken = try String.fetchAll(
            db,
            sql: "SELECT DISTINCT speaker_id FROM transcript_segment WHERE meeting_id=? AND speaker_id IS NOT NULL",
            arguments: [id])
        for speaker in spoken {
            var current: String? = speaker
            while let next = current, heard.insert(next).inserted { current = targets[next] ?? nil }
        }
        return try records.filter { heard.contains($0.id) }.map { record in
            guard let entity = record.personID else { return record }
            let shown = try shownPerson(db, entity: entity)
            return MeetingSpeakerRecord(
                id: record.id, track: record.track, ordinal: record.ordinal, name: record.name,
                personID: shown?.id, personName: shown?.name, isOwner: record.isOwner,
                namedBy: record.namedBy, mergedInto: record.mergedInto)
        }
    }

    /// What the transcript calls whoever says each of `lines`, by line, once the meeting's people were told apart;
    /// empty before that.
    static func meetingLineLabels(
        _ db: Database, meetingID: String, lines: [String]
    ) throws -> [String: MeetingSpeakerNames.Label] {
        let speakers = try meetingSpeakerRecords(db, id: meetingID).map(\.shown)
        guard !speakers.isEmpty, !lines.isEmpty,
            let inPerson = try Bool.fetchOne(
                db, sql: "SELECT in_person FROM meeting WHERE id=?", arguments: [meetingID])
        else { return [:] }
        let wanted = String(decoding: try JSONEncoder().encode(lines), as: UTF8.self)
        let rows = try Row.fetchAll(
            db,
            sql: """
                SELECT s.id,s.track,s.speaker_id FROM json_each(?) j JOIN transcript_segment s ON s.id=j.value
                WHERE s.meeting_id=?
                """, arguments: [wanted, meetingID])
        return try Dictionary(
            rows.map { row in
                guard let track = MeetingTrack(rawValue: row["track"]) else { throw StoreError.invalidJournal }
                // The renamed call audio shows only while nobody was told apart.
                return (
                    row["id"],
                    MeetingSpeakerNames.label(
                        speakerID: row["speaker_id"], track: track, speakers: speakers, callLabel: nil,
                        inPerson: inPerson)
                )
            }, uniquingKeysWith: { first, _ in first })
    }

    /// The speaker a line of `id` shows after joins, as `MeetingSpeakerNames.resolve` does for the page (task 2.6).
    /// A chain that loops stops where it started, so a quote always reads one label.
    static func joinedSpeaker(_ db: Database, _ id: String) throws -> String {
        var current = id
        var seen: Set<String> = [id]
        while let next = try String.fetchOne(
            db, sql: "SELECT merged_into FROM meeting_speaker WHERE id=?", arguments: [current]),
            seen.insert(next).inserted
        {
            current = next
        }
        return current
    }

    /// The kept record of a linked person and its name as a speaker's, or nil when it has none to show.
    static func shownPerson(_ db: Database, entity: String) throws -> (id: String, name: String)? {
        guard let kept = try keptPerson(db, entity: entity),
            let name = MeetingSpeakerNames.storedName(kept.displayName)
        else { return nil }
        return (kept.id, name)
    }

    /// The record a linked person answers to now. A merge in People hides the record it folded in and names the one
    /// that was kept, so the speaker reads the kept name until the owner separates them again; the chain is followed
    /// to its end and a loop stops where it started.
    static func keptPerson(_ db: Database, entity: String) throws -> GraphOwnerIdentity? {
        guard var key = try String.fetchOne(db, sql: "SELECT node_key FROM entity WHERE id=?", arguments: [entity])
        else { return nil }
        var seen: Set<String> = [key]
        while true {
            if let shown = try GraphIdentityJournal.visibleOwner(db, nodeKey: key, asOf: nil) { return shown }
            guard
                let next = try String.fetchOne(
                    db,
                    sql: """
                        SELECT s.node_key FROM graph_identity_revision r JOIN change_set c ON c.id=r.change_id
                        JOIN entity e ON e.id=r.entity_id JOIN entity s ON s.id=r.other_id
                        WHERE r.operation='merge' AND e.node_key=? AND c.undo_state='available'
                        ORDER BY c.seq DESC LIMIT 1
                        """, arguments: [key]), seen.insert(next).inserted
            else { return nil }
            key = next
        }
    }

    // MARK: Corrections

    /// Links one speaker to a person from People, or clears the link when `person` is nil (D7). `person` is the
    /// public id `ownerGraphDirectory` gives; a record that is hidden, in Trash, of another kind or named like
    /// one of the transcript's own labels is refused (`invalidJournal`). A typed name and the Me mark go in the
    /// same change set, so one Undo puts them back. Returns the set, or nil when nothing changed.
    @discardableResult
    public func linkMeetingSpeaker(
        meetingID: String, speakerID: String, person: String?, at time: Date
    ) async throws -> String? {
        let stamp = StoreTime.string(from: time)
        return try await exclusive {
            try await self.write { db in
                var entity: String?
                if let person {
                    guard
                        let shown = try GraphIdentityJournal.visibleOwner(db, nodeKey: person, asOf: nil),
                        shown.kind == .person, MeetingSpeakerNames.storedName(shown.displayName) != nil,
                        let id = try String.fetchOne(
                            db, sql: "SELECT id FROM entity WHERE node_key=?", arguments: [shown.id])
                    else { throw StoreError.invalidJournal }
                    entity = id
                }
                return try MeetingSpeakerJournal.link(
                    db, meeting: meetingID, speaker: speakerID, person: entity, createdAt: stamp)
            }
        }
    }

    /// Marks one speaker of an in-person meeting as the owner, so its lines read "Me", or takes the mark off (D5,
    /// D15). A meeting has one owner, so a mark another speaker had moves here in the same set, and so does a name or
    /// a link this speaker had. A speaker of another meeting is refused, and so is a mark on a call
    /// (`invalidJournal`).
    @discardableResult
    public func setMeetingSpeakerIsMe(
        meetingID: String, speakerID: String, _ isMe: Bool, at time: Date
    ) async throws -> String? {
        let stamp = StoreTime.string(from: time)
        return try await exclusive {
            try await self.write { db in
                try MeetingSpeakerJournal.setIsMe(
                    db, meeting: meetingID, speaker: speakerID, isMe, createdAt: stamp)
            }
        }
    }

    /// Joins one speaker into another, or separates it again when `into` is nil ("Same Person As", D9). The lines keep
    /// their own speaker, so one Undo is enough. A target of another meeting or track is refused, and a target that is
    /// itself joined is followed to the end of its chain, so no loop can form.
    @discardableResult
    public func mergeMeetingSpeaker(
        meetingID: String, speakerID: String, into target: String?, at time: Date
    ) async throws -> String? {
        let stamp = StoreTime.string(from: time)
        return try await exclusive {
            try await self.write { db in
                try MeetingSpeakerJournal.merge(
                    db, meeting: meetingID, speaker: speakerID, into: target, createdAt: stamp)
            }
        }
    }

    /// Moves transcript lines to another speaker, or to a new one of their track (task 2.3). Every line must be a
    /// final line of `meetingID` on one track. The move is marked, so a Redo puts it back on the new lines it covers
    /// (D8). Returns the change set and the speaker the lines belong to now, or nil when they were already there.
    @discardableResult
    public func moveMeetingLines(
        meetingID: String, segmentIDs: [String], to target: MeetingSpeakerTarget, at time: Date
    ) async throws -> (changeSet: String, speakerID: String)? {
        let stamp = StoreTime.string(from: time)
        let wanted: String? = if case .speaker(let id) = target { id } else { nil }
        return try await exclusive {
            try await self.write { db in
                let moved = try MeetingSpeakerJournal.moveLines(
                    db, meeting: meetingID, segmentIDs: segmentIDs, to: wanted, createdAt: stamp)
                guard let moved else { return nil }
                return (moved.changeSet, moved.speaker)
            }
        }
    }
}

extension MeetingSpeakerRecord {
    /// The speaker as the labels read it.
    public var shown: MeetingSpeakerNames.Speaker {
        MeetingSpeakerNames.Speaker(
            id: id, track: track, ordinal: ordinal, name: name, personName: personName, personID: personID,
            isOwner: isOwner, mergedInto: mergedInto)
    }
}

extension MeetingSummaryInput {
    /// The lines a summary is written from, each with whoever says it as the transcript labels it (task 3.1).
    public var turns: [MeetingSummaryTurn] {
        let speakers = speakers.map(\.shown)
        return segments.map {
            MeetingSummaryTurn(
                id: $0.id, track: $0.track, startMs: $0.startMs, endMs: $0.endMs, text: $0.text,
                speakerID: $0.speakerID, speakers: speakers, callLabel: record.speakerOthers, inPerson: record.inPerson)
        }
    }
}

extension AskMeetingTranscript {
    /// The transcript as its page shows it, one line for each speaker's turn, so a passage says who said it (task
    /// 3.3). Nil without words.
    public var labelledText: String? {
        let speakers = speakers.map(\.shown)
        var turns: [(track: MeetingTrack, label: MeetingSpeakerNames.Label, text: String)] = []
        for segment in segments {
            let words = segment.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !words.isEmpty else { continue }
            let label = MeetingSpeakerNames.label(
                speakerID: segment.speakerID, track: segment.track, speakers: speakers, callLabel: speakerOthers,
                inPerson: inPerson)
            if let last = turns.last, last.track == segment.track, last.label == label {
                turns[turns.count - 1].text += " " + words
            } else {
                turns.append((segment.track, label, words))
            }
        }
        guard !turns.isEmpty else { return nil }
        return turns.map { "\(MeetingSpeakerNames.short($0.label.text)): \($0.text)" }.joined(separator: "\n")
    }
}
