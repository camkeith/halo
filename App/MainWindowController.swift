import AppKit
import HaloCore
import HaloData
import HaloNotes
import HaloUI
import Observation
import SwiftUI

/// The main window: SwiftUI content in an AppKit-owned window (design.md D4). As the window's delegate it answers the
/// library's menu commands while the window is in the responder chain, with its own model and its own window's
/// first responder (add-library-views D14), and it returns focus to where it was when the palette closes (D10).
/// With a Dictations model, `add-dictation-history`'s list is the Dictations section root and its detail is the
/// pushed dictation item (D18, `LibraryOwnerViews`).
@MainActor
final class MainWindowController: NSObject, NSWindowDelegate, NSMenuItemValidation {
    let window: NSWindow
    let model: LibraryWindowModel
    /// The responder that had focus when the overlay opened; focus returns to it when the overlay closes.
    private weak var responderBeforeOverlay: NSResponder?
    private let dictations: DictationsModel?
    private let calendar: CalendarSection?
    /// The note views' shared context, once the library opened (add-notes-editor D18).
    private let notes: @MainActor () -> NoteViewContext?
    private let ask: AskSession?
    private let present: (NSWindow) -> Void
    private var confirmingChatDeletion = false
    var askComposerField: AskComposerFieldHandle? { ask?.composerField }
    var askNotices: AskNotices? { ask?.notices }
    /// Shown and not closed since. A closed window keeps its navigation path, so the path alone does not say it.
    private var isOpen = false

    /// The window shows `model`'s state; its Undo and Redo go through this window's undo manager (D12).
    init(
        model: LibraryWindowModel, dictations: DictationsModel? = nil, calendar: CalendarSection? = nil,
        ask: AskSession? = nil, memory: (@MainActor () -> MemoryModel?)? = nil,
        notes: @escaping @MainActor () -> NoteViewContext? = { nil },
        sources: (@MainActor () -> AnyView?)? = nil, graphStore: LocalStore? = nil,
        graphAdmission: GraphCanvasAdmission? = nil,
        calendarSource: (@MainActor () -> GraphCalendarSourceAccess?)? = nil,
        contactsSource: (@MainActor () -> VaultContactsReadAccess?)? = nil,
        homeShown: @escaping @MainActor () -> Void = {},
        needsRecovery: @escaping @MainActor () -> Bool = { false },
        enterRecovery: @escaping @MainActor () -> Void = {},
        present: @escaping (NSWindow) -> Void = { $0.makeKeyAndOrderFront(nil) },
        savesWindowFrame: Bool = false
    ) {
        self.model = model
        self.dictations = dictations
        self.calendar = calendar
        self.notes = notes
        self.ask = ask
        self.present = present
        if dictations != nil || calendar != nil { model.state.ownedSections = LibraryOwnerViews.sections }
        if sources != nil { model.state.ownedSections.insert(.sources) }
        if graphStore != nil {
            model.state.ownedSections.formUnion(model.state.registry.shipped.intersection([.people, .graph, .inbox]))
        }
        if ask != nil, model.state.registry.shipped.contains(.ask) { model.state.ownedSections.insert(.ask) }
        if memory != nil, model.state.registry.shipped.contains(.memory) { model.state.ownedSections.insert(.memory) }
        let window = Self.makeHosting(
            MainWindowHost(
                model: model, actions: model.makeActions(), calendar: calendar,
                ownerView: LibraryOwnerViews.make(
                    library: model, dictations: dictations, calendar: calendar, ask: ask, memory: memory, notes: notes,
                    sources: sources, graphStore: graphStore, graphAdmission: graphAdmission,
                    calendarSource: calendarSource, contactsSource: contactsSource
                ),
                graphTrashFence: model.state.registry.shipped.contains(.people)
                    ? graphStore?.graphPresentationFence : nil,
                inboxStore: model.state.registry.shipped.contains(.inbox) ? graphStore : nil,
                graphAdmission: graphAdmission, ask: ask, homeShown: homeShown, needsRecovery: needsRecovery,
                enterRecovery: enterRecovery))
        // After the content and size are set, so a saved frame replaces the centered default one.
        window.center()
        if savesWindowFrame { window.setFrameAutosaveName("HaloMainWindow") }
        self.window = window
        super.init()
        window.delegate = self
        calendar?.revealCalendarSidebar = { [weak self] in
            self?.model.columnVisibility = .all
            self?.window.makeKey()
        }
        calendar?.focusToolbarSearch = { [weak self] in
            guard let self, calendarForMenuActions != nil, self.model.state.path.isEmpty else { return false }
            perform(.search)
            return true
        }
        calendar?.setWindowVisible(window.occlusionState.contains(.visible))
        model.undoManager = { [weak window] in window?.undoManager }
        // Retry's "Undo Retry" goes on the window's own undo stack (add-dictation-history D9).
        dictations?.undoManager = window.undoManager
        observeOverlay()
        observeShownDetail()
    }

