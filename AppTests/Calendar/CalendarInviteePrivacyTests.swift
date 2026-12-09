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
