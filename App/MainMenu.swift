import AppKit
import HaloCore
import HaloUI
import Observation

/// The main menu (design.md D4). Most commands are nil-targeted, so they travel the responder chain. The library's
/// items come from the section registry (add-library-views D14): a command this build can never act on is not in the
/// menu. `AppDelegate` answers them at the end of the responder chain.
enum MainMenu {
    /// AppKit adds Start Dictation (Apple's dictation) and Emoji & Symbols to the Edit menu as the app launches. Halo
    /// is the dictation app, so Apple's item would offer a second dictation beside Halo's own (QA DIAG-14); the
    /// registered default turns it off before AppKit builds the menu. Nothing is written to the defaults domain.
    static func registerDefaults() {
        UserDefaults.standard.register(defaults: [disabledDictationKey: true])
    }

    static let disabledDictationKey = "NSDisabledDictationMenuItem"

    /// `checksForUpdates` adds Check for Updates…, only in a build that can update (add-release-pipeline D6).
    static func make(registry: LibrarySectionRegistry = LibraryOwnerViews.liveRegistry, checksForUpdates: Bool = false)
        -> NSMenu
    {
        // Halo's windows never use tabs, so AppKit must not add Show Tab Bar, Show All Tabs, the tab items and Merge
        // All Windows to the View and Window menus (QA round 1 F5: no dead controls).
        NSWindow.allowsAutomaticWindowTabbing = false
        let windowMenu = menu(
            "Window",
            [
                item("Close", #selector(NSWindow.performClose(_:)), "w"),
                item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"),
                item("Zoom", #selector(NSWindow.performZoom(_:))),
            ])
        NSApp.windowsMenu = windowMenu
        // The app delegate answers this action at the end of the responder chain (add-permissions-onboarding D11).
        let helpMenu = menu(
            "Help",
            [
                // One sheet of the user's actual keys (add-onboarding-shortcuts D12).
                chordItem(
                    "Keyboard Shortcuts", #selector(AppDelegate.showKeyboardShortcuts(_:)),
                    LibraryShortcuts.keyboardShortcuts),
                item("Halo Diagnostics", #selector(AppDelegate.showDiagnostics(_:))),
                item("Privacy Policy", #selector(AppDelegate.showPrivacyPolicy(_:))),
                item("Terms of Service", #selector(AppDelegate.showTerms(_:))),
                item("Acknowledgements", #selector(AppDelegate.showAcknowledgements(_:))),
            ])
        NSApp.helpMenu = helpMenu

        let mainMenu = LibraryMainMenu(title: "")
        // The Format menu holds only note commands, so it exists only when Notes ship.
        let notes = registry.showsNoteActions
        let fileMenu = registry.showsMoveToTrash ? [Self.fileMenu(registry: registry)] : []
        let formatMenu = notes ? [Self.formatMenu(italicKey: !registry.visibleSections.contains(.calendar))] : []
        let askMenus = registry.shipped.contains(.ask) ? [askMenu()] : []
        var menus: [NSMenu] = [appMenu(checksForUpdates: checksForUpdates)]
        menus += fileMenu
        menus.append(editMenu(notes: notes))
        menus += formatMenu
        menus.append(viewMenu(registry: registry))
        menus += askMenus
        menus += [controlsMenu(), windowMenu, helpMenu]
        for submenu in menus {
            let holder = NSMenuItem(title: submenu.title, action: nil, keyEquivalent: "")
            holder.submenu = submenu
            mainMenu.addItem(holder)
        }
        if registry.visibleSections.contains(.calendar) {
            let eventMenu = calendarEventMenu(controller: keyLibraryController)
            let holder = NSMenuItem(title: eventMenu.title, action: nil, keyEquivalent: "")
            holder.submenu = eventMenu
            mainMenu.configureEventMenu(holder)
        }
        return mainMenu
    }

    static func calendarEventMenu(controller: @escaping () -> MainWindowController?) -> NSMenu {
        let menu = CalendarEventMenu(controller: controller)
        let info = chordItem("Get Info", #selector(CalendarEventMenu.getInfo(_:)), LibraryShortcuts.calendarGetInfo)
        info.target = menu
        menu.addItem(info)
        return menu
    }

    /// Includes the scoped Event menu even when the key window does not currently show Calendar.
    static func itemsForShortcutValidation(in menu: NSMenu) -> [NSMenuItem] {
        guard let holder = (menu as? LibraryMainMenu)?.eventHolder, holder.menu == nil else { return menu.items }
        return menu.items + [holder]
    }

    private static func askMenu() -> NSMenu {
        menu(
            "Ask",
            [
                chordItem("Ask About This", #selector(AppDelegate.askAboutThis(_:)), LibraryShortcuts.askAboutThis),
                chordItem("New Chat", #selector(AppDelegate.newAskChat(_:)), LibraryShortcuts.newAskChat),
                chordItem(
                    "Attach Files…", #selector(MainWindowController.attachAskFiles(_:)),
                    LibraryShortcuts.attachAskFiles),
                chordItem(
                    "Copy Answer", #selector(MainWindowController.copyAskAnswer(_:)), LibraryShortcuts.copyAnswer),
                chordItem(
                    "Stop Reply", #selector(MainWindowController.stopAskReply(_:)), LibraryShortcuts.stopAskReply),
                item("Stop All", #selector(AppDelegate.stopAllAskReplies(_:))),
            ])
    }

    private static func appMenu(checksForUpdates: Bool) -> NSMenu {
        let updates = checksForUpdates ? [item(UpdateCopy.menuTitle, #selector(AppDelegate.checkForUpdates(_:)))] : []
        return menu(
            "Halo",
            [item("About Halo", #selector(AppDelegate.showAbout(_:)))] + updates + [
                .separator(),
                // Opens the Settings window (add-dictation D11).
                item("Settings…", #selector(AppDelegate.showSettings(_:)), ","),
                .separator(),
                // Record Meeting or Stop Recording Meeting (add-meeting-capture D18). Its chord is a global hotkey,
                // so the item carries none; the palette and the status menu show it.
                item("Record Meeting", #selector(AppDelegate.toggleMeetingRecording(_:))),
                .separator(),
                item("Hide Halo", #selector(NSApplication.hide(_:)), "h"),
                item("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]),
                item("Show All", #selector(NSApplication.unhideAllApplications(_:))),
                .separator(),
                item("Quit Halo", #selector(NSApplication.terminate(_:)), "q"),
            ])
    }

    private static func editMenu(notes: Bool) -> NSMenu {
        var items = [
            item("Undo", Selector(("undo:")), "z"),
            item("Redo", Selector(("redo:")), "z", [.command, .shift]),
            .separator(),
            item("Cut", #selector(NSText.cut(_:)), "x"),
            item("Copy", #selector(NSText.copy(_:)), "c"),
            item("Paste", #selector(NSText.paste(_:)), "v"),
        ]
        if notes {
            // Plain text only, whatever Keep formatting when pasting says (add-notes-editor D11, D19).
            items.append(
                chordItem("Paste and Match Style", #selector(NSTextView.pasteAsPlainText(_:)), NoteShortcuts.matchStyle)
            )
        }
        items.append(item("Select All", #selector(NSText.selectAll(_:)), "a"))
        if notes {
            items += [
                .separator(),
                item("Insert\u{2026}", #selector(MainWindowController.insertInNote(_:))),
                item("Insert Template\u{2026}", #selector(MainWindowController.insertNoteTemplate(_:))),
                item(MainWindowController.markAsOwnTitle, #selector(MainWindowController.markAsOwnWriting(_:))),
            ]
        }
        items += notes ? [.separator(), findItem(), .separator()] : [.separator()]
        items += [
            chordItem(
                "Correct Dictation\u{2026}", #selector(AppDelegate.correctDictation(_:)),
                LibraryShortcuts.correctDictation),
            chordItem("Search Library", #selector(AppDelegate.searchLibrary(_:)), LibraryShortcuts.searchLibrary),
        ]
        return menu("Edit", items)
    }

    /// Edit › Find: the text view's own find bar, which never leaves the text view (add-notes-editor D11). Each item
    /// sends `performTextFinderAction(_:)` with its action as the tag, so it is enabled only where a text view
    /// answers.
    private static func findItem() -> NSMenuItem {
        let finds: [(String, KeyChord, NSTextFinder.Action)] = [
            ("Find\u{2026}", NoteShortcuts.find, .showFindInterface),
            ("Find and Replace\u{2026}", NoteShortcuts.findAndReplace, .showReplaceInterface),
            ("Find Next", NoteShortcuts.findNext, .nextMatch),
            ("Find Previous", NoteShortcuts.findPrevious, .previousMatch),
        ]
        var items = finds.map { title, chord, action in
            let item = chordItem(title, #selector(NSTextView.performTextFinderAction(_:)), chord)
            item.tag = action.rawValue
            return item
        }
        // No chord: ⌘E is Edit › Correct Dictation… (add-personalization D11), so it is not bound twice.
        let selection = item("Use Selection for Find", #selector(NSTextView.performTextFinderAction(_:)))
        selection.tag = NSTextFinder.Action.setSearchString.rawValue
        items.append(selection)
        let holder = NSMenuItem(title: "Find", action: nil, keyEquivalent: "")
        holder.submenu = menu("Find", items)
        return holder
    }

    /// Format: Markdown around the selection or the word at the caret, as one Undo, only in an editable note
    /// (add-notes-editor D11). Link… is ⌘K in the editor, where the palette otherwise takes ⌘K (D11, task 15.3).
    static func formatMenu(italicKey: Bool) -> NSMenu {
        let italic =
            italicKey
            ? chordItem("Italic", #selector(HaloTextView.formatItalic(_:)), NoteShortcuts.italic)
            : item("Italic", #selector(HaloTextView.formatItalic(_:)))
        return menu(
            "Format",
            [
                chordItem("Bold", #selector(HaloTextView.formatBold(_:)), NoteShortcuts.bold),
                italic,
                chordItem(
                    "Strikethrough", #selector(HaloTextView.formatStrikethrough(_:)), NoteShortcuts.strikethrough),
                chordItem("Highlight", #selector(HaloTextView.formatHighlight(_:)), NoteShortcuts.highlight),
                item("Inline Code", #selector(HaloTextView.formatInlineCode(_:))),
                .separator(),
                item("Heading 1", #selector(HaloTextView.formatHeading1(_:))),
                item("Heading 2", #selector(HaloTextView.formatHeading2(_:))),
                item("Heading 3", #selector(HaloTextView.formatHeading3(_:))),
                item("Checklist", #selector(HaloTextView.formatChecklist(_:))),
                .separator(),
                item("Link\u{2026}", #selector(HaloTextView.formatLink(_:))),
            ])
    }

    /// Open Quickly and New Folder only with Notes. Move to Trash covers notes, chats and dictations.
    private static func fileMenu(registry: LibrarySectionRegistry) -> NSMenu {
        var items: [NSMenuItem] = []
        if registry.showsNoteActions {
            items += [
                chordItem("New Note", #selector(AppDelegate.newNote(_:)), NoteShortcuts.newNote),
                chordItem("Today", #selector(AppDelegate.openTodayNote(_:)), NoteShortcuts.today),
                item("New Note from Template\u{2026}", #selector(AppDelegate.newNoteFromTemplate(_:))),
                item("Templates\u{2026}", #selector(AppDelegate.showNoteTemplates(_:))),
                .separator(),
                chordItem("Open Quickly…", #selector(AppDelegate.openQuickly(_:)), LibraryShortcuts.openQuickly),
                item("New Folder…", #selector(AppDelegate.newLibraryFolder(_:))),
                .separator(),
                chordItem(
                    "Save Version\u{2026}", #selector(MainWindowController.saveNoteVersion(_:)),
                    NoteShortcuts.saveVersion),
                item(NoteExport.title, #selector(MainWindowController.exportNote(_:))),
                .separator(),
            ]
        }
        if registry.shipped.contains(.sources) {
            items += [
                item("Import Markdown Notes…", #selector(AppDelegate.importMarkdownNotes(_:))),
                item("Export as Obsidian Vault…", #selector(AppDelegate.exportObsidianVault(_:))),
                item("Export Everything…", #selector(AppDelegate.exportEverything(_:))),
                .separator(),
            ]
        }
        items.append(
            chordItem("Move to Trash", #selector(AppDelegate.moveLibraryItemsToTrash(_:)), LibraryShortcuts.moveToTrash)
        )
        items.append(
            chordItem(
                "Delete Immediately…", #selector(AppDelegate.deleteLibraryItemsImmediately(_:)),
                LibraryShortcuts.deleteImmediately))
        return menu("File", items)
    }

    /// The visible primary sections with Command-digits by position, the modes some visible section offers, Back and
    /// the palette, then the window items.
    static func viewMenu(
        registry: LibrarySectionRegistry = .shipping,
        controller: @escaping @MainActor () -> MainWindowController? = keyLibraryController
    ) -> NSMenu {
        var items: [NSMenuItem] = []
        for section in registry.visibleSections(in: .primary) {
            guard let digit = registry.primaryShortcutDigit(for: section) else { continue }
            let item = chordItem(
                section.title, #selector(AppDelegate.showLibrarySection(_:)), LibraryShortcuts.section(digit: digit))
            item.representedObject = section.rawValue
            items.append(item)
        }
        items.append(.separator())
        let offered = Set(registry.visibleSections.flatMap(LibraryViewMode.modes(for:)))
        for mode in LibraryViewMode.allCases where offered.contains(mode) {
            let item = chordItem(
                "as \(mode.title)", #selector(AppDelegate.showLibraryMode(_:)), LibraryShortcuts.viewMode(mode))
            item.representedObject = mode.rawValue
            items.append(item)
        }
        if registry.visibleSections.contains(.calendar) {
            items.append(
                chordItem("Go to Date…", #selector(MainWindowController.goToDate(_:)), LibraryShortcuts.goToDate))
        }
        if registry.showsNoteActions {
            // The note view answers these. With Calendar, Command-+ and Command-- are Zoom;
            // the text view answers them when those items are disabled (add-notes-editor D5).
            let sizeKey = !registry.visibleSections.contains(.calendar)
            items += [
                chordItem(
                    "Reading View", #selector(MainWindowController.toggleReadingView(_:)), NoteShortcuts.readingView),
                sizeKey
                    ? chordItem("Bigger", #selector(HaloTextView.makeTextLarger(_:)), NoteShortcuts.bigger)
                    : item("Bigger", #selector(HaloTextView.makeTextLarger(_:))),
                sizeKey
                    ? chordItem("Smaller", #selector(HaloTextView.makeTextSmaller(_:)), NoteShortcuts.smaller)
                    : item("Smaller", #selector(HaloTextView.makeTextSmaller(_:))),
                chordItem("Actual Size", #selector(HaloTextView.makeTextStandardSize(_:)), NoteShortcuts.actualSize),
                chordItem(
                    "Show Inspector", #selector(MainWindowController.toggleNoteInspector(_:)), NoteShortcuts.inspector),
                .separator(),
            ]
        }
        let menu = LibraryViewMenu(controller: controller)
        items.forEach(menu.addItem)
        if registry.visibleSections.contains(.calendar) {
            let today = item("Go to Today", #selector(LibraryViewMenu.goToToday(_:)))
            today.target = menu
            today.isHidden = true
            menu.addItem(today)
            menu.todayItem = today
            let showList = item("Show Calendar List", #selector(LibraryViewMenu.showCalendarList(_:)))
            showList.target = menu
            showList.isHidden = true
            menu.addItem(showList)
            menu.showListItem = showList
            let refresh = chordItem(
                "Refresh Calendars", #selector(LibraryViewMenu.refreshCalendars(_:)), LibraryShortcuts.refreshCalendars)
            refresh.target = menu
            refresh.isHidden = true
            refresh.allowsKeyEquivalentWhenHidden = true
            menu.addItem(refresh)
            menu.refreshItem = refresh
            // D20: shown while Calendar shows; their chords work only then (validated by the window's state).
            let separator = NSMenuItem.separator()
            separator.isHidden = true
            menu.addItem(separator)
            menu.calendarItems.append(separator)
            func calendarItem(
                _ title: String, _ chord: KeyChord, _ command: MainWindowController.CalendarViewCommand,
                alternate: Bool = false
            ) {
                let item = chordItem(title, #selector(LibraryViewMenu.performCalendarCommand(_:)), chord)
                item.target = menu
                item.isHidden = true
                item.allowsKeyEquivalentWhenHidden = true
                menu.addItem(item)
                menu.calendarCommands[ObjectIdentifier(item)] = command
                if !alternate { menu.calendarItems.append(item) }
            }
            for (index, name) in ["Day", "Week", "Month", "Year"].enumerated() {
                calendarItem(name, LibraryShortcuts.calendarView(index: index + 1), .view(index + 1))
            }
            calendarItem("Previous Period", LibraryShortcuts.previousPeriod, .period(-1))
            calendarItem("Next Period", LibraryShortcuts.nextPeriod, .period(1))
            calendarItem("Previous Day", LibraryShortcuts.previousDay, .day(-1))
            calendarItem("Next Day", LibraryShortcuts.nextDay, .day(1))
            calendarItem("Zoom In", LibraryShortcuts.zoomIn, .zoom(1))
            calendarItem("Zoom In", LibraryShortcuts.zoomInUnshifted, .zoom(1), alternate: true)
            calendarItem("Zoom Out", LibraryShortcuts.zoomOut, .zoom(-1))
            menu.delegate = menu
        }
        let windowItems = [
            chordItem("Back", #selector(AppDelegate.libraryBack(_:)), LibraryShortcuts.back),
            .separator(),
            chordItem(
                "Command Palette…", #selector(AppDelegate.showCommandPalette(_:)), LibraryShortcuts.commandPalette),
            .separator(),
            item("Show Sidebar", #selector(NSSplitViewController.toggleSidebar(_:)), "s", [.command, .control]),
            item("Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control]),
        ]
        windowItems.forEach(menu.addItem)
        return menu
    }

    /// Playback (add-transcript-player D13), between View and Window as media apps have it. The main window answers
    /// these; an item is enabled only while a playable dictation is shown or selected and no text is being edited, so
    /// a disabled item leaves Space and the brackets to the focused view.
    private static func controlsMenu() -> NSMenu {
        menu(
            "Controls",
            [
                item("Play or Pause", #selector(MainWindowController.togglePlayback(_:))),
                .separator(),
                chordItem(
                    "Skip Back 5 Seconds", #selector(MainWindowController.skipBackPlayback(_:)),
                    LibraryShortcuts.skipBack),
                chordItem(
                    "Skip Forward 5 Seconds", #selector(MainWindowController.skipForwardPlayback(_:)),
                    LibraryShortcuts.skipForward),
                .separator(),
                chordItem("Slower", #selector(MainWindowController.slowerPlayback(_:)), LibraryShortcuts.slower),
                chordItem("Faster", #selector(MainWindowController.fasterPlayback(_:)), LibraryShortcuts.faster),
                .separator(),
                item("Jump to Playing", #selector(DictationDetailScrollView.jumpToPlaying(_:))),
            ])
    }

    private static func menu(_ title: String, _ items: [NSMenuItem]) -> NSMenu {
        let menu = NSMenu(title: title)
        items.forEach(menu.addItem)
        return menu
    }

    /// A nil-targeted item with a chord from the library's shortcut table.
    private static func chordItem(_ title: String, _ action: Selector, _ chord: KeyChord) -> NSMenuItem {
        var modifiers: NSEvent.ModifierFlags = []
        if chord.modifiers.contains(.control) { modifiers.insert(.control) }
        if chord.modifiers.contains(.option) { modifiers.insert(.option) }
        if chord.modifiers.contains(.shift) { modifiers.insert(.shift) }
        if chord.modifiers.contains(.command) { modifiers.insert(.command) }
        return item(title, action, chord.key, modifiers)
    }

    /// A nil-targeted item, so AppKit sends the action to the first responder that handles it.
    private static func item(
        _ title: String, _ action: Selector, _ key: String = "", _ modifiers: NSEvent.ModifierFlags = .command
    ) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = modifiers
        return item
    }
}

/// A native Calendar popover can be key. Resolve its owning library window, not the last window the app opened.
@MainActor private func keyLibraryController() -> MainWindowController? {
    var window = NSApp.keyWindow
    while let current = window {
        if let controller = current.delegate as? MainWindowController { return controller }
        window = current.parent
    }
    return nil
}

private nonisolated final class LibraryMainMenu: NSMenu {
    @MainActor private(set) var eventHolder: NSMenuItem?
    @MainActor private var scopeRevision = 0

    @MainActor func configureEventMenu(_ holder: NSMenuItem) {
        eventHolder = holder
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(keyWindowChanged), name: name, object: nil)
        }
        updateEventMenu()
    }

    @MainActor @objc private func keyWindowChanged() {
        // A parent can resign before its popover becomes key. Read the final key window.
        Task { @MainActor in updateEventMenu() }
    }

    @MainActor private func updateEventMenu() {
        guard let eventHolder else { return }
        scopeRevision += 1
        let revision = scopeRevision
        let refresh: @MainActor @Sendable () -> Void = { [weak self] in
            guard let self, self.scopeRevision == revision else { return }
            self.updateEventMenu()
        }
        let show = withObservationTracking {
            keyLibraryController()?.isShowingCalendar == true
        } onChange: {
            Task { await refresh() }
        }
        if show, eventHolder.menu == nil {
            // Directly after View, so the Controls menu keeps its place before Window.
            insertItem(eventHolder, at: indexOfItem(withTitle: "View") + 1)
        } else if !show, eventHolder.menu === self {
            removeItem(eventHolder)
        }
    }
}

private nonisolated final class CalendarEventMenu: NSMenu, NSMenuDelegate, NSMenuItemValidation {
    @MainActor private let controller: () -> MainWindowController?

    @MainActor init(controller: @escaping () -> MainWindowController?) {
        self.controller = controller
        super.init(title: "Event")
        delegate = self
        // Only in a build that may change calendars, so the shortcut table and the menus always agree.
        if CalendarEditing.isAvailable { addEditingItems() }
    }

    @MainActor private func addEditingItems() {
        var rows: [(String, Selector, KeyChord, Int)] = [
            ("New Event", #selector(newEvent(_:)), LibraryShortcuts.newEvent, 0),
            ("Duplicate", #selector(duplicateEvent(_:)), LibraryShortcuts.duplicateEvent, 0),
        ]
        for (index, nudge) in LibraryShortcuts.eventNudges.enumerated() {
            rows.append(("Move \(nudge.1)", #selector(moveEvent(_:)), nudge.0, index))
        }
        for (title, action, chord, tag) in rows {
            var modifiers: NSEvent.ModifierFlags = []
            if chord.modifiers.contains(.control) { modifiers.insert(.control) }
            if chord.modifiers.contains(.option) { modifiers.insert(.option) }
            if chord.modifiers.contains(.shift) { modifiers.insert(.shift) }
            if chord.modifiers.contains(.command) { modifiers.insert(.command) }
            let item = NSMenuItem(title: title, action: action, keyEquivalent: chord.key)
            item.keyEquivalentModifierMask = modifiers
            item.target = self
            item.tag = tag
            addItem(item)
        }
    }

    @MainActor @objc private func newEvent(_ sender: Any?) {
        controller()?.newCalendarEvent()
    }

    @MainActor @objc private func duplicateEvent(_ sender: Any?) {
        controller()?.duplicateCalendarEvent()
    }

    @MainActor @objc private func moveEvent(_ sender: NSMenuItem) {
        controller()?.nudgeCalendarEvent(sender.tag)
    }

    required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    @MainActor func menuNeedsUpdate(_ menu: NSMenu) {
        for item in items where item.action == #selector(performEventAction(_:)) { removeItem(item) }
        // Duplicate has its own item above, with its chord.
        for action in controller()?.calendarEventMenuActions ?? [] where action.command != .duplicateEvent {
            let item = NSMenuItem(
                title: action.command.title, action: #selector(performEventAction(_:)), keyEquivalent: "")
            item.target = self
            item.tag = action.command.rawValue
            item.toolTip = action.help
            addItem(item)
        }
    }

    @MainActor func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(performEventAction(_:)) {
            return controller()?.calendarEventMenuActions.contains { $0.command.rawValue == menuItem.tag } == true
        }
        if menuItem.action == #selector(newEvent(_:)) { return controller()?.canAddCalendarEvent == true }
        if menuItem.action == #selector(duplicateEvent(_:)) || menuItem.action == #selector(moveEvent(_:)) {
            return controller()?.canChangeCalendarEvent == true
        }
        return controller()?.canGetCalendarInfo == true
    }

    @MainActor @objc func getInfo(_ sender: Any?) {
        controller()?.getCalendarInfo()
    }

    @MainActor @objc private func performEventAction(_ sender: NSMenuItem) {
        guard let command = CalendarEventActions.Command(rawValue: sender.tag) else { return }
        controller()?.performCalendarEventMenuAction(command)
    }
}

private nonisolated final class LibraryViewMenu: NSMenu, NSMenuDelegate, NSMenuItemValidation {
    @MainActor private let controller: @MainActor () -> MainWindowController?
    @MainActor weak var todayItem: NSMenuItem?
    @MainActor weak var showListItem: NSMenuItem?
    @MainActor weak var refreshItem: NSMenuItem?
    /// The D20 items drawn while Calendar shows (the unshifted Zoom In stays hidden, its chord still works).
    @MainActor var calendarItems: [NSMenuItem] = []
    @MainActor var calendarCommands: [ObjectIdentifier: MainWindowController.CalendarViewCommand] = [:]

    @MainActor init(controller: @escaping @MainActor () -> MainWindowController?) {
        self.controller = controller
        super.init(title: "View")
    }

    required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    @MainActor private var todayController: MainWindowController? {
        guard let controller = controller(), controller.canGoToCalendarToday else { return nil }
        return controller
    }

    @MainActor private var refreshController: MainWindowController? {
        guard let controller = controller(), controller.canRefreshCalendars else { return nil }
        return controller
    }

    @MainActor func menuNeedsUpdate(_ menu: NSMenu) {
        let showingCalendar = controller()?.isShowingCalendar == true
        todayItem?.isHidden = !showingCalendar
        showListItem?.isHidden = !showingCalendar
        refreshItem?.isHidden = refreshController == nil
        for item in calendarItems { item.isHidden = !showingCalendar }
    }

    @MainActor func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if let command = calendarCommands[ObjectIdentifier(menuItem)] {
            return controller()?.canPerform(command) == true
        }
        if menuItem === todayItem { return todayController != nil }
        if menuItem === showListItem { return controller()?.canShowCalendarList == true }
        return refreshController != nil
    }

    @MainActor @objc func goToToday(_ sender: Any?) {
        todayController?.goToCalendarToday()
    }

    @MainActor @objc func refreshCalendars(_ sender: Any?) {
        refreshController?.refreshCalendars()
    }

    @MainActor @objc func showCalendarList(_ sender: Any?) {
        controller()?.showCalendarList()
    }

    @MainActor @objc func performCalendarCommand(_ sender: Any?) {
        guard let item = sender as? NSMenuItem, let command = calendarCommands[ObjectIdentifier(item)] else { return }
        controller()?.perform(command)
    }
}