    /// The main window without a saved frame, showing `state` and never opening the library. The snapshot tool
    /// and tests use it directly, so they never open the real library (fix-main-window-chrome D4); the default is
    /// the empty shipping state. `then` replaces `state` once the window appears, so a change that needs a shown
    /// window (focusing the toolbar search field, a query drawn in the window's own appearance) happens there.
    /// `ownerView` supplies fixed owner views (`LibraryOwnerViews.fixed`).
    static func makeWindow(
        state: LibraryWindowState = LibraryWindowState(), then: LibraryWindowState? = nil,
        ownerView: @escaping @MainActor (LibraryItemRef) -> AnyView? = { _ in nil }
    ) -> NSWindow {
        makeHosting(FixedWindowHost(initial: state, then: then, ownerView: ownerView))
    }

    func show() {
        isOpen = true
        dictations?.detailShown(shownDetail)
        ask?.beginCopyPresentation()
        present(window)
    }

    /// Shows Dictations, with `id`'s detail pushed when given (the status item, the bar, the island and toasts). The
    /// path changes before the window is ordered front: on macOS 27 a section change and push made after that, before
    /// the window's first frame, are lost, as the navigation stack writes an empty path back.
    func showDictations(selecting id: String?) {
        model.showDictations(selecting: id)
        show()
    }

    /// A menu command for this window (D14); the caller has shown it.
    func perform(_ command: LibraryMenuCommand) {
        model.perform(command)
    }

    // MARK: Menu commands (D14)

    private func showAndPerform(_ command: LibraryMenuCommand) {
        show()
        perform(command)
    }

    @objc func showLibrarySection(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let section = LibrarySection(rawValue: raw) else { return }
        let event = NSApp.currentEvent
        selectSection(section, viaChord: event?.type == .keyDown && event?.modifierFlags.contains(.command) == true)
    }

    /// Selects `section`. A ⌘1 to ⌘4 chord pressed in Calendar still does that, and says once how Calendar
    /// changes its view (D36).
    func selectSection(_ section: LibrarySection, viaChord: Bool) {
        let wasCalendar = isShowingCalendar
        showAndPerform(.section(section))
        guard viaChord, wasCalendar, let digit = model.state.registry.primaryShortcutDigit(for: section),
            CalendarChordTip.viewChordDigits.contains(digit)
        else { return }
        calendar?.offerTip(.viewChords, leftCalendar: section != .calendar)
    }

    @objc func askAboutThis(_ sender: Any?) {
        guard canAskAboutThis, let ask else { return }
        let section = model.state.section
        if section != .ask {
            ask.presetScope(for: section.rawValue)
            model.state.select(.section(.ask))
        }
        model.state.overlay = nil
        model.state.lens.query = ""
        ask.requestComposerFocus()
    }

    private var canAskAboutThis: Bool {
        ask != nil && model.state.registry.shipped.contains(.ask)
    }

    /// The palette's last row, "Ask Halo "{query}"" (add-ask D16): a new chat on the landing with the words in the
    /// composer and the field focused; Return sends them, so nothing is asked without the owner seeing it.
    func askHalo(_ text: String) {
        guard canAskAboutThis, let ask else { return }
        if canNewAskChat { AskOwnerView.startNewChat(session: ask, library: model) }
        model.state.select(.section(.ask))
        model.state.lens.query = ""
        ask.updateDraft(text)
        ask.requestComposerFocus()
    }

    @objc func newAskChat(_ sender: Any?) {
        guard canNewAskChat, let ask else { return }
        AskOwnerView.startNewChat(session: ask, library: model)
    }

    var canNewAskChat: Bool {
        canAskAboutThis && ask?.canMoveDraft == true && window.attachedSheet == nil
    }

    private var copyAnswerAction: (() -> Void)? {
        guard canAskAboutThis, model.state.section == .ask, model.state.overlay == nil,
            case .item(.chat, let id)? = model.state.path.last, let ask
        else { return nil }
        return ask.copyAnswerAction(
            in: window, field: ask.composerField, chatID: id, revealing: model.state.askSearchVersionID)
    }

    @objc func copyAskAnswer(_ sender: Any?) { copyAnswerAction?() }

    /// ⌘. in the main window: the composer's Stop, for the reply writing in the open chat.
    var stopReplyAction: (() -> Void)? {
        guard canAskAboutThis, model.state.section == .ask, model.state.overlay == nil, window.attachedSheet == nil,
            case .item(.chat, let id)? = model.state.path.last, let ask,
            let versionID = ask.stoppableVersion(in: id)
        else { return nil }
        return { Task { await ask.stopReply(in: id, versionID: versionID) } }
    }

    /// ⇧⌘A in the main window: the composer's `+`, on the landing or in an open chat.
    var attachFilesAction: (() -> Void)? {
        guard canAskAboutThis, model.state.section == .ask, model.state.overlay == nil, window.attachedSheet == nil,
            model.state.path.last != .askChatList, let ask, ask.canMoveDraft
        else { return nil }
        let window = window
        return { Task { await ask.attachFiles(in: window) } }
    }

    @objc func stopAskReply(_ sender: Any?) { stopReplyAction?() }

    @objc func attachAskFiles(_ sender: Any?) { attachFilesAction?() }

