import Foundation
import GRDB
import HaloCore

/// One note's new title and body in a `commitNotes` write. `expectedVersionID` is the version the edit was made
/// against (`noteVersionID(id:)`); a note that moved since makes the whole write a `StoreError.conflict`.
public struct NoteEdit: Sendable, Equatable {
    public var id: String
    public var expectedVersionID: String?
    public var title: String?
    public var body: String
    /// Nil keeps unchanged taint and labels new units by author; an empty list claims first-party.
    public var runs: [TaintRun]?
    /// For Ask's edits, in place of `runs`: the label of what the edit adds.
    public var added: AgentWords?

    /// The words an edit by Ask puts into a note that has other text (add-agent-tools D7).
    public struct AgentWords: Sendable, Equatable {
        /// `.firstParty` only for words the owner said or approved, such as the new name in the links of a rename.
        public var label: TaintLabel
        /// The part of the new body that took the place of one passage, in UTF-16 units: all of it takes the label, also
        /// letters it shares with that passage, or the higher label the passage had. Nil labels only what the old text
        /// did not hold.
        public var range: Range<Int>?

        public init(label: TaintLabel, range: Range<Int>? = nil) {
            self.label = label
            self.range = range
        }
    }

    public init(
        id: String, expectedVersionID: String?, title: String?, body: String, runs: [TaintRun]? = nil,
        added: AgentWords? = nil
    ) {
        self.id = id
        self.expectedVersionID = expectedVersionID
        self.title = title
        self.body = body
        self.runs = runs
        self.added = added
    }
}

/// What an editor's save was made against (add-notes-editor D15): the note's version and title when the editor
/// last loaded, saved or reloaded it. `saveNote` writes only while the note is still there.
public struct NoteBase: Sendable, Equatable {
    public var versionID: String?
    public var title: String?

    public init(versionID: String?, title: String?) {
        self.versionID = versionID
        self.title = title
    }
}

/// What an editor's save left stored: the base the next save is made against, and the version's runs, which can be
/// higher than the editor sent where the save left a labelled line whole (`TaintRuns.editorStored`). The editor
/// shows these runs, so a raised label stays raised in its next save.
public struct SavedNote: Sendable, Equatable {
    public var base: NoteBase
    public var runs: [TaintRun]

    public init(base: NoteBase, runs: [TaintRun]) {
        self.base = base
        self.runs = runs
    }
}

/// What a `commitNotes` change set's message names. A note renders from its live title. A tag renders from its
/// live path (looked up after the write, so a renamed tag names its new path) with the number of notes changed.
public enum ChangeSubject: Sendable, Equatable {
    case note(id: String)
    case tag(path: String, count: Int)
}

extension LocalStore {
    /// Creates a note with one `created-note` change set. Throws `StoreError.titleTaken` when a note not in Trash
    /// holds the title under `TitleKey`. `runs` nil labels the body first-party for the owner and third-party for
    /// `agent`, which may not claim first-party text (`invalidJournal`). `folderID` files the note there
    /// (`invalidFolder` when no such folder). `dailyDate` is `YYYY-MM-DD`.
    @discardableResult
    public func createNote(
        title: String, body: String = "", runs: [TaintRun]? = nil, folderID: String? = nil,
        dailyDate: String? = nil, isTemplate: Bool = false, author: ChangeAuthor = .owner, at time: Date
    ) async throws -> String {
        let stamp = StoreTime.string(from: time)
        let body = body.nativeUTF8
        return try await exclusive {
            let input = self.noteIndexer?.index(title: title, body: body)
            return try await self.writeNote { db in
                let id = try ChangeJournal.createNote(
                    db, title: title, body: body, createdAt: stamp, runs: runs, folderID: folderID,
                    dailyDate: dailyDate, isTemplate: isTemplate, indexedAt: input == nil ? nil : stamp,
                    author: author)
                if let input { try NoteGraph.write(db, noteID: id, input: input, author: author.rawValue) }
                return id
            }
        }
    }

    /// Writes every edit as one change set with one Undo (add-notes-editor D15): titles, bodies and their
    /// versions, and each body's index, parsed before the write transaction (D6). Throws `StoreError.conflict`,
    /// writing nothing, when a note is no longer at its expected version, and `titleTaken` as `commitNote` does.
    /// `messageKey` is a notes key (`renamed-note`, `edited-note`, `inserted-template`, `added-block-id`, `linked-mention`,
    /// `dictated-to-today`, `restored-version`, `named-version`, `moved-tags-to-text`) with a note subject, or a
    /// library tag key (`tagged-notes`, `untagged-notes`, `renamed-tag`, `deleted-tag`) with a tag subject.
    @discardableResult
    public func commitNotes(
        _ edits: [NoteEdit], messageKey: String, refs subject: ChangeSubject, author: ChangeAuthor,
        turnID: String? = nil, at time: Date
    ) async throws -> String {
        switch subject {
        case .note:
            guard ChangeMessage.noteSubjectKeys.contains(messageKey) else { throw StoreError.invalidJournal }
        case .tag:
            guard ChangeMessage.tagSubjectKeys.contains(messageKey) else { throw StoreError.invalidJournal }
        }
        let stamp = StoreTime.string(from: time)
        let edits = edits.map { edit in
            var native = edit
            native.body = edit.body.nativeUTF8
            return native
        }
        return try await exclusive {
            let indexer = self.noteIndexer
            let inputs = edits.map { indexer?.index(title: $0.title ?? "", body: $0.body) }
            return try await self.writeNote { db in
                let fields = try ChangeJournal.applyEdits(
                    db, edits, author: author, createdAt: stamp, indexedAt: indexer == nil ? nil : stamp)
                for (edit, input) in zip(edits, inputs) {
                    if let input { try NoteGraph.write(db, noteID: edit.id, input: input, author: author.rawValue) }
                }
                return try ChangeJournal.record(
                    db, subject: subject, author: author, turnID: turnID, messageKey: messageKey, createdAt: stamp,
                    fields: fields)
            }
        }
    }

