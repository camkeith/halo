import Foundation
import GRDB

/// One version of a note for the History tab (add-notes-editor D14), newest first.
public struct NoteVersionRow: Sendable, Equatable {
    public var versionID: String
    public var createdAt: Date
    /// Who wrote the change set that produced this version. Nil for a version no change set produced (a baseline
    /// written before the change journal).
    public var author: ChangeAuthor?
    public var changeSetID: String?
    /// The change set's sentence from live titles (`changeMessage`). Nil with no change set.
    public var message: String?
    /// The version's name from Save Version, or nil.
    public var name: String?
}

/// A line diff between two texts for the History tab, from the same Myers diff Undo uses (`LineMerge`).
public enum LineDiff {
    public enum Line: Sendable, Equatable {
        case unchanged(String)
        case added(String)
        case removed(String)
    }

    /// The lines of `after` against `before`, split on "\n" without the newline. Removed lines come before the
    /// lines added in their place.
    public static func lines(before: String, after: String) -> [Line] {
        let old = before.components(separatedBy: "\n")
        let new = after.components(separatedBy: "\n")
        guard let edits = try? LineMerge.edits(old, new) else {
            return old.map(Line.removed) + new.map(Line.added)
        }
        return edits.map { edit in
            switch edit {
            case .equal(let text): .unchanged(text)
            case .delete(let index): .removed(old[index])
            case .insert(let index): .added(new[index])
            }
        }
    }
}

/// Version reads, restore and names (add-notes-editor D14). Names are `version_name` fields on the note: the
/// latest such field for a version holds its name (nil once removed), and only the set holding a live name is
/// pinned, so thinning keeps that version and nothing else stays pinned after the name goes.
enum NoteHistory {
    /// `pin_until` of a named version: thinning never drops it; purge and Remove from History still do.
    static let namePin = "9999-12-31T23:59:59Z"

    /// A non-empty creation's empty Undo base was never a visible version.
    static let visibleVersionSQL = """
        NOT (
          NOT EXISTS (
            SELECT 1 FROM change_field
            WHERE field_name = 'body' AND after_version_id = note_version.id
          )
          AND EXISTS (
            SELECT 1 FROM change_field
            JOIN change_set ON change_set.id = change_field.change_set_id
            WHERE change_field.field_name = 'body' AND change_field.before_version_id = note_version.id
              AND change_set.message_key = 'created-note'
          )
        )
        """

    /// The direct body change can prove the end even if its successor's version was thinned.
    /// A later surviving version cannot prove what was in effect in between.
    static func directSuccessor(_ db: Database, noteID: String, versionID: String, createdAt: String) throws -> String?
    {
        let successors = try String.fetchAll(
            db.cachedStatement(
                sql: """
                    SELECT c.created_at FROM change_field f JOIN change_set c ON c.id = f.change_set_id
                    WHERE f.object_kind = 'note' AND f.object_id = ? AND f.field_name = 'body'
                      AND f.before_version_id = ? AND f.after_version_id IS NOT NULL
                      AND f.after_version_id <> f.before_version_id
                    LIMIT 2
                    """), arguments: [noteID, versionID])
        guard successors.count == 1, let end = successors.first, createdAt < end,
            StoreTime.date(from: end) != nil
        else { return nil }
        return end
    }

    static func versions(_ db: Database, noteID: String) throws -> [NoteVersionRow] {
        let rows = try Row.fetchAll(
            db,
            sql: """
                SELECT note_version.id, note_version.created_at,
                  (SELECT change_set.id FROM change_field
                   JOIN change_set ON change_set.id = change_field.change_set_id
                   WHERE change_field.field_name = 'body' AND change_field.after_version_id = note_version.id
                   ORDER BY change_set.seq LIMIT 1) AS set_id
                FROM note_version
                WHERE note_version.note_id = ?1 AND \(visibleVersionSQL)
                ORDER BY note_version.created_at DESC, note_version.id DESC
                """,
            arguments: [noteID])
        return try rows.map { row in
            let versionID: String = row["id"]
            let stamp: String = row["created_at"]
            guard let createdAt = StoreTime.date(from: stamp) else { throw StoreError.invalidJournal }
            let setID: String? = row["set_id"]
            var author: ChangeAuthor?
            var message: String?
            if let setID {
                let raw = try String.fetchOne(db, sql: "SELECT author FROM change_set WHERE id = ?", arguments: [setID])
                author = raw.flatMap(ChangeAuthor.init(rawValue:))
                message = try ChangeJournal.message(db, changeSetID: setID)
            }
            return NoteVersionRow(
                versionID: versionID, createdAt: createdAt, author: author, changeSetID: setID, message: message,
                name: try name(db, versionID: versionID))
        }
    }

    /// The version's current name: the latest `version_name` field for it in a set that is not a tombstone.
    static func name(_ db: Database, versionID: String) throws -> String? {
        try String.fetchOne(
            db,
            sql: """
                SELECT change_field.after_value FROM change_field
                JOIN change_set ON change_set.id = change_field.change_set_id
                WHERE change_field.field_name = 'version_name' AND change_field.after_version_id = ?
                  AND change_set.undo_state != 'tombstone'
                ORDER BY change_set.seq DESC LIMIT 1
                """,
            arguments: [versionID])
    }

    /// The version's body and runs, checking that it belongs to the note.
    static func version(_ db: Database, noteID: String, versionID: String) throws -> (body: String, runs: [TaintRun]) {
        let owner = try String.fetchOne(
            db, sql: "SELECT note_id FROM note_version WHERE id = ?", arguments: [versionID])
        guard owner == noteID else { throw StoreError.invalidJournal }
        return (try SectionManifest.body(db, versionID: versionID), try TaintRuns.load(db, versionID: versionID))
    }

