import AppKit
import HaloCore
import HaloPlatform
import HaloUI
import Observation
import SwiftUI

/// Voice commands (add-voice-commands): takes what the dictation controller heard or the person typed, reads the note or
/// the text selected in another app, shows the preview and writes the result only when the person accepts it. A
/// question goes to Quick Ask instead, unsent. The command, its source
/// and its result live here until the panel closes, and nowhere else; after a replacement in another app, the original
/// lives only in the Undo toast's actions until that toast goes.
@MainActor @Observable final class CommandController {
    /// A command that turned out to be a question (D12).
    struct Question: Equatable {
        var words: String
        /// Where the words came from, for Ask's memory: the words as Halo heard them, and no mark for any other.
        var origins: [AskInputSpan]
        /// The text that was selected; nil when nothing was.
        var selection: String?
        /// The selection is the person's own writing, so Ask need not take it for somebody else's.
        var isOwnWriting: Bool
    }

    struct Dependencies {
        /// What has the keyboard in Halo now; `.elsewhere` in another app.
        var capture: @MainActor () -> NoteCommandTarget.Capture
        var postNotice: @MainActor (_ title: String, _ detail: String?) -> Void
        var openModels: @MainActor () -> Void
        /// Fills Quick Ask with the question and shows it, never sent. False when Quick Ask holds a draft.
        var openQuestion: @MainActor (Question) -> Bool = { _ in false }
        var copy: @MainActor (String) -> Bool = CommandController.writeToPasteboard
        var visibleFrame: @MainActor (CGRect) -> CGRect? = CommandController.visibleFrame(for:)
        var present: @MainActor (CommandPanel) -> Void = { $0.makeKeyAndOrderFront(nil) }
        var isPanelKey: @MainActor (CommandPanel) -> Bool = { $0.isKeyWindow }
        var announce: @MainActor (String) -> Void = CommandController.announce(_:)
        /// Other apps (slice 2). The default reaches none: commands stay in notes.
        var apps = AppCommandTarget.Access()
        var postToast: @MainActor (NoticeCenter.FeatureToast) -> Void = { _ in }
        var retireToast: @MainActor (_ key: String) -> Void = { _ in }
        /// The guide to the permission typing needs, which a command in another app needs too.
        var openTypingGuide: @MainActor () -> Void = {}
        /// System Settings at Paste from Other Apps, for the failed Undo the clipboard setting stopped (round 3).
        var openClipboardSettings: @MainActor () -> Void = {}
        var hide: @MainActor (CommandPanel) -> Void = { $0.orderOut(nil) }
        /// The originals behind this controller's toasts.
        var originals = CommandOriginal.Count()
    }

    /// The Edit and status menus' item for a typed command.
    static let menuTitle = "Give a Command\u{2026}"
    /// Whether that item is on: voice commands are, and no dictation is running, whose words would go into the panel's
    /// field.
    static func canGiveCommand(isOn: Bool, during state: DictationState) -> Bool {
        guard isOn else { return false }
        return switch state {
        case .listening, .paused, .finalizing: false
        case .idle, .inserted, .failed: true
        }
    }
    /// In Halo, outside a note; or anywhere in the store edition, which has no Accessibility API.
    static let elsewhereNotice =
        HaloEdition.isAppStore
        ? "In this edition voice commands work in Halo's notes."
        : "Voice commands work in notes and in other apps."
    static let emptyNotice = "Select the text you want to change, then try again."
    static let noFieldNotice = "Click where the text should go, or select the text you want to change, then try again."
    static let terminalNotice = "Voice commands don't work in a terminal."
    static let addressBarNotice = "Voice commands don't work in the address bar."
    static let unreadableNotice = "Halo can't read the selection here. Copy it into a note and try there."
    static let passwordNotice = "Voice commands don't work in a password field."
    static let copiedTitle = "Copied instead"
    static func notAllowedNotice(_ app: String) -> String { "Halo can't work with text in \(app) yet." }
    static func replacedTitle(_ app: String) -> String { "Replaced in \(app)" }
    static func insertedTitle(_ app: String) -> String { "Inserted in \(app)" }
    static func undoFailedTitle(_ app: String) -> String { "Couldn't undo in \(app)" }
    static func undoneTitle(_ app: String) -> String { "Undone in \(app)" }
    /// Halo held a copy of the clipboard and could not put it back: the clipboard privacy setting changed, or the
    /// pasteboard refused it. Said, so the change is never silent (round 2).
    static let clipboardNotRestoredDetail = "Your clipboard couldn't be put back."
    /// Undo pastes only when it can put the clipboard back, and the macOS setting does not let Halo read it (round 2,
    /// note 6). Diagnostics names the same setting. Short enough to show in full in the toast (round 3).
    static let undoPolicyDetail =
        "macOS blocked Halo from reading your clipboard. Turn on Halo in Privacy & Security, Paste from Other Apps, or copy your original."
    static let undoFailedDetail = "Press \u{2318}Z there, or copy your original text."
    /// A draft went where nothing was, so there is no original to copy.
    static let undoFailedDraftDetail = "Press \u{2318}Z there to take the text out."
    static let unverifiedDetail = "Halo couldn't check it. Press \u{2318}Z there to undo."
    /// The field took the result, but it gives no position: Halo matched the words it read, not where they were.
    static let noRangeDetail = "Halo checked the words, not where they were. Press \u{2318}Z there to undo."
    static func copiedDetail(_ app: String) -> String { "Press \u{2318}V in \(app) to paste the result." }
    /// Every command notice shares one key, so a newer one replaces the older.
    static let noticeKey = "commands.notice"
    /// The Undo toast and its follow-up share one key: a newer one retires the older's actions and its original.
    static let replacedKey = "commands.replaced"
    static let readingNotice = "Switch to editing to use a command here."
    static let readOnlyNotice = "Halo can't change this note now."

