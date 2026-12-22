import Foundation
import GRDB
import HaloCore

/// Summary edits in the change journal (add-meeting-notes): the fields of one line, and which version of a meeting's
/// summary is current. The `v39` triggers null the values and tombstone the sets when a line or a version is deleted.
enum MeetingSummaryJournal {
    static let lineKind = "summaryLine"
    static let versionKind = "meetingSummary"
    private static let suggested = ActionItemStatus.suggested.rawValue
    private static let lineFields: Set<String> = ["text", "owner", "due_phrase", "due_day", "status", "removed"]

    static func edit(
        _ db: Database, line id: String, changes: [(field: String, value: String?)], words: TaintLabel, key: String,
        createdAt: String
    ) throws -> String? {
        let meeting = try owner(db, line: id)
        let isSuggestion = try lineValue(db, id: id, field: "status") == suggested
        var written: [(field: String, before: String?, after: String?)] = []
        for (field, value) in changes {
            let current = try lineValue(db, id: id, field: field)
            guard current != value else { continue }
            try write(db, line: id, field: field, value: value)
            written.append((field, current, value))
        }
        guard !written.isEmpty else { return nil }
        // Changing a suggestion is taking it on, so one Undo takes back both.
        if isSuggestion, !written.contains(where: { $0.field == "status" }) {
            try write(db, line: id, field: "status", value: ActionItemStatus.open.rawValue)
            written.append(("status", suggested, ActionItemStatus.open.rawValue))
        }
        try db.execute(sql: "UPDATE meeting_summary_line SET touched=1 WHERE id=?", arguments: [id])
        if words != .firstParty {
            try db.execute(
                sql: """
                    UPDATE meeting_summary_line SET taint=?1
                    WHERE id=?2 AND (taint='first-party' OR (taint='mixed' AND ?1='third-party'))
                    """, arguments: [words.rawValue, id])
        }
        let isAdded = isSuggestion && written.last?.after != ActionItemStatus.dismissed.rawValue
        return try insert(
            db, meeting: meeting, key: isAdded ? "meeting.addAction" : key, createdAt: createdAt, kind: lineKind,
            object: id, fields: written)
    }

    /// Makes `version` current and returns the change set, or nil when the meeting had no summary to go back to.
    static func activate(_ db: Database, meeting: String, version: String, createdAt: String) throws -> String? {
        let previous = try currentVersion(db, meeting: meeting)
        try makeCurrent(db, meeting: meeting, version: version, previous: previous)
        guard let previous else { return nil }
        return try insert(
            db, meeting: meeting, key: "meeting.summarize", createdAt: createdAt, kind: versionKind, object: meeting,
            fields: [("version", previous, version)])
    }

    static func currentVersion(_ db: Database, meeting: String) throws -> String? {
        try String.fetchOne(
            db, sql: "SELECT id FROM meeting_summary WHERE meeting_id=? AND is_current=1", arguments: [meeting])
    }

    static func isSummarySet(_ db: Database, changeSetID: String) throws -> Bool {
        let kind = try String.fetchOne(
            db, sql: "SELECT object_kind FROM change_field WHERE change_set_id=? LIMIT 1", arguments: [changeSetID])
        return kind == lineKind || kind == versionKind
    }

    /// Reverts one available set. A value that moved on since the set is kept.
    static func undo(_ db: Database, changeSetID: String, createdAt: String) throws -> UndoResult {
        let rows = try Row.fetchAll(
            db,
            sql: """
                SELECT object_kind,object_id,field_name,before_value,after_value FROM change_field
                WHERE change_set_id=? ORDER BY id
                """, arguments: [changeSetID])
        guard let first = rows.first else { throw StoreError.invalidJournal }
        let kind: String = first["object_kind"]
        let object: String = first["object_id"]
        let meeting = kind == versionKind ? object : try owner(db, line: object)
        var applied: [(field: String, before: String?, after: String?)] = []
        var kept: [String] = []
        for row in rows {
            let field: String = row["field_name"]
            let before: String? = row["before_value"]
            let after: String? = row["after_value"]
            guard row["object_kind"] as String == kind, row["object_id"] as String == object else {
                throw StoreError.invalidJournal
            }
            if kind == versionKind {
                guard field == "version", let before else { throw StoreError.invalidJournal }
                guard try currentVersion(db, meeting: meeting) == after,
                    try Int.fetchOne(
                        db, sql: "SELECT 1 FROM meeting_summary WHERE id=? AND meeting_id=?",
                        arguments: [before, meeting]) != nil
                else {
                    kept.append(field)
                    continue
                }
                try makeCurrent(db, meeting: meeting, version: before, previous: after)
                applied.append((field, after, before))
            } else if try lineValue(db, id: object, field: field) == after {
                try write(db, line: object, field: field, value: before)
                applied.append((field, after, before))
            } else {
                kept.append(field)
            }
        }
        // One field row always links the object, so a later purge tombstones this set too.
        if applied.isEmpty { applied.append((first["field_name"], nil, nil)) }
        let recorded = try insert(
            db, meeting: meeting, key: "meeting.summaryUndone", createdAt: createdAt, kind: kind, object: object,
            fields: applied)
        try db.execute(sql: "UPDATE change_set SET undo_state='undone' WHERE id=?", arguments: [changeSetID])
        return UndoResult(changeSetID: changeSetID, state: .undone, keptFields: kept, recordedChangeSetID: recorded)
    }

