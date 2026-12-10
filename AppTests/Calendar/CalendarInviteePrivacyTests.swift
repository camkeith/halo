import HaloCore
import Testing

@testable import Halo

@MainActor @Suite struct CalendarInviteePrivacyTests {
    @Test func selectingAnEventDoesNotReadNamesButShowingItsPopoverDoes() async throws {
        let fixture = FakeCalendar.event(
            FakeCalendar.fields("event", start: FakeCalendar.date(8, 9), hasAttendees: true),
            participants: .init(
                organizer: nil, attendees: [FakeCalendar.person("Synthetic invitee", email: "guest@example.com")]))
        let harness = CalendarModelHarness(events: [fixture])
        try #require(await harness.drawn(["event"]))
        let model = harness.model
        let target = CalendarObjectKey.event(CalendarModelHarness.key("event"))
        model.selection = target
        #expect(harness.backend.counters.withLock { $0.attendeeReads } == 0)

        model.openPopover = target
        #expect(await eventually { model.presentedEventDetail?.invitees.map(\.displayName) == ["Synthetic invitee"] })
        #expect(harness.backend.counters.withLock { $0.attendeeReads } == 1)

        model.openPopover = nil
        #expect(model.presentedEventDetail == nil)
        #expect(model.selection == target)
    }

    @Test func movingAnOpenEventToAHiddenCalendarDropsSelectionWithoutReadingItsPrivateFields() async throws {
        let fields = FakeCalendar.fields(
            "event", start: FakeCalendar.date(9, 9), hasNotes: true, hasAttendees: true, hasAlarms: true)
        let harness = CalendarModelHarness(events: [FakeCalendar.event(fields, notes: "Original notes")])
        harness.database.state.withLock { $0.calendars.append(FakeCalendar.calendar("private", title: "Private")) }
        harness.refetch()
        try #require(await eventually { harness.service.calendars.contains { $0.id == "private" } })
        let privateCalendar = try #require(harness.service.calendars.first { $0.id == "private" })
        harness.model.setHiddenCalendars([HiddenCalendar(privateCalendar)])
        await harness.refetchAndSettle()
        let key = CalendarModelHarness.key("event")
        let event = try #require(harness.model.occurrences[key])
        harness.model.selection = .event(key)
        harness.model.openPopover = .event(key)
        try #require(await eventually { harness.model.presentedEventDetail?.notes == "Original notes" })
        func reads() -> [Int] {
            harness.backend.counters.withLock {
                [$0.participantSummaryReads, $0.attendeeReads, $0.noteReads, $0.alarmReads]
            }
        }
        let before = reads()
        harness.database.update(itemID: "event") {
            $0.fields.calendarID = "private"
            $0.fields.start = FakeCalendar.date(31, 9)
            $0.fields.end = FakeCalendar.date(31, 10)
            $0.notes = "Hidden notes"
        }
        #expect(await harness.service.detail(for: event, presentation: nil) == nil)
        harness.refetch()
        try #require(await eventually { harness.model.openPopover == nil })
        #expect(harness.model.selection == nil)
        #expect(harness.model.presentedEventDetail == nil)
        #expect(reads() == before)
    }

    @Test func dayLedgerReadsOnlyTheVisibleSelectionAndDropsNamesWhenHidden() async throws {
        let first = FakeCalendar.event(
            FakeCalendar.fields("first", start: FakeCalendar.date(9, 9), hasAttendees: true),
            participants: .init(
                organizer: nil, attendees: [FakeCalendar.person("First guest", email: "a@example.com")]))
        let second = FakeCalendar.event(
            FakeCalendar.fields("second", start: FakeCalendar.date(9, 11), hasAttendees: true),
            participants: .init(
                organizer: nil, attendees: [FakeCalendar.person("Second guest", email: "b@example.com")]))
        let harness = CalendarSectionHarness(events: [first, second])
        let section = harness.section
        let model = section.model
        section.setVisible(true)
        section.setWindowVisible(true)
        try #require(await harness.model.drawn(["first", "second"]))
        model.selection = .event(CalendarModelHarness.key("first"))
        #expect(model.presentedEventDetail == nil)
        #expect(harness.model.backend.counters.withLock { $0.attendeeReads } == 0)

        section.openDay(FakeCalendar.date(9))
        try #require(await eventually { model.presentedEventDetail?.invitees.map(\.displayName) == ["First guest"] })
        #expect(model.openPopover == nil)

        model.selection = .event(CalendarModelHarness.key("second"))
        #expect(model.presentedEventDetail == nil)
        try #require(await eventually { model.presentedEventDetail?.invitees.map(\.displayName) == ["Second guest"] })
        #expect(harness.model.backend.counters.withLock { $0.attendeeReads } == 2)

        section.setWindowVisible(false)
        #expect(model.presentedEventDetail == nil)
        #expect(harness.model.backend.counters.withLock { $0.attendeeReads } == 2)
        section.setWindowVisible(true)
        try #require(await eventually { model.presentedEventDetail?.invitees.map(\.displayName) == ["Second guest"] })
        // The newly visible ledger may also refresh after the appear fetch is accepted.
        #expect(harness.model.backend.counters.withLock { $0.attendeeReads } >= 3)
        section.openDay(FakeCalendar.date(10))
        #expect(model.presentedEventDetail == nil)
    }

    @Test func closingBeforeTheReadStartsDoesNotReadNames() async throws {
        let fixture = FakeCalendar.event(
            FakeCalendar.fields("event", start: FakeCalendar.date(8, 9), hasAttendees: true),
            participants: .init(
                organizer: nil, attendees: [FakeCalendar.person("Synthetic invitee", email: "guest@example.com")]))
        let harness = CalendarModelHarness(events: [fixture])
        try #require(await harness.drawn(["event"]))
        let model = harness.model
        let target = CalendarObjectKey.event(CalendarModelHarness.key("event"))

        model.openPopover = target
        model.openPopover = nil
        model.openPopover = target
        #expect(await eventually { model.presentedEventDetail != nil })
        #expect(harness.backend.counters.withLock { $0.attendeeReads } == 1)
        model.openPopover = nil
    }
}
