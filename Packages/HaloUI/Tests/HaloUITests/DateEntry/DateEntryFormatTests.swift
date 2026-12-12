import Foundation
import HaloCore
import Testing

@testable import HaloUI

@Suite struct DateEntryFormatTests {
    private let us = PickerFixture.calendar()
    private let gb = PickerFixture.calendar(locale: "en_GB", firstWeekday: 2)
    private let now = PickerFixture.now
    private let ny = PickerFixture.newYork
    private let la = PickerFixture.losAngeles

    @Test func todayWithATimeOnAUSMac() {
        let value = PickerFixture.date(2026, 12, 7, 14, 30)
        #expect(DateEntryFormat.text(value, hasTime: true, timeZone: ny, calendar: us, now: now) == "Today, 2:30 PM")
    }

    @Test func twentyFourHourMac() {
        let value = PickerFixture.date(2026, 12, 7, 14, 30)
        #expect(DateEntryFormat.text(value, hasTime: true, timeZone: ny, calendar: gb, now: now) == "Today, 14:30")
        let h23 = PickerFixture.calendar(locale: "en_US@hours=h23")
        #expect(DateEntryFormat.text(value, hasTime: true, timeZone: ny, calendar: h23, now: now) == "Today, 14:30")
    }

    @Test func relativeWords() {
        let tomorrow = PickerFixture.date(2026, 12, 8, 9)
        let yesterday = PickerFixture.date(2026, 12, 6)
        #expect(
            DateEntryFormat.text(tomorrow, hasTime: true, timeZone: ny, calendar: us, now: now) == "Tomorrow, 9:00 AM")
        #expect(DateEntryFormat.text(yesterday, hasTime: false, timeZone: ny, calendar: us, now: now) == "Yesterday")
        #expect(DateEntryFormat.text(tomorrow, hasTime: false, timeZone: ny, calendar: us, now: now) == "Tomorrow")
    }

    @Test func relativeWordsCountCivilDaysAfterASkippedMidnight() {
        let zone = "America/Sao_Paulo"
        let calendar = PickerFixture.calendar(zone)
        let sunday = PickerFixture.date(2018, 11, 4, 12, in: zone)
        let monday = PickerFixture.date(2018, 11, 5, 12, in: zone)
        let tuesday = PickerFixture.date(2018, 11, 6, 12, in: zone)

        #expect(
            DateEntryFormat.previewText(
                monday, hasTime: false, timeZone: calendar.timeZone, calendar: calendar, now: sunday)
                == "Tomorrow, Mon, Nov 5")
        #expect(
            DateEntryFormat.text(sunday, hasTime: false, timeZone: calendar.timeZone, calendar: calendar, now: monday)
                == "Yesterday")
        #expect(
            DateEntryFormat.text(tuesday, hasTime: false, timeZone: calendar.timeZone, calendar: calendar, now: sunday)
                == "Tue, Nov 6")
    }

    @Test func anotherYear() {
        let value = PickerFixture.date(2025, 12, 4)
        #expect(DateEntryFormat.text(value, hasTime: false, timeZone: ny, calendar: us, now: now) == "Thu, Dec 4, 2025")
        let thisYear = PickerFixture.date(2026, 12, 9)
        #expect(DateEntryFormat.text(thisYear, hasTime: false, timeZone: ny, calendar: us, now: now) == "Wed, Dec 9")
    }

    @Test func sameWordingInThePreview() {
        let value = PickerFixture.date(2026, 12, 11, 15)
        let field = DateEntryFormat.text(value, hasTime: true, timeZone: ny, calendar: us, now: now)
        let preview = DateEntryFormat.previewText(value, hasTime: true, timeZone: ny, calendar: us, now: now)
        #expect(field == "Fri, Dec 11, 3:00 PM")
        #expect(preview == field)
        let past = PickerFixture.date(2025, 12, 4)
        #expect(
            DateEntryFormat.previewText(past, hasTime: false, timeZone: ny, calendar: us, now: now)
                == DateEntryFormat.text(past, hasTime: false, timeZone: ny, calendar: us, now: now))
    }

    @Test func previewSpellsTheDayAfterARelativeWord() {
        let value = PickerFixture.date(2026, 12, 8, 18)
        #expect(
            DateEntryFormat.previewText(value, hasTime: true, timeZone: ny, calendar: us, now: now)
                == "Tomorrow, Tue, Dec 8, 6:00 PM")
        #expect(DateEntryFormat.text(value, hasTime: true, timeZone: ny, calendar: us, now: now) == "Tomorrow, 6:00 PM")
        #expect(
            DateEntryFormat.previewText(value, hasTime: false, timeZone: ny, calendar: us, now: now)
                == "Tomorrow, Tue, Dec 8")
    }

    @Test func differentTimeZone() {
        let value = PickerFixture.date(2026, 12, 7, 11, 30, in: "America/Los_Angeles")
        #expect(
            DateEntryFormat.text(value, hasTime: true, timeZone: la, calendar: us, now: now) == "Today, 11:30 AM PST")
        #expect(
            DateEntryFormat.accessibilityValue(value, hasTime: true, timeZone: la, calendar: us, now: now)
                == "Today, 11:30 AM, Pacific Standard Time")
    }

    @Test func summerValueFollowsDaylightSaving() {
        let value = PickerFixture.date(2027, 7, 14, 11, 30, in: "America/Los_Angeles")
        let text = DateEntryFormat.text(value, hasTime: true, timeZone: la, calendar: us, now: now)
        #expect(text == "Wed, Jul 14, 2027, 11:30 AM PDT")
        let spoken = DateEntryFormat.accessibilityValue(value, hasTime: true, timeZone: la, calendar: us, now: now)
        #expect(spoken.hasSuffix(", Pacific Daylight Time"))
        #expect(DateEntryFormat.text(value, hasTime: true, timeZone: la, calendar: gb, now: now).hasSuffix(" GMT-7"))
        let winter = PickerFixture.date(2026, 12, 9, 11, 30, in: "America/Los_Angeles")
        #expect(DateEntryFormat.text(winter, hasTime: true, timeZone: la, calendar: gb, now: now).hasSuffix(" GMT-8"))
    }

    @Test func sameTimeZoneShowsNoName() {
        let value = PickerFixture.date(2026, 12, 7, 11, 30)
        let text = DateEntryFormat.text(value, hasTime: true, timeZone: ny, calendar: us, now: now)
        #expect(text == "Today, 11:30 AM")
        #expect(DateEntryFormat.accessibilityValue(value, hasTime: true, timeZone: ny, calendar: us, now: now) == text)
    }

    @Test func emptyValueReadsThePlaceholder() {
        #expect(
            DateEntryFormat.accessibilityValue(nil, hasTime: true, timeZone: ny, calendar: us, now: now) == "Add Date")
        #expect(
            DateEntryFormat.accessibilityValue(
                nil, hasTime: false, timeZone: ny, calendar: us, now: now, placeholder: "Due date") == "Due date")
        #expect(DateEntryFormat.fieldHint == "Opens a calendar.")
    }

    @Test func timeTextAndExampleFollowTheHourCycle() {
        let value = PickerFixture.date(2026, 12, 7, 14, 30)
        #expect(DateEntryFormat.timeText(value, timeZone: ny, calendar: us) == "2:30 PM")
        #expect(DateEntryFormat.timeText(value, timeZone: ny, calendar: gb) == "14:30")
        #expect(DateEntryFormat.timeExample(calendar: us) == "2:30 PM")
        #expect(DateEntryFormat.timeExample(calendar: gb) == "14:30")
    }

    @Test(arguments: ["en-GB-u-nu-arab", "en-US-u-nu-arab", "en-US-u-nu-deva", "fa_IR"])
    func timeErrorExampleWithLocalizedDigitsCanBeTypedBack(_ locale: String) {
        let calendar = PickerFixture.calendar(locale: locale)
        let example = DateEntryFormat.timeExample(calendar: calendar)
        #expect(example.contains { !$0.isASCII && $0.isNumber })
        #expect(DateResolver(calendar: calendar).resolveTime(example) == TimeOfDay(hour: 14, minute: 30))
    }

    @Test func rangeInOneMonth() {
        let range = PickerFixture.days((2026, 12, 1), (2026, 12, 7))
        #expect(DateEntryFormat.rangeText(range, calendar: us, now: now) == "Dec 1 to 7 · 7 days")
        #expect(DateEntryFormat.rangeText(range, calendar: gb, now: now) == "1 to 7 Dec · 7 days")
        let one = PickerFixture.days((2026, 12, 7), (2026, 12, 7))
        #expect(DateEntryFormat.rangeText(one, calendar: us, now: now) == "Dec 7 · 1 day")
    }

    @Test func rangeAcrossMonths() {
        let range = PickerFixture.days((2026, 11, 28), (2026, 12, 3))
        #expect(DateEntryFormat.rangeText(range, calendar: us, now: now) == "Nov 28 to Dec 3 · 6 days")
        #expect(DateEntryFormat.rangeText(range, calendar: gb, now: now) == "28 Nov to 3 Dec · 6 days")
        let lastYear = PickerFixture.days((2025, 3, 1), (2025, 3, 31))
        #expect(DateEntryFormat.rangeText(lastYear, calendar: us, now: now) == "Mar 1 to 31, 2025 · 31 days")
    }

    @Test func rangeAcrossYears() {
        let range = PickerFixture.days((2026, 12, 30), (2027, 1, 2))
        #expect(DateEntryFormat.rangeText(range, calendar: us, now: now) == "Dec 30, 2026 to Jan 2, 2027 · 4 days")
    }

    @Test func rangeOverADaylightSavingChangeCountsDays() {
        let range = PickerFixture.days((2027, 3, 13), (2027, 3, 15))
        #expect(DateEntryFormat.dayCount(range, calendar: us) == 3)
    }
}