    /// The panel before its content was measured: the height it has while the model loads.
    private static let firstHeight: CGFloat = 136

    private(set) var isPresented = false
    /// The words in the panel: what Halo heard or the person typed, or what the person made of them.
    /// The panel's field cannot tell typing from a paste, so an edit leaves only the words that stayed with a mark.
    var instruction = "" { didSet { origins = origins.carried(from: oldValue, to: instruction) } }
    @ObservationIgnored private var origins: [AskInputSpan] = []
    private(set) var isEditing = false
    /// Give a Command… waits for its words (slice 3).
    private(set) var isTyping = false
    private(set) var isApplying = false
    private(set) var refusal: CommandPanelState.Refusal?
    private(set) var copied = false

    let runner: CommandRunner
    @ObservationIgnored let panel = CommandPanel()
    @ObservationIgnored private let dependencies: Dependencies
    @ObservationIgnored private(set) var target: CommandTarget?
    /// What a command was begun on: what had the keyboard in Halo, the panel's own target, or a read of another app.
    private enum Begun {
        case capture(NoteCommandTarget.Capture)
        case target(CommandTarget)
        case reading(Task<CommandSelection.Result, Never>, FrontmostApp)
    }
    /// The command being spoken, or typed, and what it was begun on.
    @ObservationIgnored private var spoken: (id: UUID, begun: Begun)?
    /// A command whose words arrived while its read of another app was still running.
    @ObservationIgnored private var heardID: UUID?
    @ObservationIgnored private var reading: Task<Void, Never>?
    @ObservationIgnored private var undoing: Task<Void, Never>?
    /// Every Undo not yet finished, each pressed on its own toast: retiring them clears each one's `wanted`, so its
    /// write stops before the chord (round 2), and empties each one's box, so a waiting Undo keeps no original (spec
    /// "The original goes"). Each removes itself when it finishes (undo box audit 1).
    @ObservationIgnored private var pendingUndos: [PendingUndo] = []
    /// Cleared when the panel closes or runs again, so Replace's write stops before the chord (round 2).
    @ObservationIgnored private var acceptWanted: AppCommandTarget.Wanted?
    /// Counts lock, sleep, quit and the target app quitting: a Replace that lands after one of them posts no toast, so
    /// no original outlives the drop.
    @ObservationIgnored private var drops = 0
    /// Quits per app pid while a Replace is being written: one that lands after its own app quit posts nothing, even
    /// when its panel is gone (round 5). Emptied when no Replace is being written, so it does not grow with every app
    /// that quits (round 7).
    @ObservationIgnored private(set) var appQuits: [pid_t: Int] = [:]
    /// Replaces being written now, a retired one past its chord included.
    @ObservationIgnored private var replacesWriting = 0
    /// The app of the live Undo toast, so its quitting retires it. A pid only: no text.
    @ObservationIgnored private var replacedPID: pid_t?
    /// Changes on `drop()`, so an Undo that was running posts nothing after it.
    @ObservationIgnored private var generation = 0
    /// Changes when the panel closes or runs again, so an accept that waited for the note finds out.
    @ObservationIgnored private var presentation = 0
    @ObservationIgnored private var height = firstHeight
    @ObservationIgnored private var placed: CGRect?
    @ObservationIgnored private var announced: CommandPanelState?
    @ObservationIgnored private var accepting: Task<Void, Never>?
    @ObservationIgnored private var observers: [(NotificationCenter, any NSObjectProtocol)] = []

    init(runner: CommandRunner, dependencies: Dependencies) {
        self.runner = runner
        self.dependencies = dependencies
        panel.onReturn = { [weak self] in self?.pressReturn() }
        panel.onRunAgain = { [weak self] in self?.runAgain() }
        panel.onEscape = { [weak self] in self?.close() }
        panel.onStop = { [weak self] in self?.stop() }
        panel.onCopy = { [weak self] in self?.copyResult() }
        runner.onQuestion = { [weak self] in self?.openQuestion() }
    }

