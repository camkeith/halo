import Foundation
import GRDB
import HaloCore

/// Meeting fields in the change journal (add-meeting-capture D6): the title, the Others label and the in-person flag
/// with Undo, plus Trash and Restore. Field rows use `object_kind` `meeting`; `meeting_journal_ad` nulls their values
/// and tombstones their sets when the meeting row is deleted. Transcript text is not journaled.
enum MeetingJournal {
    /// The journaled fields and their columns. Field names equal the column names.
    static let undoableFields: Set<String> = ["title", "speaker_others", "in_person", "trashed_at"]

    /// Writes one owner change set for `field` and updates the column. Nil when the value is unchanged.
    static func set(
        _ db: Database, meetingID: String, field: String, value: String?, messageKey: String, createdAt: String
    ) throws -> String? {
        let current = try currentValue(db, meetingID: meetingID, field: field)
        guard current != value else { return nil }
        try write(db, meetingID: meetingID, field: field, value: value)
        return try insertSet(
            db, meetingID: meetingID, messageKey: messageKey, createdAt: createdAt,
            fields: [(field, current, value)])
    }

    /// Sets `trashed_at` through the journal. A meeting still journaling audio cannot be trashed.
    static func trash(_ db: Database, meetingID: String, createdAt: String) throws -> String {
        guard try currentValue(db, meetingID: meetingID, field: "trashed_at") == nil,
            let set = try set(
                db, meetingID: meetingID, field: "trashed_at", value: createdAt, messageKey: "meeting.trash",
                createdAt: createdAt)
        else { throw StoreError.invalidJournal }
        return set
    }

    /// Clears `trashed_at` through the journal and returns the change set id. A purged meeting is not recreated.
    static func restore(_ db: Database, meetingID: String, createdAt: String) throws -> String {
        let trashed = try currentValue(db, meetingID: meetingID, field: "trashed_at")
        guard trashed != nil,
            let set = try set(
                db, meetingID: meetingID, field: "trashed_at", value: nil, messageKey: "meeting.restore",
                createdAt: createdAt)
        else { throw StoreError.invalidJournal }
        return set
    }

    /// Deletes the meeting's recordings and the meeting through the registered meeting handlers, and journals the
    /// audio paths to unlink after the caller's commit and truncate. The delete fires `meeting_journal_ad`.
    static func purge(_ db: Database, meetingID: String, handlers: [any DerivedDataHandler]) throws {
        try MemorySources.willRemove(db, .meetings([meetingID]))
        try GraphLifecycle.removeMeeting(db, id: meetingID)
        try db.execute(sql: "INSERT OR IGNORE INTO meeting_purge_pending VALUES ('')")
        let tracks = try Row.fetchAll(
            db, sql: "SELECT id, relative_path FROM recording WHERE subject_kind = 'meeting' AND subject_id = ?",
            arguments: [meetingID])
        for track in tracks {
            let id: String = track["id"]
            let path: String = track["relative_path"]
            try enqueueAudioPurge(db, id: id, path: path)
        }
        try db.execute(
            sql: "DELETE FROM recording WHERE subject_kind = 'meeting' AND subject_id = ?", arguments: [meetingID])
        for handler in handlers where handler.kind == MeetingDerivedData.kindName {
            try handler.apply(event: .purge, noteID: meetingID, db: db)
        }
        try db.execute(sql: "DELETE FROM meeting WHERE id = ?", arguments: [meetingID])
    }

    static func enqueueAudioPurge(_ db: Database, id: String, path: String) throws {
        let finished = "Audio/\(id).haloaudio"
        let staging = "Staging/\(id).haloaudio"
        guard UUID(uuidString: id) != nil, path == finished || path == staging else {
            throw StoreError.invalidPath
        }
        // Finishing may have moved the file before the recording row could commit the new location.
        try db.execute(sql: "INSERT INTO meeting_purge_pending VALUES (?), (?)", arguments: [finished, staging])
    }

    static func isMeetingSet(_ db: Database, changeSetID: String) throws -> Bool {
        let kind = try String.fetchOne(
            db, sql: "SELECT object_kind FROM change_field WHERE change_set_id = ? LIMIT 1", arguments: [changeSetID])
        return kind == "meeting"
    }

