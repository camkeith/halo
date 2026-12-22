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

/// What one undo did. `keptFields` names each field that was left as it is (`title`, `body`, `trashed_at`, ...).
/// A kept title is not copied into the recorded change set.
public struct UndoResult: Sendable, Equatable {
    public var changeSetID: String
    public var state: UndoState
    public var keptFields: [String]
    /// The owner `undone` row this call inserted. Nil when the original set was not available.
    public var recordedChangeSetID: String?
    var isChatTombstone = false
}

extension UndoResult {
    /// For the App's tests.
    public init(changeSetID: String, state: UndoState, keptFields: [String], recordedChangeSetID: String?) {
        self.changeSetID = changeSetID
        self.state = state
        self.keptFields = keptFields
        self.recordedChangeSetID = recordedChangeSetID
    }
}

/// Change sets, field rows, and the sentences rendered from a template key plus the live title.
enum ChangeJournal {
    private static let pinMonths = 12

    /// Inserts the note, an empty undo base, the body version, and one `created-note` change set.
    /// Throws `titleTaken` when a note not in Trash holds the title. `runs` nil labels the body first-party. A
    /// `folderID` that names no folder throws `invalidFolder`. A `dailyDate` (`YYYY-MM-DD`) held by a note not in
    /// Trash throws `dailyNoteExists`; one held by a trashed note is released from it, so the trashed note becomes an
    /// ordinary note (add-notes-editor D16).
    static func createNote(
        _ db: Database, title: String?, body: String, createdAt: String, runs: [TaintRun]? = nil,
        folderID: String? = nil, dailyDate: String? = nil, isTemplate: Bool = false, indexedAt: String? = nil,
        noteID: String = LocalStore.newID(), author: ChangeAuthor = .owner
    ) throws -> String {
        try NoteTitles.requireFree(db, title: title, excluding: nil)
        try Folders.requireFolder(db, id: folderID)
        if let dailyDate {
            guard dailyDate.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil
            else { throw StoreError.invalidJournal }
            let holder = try Row.fetchOne(
                db, sql: "SELECT trashed_at FROM note WHERE daily_date = ?", arguments: [dailyDate])
            if let holder {
                let trashedAt: String? = holder["trashed_at"]
                guard trashedAt != nil else { throw StoreError.dailyNoteExists }
                try db.execute(sql: "UPDATE note SET daily_date = NULL WHERE daily_date = ?", arguments: [dailyDate])
            }
        }
        // The owner's text without runs is first-party. Halo's never is (add-agent-tools D7).
        let taint =
            runs == nil && author == .owner
            ? "[]"
            : TaintRuns.encode(
                try TaintRuns.stored(
                    previousBody: "", previousRuns: [], nextBody: body, claimed: runs, author: author))
        try db.execute(
            sql: """
                INSERT INTO note (
                  id, created_at, title, body, title_key, folder_id, daily_date, is_template, indexed_at
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
                """,
            arguments: [
                noteID, createdAt, title, body, NoteTitles.key(title), folderID, dailyDate, isTemplate ? 1 : 0,
                indexedAt,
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
        var fields = [Field(objectID: noteID, name: "body", beforeVersionID: beforeID, afterVersionID: afterID)]
        if title != nil {
            fields.append(Field(objectID: noteID, name: "title", beforeValue: nil, afterValue: title))
        }
        _ = try insertSet(
            db,
            refs: noteRefs(noteID),
            author: author,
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
        let fields = try applyEdit(
            db, noteID: noteID, title: title, body: body, author: author, runs: runs, createdAt: createdAt,
            indexedAt: indexedAt)
        guard !fields.isEmpty else { throw StoreError.invalidJournal }
        return try insertSet(
            db,
            refs: noteRefs(noteID),
            author: author,
            turnID: turnID,
            messageKey: "edited-note",
            createdAt: createdAt,
            fields: fields
        )
    }

    /// The owner's editor save (`LocalStore.saveNote` with runs): one `edited-note` set with the labels the editor
    /// sends, raised on the lines the save left whole (`TaintRuns.editorStored`). Nil, with nothing written, when
    /// that leaves the note as it is (the owner typed the same letters over a labelled line, which keeps its label).
    static func commitEditorSave(
        _ db: Database, noteID: String, title: String?, body: String, runs: [TaintRun], createdAt: String,
        indexedAt: String?
    ) throws -> String? {
        let fields = try applyEdit(
            db, noteID: noteID, title: title, body: body, author: .owner, runs: runs, createdAt: createdAt,
            indexedAt: indexedAt, editorLabels: true)
        guard !fields.isEmpty else { return nil }
        return try insertSet(
            db,
            refs: noteRefs(noteID),
            author: .owner,
            turnID: nil,
            messageKey: "edited-note",
            createdAt: createdAt,
            fields: fields
        )
    }

    /// Several notes' titles and bodies as one change set and one Undo (add-notes-editor D15). Every note must
    /// still be at its expected version, or `StoreError.conflict` is thrown before anything is written. Returns the
    /// fields to record; the caller indexes the bodies and records the set with `record`.
    /// With a restored version ID, preserve that version's exact runs and imported link decisions.
    static func applyEdits(
        _ db: Database, _ edits: [NoteEdit], author: ChangeAuthor, createdAt: String, indexedAt: String?,
        restoringVersionID: String? = nil
    ) throws -> [Field] {
        guard !edits.isEmpty, Set(edits.map(\.id)).count == edits.count else { throw StoreError.invalidJournal }
        for edit in edits {
            guard
                let row = try Row.fetchOne(
                    db, sql: "SELECT current_version_id FROM note WHERE id = ?", arguments: [edit.id])
            else { throw StoreError.invalidJournal }
            let current: String? = row["current_version_id"]
            guard current == edit.expectedVersionID else { throw StoreError.conflict }
        }
        var fields: [Field] = []
        for edit in edits {
            fields += try applyEdit(
                db, noteID: edit.id, title: edit.title, body: edit.body, author: author, runs: edit.runs,
                added: edit.added, createdAt: createdAt, indexedAt: indexedAt, restoringVersionID: restoringVersionID)
        }
        guard !fields.isEmpty else { throw StoreError.invalidJournal }
        return fields
    }

    /// Records one change set over `fields` with the message `subject` names.
    static func record(
        _ db: Database, subject: ChangeSubject, author: ChangeAuthor, turnID: String?, messageKey: String,
        createdAt: String, fields: [Field]
    ) throws -> String {
        let refs: String
        switch subject {
        case .note(let id):
            refs = noteRefs(id)
        case .tag(let path, let count):
            let id = try String.fetchOne(db, sql: "SELECT id FROM tag WHERE path_key = ?", arguments: [Tags.key(path)])
            refs = try objectRefs(id.map { [ObjectRef(kind: "tag", id: $0)] } ?? [], count: count)
        }
        return try insertSet(
            db, refs: refs, author: author, turnID: turnID, messageKey: messageKey, createdAt: createdAt,
            fields: fields)
    }

    /// Writes one note's title and body, with a new version when the body or its taint changed, and returns the
    /// fields to record: none when nothing changed. `indexedAt` is stored with the row update.
    private static func applyEdit(
        _ db: Database, noteID: String, title: String?, body: String, author: ChangeAuthor, runs: [TaintRun]?,
        added: NoteEdit.AgentWords? = nil, createdAt: String, indexedAt: String?, restoringVersionID: String? = nil,
        editorLabels: Bool = false
    ) throws -> [Field] {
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
        // Swift String equality treats different Unicode normalizations as equal; note bodies keep their bytes.
        let bodyChanged = !currentBody.utf8.elementsEqual(body.utf8)
        let previousRuns = try TaintRuns.load(db, versionID: currentVersion)
        let nextRuns: [TaintRun]
        if restoringVersionID != nil {
            // A restored version's own stored runs (D14), checked against its text, not merged with the current ones.
            _ = try TaintRuns.labels(for: body, runs: runs ?? [])
            nextRuns = runs ?? []
        } else if editorLabels, author == .owner, let runs {
            // The owner's editor save keeps the labels the editor sends, raised on the lines it left whole. The
            // character matcher would pair a deleted labelled line's first characters with a line the owner typed
            // that starts the same way, and then refuse the save or put the label on the owner's words.
            nextRuns = try TaintRuns.editorStored(
                previousBody: currentBody, previousRuns: previousRuns, nextBody: body, sent: runs)
        } else {
            nextRuns = try TaintRuns.stored(
                previousBody: currentBody,
                previousRuns: previousRuns,
                nextBody: body,
                claimed: runs,
                added: added,
                author: author,
                preservingClippedLines: try bodyChanged && !previousRuns.isEmpty
                    && VaultImportProvenance.isClipping(db, noteID: noteID)
            )
        }
        let taintChanged = nextRuns != previousRuns
        guard titleChanged || bodyChanged || taintChanged else { return [] }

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
            try VaultImportProvenance.carry(
                db, noteID: noteID, from: restoringVersionID ?? currentVersion,
                oldBody: restoringVersionID == nil ? currentBody : body, to: afterID, newBody: body)
            fields.append(
                Field(objectID: noteID, name: "body", beforeVersionID: beforeID, afterVersionID: afterID)
            )
        }
        if titleChanged {
            fields.append(Field(objectID: noteID, name: "title", beforeValue: currentTitle, afterValue: title))
        }
        if titleChanged || bodyChanged {
            try db.execute(
                sql: "UPDATE note SET title = ?, title_key = ?, body = ?, indexed_at = ? WHERE id = ?",
                arguments: [title, NoteTitles.key(title), body, indexedAt, noteID]
            )
        }
        return fields
    }

    /// Owner clear of one span, including characters the text diff did not change. An agent writes nothing.
    static func markOwn(
        _ db: Database, noteID: String, start: Int, end: Int, author: ChangeAuthor, createdAt: String
    ) throws -> String {
        guard author == .owner, try !VaultImportProvenance.isClipping(db, noteID: noteID) else {
            throw StoreError.invalidJournal
        }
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
        try VaultImportProvenance.carry(
            db, noteID: noteID, from: currentVersion, oldBody: body, to: afterID, newBody: body)
        return try insertSet(
            db,
            refs: noteRefs(noteID),
            author: .owner,
            turnID: nil,
            messageKey: "marked-own",
            createdAt: createdAt,
            fields: [Field(objectID: noteID, name: "body", beforeVersionID: currentVersion, afterVersionID: afterID)]
        )
    }

    /// Sets `trashed_at` and writes an owner `trashed-note` set. Versions stay.
    @discardableResult
    static func trash(_ db: Database, noteID: String, createdAt: String) throws -> String {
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
        return try insertSet(
            db,
            refs: noteRefs(noteID),
            author: .owner,
            turnID: nil,
            messageKey: "trashed-note",
            createdAt: createdAt,
            fields: [Field(objectID: noteID, name: "trashed_at", beforeValue: nil, afterValue: createdAt)]
        )
    }

    /// Clears `trashed_at` and writes an owner `restored-note` set. A missing note is not inserted.
    /// When a note not in Trash now holds the title, " 2" (then " 3") is appended in the same set.
    @discardableResult
    static func restore(_ db: Database, noteID: String, createdAt: String) throws -> String {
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
        var fields = [Field(objectID: noteID, name: "trashed_at", beforeValue: existing, afterValue: nil)]
        if restoredTitle != title {
            fields.append(Field(objectID: noteID, name: "title", beforeValue: title, afterValue: restoredTitle))
        }
        return try insertSet(
            db,
            refs: noteRefs(noteID),
            author: .owner,
            turnID: nil,
            messageKey: "restored-note",
            createdAt: createdAt,
            fields: fields
        )
    }

    /// Sets `trashed_at` on every listed dictation that is settled (not `recording`) and not in Trash yet, in one
    /// owner `trashed-dictations` set whose refs hold the count only (add-trash-everywhere D2). Nil, with nothing
    /// written, when no dictation changed. Text and audio stay.
    static func trashDictations(_ db: Database, ids: [String], createdAt: String) throws -> (setID: String, count: Int)?
    {
        var fields: [Field] = []
        var seen: Set<String> = []
        for id in ids where seen.insert(id).inserted {
            guard
                let row = try Row.fetchOne(
                    db, sql: "SELECT state, trashed_at FROM dictation WHERE id = ?", arguments: [id])
            else { continue }
            let state: String = row["state"]
            let existing: String? = row["trashed_at"]
            guard state != "recording", existing == nil else { continue }
            try db.execute(sql: "UPDATE dictation SET trashed_at = ? WHERE id = ?", arguments: [createdAt, id])
            fields.append(Field(kind: "dictation", objectID: id, name: "trashed_at", afterValue: createdAt))
        }
        guard !fields.isEmpty else { return nil }
        try LearnedSources.follow(db, dictationIDs: fields.map(\.objectID), at: createdAt)
        let setID = try insertSet(
            db, refs: objectRefs([], count: fields.count), author: .owner, turnID: nil,
            messageKey: "trashed-dictations", createdAt: createdAt, fields: fields)
        return (setID, fields.count)
    }

    /// Clears `trashed_at` on every listed dictation in Trash, in one owner `restored-dictations` set. Nil when none
    /// was in Trash.
    static func restoreDictations(_ db: Database, ids: [String], createdAt: String) throws -> (
        setID: String, count: Int
    )? {
        var fields: [Field] = []
        var seen: Set<String> = []
        for id in ids where seen.insert(id).inserted {
            guard
                let existing = try String.fetchOne(
                    db, sql: "SELECT trashed_at FROM dictation WHERE id = ? AND trashed_at IS NOT NULL",
                    arguments: [id])
            else { continue }
            try db.execute(sql: "UPDATE dictation SET trashed_at = NULL WHERE id = ?", arguments: [id])
            fields.append(Field(kind: "dictation", objectID: id, name: "trashed_at", beforeValue: existing))
        }
        guard !fields.isEmpty else { return nil }
        try LearnedSources.follow(db, dictationIDs: fields.map(\.objectID), at: createdAt)
        let setID = try insertSet(
            db, refs: objectRefs([], count: fields.count), author: .owner, turnID: nil,
            messageKey: "restored-dictations", createdAt: createdAt, fields: fields)
        return (setID, fields.count)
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
        try purgeNotes(db, noteIDs: [noteID], handlers: handlers)
    }

    static func purgeNotes(_ db: Database, noteIDs: [String], handlers: [any DerivedDataHandler]) throws {
        guard !noteIDs.isEmpty else { return }
        try MemorySources.willRemove(db, .notes(noteIDs))
        let doomed = Set(noteIDs)
        var touchedAttachments = Set<String>()
        let hasSourceOccurrences = try db.tableExists("source_occurrence")
        for noteID in noteIDs {
            touchedAttachments.formUnion(try NoteGraph.referencedAttachments(db, noteID: noteID))
            try NoteGraph.rehomeAttachments(db, noteID: noteID, excluding: doomed)
        }
        for noteID in noteIDs {
            if hasSourceOccurrences {
                try db.execute(
                    sql: "UPDATE source_occurrence SET pending_note_id = NULL WHERE pending_note_id = ?",
                    arguments: [noteID])
            }
            try walk(db, event: .purge, noteID: noteID, handlers: handlers)
            // The versions are gone first (`JournalDerivedData`). No purge path may DELETE a note row before its
            // versions: the row's cascade drops its retrieval chunks while the versions still exist, and v47's chunk
            // trigger would then keep a reply with a running step that read them (add-agent-tools D7).
            try db.execute(sql: "DELETE FROM note WHERE id = ?", arguments: [noteID])
        }
        try NoteGraph.deleteUnusedAttachments(db, ids: touchedAttachments)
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
        try MemorySources.dropPlaces(db)
    }

    private static func walk(
        _ db: Database, event: DerivedDataEvent, noteID: String, handlers: [any DerivedDataHandler]
    ) throws {
        for handler in handlers {
            try handler.apply(event: event, noteID: noteID, db: db)
        }
    }

    /// Undo of a tombstoned set skips. Version ids are not the body text. Names of removed versions are cleared.
    static func tombstoneRemovedVersions(_ db: Database, versionIDs: [String]) throws {
        guard !versionIDs.isEmpty else { return }
        let marks = Array(repeating: "?", count: versionIDs.count).joined(separator: ", ")
        try db.execute(
            sql: """
                UPDATE change_set
                SET undo_state = 'tombstone'
                WHERE id IN (
                  SELECT change_set_id FROM change_field
                  WHERE field_name IN ('body', 'version_name')
                    AND (
                      before_version_id IN (\(marks))
                      OR after_version_id IN (\(marks))
                    )
                )
                """,
            arguments: StatementArguments(versionIDs + versionIDs)
        )
        // A removed version's name goes with it (add-notes-editor D14).
        try db.execute(
            sql: """
                UPDATE change_field SET before_value = NULL, after_value = NULL
                WHERE field_name = 'version_name' AND after_version_id IN (\(marks))
                """,
            arguments: StatementArguments(versionIDs))
    }

    /// Reverts one change set. `expired`, `tombstone`, and `undone` write nothing and return that state.
    /// Fields are grouped by object. `title` and `body` merge against the note's versions. Every other field is
    /// reverted only while its current value is the value the change wrote; otherwise it is kept and reported.
    /// The recorded `undone` set covers the same objects, so undoing it is Redo. A note that ends outside Trash keeps
    /// titles unique, as a restore does. `indexedAt` is stored with each reverted note's row update. `again` also
    /// reverts an undone graph edit whose result stands once more, because undoing a later edit restored it.
    static func undo(
        _ db: Database, changeSetID: String, createdAt: String, indexedAt: String? = nil, includesAsk: Bool = false,
        graphCreatedAt: String? = nil, again: Bool = false, keeping: Set<String> = []
    ) throws
        -> UndoResult
    {
        guard
            let row = try Row.fetchOne(
                db, sql: "SELECT undo_state, message_refs FROM change_set WHERE id = ?", arguments: [changeSetID])
        else { throw StoreError.invalidJournal }
        let raw: String = row["undo_state"]
        let refs: String = row["message_refs"]
        let objects = try? JSONDecoder().decode([ObjectRef].self, from: Data(refs.utf8))
        let isChatSet = objects?.contains { $0.kind == AskJournal.objectKind } == true
        if isChatSet && !includesAsk { throw StoreError.invalidChat }
        guard let state = UndoState(rawValue: raw) else { throw StoreError.invalidJournal }
        guard state == .available || (again && state == .undone) else {
            if state == .undone, objects?.contains(where: { $0.kind == GraphBundleJournal.objectKind }) == true,
                let merge = try GraphBundleJournal.standing(db, for: changeSetID)
            {
                return try GraphBundleJournal.undo(
                    db, set: merge, createdAt: createdAt, graphCreatedAt: graphCreatedAt)
            }
            // Chat sets and their inverse sets retain typed refs after the purge clears their field values.
            return UndoResult(
                changeSetID: changeSetID, state: state, keptFields: [], recordedChangeSetID: nil,
                isChatTombstone: state == .tombstone && isChatSet)
        }
        if objects?.contains(where: { $0.kind == MemoryJournal.objectKind }) == true {
            return try MemoryJournal.undo(db, changeSetID: changeSetID)
        }
        if objects?.contains(where: { $0.kind == GraphPinJournal.objectKind }) == true {
            return try GraphPinJournal.undo(db, set: changeSetID, stamp: createdAt)
        }
        if objects?.contains(where: { $0.kind == GraphNamedViewJournal.objectKind }) == true {
            return try GraphNamedViewJournal.undo(db, set: changeSetID, stamp: createdAt)
        }
        if objects?.contains(where: { $0.kind == GraphBundleJournal.objectKind }) == true {
            return try GraphBundleJournal.undo(
                db, set: changeSetID, createdAt: createdAt, graphCreatedAt: graphCreatedAt)
        }
        if objects?.contains(where: { $0.kind == GraphSuggestionJournal.objectKind }) == true {
            return try GraphSuggestionJournal.undo(db, set: changeSetID, stamp: createdAt)
        }
        let relationship = objects?.contains { $0.kind == GraphRelationshipJournal.objectKind } == true
        let inbox = objects?.contains { $0.kind == GraphInboxJournal.objectKind } == true
        let alias = objects?.contains { $0.kind == GraphAliasJournal.objectKind } == true
        if inbox || alias || relationship
            || objects?.contains(where: { $0.kind == GraphIdentityJournal.objectKind }) == true
        {
            guard
                let stamp = graphCreatedAt
                    ?? StoreTime.date(from: createdAt).map({
                        StoreTime.retrievalStamp(from: $0)
                    })
            else { throw StoreError.invalidJournal }
            if inbox { return try GraphInboxJournal.undo(db, set: changeSetID, stamp: stamp) }
            if alias { return try GraphAliasJournal.undo(db, set: changeSetID, stamp: stamp) }
            if relationship { return try GraphRelationshipJournal.undo(db, set: changeSetID, stamp: stamp) }
            return try GraphIdentityJournal.undo(db, set: changeSetID, stamp: stamp)
        }
        if try MeetingJournal.isMeetingSet(db, changeSetID: changeSetID) {
            return try MeetingJournal.undo(db, changeSetID: changeSetID, createdAt: createdAt)
        }
        if try MeetingSummaryJournal.isSummarySet(db, changeSetID: changeSetID) {
            return try MeetingSummaryJournal.undo(db, changeSetID: changeSetID, createdAt: createdAt)
        }
        if try MeetingSpeakerJournal.isSpeakerSet(db, changeSetID: changeSetID) {
            return try MeetingSpeakerJournal.undo(db, changeSetID: changeSetID, createdAt: createdAt)
        }
        if try PersonalizationJournal.isPersonalization(db, changeSetID: changeSetID) {
            let kept = try PersonalizationJournal.revert(db, changeSetID: changeSetID, at: createdAt)
            try db.execute(
                sql: "UPDATE change_set SET undo_state = 'undone' WHERE id = ?", arguments: [changeSetID])
            return UndoResult(changeSetID: changeSetID, state: .undone, keptFields: kept, recordedChangeSetID: nil)
        }
        let fields = try storedFields(db, changeSetID: changeSetID).filter { !keeping.contains($0.name) }
        guard !fields.isEmpty else { throw StoreError.invalidJournal }
        if fields.allSatisfy({ $0.kind == "property" }) {
            return try undoProperty(db, changeSetID: changeSetID, fields: fields, createdAt: createdAt)
        }
        var groups: [(kind: String, id: String, fields: [Field])] = []
        for field in fields {
            if let index = groups.firstIndex(where: { $0.kind == field.kind && $0.id == field.objectID }) {
                groups[index].fields.append(field)
            } else {
                groups.append((field.kind, field.objectID, [field]))
            }
        }
        var reversal = Reversal(db: db, createdAt: createdAt, indexedAt: indexedAt)
        // Folders and tags that come back exist before notes return to them. Deletions wait until notes have left.
        var recreated: Set<String> = []
        for group in groups where group.kind == "folder" {
            if try reversal.recreateFolder(id: group.id, fields: group.fields) { recreated.insert(group.id) }
        }
        for group in groups where group.kind == "folder" && !recreated.contains(group.id) {
            try reversal.updateFolder(id: group.id, fields: group.fields)
        }
        try reversal.revertTags(groups.filter { $0.kind == "tag" }.map { ($0.id, $0.fields) })
        for group in groups where group.kind == "note" {
            try reversal.revertNote(id: group.id, fields: group.fields)
        }
        for group in groups where group.kind == AskJournal.objectKind {
            guard includesAsk else { throw StoreError.invalidChat }
            try reversal.revertChat(id: group.id, fields: group.fields)
        }
        for group in groups where group.kind == "dictation" {
            try reversal.revertDictation(id: group.id, fields: group.fields)
        }
        for group in groups where group.kind == "folder" {
            try reversal.deleteFolder(id: group.id, fields: group.fields)
        }
        for group in groups where group.kind == "tag" {
            try reversal.undoTagCreation(id: group.id, fields: group.fields)
        }
        if reversal.inverse.isEmpty {
            reversal.inverse.append(try placeholder(db, fields: fields))
        }
        let recorded = try insertSet(
            db,
            refs: refs,
            author: .owner,
            turnID: nil,
            messageKey: "undone",
            createdAt: createdAt,
            fields: reversal.inverse
        )
        try db.execute(
            sql: "UPDATE change_set SET undo_state = 'undone' WHERE id = ?",
            arguments: [changeSetID]
        )
        try NoteHistory.repin(db, changeSetID: recorded)
        return UndoResult(
            changeSetID: changeSetID, state: .undone, keptFields: reversal.kept, recordedChangeSetID: recorded)
    }

    /// Available sets with this exact turn id, newest first. An unknown turn returns an empty list.
    static func undoTurn(
        _ db: Database, turnID: String, createdAt: String, indexedAt: String? = nil, includesAsk: Bool = false
    ) throws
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
            results.append(
                try undo(db, changeSetID: id, createdAt: createdAt, indexedAt: indexedAt, includesAsk: includesAsk))
        }
        return results
    }

