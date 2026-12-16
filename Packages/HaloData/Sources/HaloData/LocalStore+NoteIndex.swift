import Foundation
import GRDB
import HaloCore

extension LocalStore {
    /// Registers the body parser every body write calls (D6). The App registers HaloNotes' adapter after `open()`.
    /// With none, body writes skip the index and leave `indexed_at` NULL.
    public func setNoteIndexer(_ indexer: (any NoteIndexing)?) {
        noteIndexer = indexer
    }

    /// Resolved and unresolved links of the note, one row per occurrence, at `instant` (nil is now). A ghost target
    /// has a nil `targetNoteID`.
    public func outgoingLinks(noteID: String, asOf instant: Date? = nil) async throws -> [NoteLinkRow] {
        let stamp = instant.map(StoreTime.string(from:))
        return try await exclusive {
            try await self.read { db in
                try NoteGraph.links(db, noteID: noteID, asOf: stamp, incoming: false)
            }
        }
    }

    /// Links to the note from notes not in Trash, one row per occurrence, at `instant` (nil is now).
    public func backlinks(noteID: String, asOf instant: Date? = nil) async throws -> [NoteLinkRow] {
        let stamp = instant.map(StoreTime.string(from:))
        return try await exclusive {
            try await self.read { db in
                try NoteGraph.links(db, noteID: noteID, asOf: stamp, incoming: true)
            }
        }
    }

    /// Every property name in use with its library-wide type, ordered by name key.
    public func propertyTypes() async throws -> [PropertyTypeRow] {
        try await exclusive {
            try await self.read { db in
                try Row.fetchAll(db, sql: "SELECT name_key, name, type FROM property_type ORDER BY name_key").map {
                    row in
                    let raw: String = row["type"]
                    guard let type = StoredPropertyType(rawValue: raw) else { throw StoreError.invalidJournal }
                    return PropertyTypeRow(name: row["name"], nameKey: row["name_key"], type: type)
                }
            }
        }
    }

    /// Sets the type of a property name for the whole library as one change set (object kind `property`, field
    /// `type`), which `undoChangeSet` reverts. Returns nil when the name already has that type.
    @discardableResult
    public func setPropertyType(name: String, type: StoredPropertyType, at time: Date) async throws -> String? {
        let stamp = StoreTime.string(from: time)
        let key = TitleKey.make(name)
        return try await exclusive {
            try await self.writeNote { db in
                try ChangeJournal.setPropertyType(db, name: name, nameKey: key, type: type, createdAt: stamp)
            }
        }
    }

    /// Parses the stored body and rewrites the note's index rows. Writes no version and no change set. Does nothing
    /// when no indexer is registered. A second call on the same version writes no new edge.
    public func reindexNote(id: String) async throws {
        try await exclusive {
            guard let input = try await self.currentIndexInput(noteID: id) else { return }
            try await self.write { db in
                try NoteGraph.write(db, noteID: id, input: input, author: "system")
            }
        }
    }

    /// Notes never indexed (`indexed_at` NULL), oldest first, Trash included, for the launch backfill (D6).
    public func notesNeedingIndex(limit: Int) async throws -> [String] {
        try await exclusive {
            try await self.read { db in
                try String.fetchAll(
                    db,
                    sql: "SELECT id FROM note WHERE indexed_at IS NULL ORDER BY created_at, id LIMIT ?",
                    arguments: [limit])
            }
        }
    }

    /// Notes not in Trash, other than this one and those with a live edge to it, whose body FTS5 matches the note's
    /// title or one of its aliases as a phrase (D10). The caller keeps only whole-word hits outside code, links and
    /// front matter (`MentionFinder` in HaloNotes). Templates are left out.
    public func unlinkedMentionCandidates(noteID: String) async throws -> [MentionCandidate] {
        try await exclusive {
            try await self.read { db in
                guard
                    let title = try Row.fetchOne(db, sql: "SELECT title FROM note WHERE id = ?", arguments: [noteID])
                else { return [] }
                let titleText: String? = title["title"]
                var terms = [titleText ?? ""]
                terms += try String.fetchAll(
                    db, sql: "SELECT alias FROM note_alias WHERE note_id = ? ORDER BY alias_key", arguments: [noteID])
                var seen: Set<String> = []
                var result: [MentionCandidate] = []
                for term in terms {
                    guard let phrase = Self.ftsPhrase(term) else { continue }
                    let rows = try Row.fetchAll(
                        db,
                        sql: """
                            SELECT note.id, note.body, note.current_version_id FROM note
                            JOIN note_fts ON note.rowid = note_fts.rowid
                            WHERE note_fts MATCH ? AND note.trashed_at IS NULL AND note.is_template = 0
                              AND note.id != ?
                              AND NOT EXISTS (
                                SELECT 1 FROM edge
                                WHERE edge.src_key = 'note:' || note.id AND edge.dst_key = ?
                                  AND edge.expired_at IS NULL
                              )
                            ORDER BY note.created_at, note.id
                            """,
                        arguments: ["body : " + phrase, noteID, NoteGraph.noteKey(noteID)])
                    for row in rows {
                        let id: String = row["id"]
                        guard seen.insert(id).inserted else { continue }
                        result.append(
                            MentionCandidate(versionID: row["current_version_id"], noteID: id, body: row["body"]))
                    }
                }
                return result
            }
        }
    }

    /// An FTS5 phrase for `term`, or nil when it has no letter or digit to match.
    static func ftsPhrase(_ term: String) -> String? {
        guard term.unicodeScalars.contains(where: { CharacterSet.alphanumerics.contains($0) }) else { return nil }
        return "\"" + term.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }
}

extension ChangeJournal {
    /// The notes the given change sets touch.
    static func noteIDs(_ db: Database, changeSetIDs: [String]) throws -> [String] {
        guard !changeSetIDs.isEmpty else { return [] }
        return try String.fetchAll(
            db,
            sql: """
                SELECT DISTINCT object_id FROM change_field
                WHERE object_kind = 'note' AND change_set_id IN (\(NoteGraph.placeholders(changeSetIDs.count)))
                """,
            arguments: StatementArguments(changeSetIDs))
    }
}