    /// Reverts one available meeting set. A field whose value moved on since the set is kept.
    static func undo(_ db: Database, changeSetID: String, createdAt: String) throws -> UndoResult {
        let rows = try Row.fetchAll(
            db,
            sql: """
                SELECT object_id, field_name, before_value, after_value FROM change_field
                WHERE change_set_id = ? ORDER BY id
                """,
            arguments: [changeSetID])
        guard let meetingID: String = rows.first?["object_id"] else { throw StoreError.invalidJournal }
        var applied: [(name: String, before: String?, after: String?)] = []
        var kept: [String] = []
        for row in rows {
            let field: String = row["field_name"]
            let objectID: String = row["object_id"]
            guard objectID == meetingID, undoableFields.contains(field) else { throw StoreError.invalidJournal }
            let before: String? = row["before_value"]
            let after: String? = row["after_value"]
            let current = try currentValue(db, meetingID: meetingID, field: field)
            if current == after {
                try write(db, meetingID: meetingID, field: field, value: before)
                applied.append((field, current, before))
            } else {
                kept.append(field)
            }
        }
        // One field row always links the meeting, so a later purge tombstones this set too.
        if applied.isEmpty, let field: String = rows.first?["field_name"] {
            applied.append((field, nil, nil))
        }
        let recorded = try insertSet(
            db, meetingID: meetingID, messageKey: "meeting.undone", createdAt: createdAt, fields: applied)
        try db.execute(sql: "UPDATE change_set SET undo_state = 'undone' WHERE id = ?", arguments: [changeSetID])
        return UndoResult(changeSetID: changeSetID, state: .undone, keptFields: kept, recordedChangeSetID: recorded)
    }

    /// The taint of a new segment: Me on headphones out of the room is first-party, anything else mixed.
    static func taint(track: MeetingTrack, inPerson: Bool, onSpeakers: Bool) -> SegmentTaint {
        track == .me && !inPerson && !onSpeakers ? .firstParty : .mixed
    }

    private static func currentValue(_ db: Database, meetingID: String, field: String) throws -> String? {
        let column = try column(field)
        guard
            let row = try Row.fetchOne(
                db, sql: "SELECT CAST(\(column) AS TEXT) AS value FROM meeting WHERE id = ?", arguments: [meetingID])
        else { throw StoreError.invalidJournal }
        return row["value"]
    }

    private static func write(_ db: Database, meetingID: String, field: String, value: String?) throws {
        let column = try column(field)
        if field == "trashed_at", let value {
            try db.execute(
                sql: "UPDATE meeting SET trashed_at = ? WHERE id = ? AND state NOT IN ('recording', 'paused')",
                arguments: [value, meetingID])
            guard db.changesCount == 1 else { throw StoreError.invalidJournal }
            return
        }
        if field == "in_person" {
            guard let value, let flag = Int(value), flag == 0 || flag == 1 else { throw StoreError.invalidJournal }
            try db.execute(sql: "UPDATE meeting SET in_person = ? WHERE id = ?", arguments: [flag, meetingID])
            // In the room every Me segment can hold other voices. Turning the flag off keeps the stored taint;
            // the final pass labels it again from the route spans.
            if flag == 1 {
                try db.execute(
                    sql: "UPDATE transcript_segment SET taint = 'mixed' WHERE meeting_id = ? AND track = 'me'",
                    arguments: [meetingID])
            }
            return
        }
        try db.execute(sql: "UPDATE meeting SET \(column) = ? WHERE id = ?", arguments: [value, meetingID])
    }

    private static func column(_ field: String) throws -> String {
        guard undoableFields.contains(field) else { throw StoreError.invalidJournal }
        return field
    }

    private static func insertSet(
        _ db: Database, meetingID: String, messageKey: String, createdAt: String,
        fields: [(name: String, before: String?, after: String?)]
    ) throws -> String {
        let setID = UUID().uuidString.lowercased()
        let seq = try Int.fetchOne(db, sql: "SELECT COALESCE(MAX(seq), 0) + 1 FROM change_set") ?? 1
        try db.execute(
            sql: """
                INSERT INTO change_set (
                  id, seq, created_at, author, turn_id, message_key, message_refs, undo_state, pin_until
                ) VALUES (?, ?, ?, 'owner', NULL, ?, ?, 'available', NULL)
                """,
            arguments: [setID, seq, createdAt, messageKey, "[{\"kind\":\"meeting\",\"id\":\"\(meetingID)\"}]"])
        for field in fields {
            try db.execute(
                sql: """
                    INSERT INTO change_field (
                      id, change_set_id, object_kind, object_id, field_name,
                      before_version_id, after_version_id, before_value, after_value
                    ) VALUES (?, ?, 'meeting', ?, ?, NULL, NULL, ?, ?)
                    """,
                arguments: [UUID().uuidString.lowercased(), setID, meetingID, field.name, field.before, field.after])
        }
        return setID
    }
}

/// Drops a meeting's transcript segments (and with them their `transcript_fts` rows) and spans before the meeting
/// row is deleted. Registered when the store opens. Asked about a note, it finds nothing to delete.
struct MeetingDerivedData: DerivedDataHandler {
    static let kindName = "meeting"
    let kind = MeetingDerivedData.kindName

    func apply(event: DerivedDataEvent, noteID objectID: String, db: Database) throws {
        guard event == .purge else { return }
        try db.execute(sql: "DELETE FROM transcript_segment WHERE meeting_id = ?", arguments: [objectID])
        try db.execute(sql: "DELETE FROM meeting_span WHERE meeting_id = ?", arguments: [objectID])
    }
}
