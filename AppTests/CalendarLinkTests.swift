import Foundation
import HaloCore
import HaloData
import HaloPlatform
import Synchronization
import Testing

@testable import Halo

/// The calendar link on a fake calendar (add-meeting-capture D13, D22): no test calls EventKit or asks for access.
@Suite @MainActor struct CalendarLinkTests {
    /// Events in memory with EventKit's overlap rule, a query counter and an access request counter.
    @MainActor final class FakeCalendar: CalendarSource {
        var hasFullAccess: Bool
        var hasWriteOnlyAccess = false
        var grantsFullAccess = false
        var events: [CalendarEvent]
        private(set) var queries = 0
        private(set) var requests = 0

        init(access: Bool = true, events: [CalendarEvent] = []) {
            hasFullAccess = access
            self.events = events
        }

        func requestFullAccess() async -> Bool {
            requests += 1
            if grantsFullAccess {
                hasFullAccess = true
                hasWriteOnlyAccess = false
            }
            return hasFullAccess
        }

        func events(from start: Date, to end: Date, permit: MeetingCalendarPermit?) -> [CalendarEvent] {
            queries += 1
            return events.filter { $0.start < end && $0.end > start }
        }
    }

    /// A process list with no listener; the test refreshes the detector itself.
    final class FakeProcesses: AudioProcessWatcher {
        let list = Mutex<[AudioProcess]>([])

        func processes() -> [AudioProcess] { list.withLock { $0 } }
        func startWatching(_ onChange: @escaping @Sendable () -> Void) {}
        func stopWatching() {}
    }

    static let now = Date(timeIntervalSinceReferenceDate: 820_000_000)

    static func event(
        _ title: String, start: TimeInterval, minutes: Double = 30, series: String? = nil, allDay: Bool = false,
        location: String? = nil, url: URL? = nil, notes: String? = nil
    ) -> CalendarEvent {
        let begin = now.addingTimeInterval(start)
        return CalendarEvent(
            title: title, seriesKey: series, occurrenceDate: begin, start: begin,
            end: begin.addingTimeInterval(minutes * 60), isAllDay: allDay, url: url, location: location,
            notes: notes)
    }

