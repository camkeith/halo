import AppKit
import HaloCore
import HaloData
import HaloNotes
import HaloUI
import Synchronization

/// The one path for every note write the App makes (add-notes-editor D15): saves go through each note's
/// `NoteSession`; everything else (rename, Today, templates, block ids, mentions, tags, restore, names, Mark as My
/// Own Writing, properties) comes here. Before a write that touches an open note it saves the note's pending text,
/// holds its editor read-only, writes, reloads the editor by the smallest edit and lets it take input again; a write
/// that lost a race with another one (`StoreError.conflict`) runs once more. Each write registers one Undo whose
/// handler reverts its change set through the journal, so later typing survives, and whose Redo applies it again.
@MainActor final class NotesCoordinator {
    let store: LocalStore
    let settings: NotesSettings
    let gate: NotesWorkGate
    var days: DailyNoteCalendar
    var now: @MainActor () -> Date
    /// The app supplies its shared recovery status and explicit verification action.
    var canWriteNotes: @MainActor () -> Bool = { true }
    var verifyRecovery: @MainActor () async -> Bool = { false }
    /// Where a write's Undo goes: the window that made it.
    var undoManager: @MainActor () -> UndoManager? = { nil }
    /// A note's text, title or links changed in the store (the library list, the inspector).
    var notesChanged: @MainActor () -> Void = {}
    /// The last view of a note went away (also on its way to Trash): nothing may write to it from outside any more.
    var noteClosed: @MainActor (_ noteID: String) -> Void = { _ in }
    /// An Undo or Redo that could not revert all of its change: a note in it was erased, the change is too old, or
    /// part of it changed again since, or a save that failed. The library window posts it as a toast
    /// (add-library-views D12, add-app-notification-toasts).
    var undoNotice: @MainActor (NoticeCatalog.LibraryOutcome) -> Void = { _ in }

    private let clock: any Clock<Duration>
    private var sessions: [String: NoteSession] = [:]
    /// Opens still loading, by note: a note being opened is never discarded (D7).
    private var opening: [String: Int] = [:]
    /// Discards waiting for the store, by note. An open of the note vetoes the purge and waits for the answer.
    private var discards: [String: (task: Task<Void, Never>, veto: DiscardVeto)] = [:]
    private var heldNoteIDs: Set<String> = []
    private var holdWaiters: [CheckedContinuation<Void, Never>] = []

    init(
        store: LocalStore, settings: NotesSettings, gate: NotesWorkGate, days: DailyNoteCalendar = .current,
        clock: any Clock<Duration> = ContinuousClock(), now: @escaping @MainActor () -> Date = Date.init
    ) {
        self.store = store
        self.settings = settings
        self.gate = gate
        self.days = days
        self.clock = clock
        self.now = now
    }

    // MARK: Sessions

    /// Opens a note in `view`: loads it and follows its edits until `close`. A note has one session (D15): when the
    /// note is already open in another view (a link back to it, Today opened again, Back to an earlier view of it),
    /// that session saves its pending text and moves here with the text it holds, so a view the owner left never
    /// saves over newer text. `keepingPosition` changes a view that already shows the note by the smallest edit.
    func open(noteID: String, in view: HaloTextView, keepingPosition: Bool = false) async throws -> NoteSession {
        if let pending = discards[noteID] {
            pending.veto.veto()
            await pending.task.value
        }
        while let existing = sessions[noteID] {
            if existing.view === view { return existing }
            // A Halo write holds the editor; the session moves once it reloaded.
            if heldNoteIDs.contains(noteID) {
                await waitForHolds(on: [noteID])
                continue
            }
            if !existing.retainedDraft {
                await existing.drainAttachmentPastes()
                await existing.flush()
                // The flush waited: another open, close or hold may have run.
                guard sessions[noteID] === existing, !heldNoteIDs.contains(noteID) else { continue }
            }
            existing.moveDraft(to: view, keepingPosition: keepingPosition)
            return existing
        }
        let session = NoteSession(noteID: noteID, view: view, store: store, clock: clock, gate: gate, now: now)
        opening[noteID, default: 0] += 1
        defer {
            opening[noteID, default: 1] -= 1
            if opening[noteID] == 0 { opening[noteID] = nil }
        }
        try await session.load(keepingPosition: keepingPosition)
        // Another view opened the note while this one loaded: the note keeps that session, moved here.
        if let other = sessions[noteID], other !== session {
            _ = await session.close()
            return try await open(noteID: noteID, in: view, keepingPosition: true)
        }
        sessions[noteID] = session
        return session
    }

    func session(noteID: String) -> NoteSession? { sessions[noteID] }

    /// The owner acts in `view`, an earlier view of a note whose session moved to a later view: the session moves
    /// back at once with the text it holds, saved or not (D15). Nil while a Halo write holds the note, or an
    /// attachment paste is still landing in the other view; the caller then opens it again, which waits.
    func claim(noteID: String, in view: HaloTextView) -> NoteSession? {
        guard let existing = sessions[noteID] else { return nil }
        if existing.view === view { return existing }
        guard !heldNoteIDs.contains(noteID), !existing.view.isBusy, existing.view.pendingAttachmentPaste == nil
        else { return nil }
        existing.moveDraft(to: view, keepingPosition: true)
        return existing
    }

    func session(for view: HaloTextView) -> NoteSession? {
        sessions.values.first { $0.view === view }
    }

