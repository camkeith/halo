import Foundation
import GRDB
import HaloCore

/// Title keys and the unique-title rule (add-notes-editor D7). Titles are unique under `TitleKey` among notes not in
/// Trash. An empty key (no title) never collides. A trashed note reserves nothing.
enum NoteTitles {
    static let untitled = "Untitled"

    static func key(_ title: String?) -> String {
        TitleKey.make(title ?? "")
    }

    /// True when a note other than `noteID` that is not in Trash holds this key.
    static func isTaken(_ db: Database, key: String, excluding noteID: String?) throws -> Bool {
        guard !key.isEmpty else { return false }
        return try Bool.fetchOne(
            db,
            sql: """
                SELECT EXISTS (
                  SELECT 1 FROM note WHERE title_key = ? AND trashed_at IS NULL AND id IS NOT ?
                )
                """,
            arguments: [key, noteID]) ?? false
    }

    static func requireFree(_ db: Database, title: String?, excluding noteID: String?) throws {
        if try isTaken(db, key: key(title), excluding: noteID) { throw StoreError.titleTaken }
    }

    /// `title` when it is free, otherwise the first free of "title 2", "title 3", and so on.
    static func available(_ db: Database, title: String?, excluding noteID: String?) throws -> String? {
        guard let title, try isTaken(db, key: key(title), excluding: noteID) else { return title }
        var number = 2
        while try isTaken(db, key: key("\(title) \(number)"), excluding: noteID) {
            number += 1
        }
        return "\(title) \(number)"
    }

    /// The live note holding this key, the oldest when an older library holds it twice.
    static func noteID(_ db: Database, key: String) throws -> String? {
        guard !key.isEmpty else { return nil }
        return try String.fetchOne(
            db,
            sql: """
                SELECT id FROM note WHERE title_key = ? AND trashed_at IS NULL
                ORDER BY created_at, id LIMIT 1
                """,
            arguments: [key])
    }

    /// Fills `title_key` for rows written before it existed. A row with no title gets the empty key.
    static func fillMissingKeys(_ db: Database) throws {
        let rows = try Row.fetchAll(db, sql: "SELECT id, title FROM note WHERE title_key IS NULL")
        for row in rows {
            let id: String = row["id"]
            let title: String? = row["title"]
            try db.execute(sql: "UPDATE note SET title_key = ? WHERE id = ?", arguments: [key(title), id])
        }
    }
}