    @objc func showLibraryMode(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let mode = LibraryViewMode(rawValue: raw) else { return }
        showAndPerform(.mode(mode))
    }

    @objc func libraryBack(_ sender: Any?) {
        guard !hasKeyCalendarPopover else { return }
        showAndPerform(.back)
    }

    var hasKeyCalendarPopover: Bool { calendar?.popovers.isKey == true }

    @objc func showCommandPalette(_ sender: Any?) {
        showAndPerform(.palette)
    }

    @objc func searchLibrary(_ sender: Any?) {
        showAndPerform(.search)
    }

    @objc func goToDate(_ sender: Any?) {
        goToDateAction?()
    }

    private var goToDateAction: (() -> Void)? {
        guard model.state.destination == .section(.calendar) else { return nil }
        return calendar?.activatePeriodTitle
    }

    var isShowingCalendar: Bool {
        calendar != nil && model.state.destination == .section(.calendar)
    }

    var canRefreshCalendars: Bool {
        isShowingCalendar && calendar?.model.service.access == .fullAccess
    }

    var canGoToCalendarToday: Bool {
        isShowingCalendar && model.state.overlay == nil && model.state.sheet == nil
    }

    func goToCalendarToday() {
        guard canGoToCalendarToday else { return }
        calendar?.today()
    }

    var canGetCalendarInfo: Bool {
        isShowingCalendar && model.state.overlay == nil && model.state.sheet == nil
            && !(NSApp.keyWindow?.firstResponder is NSText) && calendar?.canGetEventInfo == true
    }

    func getCalendarInfo() {
        guard canGetCalendarInfo else { return }
        calendar?.getEventInfo()
    }

    private var calendarForMenuActions: CalendarSection? {
        guard isShowingCalendar, model.state.overlay == nil, model.state.sheet == nil else { return nil }
        return calendar
    }

    var canShowCalendarList: Bool { calendarForMenuActions != nil }

    /// View's Calendar commands (D20): Day to Year, the period and day steps, and zoom.
    enum CalendarViewCommand: Equatable {
        case view(Int)
        case period(Int)
        case day(Int)
        case zoom(Int)
    }

    func canPerform(_ command: CalendarViewCommand) -> Bool {
        guard let section = calendarForMenuActions else { return false }
        // A field in this window or in a key popover over it keeps ⌘ and ⌥⌘ arrows for its text.
        let editingText = NSApp.keyWindow?.firstResponder is NSText || window.firstResponder is NSText
        switch command {
        case .view: return true
        case .period: return !editingText
        case .day: return !editingText && section.canStepDay
        case .zoom(let steps): return section.canZoom(steps)
        }
    }

    func perform(_ command: CalendarViewCommand) {
        guard canPerform(command), let section = calendarForMenuActions else { return }
        switch command {
        case .view(let index): section.perform(.calendarView(index))
        case .period(let steps): section.perform(steps < 0 ? .previousPeriod : .nextPeriod)
        case .day(let steps): section.stepDay(steps)
        case .zoom(let steps): section.zoom(steps)
        }
    }

    func showCalendarList() { calendarForMenuActions?.showCalendarList() }

    var calendarEventMenuActions: [CalendarEventActions.Item] { calendarForMenuActions?.eventMenuActions ?? [] }

    func performCalendarEventMenuAction(_ command: CalendarEventActions.Command) {
        calendarForMenuActions?.performEventMenuAction(command)
    }

    func refreshCalendars() {
        calendar?.model.service.refreshCommand()
    }

    @objc func openQuickly(_ sender: Any?) {
        showAndPerform(.openQuickly)
    }

    @objc func newLibraryFolder(_ sender: Any?) {
        showAndPerform(.newFolder)
    }

    @objc func moveLibraryItemsToTrash(_ sender: Any?) {
        guard canDeleteSelection else { return }
        perform(.moveToTrash)
    }

    private func deleteChatImmediately() {
        guard let id = chatForImmediateDeletion else { return }
        confirmingChatDeletion = true
        Task {
            defer { confirmingChatDeletion = false }
            guard let title = await model.titleForChatDeletion(id), window.isVisible,
                window.attachedSheet == nil, model.state.trashableChatIDs == [id]
            else { return }
            model.state.alert = .deleteChat(id: id, title: title)
        }
    }

    private var chatForImmediateDeletion: String? {
        let ids = model.state.trashableChatIDs
        guard ask != nil, model.state.registry.shipped.contains(.ask), ids.count == 1,
            model.state.overlay == nil, model.state.alert == nil, window.attachedSheet == nil, !confirmingChatDeletion,
            !(window.firstResponder is NSText)
        else { return nil }
        return ids.first
    }

    @objc func deleteLibraryItemsImmediately(_ sender: Any?) {
        guard canDeleteSelection else { return }
        if model.state.trashableChatIDs.isEmpty {
            perform(.deleteImmediately)
        } else {
            deleteChatImmediately()
        }
    }

    private var canDeleteSelection: Bool {
        window.isKeyWindow && window.attachedSheet == nil && !(window.firstResponder is NSText)
            && !model.deletionTargets.isEmpty
    }

