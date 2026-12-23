import AppKit
import HaloData
import HaloUI
import Testing

@testable import Halo

/// Keyboard focus in the main window (add-library-views K9, K10, D14): Command-Shift-F focuses the toolbar search
/// field, the palette takes Down, Return and Escape from its field and gives focus back, and Command-Delete stays
/// with a field that is being edited.
@Suite(.serialized) @MainActor struct LibraryFocusTests {
    @Test func searchCommandFocusesToolbarField() async throws {
        let (controller, model) = makeController()
        defer { controller.window.close() }
        try await settle(controller)
        #expect(controller.window.delegate === controller)

        controller.searchLibrary(nil)
        try await waitUntil { toolbarSearchFieldIsEditing(controller.window) }
        #expect(model.state.lens.query.isEmpty, "Command-Shift-F fills nothing in")
    }

    @Test func paletteKeysMoveRunAndClose() async throws {
        let (controller, model) = makeController()
        defer { controller.window.close() }
        try await settle(controller)
        let window = controller.window
        let list = try #require(collectionTable(in: window), "no collection table")
        #expect(window.makeFirstResponder(list))

        // Down three times and Return run the fourth row: Go to Home, Go to Notes, Go to Meetings, Go to Dictations.
        controller.showCommandPalette(nil)
        try await waitUntil { overlayFieldIsEditing(window) }
        try await Task.sleep(for: .milliseconds(300))
        for key in [Key.down, Key.down, Key.down, Key.returnKey] {
            window.sendEvent(key.event(in: window))
            try await Task.sleep(for: .milliseconds(150))
        }
        try await waitUntil { model.state.overlay == nil }
        #expect(model.state.destination == .section(.dictations), "\(responderReport(window))")

        // Escape closes the palette and focus returns to where it was. The Dictations list replaces Home's first.
        try await Task.sleep(for: .milliseconds(500))
        let previous = try #require(collectionTable(in: window))
        #expect(window.makeFirstResponder(previous))
        controller.showCommandPalette(nil)
        try await waitUntil { overlayFieldIsEditing(window) }
        if !overlayFieldIsEditing(window) {
            Issue.record("overlay \(String(describing: model.state.overlay)); \(responderReport(window))")
        }
        window.sendEvent(Key.escape.event(in: window))
        try await waitUntil { model.state.overlay == nil }
        try await waitUntil { window.firstResponder === previous }
        if window.firstResponder !== previous { Issue.record("\(responderReport(window))") }
    }

