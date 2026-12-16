import Foundation
import HaloCore
import Testing

@testable import Halo

/// Exact-occurrence resolution and the open popover's re-resolve (add-calendar-views D9, D14, reviews E1, E2, E4)
/// over `FakeCalendarBackend`.
@Suite struct CalendarResolveTests {
    let database = FakeCalendarDatabase()

    private func store() -> (CalendarStore, FakeCalendarBackend) {
        let backend = FakeCalendarBackend(database: database)
        return (CalendarStore(backend: backend), backend)
    }

    private func occurrence(_ store: CalendarStore, itemID: String, on day: Int) async throws -> CalendarOccurrence {
        let found = await store.occurrences(
            overlapping: DateInterval(start: FakeCalendar.date(day), end: FakeCalendar.date(day + 1)))
        return try #require(found.first { $0.key.itemID == itemID })
    }

    @Test func anOccurrenceNeverResolvesToTheFirstOccurrence() async throws {
        database.add(FakeCalendar.weekly("s", starts: [1, 8, 15].map { FakeCalendar.date($0, 9) }))
        let (store, backend) = store()
        #expect(backend.event(withIdentifier: "s")?.fields.start == FakeCalendar.date(1, 9))
        let fifteenth = try await occurrence(store, itemID: "s", on: 15)
        let detail = try #require(try await store.detail(for: fifteenth))
        #expect(detail.key == OccurrenceKey(itemID: "s", instance: .occurrence(FakeCalendar.date(15, 9))))
        guard case .present(let now) = try await store.resolve(fifteenth) else {
            Issue.record("expected present")
            return
        }
        #expect(now.start == FakeCalendar.date(15, 9))
    }

    @Test func zeroOrTwoMatchesReturnNothing() async throws {
        database.add(FakeCalendar.weekly("s", starts: [FakeCalendar.date(15, 9)]))
        let (store, _) = store()
        let fifteenth = try await occurrence(store, itemID: "s", on: 15)
        var missing = fifteenth
        missing.key = OccurrenceKey(itemID: "s", instance: .occurrence(FakeCalendar.date(22, 9)))
        missing.occurrenceDate = FakeCalendar.date(22, 9)
        missing.start = FakeCalendar.date(22, 9)
        missing.externalID = nil
        #expect(try await store.detail(for: missing) == nil)

        database.add(FakeCalendar.weekly("s", starts: [FakeCalendar.date(15, 9)]))
        #expect(try await store.detail(for: fifteenth) == nil)
    }

    @Test func aDroppedLocalIdentifierFallsBackToTheExternalIdentifier() async throws {
        database.add(FakeCalendar.weekly("s", starts: [8, 15].map { FakeCalendar.date($0, 9) }))
        let (store, _) = store()
        let fifteenth = try await occurrence(store, itemID: "s", on: 15)
        database.update(itemID: "s") { $0.fields.itemID = "s-resynced" }
        let detail = try #require(try await store.detail(for: fifteenth))
        #expect(detail.key == OccurrenceKey(itemID: "s-resynced", instance: .occurrence(FakeCalendar.date(15, 9))))
        guard case .present(let now) = try await store.resolve(fifteenth) else {
            Issue.record("expected present")
            return
        }
        #expect(now.key.itemID == "s-resynced")
        #expect(now.start == FakeCalendar.date(15, 9))
    }

    @Test func deletedOnlyWhenTheReResolveFailsAndRefreshIsFalse() async throws {
        database.add(FakeCalendar.event(FakeCalendar.fields("a", start: FakeCalendar.date(8, 14))))
        let (store, _) = store()
        let event = try await occurrence(store, itemID: "a", on: 8)
        let presentation = UUID()
        _ = try await store.detail(for: event, presentation: presentation)
        guard case .present = try await store.resolve(event, presentation: presentation) else {
            Issue.record("expected present")
            return
        }
        database.remove(itemID: "a")
        #expect(try await store.resolve(event, presentation: presentation) == .deleted)
    }

