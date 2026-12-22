import CoreGraphics
import Foundation
import Testing

@testable import HaloUI

@Suite struct NowNextTests {
    private let la = CalendarTestSupport.losAngeles

    private func at(_ hour: Int, _ minute: Int = 0, day: Int = 7) -> Date {
        CalendarTestSupport.at(la, 2026, 12, day, hour, minute)
    }

    private var now: Date { at(14, 18) }
    private let review = "review"
    private let sam = "sam"

    private func line(_ events: [NowNextEvent<String>], served: Bool = false, calendar: Calendar? = nil) -> NowNext<
        String
    > {
        NowNext(events: events, now: now, calendar: calendar ?? la, recordServed: served)
    }

    @Test func inProgressAndNext() {
        let result = line([
            NowNextEvent(key: review, title: "Design review", start: at(13), end: at(14, 36)),
            NowNextEvent(key: sam, title: "1:1 with Sam", start: at(15, 30), end: at(16)),
        ])
        #expect(result.text == "Now: Design review, 18 min left · Next: 1:1 with Sam at 3:30 PM")
        #expect(result.current == review && result.next == sam)
        #expect(result.parts.contains(.event(review, "Design review")))
        #expect(result.parts.contains(.event(sam, "1:1 with Sam")))
    }

    @Test func nextWithinAnHourCountsMinutes() {
        let soon = line([NowNextEvent(key: sam, title: "1:1 with Sam", start: at(15), end: at(15, 30))])
        #expect(soon.text == "Next: 1:1 with Sam in 42 min")
        let later = line([NowNextEvent(key: sam, title: "Dinner", start: at(17), end: at(18))])
        #expect(later.text == "Next: Dinner at 5:00 PM")
        let britain = LibraryTestSupport.calendar("America/Los_Angeles", locale: "en_GB")
        let twentyFour = line([NowNextEvent(key: sam, title: "Dinner", start: at(17), end: at(18))], calendar: britain)
        #expect(twentyFour.text == "Next: Dinner at 17:00")
    }

    @Test func noneTodayAndAllDayOnly() {
        #expect(line([]).text == "Nothing else today")
        let tomorrow = line([NowNextEvent(key: sam, title: "Standup", start: at(9, day: 8), end: at(10, day: 8))])
        #expect(tomorrow.text == "Nothing else today" && tomorrow.next == nil)
        let ended = line([NowNextEvent(key: sam, title: "Standup", start: at(9), end: at(10))])
        #expect(ended.text == "Nothing else today")
        let allDay = line([NowNextEvent(key: sam, title: "Holiday", start: at(0), end: at(0, day: 8), isAllDay: true)])
        #expect(allDay.text == "Nothing else today" && allDay.current == nil)
        let runningOnly = line([NowNextEvent(key: review, title: "Design review", start: at(13), end: at(14, 36))])
        #expect(runningOnly.text == "Now: Design review, 18 min left · Nothing else today")
        // Home draws the line only when it names an event.
        #expect(runningOnly.namesAnEvent && !ended.namesAnEvent && !allDay.namesAnEvent)
    }

    @Test func timeTextFollowsTheHourCycle() {
        #expect(CalendarTimeText.range(at(14), at(15), calendar: la) == "2 to 3 PM")
        #expect(CalendarTimeText.range(at(11), at(13), calendar: la) == "11 AM to 1 PM")
        let britain = LibraryTestSupport.calendar("America/Los_Angeles", locale: "en_GB")
        #expect(CalendarTimeText.range(at(14), at(15), calendar: britain) == "14 to 15")
        #expect(CalendarTimeText.time(at(9, 5), calendar: la) == "9:05 AM")
        #expect(CalendarTimeText.clock(at(14, 18), calendar: britain) == "14:18")
        #expect(CalendarTimeText.clock(at(14), calendar: la) == "2:00")
        #expect(CalendarTimeText.clockWithDayPeriod(at(14), calendar: la) == "2:00 PM")
    }

    @Test func armedNextOnlyWhenTheRecordIntentIsServed() {
        let armed = [NowNextEvent(key: sam, title: "1:1 with Sam", start: at(15), end: at(15, 30), isArmed: true)]
        #expect(line(armed, served: true).text == "Next: 1:1 with Sam in 42 min · Halo will record")
        #expect(line(armed, served: false).text == "Next: 1:1 with Sam in 42 min")
        let current = [NowNextEvent(key: review, title: "Design review", start: at(13), end: at(14, 36), isArmed: true)]
        #expect(!line(current, served: true).text.contains("Halo will record"))
    }
}