    /// Edit › Correct Dictation… (add-personalization D11): the shown or selected dictation's Correct… sheet.
    @objc func correctDictation(_ sender: Any?) {
        guard let dictations, let id = correctableDictation else { return }
        show()
        LibraryOwnerViews.requestCorrect(id, library: model, dictations: dictations)
    }

    /// The dictation Edit › Correct Dictation… would open, or nil.
    var correctableDictation: String? {
        LibraryOwnerViews.correctableDictation(library: model, dictations: dictations)
    }

    // MARK: Note commands (add-notes-editor D5, D14, D18)

    /// The note view showing in this window, if any.
    var activeNote: NoteEditorHost? {
        notes()?.shownHost(path: model.state.path)
    }

    /// View › Reading View (⇧⌘E): switches the note between source and the Reading view.
    @objc func toggleReadingView(_ sender: Any?) {
        activeNote?.toggleMode()
    }

    /// View › Show Inspector (⌥⌘I).
    @objc func toggleNoteInspector(_ sender: Any?) {
        activeNote?.inspectorShown.toggle()
    }

    /// File › Export and Show in Finder… and the note's More and context menus (add-small-requests D4).
    @objc func exportNote(_ sender: Any?) {
        guard let note = activeNote else { return }
        Task { await note.exportAndShow() }
    }

    /// File › Save Version… (⌥⌘S).
    @objc func saveNoteVersion(_ sender: Any?) {
        activeNote?.savingVersion = true
    }

    /// Insert › Note, Meeting or Dictation…: the plus button's picker, over the note's caret (add-small-requests D3).
    @objc func insertInNote(_ sender: Any?) {
        activeNote?.showInsert()
    }

    /// Insert › Template… and "/": the template where a block from the caret goes, one Undo (D16).
    @objc func insertNoteTemplate(_ sender: Any?) {
        guard let note = activeNote else { return }
        // The place is followed from now, so an edit while the sheet is open (a dictation, a Halo write) moves it
        // (add-notes-live-editing D2); a cancelled sheet releases it.
        let placement = note.editor.sourceView.embedPlacement(for: .atCaret)
        presentTemplates(.insert) { [weak note] templateID in
            guard let note else { return placement.stop() }
            Task { await note.insertTemplate(templateID, at: placement) }
        }
    }

    static let markAsOwnTitle = "Mark as My Own Writing"

    /// The note's context menu › Open As Of… (D14).
    @objc func openNoteAsOf(_ sender: Any?) {
        activeNote?.choosingAsOf = true
    }

    /// The note's context menu › Move to Trash (D18): the note's pending text is saved, the note leaves the window's
    /// stack and goes to Trash, with the library's Undo.
    @objc func moveNoteToTrash(_ sender: Any?) {
        guard let note = activeNote else { return }
        let id = note.noteID
        Task {
            await note.coordinator.session(noteID: id)?.flush()
            model.state.path.removeAll { $0 == .item(.note, id) }
            model.moveToTrash([id])
        }
    }

    /// Edit › Mark as My Own Writing: the selected text from outside Halo becomes first-party (D8).
    @objc func markAsOwnWriting(_ sender: Any?) {
        guard let note = activeNote, let range = Self.foreignSelection(in: note) else { return }
        Task {
            do {
                try await note.coordinator.markOwn(noteID: note.noteID, range: range)
            } catch {
                HaloLog.notes.notice("notes mark own failed reason=\(DictationHistory.reason(error), privacy: .public)")
            }
        }
    }

    /// The selection in the note's source view, when it holds text that is not first-party.
    static func foreignSelection(in note: NoteEditorHost) -> NSRange? {
        let view = note.editor.sourceView
        guard note.mode == .source, view.isEditable else { return nil }
        let range = view.selectedRange()
        guard range.length > 0,
            view.taintRuns.contains(where: { $0.start < NSMaxRange(range) && $0.end > range.location })
        else { return nil }
        return range
    }

    /// The selected words of a note and, in the source view, where they are in its body.
    static func memorySelection(in note: NoteEditorHost) -> (words: String, range: Range<Int>?)? {
        guard note.diff == nil, note.asOf == nil else { return nil }
        let view = note.editor.activeTextView
        guard let range = Range(view.selectedRange()), !range.isEmpty else { return nil }
        let words = (view.string as NSString).substring(with: NSRange(range))
        return words.allSatisfy(\.isWhitespace) ? nil : (words, note.mode == .source ? range : nil)
    }

    /// The note's context menu › Remember… (add-agent-memory D4): its pending text is saved first, so the words are in a
    /// version that Memory can name.
    @objc func rememberSelection(_ sender: Any?) {
        guard let note = activeNote, let (words, range) = Self.memorySelection(in: note) else { return }
        let id = note.noteID
        Task {
            await note.coordinator.session(noteID: id)?.flush()
            let saved = try? await note.context.store.noteRecord(id: id)
            model.host.remember(
                MemoryRequest(words, in: MemoryItem(.note, id: id, range: range, revision: saved?.versionID)))
        }
    }

