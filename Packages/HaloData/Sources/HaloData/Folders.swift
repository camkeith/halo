import Foundation
import GRDB

/// One folder for the sidebar tree. `noteCount` counts the notes filed directly in it, not trashed ones.
public struct FolderRow: Equatable, Sendable {
    public let id: String
    public let parentID: String?
    public let name: String
    public let noteCount: Int

    public init(id: String, parentID: String?, name: String, noteCount: Int) {
        self.id = id
        self.parentID = parentID
        self.name = name
        self.noteCount = noteCount
    }
}

/// Folder rows and note filing. Each write is one owner change set over every folder and note it touched, and
/// returns that set's id.
enum Folders {
    static let maxNameLength = 120

    static func all(_ db: Database) throws -> [FolderRow] {
        let rows = try Row.fetchAll(
            db,
            sql: """
                SELECT folder.id, folder.parent_id, folder.name,
                  (SELECT count(*) FROM note WHERE note.folder_id = folder.id AND note.trashed_at IS NULL) AS notes
                FROM folder
                ORDER BY folder.name_key, folder.id
                """)
        return rows.map { row in
            FolderRow(id: row["id"], parentID: row["parent_id"], name: row["name"], noteCount: row["notes"])
        }
    }

    static func create(_ db: Database, name: String, parentID: String?, createdAt: String) throws -> String {
        let name = try validName(name)
        try requireFolder(db, id: parentID)
        try requireFreeName(db, name: name, parentID: parentID, except: nil)
        let id = newID()
        try db.execute(
            sql: "INSERT INTO folder (id, parent_id, name, name_key, created_at) VALUES (?, ?, ?, ?, ?)",
            arguments: [id, parentID, name, key(name), createdAt])
        return try ChangeJournal.recordOrganization(
            db, messageKey: "created-folder", subject: ref(id), count: 0,
            fields: [field(id, "name", nil, name), field(id, "parent", nil, parentID)], createdAt: createdAt)
    }

    static func resolveImportPath(_ db: Database, components: [String], createdAt: String) throws -> String? {
        var parent: String?
        for component in components {
            let name = try validName(component)
            func existing() throws -> String? {
                try String.fetchOne(
                    db, sql: "SELECT id FROM folder WHERE parent_id IS ? AND name_key = ?",
                    arguments: [parent, key(name)])
            }
            if let id = try existing() {
                parent = id
            } else {
                _ = try create(db, name: name, parentID: parent, createdAt: createdAt)
                guard let id = try existing() else { throw StoreError.invalidFolder }
                parent = id
            }
        }
        return parent
    }

    static func rename(_ db: Database, id: String, name: String, createdAt: String) throws -> String {
        let name = try validName(name)
        let parentID = try parent(db, of: id)
        try requireFreeName(db, name: name, parentID: parentID, except: id)
        let previous = try String.fetchOne(db, sql: "SELECT name FROM folder WHERE id = ?", arguments: [id])
        try db.execute(
            sql: "UPDATE folder SET name = ?, name_key = ? WHERE id = ?", arguments: [name, key(name), id])
        return try ChangeJournal.recordOrganization(
            db, messageKey: "renamed-folder", subject: ref(id), count: 0,
            fields: [field(id, "name", previous, name)], createdAt: createdAt)
    }

    /// Moves every note in the folder, trashed ones included, and every child folder to the folder's parent, then
    /// deletes the folder. No note is trashed. A child whose name another folder in the parent has throws and nothing
    /// moves; the folder being deleted does not count, so `Work/Work` collapses into one `Work`.
    static func delete(_ db: Database, id: String, createdAt: String) throws -> String {
        let parentID = try parent(db, of: id)
        let name = try String.fetchOne(db, sql: "SELECT name FROM folder WHERE id = ?", arguments: [id])
        // Frees the folder's own name before its children move up. `/` never appears in a valid name, so the interim
        // key cannot collide with a real one; a throw rolls the whole write back.
        try db.execute(sql: "UPDATE folder SET name_key = '/' || id WHERE id = ?", arguments: [id])
        let children = try Row.fetchAll(db, sql: "SELECT id, name FROM folder WHERE parent_id = ?", arguments: [id])
        for child in children {
            try requireFreeName(db, name: child["name"], parentID: parentID, except: child["id"])
        }
        let notes = try String.fetchAll(db, sql: "SELECT id FROM note WHERE folder_id = ?", arguments: [id])
        var fields = [field(id, "name", name, nil), field(id, "parent", parentID, nil)]
        for child in children {
            fields.append(field(child["id"], "parent", id, parentID))
        }
        for note in notes {
            fields.append(ChangeJournal.Field(objectID: note, name: "folder", beforeValue: id, afterValue: parentID))
        }
        try db.execute(sql: "UPDATE note SET folder_id = ? WHERE folder_id = ?", arguments: [parentID, id])
        try db.execute(sql: "UPDATE folder SET parent_id = ? WHERE parent_id = ?", arguments: [parentID, id])
        try db.execute(sql: "DELETE FROM folder WHERE id = ?", arguments: [id])
        return try ChangeJournal.recordOrganization(
            db, messageKey: "deleted-folder", subject: ref(id), count: notes.count, fields: fields,
            createdAt: createdAt)
    }