    isolated deinit {
        for (center, observer) in observers { center.removeObserver(observer) }
    }

    // MARK: From the dictation controller

    /// The hold became a command: what it works on is what has the keyboard now. An open panel with the keyboard keeps
    /// its own target, because no note or field has the focus then. In another app the selection is read now, once,
    /// while the person speaks (D10).
    func began(_ id: UUID) {
        if isPresented, dependencies.isPanelKey(panel), let target {
            spoken = (id, .target(target))
            return
        }
        let capture = dependencies.capture()
        let apps = dependencies.apps
        if case .elsewhere = capture, let app = apps.frontmost(), app.pid != apps.ownPID {
            spoken = (id, .reading(Task { await apps.read(app) }, app))
        } else {
            spoken = (id, .capture(capture))
        }
    }

    func heard(_ utterance: CommandUtterance) { begin(utterance.sessionID, words: utterance.words) }

    /// Give a Command… (slice 3): everything the gesture does, with a field for the words instead of speech.
    func giveCommand() {
        let id = UUID()
        began(id)
        begin(id, words: nil)
    }

    /// The command that began as `id` has its words, or nil for a field to type them in.
    private func begin(_ id: UUID, words: String?) {
        guard let spoken, spoken.id == id else { return }
        self.spoken = nil
        // A new command retires the Undo toast of the last one, and its original with it, and a Replace still waiting
        // for its chord: the panel, hidden while it waited, closes and nothing is written (round 3, note 5).
        retireReplaced()
        if acceptWanted != nil { close() }
        heardID = nil
        reading?.cancel()
        switch spoken.begun {
        case .target(let target): open(target, instruction: words)
        case .capture(.note(let target)): open(.note(target), instruction: words)
        case .capture(.reading): dependencies.postNotice(Self.readingNotice, nil)
        case .capture(.readOnly): dependencies.postNotice(Self.readOnlyNotice, nil)
        case .capture(.elsewhere): dependencies.postNotice(Self.elsewhereNotice, nil)
        case .reading(let read, let app):
            heardID = id
            reading = Task { [weak self] in
                let result = await read.value
                guard let self, self.heardID == id else { return }
                self.heardID = nil
                self.handle(result, app: app, instruction: words)
            }
        }
    }

    /// It ended without words. The dictation's own notice says why; an open panel stays as it is.
    func ended(_ id: UUID) {
        guard spoken?.id == id else { return }
        if case .reading(let read, _)? = spoken?.begun { read.cancel() }
        spoken = nil
    }

    /// What the read of another app found: a panel, or a toast that says why not.
    private func handle(_ result: CommandSelection.Result, app: FrontmostApp, instruction: String?) {
        switch result {
        case .empty where !runner.offersDraftsAndQuestions:
            HaloLog.app.notice("command read outcome=empty")
            dependencies.postNotice(Self.emptyNotice, nil)
        // With nothing selected the command writes a draft at the cursor (slice 3).
        case .selected(let proof), .empty(let proof):
            let target = AppCommandTarget(proof: proof, anchor: dependencies.apps.anchor(proof.bounds))
            let outcome = target.kind == .change ? "selected" : "empty"
            HaloLog.app.notice("command read outcome=\(outcome, privacy: .public)")
            open(.app(target), instruction: instruction)
        case .refused(let reason):
            HaloLog.app.notice("command read outcome=refused reason=\(reason.rawValue, privacy: .public)")
            switch reason {
            case .notAllowed:
                let guide = dependencies.openTypingGuide
                dependencies.postToast(
                    Self.notAllowedToast(AppCommandTarget.name(of: app)) {
                        guide()
                        return true
                    })
            case .secure: dependencies.postNotice(Self.passwordNotice, nil)
            case .terminal: dependencies.postNotice(Self.terminalNotice, nil)
            case .browserChrome: dependencies.postNotice(Self.addressBarNotice, nil)
            case .unreadable: dependencies.postNotice(Self.unreadableNotice, nil)
            case .noTextField:
                dependencies.postNotice(runner.offersDraftsAndQuestions ? Self.noFieldNotice : Self.emptyNotice, nil)
            case .tooLong: dependencies.postNotice(CommandPanelState.Message.tooMuchText.text, nil)
            }
        }
    }

    // MARK: The panel

    /// `instruction` nil: an empty field, and nothing runs until Return.
    private func open(_ target: CommandTarget, instruction: String?) {
        let isOpen = isPresented && target.isSame(as: self.target)
        self.target = target
        self.instruction = instruction ?? ""
        origins = instruction.map { [AskInputSpan(0..<$0.utf16.count, .dictated)] } ?? []
        if instruction == nil {
            reset()
            runner.cancel()
            isTyping = true
        } else {
            run()
        }
        if !isOpen {
            placed = nil
            height = Self.firstHeight
            isPresented = true
            // Made anew each time, so no view keeps an earlier note's text.
            let hosting = NSHostingView(rootView: CommandPanelContent(controller: self))
            hosting.sizingOptions = []
            panel.contentView = hosting
            applyFrame()
        }
        dependencies.present(panel)
        // The result has the focus, not the command's words, except for a typed command.
        if isTyping { CommandPanelView.focusField(in: panel) } else { panel.makeFirstResponder(nil) }
        if !isOpen { NSAccessibility.post(element: panel, notification: .focusedWindowChanged) }
    }