    /// A sheet of the Memory section. `make` gets the way to close it. False when another sheet is open.
    @discardableResult
    func presentMemorySheet(_ make: @escaping (@escaping @MainActor () -> Void) -> AnyView) -> Bool {
        guard let content = window.contentViewController, window.attachedSheet == nil else { return false }
        let sheet = NSHostingController(rootView: AnyView(EmptyView()))
        sheet.rootView = make { [weak content, weak sheet] in sheet.map { content?.dismiss($0) } }
        content.presentAsSheet(sheet)
        sheet.view.window?.isRestorable = false
        return true
    }

    /// The Templates sheet over this window (D16): File › Templates (`.manage`), or a chooser that calls `choose`.
    func presentTemplates(_ mode: TemplatesSheetMode, choose: @escaping @MainActor (String) -> Void = { _ in }) {
        guard let context = notes(), let content = window.contentViewController else { return }
        let presenter = TemplatesSheetPresenter(mode: mode, context: context, choose: choose) { [weak model] id in
            Task { await model?.sayMemoriesGoing(with: [(.note, id)]) }
        }
        presenter.close = { [weak content, weak presenter] in
            guard let presenter else { return }
            content?.dismiss(presenter.sheet)
            presenter.sheet.representedObject = nil
        }
        presenter.reload()
        content.presentAsSheet(presenter.sheet)
        presenter.sheet.view.window?.isRestorable = false
    }

    // MARK: Controls (add-transcript-player D13)

    @objc func togglePlayback(_ sender: Any?) {
        if let meetingPlayback {
            meetingPlayback.toggle()
            return
        }
        guard let dictations else { return }
        if dictations.player.isPlaying {
            dictations.player.pause()
        } else if let id = playableDictation {
            Task { await dictations.play(id: id) }
        }
    }
    @objc func skipBackPlayback(_ sender: Any?) {
        if let meetingPlayback { meetingPlayback.skip(by: -15) } else { dictations?.skipPlayback(by: -5) }
    }

    @objc func skipForwardPlayback(_ sender: Any?) {
        if let meetingPlayback { meetingPlayback.skip(by: 30) } else { dictations?.skipPlayback(by: 5) }
    }

    @objc func slowerPlayback(_ sender: Any?) {
        if let meetingPlayback {
            meetingPlayback.setSpeed(meetingPlayback.speed.slower())
        } else {
            dictations?.player.slower()
        }
    }

    @objc func fasterPlayback(_ sender: Any?) {
        if let meetingPlayback {
            meetingPlayback.setSpeed(meetingPlayback.speed.faster())
        } else {
            dictations?.player.faster()
        }
    }

    /// A dictation's detail takes this itself, so it reaches the window only for a meeting (add-meeting-replay).
    @objc func jumpToPlaying(_ sender: Any?) {
        meetingPlayback?.reader.jumpToPlaying()
    }

    private var meetingPlayback: MeetingPlaybackController? {
        guard case .item(.meeting, let id) = model.state.path.last,
            let playback = model.meetingPages?.playback, playback.meetingID == id,
            playback.ready, playback.isPlaying || dictations?.player.isPlaying != true
        else { return nil }
        return playback
    }

    static let playbackActions: Set<Selector> = [
        #selector(togglePlayback(_:)), #selector(skipBackPlayback(_:)), #selector(skipForwardPlayback(_:)),
        #selector(slowerPlayback(_:)), #selector(fasterPlayback(_:)),
    ]

    /// The dictation Controls › Play plays: the shown detail's, or the row selected in Dictations.
    private var playableDictation: String? {
        LibraryOwnerViews.playableDictation(library: model, dictations: dictations)
    }

