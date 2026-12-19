import Foundation
import GRDB

/// One note as the App's notes coordinator reads it before a write (add-notes-editor D15): its title, body, current
/// version (the `NoteEdit.expectedVersionID` of the write) and where it lives.
public struct NoteRecord: Sendable, Equatable {
    public var id: String
    /// The title as stored (nil when the note has none), which a `NoteEdit` that keeps the title passes back.
    public var title: String?
    public var body: String
    public var versionID: String?
    public var folderID: String?
    /// `YYYY-MM-DD` for a daily note.
    public var dailyDate: String?
    public var isTemplate: Bool
    public var isTrashed: Bool
    public var createdAt: Date
}

/// What a link to a note needs, read together when it is inserted (add-small-requests D3).
public struct NoteLinkTarget: Sendable, Equatable {
    public var title: String
    /// Whether the title leads back to this note. Another note can hold it in a library from before titles were unique.
    public var holdsTitle: Bool
    /// Third-party when the note was imported or its current version holds text from outside Halo.
    public var label: TaintLabel
}

extension LocalStore {
    /// Nil when the note is gone or in Trash.
    public func noteLinkTarget(id: String) async throws -> NoteLinkTarget? {
        try await exclusive {
            try await self.read { db in
                guard
                    let row = try Row.fetchOne(
                        db, sql: "SELECT title, current_version_id FROM note WHERE id = ? AND trashed_at IS NULL",
                        arguments: [id])
                else { return nil }
                let title: String? = row["title"]
                let versionID: String? = row["current_version_id"]
                let isImported =
                    try Bool.fetchOne(
                        db, sql: "SELECT EXISTS (SELECT 1 FROM source_item WHERE note_id = ?)", arguments: [id]) ?? true
                let isOwn = try versionID.map { try TaintRuns.load(db, versionID: $0).isEmpty } ?? false
                return NoteLinkTarget(
                    title: title ?? "", holdsTitle: try NoteTitles.noteID(db, key: NoteTitles.key(title)) == id,
                    label: isImported || !isOwn ? .thirdParty : .firstParty)
            }
        }
    }

    /// The note, Trash included, or nil when it is gone.
    public func noteRecord(id: String) async throws -> NoteRecord? {
        try await exclusive {
            try await self.read { db in
                guard
                    let row = try Row.fetchOne(
                        db,
                        sql: """
                            SELECT id, created_at, title, body, current_version_id, folder_id, daily_date,
                              is_template, trashed_at
                            FROM note WHERE id = ?
                            """,
                        arguments: [id])
                else { return nil }
                let stamp: String = row["created_at"]
                guard let createdAt = StoreTime.date(from: stamp) else { throw StoreError.fileSystem }
                let trashed: String? = row["trashed_at"]
                return NoteRecord(
                    id: row["id"], title: row["title"], body: row["body"], versionID: row["current_version_id"],
                    folderID: row["folder_id"], dailyDate: row["daily_date"], isTemplate: row["is_template"],
                    isTrashed: trashed != nil, createdAt: createdAt)
            }
        }
    }

    /// The tag paths the tag index holds for the note, by path key. The launch backfill compares them with the
    /// note's text (add-notes-editor D6, D13).
    public func noteTagPaths(id: String) async throws -> [String] {
        try await exclusive {
            try await self.read { db in
                try String.fetchAll(
                    db,
                    sql: """
                        SELECT tag.path FROM note_tag JOIN tag ON tag.id = note_tag.tag_id
                        WHERE note_tag.note_id = ? ORDER BY tag.path_key
                        """,
                    arguments: [id])
            }
        }
    }

    /// Notes not in Trash whose tag index holds `path` or, with `includingDescendants`, a path below it, oldest
    /// first. The library's tag actions edit their text (D13).
    public func noteIDs(taggedWith path: String, includingDescendants: Bool) async throws -> [String] {
        let key = Tags.key(path.hasPrefix("#") ? String(path.dropFirst()) : path)
        return try await exclusive {
            try await self.read { db in
                try String.fetchAll(
                    db,
                    sql: """
                        SELECT DISTINCT note.id FROM note
                        JOIN note_tag ON note_tag.note_id = note.id
                        JOIN tag ON tag.id = note_tag.tag_id
                        WHERE note.trashed_at IS NULL
                          AND (tag.path_key = ?1 OR (?2 AND substr(tag.path_key, 1, length(?1) + 1) = ?1 || '/'))
                        ORDER BY note.created_at, note.id
                        """,
                    arguments: [key, includingDescendants])
            }
        }
    }
}
