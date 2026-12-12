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
    private let calendar: CalendarSection?

    /// The window shows `model`'s state; its Undo and Redo go through this window's undo manager (D12).
    init(
        model: LibraryWindowModel, dictations: DictationsModel? = nil, calendar: CalendarSection? = nil,
        savesWindowFrame: Bool = false
    ) {
        self.model = model
        self.dictations = dictations
        self.calendar = calendar
        if dictations != nil || calendar != nil { model.state.ownedSections = LibraryOwnerViews.sections }
        let window = Self.makeHosting(
            MainWindowHost(
                model: model, actions: model.makeActions(), calendar: calendar,
                ownerView: LibraryOwnerViews.make(library: model, dictations: dictations, calendar: calendar)))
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
        calendar?.setWindowVisible(window.occlusionState.contains(.visible))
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

    /// Text being edited in this window or in the key window keeps Command-Delete (D14).
    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(AppDelegate.correctDictation(_:)) { return correctableDictation != nil }
        if menuItem.action == #selector(goToDate(_:)) { return goToDateAction != nil }
        if menuItem.action == #selector(libraryBack(_:)), hasKeyCalendarPopover { return false }
        let editing = window.firstResponder is NSText || NSApp.keyWindow?.firstResponder is NSText
        return model.validate(menuItem, editingText: editing)
    }

    func windowDidChangeOcclusionState(_ notification: Notification) {
        guard (notification.object as? NSWindow) === window else { return }
        calendar?.setWindowVisible(window.occlusionState.contains(.visible))
    }

    func windowWillBeginSheet(_ notification: Notification) {
        guard (notification.object as? NSWindow) === window else { return }
        calendar?.dismissGridPopovers()
    }

    /// Playback and Calendar observation stop when the window closes.
    func windowWillClose(_ notification: Notification) {
        calendar?.setWindowVisible(false)
        dictations?.stopPlayback()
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
    let calendar: CalendarSection?
    let ownerView: @MainActor (LibraryItemRef) -> AnyView?

    var body: some View {
        MainWindowView(
            state: $model.state, actions: actions, columnVisibility: $model.columnVisibility,
            sidebarAccessory: sidebarAccessory,
            sidebarFooterAccessory: sidebarFooterAccessory, submitSearch: submitSearch, ownerView: ownerView)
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
