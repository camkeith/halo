import Foundation
import GRDB
import HaloCore

/// Speaker edits in the change journal (add-meeting-speakers D10), shaped like `MeetingSummaryJournal`. Unlike it, one
/// set can hold several speakers of one meeting: the Speakers sheet saves every changed name at once. The `v46`
/// triggers null the values and tombstone the sets when a speaker is deleted or its person is forgotten.
enum MeetingSpeakerJournal {
    static let speakerKind = "meetingSpeaker"
    static let lineKind = "meetingLine"

    /// Writes each changed name and returns the change set, or nil when nothing changed. Every name goes through
    /// `MeetingSpeakerNames.storedName`, so an empty or invisible name, and one that reads exactly as "Me", "Others",
    /// "In the room" or "Speaker 2" in any width or case, clear it, whoever writes; a lookalike in another script is
    /// a name (D9). A speaker that no longer exists, because a Redo removed it after the sheet opened, is skipped and
    /// the other names are saved. Refuses a speaker of another meeting, a linked one, and one marked as the owner
    /// (`invalidJournal`).
    static func name(
        _ db: Database, meeting: String, names: [String: String?], createdAt: String
    ) throws -> String? {
        var written: [(object: String, before: String?, after: String?)] = []
        for (id, typed) in names.sorted(by: { $0.key < $1.key }) {
            guard try Bool.fetchOne(db, sql: "SELECT 1 FROM meeting_speaker WHERE id=?", arguments: [id]) == true
            else { continue }
            let value = typed.flatMap(MeetingSpeakerNames.storedName)
            let current = try storedName(db, speaker: id, meeting: meeting)
            guard current != value else { continue }
            try write(db, speaker: id, name: value)
            written.append((id, current, value))
        }
        guard !written.isEmpty else { return nil }
        return try insert(db, meeting: meeting, key: "meeting.nameSpeakers", createdAt: createdAt, fields: written)
    }

    static func isSpeakerSet(_ db: Database, changeSetID: String) throws -> Bool {
        let kind = try String.fetchOne(
            db, sql: "SELECT object_kind FROM change_field WHERE change_set_id=? LIMIT 1", arguments: [changeSetID])
        return kind == speakerKind
    }

    /// Reverts one available set. A name that moved on since the set is kept.
    static func undo(_ db: Database, changeSetID: String, createdAt: String) throws -> UndoResult {
        let rows = try Row.fetchAll(
            db,
            sql: """
                SELECT object_kind,object_id,field_name,before_value,after_value FROM change_field
                WHERE change_set_id=? ORDER BY id
                """, arguments: [changeSetID])
        guard let first = rows.first else { throw StoreError.invalidJournal }
        let meeting = try owner(db, speaker: first["object_id"])
        var applied: [(object: String, before: String?, after: String?)] = []
        var kept: [String] = []
        for row in rows {
            let object: String = row["object_id"]
            let before: String? = row["before_value"]
            let after: String? = row["after_value"]
            guard row["object_kind"] as String == speakerKind, row["field_name"] as String == "name",
                try owner(db, speaker: object) == meeting
            else { throw StoreError.invalidJournal }
            if try storedName(db, speaker: object, meeting: meeting) == after {
                try write(db, speaker: object, name: before)
                applied.append((object, after, before))
            } else {
                kept.append(object)
            }
        }
        // One field row always links a speaker, so a later delete tombstones this set too.
        if applied.isEmpty { applied.append((first["object_id"], nil, nil)) }
        let recorded = try insert(
            db, meeting: meeting, key: "meeting.speakersUndone", createdAt: createdAt, fields: applied)
        try db.execute(sql: "UPDATE change_set SET undo_state='undone' WHERE id=?", arguments: [changeSetID])
        return UndoResult(changeSetID: changeSetID, state: .undone, keptFields: kept, recordedChangeSetID: recorded)
    }

    private static func owner(_ db: Database, speaker: String) throws -> String {
        guard
            let meeting = try String.fetchOne(
                db,
                sql: """
                    SELECT s.meeting_id FROM meeting_speaker s JOIN meeting m ON m.id=s.meeting_id
                    WHERE s.id=? AND m.trashed_at IS NULL
                    """, arguments: [speaker])
        else { throw StoreError.invalidJournal }
        return meeting
    }

    private static func storedName(_ db: Database, speaker: String, meeting: String) throws -> String? {
        guard
            let row = try Row.fetchOne(
                db,
                sql: """
                    SELECT s.name,s.person_id,s.is_owner FROM meeting_speaker s JOIN meeting m ON m.id=s.meeting_id
                    WHERE s.id=? AND s.meeting_id=? AND m.trashed_at IS NULL
                    """, arguments: [speaker, meeting]),
            (row["person_id"] as String?) == nil, (row["is_owner"] as Bool) == false
        else { throw StoreError.invalidJournal }
        return row["name"]
    }

    private static func write(_ db: Database, speaker: String, name: String?) throws {
        try db.execute(
            sql: "UPDATE meeting_speaker SET name=?, named_by=? WHERE id=?",
            arguments: [name, name == nil ? nil : MeetingSpeakerNamer.owner.rawValue, speaker])
        guard db.changesCount == 1 else { throw StoreError.invalidJournal }
    }

    private static func insert(
        _ db: Database, meeting: String, key: String, createdAt: String,
        fields: [(object: String, before: String?, after: String?)]
    ) throws -> String {
        let set = LocalStore.newID()
        try db.execute(
            sql: """
                INSERT INTO change_set(id,seq,created_at,author,turn_id,message_key,message_refs,undo_state,pin_until)
                VALUES (?,(SELECT COALESCE(MAX(seq),0)+1 FROM change_set),?,'owner',NULL,?,?,'available',NULL)
                """, arguments: [set, createdAt, key, "[{\"kind\":\"meeting\",\"id\":\"\(meeting)\"}]"])
        for field in fields {
            try db.execute(
                sql: """
                    INSERT INTO change_field(id,change_set_id,object_kind,object_id,field_name,before_value,after_value)
                    VALUES (?,?,?,?,?,?,?)
                    """,
                arguments: [LocalStore.newID(), set, speakerKind, field.object, "name", field.before, field.after])
        }
        return set
    }
}