    /// Undoes one Ask step's available sets, newest first (add-agent-tools D7). The journal's Undo of `created-note`
    /// would leave an empty note without a title, so a note this step created goes to Trash with its text whole while
    /// it still holds the version and title the step wrote last, and every set of the step on it is marked undone
    /// without reverting it. That is decided for each created note before any set is undone, so a step that created a
    /// note and then added to it leaves no empty note. Once the owner changed it, the merge takes Halo's text out, and
    /// the title and the note stay (`keptFields` then names `title`). A note already in Trash stays there. Every other
    /// set is undone as the journal's Undo does. When the merge cannot take Halo's text out of a note (the owner
    /// changed the lines Halo wrote), nothing of the step is undone: each set stays `available` and its result says so,
    /// so a card never says "Undone" while Halo's words stand.
    static func undoStep(
        _ db: Database, turnID: String, createdAt: String, indexedAt: String? = nil, includesAsk: Bool = false
    ) throws -> [UndoResult] {
        // Judging a set and then reverting it follow the same saves: the walk runs once (`CarryMemo`).
        try CarryMemo.$current.withValue(CarryMemo()) {
            try undoStepOnce(db, turnID: turnID, createdAt: createdAt, indexedAt: indexedAt, includesAsk: includesAsk)
        }
    }

