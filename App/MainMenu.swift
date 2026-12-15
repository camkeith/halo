import AppKit
import HaloUI

/// The main menu (design.md D4). Every command is nil-targeted, so it travels the responder chain. The library's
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

        let mainMenu = NSMenu()
        let fileMenu = registry.showsMoveToTrash ? [Self.fileMenu(registry: registry)] : []
        let askMenus = registry.shipped.contains(.ask) ? [askMenu()] : []
        let menus =
            [appMenu(checksForUpdates: checksForUpdates)] + fileMenu + [editMenu(), viewMenu(registry: registry)]
            + askMenus + [controlsMenu(), windowMenu, helpMenu]
        for submenu in menus {
            let holder = NSMenuItem(title: submenu.title, action: nil, keyEquivalent: "")
            holder.submenu = submenu
            mainMenu.addItem(holder)
        }
        return mainMenu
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

    private static func fileMenu(registry: LibrarySectionRegistry) -> NSMenu {
        var items: [NSMenuItem] = []
        if registry.showsNoteActions {
            items += [
                chordItem("Open Quickly…", #selector(AppDelegate.openQuickly(_:)), LibraryShortcuts.openQuickly),
                item("New Folder…", #selector(AppDelegate.newLibraryFolder(_:))),
                .separator(),
            ]
        }
        items.append(
            chordItem("Move to Trash", #selector(AppDelegate.moveLibraryItemsToTrash(_:)), LibraryShortcuts.moveToTrash)
        )
        if registry.shipped.contains(.ask) {
            items.append(
                chordItem(
                    "Delete Immediately…", #selector(MainWindowController.deleteChatImmediately(_:)),
                    LibraryShortcuts.deleteChatImmediately))
        }
        return menu("File", items)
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