@Suite struct NowLineTests {
    private let la = CalendarTestSupport.losAngeles
    private let rules = CalendarTestSupport.rules

    private func week(from day: Int) -> [Date] {
        CalendarTestSupport.days(la, from: CalendarTestSupport.at(la, 2026, 12, day), count: 7)
    }

    private func line(_ now: Date, days: [Date], live: Bool = false) -> NowLine? {
        NowLine(now: now, days: days, calendar: la, rules: rules, hourHeight: 48, isLive: live)
    }

    @Test func todaysColumnPositionAndLabel() throws {
        let now = CalendarTestSupport.at(la, 2026, 12, 7, 14, 18)
        let result = try #require(line(now, days: week(from: 6)))
        #expect(result.column == 1)
        #expect(abs(result.y - CGFloat(14 * 60 + 18) / 60 * 48) < 0.001)
        #expect(result.pillText == "2:18")
        #expect(result.lineText == "2:18 PM")
        #expect(result.accessibilityLabel == "Now, 2:18 PM")
        let later = try #require(line(CalendarTestSupport.at(la, 2026, 12, 7, 14, 19), days: week(from: 6)))
        #expect(later.pillText == "2:19" && later.y > result.y)
    }

    @Test func inkTwoAtRestGoldInkOnlyWhileLive() throws {
        let now = CalendarTestSupport.at(la, 2026, 12, 7, 14, 18)
        let rest = try #require(line(now, days: week(from: 6)))
        #expect(rest.ink == HaloTokens.Color.ink2)
        #expect(rest.otherDays == HaloTokens.Color.rule && rest.knockout == HaloTokens.Color.ground)
        #expect(![rest.ink, rest.otherDays, rest.knockout].contains(HaloTokens.Color.goldInk))
        let live = try #require(line(now, days: week(from: 6), live: true))
        #expect(live.ink == HaloTokens.Color.goldInk)
        #expect(live.otherDays == HaloTokens.Color.rule)
        #expect(![rest.ink, live.ink].contains(HaloTokens.Color.error))
    }

    @Test func noLineOnAPeriodWithoutToday() {
        let now = CalendarTestSupport.at(la, 2026, 12, 7, 14, 18)
        #expect(line(now, days: week(from: 13)) == nil)
    }

    @Test func pillHidesBothOverlappingLabelsOnShortRows() throws {
        let now = CalendarTestSupport.at(la, 2026, 12, 7, 14, 30)
        let result = try #require(
            NowLine(now: now, days: week(from: 6), calendar: la, rules: rules, hourHeight: 24, isLive: false))
        #expect(result.hiddenHours == [14, 15])
    }

    @Test func pillHidesTheHourLabelItCovers() throws {
        let close = try #require(line(CalendarTestSupport.at(la, 2026, 12, 7, 14, 5), days: week(from: 6)))
        #expect(close.hiddenHours == [14])
        let onTheHour = try #require(line(CalendarTestSupport.at(la, 2026, 12, 7, 14, 0), days: week(from: 6)))
        #expect(onTheHour.pillText == "2:00")
        #expect(onTheHour.lineText == "2:00 PM")
        #expect(onTheHour.hiddenHours.contains(14))
        let clear = try #require(line(CalendarTestSupport.at(la, 2026, 12, 7, 14, 30), days: week(from: 6)))
        #expect(clear.hiddenHours.isEmpty)
    }
    /// The rule and its time had covered "+2 more" in today's column.
    @Test @MainActor func aMoreLabelKeepsClearOfTheNowLine() throws {
        let now = try #require(line(CalendarTestSupport.at(la, 2026, 12, 7, 14, 18), days: week(from: 6)))
        #expect(now.mark.contains(now.y) && now.mark.contains(now.y + HaloTokens.Typography.monoMeta.lineHeight))
        let label = CalendarMoreBlockView.labelSpan
        // 1:30 to 2:54 PM at 48 pt an hour: the mark crosses the middle, with more room above it.
        let top: CGFloat = 13.5 * 48
        let mark = (now.mark.lowerBound - top)...(now.mark.upperBound - top)
        #expect(label(67, mark) == 0..<mark.lowerBound)
        #expect(label(96, 10...27) == 27..<96)
        #expect(label(96, nil) == 0..<96)
        #expect(label(96, 200...217) == 0..<96 && label(96, -40 ... -20) == 0..<96)
        #expect(label(24, 6...23) == 0..<24, "no room for a line on either side")
    }
}