    private static func undoStepOnce(
        _ db: Database, turnID: String, createdAt: String, indexedAt: String?, includesAsk: Bool
    ) throws -> [UndoResult] {
        let sets = try Row.fetchAll(
            db,
            sql: """
                SELECT id, message_key FROM change_set
                WHERE turn_id = ? AND undo_state = 'available' ORDER BY seq DESC
                """, arguments: [turnID])
        // Notes the step created and that still hold what it wrote last: they go to Trash whole.
        var whole: [String: Bool] = [:]
        for row in sets where row["message_key"] as String == "created-note" {
            let noteID = try createdNote(db, setID: row["id"])
            whole[noteID] = try holdsLastWrite(db, turnID: turnID, noteID: noteID)
        }
        let trashedWhole = Set(whole.filter(\.value).keys)
        if try leavesHalosText(db, turnID: turnID, skipping: trashedWhole) {
            return sets.map {
                UndoResult(changeSetID: $0["id"], state: .available, keptFields: ["body"], recordedChangeSetID: nil)
            }
        }
        var results: [UndoResult] = []
        var trashed: [String: String?] = [:]
        for row in sets {
            let setID: String = row["id"]
            let notes = try String.fetchSet(
                db, sql: "SELECT DISTINCT object_id FROM change_field WHERE change_set_id = ? AND object_kind = 'note'",
                arguments: [setID])
            if notes.count == 1, let noteID = notes.first, trashedWhole.contains(noteID),
                try Int.fetchOne(
                    db, sql: "SELECT count(*) FROM change_field WHERE change_set_id = ? AND object_kind != 'note'",
                    arguments: [setID]) == 0
            {
                if trashed[noteID] == nil {
                    let trashedAt = try String.fetchOne(
                        db, sql: "SELECT trashed_at FROM note WHERE id = ?", arguments: [noteID])
                    trashed[noteID] = .some(
                        trashedAt == nil ? try trash(db, noteID: noteID, createdAt: createdAt) : nil)
                }
                try db.execute(sql: "UPDATE change_set SET undo_state = 'undone' WHERE id = ?", arguments: [setID])
                let recorded = trashed[noteID] ?? nil
                // The one Trash set belongs to the first result that names the note.
                trashed[noteID] = .some(nil)
                results.append(
                    UndoResult(changeSetID: setID, state: .undone, keptFields: [], recordedChangeSetID: recorded))
                continue
            }
            guard row["message_key"] as String == "created-note" else {
                results.append(
                    try undo(
                        db, changeSetID: setID, createdAt: createdAt, indexedAt: indexedAt, includesAsk: includesAsk))
                continue
            }
            var result = try undo(
                db, changeSetID: setID, createdAt: createdAt, indexedAt: indexedAt, includesAsk: includesAsk,
                keeping: ["title"])
            result.keptFields = Array(Set(result.keptFields + ["title"])).sorted()
            results.append(result)
        }
        return results
    }