    @Test func aMissingRecordWithoutARefreshAndAFailedLookupDoNotConfirmDeletion() async throws {
        database.add(FakeCalendar.event(FakeCalendar.fields("a", start: FakeCalendar.date(8, 14))))
        let (store, backend) = store()
        let event = try await occurrence(store, itemID: "a", on: 8)
        let unrelatedStore = CalendarStore(backend: backend)
        let presentation = UUID()
        _ = try await store.detail(for: event, presentation: presentation)
        database.remove(itemID: "a")

        #expect(try await unrelatedStore.resolve(event) != .deleted)
        backend.counters.withLock { $0.failFetches = true }
        #expect(try await store.resolve(event, presentation: presentation) == .unresolved)
        #expect(backend.counters.withLock { $0.refreshReads } == 0)

        backend.counters.withLock { $0.failFetches = false }
        #expect(try await store.resolve(event, presentation: presentation) == .deleted)
        #expect(backend.counters.withLock { $0.refreshReads } == 1)
    }

    @Test func aMovedEventKeepsItsKeyAndResolvesAsMoved() async throws {
        database.add(FakeCalendar.event(FakeCalendar.fields("a", start: FakeCalendar.date(8, 14))))
        let (store, _) = store()
        let event = try await occurrence(store, itemID: "a", on: 8)
        database.update(itemID: "a") {
            $0.fields.start = FakeCalendar.date(8, 16)
            $0.fields.end = FakeCalendar.date(8, 17)
        }
        guard case .moved(let now) = try await store.resolve(event) else {
            Issue.record("expected moved")
            return
        }
        #expect(now.key == event.key)
        #expect(now.start == FakeCalendar.date(8, 16))
    }

    @Test func aWholeSeriesMovedReturnsMovedFromTheRefreshedStart() async throws {
        database.add(FakeCalendar.weekly("s", starts: [1, 8, 15].map { FakeCalendar.date($0, 14) }))
        let (store, _) = store()
        let fifteenth = try await occurrence(store, itemID: "s", on: 15)
        let presentation = UUID()
        _ = try await store.detail(for: fifteenth, presentation: presentation)
        // Calendar.app moves the series from 2:00 to 3:00 PM: every occurrence date changes with it.
        database.update(itemID: "s") { event in
            event.fields.start = event.fields.start.addingTimeInterval(3600)
            event.fields.end = event.fields.end.addingTimeInterval(3600)
            event.fields.occurrenceDate = event.fields.start
        }
        let result = try await store.resolve(fifteenth, presentation: presentation)
        guard case .moved(let now) = result else {
            Issue.record("expected moved, got \(result)")
            return
        }
        #expect(now.start == FakeCalendar.date(15, 15))
        #expect(now.key == OccurrenceKey(itemID: "s", instance: .occurrence(FakeCalendar.date(15, 15))))
    }

    @Test func aSeriesDeletedIsDeleted() async throws {
        database.add(FakeCalendar.weekly("s", starts: [8, 15].map { FakeCalendar.date($0, 14) }))
        let (store, _) = store()
        let fifteenth = try await occurrence(store, itemID: "s", on: 15)
        let presentation = UUID()
        _ = try await store.detail(for: fifteenth, presentation: presentation)
        database.remove(itemID: "s")
        #expect(try await store.resolve(fifteenth, presentation: presentation) == .deleted)
    }

    @Test func movedToAReadOnlyCalendarResolvesAsReadOnly() async throws {
        database.state.withLock {
            $0.calendars.append(FakeCalendar.calendar("team", title: "Team", writable: false))
        }
        database.add(FakeCalendar.event(FakeCalendar.fields("a", start: FakeCalendar.date(8, 14))))
        let (store, _) = store()
        let event = try await occurrence(store, itemID: "a", on: 8)
        database.update(itemID: "a") { $0.fields.calendarID = "team" }
        await store.storeDidChange()
        guard case .readOnly(let now) = try await store.resolve(event) else {
            Issue.record("expected read only")
            return
        }
        #expect(now.readOnlyReason == .calendar)
    }
}
