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

    @Test func notesBindTheirChordsOnlyWithNotes() {
        let shipping = Set(menuItems(registry: LibraryFixtures.shipping).compactMap(ShortcutCollisions.chord))
        let fixture = Set(menuItems(registry: LibraryFixtures.registry).compactMap(ShortcutCollisions.chord))
        for chord in [LibraryShortcuts.openQuickly, LibraryShortcuts.moveToTrash] {
            #expect(!shipping.contains(chord), "\(chord) is bound without Notes")
            #expect(fixture.contains(chord), "\(chord) is not bound with Notes")
        }
        // Command-digits follow the visible primary sections: Home, Meetings and Dictations, then Notes in between.
        #expect(shipping.contains(LibraryShortcuts.section(digit: 3)))
        #expect(!shipping.contains(LibraryShortcuts.section(digit: 4)))
        #expect(fixture.contains(LibraryShortcuts.section(digit: 4)))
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
        let fileMenu = withAppMenusKept { MainMenu.make(registry: .shipping) }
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
        menu.items.flatMap { item in [item] + (item.submenu.map(items(in:)) ?? []) }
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
