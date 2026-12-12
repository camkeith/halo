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
        #expect(event.seriesStart == FakeCalendar.date(30, 15, month: 11))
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
        #expect(event.seriesStart == nil)
        #expect(event.callLinkHost == "meet.google.com")
    }

    @Test func fullFetchLooksUpSeriesStartOncePerSeries() async throws {
        let first = FakeCalendar.date(30, 15, month: 11)
        let second = FakeCalendar.date(7, 15)
        let third = FakeCalendar.date(14, 15)
        let database = FakeCalendarDatabase()
        database.add(FakeCalendar.weekly("series", title: "Weekly", starts: [first, second, third], minutes: 60))
        let backend = FakeCalendarBackend(database: database)
        let store = CalendarStore(backend: backend)
        let interval = DateInterval(start: second, end: third.addingTimeInterval(3600))

        let full = try await store.fetch(interval, hidden: [], depth: .full)
        #expect(full.occurrences.map(\.start) == [second, third])
        #expect(full.occurrences.map(\.seriesStart) == [first, first])
        #expect(backend.counters.withLock { $0.identifierReads } == 1)

        let light = try await store.fetch(interval, hidden: [], depth: .light)
        #expect(light.occurrences.allSatisfy { $0.seriesStart == nil })
        #expect(backend.counters.withLock { $0.identifierReads } == 1)
    }

    @Test func anUnverifiedSeriesStartRemainsUnknown() async {
        let other = FakeCalendar.calendar("other", title: "Other")
        let database = FakeCalendarDatabase(calendars: [FakeCalendar.work, other])
        let earlier = FakeCalendar.date(30, 15, month: 11)
        let later = FakeCalendar.date(7, 15)
        database.add(
            FakeCalendar.event(FakeCalendar.fields("same-id", calendar: "other", start: earlier, repeats: true)),
            FakeCalendar.event(FakeCalendar.fields("same-id", start: later, repeats: true)),
            FakeCalendar.event(FakeCalendar.fields("detached", start: later, detached: true)))
        let store = CalendarStore(backend: FakeCalendarBackend(database: database))
        let found = await store.occurrences(overlapping: DateInterval(start: later, duration: 60))

        #expect(found.count == 2)
        #expect(found.allSatisfy { $0.seriesStart == nil })
    }
}