    private static func createdNote(_ db: Database, setID: String) throws -> String {
        guard
            let noteID = try String.fetchOne(
                db,
                sql: "SELECT object_id FROM change_field WHERE change_set_id = ? AND object_kind = 'note' LIMIT 1",
                arguments: [setID])
        else { throw StoreError.invalidJournal }
        return noteID
    }

    /// The note still has the version and title that the turn wrote last.
    private static func holdsLastWrite(_ db: Database, turnID: String, noteID: String) throws -> Bool {
        guard
            let note = try Row.fetchOne(
                db, sql: "SELECT title, current_version_id FROM note WHERE id = ?", arguments: [noteID])
        else { throw StoreError.invalidJournal }
        func written(_ field: String, _ column: String) throws -> String? {
            try String.fetchOne(
                db,
                sql: """
                    SELECT change_field.\(column) FROM change_field
                    JOIN change_set ON change_set.id = change_field.change_set_id
                    WHERE change_set.turn_id = ? AND change_field.object_kind = 'note'
                      AND change_field.object_id = ? AND change_field.field_name = ?
                    ORDER BY change_set.seq DESC LIMIT 1
                    """, arguments: [turnID, noteID, field])
        }
        return try note["current_version_id"] as String? == written("body", "after_version_id")
            && note["title"] as String? == written("title", "after_value")
    }

    /// One change that a step made to a note's text, over its sets that followed each other without another save between
    /// them: two tags in one line are one change, since the second set changed the line the first one wrote.
    private struct StepText {
        var setID: String
        var noteID: String
        var before: String?
        var after: String
        var current: String
    }

    private static func stepTexts(_ db: Database, turnID: String) throws -> [StepText] {
        var texts: [StepText] = []
        for row in try Row.fetchAll(
            db,
            sql: """
                SELECT change_field.change_set_id AS set_id, change_field.object_id AS note_id,
                       change_field.before_version_id AS before_id, change_field.after_version_id AS after_id,
                       note.current_version_id AS current_id
                FROM change_field JOIN note ON note.id = change_field.object_id
                JOIN change_set ON change_set.id = change_field.change_set_id
                WHERE change_set.turn_id = ? AND change_set.undo_state = 'available'
                  AND change_field.object_kind = 'note' AND change_field.field_name = 'body'
                  AND change_field.after_version_id IS NOT NULL AND note.current_version_id IS NOT NULL
                ORDER BY change_set.seq
                """, arguments: [turnID])
        {
            let (noteID, before): (String, String?) = (row["note_id"], row["before_id"])
            if let index = texts.lastIndex(where: { $0.noteID == noteID }), texts[index].after == before {
                texts[index].after = row["after_id"]
            } else {
                texts.append(
                    StepText(
                        setID: row["set_id"], noteID: noteID, before: before, after: row["after_id"],
                        current: row["current_id"]))
            }
        }
        return texts
    }

    /// A change of the step whose text the merge could not take out, while units it wrote still stand with Halo's labels
    /// in new lines. A created note's body counts from an empty one. A line equal in text and labels to one another
    /// standing Ask set added on the note is that set's (`standingLines`).
    private static func leavesHalosText(_ db: Database, turnID: String, skipping: Set<String>) throws -> Bool {
        for text in try stepTexts(db, turnID: turnID) where !skipping.contains(text.noteID) {
            let current = text.current
            // With no labelled unit left, none of Halo's words can stand: no need to follow the saves.
            let currentRuns = try TaintRuns.load(db, versionID: current)
            guard !currentRuns.isEmpty else { continue }
            let before = text.before
            let afterBody = try SectionManifest.body(db, versionID: text.after)
            let currentBody = try SectionManifest.body(db, versionID: current)
            if try LineMerge.leavesLabelledText(
                beforeBody: try before.map { try SectionManifest.body(db, versionID: $0) } ?? "",
                beforeRuns: try TaintRuns.load(db, versionID: before),
                afterBody: afterBody,
                afterRuns: try TaintRuns.load(db, versionID: text.after),
                currentBody: currentBody,
                currentRuns: currentRuns,
                carried: try carried(
                    db, noteID: text.noteID, from: text.after, afterBody: afterBody, to: current,
                    currentBody: currentBody),
                standing: try standingLines(db, setID: text.setID, noteID: text.noteID))
            {
                return true
            }
        }
        return false
    }

    /// The lines that other Ask sets still standing on the note added, as `LineMerge.lineKeys`: Ask's sets of other
    /// turns whose Undo is still available.
    private static func standingLines(_ db: Database, setID: String, noteID: String) throws -> Set<String> {
        var keys = Set<String>()
        for row in try Row.fetchAll(
            db,
            sql: """
                SELECT change_field.before_version_id AS before_id, change_field.after_version_id AS after_id
                FROM change_field JOIN change_set ON change_set.id = change_field.change_set_id
                WHERE change_field.object_kind = 'note' AND change_field.object_id = ?
                  AND change_field.field_name = 'body' AND change_field.after_version_id IS NOT NULL
                  AND change_set.author = 'agent' AND change_set.undo_state = 'available'
                  AND change_set.turn_id IS NOT (SELECT turn_id FROM change_set WHERE id = ?)
                """, arguments: [noteID, setID])
        {
            let before: String? = row["before_id"]
            guard let afterBody = try? SectionManifest.body(db, versionID: row["after_id"]),
                let beforeBody = try? before.map({ try SectionManifest.body(db, versionID: $0) }) ?? ""
            else { continue }
            keys.formUnion(
                try LineMerge.addedLineKeys(
                    beforeBody: beforeBody, beforeRuns: try before.map { try TaintRuns.load(db, versionID: $0) } ?? [],
                    afterBody: afterBody, afterRuns: try TaintRuns.load(db, versionID: row["after_id"])))
        }
        return keys
    }

    /// For each unit of the note's current text, where it came from (`LineMerge.Carry`): following the note's
    /// journaled body changes from `afterID` one save at a time with the matcher that stores labels
    /// (`TaintRuns.matchedOldIndex`), a unit with no match in a save is `pasted` when the owner wrote that save (the
    /// owner cannot type a label, so a labelled one was pasted or moved, possibly from Halo's line; an Undo's set is
    /// recorded as the owner's, so text it restored counts here too) and `other` when another author did (another
    /// step). A version the journal no longer leads to (history thinned, a save
    /// outside the journal) is matched once, directly, to the current text, its new units counted as `pasted`.
    /// The matcher pairs letters, not lines: a save that deletes a line can pair its first letters with a
    /// neighbouring line that shares them (a list marker), and those then count as carried (design D7).
    private static func carried(
        _ db: Database, noteID: String, from afterID: String, afterBody: String, to currentID: String,
        currentBody: String
    ) throws -> [LineMerge.Carry] {
        let key = afterID + "\u{0}" + currentID
        if let known = CarryMemo.current?.maps[key] { return known }
        let map = try walk(
            db, noteID: noteID, from: afterID, afterBody: afterBody, to: currentID, currentBody: currentBody)
        CarryMemo.current?.maps[key] = map
        return map
    }

    private static func walk(
        _ db: Database, noteID: String, from afterID: String, afterBody: String, to currentID: String,
        currentBody: String
    ) throws -> [LineMerge.Carry] {
        let later = try Row.fetchAll(
            db,
            sql: """
                SELECT change_field.before_version_id AS before_id, change_field.after_version_id AS after_id,
                       change_set.author AS author
                FROM change_field JOIN change_set ON change_set.id = change_field.change_set_id
                WHERE change_field.object_kind = 'note' AND change_field.object_id = ?
                  AND change_field.field_name = 'body' AND change_field.after_version_id IS NOT NULL
                ORDER BY change_set.seq
                """, arguments: [noteID])
        var version = afterID
        var units = Array(afterBody.utf16)
        var map: [LineMerge.Carry] = units.indices.map { .from($0) }
        func step(to next: [UInt16], newUnits: LineMerge.Carry) throws {
            map = try TaintRuns.matchedOldIndex(previous: units, next: next).map { $0.map { map[$0] } ?? newUnits }
            units = next
        }
        for row in later where version != currentID && row["before_id"] as String? == version {
            let next: String = row["after_id"]
            guard let body = try? SectionManifest.body(db, versionID: next) else { break }
            try step(to: Array(body.utf16), newUnits: row["author"] as String == "owner" ? .pasted : .other)
            version = next
        }
        if version != currentID { try step(to: Array(currentBody.utf16), newUnits: .pasted) }
        return map
    }

