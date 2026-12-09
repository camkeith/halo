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
