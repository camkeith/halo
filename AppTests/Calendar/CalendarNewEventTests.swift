import AppKit
import HaloCore
import HaloUI
import SwiftUI
import Testing

@testable import Halo

/// Where a new event starts, the ways in that need a pointer (add-calendar-editing 1.12) and the Delete key (1.13).
@MainActor @Suite(.serialized) struct CalendarNewEventTests {
    private func makeSection(_ events: [FakeCalendarDatabase.Event] = []) -> CalendarSectionHarness {
        let harness = CalendarSectionHarness(events: events) {
            $0.editing = true
            $0.firstWeekday = 2
        }
        harness.section.isEditingAvailable = { true }
        harness.section.setVisible(true)
        harness.section.setWindowVisible(true)
        return harness
    }

    private func opened(_ section: CalendarSection) async throws -> CalendarEventDraft {
        try #require(await eventually { section.editor != nil })
        return try #require(section.editor).draft
    }

    private func ready(_ harness: CalendarSectionHarness) async throws {
        try #require(await eventually { harness.section.canAddEvents })
    }

    @Test func withTodayOnScreenItStartsAtTheNextHalfHour() async throws {
        let harness = makeSection()
        try await ready(harness)
        harness.clock.tick(to: FakeCalendar.date(9, 11, 10))
        try #require(await eventually { harness.section.now == FakeCalendar.date(9, 11, 10) })
        harness.section.perform(.newEvent)
        let draft = try await opened(harness.section)
        #expect(draft.start == FakeCalendar.date(9, 11, 30))
        #expect(draft.end == FakeCalendar.date(9, 12, 30))
        #expect(draft.calendarID == "work")
    }

    @Test func theSlotCursorIsUsedOnlyWhileItsDayIsOnScreen() async throws {
        let harness = makeSection()
        try await ready(harness)
        harness.section.goToDate(FakeCalendar.date(9))
        harness.section.model.slotCursor = FakeCalendar.date(10, 14)
        harness.section.newEvent()
        #expect(try await opened(harness.section).start == FakeCalendar.date(10, 14))
        harness.section.closeEditor()

        // Another week: the cursor is still set but nobody sees it, so the event goes to the week on screen.
        harness.section.goToDate(FakeCalendar.date(16))
        harness.section.model.slotCursor = FakeCalendar.date(10, 14)
        harness.section.newEvent()
        #expect(try await opened(harness.section).start == FakeCalendar.date(14, 9))
    }

    @Test func aMonthDayStartsAtNineAndTodayAtTheNextHalfHour() async throws {
        let harness = makeSection()
        try await ready(harness)
        harness.section.perform(.calendarView(3))
        harness.section.newEvent(onDay: FakeCalendar.date(17))
        #expect(try await opened(harness.section).start == FakeCalendar.date(17, 9))
        harness.section.closeEditor()
        harness.section.newEvent(onDay: FakeCalendar.date(9))
        #expect(try await opened(harness.section).start == FakeCalendar.date(9, 11))
    }

    @Test func aDayHeaderAddsAnAllDayEvent() async throws {
        let harness = makeSection()
        try await ready(harness)
        harness.section.popovers.newAllDayEvent(FakeCalendar.date(10))
        let draft = try await opened(harness.section)
        #expect(draft.isAllDay)
        #expect(draft.start == FakeCalendar.date(10))
        #expect(draft.end == FakeCalendar.date(11))
        #expect(draft.timeZone == nil)
    }

    @Test func fromYearItGoesToDay() async throws {
        let harness = makeSection()
        try await ready(harness)
        harness.section.perform(.calendarView(4))
        harness.section.newEvent()
        _ = try await opened(harness.section)
        #expect(harness.section.model.period.view == .day)
    }

    /// New Event can come before the first read of the events, which also brings the calendars.
    @Test func beforeTheEventsAreReadItStillFindsTheCalendars() async throws {
        let harness = makeSection()
        harness.model.backend.counters.withLock { $0.failFetches = true }
        var toasts: [String] = []
        harness.section.postCalendarToast = { toasts.append($0.title) }
        try await ready(harness)
        harness.section.newEvent()
        #expect(try await opened(harness.section).calendarID == "work")
        #expect(harness.section.editor?.calendars.map(\.id) == ["work"])
        #expect(toasts.isEmpty)
    }