    /// Thirty days after a folder or tag was deleted (its latest deletion is at or before `cutoff`, and it was not
    /// brought back), nulls every stored value for that folder or tag in every set, creates and renames included, and
    /// marks each available set that names it `expired`. A deletion is any set whose `name` or `path` field goes from
    /// a value to nothing: `deleted-folder` and `deleted-tag`, and the `undone` set of an undone create.
    static func expireDeletedNames(_ db: Database, cutoff: String) throws {
        let due = try Row.fetchAll(
            db,
            sql: """
                SELECT change_field.object_kind AS kind, change_field.object_id AS id
                FROM change_field
                JOIN change_set ON change_set.id = change_field.change_set_id
                WHERE (
                    (change_field.object_kind = 'folder' AND change_field.field_name = 'name')
                    OR (change_field.object_kind = 'tag' AND change_field.field_name = 'path')
                  )
                  AND change_field.before_value IS NOT NULL
                  AND change_field.after_value IS NULL
                GROUP BY change_field.object_kind, change_field.object_id
                HAVING max(change_set.created_at) <= ?
                """,
            arguments: [cutoff])
        for row in due {
            let kind: String = row["kind"]
            let id: String = row["id"]
            let table = kind == "folder" ? "folder" : "tag"
            let exists = try Bool.fetchOne(
                db, sql: "SELECT EXISTS (SELECT 1 FROM \(table) WHERE id = ?)", arguments: [id])
            guard exists == false else { continue }
            try db.execute(
                sql: """
                    UPDATE change_set SET undo_state = 'expired'
                    WHERE undo_state = 'available'
                      AND id IN (SELECT change_set_id FROM change_field WHERE object_kind = ? AND object_id = ?)
                    """,
                arguments: [kind, id])
            try db.execute(
                sql: """
                    UPDATE change_field SET before_value = NULL, after_value = NULL
                    WHERE object_kind = ? AND object_id = ?
                    """,
                arguments: [kind, id])
        }
    }

    /// One owner change set for an organization write: every field it changed, the object its message names, and
    /// the number of notes it applied to. Names render live, so `message_refs` holds ids and a count only.
    static func recordOrganization(
        _ db: Database, messageKey: String, subject: ObjectRef?, count: Int, fields: [Field], createdAt: String
    ) throws -> String {
        try insertSet(
            db,
            refs: objectRefs(subject.map { [$0] } ?? [], count: count),
            author: .owner,
            turnID: nil,
            messageKey: messageKey,
            createdAt: createdAt,
            fields: fields
        )
    }

    /// A note's tag ids, sorted, as the `tags` field compares them.
    static func noteTags(_ db: Database, noteID: String) throws -> [String] {
        try String.fetchAll(db, sql: "SELECT tag_id FROM note_tag WHERE note_id = ?", arguments: [noteID]).sorted()
    }

    /// The stored form of the `tags` field: a sorted JSON array of tag ids.
    static func encodeTags(_ ids: [String]) throws -> String {
        String(decoding: try JSONEncoder().encode(ids.sorted()), as: UTF8.self)
    }

    static func decodeTags(_ text: String) throws -> [String] {
        do {
            return try JSONDecoder().decode([String].self, from: Data(text.utf8)).sorted()
        } catch {
            throw StoreError.invalidJournal
        }
    }

    /// Live title (note or meeting), folder name, or tag path when that object still exists. Does not read
    /// `before_value` or `after_value`.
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
        let data = Data(refs.utf8)
        if let notes = try? JSONDecoder().decode([ObjectRef].self, from: data) {
            if let meetingID = notes.first(where: { $0.kind == "meeting" })?.id {
                let meeting = try Row.fetchOne(
                    db, sql: "SELECT title FROM meeting WHERE id = ?", arguments: [meetingID])
                return try ChangeMessage.text(key: key, noteExists: meeting != nil, title: meeting?["title"])
            }
            if let chat = notes.first(where: { $0.kind == AskJournal.objectKind }) {
                let title = try String.fetchOne(
                    db, sql: "SELECT title FROM ask_conversation WHERE id = ?", arguments: [chat.id])
                let chatKey = key == "undone" ? "undone-chat" : key
                return try ChangeMessage.text(key: chatKey, noteExists: title != nil, title: title)
            }
            var noteExists = false
            var title: String?
            if let noteID = notes.first(where: { $0.kind == "note" })?.id,
                let note = try Row.fetchOne(db, sql: "SELECT title FROM note WHERE id = ?", arguments: [noteID])
            {
                noteExists = true
                title = note["title"]
            }
            return try ChangeMessage.text(key: key, noteExists: noteExists, title: title)
        }
        guard let decoded = try? JSONDecoder().decode(ObjectRefs.self, from: data) else {
            throw StoreError.invalidJournal
        }
        var name: String?
        if let subject = decoded.objects.first {
            switch subject.kind {
            case "folder":
                name = try String.fetchOne(db, sql: "SELECT name FROM folder WHERE id = ?", arguments: [subject.id])
            case "tag":
                name = try String.fetchOne(db, sql: "SELECT path FROM tag WHERE id = ?", arguments: [subject.id])
            default:
                throw StoreError.invalidJournal
            }
        }
        return try ChangeMessage.text(key: key, count: decoded.count, name: name)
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
            db, refs: "[]", author: .owner, turnID: nil, messageKey: "changed-property-type", createdAt: createdAt,
            fields: [
                Field(
                    kind: "property", objectID: nameKey, name: "type", beforeValue: current,
                    afterValue: type.rawValue)
            ])
    }

    /// Reverts a property type when the row still holds the set's after value; otherwise keeps it.
    private static func undoProperty(
        _ db: Database, changeSetID: String, fields: [Field], createdAt: String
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
            recorded.append(
                Field(
                    kind: "property", objectID: field.objectID, name: "type", beforeValue: current,
                    afterValue: field.beforeValue))
        }
        let recordedID = try insertSet(
            db, refs: "[]", author: .owner, turnID: nil, messageKey: "undid-property-type", createdAt: createdAt,
            fields: recorded.isEmpty ? [Field(kind: "property", objectID: fields[0].objectID, name: "type")] : recorded)
        try db.execute(sql: "UPDATE change_set SET undo_state = 'undone' WHERE id = ?", arguments: [changeSetID])
        return UndoResult(changeSetID: changeSetID, state: .undone, keptFields: kept, recordedChangeSetID: recordedID)
    }

    /// One `change_field` row. Note fields: `title`, `body` (version ids), `folder` (a folder id or null), `tags` (a
    /// sorted JSON array of tag ids) and `trashed_at`. Folder fields: `name` and `parent`. Tag field: `path`. A null
    /// `name` or `path` means the folder or tag does not exist on that side of the change.
    struct Field {
        var kind: String
        var objectID: String
        var name: String
        var beforeVersionID: String?
        var afterVersionID: String?
        var beforeValue: String?
        var afterValue: String?

        init(
            kind: String = "note",
            objectID: String,
            name: String,
            beforeVersionID: String? = nil,
            afterVersionID: String? = nil,
            beforeValue: String? = nil,
            afterValue: String? = nil
        ) {
            self.kind = kind
            self.objectID = objectID
            self.name = name
            self.beforeVersionID = beforeVersionID
            self.afterVersionID = afterVersionID
            self.beforeValue = beforeValue
            self.afterValue = afterValue
        }
    }

    /// `{"kind":"note","id":"<uuid>"}`. Folder and tag refs have the same shape.
    struct ObjectRef: Codable, Equatable {
        var kind: String
        var id: String
    }

    /// The multi-object `message_refs`. Single-note sets keep the older `[ObjectRef]` array.
    private struct ObjectRefs: Codable {
        var objects: [ObjectRef]
        var count: Int
    }

    private struct MergedNote {
        var title: String?
        var body: String
        var previousRuns: [TaintRun]
        var runs: [TaintRun]
        var keptFields: [String]
    }

    private static let fieldNames: [String: Set<String>] = [
        "note": ["title", "body", "folder", "tags", "trashed_at", "version_name"],
        "folder": ["name", "parent"],
        "tag": ["path"],
        "property": ["type"],
        AskJournal.objectKind: ["title", "trashed_at"],
        "dictation": ["trashed_at"],
    ]

    private static func storedFields(_ db: Database, changeSetID: String) throws -> [Field] {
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
            let kind: String = row["object_kind"]
            let name: String = row["field_name"]
            guard fieldNames[kind]?.contains(name) == true else { throw StoreError.invalidJournal }
            return Field(
                kind: kind,
                objectID: row["object_id"],
                name: name,
                beforeVersionID: row["before_version_id"],
                afterVersionID: row["after_version_id"],
                beforeValue: row["before_value"],
                afterValue: row["after_value"]
            )
        }
    }

    private static func mergedNote(
        _ db: Database, noteID: String, fields: [Field], title: String?, body: String, versionID: String?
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
            let afterBody = try SectionManifest.body(db, versionID: afterID)
            let afterRuns = try TaintRuns.load(db, versionID: afterID)
            // Which copy of a moved line is Halo's: only for a change that wrote labelled text, while the note holds
            // a labelled unit (with none, every line is the owner's and the copies cannot differ).
            var carry: [LineMerge.Carry]?
            if !afterRuns.isEmpty, !runs.isEmpty, let versionID {
                carry = try carried(
                    db, noteID: noteID, from: afterID, afterBody: afterBody, to: versionID, currentBody: body)
                if !nextBody.utf8.elementsEqual(body.utf8), let known = carry {
                    // An earlier field of this Undo changed the text: its restored units are not Halo's.
                    carry = try TaintRuns.matchedOldIndex(previous: Array(body.utf16), next: Array(nextBody.utf16))
                        .map { $0.map { known[$0] } ?? .other }
                }
            }
            let reverted = try LineMerge.revert(
                beforeBody: try SectionManifest.body(db, versionID: beforeID),
                beforeRuns: try TaintRuns.load(db, versionID: beforeID),
                afterBody: afterBody,
                afterRuns: afterRuns,
                currentBody: nextBody,
                currentRuns: runs,
                carried: carry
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

    /// When an undo changes nothing, one field row still names an object of the original set, so a later note delete
    /// can tombstone the recorded set. Redo of it changes nothing. No title, name or path is copied.
    private static func placeholder(_ db: Database, fields: [Field]) throws -> Field {
        if let body = fields.first(where: { $0.kind == "note" && $0.name == "body" }),
            let version = try String.fetchOne(
                db, sql: "SELECT current_version_id FROM note WHERE id = ?", arguments: [body.objectID])
        {
            return Field(objectID: body.objectID, name: "body", beforeVersionID: version, afterVersionID: version)
        }
        let source = fields.first { $0.kind == "note" } ?? fields[0]
        return Field(kind: source.kind, objectID: source.objectID, name: source.kind == "note" ? "title" : source.name)
    }

    static func insertSet(
        _ db: Database,
        refs: String,
        author: ChangeAuthor,
        turnID: String?,
        messageKey: String,
        createdAt: String,
        fields: [Field]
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
            arguments: [setID, seq, createdAt, author.rawValue, turnID, messageKey, refs, pin]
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
                    UUID().uuidString.lowercased(), setID, field.kind, field.objectID, field.name,
                    field.beforeVersionID, field.afterVersionID, field.beforeValue, field.afterValue,
                ]
            )
        }
        return setID
    }

    /// `[{"kind":"note","id":"<uuid>"}]` and nothing else. No title key.
    private static func noteRefs(_ noteID: String) -> String {
        "[{\"kind\":\"note\",\"id\":\"\(noteID)\"}]"
    }

    /// `{"count":n,"objects":[{"id":"<uuid>","kind":"folder"}]}`. Ids and a count only, never a name.
    private static func objectRefs(_ objects: [ObjectRef], count: Int) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return String(decoding: try encoder.encode(ObjectRefs(objects: objects, count: count)), as: UTF8.self)
    }

    static func pinUntil(_ createdAt: String) throws -> String {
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
}

