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

/// The tag index. `note_tag` and `tag` rows are written by the note indexer from each note's front matter `tags`
/// and body `#tags` (add-notes-editor D13, `NoteGraph`); the tag actions are body edits the App commits with
/// `commitNotes`. Change sets from add-library-views' tag writes still undo through `ChangeJournal`.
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
}