    @Test func withNoCalendarToWriteToItSaysSoAndOpensNothing() async throws {
        let harness = makeSection()
        var toasts: [String] = []
        harness.section.postCalendarToast = { toasts.append($0.title) }
        harness.model.database.state.withLock { state in
            for index in state.calendars.indices { state.calendars[index].allowsContentModifications = false }
        }
        try await ready(harness)
        harness.section.newEvent()
        try #require(await eventually { !toasts.isEmpty })
        #expect(toasts == ["None of your calendars can be changed in Halo."])
        #expect(harness.section.editor == nil)
    }

    // MARK: Delete key

    @Test func theDeleteKeyDeletesTheSelectedEventOnlyWhereItCanBeChanged() async throws {
        let rig = try CalendarGridRig(events: [CalendarModelHarness.event("review", day: 9, hour: 12)])
        defer { rig.close() }
        _ = try await rig.ready(["review"])
        let key = CalendarGridRig.key("review")
        try rig.send(51, "\u{7F}")
        rig.model.selection = .event(key)
        try rig.send(51, "\u{7F}")
        await Task.yield()
        #expect(rig.fixture.router.performed.isEmpty, "This build cannot change calendars.")
        rig.fixture.router.offersChanges = true
        for code: UInt16 in [51, 117] { try rig.send(code, code == 51 ? "\u{7F}" : "\u{F728}") }
        try #require(await eventually { rig.fixture.router.performed.count == 2 })
        #expect(rig.fixture.router.performed == [.deleteEvent(key), .deleteEvent(key)])
    }

    // MARK: Pointer

    private func doubleClick(_ point: NSPoint, in window: NSWindow) throws {
        for count in 1...2 {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = try #require(
                    NSEvent.mouseEvent(
                        with: type, location: point, modifierFlags: [],
                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                        context: nil, eventNumber: count, clickCount: count, pressure: type == .leftMouseDown ? 1 : 0))
                window.sendEvent(event)
            }
        }
    }

    @Test func doubleClickingADayHeaderAddsAnAllDayEvent() async throws {
        let rig = try CalendarGridRig(events: [CalendarModelHarness.event("review", day: 9, hour: 12)]) {
            $0.editing = true
        }
        defer { rig.close() }
        rig.section.isEditingAvailable = { true }
        rig.window.makeKeyAndOrderFront(nil)
        let strip = try await rig.ready(["review"])
        // The header is the 36 points above the strip and its rule; Thursday is the fourth column.
        let frame = strip.convert(strip.bounds, to: nil)
        let x = frame.minX + TimeGutterView.width + 3.5 * strip.configuration.columnWidth
        try doubleClick(NSPoint(x: x, y: frame.maxY + 1 + CalendarDayHeaderView.dayRowHeight / 2), in: rig.window)
        let draft = try await opened(rig.section)
        #expect(draft.isAllDay)
        #expect(draft.start == FakeCalendar.date(10))
        rig.section.closeEditor()
    }

    @Test func doubleClickingAnEmptyMonthDayAddsAnEventThere() async throws {
        let harness = makeSection()
        try await ready(harness)
        harness.section.perform(.calendarView(3))
        let size = NSSize(width: 840, height: 624)
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size), styleMask: .titled, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = NSHostingView(rootView: CalendarMonthView(section: harness.section))
        window.makeKeyAndOrderFront(nil)
        window.contentView?.layoutSubtreeIfNeeded()
        // Six rows of 100 under a 24 point weekday row; Thursday, December 17 is row 3, column 4 from Monday.
        try doubleClick(NSPoint(x: 3.5 * 120, y: size.height - 24 - 2.7 * 100), in: window)
        #expect(try await opened(harness.section).start == FakeCalendar.date(17, 9))
        harness.section.closeEditor()
    }
}
