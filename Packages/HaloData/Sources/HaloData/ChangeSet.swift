import Foundation
import GRDB

/// Who wrote a journaled note edit. Owner change sets are not pinned.
public enum ChangeAuthor: String, Sendable {
    case owner
    case agent
}

/// Change sets, field rows, and the sentences rendered from a template key plus the live title.
enum ChangeJournal {
    private static let pinMonths = 12

    /// Inserts the note, an empty undo base, the body version, and one `created-note` change set.
    static func createNote(_ db: Database, title: String?, body: String, createdAt: String) throws -> String {
        let noteID = UUID().uuidString.lowercased()
        try db.execute(
            sql: "INSERT INTO note (id, created_at, title, body) VALUES (?, ?, ?, ?)",
            arguments: [noteID, createdAt, title, body]
        )
        let beforeID: String
        let afterID: String
        if body.isEmpty {
            beforeID = UUID().uuidString.lowercased()
            afterID = beforeID
            _ = try SectionManifest.insertVersion(
                db, noteID: noteID, body: body, createdAt: createdAt, versionID: beforeID)
        } else {
            // The body version id sorts after the empty base, so the later of (created_at, id) is the inserted text.
            let pair = pairedVersionIDs()
            beforeID = pair.before
            afterID = pair.after
            _ = try SectionManifest.insertVersion(
                db, noteID: noteID, body: "", createdAt: createdAt, versionID: beforeID)
            _ = try SectionManifest.insertVersion(
                db, noteID: noteID, body: body, createdAt: createdAt, versionID: afterID)
        }
        var fields = [Field(name: "body", beforeVersionID: beforeID, afterVersionID: afterID)]
        if title != nil {
            fields.append(Field(name: "title", beforeValue: nil, afterValue: title))
        }
        _ = try insertSet(
            db,
            noteID: noteID,
            author: .owner,
            turnID: nil,
            messageKey: "created-note",
            createdAt: createdAt,
            fields: fields
        )
        return noteID
    }

    /// One change set. The same body and the same taint do not insert a version. A failed commit writes nothing.
    /// `runs == nil` keeps unchanged labels and uses the author default for new units. An empty list claims
    /// every unit is first-party.
    static func commit(
        _ db: Database,
        noteID: String,
        title: String?,
        body: String,
        author: ChangeAuthor,
        turnID: String?,
        runs: [TaintRun]?,
        createdAt: String
    ) throws -> String {
        guard
            let row = try Row.fetchOne(
                db,
                sql: "SELECT title, body, current_version_id FROM note WHERE id = ?",
                arguments: [noteID]
            )
        else { throw StoreError.invalidJournal }
        let currentTitle: String? = row["title"]
        let currentBody: String = row["body"]
        let currentVersion: String? = row["current_version_id"]
        let titleChanged = currentTitle != title
        let bodyChanged = currentBody != body
        let previousRuns = try TaintRuns.load(db, versionID: currentVersion)
        let nextRuns = try TaintRuns.stored(
            previousBody: currentBody,
            previousRuns: previousRuns,
            nextBody: body,
            claimed: runs,
            author: author
        )
        let taintChanged = nextRuns != previousRuns
        guard titleChanged || bodyChanged || taintChanged else { throw StoreError.invalidJournal }

        var fields: [Field] = []
        if bodyChanged || taintChanged {
            let beforeID: String
            if let currentVersion {
                beforeID = currentVersion
            } else {
                beforeID = try SectionManifest.insertVersion(
                    db,
                    noteID: noteID,
                    body: currentBody,
                    createdAt: createdAt,
                    taintRuns: TaintRuns.encode(previousRuns)
                )
            }
            let afterID = try SectionManifest.insertVersion(
                db,
                noteID: noteID,
                body: body,
                createdAt: createdAt,
                taintRuns: TaintRuns.encode(nextRuns)
            )
            fields.append(
                Field(name: "body", beforeVersionID: beforeID, afterVersionID: afterID)
            )
        }
        if titleChanged {
            fields.append(Field(name: "title", beforeValue: currentTitle, afterValue: title))
        }
        if titleChanged || bodyChanged {
            try db.execute(
                sql: "UPDATE note SET title = ?, body = ? WHERE id = ?",
                arguments: [title, body, noteID]
            )
        }
        return try insertSet(
            db,
            noteID: noteID,
            author: author,
            turnID: turnID,
            messageKey: "edited-note",
            createdAt: createdAt,
            fields: fields
        )
    }

    /// Owner clear of one span, including characters the text diff did not change. An agent writes nothing.
    static func markOwn(
        _ db: Database, noteID: String, start: Int, end: Int, author: ChangeAuthor, createdAt: String
    ) throws -> String {
        guard author == .owner else { throw StoreError.invalidJournal }
        guard
            let row = try Row.fetchOne(
                db, sql: "SELECT body, current_version_id FROM note WHERE id = ?", arguments: [noteID])
        else { throw StoreError.invalidJournal }
        let body: String = row["body"]
        let currentVersion: String? = row["current_version_id"]
        guard let currentVersion else { throw StoreError.invalidJournal }
        let previousRuns = try TaintRuns.load(db, versionID: currentVersion)
        let nextRuns = try TaintRuns.cleared(body: body, runs: previousRuns, start: start, end: end)
        let afterID = try SectionManifest.insertVersion(
            db,
            noteID: noteID,
            body: body,
            createdAt: createdAt,
            taintRuns: TaintRuns.encode(nextRuns)
        )
        return try insertSet(
            db,
            noteID: noteID,
            author: .owner,
            turnID: nil,
            messageKey: "marked-own",
            createdAt: createdAt,
            fields: [Field(name: "body", beforeVersionID: currentVersion, afterVersionID: afterID)]
        )
    }