    /// Ends what the panel was doing, for the next run.
    private func reset() {
        presentation += 1
        acceptWanted?.clear()
        acceptWanted = nil
        accepting?.cancel()
        isApplying = false
        refusal = nil
        copied = false
        isEditing = false
        isTyping = false
        announced = nil
    }

    private func run() {
        guard let target else { return }
        reset()
        runner.run(
            CommandJob(
                kind: target.kind, source: target.source, instruction: instruction, outside: target.outside,
                allowsDraft: runner.offersDraftsAndQuestions),
            plainText: target.app != nil)
        announceChanges(presentation)
    }

    /// The words are a question: Quick Ask takes them, unsent, with the text that was selected, and the panel goes. While
    /// Quick Ask holds a draft it takes nothing, and the panel keeps the question (D12).
    private func openQuestion() {
        guard isPresented, let target else { return }
        let hasSelection = target.kind == .change
        let question = Question(
            words: instruction, origins: origins, selection: hasSelection ? target.source : nil,
            isOwnWriting: hasSelection && target.note?.outside.isEmpty == true)
        // Quick Ask has the keyboard now, so the note must not take it back.
        if dependencies.openQuestion(question) { close(focusesNote: false) }
    }

    /// Return in the field, or Retry: the same source with the words as they are now. An empty typed command waits.
    func runAgain() {
        guard isPresented, !isTyping || state.canRun else { return }
        run()
        panel.makeFirstResponder(nil)
    }

    func edit() { isEditing = true }

    func stop() { if isPresented { runner.stop() } }

    /// Return accepts, runs a typed command, or copies a result that its changed text can no longer take, or a question.
    func pressReturn() { isTyping ? runAgain() : state.returnCopies ? copyResult() : accept() }

    func accept() {
        guard isPresented, state.canAccept, let target, let text = runner.acceptableText else { return }
        let presentation = presentation
        isApplying = true
        refusal = nil
        switch target {
        case .note(let note):
            accepting = Task {
                let outcome = await note.apply(text) { self.presentation == presentation }
                guard self.presentation == presentation else { return }
                isApplying = false
                switch outcome {
                case .applied: close()
                case .textChanged: refusal = .textChanged
                case .unavailable: refusal = .noteUnavailable
                case .dropped: break
                }
            }
        case .app(let app):
            let wanted = AppCommandTarget.Wanted()
            acceptWanted = wanted
            let drops = drops
            let pid = app.proof.target.app.pid
            let quits = appQuits[pid, default: 0]
            replacesWriting += 1
            accepting = Task {
                let outcome = await app.apply(
                    text, access: dependencies.apps, wanted: wanted,
                    hide: { [weak self] in
                        if let self { dependencies.hide(panel) }
                    },
                    isWanted: { self.presentation == presentation })
                // The write is over: a refused panel shown again is not a pending Replace for `heard()` (round 4).
                if self.acceptWanted === wanted { self.acceptWanted = nil }
                let quit = self.appQuits[pid, default: 0] != quits
                self.replacesWriting -= 1
                if self.replacesWriting == 0 { self.appQuits = [:] }
                // A Replace retired after its chord (a new command, or the panel running again) still wrote: its toast keeps Undo and
                // Copy Original. Only a drop (lock, sleep, quit, the app quitting) posts nothing (round 3, note 5).
                let current = self.presentation == presentation
                guard current || (self.drops == drops && !quit) else { return }
                if current { isApplying = false }
                HaloLog.app.notice(
                    "command apply outcome=\(Self.code(outcome), privacy: .public) restore=\(app.restore.rawValue, privacy: .public)"
                )
                switch outcome {
                case .replaced(let undoAt, let verified, let clipboardNotRestored):
                    let original = CommandOriginal(
                        text: app.proof.text, inserted: text, location: undoAt, proof: app.proof,
                        count: dependencies.originals)
                    if current { close() }
                    postReplaced(original, verified: verified, clipboardNotRestored: clipboardNotRestored)
                case .copiedInstead:
                    // A slow app can still take the paste later (audit note 2), so the original stays with this
                    // toast, as with an Undo toast.
                    let original = CommandOriginal(
                        text: app.proof.text, inserted: text, location: nil, proof: app.proof,
                        count: dependencies.originals)
                    if current { close() }
                    replacedPID = original.pid
                    dependencies.postToast(Self.copiedToast(app.appName, copy: copyOriginal(original)))
                case .selectionChanged: if current { showAgain(.selectionChanged) }
                case .fieldUnavailable: if current { showAgain(.fieldUnavailable) }
                case .notPasted: if current { showAgain(.notPasted) }
                case .dropped: break
                }
            }
        }
    }

