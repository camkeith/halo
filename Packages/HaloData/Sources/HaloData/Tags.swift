import Foundation
import GRDB

/// One tag for the sidebar tree. `noteCount` counts the notes tagged with exactly this path, not trashed ones.
/// Parent tags are implied by paths: `project` has no row of its own when only `project/halo` exists.
public struct TagRow: Equatable, Sendable {
    public let id: String
    public let path: String
    public let noteCount: Int

    public init(id: String, path: String, noteCount: Int) {
        self.id = id
        self.path = path
        self.noteCount = noteCount
    }
}

/// The tag index and note membership. Each write is one owner change set over every tag and note it touched, and
/// returns that set's id. The write API is provisional
/// (add-library-views D11): once the notes editor stores tags in note text, it rebuilds this index from text.
enum Tags {
    static func all(_ db: Database) throws -> [TagRow] {
        let rows = try Row.fetchAll(
            db,
            sql: """
                SELECT tag.id, tag.path,
                  (SELECT count(*) FROM note_tag JOIN note ON note.id = note_tag.note_id
                   WHERE note_tag.tag_id = tag.id AND note.trashed_at IS NULL) AS notes
                FROM tag
                ORDER BY tag.path_key, tag.id
                """)
        return rows.map { row in TagRow(id: row["id"], path: row["path"], noteCount: row["notes"]) }
    }

    /// Tags every note with `path`, creating the tag when no tag has its key. Every note must exist. Returns nil,
    /// recording nothing, when every note already has the tag.
    static func tag(_ db: Database, noteIDs: [String], path: String, createdAt: String) throws -> String? {
        let path = try validPath(path)
        let ids = try existingNotes(db, noteIDs)
        let tagID: String
        var fields: [ChangeJournal.Field] = []
        let existing = try String.fetchOne(db, sql: "SELECT id FROM tag WHERE path_key = ?", arguments: [key(path)])
        if let existing {
            tagID = existing
        } else {
            tagID = newID()
            try db.execute(
                sql: "INSERT INTO tag (id, path, path_key, created_at) VALUES (?, ?, ?, ?)",
                arguments: [tagID, path, key(path), createdAt])
            fields.append(.init(kind: "tag", objectID: tagID, name: "path", afterValue: path))
        }
        for id in ids {
            let current = try ChangeJournal.noteTags(db, noteID: id)
            guard !current.contains(tagID) else { continue }
            try db.execute(sql: "INSERT INTO note_tag (note_id, tag_id) VALUES (?, ?)", arguments: [id, tagID])
            fields.append(try tagsField(id, from: current, to: current + [tagID]))
        }
        guard !fields.isEmpty else { return nil }
        return try ChangeJournal.recordOrganization(
            db, messageKey: "tagged-notes", subject: ref(tagID), count: ids.count, fields: fields,
            createdAt: createdAt)
    }

    /// Removes the tag from every note. The tag itself stays. Returns nil, recording nothing, when no note has it.
    static func untag(_ db: Database, noteIDs: [String], tagID: String, createdAt: String) throws -> String? {
        try requireTag(db, id: tagID)
        let ids = try existingNotes(db, noteIDs)
        var fields: [ChangeJournal.Field] = []
        for id in ids {
            let current = try ChangeJournal.noteTags(db, noteID: id)
            guard current.contains(tagID) else { continue }
            try db.execute(sql: "DELETE FROM note_tag WHERE note_id = ? AND tag_id = ?", arguments: [id, tagID])
            fields.append(try tagsField(id, from: current, to: current.filter { $0 != tagID }))
        }
        guard !fields.isEmpty else { return nil }
        return try ChangeJournal.recordOrganization(
            db, messageKey: "untagged-notes", subject: ref(tagID), count: ids.count, fields: fields,
            createdAt: createdAt)
    }

