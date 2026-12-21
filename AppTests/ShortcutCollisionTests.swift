import AppKit
import Carbon.HIToolbox
import Foundation
import HaloPlatform
import HaloUI
import Testing

@testable import Halo

/// The main menu against the shortcut table (add-library-views D14, synthesis R38): no chord twice, no reserved or
/// global chord bound by a menu item, every bound menu chord has its item and every item chord is in the table.
@Suite @MainActor struct ShortcutCollisionTests {
    /// A build without Notes, as before add-notes-editor shipped it (D18).
    private static let withoutNotes = LibrarySectionRegistry(shipped: [.home, .dictations])

    /// The shipping registry and the fixture registry with Notes (LibraryFixtures, D15).
    @Test(arguments: [
        LibraryOwnerViews.liveRegistry,
        LibrarySectionRegistry.shipping,
        LibrarySectionRegistry(shipped: [.home, .notes, .dictations, .folders, .tags, .trash]),
    ])
    func menuMatchesTable(registry: LibrarySectionRegistry) {
        let items = menuItems(registry: registry)
        #expect(!items.isEmpty)
        let problems = ShortcutCollisions.check(items: items, table: LibraryShortcuts.table(registry: registry))
        #expect(problems.isEmpty, "\(problems.joined(separator: "\n"))")
    }

