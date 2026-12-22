import Foundation
import HaloCore
import Testing

/// D15's drag rules in New York, across both 2027 clock changes (March 14 forward, November 7 back).
@Suite struct CalendarDragMathTests {
    private static let zone = TimeZone(identifier: "America/New_York")!

    private static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        return calendar
    }

    private static func date(_ month: Int, _ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2027, month: month, day: day, hour: hour, minute: minute))!
    }

    private static func parts(_ date: Date) -> DateComponents {
        calendar.dateComponents([.month, .day, .hour, .minute], from: date)
    }

    private static func draft(
        from start: Date, to end: Date, allDay: Bool = false, zone: TimeZone? = CalendarDragMathTests.zone
    ) -> CalendarEventDraft {
        CalendarEventDraft(
            title: "Standup", calendarID: "work", start: start, end: end, isAllDay: allDay,
            timeZone: allDay ? nil : zone)
    }

    // MARK: Snapping

    @Test func snappingTakesTheNearestQuarterHour() {
        #expect(CalendarDragMath.snap(Self.date(2, 3, 10, 7), calendar: Self.calendar) == Self.date(2, 3, 10, 0))
        #expect(CalendarDragMath.snap(Self.date(2, 3, 10, 8), calendar: Self.calendar) == Self.date(2, 3, 10, 15))
        #expect(CalendarDragMath.snap(Self.date(2, 3, 10, 30), calendar: Self.calendar) == Self.date(2, 3, 10, 30))
        #expect(CalendarDragMath.snap(Self.date(2, 3, 23, 55), calendar: Self.calendar) == Self.date(2, 4, 0, 0))
    }

    // MARK: Create

    @Test func aDragUpCreatesTheSameRangeAsADragDown() {
        let down = CalendarDragMath.create(
            from: Self.date(2, 3, 9, 0), to: Self.date(2, 3, 10, 30), calendar: Self.calendar)
        let up = CalendarDragMath.create(
            from: Self.date(2, 3, 10, 30), to: Self.date(2, 3, 9, 0), calendar: Self.calendar)
        #expect(down == up)
        #expect(down.start == Self.date(2, 3, 9, 0))
        #expect(down.end == Self.date(2, 3, 10, 30))
    }

    @Test func aDragThatSnapsToNothingIsStillFifteenMinutes() {
        let interval = CalendarDragMath.create(
            from: Self.date(2, 3, 9, 1), to: Self.date(2, 3, 9, 3), calendar: Self.calendar)
        #expect(interval.start == Self.date(2, 3, 9, 0))
        #expect(interval.end == Self.date(2, 3, 9, 15))
    }

    // MARK: Move

    @Test func movingByDaysKeepsTheClockTimeAcrossTheSpringChange() {
        let draft = Self.draft(from: Self.date(3, 13, 9), to: Self.date(3, 13, 10))
        let moved = CalendarDragMath.move(draft, days: 1, calendar: Self.calendar)
        #expect(Self.parts(moved.start).day == 14)
        #expect(Self.parts(moved.start).hour == 9)
        #expect(Self.parts(moved.end).hour == 10)
        #expect(moved.duration == 3600, "A timed event keeps its absolute length.")
    }

    @Test func movingByDaysKeepsTheClockTimeAcrossTheFallChange() {
        let draft = Self.draft(from: Self.date(11, 6, 9), to: Self.date(11, 6, 10))
        let moved = CalendarDragMath.move(draft, days: 1, calendar: Self.calendar)
        #expect(Self.parts(moved.start).day == 7)
        #expect(Self.parts(moved.start).hour == 9)
        #expect(Self.parts(moved.end).hour == 10)
    }

    @Test func movingByMinutesKeepsTheLength() {
        let draft = Self.draft(from: Self.date(2, 3, 9), to: Self.date(2, 3, 10, 30))
        let moved = CalendarDragMath.move(draft, byMinutes: 15, calendar: Self.calendar)
        #expect(moved.start == Self.date(2, 3, 9, 15))
        #expect(moved.end == Self.date(2, 3, 10, 45))
    }

    @Test func movingNothingChangesNothing() {
        let draft = Self.draft(from: Self.date(2, 3, 9), to: Self.date(2, 3, 10))
        #expect(CalendarDragMath.move(draft, calendar: Self.calendar) == draft)
    }

    @Test func anEventOverMidnightKeepsItsLength() {
        let draft = Self.draft(from: Self.date(2, 3, 23), to: Self.date(2, 4, 1))
        let moved = CalendarDragMath.move(draft, byMinutes: 30, calendar: Self.calendar)
        #expect(moved.start == Self.date(2, 3, 23, 30))
        #expect(moved.end == Self.date(2, 4, 1, 30))
        #expect(moved.duration == draft.duration)
    }

    @Test func aMultiDayAllDayEventKeepsItsLength() {
        let first = Self.calendar.startOfDay(for: Self.date(11, 6, 12))
        let draft = Self.draft(
            from: first, to: CalendarTimeRules.addingDays(3, to: first, in: Self.calendar)!, allDay: true)
        let moved = CalendarDragMath.move(draft, days: 2, calendar: Self.calendar)
        #expect(Self.parts(moved.start).day == 8)
        #expect(Self.parts(moved.end).day == 11)
        let span = CalendarTimeRules.allDaySpan(start: moved.start, end: moved.end, in: Self.calendar)
        #expect(span.dayCount == 3)
    }

    @Test func movingToADateTakesTheDraftThere() {
        let draft = Self.draft(from: Self.date(2, 3, 9), to: Self.date(2, 3, 10))
        let moved = CalendarDragMath.move(draft, to: Self.date(2, 5, 14, 7), calendar: Self.calendar)
        #expect(moved.start == Self.date(2, 5, 14, 0))
        #expect(moved.end == Self.date(2, 5, 15, 0))
    }

    @Test func minutesDoNotMoveAnAllDayEvent() {
        let first = Self.date(3, 13, 0)
        let draft = Self.draft(
            from: first, to: CalendarTimeRules.addingDays(1, to: first, in: Self.calendar)!, allDay: true)
        #expect(CalendarDragMath.move(draft, byMinutes: 15, calendar: Self.calendar) == draft)
        #expect(CalendarDragMath.move(draft, byMinutes: -15, calendar: Self.calendar) == draft)
    }

    @Test func movingAnAllDayEventToADateMovesWholeDays() {
        let first = Self.calendar.startOfDay(for: Self.date(2, 3, 12))
        let draft = Self.draft(
            from: first, to: CalendarTimeRules.addingDays(2, to: first, in: Self.calendar)!, allDay: true)
        let moved = CalendarDragMath.move(draft, to: Self.date(2, 10, 15), calendar: Self.calendar)
        #expect(Self.parts(moved.start).day == 10)
        #expect(Self.parts(moved.start).hour == 0)
        #expect(Self.parts(moved.end).day == 12)
    }

    // MARK: Resize

    @Test func resizingTheBottomPastTheTopStopsAtFifteenMinutes() {
        let draft = Self.draft(from: Self.date(2, 3, 9), to: Self.date(2, 3, 10))
        let resized = CalendarDragMath.resize(draft, edge: .bottom, to: Self.date(2, 3, 7), calendar: Self.calendar)
        #expect(resized.start == Self.date(2, 3, 9))
        #expect(resized.end == Self.date(2, 3, 9, 15))
    }

    @Test func resizingTheTopPastTheBottomStopsAtFifteenMinutes() {
        let draft = Self.draft(from: Self.date(2, 3, 9), to: Self.date(2, 3, 10))
        let resized = CalendarDragMath.resize(draft, edge: .top, to: Self.date(2, 3, 12), calendar: Self.calendar)
        #expect(resized.start == Self.date(2, 3, 9, 45))
        #expect(resized.end == Self.date(2, 3, 10))
    }

    @Test func resizingTheBottomPastMidnightIsAllowed() {
        let draft = Self.draft(from: Self.date(2, 3, 23), to: Self.date(2, 3, 23, 30))
        let resized = CalendarDragMath.resize(
            draft, edge: .bottom, to: Self.date(2, 4, 0, 30), calendar: Self.calendar)
        #expect(resized.end == Self.date(2, 4, 0, 30))
    }

    @Test func resizingKeepsTheOtherEdge() {
        let draft = Self.draft(from: Self.date(2, 3, 9), to: Self.date(2, 3, 10))
        let top = CalendarDragMath.resize(draft, edge: .top, to: Self.date(2, 3, 8, 22), calendar: Self.calendar)
        #expect(top.start == Self.date(2, 3, 8, 15))
        #expect(top.end == draft.end)
    }

    // MARK: All-day and back

    @Test func timedToAllDayKeepsTheDay() {
        let draft = Self.draft(from: Self.date(2, 3, 14), to: Self.date(2, 3, 15))
        let all = CalendarDragMath.toAllDay(draft, calendar: Self.calendar)
        #expect(all.isAllDay)
        #expect(all.timeZone == nil)
        #expect(all.start == Self.calendar.startOfDay(for: Self.date(2, 3, 14)))
        #expect(all.end == Self.date(2, 4, 0))
    }

    @Test func allDayToTimedIsSixtyMinutesAtTheDropTime() {
        let first = Self.calendar.startOfDay(for: Self.date(2, 3, 12))
        let draft = Self.draft(
            from: first, to: CalendarTimeRules.addingDays(1, to: first, in: Self.calendar)!, allDay: true)
        let timed = CalendarDragMath.toTimed(draft, at: Self.date(2, 3, 14, 11), calendar: Self.calendar)
        #expect(!timed.isAllDay)
        #expect(timed.timeZone == Self.zone)
        #expect(timed.start == Self.date(2, 3, 14, 15))
        #expect(timed.end == Self.date(2, 3, 15, 15))
    }
}