    /// An editor's save (add-notes-editor D15): one `edited-note` change set with the body and runs, written only
    /// while the note is still at `base`, its version and its title, byte for byte. A note that moved since (another
    /// save, a rename, a Halo write) throws `StoreError.conflict` with nothing written, so an editor never saves over
    /// text or a title it did not show. The title is kept. The owner's `runs` are the editor's label for every
    /// character it shows: they are stored as sent, raised on the lines the save left whole
    /// (`TaintRuns.editorStored`), and the save never fails for a label. When that leaves the note as it is, nothing
    /// is written and the current base comes back. Nil runs, or another author, label by the diff as `commitNote`
    /// (and an unchanged note throws `invalidJournal`). Returns the next base and the stored runs.
    @discardableResult
    public func saveNote(
        id: String, base: NoteBase, body: String, runs: [TaintRun]?, author: ChangeAuthor = .owner, at time: Date
    ) async throws -> SavedNote {
        let stamp = StoreTime.string(from: time)
        let body = body.nativeUTF8
        return try await exclusive {
            let input = self.noteIndexer?.index(title: base.title ?? "", body: body)
            return try await self.writeNote { db in
                guard
                    let row = try Row.fetchOne(
                        db, sql: "SELECT title, current_version_id FROM note WHERE id = ?", arguments: [id])
                else { throw StoreError.invalidJournal }
                let title: String? = row["title"]
                let version: String? = row["current_version_id"]
                guard version == base.versionID, title.map({ Array($0.utf8) }) == base.title.map({ Array($0.utf8) })
                else { throw StoreError.conflict }
                let indexedAt = input == nil ? nil : stamp
                let written: String?
                if author == .owner, let runs {
                    written = try ChangeJournal.commitEditorSave(
                        db, noteID: id, title: title, body: body, runs: runs, createdAt: stamp, indexedAt: indexedAt)
                } else {
                    written = try ChangeJournal.commit(
                        db, noteID: id, title: title, body: body, author: author, turnID: nil, runs: runs,
                        createdAt: stamp, indexedAt: indexedAt)
                }
                if written != nil, let input {
                    try NoteGraph.write(db, noteID: id, input: input, author: author.rawValue)
                }
                let next = try String.fetchOne(
                    db, sql: "SELECT current_version_id FROM note WHERE id = ?", arguments: [id])
                return SavedNote(
                    base: NoteBase(versionID: next, title: title), runs: try TaintRuns.load(db, versionID: next))
            }
        }
    }

    /// The note's current version id, for `NoteEdit.expectedVersionID`. Nil when the note is gone.
    public func noteVersionID(id: String) async throws -> String? {
        try await exclusive {
            try await self.read { db in
                try String.fetchOne(db, sql: "SELECT current_version_id FROM note WHERE id = ?", arguments: [id])
            }
        }
    }

    /// The daily note for `date` (`YYYY-MM-DD` in the local calendar) that is not in Trash, whatever its title now
    /// is (add-notes-editor D16).
    public func dailyNoteID(for date: String) async throws -> String? {
        try await exclusive {
            try await self.read { db in
                try String.fetchOne(
                    db, sql: "SELECT id FROM note WHERE daily_date = ? AND trashed_at IS NULL", arguments: [date])
            }
        }
    }

    /// Templates not in Trash, by title (add-notes-editor D16). Templates are left out of `libraryRows(.note)`,
    /// `searchLibrary` and `search(.note, ...)`.
    public func templates() async throws -> [LibraryRow] {
        try await exclusive {
            try await self.read { db in
                try Row.fetchAll(
                    db,
                    sql: """
                        SELECT id, created_at, title, folder_id FROM note
                        WHERE is_template = 1 AND trashed_at IS NULL
                        ORDER BY title_key, id
                        """
                )
                .map { row in
                    let stamp: String = row["created_at"]
                    guard let createdAt = StoreTime.date(from: stamp) else { throw StoreError.fileSystem }
                    let title: String? = row["title"]
                    return LibraryRow(
                        id: row["id"], createdAt: createdAt, title: title ?? "", folderID: row["folder_id"])
                }
            }
        }
    }

    /// The note not in Trash that holds this key (`TitleKey.make` of a title), or nil.
    public func noteID(forTitleKey key: String) async throws -> String? {
        try await exclusive {
            try await self.read { db in
                try NoteTitles.noteID(db, key: key)
            }
        }
    }

    /// "Untitled" when no note outside Trash holds it, otherwise the first free "Untitled n" from 2.
    public func nextUntitledTitle() async throws -> String {
        try await exclusive {
            try await self.read { db in
                try NoteTitles.available(db, title: NoteTitles.untitled, excluding: nil) ?? NoteTitles.untitled
            }
        }
    }
}
