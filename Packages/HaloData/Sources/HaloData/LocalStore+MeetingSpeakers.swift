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
    /// (D7). `personID` is that kept record's public id, which opens its page.
    static func meetingSpeakerRecords(_ db: Database, id: String) throws -> [MeetingSpeakerRecord] {
        try storedMeetingSpeakers(db, id: id).map { record in
            guard let entity = record.personID else { return record }
            let kept = try keptPerson(db, entity: entity)
            return MeetingSpeakerRecord(
                id: record.id, track: record.track, ordinal: record.ordinal, name: record.name,
                personID: kept?.id, personName: kept?.displayName, isOwner: record.isOwner,
                namedBy: record.namedBy, mergedInto: record.mergedInto)
        }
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
    /// public id `ownerGraphDirectory` gives; a record that is hidden, in Trash or of another kind is refused
    /// (`invalidJournal`), and one merged into another links to the record that was kept. A typed name goes in the
    /// same change set, so one Undo puts it back. Returns the set, or nil when nothing changed.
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
                        shown.kind == .person,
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
    /// D15). A second owner in the same meeting is refused (`invalidJournal`), as is a speaker of another meeting.
    /// A name or a link the speaker had goes in the same set.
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
