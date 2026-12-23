import AppKit
import HaloCore
import HaloData
import HaloNotes
import HaloUI

/// One open note (add-notes-editor D7, D8, D15): the editor's text, its pending save and its provenance. It commits
/// the editor's text and taint runs after 2 s without an edit, and at least every 10 s while edits keep coming (from
/// utility tasks, waiting while a dictation runs, D22), and at once on blur, a mode switch, close, terminate and before any Halo write to the note (`flush`). The
/// commit runs off the main thread; the editor keeps taking input, and typing that lands during a commit goes into
/// the next one.
@MainActor final class NoteSession {
    static let idleDelay = Duration.seconds(2)
    /// The longest unsaved typing can wait: continuous typing with no 2 s pause still commits this often.
    static let maximumDelay = Duration.seconds(10)

    let noteID: String
    private(set) var view: HaloTextView
    /// The note's title as this session last loaded, saved or reloaded it; a rename through the coordinator updates
    /// it on reload. A save keeps the stored title.
    var title: String? { base.title }
    /// Called after a save or a reload wrote new text to the store (the note view's history and links follow it).
    var didSave: (@MainActor () -> Void)?

    private let store: LocalStore
    private let clock: any Clock<Duration>
    private let gate: NotesWorkGate?
    private let now: @MainActor () -> Date
    /// Bumped by every edit; the text is saved when `savedGeneration` caught up with it.
    private var editGeneration = 0
    private var savedGeneration = 0
    /// The text and runs the store holds, as last loaded or saved.
    private var savedBody = ""
    private var savedRuns: [EditorTaintRun] = []
    /// The version and title `savedBody` belongs to: a save is written only while the note is still there (D15).
    private var base = NoteBase(versionID: nil, title: nil)
    private var idleTask: Task<Void, Never>?
    /// Started by the first edit after a save, cleared by the next commit.
    private var maximumTask: Task<Void, Never>?
    private var inFlight: Task<Bool, Never>?
    private var observer: (any NSObjectProtocol)?
    /// Earlier views of this note the session moved away from (a link back to the note, Today opened again). They
    /// stay read-only, keys typed in them wait, and they follow the session's text after each save or reload, until
    /// the owner acts in one and it takes the session back (D15).
    private var mirrors: [WeakTextView] = []
    private var closed = false
    private(set) var retainedDraft = false

    init(
        noteID: String, view: HaloTextView, store: LocalStore, clock: any Clock<Duration> = ContinuousClock(),
        gate: NotesWorkGate? = nil, now: @escaping @MainActor () -> Date = Date.init
    ) {
        self.noteID = noteID
        self.view = view
        self.store = store
        self.clock = clock
        self.gate = gate
        self.now = now
    }

    /// Whether the editor holds text that is not saved yet.
    var hasPendingEdits: Bool { editGeneration != savedGeneration }
    /// Whether a maximum wait is running (tests).
    var hasScheduledMaximum: Bool { maximumTask != nil }
    var hasWorkInFlight: Bool { inFlight != nil || view.isBusy || view.pendingAttachmentPaste != nil }

    /// Loads the stored body and its runs into the editor (outside Undo) and starts following edits.
    /// `keepingPosition` changes an editor that already shows the note by the smallest edit, keeping its selection
    /// and scroll position (a view the owner returns to with Back).
    func load(keepingPosition: Bool = false) async throws {
        guard let record = try await store.noteRecord(id: noteID) else { throw StoreError.invalidJournal }
        let runs = try await store.noteTaintRuns(id: noteID)
        base = NoteBase(versionID: record.versionID, title: record.title)
        savedBody = record.body
        savedRuns = runs.map(Self.editorRun)
        if keepingPosition {
            view.reload(record.body, runs: savedRuns)
            // A view another session left behind takes input again, keys that waited included.
            view.isBusy = false
        } else {
            view.load(record.body, runs: savedRuns)
        }
        observeEdits()
    }

    /// The note's one session moves to `editor` with the text it holds, saved or not: a reopened note shows its
    /// unsaved draft, and a second view of an open note (a link back to it, Today opened again) takes the session
    /// over, so an older view never saves its stale text (D7, D15). `keepingPosition` as in `load`.
    func moveDraft(to editor: HaloTextView, keepingPosition: Bool = false) {
        let left = view
        // Dictation that waited in the view being left lands in its text first, so it moves with the draft (D4).
        let stranded = left !== editor ? left.landPendingDictation() : []
        if keepingPosition {
            editor.reload(left.string, runs: left.taintRuns)
        } else {
            editor.load(left.string, runs: left.taintRuns)
        }
        stopObservingEdits()
        view = editor
        retainedDraft = false
        mirrors.removeAll { $0.view == nil || $0.view === editor || $0.view === left }
        if left !== editor {
            left.isBusy = true
            mirrors.append(WeakTextView(view: left))
        }
        // Keys typed in this view while another view held the session apply now, to the current text.
        editor.isBusy = false
        observeEdits()
        for text in stranded { editor.insert(text) }
    }

