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

    @Test @MainActor func theDraftIsDrawnOnTheGridOnly() async {
        let service = CalendarService(store: CalendarStore(backend: FakeCalendarBackend()))
        var draft = occurrence("a", day: 8)
        draft.key = CalendarPendingOverlay.draftKey
        service.updatePending { $0.set(.init(value: draft, after: CalendarPendingOverlay.writing), for: draft.key) }
        #expect(service.applyingPending(to: [:], in: week).count == 1)
        #expect(service.applyingPending(to: [:], in: week, draft: false).isEmpty)
    }
}
