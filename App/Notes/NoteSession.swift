import AppKit
import HaloCore
import HaloData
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
    /// The title the next commit writes; a rename through the coordinator updates it on reload.
    private(set) var title: String?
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
    private var idleTask: Task<Void, Never>?
    /// Started by the first edit after a save, cleared by the next commit.
    private var maximumTask: Task<Void, Never>?
    private var inFlight: Task<Bool, Never>?
    private var observer: (any NSObjectProtocol)?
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
    func load() async throws {
        guard let record = try await store.noteRecord(id: noteID) else { throw StoreError.invalidJournal }
        let runs = try await store.noteTaintRuns(id: noteID)
        title = record.title
        savedBody = record.body
        savedRuns = runs.map(Self.editorRun)
        view.load(record.body, runs: savedRuns)
        observeEdits()
    }

    /// Reopening a note with an unsaved draft must show that draft, not the stored revision.
    func moveDraft(to editor: HaloTextView) {
        editor.load(view.string, runs: view.taintRuns)
        stopObservingEdits()
        view = editor
        retainedDraft = false
        observeEdits()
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
                title = record.title
                savedBody = record.body
                savedRuns = runs.map(Self.editorRun)
                view.reload(record.body, runs: savedRuns)
                savedGeneration = editGeneration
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
        let title = self.title
        let instant = now()
        let store = self.store
        let id = noteID
        let runs = editorRuns.map(Self.storeRun)
        let task = Task { [weak self] in
            defer { self?.inFlight = nil }
            do {
                try await store.commitNote(id: id, title: title, body: body, author: .owner, runs: runs, at: instant)
                self?.saved(generation, body: body, runs: editorRuns)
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

    private func saved(_ generation: Int, body: String, runs: [EditorTaintRun]) {
        savedGeneration = max(savedGeneration, generation)
        savedBody = body
        savedRuns = runs
    }

    static func editorRun(_ run: TaintRun) -> EditorTaintRun {
        EditorTaintRun(start: run.start, end: run.end, label: EditorTaint(rawValue: run.label.rawValue) ?? .thirdParty)
    }

    static func storeRun(_ run: EditorTaintRun) -> TaintRun {
        TaintRun(start: run.start, end: run.end, label: TaintLabel(rawValue: run.label.rawValue) ?? .thirdParty)
    }
}