    /// The view leaves the note: its text is saved, and a note left as an empty "Untitled" is deleted (D7).
    @discardableResult
    func close(_ session: NoteSession) async -> Bool {
        await waitForHolds(on: [session.noteID])
        guard await session.close() else {
            if session.hasPendingEdits { showSaveFailure() }
            return false
        }
        if sessions[session.noteID] === session {
            sessions[session.noteID] = nil
            noteClosed(session.noteID)
        }
        await discardIfEmptyUntitled(session.noteID)
        return true
    }

    /// Saves every open note when the main window closes.
    @discardableResult
    func flushAll() async -> Bool {
        var saved = true
        for session in Array(sessions.values) {
            await session.drainAttachmentPastes()
            if !(await session.flush()) { saved = false }
        }
        return saved && !hasPendingEdits
    }

    /// Finish all work already in progress before offering to quit with a failed draft.
    func flushForQuit() async -> Bool {
        var failed: Set<ObjectIdentifier> = []
        while true {
            await waitForHolds(on: heldNoteIDs)
            for session in Array(sessions.values) where !failed.contains(ObjectIdentifier(session)) {
                if !(await session.flushForQuit()) { failed.insert(ObjectIdentifier(session)) }
            }
            // A hold, paste or another edit can start while an earlier note is flushing.
            for session in Array(sessions.values) { await session.waitForEditorWork() }
            guard heldNoteIDs.isEmpty, !sessions.values.contains(where: \.hasWorkInFlight) else { continue }
            let dirty = sessions.values.filter(\.hasPendingEdits)
            if dirty.allSatisfy({ failed.contains(ObjectIdentifier($0)) }) { return dirty.isEmpty }
        }
    }

    var hasPendingEdits: Bool {
        sessions.values.contains { $0.hasPendingEdits || $0.view.isBusy || $0.view.pendingAttachmentPaste != nil }
    }

    func showSaveFailure() {
        undoNotice(.changeNotMade(.notesNotSaved))
    }

    // MARK: Creation (D7, D16)

    /// "Untitled", then "Untitled 2" and so on, in `folderID`.
    func newNote(folderID: String?, isTemplate: Bool = false) async throws -> String {
        try await requireRecovery()
        let title = try await store.nextUntitledTitle()
        let id = try await store.createNote(title: title, folderID: folderID, isTemplate: isTemplate, at: now())
        notesChanged()
        return id
    }

    /// The note a link names: the note that holds the title, the daily note when the title is a date in the daily
    /// format, otherwise a new note with that title (D9, D16). A note created here is one Undo.
    func noteForLink(_ target: String) async throws -> String {
        let title = target.trimmingCharacters(in: .whitespaces)
        if let id = try await store.noteID(forTitleKey: TitleKey.make(title)) { return id }
        return try await createFromLink(title).value
    }

    /// Creates the note a link names (following it, Create, a create row). A title in the daily format creates that
    /// date's daily note, or resolves to it. The Undo is registered at once, before the note exists, so a link
    /// inserted in the same event and the new note are one Undo step: Undo deletes a note left as created and moves
    /// one edited since to Trash; Redo brings it back.
    @discardableResult
    func createFromLink(_ title: String) -> Task<String, any Error> {
        let title = title.trimmingCharacters(in: .whitespaces)
        let day = days.date(fromTitle: title, format: settings.effectiveDailyTitleFormat)
        let resolve: @MainActor (NotesCoordinator) async throws -> LinkTarget = { coordinator in
            if let day { return try await coordinator.resolveDailyNote(for: day) }
            return .created(try await coordinator.createLinkTarget(title: title))
        }
        let creation = Task { try await resolve(self) }
        if let manager = undoManager() {
            registerCreationUndo(on: manager, resolve: resolve, creation: creation)
        }
        return Task { try await creation.value.id }
    }

    private func createLinkTarget(title: String) async throws -> Created {
        try await requireRecovery()
        let id = try await store.createNote(title: title, at: now())
        let version = try await store.noteVersionID(id: id)
        notesChanged()
        return Created(id: id, version: version)
    }

    /// A note made from a link, and its version right after creation.
    private struct Created: Sendable {
        var id: String
        var version: String?
    }

    private enum LinkTarget: Sendable {
        case existing(String)
        case created(Created)

        var id: String {
            switch self {
            case .existing(let id): id
            case .created(let created): created.id
            }
        }
    }

    /// Today's daily note, created from the daily template when it does not exist (⌘T, D16).
    func openToday() async throws -> String {
        try await dailyNote(for: now())
    }

    /// The daily note for the local date of `day`, created when missing: titled in the daily format (with " 2" when
    /// a note that is not a daily note holds that title), from the daily template.
    func dailyNote(for day: Date) async throws -> String {
        try await resolveDailyNote(for: day).id
    }

    private func resolveDailyNote(for day: Date, interactive: Bool = true) async throws -> LinkTarget {
        let key = days.dateKey(day)
        if let id = try await store.dailyNoteID(for: key) { return .existing(id) }
        try await requireRecovery(interactive: interactive)
        let format = settings.effectiveDailyTitleFormat
        let base = days.title(day, format: format)
        var (body, runs) = ("", [TaintRun]?.none)
        if let template = settings.dailyTemplateID,
            let record = try await store.noteRecord(id: template), record.isTemplate, !record.isTrashed
        {
            let expansion = TemplateExpander.expand(
                record.body, title: base, date: day, calendar: days.calendar, locale: days.locale)
            body = expansion.text
            runs = try await store.noteTaintRuns(id: template).compactMap { run in
                expansion.run(start: run.start, end: run.end).map {
                    TaintRun(start: $0.start, end: $0.end, label: run.label)
                }
            }
        }
        var number = 1
        while true {
            let title = number == 1 ? base : "\(base) \(number)"
            do {
                let id = try await store.createNote(title: title, body: body, runs: runs, dailyDate: key, at: now())
                let version = try await store.noteVersionID(id: id)
                notesChanged()
                return .created(Created(id: id, version: version))
            } catch StoreError.titleTaken {
                number += 1
            } catch StoreError.dailyNoteExists {
                if let id = try await store.dailyNoteID(for: key) { return .existing(id) }
                throw StoreError.dailyNoteExists
            }
        }
    }