extension ChangeJournal {
    /// One undo's writes, in the order `undo` calls them. `inverse` becomes the recorded set's fields.
    private struct Reversal {
        let db: Database
        let createdAt: String
        let indexedAt: String?
        var inverse: [Field] = []
        var kept: [String] = []

        mutating func keep(_ name: String) {
            if !kept.contains(name) { kept.append(name) }
        }

        /// Re-inserts a deleted folder with its id, name and parent. A parent that is gone puts it at the top level.
        /// A sibling with the same name keeps it deleted and reports `name`.
        mutating func recreateFolder(id: String, fields: [Field]) throws -> Bool {
            guard try folder(id) == nil,
                let nameField = fields.first(where: { $0.name == "name" }), nameField.afterValue == nil,
                let name = nameField.beforeValue
            else { return false }
            var parentID = fields.first { $0.name == "parent" }?.beforeValue
            if let parent = parentID, try folder(parent) == nil { parentID = nil }
            guard try !Folders.nameTaken(db, name: name, parentID: parentID, except: id) else {
                keep("name")
                return false
            }
            try db.execute(
                sql: "INSERT INTO folder (id, parent_id, name, name_key, created_at) VALUES (?, ?, ?, ?, ?)",
                arguments: [id, parentID, name, Folders.key(name), createdAt])
            inverse.append(Field(kind: "folder", objectID: id, name: "name", afterValue: name))
            inverse.append(Field(kind: "folder", objectID: id, name: "parent", afterValue: parentID))
            return true
        }

        /// Renames or moves an existing folder back. A parent that is gone means the top level. A cycle or a taken
        /// sibling name keeps the later values.
        mutating func updateFolder(id: String, fields: [Field]) throws {
            guard let current = try folder(id) else {
                for field in fields where field.afterValue != nil { keep(field.name) }
                return
            }
            // A creation, renamed since or not: its nil `parent` before value means "did not exist", not "top level".
            // `deleteFolder` removes the folder once its notes have left, or keeps it and reports `name`.
            if fields.contains(where: { $0.name == "name" && $0.beforeValue == nil }) { return }
            var name = current.name
            var parentID = current.parentID
            var asked: [String] = []
            for field in fields {
                if field.name == "name" {
                    guard field.afterValue == current.name, let before = field.beforeValue else {
                        keep("name")
                        continue
                    }
                    name = before
                    asked.append("name")
                } else {
                    guard field.afterValue == current.parentID else {
                        keep("parent")
                        continue
                    }
                    parentID = field.beforeValue
                    asked.append("parent")
                }
            }
            if let parent = parentID, try folder(parent) == nil { parentID = nil }
            if try Folders.wouldCycle(db, id: id, parentID: parentID)
                || Folders.nameTaken(db, name: name, parentID: parentID, except: id)
            {
                for field in asked { keep(field) }
                return
            }
            guard name != current.name || parentID != current.parentID else { return }
            try db.execute(
                sql: "UPDATE folder SET name = ?, name_key = ?, parent_id = ? WHERE id = ?",
                arguments: [name, Folders.key(name), parentID, id])
            if name != current.name {
                inverse.append(
                    Field(kind: "folder", objectID: id, name: "name", beforeValue: current.name, afterValue: name))
            }
            if parentID != current.parentID {
                inverse.append(
                    Field(
                        kind: "folder", objectID: id, name: "parent", beforeValue: current.parentID,
                        afterValue: parentID))
            }
        }

        /// Undoes a folder creation once nothing is in it: no note, trashed or not, and no child folder. A folder
        /// renamed since its creation is kept where it is and reports `name`.
        mutating func deleteFolder(id: String, fields: [Field]) throws {
            guard let current = try folder(id),
                let created = fields.first(where: { $0.name == "name" && $0.beforeValue == nil })
            else { return }
            guard created.afterValue == current.name else {
                keep("name")
                return
            }
            let occupied =
                try Bool.fetchOne(
                    db,
                    sql: """
                        SELECT EXISTS (SELECT 1 FROM note WHERE folder_id = ?1)
                          OR EXISTS (SELECT 1 FROM folder WHERE parent_id = ?1)
                        """,
                    arguments: [id]) ?? true
            guard !occupied else {
                keep("name")
                return
            }
            try db.execute(sql: "DELETE FROM folder WHERE id = ?", arguments: [id])
            inverse.append(Field(kind: "folder", objectID: id, name: "name", beforeValue: current.name))
            inverse.append(Field(kind: "folder", objectID: id, name: "parent", beforeValue: current.parentID))
        }

        /// Re-creates deleted tags with their ids and renames tags back. A path whose key a tag outside this set
        /// holds is kept.
        mutating func revertTags(_ groups: [(id: String, fields: [Field])]) throws {
            var renames: [(id: String, from: String, to: String)] = []
            for (id, fields) in groups {
                guard let field = fields.first(where: { $0.name == "path" }) else { continue }
                let current = try String.fetchOne(db, sql: "SELECT path FROM tag WHERE id = ?", arguments: [id])
                guard current == field.afterValue else {
                    keep("path")
                    continue
                }
                // A creation: `undoTagCreation` removes the tag once no note has it.
                guard let target = field.beforeValue else { continue }
                if let current {
                    if current != target { renames.append((id, current, target)) }
                } else if try holder(of: target) != nil {
                    keep("path")
                } else {
                    try db.execute(
                        sql: "INSERT INTO tag (id, path, path_key, created_at) VALUES (?, ?, ?, ?)",
                        arguments: [id, target, Tags.key(target), createdAt])
                    inverse.append(Field(kind: "tag", objectID: id, name: "path", afterValue: target))
                }
            }
            var changed = true
            while changed {
                changed = false
                let renamedIDs = Set(renames.map(\.id))
                var applied: [(id: String, from: String, to: String)] = []
                for rename in renames {
                    if let holder = try holder(of: rename.to), !renamedIDs.contains(holder) {
                        keep("path")
                        changed = true
                    } else {
                        applied.append(rename)
                    }
                }
                renames = applied
            }
            // Two passes, so a key that moves within the set never trips the unique index.
            for rename in renames {
                try db.execute(sql: "UPDATE tag SET path_key = '#' || id WHERE id = ?", arguments: [rename.id])
            }
            for rename in renames {
                try db.execute(
                    sql: "UPDATE tag SET path = ?, path_key = ? WHERE id = ?",
                    arguments: [rename.to, Tags.key(rename.to), rename.id])
                inverse.append(
                    Field(
                        kind: "tag", objectID: rename.id, name: "path", beforeValue: rename.from,
                        afterValue: rename.to))
            }
        }

        /// Undoes a tag creation once no note has the tag.
        mutating func undoTagCreation(id: String, fields: [Field]) throws {
            guard let field = fields.first(where: { $0.name == "path" }), field.beforeValue == nil,
                let current = try String.fetchOne(db, sql: "SELECT path FROM tag WHERE id = ?", arguments: [id]),
                current == field.afterValue
            else { return }
            let used =
                try Bool.fetchOne(
                    db, sql: "SELECT EXISTS (SELECT 1 FROM note_tag WHERE tag_id = ?)", arguments: [id]) ?? true
            guard !used else {
                keep("path")
                return
            }
            try db.execute(sql: "DELETE FROM tag WHERE id = ?", arguments: [id])
            inverse.append(Field(kind: "tag", objectID: id, name: "path", beforeValue: current))
        }

