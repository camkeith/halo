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

/// Folder rows and note filing. Each write returns the id of its change set.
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
        try db.execute(
            sql: "INSERT INTO folder (id, parent_id, name, name_key, created_at) VALUES (?, ?, ?, ?, ?)",
            arguments: [newID(), parentID, name, key(name), createdAt])
        return newID()
    }

    static func rename(_ db: Database, id: String, name: String) throws -> String {
        let name = try validName(name)
        let parentID = try parent(db, of: id)
        try requireFreeName(db, name: name, parentID: parentID, except: id)
        try db.execute(
            sql: "UPDATE folder SET name = ?, name_key = ? WHERE id = ?", arguments: [name, key(name), id])
        return newID()
    }

    /// `parentID` nil moves the folder to the top level. A move into itself or a descendant throws.
    static func move(_ db: Database, id: String, parentID: String?) throws -> String {
        _ = try parent(db, of: id)
        try requireFolder(db, id: parentID)
        var ancestor = parentID
        while let current = ancestor {
            guard current != id else { throw StoreError.invalidFolder }
            ancestor = try parent(db, of: current)
        }
        guard let name = try String.fetchOne(db, sql: "SELECT name FROM folder WHERE id = ?", arguments: [id])
        else { throw StoreError.invalidFolder }
        try requireFreeName(db, name: name, parentID: parentID, except: id)
        try db.execute(sql: "UPDATE folder SET parent_id = ? WHERE id = ?", arguments: [parentID, id])
        return newID()
    }

    /// Moves every note in the folder, trashed ones included, and every child folder to the folder's parent, then
    /// deletes the folder. No note is trashed. A child whose name is taken in the parent throws and nothing moves.
    static func delete(_ db: Database, id: String) throws -> String {
        let parentID = try parent(db, of: id)
        let children = try Row.fetchAll(db, sql: "SELECT id, name FROM folder WHERE parent_id = ?", arguments: [id])
        for child in children {
            try requireFreeName(db, name: child["name"], parentID: parentID, except: child["id"])
        }
        try db.execute(sql: "UPDATE note SET folder_id = ? WHERE folder_id = ?", arguments: [parentID, id])
        try db.execute(sql: "UPDATE folder SET parent_id = ? WHERE parent_id = ?", arguments: [parentID, id])
        try db.execute(sql: "DELETE FROM folder WHERE id = ?", arguments: [id])
        return newID()
    }

    /// `folderID` nil files the notes at the top level. Every note must exist; trashed notes may be filed.
    static func file(_ db: Database, noteIDs: [String], folderID: String?) throws -> String {
        let ids = Array(Set(noteIDs))
        guard !ids.isEmpty else { throw StoreError.invalidJournal }
        try requireFolder(db, id: folderID)
        let found =
            try Int.fetchOne(
                db, sql: "SELECT count(*) FROM note WHERE id IN (\(placeholders(ids.count)))",
                arguments: StatementArguments(ids)) ?? 0
        guard found == ids.count else { throw StoreError.invalidJournal }
        var arguments: [(any DatabaseValueConvertible)?] = [folderID]
        arguments.append(contentsOf: ids)
        try db.execute(
            sql: "UPDATE note SET folder_id = ? WHERE id IN (\(placeholders(ids.count)))",
            arguments: StatementArguments(arguments))
        return newID()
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

    private static func requireFolder(_ db: Database, id: String?) throws {
        guard let id else { return }
        _ = try parent(db, of: id)
    }

    private static func requireFreeName(_ db: Database, name: String, parentID: String?, except id: String?) throws {
        let taken = try Bool.fetchOne(
            db,
            sql: """
                SELECT EXISTS (
                  SELECT 1 FROM folder
                  WHERE ifnull(parent_id, '') = ifnull(?, '') AND name_key = ? AND id IS NOT ?
                )
                """,
            arguments: [parentID, key(name), id])
        if taken == true { throw StoreError.invalidFolder }
    }

    private static func placeholders(_ count: Int) -> String {
        Array(repeating: "?", count: count).joined(separator: ", ")
    }

    private static func newID() -> String { UUID().uuidString.lowercased() }
}
