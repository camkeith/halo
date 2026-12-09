import AppKit
import HaloUI
import Testing

@testable import Halo

@MainActor @Suite(.serialized) struct CalendarSearchTests {
    @Test func commandFFocusesTheToolbarFromCalendarAndDictationsListButNotADetail() async throws {
        let store = try await LibraryTestStore()
        defer { store.remove() }
        let id = try await store.store.insertDictation(
            rawText: "Book the venue", cleanedText: nil, bundleID: nil, createdAt: .now)
        let dictationFixture = DictationsModelTests()
        let dictations = await dictationFixture.makeModel(store.store, speech: ScriptedSpeech([]).transcriber)
        let library = LibraryWindowModel(store: store.store, defaults: LibraryTestStore.defaults())
        await library.storeOpened()
        let calendar = CalendarSectionHarness()
        let controller = MainWindowController(model: library, dictations: dictations, calendar: calendar.section)
        let window = controller.window
        window.setFrameAutosaveName("")
        defer { window.close() }
        NSApp.activate()
        controller.show()
        let content = try #require(window.contentView)
        content.layoutSubtreeIfNeeded()
        library.state.select(.section(.calendar))
        try #require(
            await eventually {
                content.layoutSubtreeIfNeeded()
                return allViews(in: content).contains { $0 is DayStripScrollView }
            })
        let strip = try #require(allViews(in: content).compactMap { $0 as? DayStripScrollView }.first)
        controller.show()
        try #require(await eventually { window.isKeyWindow }, "\(responderReport(window))")
        // The time grid lives in a separate AppKit scroll view and hosting hierarchy.
        try #require(window.makeFirstResponder(strip), "\(responderReport(window))")
        let initialRequest = library.state.focusSearchRequest
        sendFind(to: window)
        #expect(library.state.focusSearchRequest == initialRequest + 1, "Calendar did not handle Command-F")
        let calendarFocused = await eventually { toolbarSearchFieldIsEditing(window) }
        #expect(calendarFocused, "Calendar: \(responderReport(window))")
        #expect(library.state.lens.query.isEmpty)

        if calendarFocused { window.sendEvent(Key.escape.event(in: window)) }
        library.state.select(.section(.dictations))
        try #require(
            await eventually {
                content.layoutSubtreeIfNeeded()
                return collectionTable(in: window) != nil
            })
        let table = try #require(collectionTable(in: window))
        try #require(window.makeFirstResponder(table))
        let listRequest = library.state.focusSearchRequest
        sendFind(to: window)
        try #require(await eventually { toolbarSearchFieldIsEditing(window) }, "Dictations: \(responderReport(window))")
        #expect(library.state.focusSearchRequest == listRequest + 1)

        window.sendEvent(Key.escape.event(in: window))
        library.state.open(.item(.dictation, id))
        try #require(await eventually { dictations.state.detail?.id == id && collectionTable(in: window) == nil })
        try #require(library.state.path.last == .item(.dictation, id))
        let detail = try #require(allViews(in: content).compactMap { $0 as? DictationDetailScrollView }.first)
        try #require(window.makeFirstResponder(detail.textView))
        try #require(!toolbarSearchFieldIsEditing(window))
        let detailRequest = library.state.focusSearchRequest
        sendFind(to: window)
        #expect(library.state.focusSearchRequest == detailRequest)
        #expect(!toolbarSearchFieldIsEditing(window))
        #expect(library.state.lens.query.isEmpty)
    }

    @Test func editMenuDoesNotClaimFind() throws {
        let menu = withAppMenusKept { MainMenu.make() }
        let edit = try #require(menu.items.compactMap(\.submenu).first { $0.title == "Edit" })
        #expect(
            !edit.items.contains {
                $0.title.hasPrefix("Find") || ($0.keyEquivalent == "f" && $0.keyEquivalentModifierMask == .command)
            })
    }

    private func sendFind(to window: NSWindow) {
        // Exercise the view's shortcut, not AppKit's application-wide matching of synthetic menu equivalents.
        let event = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: .command, timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, characters: "f", charactersIgnoringModifiers: "f",
            isARepeat: false, keyCode: 3)!
        window.sendEvent(event)
    }
}