    @Test func proofRequiresUniqueSelectedIdentityAndLiveGrant() async throws {
        let temporary = try await TemporaryStore()
        defer { temporary.remove() }
        let scope = CalendarGraphScope(sourceID: "A", calendarID: "work")
        let grant = try await temporary.store.grantCalendarGraphAccess(
            scopes: [scope], endingAt: Self.now, calendar: .current)
        let permit = try #require(try await temporary.store.meetingCalendarPermit())
        let original = Self.now.addingTimeInterval(-3600)
        var event = Self.event("Moved", start: -60)
        event.graphIdentity = CalendarEventMapper.graphIdentity(
            scope: scope, itemID: "item", repeating: true, original: original)
        let fake = FakeCalendar(events: [event])
        let link = CalendarLink(source: fake, now: { Self.now })
        #expect(link.linkAtStart()?.proof == nil)
        let expected = try #require(
            MeetingCalendarProof(permit: permit, scope: scope, itemID: "item", original: original))
        #expect(link.linkAtStart(permit: permit)?.proof == expected)
        var duplicate = event
        duplicate.start = Self.now.addingTimeInterval(-120)
        fake.events.append(duplicate)
        #expect(link.linkAtStart(permit: permit)?.proof == nil)
        fake.events = [event, Self.event("Other", start: -60)]
        #expect(link.linkAtStart(permit: permit)?.proof == nil)
        fake.events = [event]
        try await temporary.store.revokeCalendarGraphAccess(revision: grant.revision)
        #expect(link.linkAtStart(permit: permit)?.proof == nil)
        await temporary.store.close()
    }

    @Test func weeklySync() {
        let week: TimeInterval = 7 * 24 * 3_600
        let first = Self.event(
            "Weekly sync", start: -week - 600, series: "series-1", location: "https://meet.google.com/abc-defg-hij")
        let second = Self.event(
            "Weekly sync", start: -600, series: "series-1", location: "https://meet.google.com/abc-defg-hij")
        let unlinked = Self.event("Focus time", start: -300, series: "series-2")
        let calendar = FakeCalendar(events: [first, second, unlinked])
        let link = CalendarLink(source: calendar, now: { Self.now })
        let linked = link.linkAtStart()
        #expect(linked?.title == "Weekly sync")
        #expect(linked?.seriesKey == first.seriesKey)
        #expect(linked?.occurrenceDate == second.start)
        #expect(linked?.end == second.end)
        #expect(calendar.queries == 1)
        #expect(calendar.requests == 0)
    }

    @Test func allDayAndFarAheadEvents() {
        let allDay = Self.event(
            "Offsite", start: -3_600 * 8, minutes: 24 * 60, allDay: true, url: URL(string: "https://zoom.us/j/1"))
        let later = Self.event("Planning", start: 15 * 60, notes: "Join at https://teams.microsoft.com/l/meetup")
        let link = CalendarLink(source: FakeCalendar(events: [allDay, later]), now: { Self.now })
        #expect(link.linkAtStart() == nil)
        #expect(link.linkedEventInProgress(whenCalendarDetectionEnabled: true) == false)
    }

    @Test func anEventStartingWithinTenMinutesLinks() {
        let soon = Self.event("Standup", start: 9 * 60, url: URL(string: "https://zoom.us/j/123"))
        let link = CalendarLink(source: FakeCalendar(events: [soon]), now: { Self.now })
        #expect(link.linkAtStart()?.title == "Standup")
        #expect(link.linkedEventInProgress(whenCalendarDetectionEnabled: true))
    }

    @Test func anEndedEventDoesNotLink() {
        let ended = Self.event("Retro", start: -3_600, minutes: 30, url: URL(string: "https://webex.com/meet/x"))
        #expect(CalendarLink.choose([ended], at: Self.now) == nil)
    }

    @Test func aLinkedEventWinsOverANearerUnlinkedOne() {
        let unlinked = Self.event("Lunch", start: -60)
        let linked = Self.event("Design review", start: -1_200, location: "Room 2, MEET.GOOGLE.COM/xyz")
        #expect(CalendarLink.choose([unlinked, linked], at: Self.now)?.title == "Design review")
        #expect(CalendarLink.choose([unlinked], at: Self.now)?.title == "Lunch")
    }

    @Test func anEventWithoutALinkIsNotACallForTheDetector() {
        let link = CalendarLink(source: FakeCalendar(events: [Self.event("Lunch", start: -60)]), now: { Self.now })
        #expect(link.linkAtStart()?.title == "Lunch")
        #expect(link.linkedEventInProgress(whenCalendarDetectionEnabled: true) == false)
    }

    @Test func noAccess() {
        let calendar = FakeCalendar(
            access: false, events: [Self.event("Weekly sync", start: -60, url: URL(string: "https://zoom.us/j/1"))])
        let link = CalendarLink(source: calendar, now: { Self.now })
        #expect(link.linkAtStart() == nil)
        #expect(link.linkedEventInProgress(whenCalendarDetectionEnabled: true) == false)
        #expect(calendar.queries == 0)
        #expect(calendar.requests == 0)
    }

    @Test func disablingCalendarDetectionPreservesManualLinks() {
        let calendar = FakeCalendar(events: [
            Self.event("Weekly sync", start: -60, url: URL(string: "https://zoom.us/j/1"))
        ])
        let link = CalendarLink(source: calendar, now: { Self.now })
        #expect(!link.linkedEventInProgress(whenCalendarDetectionEnabled: false))
        #expect(calendar.queries == 0)
        #expect(link.linkAtStart()?.title == "Weekly sync")
        #expect(calendar.queries == 1)
        #expect(link.linkedEventInProgress(whenCalendarDetectionEnabled: true))
        #expect(calendar.queries == 2)
    }

    @Test func noReadWhileIdle() async {
        let calendar = FakeCalendar(events: [
            Self.event("Weekly sync", start: -60, url: URL(string: "https://zoom.us/j/1"))
        ])
        let link = CalendarLink(source: calendar, now: { Self.now })
        let processes = FakeProcesses()
        processes.list.withLock {
            $0 = [AudioProcess(objectID: 7, pid: 70, bundleID: "com.apple.Music", runsInput: false, runsOutput: true)]
        }
        let time = Mutex(0.0)
        let detector = CallDetector(
            source: processes, ownPID: 1, headphones: { false },
            linkedEventInProgress: { await link.linkedEventInProgress(whenCalendarDetectionEnabled: true) },
            appName: { _ in "App" },
            now: { time.withLock { $0 } }, wait: { _ in try? await Task.sleep(for: .seconds(86_400)) })
        for second in stride(from: 0.0, through: 600, by: 15) {
            time.withLock { $0 = second }
            await detector.refresh()
        }
        #expect(calendar.queries == 0)
        #expect(calendar.requests == 0)

        // An app outside the known list crossing 5 s of input reads the calendar once.
        processes.list.withLock {
            $0 = [AudioProcess(objectID: 8, pid: 80, bundleID: "com.example.calls", runsInput: true, runsOutput: true)]
        }
        await detector.refresh()
        for second in [605.0, 606, 700] {
            time.withLock { $0 = second }
            await detector.refresh()
        }
        #expect(calendar.queries == 1)
        #expect(await detector.activity.candidates.map(\.byCalendar) == [true])
    }
}