    /// The panel comes back after Accept could not replace: the result stays, and says why.
    private func showAgain(_ refusal: CommandPanelState.Refusal) {
        self.refusal = refusal
        dependencies.present(panel)
        panel.makeFirstResponder(nil)
    }

    private static func code(_ outcome: AppCommandTarget.Outcome) -> String {
        switch outcome {
        case .replaced(let undoAt, let verified, _):
            verified ? (undoAt == nil ? "replacedNoRange" : "replaced") : "unverified"
        case .selectionChanged, .fieldUnavailable: "changed"
        case .copiedInstead: "copied"
        case .notPasted: "notPasted"
        case .dropped: "dropped"
        }
    }

    // MARK: Undo in another app

    /// "Replaced in Mail" or, for a draft, "Inserted in Mail", with Undo, or with Copy Original when Undo could not find
    /// Halo's text again. The original is captured by the actions only.
    private func postReplaced(_ original: CommandOriginal, verified: Bool, clipboardNotRestored: Bool) {
        replacedPID = original.pid
        var undo: (@MainActor () -> Bool)?
        if original.location != nil {
            undo = { [weak self] in
                self?.undo(original)
                return self != nil
            }
        }
        dependencies.postToast(
            Self.replacedToast(
                original.appName, isDraft: original.isDraft, undo: undo, verified: verified,
                clipboardNotRestored: clipboardNotRestored,
                copy: copyOriginal(original)))
    }

    /// Nil for a draft: nothing was there before it.
    private func copyOriginal(_ original: CommandOriginal) -> (@MainActor () -> Bool)? {
        guard !original.isDraft else { return nil }
        return { [weak self] in
            guard let self, dependencies.copy(original.text) else { return false }
            dependencies.announce("Copied")
            return true
        }
    }

    // MARK: Toasts (also drawn by the snapshots)

    /// "Replaced in Mail", or "Inserted in Mail" for a draft, with Undo; without one with Copy Original (a draft has
    /// none), saying why: the insertion could not be checked, or (`verified`) the field gives no position.
    /// `clipboardNotRestored` adds that the clipboard was not put back.
    static func replacedToast(
        _ app: String, isDraft: Bool = false, undo: (@MainActor () -> Bool)?, verified: Bool = false,
        clipboardNotRestored: Bool = false, copy: (@MainActor () -> Bool)?
    ) -> NoticeCenter.FeatureToast {
        let title = isDraft ? insertedTitle(app) : replacedTitle(app)
        guard let undo else {
            return .init(
                key: replacedKey, title: title,
                detail: detail(verified ? noRangeDetail : unverifiedDetail, clipboardNotRestored),
                primary: copy.map(copyOriginalAction))
        }
        return .init(
            key: replacedKey, title: title, detail: detail(nil, clipboardNotRestored),
            primary: .init(
                "Undo", hint: isDraft ? "Takes the text out again." : "Puts your original text back.", perform: undo))
    }

    /// "Undone in Mail", posted only when the clipboard could not be put back; otherwise Undo is announced.
    static func undoneToast(_ app: String) -> NoticeCenter.FeatureToast {
        .init(key: replacedKey, title: undoneTitle(app), detail: clipboardNotRestoredDetail)
    }

    /// A toast's detail with the clipboard sentence after it, when the clipboard was not put back.
    private static func detail(_ base: String?, _ clipboardNotRestored: Bool) -> String? {
        guard clipboardNotRestored else { return base }
        return [base, clipboardNotRestoredDetail].compactMap(\.self).joined(separator: " ")
    }

    /// "Copied instead": the result is on the clipboard, and Copy Original stays in case the app took it late. A draft
    /// has no original.
    static func copiedToast(_ app: String, copy: (@MainActor () -> Bool)?) -> NoticeCenter.FeatureToast {
        .init(
            key: replacedKey, title: copiedTitle, detail: copiedDetail(app), primary: copy.map(copyOriginalAction))
    }

    /// "Couldn't undo in Mail" with Copy Original. `policy`: the clipboard setting stopped the paste, so the detail
    /// says which setting and `openSettings` adds Open Settings beside Copy Original; `clipboardNotRestored` adds that
    /// the clipboard was not put back. Without `copy` it was a draft: there is no original, and no action.
    static func undoFailedToast(
        _ app: String, policy: Bool = false, clipboardNotRestored: Bool = false,
        copy: (@MainActor () -> Bool)?, openSettings: (@MainActor () -> Bool)? = nil
    ) -> NoticeCenter.FeatureToast {
        .init(
            key: replacedKey, title: undoFailedTitle(app),
            detail: detail(
                copy == nil ? undoFailedDraftDetail : policy ? undoPolicyDetail : undoFailedDetail,
                clipboardNotRestored),
            role: .warning, primary: copy.map(copyOriginalAction),
            secondary: policy
                ? openSettings.map {
                    .init("Open Settings", hint: "Opens Paste from Other Apps in Privacy & Security.", perform: $0)
                } : nil)
    }

