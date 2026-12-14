import AppKit
import HaloCore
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
    /// The note views' shared context, once the library opened (add-notes-editor D18).
    private let notes: @MainActor () -> NoteViewContext?

    /// The window shows `model`'s state; its Undo and Redo go through this window's undo manager (D12).
    init(
        model: LibraryWindowModel, dictations: DictationsModel? = nil,
        notes: @escaping @MainActor () -> NoteViewContext? = { nil }
    ) {
        self.model = model
        self.dictations = dictations
        self.notes = notes
        if dictations != nil { model.state.ownedSections = LibraryOwnerViews.sections }
        let window = Self.makeHosting(
            MainWindowHost(
                model: model, actions: model.makeActions(),
                ownerView: LibraryOwnerViews.make(library: model, dictations: dictations, notes: notes)))
        // After the content and size are set, so a saved frame replaces the centered default one.
        window.center()
        window.setFrameAutosaveName("HaloMainWindow")
        self.window = window
        super.init()
        window.delegate = self
        model.undoManager = { [weak window] in window?.undoManager }
        // Retry's "Undo Retry" goes on the window's own undo stack (add-dictation-history D9).
        dictations?.undoManager = window.undoManager
        observeOverlay()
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
        window.makeKeyAndOrderFront(nil)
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
        showAndPerform(.section(section))
    }

    @objc func showLibraryMode(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let mode = LibraryViewMode(rawValue: raw) else { return }
        showAndPerform(.mode(mode))
    }

    @objc func libraryBack(_ sender: Any?) {
        showAndPerform(.back)
    }

    @objc func showCommandPalette(_ sender: Any?) {
        showAndPerform(.palette)
    }

    @objc func searchLibrary(_ sender: Any?) {
        showAndPerform(.search)
    }

    @objc func openQuickly(_ sender: Any?) {
        showAndPerform(.openQuickly)
    }

    @objc func newLibraryFolder(_ sender: Any?) {
        showAndPerform(.newFolder)
    }

    @objc func moveLibraryItemsToTrash(_ sender: Any?) {
        showAndPerform(.moveToTrash)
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

    /// File › Save Version… (⌥⌘S).
    @objc func saveNoteVersion(_ sender: Any?) {
        activeNote?.savingVersion = true
    }

    /// Edit › Insert Template…: a template's text at the caret, one Undo (D16).
    @objc func insertNoteTemplate(_ sender: Any?) {
        guard let note = activeNote else { return }
        let offset = note.editor.sourceView.selectedRange().location
        presentTemplates(.insert) { [weak note] templateID in
            guard let note else { return }
            Task {
                do {
                    try await note.coordinator.insertTemplate(templateID, into: note.noteID, at: offset)
                } catch {
                    HaloLog.notes.notice(
                        "notes template failed reason=\(DictationHistory.reason(error), privacy: .public)")
                }
            }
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

    /// The Templates sheet over this window (D16): File › Templates (`.manage`), or a chooser that calls `choose`.
    func presentTemplates(_ mode: TemplatesSheetMode, choose: @escaping @MainActor (String) -> Void = { _ in }) {
        guard let context = notes(), let content = window.contentViewController else { return }
        let presenter = TemplatesSheetPresenter(mode: mode, context: context, choose: choose)
        presenter.close = { [weak content, weak presenter] in
            guard let presenter else { return }
            content?.dismiss(presenter.sheet)
            presenter.sheet.representedObject = nil
        }
        presenter.reload()
        content.presentAsSheet(presenter.sheet)
        presenter.sheet.view.window?.isRestorable = false
    }

    /// Text being edited in this window or in the key window keeps Command-Delete (D14). Note commands are enabled
    /// only while a note shows its editor.
    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(AppDelegate.correctDictation(_:)):
            return correctableDictation != nil
        case #selector(saveNoteVersion(_:)), #selector(insertNoteTemplate(_:)):
            guard let note = activeNote, note.diff == nil, note.asOf == nil else { return false }
            return menuItem.action != #selector(insertNoteTemplate(_:)) || note.mode == .source
        case #selector(markAsOwnWriting(_:)):
            return activeNote.flatMap(Self.foreignSelection(in:)) != nil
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
        let editing = window.firstResponder is NSText || NSApp.keyWindow?.firstResponder is NSText
        return model.validate(menuItem, editingText: editing)
    }

    /// Playback stops when the window closes (add-dictation-history D8); open notes save (add-notes-editor D7).
    func windowWillClose(_ notification: Notification) {
        dictations?.stopPlayback()
        if let coordinator = notes()?.coordinator {
            Task { await coordinator.flushAll() }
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
        let hosting = NSHostingController(rootView: root)
        // Bridges the navigation title and toolbar, including the sidebar toggle, to the window.
        hosting.sceneBridgingOptions = .all
        // The window must exist before the hosting controller is assigned; NSWindow(contentViewController:)
        // leaves the title "Untitled" and the window without a toolbar.
        let window = NSWindow(
            contentRect: .zero,
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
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
        return window
    }
}

private struct MainWindowHost: View {
    @Bindable var model: LibraryWindowModel
    let actions: LibraryActions
    let ownerView: @MainActor (LibraryItemRef) -> AnyView?

    var body: some View {
        MainWindowView(state: $model.state, actions: actions, ownerView: ownerView)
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
@MainActor private final class TemplatesSheetPresenter {
    let sheet = NSHostingController(rootView: AnyView(EmptyView()))
    var close: @MainActor () -> Void = {}
    private let mode: TemplatesSheetMode
    private let context: NoteViewContext
    private let choose: @MainActor (String) -> Void

    init(mode: TemplatesSheetMode, context: NoteViewContext, choose: @escaping @MainActor (String) -> Void) {
        self.mode = mode
        self.context = context
        self.choose = choose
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

    private var actions: TemplatesSheetActions {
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
                        let title = try await context.store.nextUntitledTitle()
                        let id = try await context.store.createNote(
                            title: title, isTemplate: true, at: context.coordinator.now())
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
                    _ = try? await self.context.store.trashNote(id: id, at: self.context.coordinator.now())
                    self.context.coordinator.notesChanged()
                    self.reload()
                }
            },
            close: { [weak self] in self?.close() })
    }
}
