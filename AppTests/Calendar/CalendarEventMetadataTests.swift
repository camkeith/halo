import AppKit
import HaloCore
import SwiftUI
import Testing

@testable import Halo

@MainActor @Suite(.serialized) struct CalendarEventMetadataTests {
    @Test func graphIdentitiesQualifyProviderItemsBySourceAndCalendar() throws {
        var calendar = CalendarEventMapper.calendarInfo(FakeCalendar.work)
        var fields = FakeCalendar.fields("review", start: Date(timeIntervalSince1970: 1_800_000_000))
        let single = try #require(CalendarEventMapper.graphIdentity(fields, calendar: calendar))
        fields.start.addTimeInterval(300)
        fields.title = "Renamed"
        #expect(CalendarEventMapper.graphIdentity(fields, calendar: calendar) == single)
        fields.itemID = "other"
        #expect(single.uniqueMatch(in: [fields], calendar: calendar) == nil)
        fields.itemID = "review"
        calendar.sourceID = "other"
        let otherAccount = try #require(CalendarEventMapper.graphIdentity(fields, calendar: calendar))
        #expect(otherAccount.event != single.event)
        calendar.sourceID = FakeCalendar.work.sourceID
        fields.calendarID = "home"
        #expect(CalendarEventMapper.graphIdentity(fields, calendar: calendar) == nil)
        calendar.id = fields.calendarID
        let otherCalendar = try #require(CalendarEventMapper.graphIdentity(fields, calendar: calendar))
        #expect(otherCalendar.event != single.event)
    }

    @Test func graphSeriesKeepsOriginalInstantAndRefusesAmbiguousRecords() throws {
        let calendar = CalendarEventMapper.calendarInfo(FakeCalendar.work)
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        var first = FakeCalendar.fields("series", start: start, timeZone: nil, repeats: true)
        first.externalID = "shared-external"
        var moved = FakeCalendar.fields(
            "series", start: start.addingTimeInterval(3600), timeZone: nil, occurrenceDate: start, detached: true)
        moved.externalID = first.externalID
        var next = first
        next.occurrenceDate = start.addingTimeInterval(1)
        let key = try #require(CalendarEventMapper.graphIdentity(first, calendar: calendar))
        let other = try #require(CalendarEventMapper.graphIdentity(next, calendar: calendar))
        #expect(key.event == other.event)
        #expect(key != other)
        #expect(CalendarEventMapper.graphIdentity(moved, calendar: calendar) == key)
        #expect(key.uniqueMatch(in: [next, moved], calendar: calendar) == moved)
        #expect(key.uniqueMatch(in: [first, moved], calendar: calendar) == nil)
        var reidentified = moved
        reidentified.itemID = "detached"
        let detached = try #require(CalendarEventMapper.graphIdentity(reidentified, calendar: calendar))
        #expect(detached.event != key.event)
        #expect(key.uniqueMatch(in: [reidentified], calendar: calendar) == nil)
    }

    @Test(arguments: [false, true])
    func graphIdentitiesRequireQualifiedItemsAndOriginalDates(detached: Bool) {
        var calendar = CalendarEventMapper.calendarInfo(FakeCalendar.work)
        var fields = FakeCalendar.fields(
            "series", start: Date(timeIntervalSince1970: 1_800_000_000), repeats: !detached, detached: detached)
        fields.occurrenceDate = nil
        #expect(CalendarEventMapper.graphIdentity(fields, calendar: calendar) == nil)
        fields.occurrenceDate = fields.start
        fields.itemID = ""
        #expect(CalendarEventMapper.graphIdentity(fields, calendar: calendar) == nil)
        fields.itemID = "series"
        calendar.sourceID = " "
        #expect(CalendarEventMapper.graphIdentity(fields, calendar: calendar) == nil)
        calendar.sourceID = FakeCalendar.work.sourceID
        calendar.id = ""
        fields.calendarID = ""
        #expect(CalendarEventMapper.graphIdentity(fields, calendar: calendar) == nil)
    }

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
            try await PickerRig.activate(window)
            coordinator.openWeekEvent(event, in: model, calendar: calendar, at: anchor)
            let child = window.childWindows?.first(where: \.isVisible)
            detailWindow = try #require(child)
        } else {
            window.contentView = NSHostingView(
                rootView: CalendarDayLedgerView(model: model, settings: CalendarSettings(), calendar: calendar))
            try await PickerRig.activate(window)
            detailWindow = window
        }
        func rows() -> [(label: String, frame: CGRect)] {
            AXItem.tree(detailWindow, includeNativeSubviews: true).map {
                (label: $0.label.isEmpty ? $0.value : $0.label, frame: $0.frame)
            }
        }
        try await requirePickerCondition("the mounted event heading, AX labels: \(rows().map(\.label))") {
            rows().contains { $0.label == "Metadata review" }
        }
        let mounted = rows()
        let calendarRow = mounted.first { $0.label == "Work · iCloud" || $0.label == "Calendar, Work · iCloud" }
        #expect(calendarRow != nil, "The calendar and its account must appear on both surfaces.")
        let repeatRow = mounted.first { $0.label.contains("Every week on Wednesday, 10 times") }
        #expect((repeatRow != nil) == repeats)
        if let repeatRow, let calendarRow { #expect(repeatRow.frame.midY > calendarRow.frame.midY) }
    }

}