    /// Live title when the note row is still there. Does not read `before_value` or `after_value`.
    static func message(_ db: Database, changeSetID: String) throws -> String {
        guard
            let row = try Row.fetchOne(
                db,
                sql: "SELECT message_key, message_refs FROM change_set WHERE id = ?",
                arguments: [changeSetID]
            )
        else { throw StoreError.invalidJournal }
        let key: String = row["message_key"]
        let refs: String = row["message_refs"]
        let noteID = try noteID(in: refs)
        var noteExists = false
        var title: String?
        if let noteID {
            if let note = try Row.fetchOne(
                db, sql: "SELECT title FROM note WHERE id = ?", arguments: [noteID])
            {
                noteExists = true
                title = note["title"]
            }
        }
        return try ChangeMessage.text(key: key, noteExists: noteExists, title: title)
    }

    private struct Field {
        var name: String
        var beforeVersionID: String?
        var afterVersionID: String?
        var beforeValue: String?
        var afterValue: String?

        init(
            name: String,
            beforeVersionID: String? = nil,
            afterVersionID: String? = nil,
            beforeValue: String? = nil,
            afterValue: String? = nil
        ) {
            self.name = name
            self.beforeVersionID = beforeVersionID
            self.afterVersionID = afterVersionID
            self.beforeValue = beforeValue
            self.afterValue = afterValue
        }
    }

    private static func insertSet(
        _ db: Database,
        noteID: String,
        author: ChangeAuthor,
        turnID: String?,
        messageKey: String,
        createdAt: String,
        fields: [Field]
    ) throws -> String {
        let setID = UUID().uuidString.lowercased()
        let seq = try Int.fetchOne(db, sql: "SELECT COALESCE(MAX(seq), 0) + 1 FROM change_set") ?? 1
        let pin: String? = author == .agent ? try pinUntil(createdAt) : nil
        try db.execute(
            sql: """
                INSERT INTO change_set (
                  id, seq, created_at, author, turn_id, message_key, message_refs, undo_state, pin_until
                ) VALUES (?, ?, ?, ?, ?, ?, ?, 'available', ?)
                """,
            arguments: [
                setID, seq, createdAt, author.rawValue, turnID, messageKey, messageRefs(noteID: noteID), pin,
            ]
        )
        for field in fields {
            try db.execute(
                sql: """
                    INSERT INTO change_field (
                      id, change_set_id, object_kind, object_id, field_name,
                      before_version_id, after_version_id, before_value, after_value
                    ) VALUES (?, ?, 'note', ?, ?, ?, ?, ?, ?)
                    """,
                arguments: [
                    UUID().uuidString.lowercased(), setID, noteID, field.name, field.beforeVersionID,
                    field.afterVersionID, field.beforeValue, field.afterValue,
                ]
            )
        }
        return setID
    }

    /// `[{"kind":"note","id":"<uuid>"}]` and nothing else. No title key.
    private static func messageRefs(noteID: String) -> String {
        "[{\"kind\":\"note\",\"id\":\"\(noteID)\"}]"
    }

    private static func pinUntil(_ createdAt: String) throws -> String {
        guard let date = StoreTime.date(from: createdAt), let pinned = StoreTime.addingMonths(pinMonths, to: date)
        else { throw StoreError.invalidJournal }
        return StoreTime.string(from: pinned)
    }

    private static func pairedVersionIDs() -> (before: String, after: String) {
        let first = UUID().uuidString.lowercased()
        var second = UUID().uuidString.lowercased()
        if first == second {
            second = UUID().uuidString.lowercased()
        }
        if first < second { return (first, second) }
        return (second, first)
    }

    private struct ObjectRef: Decodable {
        var kind: String
        var id: String
    }

    private static func noteID(in refs: String) throws -> String? {
        guard let data = refs.data(using: .utf8) else { throw StoreError.invalidJournal }
        let decoded: [ObjectRef]
        do {
            decoded = try JSONDecoder().decode([ObjectRef].self, from: data)
        } catch {
            throw StoreError.invalidJournal
        }
        return decoded.first { $0.kind == "note" }?.id
    }
}

enum ChangeMessage {
    static func text(key: String, noteExists: Bool, title: String?) throws -> String {
        let fallback = try fallback(key)
        if noteExists, let title, !title.isEmpty {
            return "\(fallback) \"\(title)\""
        }
        return fallback
    }

    private static func fallback(_ key: String) throws -> String {
        switch key {
        case "created-note": "Created a note"
        case "edited-note": "Edited a note"
        case "trashed-note": "Trashed a note"
        case "restored-note": "Restored a note"
        case "deleted-note": "Deleted a note"
        case "removed-history": "Removed a note from history"
        case "marked-own": "Marked a note as their own"
        case "undone": "Undid a note"
        default: throw StoreError.invalidJournal
        }
    }
}
