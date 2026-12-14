import AppKit
import HaloUI

/// The main menu (design.md D4). Every command is nil-targeted, so it travels the responder chain. The library's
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

        let mainMenu = NSMenu()
        // The File menu holds only note commands, so it exists only when Notes ship.
        let notes = registry.showsNoteActions
        let fileMenu = notes ? [Self.fileMenu()] : []
        let formatMenu = notes ? [Self.formatMenu()] : []
        for submenu in [appMenu()] + fileMenu + [editMenu(notes: notes)] + formatMenu
            + [viewMenu(registry: registry), windowMenu, helpMenu]
        {
            let holder = NSMenuItem(title: submenu.title, action: nil, keyEquivalent: "")
            holder.submenu = submenu
            mainMenu.addItem(holder)
        }
        return mainMenu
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
    static func formatMenu() -> NSMenu {
        menu(
            "Format",
            [
                chordItem("Bold", #selector(HaloTextView.formatBold(_:)), NoteShortcuts.bold),
                chordItem("Italic", #selector(HaloTextView.formatItalic(_:)), NoteShortcuts.italic),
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

    private static func fileMenu() -> NSMenu {
        menu(
            "File",
            [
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
                .separator(),
                chordItem(
                    "Move to Trash", #selector(AppDelegate.moveLibraryItemsToTrash(_:)), LibraryShortcuts.moveToTrash),
            ])
    }

    /// The visible primary sections with Command-digits by position, the modes some visible section offers, Back and
    /// the palette, then the window items.
    private static func viewMenu(registry: LibrarySectionRegistry) -> NSMenu {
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
        if registry.showsNoteActions {
            // Answered by the note view and its text view; a later view can answer the size keys its own way (D5).
            items += [
                chordItem(
                    "Reading View", #selector(MainWindowController.toggleReadingView(_:)), NoteShortcuts.readingView),
                chordItem("Bigger", #selector(HaloTextView.makeTextLarger(_:)), NoteShortcuts.bigger),
                chordItem("Smaller", #selector(HaloTextView.makeTextSmaller(_:)), NoteShortcuts.smaller),
                chordItem("Actual Size", #selector(HaloTextView.makeTextStandardSize(_:)), NoteShortcuts.actualSize),
                chordItem(
                    "Show Inspector", #selector(MainWindowController.toggleNoteInspector(_:)), NoteShortcuts.inspector),
                .separator(),
            ]
        }
        items += [
            chordItem("Back", #selector(AppDelegate.libraryBack(_:)), LibraryShortcuts.back),
            .separator(),
            chordItem(
                "Command Palette…", #selector(AppDelegate.showCommandPalette(_:)), LibraryShortcuts.commandPalette),
            .separator(),
            item("Show Sidebar", #selector(NSSplitViewController.toggleSidebar(_:)), "s", [.command, .control]),
            item("Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control]),
        ]
        return menu("View", items)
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