    static func notAllowedToast(_ app: String, open: @escaping @MainActor () -> Bool) -> NoticeCenter.FeatureToast {
        .init(
            key: noticeKey, title: notAllowedNotice(app),
            primary: .init("Open Settings", hint: "Shows how to let Halo type in this app.", perform: open))
    }

    private static func copyOriginalAction(
        _ copy: @escaping @MainActor () -> Bool
    ) -> NoticeCenter.FeatureToast.Action {
        .init("Copy Original", hint: "Copies the text you had before.", perform: copy)
    }

    /// Selects Halo's text in the same field, checks that it is still there, and writes the original over it, or takes
    /// a draft out again. Otherwise it changes nothing and offers Copy Original.
    private func undo(_ original: CommandOriginal) {
        let generation = generation
        let apps = dependencies.apps
        let wanted = AppCommandTarget.Wanted()
        // The task holds the original only through this box while it waits its turn, so a new command, lock,
        // sleep or quit that retires the Undo lets the original go at once, not when the queue frees. An earlier
        // Undo still waiting keeps its own entry, so a retirement reaches both.
        let pending = PendingUndo(original, wanted: wanted)
        pendingUndos.append(pending)
        let location = original.location
        undoing = Task { [weak self] in
            defer {
                pending.original = nil
                self?.pendingUndos.removeAll { $0 === pending }
            }
            var written: AppCommandTarget.Written?
            if let location {
                // A job on the insertion queue: after a dictation or Paste Last being written and its restore, and
                // the field is read once the turn comes (round 2).
                await apps.queue.enter(.undo)
                // Halo is quitting: refused before the field is read again (round 5), or by the inserter when the
                // quit began during that read (notes audit 2).
                var refused = apps.queue.refusesInsertions
                if let original = pending.original, self?.generation == generation, !refused,
                    let fresh = await apps.reselect(original.inserted, location, original.proof, apps.frontmost()),
                    self?.generation == generation
                {
                    // Nothing was there before a draft. Else the clipboard is only borrowed: the original never
                    // stays on it (audit B3).
                    written =
                        original.text.isEmpty
                        ? await apps.remove(original.inserted, fresh) { wanted.isSet }
                        : await apps.insert(original.text, fresh, true) { wanted.isSet }
                }
                if case .failed(.notInserted(.quitting, _))? = written?.outcome { refused = true }
                apps.queue.leave()
                // Its toast waits for the quit's answer and shows only if the quit is cancelled (notes audit 1).
                if refused { await apps.queue.waitForQuitCancel() }
            }
            guard let self, self.generation == generation, let original = pending.original else { return }
            let restore = written?.restore ?? .none
            // The borrowed original was cleared from the clipboard and the earlier clipboard is gone: say so.
            let lost = written?.clipboardNotRestored == true
            if case .inserted? = written?.outcome {
                HaloLog.app.notice("command undo outcome=done restore=\(restore.rawValue, privacy: .public)")
                replacedPID = nil
                if lost {
                    dependencies.postToast(Self.undoneToast(original.appName))
                } else {
                    dependencies.announce("Undone")
                }
                return
            }
            HaloLog.app.notice("command undo outcome=failed restore=\(restore.rawValue, privacy: .public)")
            replacedPID = original.pid
            dependencies.postToast(
                Self.undoFailedToast(
                    original.appName, policy: restore == .skippedPolicy && !lost, clipboardNotRestored: lost,
                    copy: copyOriginal(original),
                    openSettings: { [open = dependencies.openClipboardSettings] in
                        open()
                        return true
                    }))
        }
    }

    /// Retires the Undo toast and its original, and stops an Undo still waiting: nothing may put the original back
    /// after this (audit B2). An Undo whose chord is already out is not cancelled: its waits keep their full time, so
    /// the clipboard is never given back before the app takes the paste (round 2).
    private func retireReplaced() {
        generation += 1
        for pending in pendingUndos {
            pending.wanted.clear()
            pending.original = nil
        }
        pendingUndos = []
        dependencies.retireToast(Self.replacedKey)
        replacedPID = nil
    }

    /// Waits for a read, an accept or an Undo going on now (tests).
    func settle() async {
        await reading?.value
        await accepting?.value
        await undoing?.value
    }

    func copyResult() {
        guard isPresented, state.buttons.contains(.copy), let text = shownText, dependencies.copy(text) else { return }
        copied = true
        dependencies.announce("Copied")
    }