        /// Title and body through the note versions. `folder`, `tags` and `trashed_at` are column writes. A folder or
        /// tag that no longer exists keeps the field.
        mutating func revertNote(id: String, fields: [Field]) throws {
            guard
                let note = try Row.fetchOne(
                    db,
                    sql: "SELECT title, body, current_version_id, folder_id, trashed_at FROM note WHERE id = ?",
                    arguments: [id])
            else { throw StoreError.invalidJournal }
            let folderID: String? = note["folder_id"]
            let trashedAt: String? = note["trashed_at"]
            // Where the note ends: a `trashed_at` field reverts only while the column holds its after value.
            var endsTrashedAt = trashedAt
            for field in fields where field.name == "trashed_at" && field.afterValue == endsTrashedAt {
                endsTrashedAt = field.beforeValue
            }
            let text = fields.filter { $0.name == "title" || $0.name == "body" }
            // A note leaving Trash gets the title check even when the set changed no text.
            if !text.isEmpty || (trashedAt != nil && endsTrashedAt == nil) {
                try revertText(noteID: id, fields: text, note: note, endsInTrash: endsTrashedAt != nil)
            }
            for field in fields {
                switch field.name {
                case "folder":
                    guard field.afterValue == folderID else {
                        keep("folder")
                        continue
                    }
                    if let target = field.beforeValue, try folder(target) == nil {
                        keep("folder")
                        continue
                    }
                    try db.execute(
                        sql: "UPDATE note SET folder_id = ? WHERE id = ?", arguments: [field.beforeValue, id])
                    inverse.append(
                        Field(objectID: id, name: "folder", beforeValue: folderID, afterValue: field.beforeValue))
                case "tags":
                    let current = try ChangeJournal.noteTags(db, noteID: id)
                    guard let after = field.afterValue, let before = field.beforeValue,
                        try ChangeJournal.decodeTags(after) == current
                    else {
                        keep("tags")
                        continue
                    }
                    let target = try ChangeJournal.decodeTags(before)
                    let marks = Array(repeating: "?", count: max(target.count, 1)).joined(separator: ", ")
                    let found =
                        target.isEmpty
                        ? 0
                        : try Int.fetchOne(
                            db, sql: "SELECT count(*) FROM tag WHERE id IN (\(marks))",
                            arguments: StatementArguments(target)) ?? 0
                    guard found == target.count else {
                        keep("tags")
                        continue
                    }
                    for tag in current where !target.contains(tag) {
                        try db.execute(
                            sql: "DELETE FROM note_tag WHERE note_id = ? AND tag_id = ?", arguments: [id, tag])
                    }
                    for tag in target where !current.contains(tag) {
                        try db.execute(
                            sql: "INSERT INTO note_tag (note_id, tag_id) VALUES (?, ?)", arguments: [id, tag])
                    }
                    inverse.append(
                        Field(
                            objectID: id, name: "tags", beforeValue: try ChangeJournal.encodeTags(current),
                            afterValue: try ChangeJournal.encodeTags(target)))
                case "version_name":
                    guard let version = field.afterVersionID else { throw StoreError.invalidJournal }
                    let current = try NoteHistory.name(db, versionID: version)
                    guard current == field.afterValue else {
                        keep("version_name")
                        continue
                    }
                    inverse.append(
                        Field(
                            objectID: id, name: "version_name", afterVersionID: version, beforeValue: current,
                            afterValue: field.beforeValue))
                case "trashed_at":
                    guard field.afterValue == trashedAt else {
                        keep("trashed_at")
                        continue
                    }
                    try db.execute(
                        sql: "UPDATE note SET trashed_at = ? WHERE id = ?", arguments: [field.beforeValue, id])
                    inverse.append(
                        Field(objectID: id, name: "trashed_at", beforeValue: trashedAt, afterValue: field.beforeValue))
                default:
                    continue
                }
            }
        }

        /// A dictation's `trashed_at`, compare-and-swap like a note's (add-trash-everywhere D2). A purged dictation
        /// never gets here: its delete trigger tombstoned the set.
        mutating func revertDictation(id: String, fields: [Field]) throws {
            guard let row = try Row.fetchOne(db, sql: "SELECT trashed_at FROM dictation WHERE id = ?", arguments: [id])
            else { throw StoreError.invalidJournal }
            let trashedAt: String? = row["trashed_at"]
            for field in fields where field.name == "trashed_at" {
                guard field.afterValue == trashedAt else {
                    keep("trashed_at")
                    continue
                }
                try db.execute(
                    sql: "UPDATE dictation SET trashed_at = ? WHERE id = ?", arguments: [field.beforeValue, id])
                try LearnedSources.follow(db, dictationIDs: [id], at: createdAt)
                inverse.append(
                    Field(
                        kind: "dictation", objectID: id, name: "trashed_at", beforeValue: trashedAt,
                        afterValue: field.beforeValue))
            }
        }

        /// The three-way merge against the versions. A kept title is not copied into the recorded set. A note that
        /// ends outside Trash gets " 2" (then " 3") when a note not in Trash holds the title (add-notes-editor D7).
        private mutating func revertText(noteID: String, fields: [Field], note: Row, endsInTrash: Bool) throws {
            let title: String? = note["title"]
            let body: String = note["body"]
            let version: String? = note["current_version_id"]
            var merged = try ChangeJournal.mergedNote(
                db, noteID: noteID, fields: fields, title: title, body: body, versionID: version)
            if !endsInTrash {
                merged.title = try NoteTitles.available(db, title: merged.title, excluding: noteID)
            }
            for name in merged.keptFields { keep(name) }
            let bodyChanged = !merged.body.utf8.elementsEqual(body.utf8) || merged.runs != merged.previousRuns
            if bodyChanged {
                guard let version else { throw StoreError.invalidJournal }
                let afterID = try SectionManifest.insertVersion(
                    db, noteID: noteID, body: merged.body, createdAt: createdAt,
                    taintRuns: TaintRuns.encode(merged.runs))
                var originVersion = version
                var originBody = body
                if let restored = fields.first(where: { $0.name == "body" })?.beforeVersionID,
                    restored != version,
                    try db.tableExists("source_version"),
                    try Bool.fetchOne(
                        db, sql: "SELECT EXISTS (SELECT 1 FROM source_version WHERE version_id = ?)",
                        arguments: [restored]) == true,
                    try SectionManifest.body(db, versionID: restored).utf8.elementsEqual(merged.body.utf8)
                {
                    originVersion = restored
                    originBody = merged.body
                }
                try VaultImportProvenance.carry(
                    db, noteID: noteID, from: originVersion, oldBody: originBody, to: afterID, newBody: merged.body)
                inverse.append(
                    Field(objectID: noteID, name: "body", beforeVersionID: version, afterVersionID: afterID))
            }
            let titleChanged = merged.title != title
            if titleChanged {
                inverse.append(Field(objectID: noteID, name: "title", beforeValue: title, afterValue: merged.title))
            }
            if bodyChanged || titleChanged {
                try db.execute(
                    sql: "UPDATE note SET title = ?, title_key = ?, body = ?, indexed_at = ? WHERE id = ?",
                    arguments: [merged.title, NoteTitles.key(merged.title), merged.body, indexedAt, noteID])
            }
        }

        /// A chat's `title` and `trashed_at` are column writes, reverted only while they hold what the change wrote. A
        /// chat that goes back to Trash is dated by this undo, so its 30 days start again (add-ask D14).
        mutating func revertChat(id: String, fields: [Field]) throws {
            guard
                let chat = try Row.fetchOne(
                    db, sql: "SELECT title, trashed_at FROM ask_conversation WHERE id = ?", arguments: [id])
            else { throw StoreError.invalidJournal }
            let title: String = chat["title"]
            let trashedAt: String? = chat["trashed_at"]
            let kind = AskJournal.objectKind
            for field in fields {
                switch field.name {
                case "title":
                    guard field.afterValue == title, let before = field.beforeValue else {
                        keep("title")
                        continue
                    }
                    try db.execute(sql: "UPDATE ask_conversation SET title = ? WHERE id = ?", arguments: [before, id])
                    inverse.append(
                        Field(kind: kind, objectID: id, name: "title", beforeValue: title, afterValue: before))
                case "trashed_at":
                    guard field.afterValue == trashedAt else {
                        keep("trashed_at")
                        continue
                    }
                    let target = field.beforeValue == nil ? nil : createdAt
                    try db.execute(
                        sql: "UPDATE ask_conversation SET trashed_at = ? WHERE id = ?", arguments: [target, id])
                    inverse.append(
                        Field(kind: kind, objectID: id, name: "trashed_at", beforeValue: trashedAt, afterValue: target))
                default:
                    continue
                }
            }
        }

        private func folder(_ id: String) throws -> (name: String, parentID: String?)? {
            guard
                let row = try Row.fetchOne(
                    db, sql: "SELECT name, parent_id FROM folder WHERE id = ?", arguments: [id])
            else { return nil }
            return (row["name"], row["parent_id"])
        }

        private func holder(of path: String) throws -> String? {
            try String.fetchOne(db, sql: "SELECT id FROM tag WHERE path_key = ?", arguments: [Tags.key(path)])
        }
    }
}

extension UndoResult {
    /// The sentence to show when this undo changed nothing because the change can no longer be undone.
    public var unavailableReason: String? {
        switch state {
        case .tombstone:
            isChatTombstone
                ? "This change can't be undone because a chat in it was erased."
                : "This change can't be undone because a note in it was erased."
        case .expired: "This change is too old to undo."
        case .available, .undone: nil
        }
    }
}

/// Change-set sentences and, for personalization keys, the Edit menu's undo names (add-personalization D16).
public enum ChangeMessage {
    /// The message keys of journaled chat writes (add-ask D14).
    public static let chatKeys: [String] = ["trashed-chat", "restored-chat", "renamed-chat", "branched-chat"]

    /// The message keys of journaled dictionary, alias and snippet writes.
    public static let personalizationKeys: [String] = [
        "added-word", "edited-word", "starred-word", "removed-word", "learned-words", "taught-word",
        "taught-words",
        "imported-words", "cleared-learned-words", "deleted-all-words", "added-snippet", "edited-snippet",
        "removed-snippet", "trashed-snippets", "imported-snippets", "restored-word", "restored-spelling",
        "restored-suggestion", "restored-snippet",
    ]