    /// Deletes a note that still has its default "Untitled" title, an empty body and no version but its creation, so
    /// it never shows in Notes, Home, Trash or History (D7). The check and the purge are one store transaction, and an
    /// open of the note while the purge waits for the store keeps the note.
    func discardIfEmptyUntitled(_ noteID: String) async {
        guard sessions[noteID] == nil, opening[noteID] == nil, discards[noteID] == nil else { return }
        let veto = DiscardVeto()
        let store = store
        let task = Task { @MainActor in
            do {
                let purged = try await store.discardUntouchedNote(id: noteID) { title in
                    !veto.isVetoed && NotesCoordinator.isDefaultTitle(title)
                }
                if purged { self.notesChanged() }
            } catch {
                HaloLog.notes.notice("notes discard failed reason=\(DictationHistory.reason(error), privacy: .public)")
            }
        }
        discards[noteID] = (task, veto)
        await task.value
        discards[noteID] = nil
    }

    nonisolated static func isDefaultTitle(_ title: String?) -> Bool {
        guard let title else { return true }
        return title.range(of: #"^Untitled( [0-9]+)?$"#, options: .regularExpression) != nil
    }

    // MARK: Writes (D9, D10, D13, D14, D16, D17)

    /// Renames the note and rewrites every link to it in other notes and its own, keeping anchors and display text,
    /// as one change set and one Undo (D9).
    func rename(noteID: String, to newTitle: String) async throws {
        guard let result = try await rename(noteID: noteID, to: newTitle, step: nil, check: {}) else { return }
        registerUndo(name: "Rename", notes: result.editedIDs) { [result.setID] }
        HaloLog.notes.notice("notes rename referrers=\(result.editedIDs.count - 1, privacy: .public)")
    }

    /// The rename itself, the owner's or a step of Ask's with the label of its new name. Nil when nothing changed.
    private func rename(
        noteID: String, to newTitle: String, step: (write: AskStepWrite, name: TaintLabel)?,
        check: @MainActor () async throws -> Void
    ) async throws -> (setID: String, editedIDs: [String])? {
        let title = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, let record = try await store.noteRecord(id: noteID), record.title != title else {
            return nil
        }
        try await requireRecovery(interactive: step == nil)
        let added = step.map { NoteEdit.AgentWords(label: $0.name) }
        func write() async throws -> (setID: String, editedIDs: [String])? {
            try await retryingConflict { () -> (setID: String, editedIDs: [String])? in
                guard let target = try await store.noteRecord(id: noteID), target.title != title else { return nil }
                let old = target.title ?? ""
                let referrers = Set(try await store.backlinks(noteID: noteID).map(\.sourceNoteID))
                    .subtracting([noteID]).sorted()
                var edits: [NoteEdit] = []
                for id in [noteID] + referrers {
                    guard let note = id == noteID ? target : try await store.noteRecord(id: id) else { continue }
                    let rewritten =
                        old.isEmpty ? note.body : LinkRewriter.renaming(from: old, to: title, in: note.body).text
                    guard id == noteID || rewritten != note.body else { continue }
                    edits.append(
                        NoteEdit(
                            id: id, expectedVersionID: note.versionID, title: id == noteID ? title : note.title,
                            body: rewritten, added: added))
                }
                let setID = try await store.commitNotes(
                    edits, messageKey: "renamed-note", refs: .note(id: noteID),
                    author: step == nil ? .owner : .agent, at: now())
                return (setID, edits.map(\.id))
            }
        }
        // An open draft can acquire its first backlink before the index knows about it.
        let result = try await held([noteID] + Array(sessions.keys)) {
            try await check()
            guard let step else { return try await write() }
            return try await LocalStore.recordingStep(step.write) { try await write() }
        }
        guard let result else { return nil }
        notesChanged()
        return result
    }

    /// Appends `- <time> text` to today's note in the Mac's hour cycle ("2:02 PM" or "14:02"), creating it when
    /// needed (D17). Returns the note.
    @discardableResult
    func appendToToday(text: String, at time: Date) async throws -> String {
        try await requireRecovery(interactive: false)
        let id = try await resolveDailyNote(for: time, interactive: false).id
        let clock = MomentFormat.clockTime(date: time, calendar: days.calendar, locale: days.locale)
        try await write("Add to Today", touching: [id], interactive: false) { store, now in
            guard let note = try await store.noteRecord(id: id) else { throw StoreError.invalidJournal }
            let change = TodayAppend.appending(TodayAppend.line(text: text, time: clock), to: note.body)
            return try await store.commitNotes(
                [NoteEdit(id: id, expectedVersionID: note.versionID, title: note.title, body: change.text)],
                messageKey: "dictated-to-today", refs: .note(id: id), author: .owner, at: now)
        }
        return id
    }

    /// What Ask writes into notes (add-agent-tools D5, D7).
    enum AgentNoteChange: Sendable {
        case create(title: String, text: String, folderID: String?)
        /// `noteID` nil is today's note, created when missing.
        case add(noteID: String?, text: String, heading: String?)
        /// Replaces one passage that stands in the note exactly once.
        case edit(noteID: String, find: String, replace: String)
        /// `name` labels the new name in the links of other notes: the owner's when they said or approved it (D7).
        case rename(noteID: String, to: String, name: TaintLabel)
        /// Each path with the label of its text.
        case tag(noteIDs: [String], add: [(path: String, name: TaintLabel)], remove: [String])
    }

    /// Runs one write of Ask: open editors of the note are saved first as the owner's, and only the store call (with
    /// its reread after a conflict) runs inside `step`, so it alone is marked as Halo's. The text gets `label`, never
    /// first-party. No entry in the window's Undo menu: the card under the answer has Undo. Returns the note. `check`
    /// runs once the typing is saved and before the step's write; what it throws stops the write.
    func agentWrite(
        _ change: AgentNoteChange, label: TaintLabel, step: AskStepWrite,
        check: @MainActor () async throws -> Void = {}
    ) async throws -> String {
        try await requireRecovery(interactive: false)
        switch change {
        case .edit(let id, let find, let replace):
            _ = try await held([id]) {
                try await check()
                return try await LocalStore.recordingStep(step) {
                    try await retryingConflict {
                        guard let note = try await store.noteRecord(id: id), !note.isTrashed, !note.isTemplate else {
                            throw StoreError.invalidJournal
                        }
                        let edited = try AgentNoteText.replacing(find, with: replace, in: note.body)
                        return try await store.commitNotes(
                            [
                                NoteEdit(
                                    id: id, expectedVersionID: note.versionID, title: note.title, body: edited.body,
                                    added: .init(label: label, range: edited.written))
                            ], messageKey: "edited-note", refs: .note(id: id), author: .agent, at: now())
                    }
                }
            }
            notesChanged()
            return id
        case .rename(let id, let title, let name):
            guard try await rename(noteID: id, to: title, step: (step, name), check: check) != nil else {
                throw StoreError.invalidJournal
            }
            return id
        case .tag(let ids, let add, let remove):
            try await held(ids) {
                try await check()
                try await LocalStore.recordingStep(step) {
                    for tag in add {
                        try await agentTagEdit("tagged-notes", path: tag.path, noteIDs: ids, name: tag.name) {
                            TagEditor.adding(path: tag.path, in: $0).text
                        }
                    }
                    for path in remove {
                        try await agentTagEdit("untagged-notes", path: path, noteIDs: ids, name: .firstParty) {
                            TagEditor.removing(path: path, includingDescendants: false, in: $0).text
                        }
                    }
                }
            }
            notesChanged()
            return ids.first ?? ""
        case .create(let title, let text, let folderID):
            let runs = text.isEmpty ? nil : [TaintRun(start: 0, end: text.utf16.count, label: label)]
            let id = try await LocalStore.recordingStep(step) {
                try await store.createNote(
                    title: title, body: text, runs: runs, folderID: folderID, author: .agent, at: now())
            }
            notesChanged()
            return id
        case .add(let noteID, let text, let heading):
            let id: String
            if let noteID {
                id = noteID
            } else if let today = try await store.dailyNoteID(for: days.dateKey(now())) {
                id = today
            } else if let created = try await createAgentDailyNote(text, under: heading, label: label, step: step) {
                return created
            } else {
                // Another write made today's note meanwhile.
                id = try await resolveDailyNote(for: now(), interactive: false).id
            }
            _ = try await held([id]) {
                try await LocalStore.recordingStep(step) {
                    try await retryingConflict {
                        guard let note = try await store.noteRecord(id: id), !note.isTrashed else {
                            throw StoreError.invalidJournal
                        }
                        let addition = try AgentNoteText.adding(text, to: note.body, under: heading)
                        // The owner's labels stay on their words, which move by what was inserted before them. The
                        // step's label covers the new line break too (`AgentNoteText.Addition.inserted`), so no unit
                        // of the addition takes the store's default label.
                        let runs =
                            Self.shifted(
                                try await store.noteTaintRuns(id: id), at: addition.inserted.lowerBound,
                                by: addition.inserted.count)
                            + [
                                TaintRun(
                                    start: addition.inserted.lowerBound, end: addition.inserted.upperBound,
                                    label: label)
                            ]
                        return try await store.commitNotes(
                            [
                                NoteEdit(
                                    id: id, expectedVersionID: note.versionID, title: note.title, body: addition.body,
                                    runs: runs.sorted { $0.start < $1.start })
                            ], messageKey: "added-to-note", refs: .note(id: id), author: .agent, at: now())
                    }
                }
            }
            notesChanged()
            return id
        }
    }

    /// Ask's addition to today's note when there is none (add-agent-tools D7): the daily note is created inside the
    /// step, as Ask's, holding only Ask's line, so it is recorded as Ask's and Undo takes it to Trash whole. The daily
    /// template is left out: its text would be the owner's words in a note Ask wrote. Nil when today's note was made
    /// meanwhile, so the caller adds to it.
    private func createAgentDailyNote(
        _ text: String, under heading: String?, label: TaintLabel, step: AskStepWrite
    ) async throws -> String? {
        let day = now()
        let key = days.dateKey(day)
        let base = days.title(day, format: settings.effectiveDailyTitleFormat)
        let addition = try AgentNoteText.adding(text, to: "", under: heading)
        let runs = [TaintRun(start: addition.inserted.lowerBound, end: addition.inserted.upperBound, label: label)]
        var number = 1
        while true {
            let title = number == 1 ? base : "\(base) \(number)"
            do {
                let id = try await LocalStore.recordingStep(step) {
                    try await store.createNote(
                        title: title, body: addition.body, runs: runs, dailyDate: key, author: .agent, at: now())
                }
                notesChanged()
                return id
            } catch StoreError.titleTaken {
                number += 1
            } catch StoreError.dailyNoteExists {
                return nil
            }
        }
    }

    /// `runs` after `length` units were inserted at `offset`: a run that spans the offset is split around the insertion.
    nonisolated static func shifted(_ runs: [TaintRun], at offset: Int, by length: Int) -> [TaintRun] {
        runs.flatMap { run -> [TaintRun] in
            if run.end <= offset { return [run] }
            if run.start >= offset {
                return [TaintRun(start: run.start + length, end: run.end + length, label: run.label)]
            }
            return [
                TaintRun(start: run.start, end: offset, label: run.label),
                TaintRun(start: offset + length, end: run.end + length, label: run.label),
            ]
        }
    }

    /// One tag of a step in every note that needs it, as one change set; none when no note does. A trashed note and a
    /// template are not changed.
    private func agentTagEdit(
        _ key: String, path: String, noteIDs: [String], name: TaintLabel, edit: (String) -> String
    ) async throws {
        try await retryingConflict {
            var edits: [NoteEdit] = []
            for id in noteIDs {
                guard let note = try await store.noteRecord(id: id), !note.isTrashed, !note.isTemplate else {
                    throw StoreError.invalidJournal
                }
                let body = edit(note.body)
                guard body != note.body else { continue }
                edits.append(
                    NoteEdit(
                        id: id, expectedVersionID: note.versionID, title: note.title, body: body,
                        added: .init(label: name)))
            }
            guard !edits.isEmpty else { return }
            try await store.commitNotes(
                edits, messageKey: key, refs: .tag(path: path, count: edits.count), author: .agent, at: now())
        }
    }

    /// Runs a step of Ask's that changes notes without writing text, such as a move or Trash: open editors are saved
    /// first, then `check` and `body` run, `body` inside the step.
    func agentStep(
        _ step: AskStepWrite, notes noteIDs: [String], check: @MainActor () async throws -> Void = {},
        _ body: @MainActor () async throws -> Void
    ) async throws {
        if !noteIDs.isEmpty { try await requireRecovery(interactive: false) }
        // Also when a later store call of the step failed: the earlier ones are in the library.
        defer { if !noteIDs.isEmpty { notesChanged() } }
        try await held(noteIDs) {
            try await check()
            try await LocalStore.recordingStep(step) { try await body() }
        }
    }

    /// Undo on a change card: holds the editors of every note the step changed, the notes whose links followed a rename
    /// included, undoes the step in the store and reloads them (add-agent-tools D7). A note it created goes to Trash.
    func undoStep(_ id: String) async throws -> [UndoResult] {
        let noteIDs = try await store.askStepItems(id: id).filter { $0.kind == "note" }.map(\.id)
        if !noteIDs.isEmpty { try await requireRecovery() }
        let results = try await held(noteIDs) { try await store.undoStep(id: id, at: now()) }
        if !noteIDs.isEmpty { notesChanged() }
        return results
    }

    /// Inserts a template's expansion at `offset` in the note, with the template's taint runs (D16).
    func insertTemplate(_ templateID: String, into noteID: String, at offset: Int) async throws {
        guard let template = try await store.noteRecord(id: templateID) else { return }
        let templateRuns = try await store.noteTaintRuns(id: templateID)
        let days = self.days
        try await write("Insert Template", touching: [noteID]) { store, now in
            guard let note = try await store.noteRecord(id: noteID) else { throw StoreError.invalidJournal }
            let expansion = TemplateExpander.expand(
                template.body, title: note.title ?? "", date: now, calendar: days.calendar, locale: days.locale)
            let text = note.body as NSString
            let at = min(max(0, offset), text.length)
            let length = (expansion.text as NSString).length
            let body = text.replacingCharacters(in: NSRange(location: at, length: 0), with: expansion.text)
            var runs: [TaintRun] = try await store.noteTaintRuns(id: noteID).flatMap { run -> [TaintRun] in
                if run.end <= at { return [run] }
                if run.start >= at {
                    return [TaintRun(start: run.start + length, end: run.end + length, label: run.label)]
                }
                return [
                    TaintRun(start: run.start, end: at, label: run.label),
                    TaintRun(start: at + length, end: run.end + length, label: run.label),
                ]
            }
            runs += templateRuns.compactMap { run in
                expansion.run(start: run.start, end: run.end).map {
                    TaintRun(start: $0.start + at, end: $0.end + at, label: run.label)
                }
            }
            runs.sort { $0.start < $1.start }
            return try await store.commitNotes(
                [NoteEdit(id: noteID, expectedVersionID: note.versionID, title: note.title, body: body, runs: runs)],
                messageKey: "inserted-template", refs: .note(id: noteID), author: .owner, at: now)
        }
    }

    /// The id of the block at `blockRange` in the note, adding ` ^id` when it has none (D9). Nil when that block
    /// cannot carry an id.
    /// With `seed`, a new id is drawn from it, so it matches an id handed out before the write.
    func ensureBlockID(noteID: String, blockRange: NSRange, seed: UInt64? = nil) async throws -> String? {
        func ensure(_ body: String) -> BlockIDs.Result? {
            if let seed { return BlockIDs.ensure(in: body, blockRange: blockRange, seed: seed) }
            return BlockIDs.ensure(in: body, blockRange: blockRange)
        }
        guard let note = try await store.noteRecord(id: noteID), let result = ensure(note.body) else { return nil }
        guard result.change != nil else { return result.id }
        var id: String?
        try await write("Add Block Link", touching: [noteID]) { store, now in
            guard let note = try await store.noteRecord(id: noteID), let fresh = ensure(note.body) else {
                throw StoreError.invalidJournal
            }
            id = fresh.id
            guard let change = fresh.change else { return nil }
            return try await store.commitNotes(
                [NoteEdit(id: noteID, expectedVersionID: note.versionID, title: note.title, body: change.text)],
                messageKey: "added-block-id", refs: .note(id: noteID), author: .owner, at: now)
        }
        return id
    }

    /// The unlinked mentions of the note in other notes (D10): note id and each occurrence's range.
    func unlinkedMentions(of noteID: String) async throws -> [(candidate: MentionCandidate, ranges: [NSRange])] {
        guard let target = try await store.noteRecord(id: noteID) else { return [] }
        let terms = [target.title ?? ""] + HaloMarkdown.parse(target.body).aliases
        return try await store.unlinkedMentionCandidates(noteID: noteID).compactMap { candidate in
            let ranges = MentionFinder.mentions(of: terms, in: candidate.body)
            return ranges.isEmpty ? nil : (candidate, ranges)
        }
    }

    /// Turns one mention in `sourceNoteID` into a link to `targetNoteID` (Link, D10).
    func linkMention(in source: MentionCandidate, occurrence: NSRange, to targetNoteID: String) async throws {
        try await write("Link Mention", touching: [source.noteID]) { store, now in
            guard let target = try await store.noteRecord(id: targetNoteID), let title = target.title,
                let note = try await store.noteRecord(id: source.noteID), note.versionID == source.versionID,
                note.body.utf8.elementsEqual(source.body.utf8),
                try await store.unlinkedMentionCandidates(noteID: targetNoteID).contains(source),
                MentionFinder.mentions(of: [title] + HaloMarkdown.parse(target.body).aliases, in: note.body)
                    .contains(occurrence)
            else { return nil }
            let change = MentionLinker.link(occurrence: occurrence, in: note.body, title: title)
            guard !change.isEmpty else { return nil }
            return try await store.commitNotes(
                [NoteEdit(id: source.noteID, expectedVersionID: note.versionID, title: note.title, body: change.text)],
                messageKey: "linked-mention", refs: .note(id: source.noteID), author: .owner, at: now)
        }
    }

    /// Links every listed mention of the note in one change set (Link All, D10).
    func linkAllMentions(to targetNoteID: String) async throws {
        let mentions = try await unlinkedMentions(of: targetNoteID)
        let ids = Set(mentions.map(\.candidate.noteID))
        guard !ids.isEmpty else { return }
        try await write("Link All Mentions", touching: Array(ids)) { store, now in
            guard let target = try await store.noteRecord(id: targetNoteID), let title = target.title else {
                return nil
            }
            var edits: [NoteEdit] = []
            let currentMentions = try await self.unlinkedMentions(of: targetNoteID)
            for mention in currentMentions where ids.contains(mention.candidate.noteID) {
                guard let note = try await store.noteRecord(id: mention.candidate.noteID),
                    note.versionID == mention.candidate.versionID,
                    note.body.utf8.elementsEqual(mention.candidate.body.utf8)
                else { throw StoreError.conflict }
                var body = note.body
                // Last first, so the earlier ranges stay where they were.
                for range in mention.ranges.sorted(by: { $0.location > $1.location }) {
                    body = MentionLinker.link(occurrence: range, in: body, title: title).text
                }
                guard body != note.body else { continue }
                edits.append(
                    NoteEdit(id: note.id, expectedVersionID: note.versionID, title: note.title, body: body))
            }
            guard !edits.isEmpty else { return nil }
            return try await store.commitNotes(
                edits, messageKey: "linked-mention", refs: .note(id: targetNoteID), author: .owner, at: now)
        }
    }

    /// Writes an earlier version's text and runs as a new version (D14).
    func restore(noteID: String, versionID: String) async throws {
        try await write("Restore Version", touching: [noteID]) { store, now in
            try await store.restoreNoteVersion(id: noteID, versionID: versionID, at: now)
        }
    }

    /// Saves pending text, then names the current version (Save Version…, D14); a nil or blank name removes it.
    func nameVersion(noteID: String, name: String?) async throws {
        try await write("Name Version", touching: [noteID]) { store, now in
            try await store.nameNoteVersion(id: noteID, name: name, at: now)
        }
    }

    /// Marks a span of the note first-party (D8). Pending text is saved first, so the span is the stored one.
    func markOwn(noteID: String, range: NSRange) async throws {
        try await write("Mark as My Own Writing", touching: [noteID]) { store, now in
            try await store.markNoteAsOwn(
                id: noteID, start: range.location, end: range.location + range.length, author: .owner, at: now)
        }
    }

    /// Sets a front matter property's value, editing only its own lines (D4).
    func setProperty(noteID: String, name: String, value: PropertyValue) async throws {
        try await write("Change Property", touching: [noteID]) { store, now in
            guard let note = try await store.noteRecord(id: noteID) else { throw StoreError.invalidJournal }
            let body = FrontMatterEditor.setValue(value, for: name, in: note.body)
            guard body != note.body else { return nil }
            return try await store.commitNote(id: noteID, title: note.title, body: body, author: .owner, at: now)
        }
    }

    /// Sets a property name's type for the whole library (D4).
    func setPropertyType(name: String, type: StoredPropertyType) async throws {
        try await write("Change Property Type", touching: []) { store, now in
            try await store.setPropertyType(name: name, type: type, at: now)
        }
    }

    // MARK: Tags (D13)

    /// Tag…: adds `path` to each note's front matter `tags`.
    func tag(noteIDs: [String], path: String) async throws {
        guard TagEditor.isValidPath(path) else { throw StoreError.invalidTag }
        try await tagEdit("Tag", key: "tagged-notes", path: path, noteIDs: noteIDs) {
            TagEditor.adding(path: path, in: $0).text
        }
    }

    /// Remove Tag: drops `path` from front matter and the `#` of each body `#path`.
    func untag(noteIDs: [String], path: String) async throws {
        try await tagEdit("Remove Tag", key: "untagged-notes", path: path, noteIDs: noteIDs) {
            TagEditor.removing(path: path, includingDescendants: false, in: $0).text
        }
    }

    /// Rename Tag: rewrites `old` and the paths below it in every note that has them.
    func renameTag(from old: String, to new: String) async throws {
        guard TagEditor.isValidPath(new) else { throw StoreError.invalidTag }
        // A path another tag took since the sheet checked it is refused, never merged (library-views D11).
        let tags = try await store.tags().map { LibraryTag(id: $0.id, path: $0.path, noteCount: $0.noteCount) }
        let key = old.folding(options: [.caseInsensitive], locale: nil)
        if let renamed = tags.first(where: { $0.path.folding(options: [.caseInsensitive], locale: nil) == key }),
            OrganizationRules.renameTagError(new, tags: tags, except: renamed.id) != nil
        {
            throw StoreError.tagExists
        }
        let ids = try await store.noteIDs(taggedWith: old, includingDescendants: true)
        try await tagEdit("Rename Tag", key: "renamed-tag", path: new, noteIDs: ids) {
            TagEditor.renaming(from: old, to: new, in: $0).text
        }
    }

    /// Delete Tag: Remove Tag for `path` and the paths below it in every note that has them.
    func deleteTag(path: String) async throws {
        let ids = try await store.noteIDs(taggedWith: path, includingDescendants: true)
        try await tagEdit("Delete Tag", key: "deleted-tag", path: path, noteIDs: ids) {
            TagEditor.removing(path: path, includingDescendants: true, in: $0).text
        }
    }

    private func tagEdit(
        _ name: String, key: String, path: String, noteIDs: [String], edit: @escaping @Sendable (String) -> String
    ) async throws {
        guard !noteIDs.isEmpty else { return }
        try await write(name, touching: noteIDs) { store, now in
            var edits: [NoteEdit] = []
            for id in noteIDs {
                guard let note = try await store.noteRecord(id: id) else { continue }
                let body = edit(note.body)
                guard body != note.body else { continue }
                edits.append(NoteEdit(id: id, expectedVersionID: note.versionID, title: note.title, body: body))
            }
            guard !edits.isEmpty else { return nil }
            return try await store.commitNotes(
                edits, messageKey: key, refs: .tag(path: path, count: edits.count), author: .owner, at: now)
        }
    }

    // MARK: The write path and the undo bridge (D15)

    /// One store write: open notes it touches are saved and held, the write runs (once more after a conflict), the
    /// editors reload, and the change set gets one Undo named `name`.
    private func write(
        _ name: String, touching noteIDs: [String], interactive: Bool = true,
        _ operation: @escaping @MainActor (LocalStore, Date) async throws -> String?
    ) async throws {
        try await requireRecovery(interactive: interactive)
        let setID = try await held(noteIDs) {
            try await retryingConflict { try await operation(self.store, self.now()) }
        }
        notesChanged()
        if let setID { registerUndo(name: name, notes: noteIDs) { [setID] } }
    }

    private func requireRecovery(interactive: Bool = true) async throws {
        if canWriteNotes() { return }
        if interactive, await verifyRecovery(), canWriteNotes() { return }
        throw StoreError.recoveryRequired
    }

    private func retryingConflict<T>(_ operation: @MainActor () async throws -> T) async throws -> T {
        do {
            return try await operation()
        } catch StoreError.conflict {
            // Another write moved a note after this one read it; the operation reads the notes again.
            return try await operation()
        }
    }

    private func waitForHolds(on ids: Set<String>) async {
        while !heldNoteIDs.isDisjoint(with: ids) {
            await withCheckedContinuation { holdWaiters.append($0) }
        }
    }

    /// Hold every affected editor before flushing any of them. Keys typed during the save are queued too.
    private func held<T>(_ noteIDs: [String], _ body: @MainActor () async throws -> T) async throws -> T {
        let ids = Set(noteIDs)
        while !heldNoteIDs.isDisjoint(with: ids) { await waitForHolds(on: ids) }
        heldNoteIDs.formUnion(ids)
        defer {
            heldNoteIDs.subtract(ids)
            let waiting = holdWaiters
            holdWaiters.removeAll()
            for waiter in waiting { waiter.resume() }
        }
        let open = ids.compactMap { sessions[$0] }
        for session in open { session.beginBusy() }
        for session in open {
            guard await session.flush(whileBusy: true) else {
                for editor in open { editor.cancelBusy() }
                showSaveFailure()
                throw StoreError.invalidJournal
            }
        }
        do {
            let value = try await body()
            for session in open { await session.endBusy() }
            return value
        } catch {
            for session in open { await session.endBusy() }
            throw error
        }
    }

    /// The registration's own target, so a Redo that would do nothing can be removed alone.
    private final class UndoToken {}

    /// Registers an Undo that reverts the change sets `pending` yields. The store is an actor, so the handler starts
    /// a task and, synchronously inside the handler, registers the inverse: NSUndoManager files a registration as
    /// Redo only while `isUndoing` is true (library-views D12).
    @discardableResult
    private func registerUndo(
        name: String, notes: [String], _ pending: @escaping @MainActor () async throws -> [String]
    ) -> UndoToken? {
        guard let manager = undoManager() else { return nil }
        let token = UndoToken()
        manager.registerUndo(withTarget: token) { [weak self, token] _ in
            withExtendedLifetime(token) { self?.revert(name: name, notes: notes, pending) }
        }
        manager.setActionName(name)
        return token
    }

    private func revert(
        name: String, notes: [String], _ pending: @escaping @MainActor () async throws -> [String]
    ) {
        let operation: NoticeCatalog.LibraryOutcome.Revert = undoManager()?.isRedoing == true ? .redo : .undo
        let task = Task { () async throws -> (recorded: [String], notice: NoticeCatalog.LibraryOutcome?) in
            let sets = try await pending()
            return try await self.held(notes) {
                var recorded: [String] = []
                var failure: NoticeCatalog.LibraryOutcome.UndoFailure?
                var kept = false
                for id in sets.reversed() {
                    let result = try await self.store.undoChangeSet(id: id, at: self.now())
                    if let next = result.recordedChangeSetID { recorded.append(next) }
                    switch result.state {
                    case .tombstone: failure = .erased
                    case .expired: failure = .expired
                    case .available, .undone: break
                    }
                    if !result.keptFields.isEmpty { kept = true }
                }
                let notice: NoticeCatalog.LibraryOutcome? =
                    if let failure {
                        .revertUnavailable(operation, failure, partial: !recorded.isEmpty)
                    } else if kept {
                        .keptLaterChange(operation)
                    } else {
                        nil
                    }
                return (recorded, notice)
            }
        }
        let redo = registerUndo(name: name, notes: notes) { try await task.value.recorded }
        Task {
            do {
                let outcome = try await task.value
                if outcome.recorded.isEmpty, let redo { undoManager()?.removeAllActions(withTarget: redo) }
                if let notice = outcome.notice { undoNotice(notice) }
            } catch {
                if let redo { undoManager()?.removeAllActions(withTarget: redo) }
                undoNotice(.revertUnavailable(operation, .failed, partial: false))
                HaloLog.notes.notice("notes undo failed reason=\(DictationHistory.reason(error), privacy: .public)")
            }
            notesChanged()
        }
    }

    private enum CreationUndo: Sendable {
        case unchanged(String)
        case deleted
        case trashed(Created)
    }

    /// Register both inverses synchronously on the originating manager. Only the store operations suspend.
    private func registerCreationUndo(
        on manager: UndoManager, resolve: @escaping @MainActor (NotesCoordinator) async throws -> LinkTarget,
        creation: Task<LinkTarget, any Error>
    ) {
        let token = UndoToken()
        manager.registerUndo(withTarget: token) { [weak self, weak manager, token] _ in
            withExtendedLifetime(token) {
                guard let self, let manager else { return }
                let undone = Task { () throws -> CreationUndo in
                    let target = try await creation.value
                    guard case .created(let created) = target else { return .unchanged(target.id) }
                    guard await self.closeIfOpen(created.id),
                        let record = try await self.store.noteRecord(id: created.id)
                    else { throw StoreError.invalidJournal }
                    // One with a memory goes to Trash, where the memory and the answers that used it stay for now.
                    if record.versionID == created.version,
                        try await self.store.deleteUnrememberedNote(id: created.id)
                    {
                        self.notesChanged()
                        return .deleted
                    }
                    try await self.store.trashNote(id: created.id, at: self.now())
                    self.notesChanged()
                    return .trashed(created)
                }
                self.registerCreationRedo(on: manager, resolve: resolve, undone: undone)
            }
        }
        manager.setActionName("New Note")
        Task { [weak manager] in
            // An existing daily note (including a concurrent winner) adds no creation action to the group.
            if case .existing = try? await creation.value { manager?.removeAllActions(withTarget: token) }
        }
    }

    private func registerCreationRedo(
        on manager: UndoManager, resolve: @escaping @MainActor (NotesCoordinator) async throws -> LinkTarget,
        undone: Task<CreationUndo, any Error>
    ) {
        let token = UndoToken()
        manager.registerUndo(withTarget: token) { [weak self, weak manager, token] _ in
            withExtendedLifetime(token) {
                guard let self, let manager else { return }
                let redone = Task { () throws -> LinkTarget in
                    switch try await undone.value {
                    case .unchanged(let id):
                        return .existing(id)
                    case .deleted:
                        return try await resolve(self)
                    case .trashed(let created):
                        try await self.store.restoreNote(id: created.id, at: self.now())
                        self.notesChanged()
                        // Keep the original version so subsequent Undo cannot purge an edited target.
                        return .created(created)
                    }
                }
                self.registerCreationUndo(on: manager, resolve: resolve, creation: redone)
            }
        }
        manager.setActionName("New Note")
    }

    private func closeIfOpen(_ noteID: String) async -> Bool {
        await waitForHolds(on: [noteID])
        guard let session = sessions[noteID] else { return true }
        guard await session.close() else {
            showSaveFailure()
            return false
        }
        sessions[noteID] = nil
        noteClosed(noteID)
        return true
    }
}

/// A discard's answer to "still wanted?", set by an open of the note and read inside the store's transaction.
nonisolated final class DiscardVeto: Sendable {
    private let vetoed = Mutex(false)

    func veto() { vetoed.withLock { $0 = true } }

    var isVetoed: Bool { vetoed.withLock { $0 } }
}