    /// Action items the person added or dismissed belong to the meeting, not to a version: they move to the version that
    /// becomes current, and the suggestions written there give way to them. One that became a suggestion again goes
    /// along only to the version it was written in, or where a copy already gave way to it.
    private static func makeCurrent(_ db: Database, meeting: String, version: String, previous: String?) throws {
        if let previous {
            try db.execute(sql: "UPDATE meeting_summary SET is_current=0 WHERE id=?", arguments: [previous])
            try db.execute(
                sql: """
                    UPDATE meeting_summary_line AS l SET summary_id=?1 WHERE summary_id=?2 AND kind='action' AND (
                      status<>'suggested' OR written_in=?1 OR EXISTS (
                        SELECT 1 FROM meeting_summary_line WHERE summary_id=?1 AND replaced_by=l.id))
                    """, arguments: [version, previous])
            try hideCopies(db, version: version)
        }
        try db.execute(
            sql: "UPDATE meeting_summary SET is_current=1 WHERE id=? AND meeting_id=?", arguments: [version, meeting])
        guard db.changesCount == 1 else { throw StoreError.invalidJournal }
    }

    private struct Action {
        let id: String
        let texts: [String]
        let spans: [(track: String, start: Int, end: Int)]

        init(_ db: Database, _ row: Row) throws {
            id = row["id"]
            let (text, written): (String, String) = (row["text"], row["machine_text"])
            // After a Forget the line has only its own words (`MemoryEarlierText.remove`).
            texts = [text, written == MemoryEraser.forgotten ? text : written]
            spans = try Row.fetchAll(
                db,
                sql: """
                    SELECT b.track,b.start_ms,b.end_ms FROM meeting_summary_evidence e
                    JOIN transcript_block b ON b.id=e.block_id WHERE e.line_id=?
                    """, arguments: [id]
            ).map { ($0["track"], $0["start_ms"], $0["end_ms"]) }
        }

        func likeness(_ other: Action) -> Double? {
            let sameMoment = spans.contains { mine in
                other.spans.contains { $0.track == mine.track && $0.start <= mine.end && mine.start <= $0.end }
            }
            return texts.compactMap {
                MeetingTaskText.similarity($0, other.texts[1], sameMoment: sameMoment)
            }.max()
        }
    }

    /// Each action decided in another version hides at most one suggestion of itself here, the most alike first.
    /// A line stays hidden: what it gave way to always moves back with the current version.
    private static func hideCopies(_ db: Database, version: String) throws {
        let decided = try Row.fetchAll(
            db,
            sql: """
                SELECT id,text,machine_text FROM meeting_summary_line l
                WHERE summary_id=?1 AND kind='action' AND status<>'suggested' AND written_in<>?1 AND NOT EXISTS (
                  SELECT 1 FROM meeting_summary_line WHERE summary_id=?1 AND replaced_by=l.id)
                ORDER BY position,rowid
                """, arguments: [version]
        ).map { try Action(db, $0) }
        guard !decided.isEmpty else { return }
        let copies = try Row.fetchAll(
            db,
            sql: """
                SELECT id,text,machine_text FROM meeting_summary_line
                WHERE summary_id=? AND kind='action' AND status='suggested' AND replaced_by IS NULL ORDER BY position,rowid
                """, arguments: [version]
        ).map { try Action(db, $0) }
        var pairs = decided.flatMap { item in
            copies.compactMap { copy in item.likeness(copy).map { (item: item.id, copy: copy.id, likeness: $0) } }
        }
        while let best = pairs.max(by: { $0.likeness < $1.likeness }) {
            try db.execute(
                sql: "UPDATE meeting_summary_line SET replaced_by=? WHERE id=?", arguments: [best.item, best.copy])
            pairs.removeAll { $0.item == best.item || $0.copy == best.copy }
        }
    }

    private static func owner(_ db: Database, line: String) throws -> String {
        guard
            let meeting = try String.fetchOne(
                db,
                sql: """
                    SELECT s.meeting_id FROM meeting_summary_line l JOIN meeting_summary s ON s.id=l.summary_id
                    JOIN meeting m ON m.id=s.meeting_id WHERE l.id=? AND m.trashed_at IS NULL
                    """, arguments: [line])
        else { throw StoreError.invalidJournal }
        return meeting
    }

    private static func lineValue(_ db: Database, id: String, field: String) throws -> String? {
        guard lineFields.contains(field),
            let row = try Row.fetchOne(
                db, sql: "SELECT CAST(\(field) AS TEXT) AS value FROM meeting_summary_line WHERE id=?",
                arguments: [id])
        else { throw StoreError.invalidJournal }
        return row["value"]
    }

    private static func write(_ db: Database, line id: String, field: String, value: String?) throws {
        guard lineFields.contains(field) else { throw StoreError.invalidJournal }
        if field == "removed" {
            guard value == "0" || value == "1" else { throw StoreError.invalidJournal }
            try db.execute(
                sql: "UPDATE meeting_summary_line SET removed=? WHERE id=?", arguments: [value == "1" ? 1 : 0, id])
        } else {
            try db.execute(sql: "UPDATE meeting_summary_line SET \(field)=? WHERE id=?", arguments: [value, id])
        }
        guard db.changesCount == 1 else { throw StoreError.invalidJournal }
    }

    private static func insert(
        _ db: Database, meeting: String, key: String, createdAt: String, kind: String, object: String,
        fields: [(field: String, before: String?, after: String?)]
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
                arguments: [LocalStore.newID(), set, kind, object, field.field, field.before, field.after])
        }
        return set
    }
}
