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
        return try insert(
            db, meeting: meeting, key: "meeting.nameSpeakers", createdAt: createdAt,
            fields: written.map { Edit(object: $0.object, field: .name, before: $0.before, after: $0.after) })
    }

    /// `person` holds `entity.id`, which the `v46` trigger looks for when that person is forgotten.
    private enum Field: String {
        case name
        case person

        var column: String { self == .name ? "name" : "person_id" }
    }

    private struct Edit {
        let object: String
        let field: Field
        let before: String?
        let after: String?
    }

    /// Links the speaker to a person, or clears the link when `person` is nil. A typed name goes in the same set, so
    /// one Undo puts it back. Refuses a speaker of another meeting, a meeting in Trash and one marked as the owner.
    static func link(
        _ db: Database, meeting: String, speaker: String, person: String?, createdAt: String
    ) throws -> String? {
        guard
            let row = try Row.fetchOne(
                db,
                sql: """
                    SELECT s.name,s.person_id,s.is_owner FROM meeting_speaker s JOIN meeting m ON m.id=s.meeting_id
                    WHERE s.id=? AND s.meeting_id=? AND m.trashed_at IS NULL
                    """, arguments: [speaker, meeting]), (row["is_owner"] as Bool) == false
        else { throw StoreError.invalidJournal }
        let current: String? = row["person_id"]
        let typed: String? = row["name"]
        guard current != person || (person != nil && typed != nil) else { return nil }
        var edits: [Edit] = []
        if person != nil, typed != nil {
            edits.append(Edit(object: speaker, field: .name, before: typed, after: nil))
        }
        edits.append(Edit(object: speaker, field: .person, before: current, after: person))
        try write(db, edits)
        return try insert(db, meeting: meeting, key: "meeting.linkSpeaker", createdAt: createdAt, fields: edits)
    }

    /// Clears before it sets: a speaker has a name or a person, never both.
    private static func write(_ db: Database, _ edits: [Edit]) throws {
        for edit in edits.filter({ $0.after == nil }) + edits.filter({ $0.after != nil }) {
            try db.execute(
                sql: "UPDATE meeting_speaker SET \(edit.field.column)=? WHERE id=?",
                arguments: [edit.after, edit.object])
            guard db.changesCount == 1 else { throw StoreError.invalidJournal }
            try db.execute(
                sql: """
                    UPDATE meeting_speaker
                    SET named_by=CASE WHEN name IS NULL AND person_id IS NULL THEN NULL ELSE ? END WHERE id=?
                    """, arguments: [MeetingSpeakerNamer.owner.rawValue, edit.object])
        }
    }

    static func isSpeakerSet(_ db: Database, changeSetID: String) throws -> Bool {
        let kind = try String.fetchOne(
            db, sql: "SELECT object_kind FROM change_field WHERE change_set_id=? LIMIT 1", arguments: [changeSetID])
        return kind == speakerKind
    }

    /// Reverts one available set. A speaker that moved on since the set is kept as it is, name and person together.
    static func undo(_ db: Database, changeSetID: String, createdAt: String) throws -> UndoResult {
        let rows = try Row.fetchAll(
            db,
            sql: """
                SELECT object_kind,object_id,field_name,before_value,after_value FROM change_field
                WHERE change_set_id=? ORDER BY id
                """, arguments: [changeSetID])
        guard let first = rows.first else { throw StoreError.invalidJournal }
        let meeting = try owner(db, speaker: first["object_id"])
        var applied: [Edit] = []
        var kept: [String] = []
        for row in rows {
            let object: String = row["object_id"]
            guard row["object_kind"] as String == speakerKind, let field = Field(rawValue: row["field_name"]),
                try owner(db, speaker: object) == meeting,
                let now = try Row.fetchOne(
                    db, sql: "SELECT name,person_id,is_owner FROM meeting_speaker WHERE id=?", arguments: [object])
            else { throw StoreError.invalidJournal }
            // The other of the two fields is empty unless this set wrote it.
            let after: String? = row["after_value"]
            let other: String? = now[field == .name ? "person_id" : "name"]
            let ownsOther = rows.contains {
                $0["object_id"] as String == object && $0["field_name"] as String != field.rawValue
                    && $0["after_value"] as String? == other
            }
            if now[field.column] as String? == after, other == nil || ownsOther, (now["is_owner"] as Bool) == false {
                applied.append(Edit(object: object, field: field, before: after, after: row["before_value"]))
            } else if !kept.contains(object) {
                kept.append(object)
            }
        }
        applied.removeAll { kept.contains($0.object) }
        try write(db, applied)
        // One field row always links a speaker, so a later delete tombstones this set too.
        if applied.isEmpty { applied.append(Edit(object: first["object_id"], field: .name, before: nil, after: nil)) }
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
        fields: [Edit]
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
                arguments: [
                    LocalStore.newID(), set, speakerKind, field.object, field.field.rawValue, field.before, field.after,
                ])
        }
        return set
    }
}