    /// Whether `action` has something to act on. Pause reaches a dictation that plays on after its detail closed; the
    /// skips need a loaded recording, which a row that is only selected does not have (D9).
    func canPerformPlayback(_ action: Selector) -> Bool {
        if let meetingPlayback { return meetingPlayback.ready }
        guard let player = dictations?.player else { return false }
        if action == #selector(skipBackPlayback(_:)) || action == #selector(skipForwardPlayback(_:)) {
            return player.loadedID != nil
        }
        return player.isPlaying || playableDictation != nil
    }

    /// The Controls items act only while no text is being edited and no control outside the player has focus, so the
    /// brackets reach a search field, a sheet or a focused button as usual. A list is an `NSControl` too and keeps them.
    static func playbackEnabled(canControl: Bool, firstResponder: NSResponder?) -> Bool {
        guard canControl else { return false }
        if let text = firstResponder as? NSTextView { return !text.isEditable }
        guard let control = firstResponder as? NSControl, !(control is NSTableView) else { return true }
        return sequence(first: control as NSView, next: \.superview).contains { $0 is TranscriptPlayerView }
    }

    /// Text being edited in this window or in the key window keeps Command-Delete (D14). Note commands are enabled
    /// only while a note shows its editor.
    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(AppDelegate.correctDictation(_:)):
            return correctableDictation != nil
        case #selector(saveNoteVersion(_:)):
            guard let note = activeNote, note.diff == nil, note.asOf == nil else { return false }
            return true
        case #selector(insertNoteTemplate(_:)):
            guard let note = activeNote, note.diff == nil, note.asOf == nil else { return false }
            guard note.mode == .source else {
                menuItem.toolTip = HaloTextView.switchToSourceToAdd
                menuItem.setAccessibilityHelp(HaloTextView.switchToSourceToAdd)
                return false
            }
            // A template expands to blocks, so it is off where a block cannot go, and says why in one sentence: the
            // "+" has no Template… item (add-notes-live-editing D2).
            let view = note.editor.sourceView
            // Off while an input method composes, as every Insert item is, and says so (D4).
            guard !view.hasMarkedText() else {
                menuItem.toolTip = HaloTextView.finishComposingFirst
                menuItem.setAccessibilityHelp(HaloTextView.finishComposingFirst)
                return false
            }
            let region = BlockEdits.region(in: view.string, selection: view.selectedRange())
            let why = NoteComponent.unavailableHelp(in: region, plusListsIt: false)
            menuItem.toolTip = why?.tooltip
            menuItem.setAccessibilityHelp(why?.accessibility)
            return why == nil
        case #selector(insertInNote(_:)):
            // Like every Insert item, off in Reading with the reason (add-notes-live-editing D2); the toolbar's plus
            // switches to Source instead.
            guard let note = activeNote else { return false }
            let reading = note.mode != .source
            let composing = !reading && note.editor.sourceView.hasMarkedText()
            let why =
                reading ? HaloTextView.switchToSourceToAdd : composing ? HaloTextView.finishComposingFirst : nil
            menuItem.toolTip = why
            menuItem.setAccessibilityHelp(why)
            return note.canInsert && !reading && !composing
        case #selector(exportNote(_:)):
            return activeNote?.canExport == true
        case #selector(markAsOwnWriting(_:)):
            return activeNote.flatMap(Self.foreignSelection(in:)) != nil
        case #selector(rememberSelection(_:)):
            return activeNote.flatMap(Self.memorySelection(in:)) != nil
        case #selector(openNoteAsOf(_:)), #selector(moveNoteToTrash(_:)):
            guard let note = activeNote else { return false }
            return note.diff == nil && note.asOf == nil
        case #selector(toggleReadingView(_:)):
            guard let note = activeNote, note.diff == nil, note.asOf == nil else { return false }
            menuItem.state = note.mode == .reading ? .on : .off
            return true
        case #selector(toggleNoteInspector(_:)):
            guard let note = activeNote else { return false }
            menuItem.title = note.inspectorShown ? NoteModePicker.hideInspector : NoteModePicker.showInspector
            return true
        default:
            break
        }
        if menuItem.action == #selector(askAboutThis(_:)) { return canAskAboutThis }
        if menuItem.action == #selector(newAskChat(_:)) { return canNewAskChat }
        if menuItem.action == #selector(copyAskAnswer(_:)) { return copyAnswerAction != nil }
        if menuItem.action == #selector(stopAskReply(_:)) { return stopReplyAction != nil }
        if menuItem.action == #selector(attachAskFiles(_:)) { return attachFilesAction != nil }
        if menuItem.action == #selector(moveLibraryItemsToTrash(_:)) { return canDeleteSelection }
        if menuItem.action == #selector(deleteLibraryItemsImmediately(_:)) {
            return canDeleteSelection && (model.state.trashableChatIDs.isEmpty || chatForImmediateDeletion != nil)
        }
        if menuItem.action == #selector(AppDelegate.correctDictation(_:)) { return correctableDictation != nil }
        if menuItem.action == #selector(goToDate(_:)) { return goToDateAction != nil }
        if menuItem.action == #selector(libraryBack(_:)), hasKeyCalendarPopover { return false }
        if let action = menuItem.action, Self.playbackActions.contains(action) {
            let isMeeting = meetingPlayback != nil
            if action == #selector(skipBackPlayback(_:)) {
                menuItem.title = isMeeting ? "Skip Back 15 Seconds" : "Skip Back 5 Seconds"
            } else if action == #selector(skipForwardPlayback(_:)) {
                menuItem.title = isMeeting ? "Skip Forward 30 Seconds" : "Skip Forward 5 Seconds"
            }
            guard NSApp.keyWindow === window else { return false }
            return Self.playbackEnabled(
                canControl: canPerformPlayback(action), firstResponder: window.firstResponder)
        }
        if menuItem.action == #selector(jumpToPlaying(_:)) {
            return NSApp.keyWindow === window
                && Self.playbackEnabled(
                    canControl: meetingPlayback?.reader.canJump == true, firstResponder: window.firstResponder)
        }
        let editing = window.firstResponder is NSText || NSApp.keyWindow?.firstResponder is NSText
        return model.validate(menuItem, editingText: editing)
    }

    /// The Timeline's clock moves each minute, and Calendar observes its events, only while the window is visible
    /// (improve-timeline D13).
    func windowDidChangeOcclusionState(_ notification: Notification) {
        guard (notification.object as? NSWindow) === window else { return }
        let visible = window.occlusionState.contains(.visible)
        calendar?.setWindowVisible(visible)
        model.setWindowVisible(visible)
    }

    func windowWillBeginSheet(_ notification: Notification) {
        guard (notification.object as? NSWindow) === window else { return }
        calendar?.dismissGridPopovers()
    }

    /// Playback stops when the window closes (add-dictation-history D8), and so do Calendar observation and the
    /// Timeline's minute clock. Open notes save (add-notes-editor D7).
    func windowWillClose(_ notification: Notification) {
        calendar?.setWindowVisible(false)
        ask?.endCopyPresentation()
        isOpen = false
        dictations?.stopPlayback()
        model.meetingPages?.playback?.suspend()
        if let coordinator = notes()?.coordinator {
            Task { await coordinator.flushAll() }
        }
        ask?.retireWebPresentation()
        model.setWindowVisible(false)
    }

    func windowDidBecomeKey(_ notification: Notification) {
        model.meetingPages?.playback?.resumeIfSuspended()
        ask?.notices?.refreshVisibility()
    }

    // MARK: The shown dictation (add-transcript-player D9)

    /// The dictation whose detail this open window shows, or nil. Only its recording is decrypted.
    private var shownDetail: String? {
        guard isOpen, case .item(.dictation, let id)? = model.state.path.last else { return nil }
        return id
    }

    /// Tells the Dictations model each time the shown detail changes. Read from the navigation path rather than from
    /// the detail's appearance, which SwiftUI does not report when the window closes.
    private func observeShownDetail() {
        guard dictations != nil else { return }
        withObservationTracking {
            _ = model.state.path
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.dictations?.detailShown(self.shownDetail)
                self.observeShownDetail()
            }
        }
    }

    // MARK: Focus around the overlay (D10)

    /// Remembers the first responder as the overlay opens and gives focus back to it after the overlay closes.
    /// Observation reports before the change, so the responder is read while it still has focus.
    private func observeOverlay() {
        let before = model.state.overlay
        withObservationTracking {
            _ = model.state.overlay
        } onChange: { [weak self] in
            MainActor.assumeIsolated {
                let responder = self?.window.firstResponder
                Task { @MainActor [weak self] in self?.overlayChanged(from: before, responder: responder) }
            }
        }
    }

    private func overlayChanged(from before: CommandOverlayState.Mode?, responder: NSResponder?) {
        let after = model.state.overlay
        if before == nil, after != nil {
            responderBeforeOverlay = responder
        } else if before != nil, after == nil, let previous = responderBeforeOverlay {
            responderBeforeOverlay = nil
            if (previous as? NSView)?.window === window { window.makeFirstResponder(previous) }
        }
        observeOverlay()
    }

    private static func makeHosting<Content: View>(_ root: Content) -> NSWindow {
        // The window must exist before the hosting controller is assigned; NSWindow(contentViewController:)
        // leaves the title "Untitled" and the window without a toolbar.
        let window = ToastContentWindow(
            contentRect: .zero,
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        let hosting = NSHostingController(rootView: window.contentWithToast(root))
        // Bridges the navigation title and toolbar, including the sidebar toggle, to the window.
        hosting.sceneBridgingOptions = .all
        window.contentViewController = hosting
        // A window created in code is released on close by default, which would break reopening it.
        window.isReleasedWhenClosed = false
        // NavigationSplitView does not pass the detail's ideal width on to the window, so the first-launch
        // size comes from tokens (design.md R17). Set after the content, which resizes the window to SwiftUI's
        // ideal size. The minimum size comes from MainWindowView's minimum frame: the hosting controller
        // overwrites contentMinSize with SwiftUI's minimum after layout.
        window.setContentSize(
            NSSize(width: HaloTokens.Layout.mainWindowWidthIdeal, height: HaloTokens.Layout.mainWindowHeightIdeal)
        )
        window.appearanceObservation = window.observe(\.effectiveAppearance) { window, _ in
            MainActor.assumeIsolated { recolorSearch(in: window) }
        }
        return window
    }

    /// SwiftUI fills the unfocused search field with a string that holds the color of the appearance it was set in, so
    /// after a switch the query was near black on dark or white on light. This resolves the color again, as SwiftUI
    /// does, because the toolbar draws a dynamic color fainter.
    private static func recolorSearch(in window: NSWindow) {
        guard let field = OnboardingWindowController.searchField(in: window.contentView?.superview),
            field.currentEditor() == nil
        else { return }
        let query = NSMutableAttributedString(attributedString: field.attributedStringValue)
        // The window's: the field's own follows later.
        window.effectiveAppearance.performAsCurrentDrawingAppearance {
            guard let color = NSColor(cgColor: NSColor.controlTextColor.cgColor) else { return }
            query.addAttribute(.foregroundColor, value: color, range: NSRange(location: 0, length: query.length))
        }
        field.attributedStringValue = query
    }
}