    /// `folderID` nil files the notes at the top level. Every note must exist; trashed notes may be filed. Returns nil,
    /// recording nothing, when every note is already there.
    static func file(_ db: Database, noteIDs: [String], folderID: String?, createdAt: String) throws -> String? {
        let ids = Array(Set(noteIDs))
        guard !ids.isEmpty else { throw StoreError.invalidJournal }
        try requireFolder(db, id: folderID)
        let rows = try Row.fetchAll(
            db, sql: "SELECT id, folder_id FROM note WHERE id IN (\(placeholders(ids.count)))",
            arguments: StatementArguments(ids))
        guard rows.count == ids.count else { throw StoreError.invalidJournal }
        var fields: [ChangeJournal.Field] = []
        for row in rows {
            let previous: String? = row["folder_id"]
            guard previous != folderID else { continue }
            fields.append(
                ChangeJournal.Field(objectID: row["id"], name: "folder", beforeValue: previous, afterValue: folderID))
        }
        guard !fields.isEmpty else { return nil }
        var arguments: [(any DatabaseValueConvertible)?] = [folderID]
        arguments.append(contentsOf: ids)
        try db.execute(
            sql: "UPDATE note SET folder_id = ? WHERE id IN (\(placeholders(ids.count)))",
            arguments: StatementArguments(arguments))
        return try ChangeJournal.recordOrganization(
            db, messageKey: "filed-notes", subject: folderID.map(ref), count: ids.count, fields: fields,
            createdAt: createdAt)
    }

    /// True when another folder under `parentID` has this name in any case.
    static func nameTaken(_ db: Database, name: String, parentID: String?, except id: String?) throws -> Bool {
        try Bool.fetchOne(
            db,
            sql: """
                SELECT EXISTS (
                  SELECT 1 FROM folder
                  WHERE ifnull(parent_id, '') = ifnull(?, '') AND name_key = ? AND id IS NOT ?
                )
                """,
            arguments: [parentID, key(name), id]) == true
    }

    /// True when `parentID` is the folder itself or one of its descendants.
    static func wouldCycle(_ db: Database, id: String, parentID: String?) throws -> Bool {
        var ancestor = parentID
        while let current = ancestor {
            if current == id { return true }
            ancestor = try parent(db, of: current)
        }
        return false
    }

    /// The case-folded key that makes sibling names unique. SQLite `NOCASE` folds ASCII only.
    static func key(_ name: String) -> String {
        name.folding(options: [.caseInsensitive], locale: nil)
    }

    /// Trimmed, not empty, at most 120 characters, and no `/`.
    static func validName(_ name: String) throws -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= maxNameLength, !trimmed.contains("/") else {
            throw StoreError.invalidFolder
        }
        return trimmed
    }

    private static func parent(_ db: Database, of id: String) throws -> String? {
        guard let row = try Row.fetchOne(db, sql: "SELECT parent_id FROM folder WHERE id = ?", arguments: [id])
        else { throw StoreError.invalidFolder }
        return row["parent_id"]
    }

    /// Throws `invalidFolder` unless `id` is nil or names a folder.
    static func requireFolder(_ db: Database, id: String?) throws {
        guard let id else { return }
        _ = try parent(db, of: id)
    }

    private static func requireFreeName(_ db: Database, name: String, parentID: String?, except id: String?) throws {
        if try nameTaken(db, name: name, parentID: parentID, except: id) { throw StoreError.invalidFolder }
    }

    private static func placeholders(_ count: Int) -> String {
        Array(repeating: "?", count: count).joined(separator: ", ")
    }

    private static func newID() -> String { UUID().uuidString.lowercased() }

    private static func ref(_ id: String) -> ChangeJournal.ObjectRef { .init(kind: "folder", id: id) }

    private static func field(_ id: String, _ name: String, _ before: String?, _ after: String?)
        -> ChangeJournal.Field
    {
        .init(kind: "folder", objectID: id, name: name, beforeValue: before, afterValue: after)
    }
}
