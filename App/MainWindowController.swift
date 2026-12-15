import AppKit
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
    private let ask: AskSession?
    private let present: (NSWindow) -> Void
    private var confirmingChatDeletion = false
    var askComposerField: AskComposerFieldHandle? { ask?.composerField }
    var askNotices: AskNotices? { ask?.notices }
    /// Shown and not closed since. A closed window keeps its navigation path, so the path alone does not say it.
    private var isOpen = false

    /// The window shows `model`'s state; its Undo and Redo go through this window's undo manager (D12).
    init(
        model: LibraryWindowModel, dictations: DictationsModel? = nil, ask: AskSession? = nil,
        present: @escaping (NSWindow) -> Void = { $0.makeKeyAndOrderFront(nil) }
    ) {
        self.model = model
        self.dictations = dictations
        self.ask = ask
        self.present = present
        if dictations != nil { model.state.ownedSections = LibraryOwnerViews.sections }
        if ask != nil, model.state.registry.shipped.contains(.ask) { model.state.ownedSections.insert(.ask) }
        let window = Self.makeHosting(
            MainWindowHost(
                model: model, actions: model.makeActions(),
                ownerView: LibraryOwnerViews.make(library: model, dictations: dictations, ask: ask), ask: ask))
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
        showAndPerform(.section(section))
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

    @objc func deleteChatImmediately(_ sender: Any?) {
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

    // MARK: Controls (add-transcript-player D13)

    @objc func togglePlayback(_ sender: Any?) {
        guard let dictations else { return }
        if dictations.player.isPlaying {
            dictations.player.pause()
        } else if let id = playableDictation {
            Task { await dictations.play(id: id) }
        }
    }
    @objc func skipBackPlayback(_ sender: Any?) { dictations?.skipPlayback(by: -5) }
    @objc func skipForwardPlayback(_ sender: Any?) { dictations?.skipPlayback(by: 5) }
    @objc func slowerPlayback(_ sender: Any?) { dictations?.player.slower() }
    @objc func fasterPlayback(_ sender: Any?) { dictations?.player.faster() }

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

    /// Text being edited in this window or in the key window keeps Command-Delete (D14).
    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(askAboutThis(_:)) { return canAskAboutThis }
        if menuItem.action == #selector(newAskChat(_:)) { return canNewAskChat }
        if menuItem.action == #selector(copyAskAnswer(_:)) { return copyAnswerAction != nil }
        if menuItem.action == #selector(stopAskReply(_:)) { return stopReplyAction != nil }
        if menuItem.action == #selector(attachAskFiles(_:)) { return attachFilesAction != nil }
        if menuItem.action == #selector(deleteChatImmediately(_:)) { return chatForImmediateDeletion != nil }
        if menuItem.action == #selector(AppDelegate.correctDictation(_:)) { return correctableDictation != nil }
        if let action = menuItem.action, Self.playbackActions.contains(action) {
            guard NSApp.keyWindow === window else { return false }
            return Self.playbackEnabled(
                canControl: canPerformPlayback(action), firstResponder: window.firstResponder)
        }
        let editing = window.firstResponder is NSText || NSApp.keyWindow?.firstResponder is NSText
        return model.validate(menuItem, editingText: editing)
    }

    /// Playback stops when the window closes (add-dictation-history D8), and so does the Timeline's minute clock.
    func windowWillClose(_ notification: Notification) {
        ask?.endCopyPresentation()
        isOpen = false
        dictations?.stopPlayback()
        ask?.retireWebPresentation()
        model.setWindowVisible(false)
    }

    func windowDidBecomeKey(_ notification: Notification) {
        ask?.notices?.refreshVisibility()
    }

    /// The Timeline's clock moves each minute only while the window is visible (improve-timeline D13).
    func windowDidChangeOcclusionState(_ notification: Notification) {
        model.setWindowVisible(window.occlusionState.contains(.visible))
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
        return window
    }
}

private struct MainWindowHost: View {
    @Bindable var model: LibraryWindowModel
    let actions: LibraryActions
    let ownerView: @MainActor (LibraryItemRef) -> AnyView?
    let ask: AskSession?

    var body: some View {
        MainWindowView(state: $model.state, actions: actions, ownerView: ownerView)
            .onChange(of: model.state.path) { ask?.notices?.refreshVisibility() }
            .onChange(of: model.state.overlay) { ask?.notices?.refreshVisibility() }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                ask?.notices?.refreshVisibility()
            }
            .task {
                await ask?.watchActivity { count in
                    if model.state.askWorkingCount != count { model.state.askWorkingCount = count }
                }
            }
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