    /// Command-K just after a click in the list, or just after another section opened, on a Mac that is busy for a
    /// moment: the field takes the keyboard and its keys, and gives the keyboard back.
    @Test(arguments: [false, true]) func paletteTakesTheKeyboardWhileTheWindowSettles(opensSection: Bool) async throws {
        let (controller, model) = makeController()
        defer { controller.window.close() }
        try await settle(controller)
        let window = controller.window
        for delay in [4, 40, 90] {
            if opensSection {
                let home = model.state.destination == .section(.home)
                model.state.destination = .section(home ? .dictations : .home)
            } else {
                let list = try #require(collectionTable(in: window))
                #expect(window.makeFirstResponder(list))
            }
            controller.showCommandPalette(nil)
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(delay))
                keepBusy()
            }
            try await waitUntil { overlayFieldIsEditing(window) }
            window.sendEvent(Key.escape.event(in: window))
            try await waitUntil { model.state.overlay == nil }
            try await Task.sleep(for: .milliseconds(250))
        }
    }

    /// A command that gives the keyboard to another field keeps it there: the palette asks for it only until its first key.
    @Test func searchLibraryFromThePaletteKeepsTheKeyboard() async throws {
        let (controller, model) = makeController()
        defer { controller.window.close() }
        try await settle(controller)
        let window = controller.window
        let list = try #require(collectionTable(in: window))
        #expect(window.makeFirstResponder(list))
        controller.showCommandPalette(nil)
        try await waitUntil { overlayFieldIsEditing(window) }
        for character in "search library" { window.sendEvent(Key.character(String(character)).event(in: window)) }
        window.sendEvent(Key.returnKey.event(in: window))
        try await waitUntil { model.state.overlay == nil && toolbarSearchFieldIsEditing(window) }
        // The palette asks for the keyboard for one second.
        try await Task.sleep(for: .milliseconds(1200))
        #expect(toolbarSearchFieldIsEditing(window), "\(responderReport(window))")
    }

    /// Holds the main thread, as a busy Mac does.
    private func keepBusy() { usleep(250_000) }

    @Test func commandDeleteStaysWithSearchField() async throws {
        let store = try await LibraryTestStore()
        defer { store.remove() }
        let note = try await store.store.insertNote(
            title: "Q1 planning", body: "Goals", createdAt: LibraryFixtures.now.addingTimeInterval(-600))
        let model = LibraryWindowModel(
            store: store.store, registry: LibraryFixtures.registry, defaults: LibraryTestStore.defaults())
        await model.storeOpened()
        let controller = MainWindowController(model: model)
        defer { controller.window.close() }
        try await settle(controller)
        let window = controller.window
        model.state.selection = [LibraryWindowState.rowID(.note, note)]
        #expect(model.state.selectedNoteIDs == [note])
        model.host.dictationsSelection = { _ in "stale" }
        #expect(model.deletionTargets == [LibraryWindowState.rowID(.note, note)])

        let menu = withAppMenusKept { MainMenu.make(registry: LibraryFixtures.registry) }
        let trash = try #require(
            ShortcutCollisions.items(in: menu).first { $0.action == #selector(AppDelegate.moveLibraryItemsToTrash(_:)) }
        )

        // With the collection focused Move to Trash is available; that is what the field takes away.
        let list = try #require(collectionTable(in: window))
        #expect(window.makeFirstResponder(list))
        #expect(controller.validateMenuItem(trash))

        controller.searchLibrary(nil)
        try await waitUntil { toolbarSearchFieldIsEditing(window) }
        #expect(!controller.validateMenuItem(trash))
        let erase = try #require(
            ShortcutCollisions.items(in: menu).first {
                $0.action == #selector(AppDelegate.deleteLibraryItemsImmediately(_:))
            })
        #expect(!controller.validateMenuItem(erase))
        controller.deleteLibraryItemsImmediately(nil)
        controller.moveLibraryItemsToTrash(nil)
        #expect(model.state.alert == nil)

        let event = Key.commandDelete.event(in: window)
        #expect(!menu.performKeyEquivalent(with: event))
        window.sendEvent(event)
        try await Task.sleep(for: .milliseconds(300))
        #expect(try await store.store.trashRows().isEmpty)
        #expect(model.state.snapshot.notes.map(\.id) == [note])
    }

    /// File › Move to Trash and Delete Immediately… never reach the main window's dictation from another window,
    /// such as Settings with a Dictionary row selected (add-trash-everywhere D15): disabled there, and the app
    /// delegate's fallback trashes nothing.
    @Test func trashCommandsAreOffWhileAnotherWindowIsKey() async throws {
        let delegate = AppDelegate(networkDefaults: LibraryTestStore.defaults())
        delegate.libraryBack(nil)
        let controller = try #require(delegate.mainWindowController)
        defer { controller.window.close() }
        controller.window.setFrameAutosaveName("")
        try await Task.sleep(for: .milliseconds(300))
        delegate.libraryModel.state.path = [.item(.dictation, "shown-dictation")]
        #expect(delegate.libraryModel.deletionTargets == ["dictation:shown-dictation"])

        let settings = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled], backing: .buffered,
            defer: false)
        settings.isReleasedWhenClosed = false
        defer { settings.close() }
        // Key while the test app is active; with activation refused, no window is key. Either way the main window
        // is not, which is what the menu checks.
        NSApp.activate()
        settings.makeKeyAndOrderFront(nil)
        try await Task.sleep(for: .milliseconds(300))
        try #require(!controller.window.isKeyWindow)

        let actions = [
            #selector(AppDelegate.moveLibraryItemsToTrash(_:)),
            #selector(AppDelegate.deleteLibraryItemsImmediately(_:)),
        ]
        for action in actions {
            let item = NSMenuItem(title: "", action: action, keyEquivalent: "")
            #expect(!delegate.validateMenuItem(item))
        }
        delegate.moveLibraryItemsToTrash(nil)
        delegate.deleteLibraryItemsImmediately(nil)
        #expect(delegate.libraryModel.state.alert == nil)
        #expect(delegate.libraryModel.state.path == [.item(.dictation, "shown-dictation")])
        #expect(!controller.window.isKeyWindow, "the fallback does not bring the main window forward")
    }

    @Test(arguments: [Key.delete, .deleteForward])
    func trashDeleteConfirmsOnlyTheFocusedSingleNote(key: Key) async throws {
        let store = try await LibraryTestStore()
        defer { store.remove() }
        let now = LibraryFixtures.now
        let note = try await store.store.insertNote(title: "Selected note", body: "Fixture", createdAt: now)
        let other = try await store.store.insertNote(title: "Other note", body: "Fixture", createdAt: now)
        try await store.store.trashNote(id: note, at: now)
        try await store.store.trashNote(id: other, at: now.addingTimeInterval(-1))
        let model = LibraryWindowModel(
            store: store.store, registry: LibraryFixtures.registry, defaults: LibraryTestStore.defaults())
        await model.storeOpened()
        model.state.select(.section(.trash))
        let controller = MainWindowController(model: model)
        defer { controller.window.close() }
        try await settle(controller)

        let window = controller.window
        let table = try #require(collectionTable(in: window))
        try #require(table.numberOfRows == 2 && window.makeFirstResponder(table))
        window.sendEvent(key.event(in: window))
        #expect(model.state.selection.isEmpty && model.state.alert == nil)

        table.selectRowIndexes(IndexSet(integersIn: 0..<2), byExtendingSelection: false)
        try await waitUntil { model.state.selection.count == 2 }
        window.sendEvent(key.event(in: window))
        #expect(model.state.alert == nil)

        let rowID = LibraryWindowState.rowID(.note, note)
        let index = try #require(model.state.trashRows.firstIndex { $0.id == rowID })
        table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        try await waitUntil { model.state.selection == [rowID] }
        for modifier in [NSEvent.ModifierFlags.command, .shift, .option, .control] {
            window.sendEvent(key.event(in: window, adding: modifier))
            #expect(model.state.alert == nil)
        }

        controller.searchLibrary(nil)
        try await waitUntil { toolbarSearchFieldIsEditing(window) }
        window.sendEvent(key.event(in: window))
        #expect(toolbarSearchFieldIsEditing(window) && model.state.alert == nil)

        try #require(model.state.selection == [rowID])
        try #require(window.makeFirstResponder(table) && window.firstResponder === table)
        window.sendEvent(key.event(in: window))
        try await waitUntil { model.state.alert == .deleteNow(id: note, kind: .note) }
        #expect(Set(try await store.store.trashRows().map(\.id)) == [note, other])
    }

    // MARK: Helpers

    private func makeController() -> (MainWindowController, LibraryWindowModel) {
        let model = LibraryWindowModel(
            store: nil, registry: LibraryFixtures.registry, defaults: LibraryTestStore.defaults())
        model.state = LibraryFixtures.state()
        return (MainWindowController(model: model), model)
    }

    /// Shows the window as key and waits for SwiftUI to lay it out.
    private func settle(_ controller: MainWindowController) async throws {
        controller.window.setFrameAutosaveName("")
        controller.show()
        try await Task.sleep(for: .milliseconds(500))
    }
}

