import AppKit
import HaloPlatform
import HaloUI
import Testing

@testable import Halo

/// The main menu against the shortcut table (add-library-views D14, synthesis R38): no chord twice, no reserved or
/// global chord bound by a menu item, every bound menu chord has its item and every item chord is in the table.
@Suite @MainActor struct ShortcutCollisionTests {
    /// The shipping registry and the fixture registry with Notes (LibraryFixtures, D15).
    @Test(arguments: [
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
        controller.show()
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
        controller.show()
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
        let shipping = Set(menuItems(registry: LibraryFixtures.shipping).compactMap(ShortcutCollisions.chord))
        let fixture = Set(menuItems(registry: LibraryFixtures.registry).compactMap(ShortcutCollisions.chord))
        for chord in [LibraryShortcuts.openQuickly, LibraryShortcuts.moveToTrash] {
            #expect(!shipping.contains(chord), "\(chord) is bound without Notes")
            #expect(fixture.contains(chord), "\(chord) is not bound with Notes")
        }
        // Calendar and Notes each take the second digit in the registry where they appear.
        #expect(LibraryFixtures.shipping.section(forDigit: 2) == .calendar)
        #expect(LibraryFixtures.registry.section(forDigit: 2) == .notes)
        #expect(shipping.contains(LibraryShortcuts.section(digit: 3)))
        #expect(fixture.contains(LibraryShortcuts.section(digit: 3)))
        #expect(!fixture.contains(LibraryShortcuts.refreshCalendars))
    }

    @Test func globalRowsMatchDictationDefaults() {
        let rows = LibraryShortcuts.table(registry: .shipping).filter {
            $0.status == .global && $0.owner == "add-dictation"
        }
        let hotkeys = rows.compactMap { InAppShortcuts.hotkey($0.chord) }
        #expect(hotkeys.count == rows.count, "a global row has a key the recorder cannot map")
        #expect(Set(hotkeys) == Set(DictationShortcuts.defaultChords.values))
        #expect(hotkeys.count == DictationShortcuts.defaultChords.count)
    }

    @Test func reservedChordFailsAndNamesItsOwner() {
        let item = NSMenuItem(title: "Go to Date", action: nil, keyEquivalent: "g")
        item.keyEquivalentModifierMask = [.control, .command]
        let problems = ShortcutCollisions.check(
            items: menuItems(registry: .shipping) + [item], table: LibraryShortcuts.table(registry: .shipping))
        #expect(problems.contains { $0.contains("⌃⌘G") && $0.contains("add-time-views") }, "\(problems)")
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