    @Test(.disabled(if: ProcessInfo.processInfo.environment["HALO_SKIP_CAPTURE_TESTS"] == "1"))
    func refreshCalendarShortcutFollowsTheSelectedSectionAndWorksInEventDetails() async throws {
        let menu = try #require(NSApp.mainMenu)
        let view = try #require(menu.item(withTitle: "View")?.submenu)
        let refresh = try #require(view.item(withTitle: "Refresh Calendars"))
        #expect(ShortcutCollisions.chord(refresh) == KeyChord("r", .command))

        let calendar = CalendarSectionHarness(events: [CalendarModelHarness.event("review", day: 9, hour: 10)])
        calendar.model.setAccessibility(reduceMotion: true)
        let library = LibraryWindowModel(store: nil, defaults: LibraryTestStore.defaults())
        let controller = MainWindowController(model: library, calendar: calendar.section)
        let window = controller.window
        window.setFrameAutosaveName("")
        defer {
            calendar.section.popovers.dismissEventImmediately()
            window.close()
        }
        NSApp.activate()
        controller.showUnoccluded()
        try #require(await eventually { window.isKeyWindow }, "The library window was not key.")

        func shortcut(in window: NSWindow) throws -> NSEvent {
            try #require(
                NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
                    windowNumber: window.windowNumber, context: nil, characters: "r", charactersIgnoringModifiers: "r",
                    isARepeat: false, keyCode: 15))
        }
        func refreshCount() -> Int {
            calendar.model.backend.counters.withLock { $0.sourceRefreshes }
        }

        view.delegate?.menuNeedsUpdate?(view)
        #expect(refresh.isHidden)
        #expect((refresh.target as? NSMenuItemValidation)?.validateMenuItem(refresh) == false)

        library.state.select(.section(.calendar))
        try #require(await calendar.model.drawn(["review"]))
        try #require(await eventually { refreshCount() > 0 })
        let baseline = refreshCount()
        // The shortcut must work on entering Calendar without first opening the View menu.
        #expect(try menu.performKeyEquivalent(with: shortcut(in: window)))
        try #require(await eventually { refreshCount() == baseline + 1 })
        view.delegate?.menuNeedsUpdate?(view)
        #expect(!refresh.isHidden)

        let root = try #require(window.contentView)
        let anchor = NSView(frame: NSRect(x: 240, y: 160, width: 100, height: 40))
        root.addSubview(anchor)
        let model = calendar.model.model
        let key = CalendarModelHarness.key("review")
        let event = try #require(model.occurrences[key])
        model.selection = .event(key)
        calendar.section.popovers.openWeekEvent(event, in: model, calendar: calendar.section.calendar, at: anchor)
        let child = try #require(window.childWindows?.first { $0.isVisible })
        child.makeKey()
        try #require(await eventually { child.isKeyWindow }, "The calendar popover was not key.")
        #expect(try menu.performKeyEquivalent(with: shortcut(in: child)))
        try #require(await eventually { refreshCount() == baseline + 2 })
        #expect(child.isVisible)
        #expect(model.openPopover == .event(key))

        calendar.section.popovers.dismissEventImmediately()
        controller.showUnoccluded()
        library.state.select(.section(.home))
        // AppKit can report a key-equivalent match even when its action is unavailable.
        _ = try menu.performKeyEquivalent(with: shortcut(in: window))
        view.delegate?.menuNeedsUpdate?(view)
        #expect(refresh.isHidden)
        #expect((refresh.target as? NSMenuItemValidation)?.validateMenuItem(refresh) == false)
        try await Task.sleep(for: .milliseconds(100))
        #expect(refreshCount() == baseline + 2)
    }

    @Test func notesBindTheirChordsOnlyWithNotes() {
        let withoutNotes = Set(menuItems(registry: Self.withoutNotes).compactMap(ShortcutCollisions.chord))
        let fixture = Set(menuItems(registry: LibraryFixtures.registry).compactMap(ShortcutCollisions.chord))
        #expect(!withoutNotes.contains(LibraryShortcuts.openQuickly), "⌘O is bound without Notes")
        #expect(fixture.contains(LibraryShortcuts.openQuickly), "⌘O is not bound with Notes")
        // Move to Trash ships with Dictations as well as Notes (add-trash-everywhere D9).
        #expect(withoutNotes.contains(LibraryShortcuts.moveToTrash))
        #expect(fixture.contains(LibraryShortcuts.moveToTrash))
        // Command-digits follow the visible primary sections.
        // withoutNotes is Home and Dictations. Shipping adds People, Graph and Inbox after Dictations, so digits 1 to
        // 6 keep their sections.
        // The notes fixture has no Calendar: Home, Notes, Meetings, Dictations.
        #expect(Self.withoutNotes.section(forDigit: 2) == .dictations)
        #expect(withoutNotes.contains(LibraryShortcuts.section(digit: 2)))
        #expect(!withoutNotes.contains(LibraryShortcuts.section(digit: 3)))
        #expect(LibrarySectionRegistry.shipping.section(forDigit: 2) == .calendar)
        #expect(LibrarySectionRegistry.shipping.section(forDigit: 4) == .notes)
        #expect(LibrarySectionRegistry.shipping.section(forDigit: 6) == .dictations)
        #expect(LibrarySectionRegistry.shipping.section(forDigit: 7) == .people)
        #expect(LibrarySectionRegistry.shipping.section(forDigit: 8) == .graph)
        #expect(LibrarySectionRegistry.shipping.section(forDigit: 9) == .actionItems)
        #expect(LibrarySectionRegistry.shipping.primaryShortcutDigit(for: .sources) == nil)
        #expect(LibraryFixtures.registry.section(forDigit: 2) == .notes)
        #expect(LibraryFixtures.registry.section(forDigit: 4) == .dictations)
        #expect(fixture.contains(LibraryShortcuts.section(digit: 4)))
        #expect(!fixture.contains(LibraryShortcuts.refreshCalendars))
    }

    /// Help › Keyboard Shortcuts holds Command-/ once (add-onboarding-shortcuts D12).
    @Test func keyboardShortcutsHoldsCommandSlashOnce() {
        let items = menuItems(registry: .shipping).filter {
            ShortcutCollisions.chord($0) == LibraryShortcuts.keyboardShortcuts
        }
        #expect(items.map(\.title) == ["Keyboard Shortcuts"])
        #expect(items.first?.action == #selector(AppDelegate.showKeyboardShortcuts(_:)))
        #expect(items.first?.menu?.title == "Help")
    }

    /// The note editor's chords (add-notes-editor D11, D14, D16, D18) bind only with Notes, never a global hotkey.
    @Test func noteChordsBindOnlyWithNotes() {
        let withoutNotes = Set(menuItems(registry: Self.withoutNotes).compactMap(ShortcutCollisions.chord))
        let fixture = Set(menuItems(registry: LibraryFixtures.registry).compactMap(ShortcutCollisions.chord))
        let chords = [
            NoteShortcuts.newNote, NoteShortcuts.today, NoteShortcuts.saveVersion, NoteShortcuts.matchStyle,
            NoteShortcuts.find, NoteShortcuts.findAndReplace, NoteShortcuts.findNext, NoteShortcuts.findPrevious,
            NoteShortcuts.bold, NoteShortcuts.italic, NoteShortcuts.strikethrough,
            NoteShortcuts.highlight, NoteShortcuts.readingView, NoteShortcuts.bigger, NoteShortcuts.smaller,
            NoteShortcuts.actualSize, NoteShortcuts.inspector,
        ]
        #expect(Set(chords).count == chords.count)
        for chord in chords {
            #expect(fixture.contains(chord), "\(chord) is not bound with Notes")
            #expect(!withoutNotes.contains(chord), "\(chord) is bound without Notes")
        }
        let table = LibraryShortcuts.table(registry: LibraryFixtures.registry)
        let globals = Set(table.filter { $0.status == .global }.map(\.chord))
        let editorKeys = (1...4).map { KeyChord(String($0), [.control, .option]) } + [KeyChord("k", .command)]
        for chord in chords + editorKeys {
            #expect(!globals.contains(chord), "\(chord) is a Halo global hotkey")
        }
        // The inspector tabs and ⌘K's link hand-off are keys inside the editor, never menu items; ⌘K stays the
        // palette's one menu item.
        for chord in editorKeys.dropLast() {
            #expect(table.contains { $0.chord == chord && $0.scope == .view && $0.status == .bound })
            #expect(!fixture.contains(chord))
        }
        #expect(
            menuItems(registry: LibraryFixtures.registry).filter {
                ShortcutCollisions.chord($0) == KeyChord("k", .command)
            }.count == 1)
    }

    /// Insert and Format's block chords (add-notes-live-editing D15) bind only with Notes, each once, in the menu
    /// the table names, and none is a global hotkey.
    @Test func liveEditingChordsBindOnlyWithNotes() {
        let withoutNotes = Set(menuItems(registry: Self.withoutNotes).compactMap(ShortcutCollisions.chord))
        let items = menuItems(registry: LibraryFixtures.registry)
        let chords: [(KeyChord, String, String)] = [
            (NoteShortcuts.bodyText, "Body Text", "Format"), (NoteShortcuts.heading1, "Heading 1", "Format"),
            (NoteShortcuts.heading2, "Heading 2", "Format"), (NoteShortcuts.heading3, "Heading 3", "Format"),
            (NoteShortcuts.bulletedList, "Bulleted List", "Format"),
            (NoteShortcuts.numberedList, "Numbered List", "Format"), (NoteShortcuts.checklist, "Checklist", "Format"),
            (NoteShortcuts.quote, "Quote", "Format"), (NoteShortcuts.codeBlock, "Code Block\u{2026}", "Format"),
            (NoteShortcuts.table, "Table\u{2026}", "Insert"),
        ]
        let table = LibraryShortcuts.table(registry: LibraryFixtures.registry)
        for (chord, title, menu) in chords {
            let bound = items.filter { ShortcutCollisions.chord($0) == chord }
            #expect(bound.map(\.title) == [title], "\(chord)")
            #expect(bound.first?.menu?.title == menu, "\(chord)")
            #expect(!withoutNotes.contains(chord), "\(chord) is bound without Notes")
            let rows = table.filter { $0.chord == chord }
            #expect(rows.count == 1 && rows.first?.owner == "add-notes-live-editing", "\(chord)")
            #expect(rows.first?.status == .bound && rows.first?.scope == .menu, "\(chord)")
        }
        let keys = table.filter { $0.owner == "add-notes-live-editing" && $0.scope == .view }
        #expect(keys.map(\.chord.display) == ["⇥", "⇧⇥", "⌫"])
        #expect(
            table.first { $0.chord == KeyChord(KeyChord.returnKey, .command) }?.meaning
                == "Send Now, or follow a link in a note")
        let shipping = LibraryShortcuts.table(registry: .shipping)
        #expect(
            shipping.filter { $0.chord == KeyChord(KeyChord.deleteKey, []) }.map(\.meaning) == [
                "Delete Event, or end a list item or heading at its start in a note"
            ])
    }

    /// Control and Option is a dictation chord (the fallback, or the key itself), so a menu chord that holds them also
    /// holds ⌘ or ⇧, which `KeyMapper` reads as another chord (add-notes-live-editing D15). Only the view rows that
    /// came before it hold Control and Option alone: there the next key discards the session.
    @Test func controlOptionMenuChordsAreNotTheDictationChord() {
        func flags(_ modifiers: KeyChord.Modifiers) -> CGEventFlags {
            var flags: CGEventFlags = []
            if modifiers.contains(.control) { flags.insert(.maskControl) }
            if modifiers.contains(.option) { flags.insert(.maskAlternate) }
            if modifiers.contains(.shift) { flags.insert(.maskShift) }
            if modifiers.contains(.command) { flags.insert(.maskCommand) }
            return flags
        }
        let table = LibraryShortcuts.table(registry: LibraryFixtures.registry)
        let holding = table.filter { $0.chord.modifiers.isSuperset(of: [.control, .option]) }
        #expect(holding.contains { $0.owner == "add-notes-live-editing" })
        for row in holding where row.scope == .menu && row.status == .bound {
            #expect(
                !flags(row.chord.modifiers).isDisjoint(with: KeyMapper.chordWideners), "\(row.chord) \(row.meaning)")
            // The modifiers already down when Option lands: no session starts.
            var mapper = KeyMapper(controlOption: true)
            let event = KeyEvent.flags(
                keyCode: CGKeyCode(kVK_Option), flags: flags(row.chord.modifiers), machTime: 1)
            #expect(mapper.map(event) == .none, "\(row.chord) \(row.meaning)")
        }
        let bare = holding.filter { flags($0.chord.modifiers).isDisjoint(with: KeyMapper.chordWideners) }
        #expect(
            bare.allSatisfy { $0.scope != .menu || $0.status == .reserved },
            "\(bare.map(\.meaning))")
    }

    /// With a note's text view first responder, ⌘← and ⌘→ move the caret (no menu item claims them) and ⌘+ and ⌘−
    /// reach the text view's size actions (D5).
    @Test func textViewKeepsItsLineAndSizeKeys() {
        let view = HaloTextView(frame: NSRect(x: 0, y: 0, width: 400, height: 200))
        let name = "io.github.camkeith.halo.shortcut-tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        view.readingStyle = ReadingStyle(defaults: defaults)
        for registry in [LibraryFixtures.shipping, LibraryFixtures.registry] {
            let items = menuItems(registry: registry)
            for chord in [KeyChord(KeyChord.leftArrow, .command), KeyChord(KeyChord.rightArrow, .command)] {
                let claims = items.contains { ShortcutCollisions.chord($0) == chord }
                // Calendar's Previous and Next Period own these chords. A build without Calendar leaves them to the
                // text view (add-notes-editor D5). While a text view is first responder, Calendar disables them.
                #expect(claims == registry.visibleSections.contains(.calendar), "\(chord)")
            }
        }
        let items = menuItems(registry: LibraryFixtures.registry)
        for (chord, action) in [
            (NoteShortcuts.bigger, #selector(HaloTextView.makeTextLarger(_:))),
            (NoteShortcuts.smaller, #selector(HaloTextView.makeTextSmaller(_:))),
        ] {
            let item = items.first { ShortcutCollisions.chord($0) == chord }
            #expect(item?.action == action)
            #expect(view.responds(to: action))
            if let item { #expect(view.validateUserInterfaceItem(item)) }
        }
        let step = view.readingStyle?.step
        #expect(view.tryToPerform(#selector(HaloTextView.makeTextLarger(_:)), with: nil))
        #expect(view.readingStyle?.step == step.map { $0 + 1 })
    }

    @Test func globalRowsMatchDictationDefaults() {
        let rows = LibraryShortcuts.table(registry: .shipping).filter {
            $0.status == .global && ["add-dictation", "add-meeting-capture", "improve-notch-island"].contains($0.owner)
        }
        let hotkeys = rows.compactMap { InAppShortcuts.hotkey($0.chord) }
        // Quick Ask's ⌃⌘K is add-ask's global row, not add-dictation's (add-ask D12).
        let dictation = DictationShortcuts.defaultChords.filter { $0.key != .quickAsk }
        #expect(hotkeys.count == rows.count, "a global row has a key the recorder cannot map")
        #expect(Set(hotkeys) == Set(dictation.values))
        #expect(hotkeys.count == dictation.count)
    }

    @Test func askAddsChatDeletionWithoutNoteCommands() {
        let withoutNotes = LibrarySectionRegistry(shipped: [.home, .ask, .meetings, .dictations])
        let fileMenu = withAppMenusKept { MainMenu.make(registry: withoutNotes) }
            .item(withTitle: "File")?.submenu
        #expect(fileMenu?.items.map(\.title) == ["Move to Trash", "Delete Immediately…"])
        #expect(
            fileMenu?.items.compactMap(ShortcutCollisions.chord)
                == [LibraryShortcuts.moveToTrash, LibraryShortcuts.deleteChatImmediately])
    }

    /// improve-notch-island D20 (task 11.1): each notch default is the first candidate that no Halo action, no
    /// in-app chord and no other row of the table takes, and none uses Control-Option (VoiceOver).
    @Test func notchDefaultsAreTheFirstFreeCandidates() {
        let candidates: [(ShortcutAction, [String])] = [
            (.showHaloControls, ["n", "k", "j"]), (.hideWhilePresenting, ["h", "p", "x"]),
        ]
        let table = LibraryShortcuts.table(registry: .shipping)
        let inApp = InAppShortcuts.chords()
        for (action, keys) in candidates {
            var others = DictationShortcuts.defaultChords
            others[action] = nil
            let free = keys.map { KeyChord($0, [.control, .shift, .command]) }.first { chord in
                guard let hotkey = InAppShortcuts.hotkey(chord) else { return false }
                let refused = DictationShortcuts.refusal(for: hotkey, action: action, others: others, inApp: inApp)
                let taken = table.contains { $0.chord == chord && $0.meaning != action.title }
                return refused == nil && !taken
            }
            #expect(free.flatMap(InAppShortcuts.hotkey) == DictationShortcuts.defaultChords[action], "\(action)")
            #expect(!(free?.modifiers.isSuperset(of: [.control, .option]) ?? true))
        }
    }

    @Test func reservedChordFailsAndNamesItsOwner() {
        let item = NSMenuItem(title: "Timeline Strip", action: nil, keyEquivalent: "t")
        item.keyEquivalentModifierMask = [.control, .command]
        let problems = ShortcutCollisions.check(
            items: menuItems(registry: .shipping) + [item], table: LibraryShortcuts.table(registry: .shipping))
        #expect(problems.contains { $0.contains("⌃⌘T") && $0.contains("add-time-views") }, "\(problems)")
    }

    @Test func globalChordFailsAndNamesTheAction() {
        let item = NSMenuItem(title: "Paste", action: nil, keyEquivalent: "v")
        item.keyEquivalentModifierMask = [.control, .command]
        let problems = ShortcutCollisions.check(
            items: menuItems(registry: .shipping) + [item], table: LibraryShortcuts.table(registry: .shipping))
        #expect(problems.contains { $0.contains("⌃⌘V") && $0.contains("Paste Last Transcript") }, "\(problems)")
    }

    @Test func duplicateAndUnlistedChordsFail() {
        let duplicate = NSMenuItem(title: "Another Palette", action: nil, keyEquivalent: "k")
        duplicate.keyEquivalentModifierMask = .command
        let unlisted = NSMenuItem(title: "Unlisted", action: nil, keyEquivalent: "y")
        unlisted.keyEquivalentModifierMask = [.option, .command]
        let problems = ShortcutCollisions.check(
            items: menuItems(registry: .shipping) + [duplicate, unlisted],
            table: LibraryShortcuts.table(registry: .shipping))
        #expect(problems.contains { $0.contains("⌘K") && $0.contains("Another Palette") }, "\(problems)")
        #expect(problems.contains { $0.contains("⌥⌘Y") && $0.contains("not in the shortcut table") }, "\(problems)")
    }

    @Test func boundChordWithoutItemFails() {
        let items = menuItems(registry: .shipping).filter { ShortcutCollisions.chord($0) != LibraryShortcuts.back }
        let problems = ShortcutCollisions.check(items: items, table: LibraryShortcuts.table(registry: .shipping))
        #expect(problems.contains { $0.contains("⌘[") && $0.contains("no menu item") }, "\(problems)")
    }

    /// The running app's Edit menu has no Start Dictation item of AppKit's own: Halo's dictation is the only one
    /// offered (QA DIAG-14).
    @Test func editMenuOffersNoAppleDictation() throws {
        let edit = try #require(NSApp.mainMenu?.items.first { $0.title == "Edit" }?.submenu)
        let titles = edit.items.map(\.title)
        #expect(!edit.items.contains { $0.action == NSSelectorFromString("startDictation:") }, "\(titles)")
        #expect(UserDefaults.standard.bool(forKey: MainMenu.disabledDictationKey))
    }

    /// Every item of the main menu for `registry`.
    private func menuItems(registry: LibrarySectionRegistry) -> [NSMenuItem] {
        ShortcutCollisions.items(in: withAppMenusKept { MainMenu.make(registry: registry) })
    }
}

/// The collision check over menu items and the table (D14). Messages name the chord, its meaning and its owner.
enum ShortcutCollisions {
    @MainActor static func items(in menu: NSMenu) -> [NSMenuItem] {
        MainMenu.itemsForShortcutValidation(in: menu).flatMap { item in
            [item] + (item.submenu.map(items(in:)) ?? [])
        }
    }

    /// An item's chord, or nil when it has no key equivalent.
    @MainActor static func chord(_ item: NSMenuItem) -> KeyChord? {
        guard !item.keyEquivalent.isEmpty else { return nil }
        let mask = item.keyEquivalentModifierMask
        var modifiers: KeyChord.Modifiers = []
        if mask.contains(.control) { modifiers.insert(.control) }
        if mask.contains(.option) { modifiers.insert(.option) }
        if mask.contains(.shift) { modifiers.insert(.shift) }
        if mask.contains(.command) { modifiers.insert(.command) }
        return KeyChord(item.keyEquivalent, modifiers)
    }

    @MainActor static func check(items: [NSMenuItem], table: [ShortcutEntry]) -> [String] {
        var problems: [String] = []
        let menuRows = table.filter { $0.scope == .menu }
        var titles: [KeyChord: [String]] = [:]
        for item in items {
            guard let chord = chord(item) else { continue }
            titles[chord, default: []].append(item.title)
        }
        for (chord, names) in titles.sorted(by: { $0.key.display < $1.key.display }) {
            if names.count > 1 {
                problems.append("\(chord) is bound by more than one item: \(names.joined(separator: ", ")).")
            }
            let rows = menuRows.filter { $0.chord == chord }
            for row in rows where row.status == .reserved || row.status == .global {
                let kind = row.status == .global ? "a Halo global hotkey" : "reserved"
                problems.append(
                    "\(chord) is \(kind) for \(row.meaning) (\(row.owner)), but '\(names[0])' binds it.")
            }
            if !rows.contains(where: { $0.status == .bound || $0.status == .system }) {
                problems.append("\(chord) of '\(names[0])' is not in the shortcut table.")
            }
        }
        for row in menuRows where row.status == .bound && titles[row.chord] == nil {
            problems.append("\(row.chord) is bound for \(row.meaning) (\(row.owner)), but no menu item has it.")
        }
        return problems
    }
}