    private var shownText: String? {
        switch runner.state {
        case .review(let result), .stopped(let result?), .withheld(let result): result.text
        case .question: instruction
        default: nil
        }
    }

    /// Esc, Discard, an accepted result, a question that Quick Ask took, or the note going away: everything the panel held
    /// is dropped.
    func close(focusesNote: Bool = true) {
        guard isPresented else { return }
        presentation += 1
        acceptWanted?.clear()
        acceptWanted = nil
        isPresented = false
        runner.cancel()
        let target = target
        self.target = nil
        instruction = ""
        isEditing = false
        isTyping = false
        isApplying = false
        refusal = nil
        copied = false
        announced = nil
        placed = nil
        let hadKeyboard = dependencies.isPanelKey(panel)
        panel.orderOut(nil)
        // Another app takes the keyboard back by itself.
        if hadKeyboard, focusesNote { target?.note?.focus() }
        // After the click or key that closed it was handled.
        Task { if !isPresented { panel.contentView = nil } }
    }

    func noteClosed(_ noteID: String) {
        if target?.note?.noteID == noteID { close() }
        switch spoken?.begun {
        case .capture(.note(let target))?, .target(.note(let target))?:
            if target.noteID == noteID { spoken = nil }
        default: break
        }
    }

    /// Lock, sleep, another user and quit: nothing stays on the screen or in memory, the Undo toast's original included
    /// (lead decision 5).
    func drop() {
        drops += 1
        spoken = nil
        heardID = nil
        reading?.cancel()
        retireReplaced()
        close()
    }

    /// The app a command works on quit: its panel closes, and its Undo toast goes with the original.
    func appQuit(_ pid: pid_t) {
        if replacesWriting > 0 { appQuits[pid, default: 0] += 1 }
        if target?.app?.proof.target.app.pid == pid {
            drops += 1
            close()
        }
        // Its Undo can still be waiting behind another app's toast, which `replacedPID` names: that original goes too.
        for pending in pendingUndos where pending.original?.pid == pid {
            pending.wanted.clear()
            pending.original = nil
        }
        if replacedPID == pid { retireReplaced() }
    }

    func observe(
        workspace: NotificationCenter, application: NotificationCenter = .default, distributed: NotificationCenter?
    ) {
        func add(_ center: NotificationCenter, _ name: Notification.Name, _ act: @escaping @MainActor () -> Void) {
            observers.append(
                (
                    center,
                    center.addObserver(forName: name, object: nil, queue: .main) { _ in
                        MainActor.assumeIsolated { act() }
                    }
                ))
        }
        add(workspace, NSWorkspace.willSleepNotification) { [weak self] in self?.drop() }
        add(workspace, NSWorkspace.sessionDidResignActiveNotification) { [weak self] in self?.drop() }
        add(application, NSApplication.willTerminateNotification) { [weak self] in self?.drop() }
        observers.append(
            (
                workspace,
                workspace.addObserver(
                    forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main
                ) { [weak self] notification in
                    let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                    guard let pid = app?.processIdentifier else { return }
                    MainActor.assumeIsolated { self?.appQuit(pid) }
                }
            ))
        // An undocumented name, so the store edition does without it (add-personalization D10).
        if let distributed {
            add(distributed, Notification.Name("com.apple.screenIsLocked")) { [weak self] in self?.drop() }
        }
        observers.append(
            (
                application,
                application.addObserver(
                    forName: NSWindow.willCloseNotification, object: nil, queue: .main
                ) { [weak self] notification in
                    let closed = (notification.object as? NSWindow).map(ObjectIdentifier.init)
                    MainActor.assumeIsolated {
                        guard let self, let note = self.target?.note, let window = note.window,
                            closed == ObjectIdentifier(window)
                        else { return }
                        // Only this note's panel and a command begun on it go, as when the note closes: an app's
                        // Undo toast, a Replace still being written and a command spoken in another app are not a
                        // drop (rounds 6 and 7).
                        self.noteClosed(note.noteID)
                    }
                }
            ))
    }

    func perform(_ button: CommandPanelState.Button) {
        switch button {
        case .run: runAgain()
        case .accept: accept()
        case .copy: copyResult()
        case .retry: runAgain()
        case .openSettings:
            close()
            dependencies.openModels()
        case .discard: close()
        case .stop: stop()
        }
    }

    // MARK: What the panel shows

