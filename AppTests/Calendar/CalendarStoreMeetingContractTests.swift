import Foundation
import HaloCore
import Testing

@testable import Halo

/// The shape add-meeting-capture's `CalendarLink` needs once it becomes a `CalendarService` client in
/// add-calendar-links (add-calendar-views D9, review E7): the event in progress at a meeting's start, read off the main
/// thread.
@MainActor @Suite struct CalendarStoreMeetingContractTests {
    @Test func theEventInProgressAtAMeetingsStart() async throws {
        let database = FakeCalendarDatabase()
        let threePM = FakeCalendar.date(7, 15)
        database.add(
            FakeCalendar.weekly(
                "design", title: "Design review", starts: [FakeCalendar.date(30, 15, month: 11), threePM], minutes: 60
            )
            .map { event in
                var event = event
                event.fields.location = "zoom.us/j/123"
                return event
            })
        database.add(FakeCalendar.event(FakeCalendar.fields("lunch", title: "Lunch", start: FakeCalendar.date(7, 12))))
        let backend = FakeCalendarBackend(database: database)
        let service = CalendarService(
            store: CalendarStore(backend: backend), center: NotificationCenter(), workspaceCenter: NotificationCenter())

        let meetingStart = FakeCalendar.date(7, 15, 1)
        let around = DateInterval(start: meetingStart.addingTimeInterval(-300), duration: 600)
        let found = await service.occurrences(overlapping: around)
        let event = try #require(found.first { $0.start <= meetingStart && $0.end > meetingStart })
        #expect(found.count == 1)
        #expect(event.title == "Design review")
        #expect(event.externalID == "ext-design")
        #expect(event.key == OccurrenceKey(itemID: "design", instance: .occurrence(threePM)))
        #expect(event.occurrenceDate == threePM)
        #expect(event.start == threePM)
        #expect(event.end == FakeCalendar.date(7, 16))
        #expect(!event.isAllDay)
        #expect(event.callLinkHost == "zoom.us")
        #expect(event.callLinkURL == URL(string: "https://zoom.us/j/123"))
        #expect(backend.counters.withLock { $0.mainThreadReads } == 0)
    }

    @Test func aNonRepeatingEventsOccurrenceDateIsItsStart() async throws {
        let database = FakeCalendarDatabase()
        let start = FakeCalendar.date(7, 15)
        database.add(
            FakeCalendar.event(
                FakeCalendar.fields(
                    "one", title: "Interview", start: start, url: URL(string: "https://meet.google.com/x"))))
        let service = CalendarService(
            store: CalendarStore(backend: FakeCalendarBackend(database: database)), center: NotificationCenter(),
            workspaceCenter: NotificationCenter())
        let found = await service.occurrences(overlapping: DateInterval(start: start, duration: 60))
        let event = try #require(found.first)
        #expect(event.key == OccurrenceKey(itemID: "one", instance: .single))
        #expect(event.occurrenceDate == start)
        #expect(event.callLinkHost == "meet.google.com")
    }
}
