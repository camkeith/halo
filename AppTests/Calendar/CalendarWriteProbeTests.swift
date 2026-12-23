import Foundation
import HaloCore
import Testing

@testable import Halo

/// Halo's half of the write probe (add-calendar-editing 1.1), over the fake backend. Only a person runs it on EventKit.
@Suite struct CalendarWriteProbeTests {
    private static let kinds = [
        "timed", "floating", "twoAlerts", "allDay", "twoDays", "dailyUntil", "allDayUntil", "weekly", "weekdays",
    ]

    @Test func everyKindOfEventIsAddedChangedUndoneDeletedAndMadeAgain() async {
        let database = FakeCalendarDatabase()
        let backend = FakeCalendarBackend(database: database)
        let report = await CalendarWriteProbe.storeReport(
            CalendarStore(backend: backend), calendarID: "work", now: FakeCalendar.date(9, 11))
        for kind in Self.kinds {
            #expect(report["h.\(kind).error"] == nil, "\(kind)")
            for answer in [
                "readsBackDifferently", "changeReadsBackDifferently", "undoLeavesDifferent",
                "madeAgainReadsBackDifferently",
            ] {
                #expect(report["h.\(kind).\(answer)"] == "none", "\(kind) \(answer)")
            }
            #expect(report["h.\(kind).leftAfterDelete"] == "0", "\(kind)")
        }
        #expect(report["h.dailyUntil.occurrences"] != nil)
        #expect(report["h.allDayUntil.occurrences"] != nil)
        #expect(backend.writes.count == Self.kinds.count * 6)
        #expect(database.state.withLock { $0.events.isEmpty })
    }

    @Test func theLaterPartOfASeriesIsMovedFoundAndDeleted() async {
        let database = FakeCalendarDatabase()
        let backend = FakeCalendarBackend(database: database)
        let report = await CalendarWriteProbe.splitReport(
            CalendarStore(backend: backend), calendarID: "work", now: FakeCalendar.date(9, 11))
        #expect(
            report == [
                "i.occurrences": "4 of 4", "i.laterReadsBackDifferently": "none", "i.laterIsANewItem": "true",
                "i.leftOfLater": "0", "i.leftAfterDelete": "0",
            ])
        #expect(database.state.withLock { $0.events.isEmpty })
    }

    /// What Undo would meet when an account changes what was saved: the report names the field, never its value.
    @Test func aFieldTheAccountChangesIsNamed() async {
        let database = FakeCalendarDatabase()
        let backend = FakeCalendarBackend(database: database)
        backend.counters.withLock {
            $0.beforeNextEventSnapshot = {
                database.state.withLock { state in
                    for index in state.events.indices { state.events[index].fields.location = "Secret room" }
                }
            }
        }
        let report = await CalendarWriteProbe.storeReport(
            CalendarStore(backend: backend), calendarID: "work", now: FakeCalendar.date(9, 11))
        #expect(report["h.timed.readsBackDifferently"] == "location")
        #expect(!report.values.contains { $0.contains("Secret") })
    }

    @Test func aRefusedStepIsNamed() async {
        let backend = FakeCalendarBackend()
        backend.counters.withLock { $0.failNextWrite = .refused(code: 5) }
        let report = await CalendarWriteProbe.storeReport(
            CalendarStore(backend: backend), calendarID: "work", now: FakeCalendar.date(9, 11))
        #expect(report["h.timed.error"] == "create:refused")
        #expect(report["h.floating.error"] == nil)
    }
}