    var state: CommandPanelState {
        let content: CommandPanelState.Content
        var warnings: [CommandGuard.Warning] = []
        switch runner.state {
        case .idle: content = isTyping ? .typing : .working(.reading, .blocks([]))
        case .running(let phase, let blocks): content = .working(Self.phase(phase), .blocks(blocks))
        case .review(let result):
            content = .result(Self.body(result))
            warnings = result.warnings
        case .withheld(let result): content = .withheld(Self.body(result))
        case .unchanged: content = .message(.unchanged)
        // Quick Ask has a draft: a question it took closed the panel.
        case .question: content = .message(.quickAskBusy)
        case .stopped(let result):
            content = .stopped(result.map(Self.body))
            warnings = result?.warnings ?? []
        case .failed(let failure): content = .message(Self.message(failure))
        }
        return CommandPanelState(
            instruction: instruction, kind: runner.job?.kind ?? target?.kind ?? .write, content: content,
            warnings: warnings,
            refusal: refusal, startedAt: runner.startedAt, isBusy: isApplying || runner.isChecking, copied: copied,
            isEditing: isEditing, source: target?.sourceName ?? .note,
            writesNewText: !isTyping || runner.writesNewText)
    }

    private static func phase(_ phase: ModelRequest.Phase) -> CommandPanelState.Phase {
        switch phase {
        case .waitingForModel: .waitingForModel
        case .waitingForMemory, .service(.waitingForMemory): .waitingForMemory
        case .service(.loading): .loading
        case .service(.pausedForDictation): .paused
        case .waitingForRecording, .service(.waitingForTurn): .waitingForTurn
        case .sending, .service(.prefill): .reading
        case .service(.writing): .writing
        }
    }

    private static func body(_ result: CommandRunner.Result) -> CommandPanelState.Body {
        switch result.difference {
        case .inline(let runs): .difference(runs)
        case .sideBySide(let original, let proposed): .sideBySide(original: original, proposed: proposed)
        case nil: .blocks(result.blocks)
        }
    }

    private static func message(_ failure: CommandRunner.Failure) -> CommandPanelState.Message {
        switch failure {
        case .noModel: .noModel
        case .modelCheckFailed: .modelCheckFailed
        case .stillChecking: .stillChecking
        case .noMemory: .noMemory
        case .tooMuchText: .tooMuchText
        case .commandTooLong: .commandTooLong
        case .unusable: .unusable
        case .modelStopped: .modelStopped
        case .needsSelection: .needsSelection
        case .writeNeedsLargerModel: .writeNeedsLargerModel
        }
    }

    private func announceChanges(_ presentation: Int) {
        guard self.presentation == presentation, isPresented || announced == nil else { return }
        let now = withObservationTracking {
            state
        } onChange: { [weak self] in
            Task { @MainActor in self?.announceChanges(presentation) }
        }
        if let text = now.announcement(after: announced) { dependencies.announce(text) }
        announced = now
    }

    // MARK: Size and place

    fileprivate func resize(_ height: CGFloat) {
        guard height != self.height else { return }
        self.height = height
        if isPresented { applyFrame() }
    }

    private func applyFrame() {
        guard let target else { return }
        let frame: CGRect
        if let placed, panel.frame.origin != placed.origin {
            guard let screen = dependencies.visibleFrame(panel.frame) else { return }
            frame = CommandPanelFrame.resized(panel.frame, height: height, visibleFrame: screen)
            panel.setFrame(frame, display: true)
            return
        }
        guard let screen = dependencies.visibleFrame(target.anchor) else { return }
        frame = CommandPanelFrame.frame(anchor: target.anchor, height: height, visibleFrame: screen)
        panel.setFrame(frame, display: true)
        placed = panel.frame
    }

    static func visibleFrame(for rect: CGRect) -> CGRect? {
        func shared(_ screen: NSScreen) -> CGFloat {
            let part = screen.frame.intersection(rect)
            return part.isNull ? -1 : max(part.width, 1) * max(part.height, 1)
        }
        let best = NSScreen.screens.max { shared($0) < shared($1) }
        return (best.flatMap { shared($0) < 0 ? nil : $0 } ?? NSScreen.main)?.visibleFrame
    }

    private static func writeToPasteboard(_ text: String) -> Bool {
        NSPasteboard.general.clearContents()
        return NSPasteboard.general.setString(text, forType: .string)
    }

    private static func announce(_ text: String) {
        NSAccessibility.post(
            element: NSApplication.shared, notification: .announcementRequested,
            userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
    }
}

private struct CommandPanelContent: View {
    let controller: CommandController

    var body: some View {
        if controller.isPresented {
            CommandPanelView(
                state: controller.state,
                instruction: Binding {
                    controller.instruction
                } set: {
                    controller.instruction = $0
                },
                actions: .init(
                    perform: { [weak controller] in controller?.perform($0) },
                    edit: { [weak controller] in controller?.edit() },
                    resize: { [weak controller] in controller?.resize($0) }))
        }
    }
}

/// An Undo not yet finished: the original it waits to write back and its `wanted`. Retiring the Undo empties the box
/// and clears `wanted`, so the waiting task keeps no original and a write not yet sent stops (spec "The original
/// goes").
@MainActor private final class PendingUndo {
    var original: CommandOriginal?
    let wanted: AppCommandTarget.Wanted

    init(_ original: CommandOriginal, wanted: AppCommandTarget.Wanted) {
        self.original = original
        self.wanted = wanted
    }
}
