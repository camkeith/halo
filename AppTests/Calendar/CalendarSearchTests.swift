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

    @Test func calendarQueryReadsBeyondTheGridWithoutReadingPrivateDetails() async throws {
        let date = FakeCalendar.date(16, 10, month: 8)
        let dictation = CalendarHaloItem(
            id: "dictation", kind: .dictation, start: date.addingTimeInterval(1800), end: date.addingTimeInterval(1800),
            title: "Dentist reminder")
        let calendar = CalendarSectionHarness(
            events: [
                FakeCalendar.event(
                    FakeCalendar.fields(
                        "dentist", title: "Dentist", start: FakeCalendar.date(16, 10, month: 8),
                        hasNotes: true, hasAttendees: true), notes: "Private notes"),
                CalendarModelHarness.event("dentist-followup", title: "Dentist follow-up", day: 17, hour: 9),
            ], haloSources: [CalendarFixtureSource(kind: .dictation, items: [dictation])])
        let library = LibraryWindowModel(store: nil, defaults: LibraryTestStore.defaults())
        let controller = MainWindowController(model: library, calendar: calendar.section)
        let window = controller.window
        window.setFrameAutosaveName("")
        defer { window.close() }
        NSApp.activate()
        controller.show()
        library.state.select(.section(.calendar))
        let content = try #require(window.contentView)
        func strip() -> DayStripScrollView? {
            content.layoutSubtreeIfNeeded()
            return allViews(in: content).compactMap { $0 as? DayStripScrollView }.first
        }
        try #require(await eventually { window.isKeyWindow && strip() != nil })
        try #require(await calendar.model.drawn(["dentist-followup"]))
        let scroll = try #require(strip())
        scroll.contentView.scroll(to: NSPoint(x: scroll.contentView.bounds.minX, y: 192))
        scroll.reflectScrolledClipView(scroll.contentView)
        let before = calendar.model.model.scrollAnchor
        let period = calendar.model.model.period
        let position = calendar.model.model.stripPosition
        let backend = calendar.model.backend
        let reads = backend.counters.withLock { ($0.noteReads, $0.participantSummaryReads) }

        try #require(window.makeFirstResponder(scroll))
        sendFind(to: window)
        try #require(await eventually { toolbarSearchFieldIsEditing(window) })
        let editor = try #require(window.firstResponder as? NSTextView)
        editor.insertText("dentist", replacementRange: editor.selectedRange())
        try #require(await eventually { library.state.lens.query == "dentist" })
        try #require(
            await eventually { backend.counters.withLock { $0.fetches.contains { $0.interval.contains(date) } } },
            "Calendar search never read the appointment outside the visible period")
        try #require(await eventually { collectionTable(in: window) != nil }, "Calendar did not show a results list")
        try #require(await eventually { calendar.section.searchGroups(query: "dentist")?.count == 2 })
        let groups = try #require(calendar.section.searchGroups(query: "dentist"))
        let dentist = CalendarObjectKey.event(CalendarModelHarness.key("dentist"))
        #expect(groups.map(\.day) == [Calendar.current.startOfDay(for: date), FakeCalendar.date(17)])
        #expect(
            groups.map { $0.rows.map(\.id) } == [
                [dentist, .halo(.dictation, "dictation")],
                [.event(CalendarModelHarness.key("dentist-followup"))],
            ])
        #expect(backend.counters.withLock { ($0.noteReads, $0.participantSummaryReads) } == reads)

        window.sendEvent(Key.escape.event(in: window))
        try #require(await eventually { library.state.lens.query.isEmpty && strip() != nil })
        #expect(calendar.model.model.period == period)
        #expect(calendar.model.model.stripPosition == position)
        #expect(calendar.model.model.scrollAnchor == before)
        #expect(strip()?.contentView.bounds.minY == 192)

        let restored = try #require(strip())
        try #require(window.makeFirstResponder(restored))
        sendFind(to: window)
        try #require(await eventually { toolbarSearchFieldIsEditing(window) })
        let newEditor = try #require(window.firstResponder as? NSTextView)
        newEditor.insertText("dentist", replacementRange: newEditor.selectedRange())
        try #require(await eventually { calendar.section.searchGroups(query: "dentist")?.count == 2 })
        window.sendEvent(Key.returnKey.event(in: window))
        try #require(await eventually { library.state.lens.query.isEmpty && strip() != nil })
        #expect(calendar.model.model.period.view == .day)
        #expect(calendar.model.model.period.interval.start == Calendar.current.startOfDay(for: date))
        #expect(calendar.model.model.selection == dentist)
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