@MainActor func responderReport(_ window: NSWindow) -> String {
    let responder = window.firstResponder
    let delegate = (responder as? NSTextView)?.delegate
    return "first responder \(responder.map { String(describing: type(of: $0)) } ?? "nil")"
        + ", delegate \(delegate.map { String(describing: type(of: $0)) } ?? "nil"), key \(window.isKeyWindow)"
}

/// A key as the window receives it.
enum Key {
    case down, up, shiftDown, shiftUp, returnKey, commandReturn, escape, delete, deleteForward, commandDelete
    case space, tab, commandZ, pageDown
    /// A printable character as typed, with no modifier (add-date-picker's typed line).
    case character(String)

    @MainActor func event(in window: NSWindow, adding extraModifiers: NSEvent.ModifierFlags = []) -> NSEvent {
        let (characters, code, modifiers): (String, UInt16, NSEvent.ModifierFlags) =
            switch self {
            case .down: ("\u{F701}", 125, [.numericPad, .function])
            case .up: ("\u{F700}", 126, [.numericPad, .function])
            case .shiftDown: ("\u{F701}", 125, [.numericPad, .function, .shift])
            case .shiftUp: ("\u{F700}", 126, [.numericPad, .function, .shift])
            case .returnKey: ("\r", 36, [])
            case .commandReturn: ("\r", 36, .command)
            case .escape: ("\u{1B}", 53, [])
            case .delete: ("\u{7F}", 51, [])
            case .deleteForward: ("\u{F728}", 117, .function)
            case .commandDelete: ("\u{7F}", 51, .command)
            case .space: (" ", 49, [])
            case .tab: ("\t", 48, [])
            case .commandZ: ("z", 6, .command)
            case .pageDown: ("\u{F72D}", 121, .function)
            case .character(let text): (text, 0, [])
            }
        return NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers.union(extraModifiers),
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, characters: characters,
            charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!
    }
}

