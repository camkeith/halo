import AppKit
import HaloCore
import SwiftUI
import Testing

@testable import Halo

@MainActor @Suite(.serialized) struct CalendarEventMetadataTests {
    @Test func metadataRowsFollowDetailOrderAndOmitMissingValues() {
        let date = FakeCalendar.date(9, 10)
        let work = CalendarEventMapper.calendarInfo(FakeCalendar.calendar("work", title: "Work", writable: false))
        let color = work.color
        let key = CalendarModelHarness.key("review")
        var event = CalendarOccurrence(
            key: key, occurrenceDate: date, calendarID: work.id, color: color, title: "Review", start: date, end: date,
            recurrence: .rule(RecurrenceRuleValue(.yearly)), readOnlyReason: .calendar)
        #expect(
            CalendarEventMetadataRow.rows(for: event, calendarInfo: work, calendar: .current) == [
                .repeatRule("Every year"), .calendar("Work · iCloud", color),
            ])
        event.recurrence = nil
        #expect(CalendarEventMetadataRow.rows(for: event, calendarInfo: nil, calendar: .current).isEmpty)
        var birthdays = work
        birthdays.kind = .birthdays
        #expect(
            CalendarEventMetadataRow.rows(for: event, calendarInfo: birthdays, calendar: .current) == [
                .calendar("Birthdays", color)
            ])
    }

    @Test(
        .disabled(if: ProcessInfo.processInfo.environment["HALO_SKIP_CAPTURE_TESTS"] == "1"),
        arguments: [false, true], [false, true]
    )
    func sharedDetailsShowRepeatBeforeCalendar(week: Bool, repeats: Bool) async throws {
        var calendar = Calendar.current
        calendar.locale = Locale(identifier: "en_US")
        let start = FakeCalendar.date(9, 10)
        var fields = FakeCalendar.fields("review", title: "Metadata review", start: start, repeats: repeats)
        if repeats { fields.recurrence = .rule(RecurrenceRuleValue(.weekly, days: [.init(4)], end: .count(10))) }
        let harness = CalendarModelHarness(events: [FakeCalendar.event(fields)])
        let work = FakeCalendar.calendar("work", title: "Work", writable: false)
        harness.database.state.withLock { $0.calendars = [work] }
        if !week {
            let interval = try #require(calendar.dateInterval(of: .day, for: start))
            harness.model.show(CalendarPeriod(view: .day, interval: interval))
            harness.model.setDayLedgerDisplay(calendar: calendar, showDeclined: false)
        }
        try #require(await harness.drawn(["review"]))
        let model = harness.model
        let event = try #require(model.occurrences.values.first)
        try #require(event.isReadOnly)
        harness.setAccessibility(reduceMotion: true)
        model.selection = .event(event.key)

        let window = NSWindow(
            contentRect: NSRect(x: 240, y: 240, width: 360, height: 360), styleMask: [.titled], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        let coordinator = CalendarPopoverCoordinator(router: CalendarFixtureRouter())
        defer {
            coordinator.dismissEventImmediately()
            window.close()
        }
        let detailWindow: NSWindow
        if week {
            let anchor = NSView(frame: NSRect(x: 50, y: 90, width: 100, height: 40))
            try #require(window.contentView).addSubview(anchor)
            window.orderFront(nil)
            coordinator.openWeekEvent(event, in: model, calendar: calendar, at: anchor)
            let child = window.childWindows?.first(where: \.isVisible)
            detailWindow = try #require(child)
        } else {
            window.contentView = NSHostingView(
                rootView: CalendarDayLedgerView(model: model, settings: CalendarSettings(), calendar: calendar))
            window.orderFront(nil)
            detailWindow = window
        }
        let content = try #require(detailWindow.contentView)
        func rows() -> [(label: String, frame: CGRect)] { accessibilityRows(in: content) }
        try #require(
            await eventually { rows().contains { $0.label == "Metadata review" } }, "The detail must be mounted.")
        let mounted = rows()
        let calendarRow = mounted.first { $0.label == "Work · iCloud" || $0.label == "Calendar, Work · iCloud" }
        #expect(calendarRow != nil, "The calendar and its account must appear on both surfaces.")
        let repeatRow = mounted.first { $0.label.contains("Every week on Wednesday, 10 times") }
        #expect((repeatRow != nil) == repeats)
        if let repeatRow, let calendarRow { #expect(repeatRow.frame.midY > calendarRow.frame.midY) }
    }

    private func accessibilityRows(in object: Any, depth: Int = 0) -> [(label: String, frame: CGRect)] {
        guard depth < 32, let element = object as? any NSAccessibilityProtocol else { return [] }
        let label = element.accessibilityLabel() ?? (element.accessibilityValue() as? String) ?? ""
        let row = (label: label, frame: element.accessibilityFrame())
        let descendants = (element.accessibilityChildren() ?? []).flatMap {
            accessibilityRows(in: $0, depth: depth + 1)
        }
        return [row] + descendants
    }
}