private struct MainWindowHost: View {
    @Bindable var model: LibraryWindowModel
    let actions: LibraryActions
    let calendar: CalendarSection?
    let ownerView: @MainActor (LibraryItemRef) -> AnyView?
    let graphTrashFence: GraphPresentationFence?
    let inboxStore: LocalStore?
    let graphAdmission: GraphCanvasAdmission?
    let ask: AskSession?
    let homeShown: @MainActor () -> Void
    let needsRecovery: @MainActor () -> Bool
    let enterRecovery: @MainActor () -> Void

    private var homeIsShown: Bool {
        model.state.destination == .section(.home) && model.state.path.isEmpty
    }

    private var homeIsReady: Bool { homeIsShown && model.state.load == .ready }

    var body: some View {
        MainWindowView(
            state: $model.state, actions: actions, columnVisibility: $model.columnVisibility,
            sidebarAccessory: sidebarAccessory, sidebarFooterAccessory: sidebarFooterAccessory,
            submitSearch: submitSearch, trashPresentation: protectedTrash, ownerView: ownerView
        )
        .onChange(of: model.state.path) { ask?.notices?.refreshVisibility() }
        .onChange(of: model.state.overlay) { ask?.notices?.refreshVisibility() }
        .onChange(of: homeIsReady, initial: true) { if homeIsReady { homeShown() } }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
            if homeIsReady { homeShown() }
        }
        .toolbar {
            if homeIsShown, model.state.load == .unavailable, needsRecovery() {
                ToolbarItem(placement: .primaryAction) {
                    Button("Enter Recovery Key…", action: enterRecovery)
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            ask?.notices?.refreshVisibility()
        }
        .task {
            await ask?.watchActivity { count in
                if model.state.askWorkingCount != count { model.state.askWorkingCount = count }
            }
        }
        .task(id: model.state.load == .ready) {
            guard model.state.load == .ready, let inboxStore else { return }
            await GraphReviewModel.watchInbox(model, in: inboxStore, admission: graphAdmission)
        }
    }

    private func protectedTrash(_ content: AnyView) -> AnyView {
        guard let graphTrashFence else { return content }
        return AnyView(
            GraphProtectedPresentation(fence: graphTrashFence, content: { content })
                .background { ColumnGround() })
    }

    private func submitSearch() {
        guard model.state.destination == .section(.calendar), model.state.path.isEmpty,
            calendar?.openSearchResult(query: model.state.lens.query) == true
        else { return }
        model.state.lens.query = ""
    }

    private var sidebarAccessory: AnyView? {
        guard model.state.destination == .section(.calendar), let calendar else { return nil }
        return AnyView(CalendarListView(section: calendar, inSidebar: true))
    }

    private var sidebarFooterAccessory: AnyView? {
        guard model.state.destination == .section(.calendar), let calendar else { return nil }
        return AnyView(CalendarMiniMonthView(section: calendar))
    }
}

/// A window that never opens the library: the empty shipping state, navigable in place.
private struct FixedWindowHost: View {
    @State var initial: LibraryWindowState
    let then: LibraryWindowState?
    let ownerView: @MainActor (LibraryItemRef) -> AnyView?

