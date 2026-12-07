import Foundation
import GRDB

/// Who wrote a journaled note edit. Owner change sets are not pinned.
public enum ChangeAuthor: String, Sendable {
    case owner
    case agent
}

/// Stored undo state of one change set. Undo of anything other than `available` writes nothing.
public enum UndoState: String, Sendable, Equatable {
    case available
    case expired
    case tombstone
    case undone
}

/// What one undo did. `keptFields` names `title`, `body` or `trashed_at` when that field was left as it is.
/// A kept title is not copied into the recorded change set.
public struct UndoResult: Sendable, Equatable {
    public var changeSetID: String
    public var state: UndoState
    public var keptFields: [String]
    /// The owner `undone` row this call inserted. Nil when the original set was not available.
    public var recordedChangeSetID: String?
}

/// Change sets, field rows, and the sentences rendered from a template key plus the live title.
enum ChangeJournal {
    private static let pinMonths = 12

    /// Inserts the note, an empty undo base, the body version, and one `created-note` change set.
    /// Throws `titleTaken` when a note not in Trash holds the title. `runs` nil labels the body first-party.
    static func createNote(
        _ db: Database, title: String?, body: String, createdAt: String, runs: [TaintRun]? = nil,
        dailyDate: String? = nil, isTemplate: Bool = false, indexedAt: String? = nil
    ) throws -> String {
        try NoteTitles.requireFree(db, title: title, excluding: nil)
        let taint =
            try runs.map {
                TaintRuns.encode(
                    try TaintRuns.stored(
                        previousBody: "", previousRuns: [], nextBody: body, claimed: $0, author: .owner))
            } ?? "[]"
        let noteID = UUID().uuidString.lowercased()
        try db.execute(
            sql: """
                INSERT INTO note (id, created_at, title, body, title_key, daily_date, is_template, indexed_at)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                """,
            arguments: [
                noteID, createdAt, title, body, NoteTitles.key(title), dailyDate, isTemplate ? 1 : 0, indexedAt,
            ]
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
                db, noteID: noteID, body: body, createdAt: createdAt, versionID: afterID, taintRuns: taint)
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
    /// every unit is first-party. `indexedAt` is stored with the row update (nil when no indexer runs), so the
    /// index does not cost a second full-text update of the body.
    static func commit(
        _ db: Database,
        noteID: String,
        title: String?,
        body: String,
        author: ChangeAuthor,
        turnID: String?,
        runs: [TaintRun]?,
        createdAt: String,
        indexedAt: String? = nil
    ) throws -> String {
        guard
            let row = try Row.fetchOne(
                db,
                sql: "SELECT title, body, current_version_id, trashed_at FROM note WHERE id = ?",
                arguments: [noteID]
            )
        else { throw StoreError.invalidJournal }
        let currentTitle: String? = row["title"]
        let currentBody: String = row["body"]
        let currentVersion: String? = row["current_version_id"]
        let trashedAt: String? = row["trashed_at"]
        let titleChanged = currentTitle != title
        if titleChanged, trashedAt == nil {
            try NoteTitles.requireFree(db, title: title, excluding: noteID)
        }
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
                sql: "UPDATE note SET title = ?, title_key = ?, body = ?, indexed_at = ? WHERE id = ?",
                arguments: [title, NoteTitles.key(title), body, indexedAt, noteID]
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

    /// Sets `trashed_at` and writes an owner `trashed-note` set. Versions stay.
    static func trash(_ db: Database, noteID: String, createdAt: String) throws {
        guard
            let row = try Row.fetchOne(
                db, sql: "SELECT trashed_at FROM note WHERE id = ?", arguments: [noteID])
        else { throw StoreError.invalidJournal }
        let existing: String? = row["trashed_at"]
        guard existing == nil else { throw StoreError.invalidJournal }
        try db.execute(
            sql: "UPDATE note SET trashed_at = ? WHERE id = ?",
            arguments: [createdAt, noteID]
        )
        _ = try insertSet(
            db,
            noteID: noteID,
            author: .owner,
            turnID: nil,
            messageKey: "trashed-note",
            createdAt: createdAt,
            fields: [Field(name: "trashed_at", beforeValue: nil, afterValue: createdAt)]
        )
    }

    /// Clears `trashed_at` and writes an owner `restored-note` set. A missing note is not inserted.
    /// When a note not in Trash now holds the title, " 2" (then " 3") is appended in the same set.
    static func restore(_ db: Database, noteID: String, createdAt: String) throws {
        guard
            let row = try Row.fetchOne(
                db, sql: "SELECT title, trashed_at FROM note WHERE id = ?", arguments: [noteID])
        else { throw StoreError.invalidJournal }
        let title: String? = row["title"]
        let existing: String? = row["trashed_at"]
        guard let existing else { throw StoreError.invalidJournal }
        let restoredTitle = try NoteTitles.available(db, title: title, excluding: noteID)
        try db.execute(
            sql: "UPDATE note SET trashed_at = NULL, title = ?, title_key = ? WHERE id = ?",
            arguments: [restoredTitle, NoteTitles.key(restoredTitle), noteID])
        var fields = [Field(name: "trashed_at", beforeValue: existing, afterValue: nil)]
        if restoredTitle != title {
            fields.append(Field(name: "title", beforeValue: title, afterValue: restoredTitle))
        }
        _ = try insertSet(
            db,
            noteID: noteID,
            author: .owner,
            turnID: nil,
            messageKey: "restored-note",
            createdAt: createdAt,
            fields: fields
        )
    }

    /// Purges the note immediately. Does not set `trashed_at`. Handlers run before the note row is deleted.
    static func deleteNow(_ db: Database, noteID: String, handlers: [any DerivedDataHandler]) throws {
        guard try Row.fetchOne(db, sql: "SELECT id FROM note WHERE id = ?", arguments: [noteID]) != nil else {
            throw StoreError.invalidJournal
        }
        try purge(db, noteID: noteID, handlers: handlers)
    }

    /// Calls every handler with `purge`, then deletes the note. The journal handler drops the versions.
    /// `pin_until` does not keep a version. The note delete tombstones change sets and clears stored titles.
    static func purge(_ db: Database, noteID: String, handlers: [any DerivedDataHandler]) throws {
        try walk(db, event: .purge, noteID: noteID, handlers: handlers)
        try db.execute(sql: "DELETE FROM note WHERE id = ?", arguments: [noteID])
    }

    /// Drops non-current versions through the handlers, then tombstones change sets whose body fields pointed at one.
    /// The note row and its current full-text entry stay.
    static func removeHistory(_ db: Database, noteID: String, handlers: [any DerivedDataHandler]) throws {
        guard try Row.fetchOne(db, sql: "SELECT id FROM note WHERE id = ?", arguments: [noteID]) != nil else {
            throw StoreError.invalidJournal
        }
        let before = try String.fetchAll(
            db, sql: "SELECT id FROM note_version WHERE note_id = ?", arguments: [noteID])
        try walk(db, event: .removeHistory, noteID: noteID, handlers: handlers)
        let remaining = Set(
            try String.fetchAll(db, sql: "SELECT id FROM note_version WHERE note_id = ?", arguments: [noteID]))
        let removed = before.filter { !remaining.contains($0) }
        try tombstoneRemovedVersions(db, versionIDs: removed)
    }

    private static func walk(
        _ db: Database, event: DerivedDataEvent, noteID: String, handlers: [any DerivedDataHandler]
    ) throws {
        for handler in handlers {
            try handler.apply(event: event, noteID: noteID, db: db)
        }
    }

    /// Undo of a tombstoned set skips. Version ids are not the body text.
    private static func tombstoneRemovedVersions(_ db: Database, versionIDs: [String]) throws {
        guard !versionIDs.isEmpty else { return }
        let marks = Array(repeating: "?", count: versionIDs.count).joined(separator: ", ")
        try db.execute(
            sql: """
                UPDATE change_set
                SET undo_state = 'tombstone'
                WHERE id IN (
                  SELECT change_set_id FROM change_field
                  WHERE field_name = 'body'
                    AND (
                      before_version_id IN (\(marks))
                      OR after_version_id IN (\(marks))
                    )
                )
                """,
            arguments: StatementArguments(versionIDs + versionIDs)
        )
    }

    /// Reverts one change set. `expired`, `tombstone`, and `undone` write nothing and return that state.
    static func undo(_ db: Database, changeSetID: String, createdAt: String, indexedAt: String? = nil) throws
        -> UndoResult
    {
        guard
            let raw = try String.fetchOne(
                db, sql: "SELECT undo_state FROM change_set WHERE id = ?", arguments: [changeSetID])
        else { throw StoreError.invalidJournal }
        guard let state = UndoState(rawValue: raw) else { throw StoreError.invalidJournal }
        guard state == .available else {
            return UndoResult(changeSetID: changeSetID, state: state, keptFields: [], recordedChangeSetID: nil)
        }
        let fields = try storedFields(db, changeSetID: changeSetID)
        if !fields.isEmpty, fields.allSatisfy({ $0.objectKind == "property" }) {
            return try undoProperty(db, changeSetID: changeSetID, fields: fields, createdAt: createdAt)
        }
        guard let noteID = fields.first?.objectID else { throw StoreError.invalidJournal }
        guard fields.allSatisfy({ $0.objectKind == "note" && $0.objectID == noteID }) else {
            throw StoreError.invalidJournal
        }
        guard
            let note = try Row.fetchOne(
                db,
                sql: "SELECT title, body, current_version_id, trashed_at FROM note WHERE id = ?",
                arguments: [noteID]
            )
        else { throw StoreError.invalidJournal }
        let currentTitle: String? = note["title"]
        let currentBody: String = note["body"]
        let currentVersion: String? = note["current_version_id"]
        let currentTrashedAt: String? = note["trashed_at"]
        var merged = try mergedNote(
            db,
            noteID: noteID,
            fields: fields,
            title: currentTitle,
            body: currentBody,
            versionID: currentVersion
        )
        var trashedAt = currentTrashedAt
        for field in fields where field.name == "trashed_at" {
            if trashedAt == field.afterValue {
                trashedAt = field.beforeValue
            } else {
                merged.keptFields.append("trashed_at")
            }
        }
        if trashedAt == nil {
            // A note that ends outside Trash keeps titles unique, as a restore does.
            merged.title = try NoteTitles.available(db, title: merged.title, excluding: noteID)
        }
        let recorded = try recordUndo(
            db,
            originalID: changeSetID,
            noteID: noteID,
            createdAt: createdAt,
            previousTitle: currentTitle,
            title: merged.title,
            previousTrashedAt: currentTrashedAt,
            trashedAt: trashedAt,
            previousBody: currentBody,
            body: merged.body,
            previousRuns: merged.previousRuns,
            runs: merged.runs,
            previousVersion: currentVersion,
            hadBodyField: fields.contains { $0.name == "body" },
            indexedAt: indexedAt
        )
        return UndoResult(
            changeSetID: changeSetID, state: .undone, keptFields: merged.keptFields, recordedChangeSetID: recorded)
    }

    /// Available sets with this exact turn id, newest first. An unknown turn returns an empty list.
    static func undoTurn(_ db: Database, turnID: String, createdAt: String, indexedAt: String? = nil) throws
        -> [UndoResult]
    {
        let ids = try String.fetchAll(
            db,
            sql: """
                SELECT id FROM change_set
                WHERE turn_id = ? AND undo_state = 'available'
                ORDER BY seq DESC
                """,
            arguments: [turnID]
        )
        var results: [UndoResult] = []
        results.reserveCapacity(ids.count)
        for id in ids {
            results.append(try undo(db, changeSetID: id, createdAt: createdAt, indexedAt: indexedAt))
        }
        return results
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

    /// Sets one property name's type as an owner `changed-property-type` set (object kind `property`, field `type`).
    /// The set's refs are empty, so the name lives only in `property_type` and the field row, and both go when no
    /// note uses the name any more (`NoteGraph.pruneProperties`). Nil when the type is already set.
    static func setPropertyType(
        _ db: Database, name: String, nameKey: String, type: StoredPropertyType, createdAt: String
    ) throws -> String? {
        guard !nameKey.isEmpty else { throw StoreError.invalidJournal }
        let current = try String.fetchOne(
            db, sql: "SELECT type FROM property_type WHERE name_key = ?", arguments: [nameKey])
        guard current != type.rawValue else { return nil }
        try db.execute(
            sql: """
                INSERT INTO property_type (name_key, name, type) VALUES (?, ?, ?)
                ON CONFLICT (name_key) DO UPDATE SET type = excluded.type
                """,
            arguments: [nameKey, name, type.rawValue])
        return try insertSet(
            db, noteID: nameKey, author: .owner, turnID: nil, messageKey: "changed-property-type",
            createdAt: createdAt, fields: [Field(name: "type", beforeValue: current, afterValue: type.rawValue)],
            objectKind: "property", refs: "[]")
    }

    /// Reverts a property type when the row still holds the set's after value; otherwise keeps it.
    private static func undoProperty(
        _ db: Database, changeSetID: String, fields: [StoredField], createdAt: String
    ) throws -> UndoResult {
        var kept: [String] = []
        var recorded: [Field] = []
        for field in fields {
            let current = try String.fetchOne(
                db, sql: "SELECT type FROM property_type WHERE name_key = ?", arguments: [field.objectID])
            guard let current, current == field.afterValue else {
                kept.append("type")
                continue
            }
            if let before = field.beforeValue {
                try db.execute(
                    sql: "UPDATE property_type SET type = ? WHERE name_key = ?", arguments: [before, field.objectID])
            } else {
                try db.execute(sql: "DELETE FROM property_type WHERE name_key = ?", arguments: [field.objectID])
            }
            recorded.append(Field(name: "type", beforeValue: current, afterValue: field.beforeValue))
        }
        let recordedID = try insertSet(
            db, noteID: fields[0].objectID, author: .owner, turnID: nil, messageKey: "undid-property-type",
            createdAt: createdAt, fields: recorded.isEmpty ? [Field(name: "type")] : recorded,
            objectKind: "property", refs: "[]")
        try db.execute(sql: "UPDATE change_set SET undo_state = 'undone' WHERE id = ?", arguments: [changeSetID])
        return UndoResult(changeSetID: changeSetID, state: .undone, keptFields: kept, recordedChangeSetID: recordedID)
    }

    private struct StoredField {
        var objectKind: String
        var objectID: String
        var name: String
        var beforeVersionID: String?
        var afterVersionID: String?
        var beforeValue: String?
        var afterValue: String?
    }

    private struct MergedNote {
        var title: String?
        var body: String
        var previousRuns: [TaintRun]
        var runs: [TaintRun]
        var keptFields: [String]
    }

    private static func storedFields(_ db: Database, changeSetID: String) throws -> [StoredField] {
        let rows = try Row.fetchAll(
            db,
            sql: """
                SELECT object_kind, object_id, field_name, before_version_id, after_version_id,
                  before_value, after_value
                FROM change_field
                WHERE change_set_id = ?
                ORDER BY id
                """,
            arguments: [changeSetID]
        )
        return try rows.map { row in
            let name: String = row["field_name"]
            let objectKind: String = row["object_kind"]
            let noteField = objectKind == "note" && (name == "title" || name == "body" || name == "trashed_at")
            guard noteField || (objectKind == "property" && name == "type") else { throw StoreError.invalidJournal }
            let objectID: String = row["object_id"]
            let beforeVersionID: String? = row["before_version_id"]
            let afterVersionID: String? = row["after_version_id"]
            let beforeValue: String? = row["before_value"]
            let afterValue: String? = row["after_value"]
            return StoredField(
                objectKind: objectKind,
                objectID: objectID,
                name: name,
                beforeVersionID: beforeVersionID,
                afterVersionID: afterVersionID,
                beforeValue: beforeValue,
                afterValue: afterValue
            )
        }
    }

    private static func mergedNote(
        _ db: Database, noteID: String, fields: [StoredField], title: String?, body: String, versionID: String?
    ) throws -> MergedNote {
        var nextTitle = title
        var titleKept = false
        for field in fields where field.name == "title" {
            if nextTitle == field.afterValue {
                nextTitle = field.beforeValue
            } else {
                titleKept = true
            }
        }
        var nextBody = body
        var runs = try TaintRuns.load(db, versionID: versionID)
        let previousRuns = runs
        var bodyKept = false
        for field in fields where field.name == "body" {
            guard let beforeID = field.beforeVersionID, let afterID = field.afterVersionID else {
                throw StoreError.invalidJournal
            }
            try requireVersion(db, versionID: beforeID, noteID: noteID)
            try requireVersion(db, versionID: afterID, noteID: noteID)
            let reverted = try LineMerge.revert(
                beforeBody: try SectionManifest.body(db, versionID: beforeID),
                beforeRuns: try TaintRuns.load(db, versionID: beforeID),
                afterBody: try SectionManifest.body(db, versionID: afterID),
                currentBody: nextBody,
                currentRuns: runs
            )
            nextBody = reverted.body
            runs = reverted.runs
            if reverted.kept { bodyKept = true }
        }
        var kept: [String] = []
        if titleKept { kept.append("title") }
        if bodyKept { kept.append("body") }
        return MergedNote(
            title: nextTitle, body: nextBody, previousRuns: previousRuns, runs: runs, keptFields: kept)
    }

    private static func requireVersion(_ db: Database, versionID: String, noteID: String) throws {
        let owner = try String.fetchOne(
            db, sql: "SELECT note_id FROM note_version WHERE id = ?", arguments: [versionID])
        guard owner == noteID else { throw StoreError.invalidJournal }
    }

    /// Writes the owner `undone` set and marks the original set undone. A kept title is not stored.
    /// When the text does not change, one field row still links the note so a later delete can tombstone this set.
    private static func recordUndo(
        _ db: Database,
        originalID: String,
        noteID: String,
        createdAt: String,
        previousTitle: String?,
        title: String?,
        previousTrashedAt: String?,
        trashedAt: String?,
        previousBody: String,
        body: String,
        previousRuns: [TaintRun],
        runs: [TaintRun],
        previousVersion: String?,
        hadBodyField: Bool,
        indexedAt: String?
    ) throws -> String {
        var fields: [Field] = []
        let bodyChanged = body != previousBody || runs != previousRuns
        if bodyChanged {
            guard let previousVersion else { throw StoreError.invalidJournal }
            let afterID = try SectionManifest.insertVersion(
                db, noteID: noteID, body: body, createdAt: createdAt, taintRuns: TaintRuns.encode(runs))
            fields.append(Field(name: "body", beforeVersionID: previousVersion, afterVersionID: afterID))
        }
        let titleChanged = title != previousTitle
        if titleChanged {
            fields.append(Field(name: "title", beforeValue: previousTitle, afterValue: title))
        }
        if trashedAt != previousTrashedAt {
            fields.append(Field(name: "trashed_at", beforeValue: previousTrashedAt, afterValue: trashedAt))
            try db.execute(sql: "UPDATE note SET trashed_at = ? WHERE id = ?", arguments: [trashedAt, noteID])
        }
        if bodyChanged || titleChanged {
            try db.execute(
                sql: "UPDATE note SET title = ?, title_key = ?, body = ?, indexed_at = ? WHERE id = ?",
                arguments: [title, NoteTitles.key(title), body, indexedAt, noteID]
            )
        }
        if fields.isEmpty {
            if hadBodyField, let previousVersion {
                fields.append(
                    Field(name: "body", beforeVersionID: previousVersion, afterVersionID: previousVersion))
            } else {
                fields.append(Field(name: "title"))
            }
        }
        let recorded = try insertSet(
            db,
            noteID: noteID,
            author: .owner,
            turnID: nil,
            messageKey: "undone",
            createdAt: createdAt,
            fields: fields
        )
        try db.execute(
            sql: "UPDATE change_set SET undo_state = 'undone' WHERE id = ?",
            arguments: [originalID]
        )
        return recorded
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
        fields: [Field],
        objectKind: String = "note",
        refs: String? = nil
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
                setID, seq, createdAt, author.rawValue, turnID, messageKey, refs ?? messageRefs(noteID: noteID), pin,
            ]
        )
        for field in fields {
            try db.execute(
                sql: """
                    INSERT INTO change_field (
                      id, change_set_id, object_kind, object_id, field_name,
                      before_version_id, after_version_id, before_value, after_value
                    ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """,
                arguments: [
                    UUID().uuidString.lowercased(), setID, objectKind, noteID, field.name, field.beforeVersionID,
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
        case "changed-property-type": "Changed a property type"
        case "undid-property-type": "Undid a property type change"
        default: throw StoreError.invalidJournal
        }
    }
}
