import Foundation
import HaloCore
import Testing

@testable import Halo

/// What the grid draws while a write waits or has not been read back (add-calendar-editing D8).
@Suite struct CalendarPendingTests {
    private let week = DateInterval(start: FakeCalendar.date(7), end: FakeCalendar.date(14))

    private func occurrence(_ id: String, day: Int, hour: Int = 9, repeats: Bool = false) -> CalendarOccurrence {
        CalendarEventMapper.occurrence(
            FakeCalendar.fields(id, start: FakeCalendar.date(day, hour), repeats: repeats), calendar: nil,
            participants: nil, notes: nil, fetchZone: .current)
    }

    private func drawn(_ overlay: CalendarPendingOverlay, _ events: [CalendarOccurrence]) -> [Date] {
        let items = Dictionary(uniqueKeysWithValues: events.map { ($0.key, $0) })
        return overlay.apply(to: items, in: week).values.map(\.start).sorted()
    }

    @Test func aFetchThatStartedBeforeTheWriteKeepsTheNewPlace() {
        let old = occurrence("a", day: 8)
        let new = occurrence("a", day: 9)
        var overlay = CalendarPendingOverlay()
        overlay.set(.init(original: old, value: new, after: CalendarPendingOverlay.writing), for: old.key)
        #expect(drawn(overlay, [old]) == [new.start])
        overlay.set(.init(original: old, value: new, after: 4), for: old.key)
        overlay.settle(generation: 4, interval: week, loaded: [week])
        #expect(drawn(overlay, [old]) == [new.start])
        overlay.settle(generation: 5, interval: week, loaded: [week])
        #expect(overlay.isEmpty)
    }

    @Test func aNewerFetchOfAnotherIntervalKeepsTheEntry() {
        let old = occurrence("a", day: 8)
        var overlay = CalendarPendingOverlay()
        overlay.set(.init(original: old, after: 1), for: old.key)
        let later = DateInterval(start: FakeCalendar.date(20), end: FakeCalendar.date(27))
        overlay.settle(generation: 2, interval: later, loaded: [week, later])
        #expect(!overlay.isEmpty)
        // The cache dropped that week, so there is nothing left to hide.
        overlay.settle(generation: 3, interval: later, loaded: [later])
        #expect(overlay.isEmpty)
    }

    @Test func removingAllFutureEventsHidesTheLaterOnesAndKeepsTheEarlier() {
        let events = [7, 9, 11].map { occurrence("s", day: $0, repeats: true) }
        var overlay = CalendarPendingOverlay()
        overlay.remove(CalendarSeriesRemoval(events[1]), after: CalendarPendingOverlay.writing)
        #expect(drawn(overlay, events) == [events[0].start])
        overlay.discard(CalendarSeriesRemoval(events[1]))
        #expect(drawn(overlay, events) == events.map(\.start))
    }

    @Test func aLaterChangeDrawsTheEventInstead() {
        let made = occurrence("a", day: 8)
        let writing = OccurrenceKey(itemID: "halo.pending.1", instance: .single)
        var overlay = CalendarPendingOverlay()
        overlay.set(.init(value: made, after: 1), for: writing)
        #expect(drawn(overlay, []) == [made.start])
        // The add is undone before any fetch read it.
        overlay.set(.init(original: made, after: 1), for: made.key)
        #expect(drawn(overlay, []).isEmpty)
        #expect(drawn(overlay, [made]).isEmpty)
        overlay.settle(generation: 2, interval: week, loaded: [week])
        #expect(overlay.isEmpty)
    }

    /// The now and next line and Search read these in order, whether or not a change waits.
    @Test @MainActor func eventsThatStartTogetherKeepTheFetchsOrder() async throws {
        let ids = (0..<12).map { "event-\($0)" }
        let database = FakeCalendarDatabase()
        database.add(ids.map { FakeCalendar.event(FakeCalendar.fields($0, start: FakeCalendar.date(8, 14))) })
        let service = CalendarService(store: CalendarStore(backend: FakeCalendarBackend(database: database)))
        service.showToday(DateInterval(start: FakeCalendar.date(8), end: FakeCalendar.date(9)), in: .current)
        service.show(week, scale: .days)
        service.updateVisibility(sectionShown: true, windowVisible: true)
        try #require(await eventually { service.todayOccurrences?.count == ids.count })
        #expect(service.todayOccurrences?.map(\.key.itemID) == ids)
        let fourth = try #require(service.todayOccurrences?[3])
        service.updatePending {
            $0.set(.init(original: fourth, after: CalendarPendingOverlay.writing), for: fourth.key)
        }
        let left = ids.filter { $0 != "event-3" }
        #expect(service.todayOccurrences?.map(\.key.itemID) == left)
        #expect(await service.searchEvents(in: week)?.occurrences.map(\.key.itemID) == left)
    }

    @Test @MainActor func losingAccessEmptiesTheOverlay() async {
        let database = FakeCalendarDatabase()
        let service = CalendarService(store: CalendarStore(backend: FakeCalendarBackend(database: database)))
        await service.checkAccess()
        let event = occurrence("a", day: 8)
        service.updatePending { $0.set(.init(original: event, after: 1), for: event.key) }
        #expect(!service.pending.isEmpty)
        database.setAuthorization(.denied)
        await service.checkAccess()
        #expect(service.pending.isEmpty)
    }

    @Test @MainActor func theDraftIsDrawnOnTheGridOnly() async {
        let service = CalendarService(store: CalendarStore(backend: FakeCalendarBackend()))
        var draft = occurrence("a", day: 8)
        draft.key = CalendarPendingOverlay.draftKey
        service.updatePending { $0.set(.init(value: draft, after: CalendarPendingOverlay.writing), for: draft.key) }
        #expect(service.applyingPending(to: [:], in: week).count == 1)
        #expect(service.applyingPending(to: [:], in: week, draft: false).isEmpty)
    }
}