    /// The action name for "Undo <name>", or nil for a key without one.
    public static func undoName(forKey key: String) -> String? {
        switch key {
        case "added-word": "Add Word"
        case "edited-word": "Edit Word"
        case "starred-word": "Star Word"
        case "removed-word": "Remove Word"
        case "learned-words": "Learn Words"
        case "taught-word": "Teach Word"
        case "taught-words": "Teach Words"
        case "imported-words": "Import Words"
        case "cleared-learned-words": "Clear Learned Words"
        case "deleted-all-words": "Delete All Words"
        case "added-snippet": "Add Snippet"
        case "edited-snippet": "Edit Snippet"
        case "removed-snippet": "Remove Snippet"
        case "trashed-snippets": "Remove Snippets"
        case "imported-snippets": "Import Snippets"
        case "restored-word": "Put Back Word"
        case "restored-spelling": "Put Back Spelling"
        case "restored-suggestion": "Put Back Suggestion"
        case "restored-snippet": "Put Back Snippet"
        case "trashed-chat": "Move Chat to Trash"
        case "restored-chat": "Put Back Chat"
        case "renamed-chat": "Rename Chat"
        case "branched-chat": "Branch into New Chat"
        case "saved-memory": "Save Memory"
        case "changed-memory": "Change Memory"
        case "corrected-memory": "Correct Memory"
        case "switched-memory": "Switch Memory"
        case "ended-memory": "No Longer True"
        case "graph.pin": "Pin Node"
        case "graph.unpin": "Unpin Node"
        case "graph.alias.edit": "Edit Alias"
        case "graph.inbox.confirm": "Confirm Name"
        case "graph.inbox.ignore": "Leave Name Unlinked"
        case "graph.suggestion.add": "Add Suggested Name"
        case "graph.suggestion.dismiss": "Dismiss Suggestion"
        case "graph.merge": "Merge"
        case "graph.separate": "Separate"
        case "graph.relationship.create": "Add Workplace"
        case "graph.relationship.end": "End Workplace"
        case "graph.relationship.remove": "Remove Workplace"
        case "graph.identity.create": "Add Person or Company"
        case "graph.identity.rename": "Rename Person or Company"
        case "graph.identity.trash": "Move Person or Company to Trash"
        case "graph.identity.restore": "Restore Person or Company"
        default: nil
        }
    }

    static func text(key: String, noteExists: Bool, title: String?) throws -> String {
        let live = noteExists ? title.flatMap { $0.isEmpty ? nil : $0 } : nil
        if key == "renamed-note" {
            return live.map { "Renamed a note to \($0)" } ?? "Renamed a note"
        }
        if let sentence = titled[key] {
            return live.map { "\(sentence.prefix) \"\($0)\"" } ?? sentence.alone
        }
        let fallback = try fallback(key)
        return live.map { "\(fallback) \"\($0)\"" } ?? fallback
    }

    /// The notes editor's keys (add-notes-editor D7, D14, D16, D17): the words before the live title, and the
    /// sentence once the note is gone.
    private static let titled: [String: (prefix: String, alone: String)] = [
        "inserted-template": ("Inserted a template into", "Inserted a template"),
        "added-block-id": ("Added a block link to", "Added a block link"),
        "linked-mention": ("Linked a mention in", "Linked a mention"),
        "dictated-to-today": ("Dictated into", "Dictated into a note"),
        "restored-version": ("Restored an earlier version of", "Restored an earlier version"),
        "named-version": ("Named a version of", "Named a version"),
        "moved-tags-to-text": ("Moved tags into the text of", "Moved tags into a note's text"),
        "added-to-note": ("Added to", "Added to a note"),
    ]

    /// Keys `commitNotes` accepts with a note subject, and with a tag subject (library-views' tag sentences).
    static let noteSubjectKeys: Set<String> = Set(titled.keys).union(["renamed-note", "edited-note"])
    static let tagSubjectKeys: Set<String> = ["tagged-notes", "untagged-notes", "renamed-tag", "deleted-tag"]

    /// Organization sentences. `name` is the live folder name or tag path, and nil once that object is gone.
    static func text(key: String, count: Int, name: String?) throws -> String {
        let notes = count == 1 ? "1 note" : "\(count) notes"
        switch key {
        case "filed-notes": return name.map { "Moved \(notes) to \($0)" } ?? "Moved \(notes)"
        case "tagged-notes": return name.map { "Tagged \(notes) with #\($0)" } ?? "Tagged \(notes)"
        case "untagged-notes": return name.map { "Removed #\($0) from \(notes)" } ?? "Removed a tag from \(notes)"
        case "created-folder": return name.map { "Created the folder \($0)" } ?? "Created a folder"
        case "renamed-folder": return name.map { "Renamed a folder to \($0)" } ?? "Renamed a folder"
        case "deleted-folder": return name.map { "Deleted the folder \($0)" } ?? "Deleted a folder"
        case "created-tag": return name.map { "Created the tag #\($0)" } ?? "Created a tag"
        case "renamed-tag": return name.map { "Renamed a tag to #\($0)" } ?? "Renamed a tag"
        case "deleted-tag": return name.map { "Deleted the tag #\($0)" } ?? "Deleted a tag"
        case "trashed-dictations":
            return count == 1 ? "Moved a dictation to Trash" : "Moved \(count) dictations to Trash"
        case "restored-dictations": return count == 1 ? "Put back a dictation" : "Put back \(count) dictations"
        case "undone": return "Undid a change"
        default: throw StoreError.invalidJournal
        }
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
        case "meeting.rename": "Renamed a meeting"
        case "meeting.renameSpeaker": "Renamed call audio in a meeting"
        case "meeting.speakersReplaceCallName": "Replaced the call audio name with speakers in a meeting"
        case "meeting.forgetCallName": "Forgot a hidden call audio name in a meeting"
        case "meeting.inPerson": "Changed In person for a meeting"
        case "meeting.trash": "Deleted a meeting"
        case "meeting.restore": "Restored a meeting"
        case "meeting.undone": "Undid a meeting change"
        case "meeting.summarize": "Summarized a meeting again"
        case "meeting.editSummary": "Edited a meeting summary"
        case "meeting.removeSummaryLine": "Removed a line from a meeting summary"
        case "meeting.actionOwner": "Changed who has an action item"
        case "meeting.actionDue": "Changed when an action item is due"
        case "meeting.actionStatus": "Changed an action item's status"
        case "meeting.addAction": "Added a suggested action item"
        case "meeting.dismissAction": "Dismissed a suggested action item"
        case "meeting.summaryUndone": "Undid a meeting summary change"
        case "meeting.nameSpeakers": "Named speakers in a meeting"
        case "meeting.speakersUndone": "Undid a speaker change in a meeting"
        case "added-word": "Added a word"
        case "edited-word": "Edited a word"
        case "starred-word": "Starred a word"
        case "removed-word": "Removed a word"
        case "learned-words": "Learned words"
        case "taught-word": "Taught a word"
        case "taught-words": "Taught words"
        case "imported-words": "Imported words"
        case "cleared-learned-words": "Moved learned words to Trash"
        case "deleted-all-words": "Moved every word to Trash"
        case "added-snippet": "Added a snippet"
        case "edited-snippet": "Edited a snippet"
        case "removed-snippet": "Removed a snippet"
        case "trashed-snippets": "Moved snippets to Trash"
        case "imported-snippets": "Imported snippets"
        case "restored-word": "Put back a word"
        case "restored-spelling": "Put back a spelling"
        case "restored-suggestion": "Put back a suggestion"
        case "restored-snippet": "Put back a snippet"
        case "changed-property-type": "Changed a property type"
        case "undid-property-type": "Undid a property type change"
        case "trashed-chat": "Moved a chat to Trash"
        case "restored-chat": "Put back a chat"
        case "renamed-chat": "Renamed a chat"
        case "branched-chat": "Branched a chat into a new chat"
        case "undone-chat": "Undid a chat change"
        case "saved-memory": "Saved a memory"
        case "changed-memory": "Changed a memory"
        case "corrected-memory": "Corrected a memory"
        case "switched-memory": "Switched a memory between fact and how Halo answers"
        case "ended-memory": "Marked a memory as no longer true"
        case "graph.pin": "Pinned a graph node"
        case "graph.unpin": "Unpinned a graph node"
        case "graph.alias.edit": "Edited an alias"
        case "graph.inbox.confirm": "Confirmed who a name means"
        case "graph.inbox.ignore": "Left a shared name unlinked"
        case "graph.inbox.undo": "Undid an answer about a name"
        case "graph.suggestion.add": "Added a suggested name"
        case "graph.suggestion.dismiss": "Dismissed a suggested name"
        case "graph.suggestion.undo": "Undid a dismissed name"
        case "graph.merge": "Merged two records"
        case "graph.separate": "Separated two records"
        case "graph.relationship.create": "Added a workplace"
        case "graph.relationship.end": "Ended a workplace"
        case "graph.relationship.remove": "Removed a workplace"
        case "graph.relationship.undo": "Undid a workplace change"
        case "graph.identity.create": "Added a person or company"
        case "graph.identity.rename": "Renamed a person or company"
        case "graph.identity.trash": "Moved a person or company to Trash"
        case "graph.identity.restore": "Restored a person or company"
        case "graph.identity.merge": "Merged a person or company"
        case "graph.identity.undo": "Undid a People change"
        default: throw StoreError.invalidJournal
        }
    }
}

/// The carry maps (`ChangeJournal.carried`) one `undoStep` computes, by the change's after version and the note's
/// current version, so judging a set and then reverting it walk the saves once. Bound only for the length of one
/// synchronous `undoStep` call inside the store's write, which is the only code that touches it.
final class CarryMemo: @unchecked Sendable {
    @TaskLocal static var current: CarryMemo?
    var maps: [String: [LineMerge.Carry]] = [:]
}
