import Foundation
import HaloCore
import Testing

@Suite struct CalendarEventDraftTests {
    private static let zone = TimeZone(identifier: "America/New_York")!

    private static func calendar() -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        return calendar
    }

    private static func date(_ month: Int, _ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        calendar().date(from: DateComponents(year: 2027, month: month, day: day, hour: hour, minute: minute))!
    }

    private static func draft(title: String = "Lunch with Jon") -> CalendarEventDraft {
        CalendarEventDraft(
            title: title, calendarID: "work", start: date(2, 3, 12), end: date(2, 3, 13), timeZone: zone)
    }

    @Test func anEmptyChangeChangesNothing() {
        let change = CalendarEventChange(from: Self.draft(), to: Self.draft())
        #expect(change.isEmpty)
        #expect(change.changedFields.isEmpty)
        #expect(change.conflicts(with: Self.draft()).isEmpty)
        #expect(!change.movesStart)
    }

    @Test func onlyTheChangedFieldIsNamed() {
        var changed = Self.draft()
        changed.title = "Lunch with Cameron"
        let change = CalendarEventChange(from: Self.draft(), to: changed)
        #expect(change.changedFields == [.title])
        #expect(!change.isEmpty)
    }

    @Test func startEndAllDayAndZoneAreOneField() {
        for mutate: (inout CalendarEventDraft) -> Void in [
            { $0.start = Self.date(2, 3, 14) },
            { $0.end = Self.date(2, 3, 14) },
            { $0.isAllDay = true },
            { $0.timeZone = TimeZone(identifier: "Europe/Berlin") },
        ] {
            var changed = Self.draft()
            mutate(&changed)
            #expect(CalendarEventChange(from: Self.draft(), to: changed).changedFields == [.time])
        }
    }

    @Test func movingTheStartIsTheOnlyTimeChangeThatShiftsAnAlert() {
        var moved = Self.draft()
        moved.start = Self.date(2, 3, 14)
        moved.end = Self.date(2, 3, 15)
        #expect(CalendarEventChange(from: Self.draft(), to: moved).movesStart)
        var resized = Self.draft()
        resized.end = Self.date(2, 3, 15)
        #expect(!CalendarEventChange(from: Self.draft(), to: resized).movesStart)
    }

    @Test func theInverseOfTheInverseIsTheChange() {
        var changed = Self.draft()
        changed.title = "Standup"
        changed.start = Self.date(2, 4, 9)
        changed.end = Self.date(2, 4, 10)
        changed.location = "Room 12"
        let change = CalendarEventChange(from: Self.draft(), to: changed)
        #expect(change.inverse.inverse == change)
        #expect(change.inverse.from == change.to)
        #expect(change.inverse.to == change.from)
        #expect(change.inverse.changedFields == change.changedFields)
    }

    @Test func anUnchangedFieldNeverConflicts() {
        var changed = Self.draft()
        changed.title = "Standup"
        let change = CalendarEventChange(from: Self.draft(), to: changed)
        // Another app moved the event. The title, the only field this change writes, is untouched.
        var elsewhere = Self.draft()
        elsewhere.start = Self.date(2, 3, 16)
        elsewhere.end = Self.date(2, 3, 17)
        #expect(change.conflicts(with: elsewhere).isEmpty)
    }

    @Test func aChangedFieldConflicts() {
        var changed = Self.draft()
        changed.start = Self.date(2, 3, 14)
        let change = CalendarEventChange(from: Self.draft(), to: changed)
        var elsewhere = Self.draft()
        elsewhere.start = Self.date(2, 3, 16)
        #expect(change.conflicts(with: elsewhere) == [.time])
    }

    /// EventKit gives alerts back in its own order. How many of each there are still counts.
    @Test func theOrderOfAlertsIsNotAChange() {
        var from = Self.draft()
        from.alerts = [.relative(-900), .relative(-3600), .relative(-900)]
        var same = from
        same.alerts = [.relative(-3600), .relative(-900), .relative(-900)]
        #expect(CalendarEventChange(from: from, to: same).isEmpty)
        var fewer = from
        fewer.alerts = [.relative(-3600), .relative(-900), .relative(-3600)]
        #expect(CalendarEventChange(from: from, to: fewer).changedFields == [.alerts])
        var edited = from
        edited.alerts = [.relative(-300)]
        #expect(CalendarEventChange(from: from, to: edited).conflicts(with: same).isEmpty)
        #expect(CalendarEventChange(from: from, to: edited).conflicts(with: fewer) == [.alerts])
    }

    /// An all-day event ends at the midnight after its last day, so it covers at least one.
    @Test func anAllDayEventCoversADay() {
        var allDay = Self.draft()
        allDay.isAllDay = true
        allDay.start = Self.date(2, 3, 0)
        allDay.end = Self.date(2, 4, 0)
        #expect(allDay.validate() == nil)
        allDay.end = allDay.start
        #expect(allDay.validate() == .endsBeforeStart)
    }

    @Test func anEndBeforeTheStartIsTheOnlyProblem() {
        #expect(Self.draft().validate() == nil)
        var backwards = Self.draft()
        backwards.end = Self.date(2, 3, 11)
        #expect(backwards.validate() == .endsBeforeStart)
        var zeroLength = Self.draft()
        zeroLength.end = zeroLength.start
        #expect(zeroLength.validate() == nil, "Typing a zero minute event is allowed (D15).")
    }

    @Test func aDraftOfAnOccurrenceTakesTheDetailOnlyForItsOwnKey() {
        let key = OccurrenceKey(itemID: "a", instance: .single)
        let occurrence = CalendarOccurrence(
            key: key, occurrenceDate: Self.date(2, 3, 12), calendarID: "work",
            color: CalendarColor(
                light: CalendarRGBA(red: 0, green: 0, blue: 1), dark: CalendarRGBA(red: 0, green: 0, blue: 1)),
            title: "Lunch with Jon", start: Self.date(2, 3, 12), end: Self.date(2, 3, 13), timeZone: Self.zone,
            location: "Room 12", hasNotes: true, hasAlarms: true)
        let mine = CalendarEventDetail(
            key: key, notes: "Bring the slides", alerts: [.relative(-600)])
        let other = CalendarEventDetail(
            key: OccurrenceKey(itemID: "b", instance: .single), notes: "Someone else's", alerts: [.unsupported])
        let withMine = CalendarEventDraft(occurrence: occurrence, detail: mine)
        #expect(withMine.notes == "Bring the slides")
        #expect(withMine.alerts == [.relative(-600)])
        #expect(withMine.title == "Lunch with Jon")
        #expect(withMine.location == "Room 12")
        let withOther = CalendarEventDraft(occurrence: occurrence, detail: other)
        #expect(withOther.notes == nil)
        #expect(withOther.alerts.isEmpty)
        #expect(CalendarEventDraft(occurrence: occurrence).notes == nil)
    }

    @Test func aDraftKeepsItsLength() {
        #expect(Self.draft().duration == 3600)
    }
}
