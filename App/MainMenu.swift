import AppKit
import HaloUI
import Observation

/// The main menu (design.md D4). Most commands are nil-targeted, so they travel the responder chain. The library's
/// items come from the section registry (add-library-views D14): a command this build can never act on is not in the
/// menu. `AppDelegate` answers them at the end of the responder chain.
enum MainMenu {
    static func make(registry: LibrarySectionRegistry = .shipping) -> NSMenu {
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
                item("Halo Diagnostics", #selector(AppDelegate.showDiagnostics(_:))),
                item("Privacy Policy", #selector(AppDelegate.showPrivacyPolicy(_:))),
                item("Terms of Service", #selector(AppDelegate.showTerms(_:))),
                item("Acknowledgements", #selector(AppDelegate.showAcknowledgements(_:))),
            ])
        NSApp.helpMenu = helpMenu

        let mainMenu = LibraryMainMenu(title: "")
        // The File menu holds only note commands, so it exists only when Notes ship.
        let fileMenu = registry.showsNoteActions ? [Self.fileMenu()] : []
        for submenu in [appMenu()] + fileMenu + [editMenu(), viewMenu(registry: registry), windowMenu, helpMenu] {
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

    private static func appMenu() -> NSMenu {
        menu(
            "Halo",
            [
                item("About Halo", #selector(AppDelegate.showAbout(_:))),
                .separator(),
                // Opens the Settings window (add-dictation D11).
                item("Settings…", #selector(AppDelegate.showSettings(_:)), ","),
                .separator(),
                item("Hide Halo", #selector(NSApplication.hide(_:)), "h"),
                item("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]),
                item("Show All", #selector(NSApplication.unhideAllApplications(_:))),
                .separator(),
                item("Quit Halo", #selector(NSApplication.terminate(_:)), "q"),
            ])
    }

    private static func editMenu() -> NSMenu {
        menu(
            "Edit",
            [
                item("Undo", Selector(("undo:")), "z"),
                item("Redo", Selector(("redo:")), "z", [.command, .shift]),
                .separator(),
                item("Cut", #selector(NSText.cut(_:)), "x"),
                item("Copy", #selector(NSText.copy(_:)), "c"),
                item("Paste", #selector(NSText.paste(_:)), "v"),
                item("Select All", #selector(NSText.selectAll(_:)), "a"),
                .separator(),
                chordItem(
                    "Correct Dictation\u{2026}", #selector(AppDelegate.correctDictation(_:)),
                    LibraryShortcuts.correctDictation),
                chordItem("Search Library", #selector(AppDelegate.searchLibrary(_:)), LibraryShortcuts.searchLibrary),
            ])
    }

    private static func fileMenu() -> NSMenu {
        menu(
            "File",
            [
                chordItem("Open Quickly…", #selector(AppDelegate.openQuickly(_:)), LibraryShortcuts.openQuickly),
                item("New Folder…", #selector(AppDelegate.newLibraryFolder(_:))),
                .separator(),
                chordItem(
                    "Move to Trash", #selector(AppDelegate.moveLibraryItemsToTrash(_:)), LibraryShortcuts.moveToTrash),
            ])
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
            insertItem(eventHolder, at: indexOfItem(withTitle: "Window"))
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
    }

    required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    @MainActor func menuNeedsUpdate(_ menu: NSMenu) {
        for item in items where item.action == #selector(performEventAction(_:)) { removeItem(item) }
        for action in controller()?.calendarEventMenuActions ?? [] {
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
    }

    @MainActor func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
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
}