/// Runs `body` and puts back the app's Window and Help menus, which `MainMenu.make` replaces.
@MainActor func withAppMenusKept<T>(_ body: () -> T) -> T {
    let windows = NSApp.windowsMenu
    let help = NSApp.helpMenu
    defer {
        NSApp.windowsMenu = windows
        NSApp.helpMenu = help
    }
    return body()
}

/// The field editor's owner when a text field is being edited in `window`.
@MainActor func editedField(_ window: NSWindow) -> NSTextField? {
    guard let editor = window.firstResponder as? NSTextView, editor.isFieldEditor else { return nil }
    return editor.delegate as? NSTextField
}

/// True while the toolbar's search field is being edited.
@MainActor func toolbarSearchFieldIsEditing(_ window: NSWindow) -> Bool {
    guard let field = editedField(window) as? NSSearchField else { return false }
    return !(window.contentView.map { field.isDescendant(of: $0) } ?? false)
}

/// True while a text field inside the content (the overlay's field) is being edited.
@MainActor func overlayFieldIsEditing(_ window: NSWindow) -> Bool {
    guard let field = editedField(window), !(field is NSSearchField), let content = window.contentView else {
        return false
    }
    return field.isDescendant(of: content)
}

/// The detail collection's table (the Timeline `List` or the List `Table`), outside the sidebar.
@MainActor func collectionTable(in window: NSWindow) -> NSTableView? {
    guard let content = window.contentView else { return nil }
    let views = allViews(in: content)
    let split = views.lazy.compactMap { $0 as? NSSplitView }.first
    let sidebar = split?.arrangedSubviews.first
    return views.compactMap { $0 as? NSTableView }.first { table in
        !(sidebar.map { table.isDescendant(of: $0) } ?? false)
    }
}

@MainActor func allViews(in view: NSView) -> [NSView] {
    view.subviews.flatMap { [$0] + allViews(in: $0) }
}
