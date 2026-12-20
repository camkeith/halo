import AppKit
import SwiftUI
import Testing

@testable import Halo
@testable import HaloUI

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
        controller.showUnoccluded()
        let content = try #require(window.contentView)
        content.layoutSubtreeIfNeeded()
        library.state.select(.section(.calendar))
        try #require(
            await eventually {
                content.layoutSubtreeIfNeeded()
                return allViews(in: content).contains { $0 is DayStripScrollView }
            })
        let strip = try #require(allViews(in: content).compactMap { $0 as? DayStripScrollView }.first)
        controller.showUnoccluded()
        try #require(await eventually { window.isKeyWindow }, "\(responderReport(window))")
        // The time grid lives in a separate AppKit scroll view and hosting hierarchy.
        try #require(window.makeFirstResponder(strip), "\(responderReport(window))")
        let initialRequest = library.state.focusSearchRequest
        #expect(!calendar.section.handleViewKey("f"))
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
        #expect(!calendar.section.handleViewKey("f", command: true))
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
        controller.showUnoccluded()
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
        // The toolbar subtitle counts Calendar's own results, not the library's matches.
        #expect(calendar.section.searchSubtitle(query: "dentist") == "3 results")
        #expect(calendar.section.searchSubtitle(query: " dentist follow ") == "1 result")
        #expect(calendar.section.searchSubtitle(query: "  ") == nil)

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

    enum SearchActivation: Sendable {
        case leadingPadding, lightTrailingPadding, darkTrailingPadding, keyboard

        var appearance: NSAppearance.Name {
            self == .darkTrailingPadding ? .darkAqua : .aqua
        }
    }

    @Test(
        .disabled(if: ProcessInfo.processInfo.environment["HALO_SKIP_CAPTURE_TESTS"] == "1"),
        arguments: [
            SearchActivation.leadingPadding, .lightTrailingPadding, .darkTrailingPadding, .keyboard,
        ]
    )
    func mountedSearchOpensTheExactResult(activation: SearchActivation) async throws {
        let first = CalendarObjectKey.event(CalendarModelHarness.key("first"))
        let second = CalendarObjectKey.event(CalendarModelHarness.key("second"))
        let calendar = CalendarSectionHarness(events: [
            CalendarModelHarness.event("first", title: "Dentist exam", day: 9, hour: 10),
            CalendarModelHarness.event("second", title: "Dentist follow-up", day: 10, hour: 14),
        ])
        let section = calendar.section
        let model = section.model
        let library = LibraryWindowModel(store: nil, defaults: LibraryTestStore.defaults())
        let controller = MainWindowController(model: library, calendar: section)
        let window = controller.window
        window.appearance = NSAppearance(named: activation.appearance)
        window.setFrameAutosaveName("")
        defer { window.close() }
        library.state.select(.section(.calendar))
        NSApp.activate()
        controller.showUnoccluded()
        let content = try #require(window.contentView)
        try #require(
            await eventually {
                content.layoutSubtreeIfNeeded()
                return window.isKeyWindow && allViews(in: content).contains { $0 is DayStripScrollView }
            })
        // Let the initial Calendar load finish before selecting a search row.
        try #require(await calendar.model.drawn(["first", "second"]))
        library.state.lens.query = "dentist"
        try #require(
            await eventually {
                window.contentView?.layoutSubtreeIfNeeded()
                return window.isKeyWindow && section.searchRows(query: "dentist")?.map(\.id) == [first, second]
                    && (collectionTable(in: window)?.numberOfRows ?? 0) >= 2
            })
        let table = try #require(collectionTable(in: window))
        try #require(window.makeFirstResponder(table))
        window.sendEvent(Key.down.event(in: window))
        try #require(await eventually { section.selectedSearchResult == first })
        window.sendEvent(Key.down.event(in: window))
        try #require(await eventually { section.selectedSearchResult == second })

        // Use the keyboard selection's stable ID to identify the corresponding native row.
        let row = table.selectedRow
        try #require(row >= 0 && table.isRowSelected(row))
        if activation != .keyboard {
            window.sendEvent(Key.up.event(in: window))
            try #require(await eventually { section.selectedSearchResult == first && !table.isRowSelected(row) })
        }

        switch activation {
        case .leadingPadding, .lightTrailingPadding, .darkTrailingPadding:
            let rect = table.frameOfCell(atColumn: 0, row: row).intersection(table.visibleRect)
            try #require(!rect.isEmpty)
            let x =
                activation == .leadingPadding ? rect.minX + HaloTokens.Spacing.xs : rect.maxX - HaloTokens.Spacing.xs
            let padding = NSPoint(x: x, y: rect.midY)
            try #require(table.row(at: padding) == row)
            if activation != .leadingPadding {
                try await verifyHover(in: table, window: window, row: row, at: padding)
                #expect(section.selectedSearchResult == first)
            }
            let point = table.convert(padding, to: nil)
            let click = try [NSEvent.EventType.leftMouseDown, .leftMouseUp].map { type in
                try #require(
                    NSEvent.mouseEvent(
                        with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                        windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1,
                        pressure: type == .leftMouseDown ? 1 : 0))
            }
            // The table can track mouse-up inside mouse-down, so queue both before yielding.
            for event in click { NSApp.postEvent(event, atStart: false) }
        case .keyboard:
            window.sendEvent(Key.returnKey.event(in: window))
        }

        try #require(await eventually { library.state.lens.query.isEmpty })
        #expect(model.period.view == .day)
        #expect(model.period.interval.start == FakeCalendar.date(10))
        #expect(model.selection == second)
        #expect(section.scrollRequest.minute == 13 * 60 + 30)
    }

    @Test(arguments: [true, false])
    func aHeldSearchActionCannotOpenAnotherResultAfterAccessOrQueryChanges(revokeAccess: Bool) async throws {
        let stale = CalendarObjectKey.event(CalendarModelHarness.key("appointment"))
        let remaining = CalendarObjectKey.halo(.dictation, "reminder")
        let date = FakeCalendar.date(10, 11)
        let item = CalendarHaloItem(id: "reminder", kind: .dictation, start: date, end: date, title: "Dentist reminder")
        let calendar = CalendarSectionHarness(
            events: [CalendarModelHarness.event("appointment", title: "Dentist appointment", day: 9, hour: 10)],
            haloSources: [CalendarFixtureSource(kind: .dictation, items: [item])])
        let section = calendar.section
        section.setVisible(true)
        section.setWindowVisible(true)
        defer { section.setVisible(false) }
        try #require(await calendar.model.drawn(["appointment"]))
        section.beginSearch()
        await section.loadSearch(try #require(section.searchScope))

        var query = "dentist"
        let view = CalendarSectionView(section: section, query: Binding(get: { query }, set: { query = $0 }))
        let activate = view.activateSearchResult
        try #require(section.searchRows(query: query)?.map(\.id) == [stale, remaining])
        let period = section.model.period
        let position = section.model.stripPosition
        let scroll = section.scrollRequest
        if revokeAccess {
            calendar.model.database.setAuthorization(.denied)
            await section.model.service.checkAccess()
            #expect(!activate(stale))
            await section.loadSearch(try #require(section.searchScope))
        } else {
            query = "reminder"
        }
        try #require(section.searchRows(query: query)?.map(\.id) == [remaining])
        section.selectedSearchResult = remaining

        #expect(!activate(stale))
        #expect(query == (revokeAccess ? "dentist" : "reminder"))
        #expect(section.model.period == period)
        #expect(section.model.stripPosition == position)
        #expect(section.scrollRequest == scroll)
        #expect(section.model.selection == nil)
        #expect(section.selectedSearchResult == remaining)
    }

    @Test func editMenuDoesNotClaimFind() throws {
        let menu = withAppMenusKept { MainMenu.make() }
        let edit = try #require(menu.items.compactMap(\.submenu).first { $0.title == "Edit" })
        #expect(edit.items.contains { $0.title == "Find" && $0.submenu != nil })
        #expect(
            !edit.items.contains {
                $0.keyEquivalent == "f" && $0.keyEquivalentModifierMask == .command
            })
    }

    private func verifyHover(in table: NSTableView, window: NSWindow, row: Int, at point: NSPoint) async throws {
        let selectedIndex = table.selectedRow
        try #require(selectedIndex >= 0 && selectedIndex != row)
        let selected = try #require(table.rowView(atRow: selectedIndex, makeIfNecessary: true))
        let hovered = try #require(table.rowView(atRow: row, makeIfNecessary: true))
        let tracking = try #require(table.trackingAreas.first { $0.owner is LedgerSelectionPainter })
        let owner = try #require(tracking.owner as? LedgerSelectionPainter)
        #expect(tracking.options.contains([.inVisibleRect, .activeInKeyWindow, .mouseMoved]))
        // The Mac's own pointer may rest over the table, and its moves would replace the ones sent here. The area is
        // checked above, so take it out while the painter gets its events directly.
        table.removeTrackingArea(tracking)
        defer { table.addTrackingArea(tracking) }

        func hoverFill(_ view: NSTableRowView) -> CALayer? {
            view.layer?.sublayers?.first { $0.name == LedgerSelectionPainter.layerName && !$0.isHidden }
        }

        func deliver(_ type: NSEvent.EventType, _ selector: Selector) throws {
            try #require(owner.responds(to: selector))
            let event = try #require(
                NSEvent.enterExitEvent(
                    with: type, location: table.convert(point, to: nil), modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 1, trackingNumber: 1, userData: nil))
            _ = owner.perform(selector, with: event)
        }

        let exited = #selector(NSResponder.mouseExited(with:))
        try deliver(.mouseExited, exited)
        try #require(await eventually { hoverFill(hovered) == nil })

        try deliver(.mouseEntered, #selector(NSResponder.mouseEntered(with:)))
        try #require(await eventually { hoverFill(hovered) != nil })
        let fill = try #require(hoverFill(hovered))
        #expect(fill.opacity == 0.6)
        #expect(hovered.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == window.appearance?.name)
        #expect(table.selectionHighlightStyle != .none)
        #expect(selected.isSelected)
        #expect(hoverFill(selected) == nil)
        #expect(table.selectedRowIndexes == IndexSet(integer: selectedIndex))

        try deliver(.mouseExited, exited)
        try #require(await eventually { hoverFill(hovered) == nil })
        #expect(table.selectedRowIndexes == IndexSet(integer: selectedIndex))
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