    /// Earlier views of the note show the session's text (after a save, a reload or a move).
    private func refreshMirrors() {
        mirrors.removeAll { $0.view == nil }
        guard !mirrors.isEmpty else { return }
        let text = view.string
        let runs = view.taintRuns
        for mirror in mirrors.compactMap(\.view) { mirror.reload(text, runs: runs) }
    }

    private func observeEdits() {
        guard observer == nil else { return }
        observer = NotificationCenter.default.addObserver(
            forName: NSText.didChangeNotification, object: view, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.textDidChange() }
        }
    }

    /// An edit: the idle save starts again from now; the maximum wait keeps running from the first unsaved edit.
    func textDidChange() {
        guard !closed else { return }
        editGeneration += 1
        idleTask?.cancel()
        idleTask = scheduledCommit(after: Self.idleDelay)
        if maximumTask == nil { maximumTask = scheduledCommit(after: Self.maximumDelay, isMaximum: true) }
    }

    private func scheduledCommit(after delay: Duration, isMaximum: Bool = false) -> Task<Void, Never> {
        let clock = self.clock
        let gate = self.gate
        return Task(priority: .utility) { [weak self] in
            do {
                try await clock.sleep(for: delay)
            } catch {
                return
            }
            await gate?.waitUntilOpen()
            guard !Task.isCancelled else { return }
            // A commit that cannot run now (the editor is busy) leaves the next edit to start a new maximum wait.
            if isMaximum { self?.maximumTask = nil }
            _ = await self?.commitPending()
        }
    }

    private func cancelScheduledCommits() {
        idleTask?.cancel()
        idleTask = nil
        maximumTask?.cancel()
        maximumTask = nil
    }

    /// Commits pending text now at the caller's priority, after any commit already running. Blur, a mode switch,
    /// close, terminate and the coordinator call it; it never waits for the dictation gate.
    @discardableResult
    func flush(whileBusy: Bool = false) async -> Bool {
        cancelScheduledCommits()
        guard await commitPending(whileBusy: whileBusy) else { return false }
        return !hasPendingEdits
    }

    /// Quit waits until the editor can be read. A false result means a commit failed, not that work is pending.
    func flushForQuit() async -> Bool {
        cancelScheduledCommits()
        return await commitPending(waitForEditor: true)
    }

    func waitForEditorWork() async {
        while hasWorkInFlight {
            await view.waitUntilNotBusy()
            await drainAttachmentPastes()
            _ = await inFlight?.value
        }
    }

    /// The editor lost focus.
    func didBlur() async { await flush() }

    /// The editor is switching between source and the Reading view.
    func willSwitchMode() async { await flush() }

    /// Saves pending text and stops following edits.
    func close() async -> Bool {
        let editor = view
        await drainAttachmentPastes()
        // Dictation still waiting for a composition lands before the save; words a Halo write still holds land when
        // it ends (D4).
        let stranded = view.landPendingDictation()
        if !stranded.isEmpty {
            for text in stranded { view.insert(text) }
            await view.waitUntilNotBusy()
        }
        let saved = await flush()
        guard view === editor else { return false }
        guard saved else {
            retainedDraft = true
            return false
        }
        closed = true
        stopObservingEdits()
        return true
    }

    func drainAttachmentPastes() async {
        while let pending = view.pendingAttachmentPaste { await pending.value }
    }

    private func stopObservingEdits() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
    }

    // MARK: Busy (D15)

    /// A Halo write to this note starts: the editor is read-only until `endBusy`.
    func beginBusy() {
        view.isBusy = true
    }

    /// Release a hold that could not save, without replacing the unsaved draft.
    func cancelBusy() {
        view.isBusy = false
    }

    /// The write ended: the editor shows the stored body by the smallest edit (selection and scroll kept), then
    /// takes input again, replaying keys and dictation that waited.
    func endBusy() async {
        do {
            if let record = try await store.noteRecord(id: noteID) {
                let runs = try await store.noteTaintRuns(id: noteID)
                base = NoteBase(versionID: record.versionID, title: record.title)
                savedBody = record.body
                savedRuns = runs.map(Self.editorRun)
                view.reload(record.body, runs: savedRuns)
                savedGeneration = editGeneration
                refreshMirrors()
            }
        } catch {
            HaloLog.notes.notice("notes reload failed reason=\(DictationHistory.reason(error), privacy: .public)")
        }
        // Replaying waiting input can make the session dirty again.
        view.isBusy = false
        didSave?()
    }

    // MARK: Commit

    private func commitPending(whileBusy: Bool = false, waitForEditor: Bool = false) async -> Bool {
        while true {
            if let running = inFlight {
                guard await running.value else { return false }
            } else if waitForEditor, hasWorkInFlight {
                await waitForEditorWork()
            } else {
                break
            }
        }
        guard hasPendingEdits, whileBusy || !view.isBusy else { return !hasPendingEdits }
        let generation = editGeneration
        // This commit takes every edit so far; the next edit starts a new maximum wait. A task cancelled here may be
        // the caller itself, which only stops its sleep, never this commit.
        maximumTask?.cancel()
        maximumTask = nil
        // A native copy: the view's string is bridged from its text storage, which keeps changing.
        var body = view.string
        body.makeContiguousUTF8()
        let editorRuns = view.taintRuns
        // An edit typed and taken back leaves nothing to save; the store refuses an empty change set.
        guard !body.utf8.elementsEqual(savedBody.utf8) || editorRuns != savedRuns else {
            saved(generation, body: body, runs: editorRuns)
            return true
        }
        let base = self.base
        let instant = now()
        let store = self.store
        let id = noteID
        let runs = editorRuns.map(Self.storeRun)
        let task = Task { [weak self] in
            defer { self?.inFlight = nil }
            do {
                let next: SavedNote
                do {
                    next = try await store.saveNote(id: id, base: base, body: body, runs: runs, at: instant)
                } catch StoreError.conflict {
                    // A rename moved the note but left the text this editor started from: save on top of it.
                    // Text that changed behind the editor is never saved over; the draft stays unsaved.
                    guard let moved = try await self?.movedBase() else { throw StoreError.conflict }
                    next = try await store.saveNote(id: id, base: moved, body: body, runs: runs, at: instant)
                }
                self?.base = next.base
                self?.saved(generation, body: body, runs: editorRuns)
                self?.adopt(next.runs.map(Self.editorRun), sent: editorRuns, body: body)
                self?.refreshMirrors()
                self?.didSave?()
                return true
            } catch {
                HaloLog.notes.notice("notes save failed reason=\(DictationHistory.reason(error), privacy: .public)")
                return false
            }
        }
        inFlight = task
        return await task.value
    }

    /// The note's base now, when its stored text and runs are still the ones this editor last saved or loaded.
    private func movedBase() async throws -> NoteBase? {
        guard let record = try await store.noteRecord(id: noteID) else { return nil }
        let runs = try await store.noteTaintRuns(id: noteID).map(Self.editorRun)
        guard record.body.utf8.elementsEqual(savedBody.utf8), runs == savedRuns else { return nil }
        return NoteBase(versionID: record.versionID, title: record.title)
    }

    private func saved(_ generation: Int, body: String, runs: [EditorTaintRun]) {
        savedGeneration = max(savedGeneration, generation)
        savedBody = body
        savedRuns = runs
    }

    /// The runs the store keeps for `body`, which can be higher than the editor sent where the save left a labelled
    /// line whole (add-change-journal D5). The editor shows the raised labels, so its next save sends them and a raised
    /// label stays raised. Units edited since the save keep the editor's labels; text edited since is mapped by the
    /// one smallest edit, and a unit inside it is left as it is.
    private func adopt(_ stored: [EditorTaintRun], sent: [EditorTaintRun], body: String) {
        savedRuns = stored
        guard stored != sent else { return }
        let length = body.utf16.count
        let raised = Self.labels(stored, count: length)
        let before = Self.labels(sent, count: length)
        let current = view.string
        var labels = Self.labels(view.taintRuns, count: current.utf16.count)
        let change = TextChange.difference(from: body, to: current)
        var changed = false
        for index in raised.indices where Self.rank(raised[index]) > Self.rank(before[index]) {
            var mapped: Int? = index
            if let change {
                let end = change.range.location + change.range.length
                let delta = change.replacement.utf16.count - change.range.length
                mapped = index < change.range.location ? index : index >= end ? index + delta : nil
            }
            guard let mapped, labels.indices.contains(mapped), Self.rank(labels[mapped]) < Self.rank(raised[index])
            else { continue }
            labels[mapped] = raised[index]
            changed = true
        }
        if changed { view.reload(current, runs: Self.runs(labels)) }
    }

    private static func labels(_ runs: [EditorTaintRun], count: Int) -> [EditorTaint] {
        var labels = Array(repeating: EditorTaint.firstParty, count: count)
        for run in runs where run.start >= 0 && run.end <= count {
            for index in run.start..<run.end { labels[index] = run.label }
        }
        return labels
    }

    private static func runs(_ labels: [EditorTaint]) -> [EditorTaintRun] {
        var runs: [EditorTaintRun] = []
        for (index, label) in labels.enumerated() where label != .firstParty {
            if let last = runs.last, last.end == index, last.label == label {
                runs[runs.count - 1].end = index + 1
            } else {
                runs.append(EditorTaintRun(start: index, end: index + 1, label: label))
            }
        }
        return runs
    }

    private static func rank(_ label: EditorTaint) -> Int {
        switch label {
        case .firstParty: 0
        case .mixed: 1
        case .thirdParty: 2
        }
    }

    private struct WeakTextView {
        weak var view: HaloTextView?
    }

    static func editorRun(_ run: TaintRun) -> EditorTaintRun {
        EditorTaintRun(start: run.start, end: run.end, label: EditorTaint(rawValue: run.label.rawValue) ?? .thirdParty)
    }

    static func storeRun(_ run: EditorTaintRun) -> TaintRun {
        TaintRun(start: run.start, end: run.end, label: TaintLabel(rawValue: run.label.rawValue) ?? .thirdParty)
    }
}