    /// Records a `named-version` set naming `versionID` (nil or blank removes the name) and moves the pin to it.
    static func setName(
        _ db: Database, noteID: String, versionID: String, name: String?, createdAt: String
    ) throws -> String {
        let owner = try String.fetchOne(
            db, sql: "SELECT note_id FROM note_version WHERE id = ?", arguments: [versionID])
        guard owner == noteID else { throw StoreError.invalidJournal }
        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines)
        let next = trimmed?.isEmpty == false ? trimmed : nil
        let current = try self.name(db, versionID: versionID)
        guard next != current else { throw StoreError.invalidJournal }
        let set = try ChangeJournal.record(
            db, subject: .note(id: noteID), author: .owner, turnID: nil, messageKey: "named-version",
            createdAt: createdAt,
            fields: [
                ChangeJournal.Field(
                    objectID: noteID, name: "version_name", afterVersionID: versionID, beforeValue: current,
                    afterValue: next)
            ])
        try repin(db, changeSetID: set)
        return set
    }

    /// After a set with `version_name` fields is recorded: only the latest naming set of each version keeps a pin,
    /// and only while it holds a name.
    static func repin(_ db: Database, changeSetID: String) throws {
        let fields = try Row.fetchAll(
            db,
            sql: """
                SELECT after_version_id, after_value FROM change_field
                WHERE change_set_id = ? AND field_name = 'version_name'
                """,
            arguments: [changeSetID])
        for field in fields {
            let versionID: String? = field["after_version_id"]
            let value: String? = field["after_value"]
            guard let versionID else { continue }
            try db.execute(
                sql: """
                    UPDATE change_set SET pin_until = NULL
                    WHERE id != ?1 AND id IN (
                      SELECT change_set_id FROM change_field
                      WHERE field_name = 'version_name' AND after_version_id = ?2
                    )
                    """,
                arguments: [changeSetID, versionID])
            try db.execute(
                sql: "UPDATE change_set SET pin_until = ? WHERE id = ?",
                arguments: [value == nil ? nil : namePin, changeSetID])
        }
    }
}

extension LocalStore {
    /// The note's versions newest first, with author, change set, message and name (add-notes-editor D14).
    public func noteVersions(id: String) async throws -> [NoteVersionRow] {
        try await exclusive {
            try await self.read { db in
                try NoteHistory.versions(db, noteID: id)
            }
        }
    }

    /// One version's text, or nil when that version is gone.
    public func noteVersionText(versionID: String) async throws -> String? {
        try await exclusive {
            try await self.read { db in
                let exists = try Bool.fetchOne(
                    db, sql: "SELECT EXISTS (SELECT 1 FROM note_version WHERE id = ?)", arguments: [versionID])
                guard exists == true else { return nil }
                return try SectionManifest.body(db, versionID: versionID)
            }
        }
    }

    /// Writes an earlier version's text and taint runs as a new version in one `restored-version` change set that
    /// one Undo reverts. The title stays. Restoring the current text throws `invalidJournal`.
    @discardableResult
    public func restoreNoteVersion(id: String, versionID: String, at time: Date) async throws -> String {
        let stamp = StoreTime.string(from: time)
        return try await exclusive {
            let state = try await self.read {
                db -> (title: String?, current: String?, body: String, runs: [TaintRun]) in
                guard
                    let row = try Row.fetchOne(
                        db, sql: "SELECT title, current_version_id FROM note WHERE id = ?", arguments: [id])
                else { throw StoreError.invalidJournal }
                let version = try NoteHistory.version(db, noteID: id, versionID: versionID)
                return (row["title"], row["current_version_id"], version.body, version.runs)
            }
            let edit = NoteEdit(
                id: id, expectedVersionID: state.current, title: state.title, body: state.body,
                runs: state.runs)
            let input = self.noteIndexer?.index(title: state.title ?? "", body: state.body)
            return try await self.writeNote { db in
                let fields = try ChangeJournal.applyEdits(
                    db, [edit], author: .owner, createdAt: stamp, indexedAt: input == nil ? nil : stamp,
                    restoringVersionID: versionID)
                if let input { try NoteGraph.write(db, noteID: id, input: input, author: ChangeAuthor.owner.rawValue) }
                return try ChangeJournal.record(
                    db, subject: .note(id: id), author: .owner, turnID: nil, messageKey: "restored-version",
                    createdAt: stamp, fields: fields)
            }
        }
    }

    /// Names a version (the current one when `versionID` is nil) as one `named-version` change set; a nil or blank
    /// name removes the name. A named version is pinned for good: thinning keeps it, purge and Remove from History
    /// do not. Undo of the set restores the previous name. Setting the name it already has throws `invalidJournal`.
    @discardableResult
    public func nameNoteVersion(id: String, versionID: String? = nil, name: String?, at time: Date) async throws
        -> String
    {
        let stamp = StoreTime.string(from: time)
        return try await exclusive {
            try await self.writeNote { db in
                let target: String?
                if let versionID {
                    target = versionID
                } else {
                    target = try String.fetchOne(
                        db, sql: "SELECT current_version_id FROM note WHERE id = ?", arguments: [id])
                }
                guard let target else { throw StoreError.invalidJournal }
                return try NoteHistory.setName(db, noteID: id, versionID: target, name: name, createdAt: stamp)
            }
        }
    }
}