    /// Renames the tag and rewrites its descendants' paths (`project` to `work` turns `project/halo` into
    /// `work/halo`). Memberships are kept. A new key taken by a tag outside the renamed set throws `tagExists`.
    static func rename(_ db: Database, id: String, path newPath: String, createdAt: String) throws -> String {
        let newPath = try validPath(newPath)
        guard let tag = try Row.fetchOne(db, sql: "SELECT path, path_key FROM tag WHERE id = ?", arguments: [id])
        else { throw StoreError.invalidTag }
        let oldKey: String = tag["path_key"]
        let oldPath: String = tag["path"]
        let oldLevels = oldPath.split(separator: "/").count
        let renamed = try Row.fetchAll(
            db,
            sql: """
                SELECT id, path FROM tag
                WHERE path_key = ?1 OR substr(path_key, 1, length(?1) + 1) = ?1 || '/'
                """,
            arguments: [oldKey])
        let updates: [(id: String, previous: String, path: String)] = renamed.map { row in
            let path: String = row["path"]
            let rest = path.split(separator: "/").dropFirst(oldLevels).map(String.init)
            return (row["id"], path, ([newPath] + rest).joined(separator: "/"))
        }
        let renamedIDs = Set(updates.map(\.id))
        for update in updates {
            let holder = try String.fetchOne(
                db, sql: "SELECT id FROM tag WHERE path_key = ?", arguments: [key(update.path)])
            if let holder, !renamedIDs.contains(holder) { throw StoreError.tagExists }
        }
        // Two passes, so a key that moves within the renamed set never trips the unique index halfway.
        // `#` never appears in a valid key, so the interim keys cannot collide with a real one.
        for update in updates {
            try db.execute(sql: "UPDATE tag SET path_key = '#' || id WHERE id = ?", arguments: [update.id])
        }
        for update in updates {
            try db.execute(
                sql: "UPDATE tag SET path = ?, path_key = ? WHERE id = ?",
                arguments: [update.path, key(update.path), update.id])
        }
        let fields = updates.map { update in
            ChangeJournal.Field(
                kind: "tag", objectID: update.id, name: "path", beforeValue: update.previous, afterValue: update.path)
        }
        return try ChangeJournal.recordOrganization(
            db, messageKey: "renamed-tag", subject: ref(id), count: 0, fields: fields, createdAt: createdAt)
    }

    /// Deletes the tag and, through the cascade, every membership. Descendant tags stay.
    static func delete(_ db: Database, id: String, createdAt: String) throws -> String {
        guard let path = try String.fetchOne(db, sql: "SELECT path FROM tag WHERE id = ?", arguments: [id])
        else { throw StoreError.invalidTag }
        let notes = try String.fetchAll(db, sql: "SELECT note_id FROM note_tag WHERE tag_id = ?", arguments: [id])
        var fields = [ChangeJournal.Field(kind: "tag", objectID: id, name: "path", beforeValue: path)]
        for note in notes {
            let current = try ChangeJournal.noteTags(db, noteID: note)
            fields.append(try tagsField(note, from: current, to: current.filter { $0 != id }))
        }
        try db.execute(sql: "DELETE FROM tag WHERE id = ?", arguments: [id])
        return try ChangeJournal.recordOrganization(
            db, messageKey: "deleted-tag", subject: ref(id), count: notes.count, fields: fields, createdAt: createdAt)
    }

    /// The case-folded key that makes paths unique. SQLite `NOCASE` folds ASCII only.
    static func key(_ path: String) -> String {
        path.folding(options: [.caseInsensitive], locale: nil)
    }

    /// Obsidian's tag rules: a leading `#` is stripped; levels separated by `/` hold letters, digits, `_` and `-`;
    /// no level is empty; and the path has at least one non-digit character.
    static func validPath(_ path: String) throws -> String {
        var trimmed = Substring(path.trimmingCharacters(in: .whitespacesAndNewlines))
        if trimmed.first == "#" { trimmed = trimmed.dropFirst() }
        let levels = trimmed.split(separator: "/", omittingEmptySubsequences: false)
        let levelsValid = levels.allSatisfy { level in
            !level.isEmpty && level.allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" }
        }
        guard levelsValid, trimmed.contains(where: { !$0.isNumber && $0 != "/" }) else {
            throw StoreError.invalidTag
        }
        return String(trimmed)
    }

    private static func requireTag(_ db: Database, id: String) throws {
        guard try Bool.fetchOne(db, sql: "SELECT EXISTS (SELECT 1 FROM tag WHERE id = ?)", arguments: [id]) == true
        else { throw StoreError.invalidTag }
    }

    /// The distinct ids, after checking that each names a note. An empty list or a missing note throws.
    private static func existingNotes(_ db: Database, _ noteIDs: [String]) throws -> [String] {
        let ids = Array(Set(noteIDs))
        guard !ids.isEmpty else { throw StoreError.invalidJournal }
        let found =
            try Int.fetchOne(
                db, sql: "SELECT count(*) FROM note WHERE id IN (\(placeholders(ids.count)))",
                arguments: StatementArguments(ids)) ?? 0
        guard found == ids.count else { throw StoreError.invalidJournal }
        return ids
    }

    private static func placeholders(_ count: Int) -> String {
        Array(repeating: "?", count: count).joined(separator: ", ")
    }

    private static func newID() -> String { UUID().uuidString.lowercased() }

    private static func ref(_ id: String) -> ChangeJournal.ObjectRef { .init(kind: "tag", id: id) }

    private static func tagsField(_ noteID: String, from: [String], to: [String]) throws -> ChangeJournal.Field {
        .init(
            objectID: noteID, name: "tags", beforeValue: try ChangeJournal.encodeTags(from),
            afterValue: try ChangeJournal.encodeTags(to))
    }
}
