import AppKit
import HaloCore
import HaloData
import HaloUI

/// One open note (add-notes-editor D7, D8, D15): the editor's text, its pending save and its provenance. It commits
/// the editor's text and taint runs after 2 s without an edit (from a utility task, waiting while a dictation runs,
/// D22), and at once on blur, a mode switch, close, terminate and before any Halo write to the note (`flush`). The
/// commit runs off the main thread; the editor keeps taking input, and typing that lands during a commit goes into
/// the next one.
@MainActor final class NoteSession {
    static let idleDelay = Duration.seconds(2)

    let noteID: String
    let view: HaloTextView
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
    private var inFlight: Task<Void, Never>?
    private var observer: (any NSObjectProtocol)?
    private var closed = false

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

    /// Loads the stored body and its runs into the editor (outside Undo) and starts following edits.
    func load() async throws {
        guard let record = try await store.noteRecord(id: noteID) else { throw StoreError.invalidJournal }
        let runs = try await store.noteTaintRuns(id: noteID)
        title = record.title
        savedBody = record.body
        savedRuns = runs.map(Self.editorRun)
        view.load(record.body, runs: savedRuns)
        guard observer == nil else { return }
        observer = NotificationCenter.default.addObserver(
            forName: NSText.didChangeNotification, object: view, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.textDidChange() }
        }
    }

    /// An edit: the idle save starts again from now.
    func textDidChange() {
        guard !closed else { return }
        editGeneration += 1
        idleTask?.cancel()
        let clock = self.clock
        let gate = self.gate
        idleTask = Task(priority: .utility) { [weak self] in
            do {
                try await clock.sleep(for: Self.idleDelay)
            } catch {
                return
            }
            await gate?.waitUntilOpen()
            guard !Task.isCancelled else { return }
            await self?.commitPending()
        }
    }

    /// Commits pending text now at the caller's priority, after any commit already running. Blur, a mode switch,
    /// close, terminate and the coordinator call it; it never waits for the dictation gate.
    func flush() async {
        idleTask?.cancel()
        idleTask = nil
        await commitPending()
    }

    /// The editor lost focus.
    func didBlur() async { await flush() }

    /// The editor is switching between source and the Reading view.
    func willSwitchMode() async { await flush() }

    /// Saves pending text and stops following edits.
    func close() async {
        await flush()
        closed = true
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
    }

    // MARK: Busy (D15)

    /// A Halo write to this note starts: the editor is read-only until `endBusy`.
    func beginBusy() {
        view.isBusy = true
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
            }
        } catch {
            HaloLog.notes.notice("notes reload failed reason=\(DictationHistory.reason(error), privacy: .public)")
        }
        // The reload is the stored text, so nothing is pending until the waiting keys replay.
        savedGeneration = editGeneration
        view.isBusy = false
        didSave?()
    }

    // MARK: Commit

    private func commitPending() async {
        while let running = inFlight { await running.value }
        guard hasPendingEdits, !view.isBusy else { return }
        let generation = editGeneration
        // A native copy: the view's string is bridged from its text storage, which keeps changing.
        var body = view.string
        body.makeContiguousUTF8()
        let editorRuns = view.taintRuns
        // An edit typed and taken back leaves nothing to save; the store refuses an empty change set.
        guard body != savedBody || editorRuns != savedRuns else {
            saved(generation, body: body, runs: editorRuns)
            return
        }
        let title = self.title
        let instant = now()
        let store = self.store
        let id = noteID
        let runs = editorRuns.map(Self.storeRun)
        let task = Task { [weak self] in
            do {
                try await store.commitNote(id: id, title: title, body: body, author: .owner, runs: runs, at: instant)
                self?.saved(generation, body: body, runs: editorRuns)
                self?.didSave?()
            } catch StoreError.invalidJournal where body == self?.savedBody {
                // The same text and taint the store holds, written another way: nothing to save.
                self?.saved(generation, body: body, runs: editorRuns)
            } catch {
                HaloLog.notes.notice("notes save failed reason=\(DictationHistory.reason(error), privacy: .public)")
            }
            self?.inFlight = nil
        }
        inFlight = task
        await task.value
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