    var body: some View {
        MainWindowView(state: $initial, ownerView: ownerView)
            .task { if let then { initial = then } }
    }
}

/// The Templates sheet's content and actions (add-notes-editor D16). The sheet's controller keeps it alive.
@MainActor final class TemplatesSheetPresenter {
    let sheet = NSHostingController(rootView: AnyView(EmptyView()))
    var close: @MainActor () -> Void = {}
    private let mode: TemplatesSheetMode
    private let context: NoteViewContext
    private let choose: @MainActor (String) -> Void
    private let trashed: @MainActor (String) -> Void

    init(
        mode: TemplatesSheetMode, context: NoteViewContext, choose: @escaping @MainActor (String) -> Void,
        trashed: @escaping @MainActor (String) -> Void
    ) {
        self.mode = mode
        self.context = context
        self.choose = choose
        self.trashed = trashed
        sheet.representedObject = self
    }

    func reload() {
        Task {
            let rows = (try? await context.store.templates()) ?? []
            sheet.rootView = AnyView(
                TemplatesSheet(
                    mode: mode, templates: rows.map { TemplateRow(id: $0.id, title: $0.title) }, actions: actions))
        }
    }

    var actions: TemplatesSheetActions {
        TemplatesSheetActions(
            choose: { [weak self] id in
                self?.close()
                self?.choose(id)
            },
            newTemplate: { [weak self] in
                guard let self else { return }
                close()
                let context = self.context
                Task {
                    do {
                        let id = try await context.coordinator.newNote(folderID: nil, isTemplate: true)
                        context.openNote(id)
                    } catch {
                        HaloLog.notes.notice(
                            "notes template failed reason=\(DictationHistory.reason(error), privacy: .public)")
                    }
                }
            },
            edit: { [weak self] id in
                self?.close()
                self?.context.openNote(id)
            },
            moveToTrash: { [weak self] id in
                guard let self else { return }
                Task {
                    if (try? await self.context.store.trashNote(id: id, at: self.context.coordinator.now())) != nil {
                        self.trashed(id)
                    }
                    self.context.coordinator.notesChanged()
                    self.reload()
                }
            },
            close: { [weak self] in self?.close() })
    }
}
