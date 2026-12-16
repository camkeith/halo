import Foundation
import HaloCore
import Testing

@Suite struct OccurrenceKeyTests {
    static let losAngeles = TimeZone(identifier: "America/Los_Angeles")!
    static let newYork = TimeZone(identifier: "America/New_York")!

    static func date(_ zone: TimeZone, _ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        return calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }

    @Test func aRepeatingOccurrenceKeysByItemAndOccurrenceDate() {
        let tuesday = Self.date(Self.losAngeles, 2026, 12, 8, 10)
        let nextTuesday = Self.date(Self.losAngeles, 2026, 12, 15, 10)
        let first = OccurrenceKey.make(
            itemID: "item-1", repeats: true, isDetached: false, occurrenceDate: tuesday, isFloatingOrAllDay: false,
            fetchZone: Self.losAngeles)
        let second = OccurrenceKey.make(
            itemID: "item-1", repeats: true, isDetached: false, occurrenceDate: nextTuesday, isFloatingOrAllDay: false,
            fetchZone: Self.losAngeles)
        #expect(first == OccurrenceKey(itemID: "item-1", instance: .occurrence(tuesday)))
        #expect(first != second)
    }

    @Test func aDetachedOccurrenceKeepsItsOriginalDate() {
        let original = Self.date(Self.losAngeles, 2026, 12, 8, 10)
        // Moved to Wednesday; EventKit still reports the original occurrence date.
        let detached = OccurrenceKey.make(
            itemID: "item-1", repeats: false, isDetached: true, occurrenceDate: original, isFloatingOrAllDay: false,
            fetchZone: Self.losAngeles)
        #expect(detached == OccurrenceKey(itemID: "item-1", instance: .occurrence(original)))
    }

    @Test func aNonRepeatingEventKeysByItemAloneAndSurvivesAMove() {
        let before = OccurrenceKey.make(
            itemID: "item-2", repeats: false, isDetached: false,
            occurrenceDate: Self.date(Self.losAngeles, 2026, 12, 7, 14), isFloatingOrAllDay: false,
            fetchZone: Self.losAngeles)
        let after = OccurrenceKey.make(
            itemID: "item-2", repeats: false, isDetached: false,
            occurrenceDate: Self.date(Self.losAngeles, 2026, 12, 7, 16), isFloatingOrAllDay: false,
            fetchZone: Self.losAngeles)
        #expect(before == OccurrenceKey(itemID: "item-2", instance: .single))
        #expect(before == after)
    }

    @Test func floatingAndAllDayRepeatingOccurrencesKeyByWallClockAcrossAZoneChange() {
        // EventKit resolves the same 9:00 AM floating occurrence in the default zone: a new moment after a change.
        let inLosAngeles = Self.date(Self.losAngeles, 2026, 12, 8, 9)
        let inNewYork = Self.date(Self.newYork, 2026, 12, 8, 9)
        #expect(inLosAngeles != inNewYork)
        let before = OccurrenceKey.make(
            itemID: "item-3", repeats: true, isDetached: false, occurrenceDate: inLosAngeles,
            isFloatingOrAllDay: true, fetchZone: Self.losAngeles)
        let after = OccurrenceKey.make(
            itemID: "item-3", repeats: true, isDetached: false, occurrenceDate: inNewYork,
            isFloatingOrAllDay: true, fetchZone: Self.newYork)
        #expect(before == after)
        #expect(
            before
                == OccurrenceKey(
                    itemID: "item-3",
                    instance: .wallClock(CalendarWallClock(year: 2026, month: 12, day: 8, hour: 9, minute: 0))))
        // An all-day occurrence at midnight keys the same way.
        let midnightLA = Self.date(Self.losAngeles, 2026, 12, 25, 0)
        let midnightNY = Self.date(Self.newYork, 2026, 12, 25, 0)
        #expect(
            OccurrenceKey.make(
                itemID: "item-4", repeats: true, isDetached: false, occurrenceDate: midnightLA,
                isFloatingOrAllDay: true,
                fetchZone: Self.losAngeles)
                == OccurrenceKey.make(
                    itemID: "item-4", repeats: true, isDetached: false, occurrenceDate: midnightNY,
                    isFloatingOrAllDay: true, fetchZone: Self.newYork))
        // A timed zoned occurrence keeps its absolute date, so the same moment keys the same in either zone.
        let timed = Self.date(Self.losAngeles, 2026, 12, 8, 9)
        #expect(
            OccurrenceKey.make(
                itemID: "item-5", repeats: true, isDetached: false, occurrenceDate: timed, isFloatingOrAllDay: false,
                fetchZone: Self.losAngeles)
                == OccurrenceKey.make(
                    itemID: "item-5", repeats: true, isDetached: false, occurrenceDate: timed,
                    isFloatingOrAllDay: false, fetchZone: Self.newYork))
    }

    @Test func occurrenceValuesAreEquatableAndReadOnlyFollowsTheReason() {
        let color = CalendarColor(
            light: CalendarRGBA(red: 0.2, green: 0.4, blue: 0.9), dark: CalendarRGBA(red: 0.3, green: 0.5, blue: 1))
        let start = Self.date(Self.losAngeles, 2026, 12, 7, 14)
        let key = OccurrenceKey(itemID: "a", instance: .single)
        var occurrence = CalendarOccurrence(
            key: key, occurrenceDate: start, calendarID: "work", color: color, title: "Planning", start: start,
            end: start.addingTimeInterval(3_600), timeZone: Self.losAngeles)
        #expect(occurrence.id == key)
        #expect(!occurrence.isReadOnly)
        let copy = occurrence
        occurrence.readOnlyReason = .invitation
        #expect(occurrence.isReadOnly)
        #expect(occurrence != copy)
        #expect(PopoverResolve.present(copy) != PopoverResolve.moved(copy))
        #expect(PopoverResolve.deleted == .deleted)
    }
}
