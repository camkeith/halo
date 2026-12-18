import Foundation
import HaloCore
import Testing

@_spi(DatePickerSnapshots) @testable import HaloUI

@Suite struct DatePickerStateTests {
    private let us = PickerFixture.calendar()
    private let now = PickerFixture.now
    private typealias F = PickerFixture

    private func picker(_ mode: DatePickerState.Mode, _ value: Date?, optional: Bool = false, now: Date? = nil)
        -> DatePickerState
    {
        DatePickerState(mode: mode, value: value, isOptional: optional, now: now ?? self.now, calendar: us)
    }

    // MARK: Days

    #if DEBUG
        @Test func snapshotHoverIgnoresLivePointerEntryAndExit() {
            var state = picker(.date, F.date(2026, 12, 9))
            let seededDay = F.date(2026, 12, 11)
            let pointerDay = F.date(2027, 1, 4)
            state.hoveredDay = seededDay
            state.hoveredChip = .day(.tomorrow)
            state.locksFixtureHover = true

            state.hover(day: pointerDay)
            #expect(state.gridModel.isHovered(seededDay))
            #expect(!state.gridModel.isHovered(pointerDay))
            state.hover(day: nil)
            #expect(state.gridModel.isHovered(seededDay))

            state.hover(chip: .day(.today), inside: true)
            #expect(state.hoveredChip == .day(.tomorrow))
            state.hover(chip: .day(.tomorrow), inside: false)
            #expect(state.hoveredChip == .day(.tomorrow))

            var live = picker(.date, F.date(2026, 12, 9))
            live.hover(day: pointerDay)
            live.hover(chip: .day(.today), inside: true)
            #expect(live.gridModel.isHovered(pointerDay))
            #expect(live.hoveredChip == .day(.today))
            live.hover(day: nil)
            live.hover(chip: .day(.today), inside: false)
            #expect(!live.gridModel.isHovered(pointerDay))
            #expect(live.hoveredChip == nil)
        }
    #endif

    @Test func selectingADayKeepsTheTime() {
        var state = picker(.dateAndTime, F.date(2026, 12, 7, 14, 30))
        #expect(state.select(day: F.date(2026, 12, 11)) == .stay)
        #expect(state.applyValue == .date(F.date(2026, 12, 11, 14, 30)))
        #expect(state.dayChosen)
    }

    @Test func timeKeptAcrossADaylightSavingChange() {
        let start = F.date(2027, 3, 13, 9)
        var clicked = picker(.dateAndTime, start, now: start)
        clicked.select(day: F.date(2027, 3, 14))
        #expect(clicked.applyValue == .date(F.utc("2027-03-14T13:00:00Z")))
        var typed = picker(.dateAndTime, start, now: start)
        typed.type("in 1 day", at: F.editStart)
        #expect(typed.applyValue == .date(F.utc("2027-03-14T13:00:00Z")))
    }

    @Test func dateModeAppliesOnADaySpaceOrChip() {
        var click = picker(.date, F.date(2026, 12, 7))
        #expect(click.select(day: F.date(2026, 12, 11)) == .apply)
        #expect(click.applyValue == .date(F.date(2026, 12, 11)))
        var space = picker(.date, F.date(2026, 12, 7))
        space.move(.right)
        #expect(space.select(day: space.focusedDay) == .apply)
        #expect(space.applyValue == .date(F.date(2026, 12, 8)))
        var chip = picker(.date, F.date(2026, 12, 7))
        #expect(chip.chooseChip(.day(.tomorrow)) == .apply)
        #expect(chip.applyValue == .date(F.date(2026, 12, 8)))
    }

    @Test func dateAndTimeStaysOnADaySpaceOrChipAndAChipKeepsTheTime() {
        var state = picker(.dateAndTime, F.date(2026, 12, 7, 14, 30))
        #expect(state.select(day: F.date(2026, 12, 9)) == .stay)
        #expect(state.select(day: state.focusedDay) == .stay)
        #expect(state.chooseChip(.day(.tomorrow)) == .stay)
        #expect(state.applyValue == .date(F.date(2026, 12, 8, 14, 30)))
        #expect(state.isSelected(.day(.tomorrow)))
        #expect(!state.isSelected(.day(.today)))
        state.chooseChip(.day(.nextMonday))
        #expect(state.applyValue == .date(F.date(2026, 12, 14, 14, 30)))
        state.chooseChip(.day(.inAWeek))
        #expect(state.applyValue == .date(F.date(2026, 12, 14, 14, 30)))
        #expect(state.chips == DatePreset.allCases.map(DatePickerState.Chip.day))
    }

    @Test func rangeEndsAtMidnightAfterADayThatStartedAtOneAM() {
        var calendar = us
        calendar.timeZone = TimeZone(identifier: "America/Sao_Paulo")!
        let now = F.utc("2018-11-04T15:00:00Z")
        let start = F.utc("2018-11-04T03:00:00Z")
        let next = F.utc("2018-11-05T02:00:00Z")
        var state = DatePickerState(range: nil, now: now, calendar: calendar)
        let expected = DatePickerState.Value.range(DateInterval(start: start, end: next))
        #expect(state.select(day: now) == .stay)
        #expect(state.applyValue == expected)
        #expect(state.chooseChip(.range(.today)) == .apply)
        #expect(state.applyValue == expected)
    }

    @Test func rangeGridFollowsTheSystemZoneButKeepsThePendingBounds() throws {
        let instant = F.utc("2026-12-08T05:30:00Z")
        let west = F.calendar("America/Los_Angeles")
        let bounds = F.days((2026, 12, 2), (2026, 12, 8))
        var state = DatePickerState(range: bounds, now: instant, calendar: us)
        #expect(state.isSelected(.range(.last7Days)))
        state.page(by: 1)
        let focus = state.focusedDay
        state.refresh(now: instant, calendar: west)

        #expect(state.today == F.date(2026, 12, 7, in: "America/Los_Angeles"))
        #expect(state.gridModel.title == "January 2027")
        #expect(state.gridModel.calendar.timeZone == west.timeZone)
        #expect(
            west.dateComponents([.year, .month, .day], from: state.focusedDay)
                == us.dateComponents([.year, .month, .day], from: focus))
        #expect(!state.isSelected(.range(.last7Days)))
        #expect(state.applyValue == .range(bounds))
        let first = try #require(state.displayedMonth.days.first?.date)
        state.setMarks([first.addingTimeInterval(1800)])
        #expect(state.marks == [first])
        #expect(west.startOfDay(for: first) == first)
        #expect(state.marksInterval.start == first)
        state.page(by: -1)
        #expect(state.gridModel.position(of: F.date(2026, 12, 1, in: "America/Los_Angeles")) == .start)
        state.type("today", at: F.editStart)
        #expect(state.applyValue == DateRangePreset.today.interval(now: instant, calendar: west).map { .range($0) })
        #expect(state.isSelected(.range(.today)))
    }

    @Test(arguments: [false, true]) func onlyAnExplicitValueZoneStaysPinned(explicit: Bool) {
        let instant = F.utc("2026-12-08T05:30:00Z")
        let west = F.calendar("America/Los_Angeles")
        let value = F.date(2026, 12, 8, 15)
        var state = DatePickerState(
            mode: .dateAndTime, value: value, timeZone: explicit ? us.timeZone : nil, now: instant, calendar: us)
        state.refresh(now: instant, calendar: west)
        #expect(state.timeZone == (explicit ? us.timeZone : west.timeZone))
        #expect(state.timeText == (explicit ? "3:00 PM" : "12:00 PM"))
        #expect(state.applyValue == .date(value))
    }

    @Test func marksStopAtTheActualEndOfTheTrailingGridDay() throws {
        // A Monday-first October grid ends on November 5, when São Paulo skipped midnight.
        let instant = F.utc("2006-10-12T15:00:00Z")
        let calendar = F.calendar("America/Sao_Paulo", firstWeekday: 2)
        let state = DatePickerState(range: nil, now: instant, calendar: calendar)
        let last = try #require(state.displayedMonth.days.last?.date)
        let nextDay = F.utc("2006-11-06T02:00:00Z")
        #expect(last == F.utc("2006-11-05T03:00:00Z"))
        #expect(state.marksInterval.end == nextDay)
        #expect(state.displayedMonth.move(.right, from: last).focus == nextDay)
        let twoDays = DateInterval(start: last, end: F.utc("2006-11-07T02:00:00Z"))
        #expect(DateEntryFormat.dayCount(twoDays, calendar: calendar) == 2)
    }

    @Test(arguments: [0.0, 0.25]) func fractionalEndShowsEveryTouchedDay(overrun: Double) {
        let midnight = F.date(2026, 12, 8)
        let bounds = DateInterval(start: F.date(2026, 12, 7), end: midnight.addingTimeInterval(overrun))
        let state = DatePickerState(range: bounds, now: now, calendar: us)
        #expect(state.applyValue == .range(bounds))
        #expect(state.rangeLine == (overrun == 0 ? "Dec 7 · 1 day" : "Dec 7 to 8 · 2 days"))
        #expect(state.gridModel.position(of: midnight) == (overrun == 0 ? nil : .end))
    }

    @Test func rangeModeAppliesAChipAndStaysOnAClick() {
        var state = DatePickerState(range: nil, now: now, calendar: us)
        #expect(state.select(day: F.date(2026, 12, 2)) == .stay)
        #expect(state.chooseChip(.range(.thisMonth)) == .apply)
        #expect(state.applyValue == .range(F.days((2026, 12, 1), (2026, 12, 31))))
        #expect(state.chips.count == 5)
    }

    // MARK: Keys (D7)

    @Test func arrowsCrossMonthAndYearEnds() {
        var state = picker(.date, F.date(2026, 12, 31))
        state.move(.right)
        #expect(state.focusedDay == F.date(2027, 1, 1))
        #expect(state.displayedMonth.interval.start == F.date(2027, 1, 1))
        state.move(.left)
        #expect(state.focusedDay == F.date(2026, 12, 31))
        #expect(state.displayedMonth.interval.start == F.date(2026, 12, 1))
        state.move(.down)
        #expect(state.focusedDay == F.date(2027, 1, 7))
        state.move(.up)
        state.move(.up)
        #expect(state.focusedDay == F.date(2026, 12, 24))
        #expect(state.displayedMonth.interval.start == F.date(2026, 12, 1))
    }

    @Test func pagingClampsTheDay() {
        var state = picker(.date, F.date(2027, 1, 31))
        state.page(by: 1)
        #expect(state.focusedDay == F.date(2027, 2, 28))
        #expect(state.displayedMonth.interval.start == F.date(2027, 2, 1))
        state.page(by: -1)
        #expect(state.focusedDay == F.date(2027, 1, 28))
        state.page(by: -12)
        #expect(state.displayedMonth.interval.start == F.date(2026, 1, 1))
        #expect(state.applyValue == .date(F.date(2027, 1, 31)))
    }

    @Test func pagingFocusesTheGridCellWhenTheMonthStartsAfterMidnight() {
        let calendar = F.calendar("Africa/Cairo")
        let julySecond = F.utc("2014-07-01T22:00:00Z")
        let augustSecond = F.utc("2014-08-01T21:00:00Z")
        var state = DatePickerState(mode: .date, value: julySecond, now: julySecond, calendar: calendar)

        state.page(by: 1)

        #expect(state.focusedDay == augustSecond)
        #expect(state.gridModel.isFocused(augustSecond))
        #expect(state.select(day: state.focusedDay) == .apply)
        #expect(state.applyValue == .date(augustSecond))
    }

    @Test func todayKeyAndSpace() {
        var state = picker(.dateAndTime, F.date(2027, 3, 10, 9))
        #expect(state.goToToday() == .stay)
        #expect(state.focusedDay == F.date(2026, 12, 7))
        #expect(state.displayedMonth.interval.start == F.date(2026, 12, 1))
        #expect(state.applyValue == .date(F.date(2026, 12, 7, 9)))
        state.move(.right)
        state.select(day: state.focusedDay)
        #expect(state.applyValue == .date(F.date(2026, 12, 8, 9)))
    }

    @Test func todayKeyShowsItsMonthAndStartsANewRange() {
        let opening = F.days((2027, 3, 8), (2027, 3, 10))
        var state = DatePickerState(range: opening, now: now, calendar: us)
        state.select(day: F.date(2027, 3, 12))

        #expect(state.goToToday() == .stay)
        #expect(state.displayedMonth.interval.start == F.date(2026, 12, 1))
        #expect(state.focusedDay == F.date(2026, 12, 7))
        #expect(state.applyValue == .range(F.days((2026, 12, 7), (2026, 12, 7))))

        #expect(state.select(day: F.date(2026, 12, 9)) == .stay)
        #expect(state.applyValue == .range(F.days((2026, 12, 7), (2026, 12, 9))))
    }

    // MARK: Typed line (D10)

    @Test func typedPreviewAndReturn() {
        var state = picker(.dateAndTime, F.date(2026, 12, 7, 14, 30))
        state.type("next fri 3pm", at: F.editStart)
        #expect(state.preview == .resolved("Fri, Dec 11, 3:00 PM"))
        #expect(state.gridModel.position(of: F.date(2026, 12, 11)) == .selected)
        #expect(state.initialValue == F.date(2026, 12, 7, 14, 30))
        #expect(state.pressReturn() == .apply)
        #expect(state.applyValue == .date(F.date(2026, 12, 11, 15)))
    }

    @Test func typedMonthKeepsGridSpaceAndReturnOnThePreviewedDay() {
        let target = F.date(2027, 3, 18)
        var state = picker(.dateAndTime, F.date(2026, 12, 7, 14, 30))
        state.type("Mar 18 2027 3:07pm", at: F.editStart)
        #expect(state.displayedMonth.interval.start == F.date(2027, 3, 1))
        #expect(state.displayedMonth.days.first { state.gridModel.isFocused($0.date) }?.date == target)

        // Down hands focus to the grid without changing its day. Space selects that cell.
        #expect(state.select(day: state.focusedDay) == .stay)
        #expect(state.pressReturn() == .apply)
        #expect(state.applyValue == .date(F.date(2027, 3, 18, 15, 7)))
    }

    @Test func clearingTypedRangeRestoresTheOriginalGridFocus() {
        let opening = F.days((2026, 11, 28), (2026, 12, 7))
        var state = DatePickerState(range: opening, now: now, calendar: us)
        state.move(.right)
        let originalFocus = F.date(2026, 12, 8)
        #expect(state.focusedDay == originalFocus)

        state.type("Mar 18 2027 to Mar 20 2027", at: F.editStart)
        let start = F.date(2027, 3, 18)
        #expect(state.gridModel.position(of: start) == .start)
        #expect(state.gridModel.focusedDay == start)
        state.type("", at: F.at(1))
        #expect(state.gridModel.isFocused(originalFocus))
        #expect(state.displayedMonth.interval.start == F.date(2026, 12, 1))
        #expect(state.pressReturn() == .apply)
        #expect(state.applyValue == .range(opening))
    }

    @Test func emptyLineReturnAppliesTheGrid() {
        var state = picker(.dateAndTime, F.date(2026, 12, 7, 14, 30))
        state.type("tomorrow", at: F.editStart)
        state.type("", at: F.at(1))
        #expect(state.preview == .none)
        #expect(state.applyValue == .date(F.date(2026, 12, 7, 14, 30)))
        #expect(state.pressReturn() == .apply)
    }

    @Test func pendingTextDoesNotFlicker() {
        var state = picker(.dateAndTime, F.date(2026, 12, 7, 14, 30))
        let lastPreview = "Fri, Dec 11, 2:30 PM"
        state.type("fri", at: F.editStart)
        #expect(state.preview == .resolved(lastPreview))
        let edits = ["fri b", "fri bl", "fri blu", "fri blue", "fri blue "]
        for (index, text) in edits.enumerated() {
            let time = F.at(0.1 * Double(index + 1))
            state.type(text, at: time)
            state.settle(at: time)
            #expect(state.preview == .pending(lastResolved: lastPreview))
            #expect(state.isApplyEnabled)
            #expect(state.applyValue == nil)
        }
        state.settle(at: F.at(0.5 + 0.4))
        #expect(state.preview == .pending(lastResolved: lastPreview))
        state.settle(at: F.at(0.5 + 0.5))
        #expect(state.preview == .unreadable(DatePickerState.unreadableDate))
        #expect(!state.isApplyEnabled)
        #expect(state.applyValue == nil)
    }

    @Test func pendingWithNoEarlierPreview() {
        var state = picker(.date, nil, optional: true)
        state.type("blue moon", at: F.editStart)
        #expect(state.preview == .pending(lastResolved: nil))
        state.settle(at: F.at(0.5))
        #expect(state.preview == .unreadable("Halo can't read that as a date. Try “tomorrow 3pm” or “Dec 9”."))
        state.type("blue moons", at: F.at(1))
        #expect(state.preview == .pending(lastResolved: nil))
        state.type("tomorrow", at: F.at(2))
        #expect(state.preview == .resolved("Tomorrow, Tue, Dec 8"))
        #expect(state.isApplyEnabled)
    }

    @Test func oversizedRangePasteDoesNotApplyThePreviousPreview() {
        var state = DatePickerState(range: nil, now: F.now, calendar: F.calendar())
        state.type("Dec 1 to 3", at: F.editStart)
        #expect(state.applyValue == .range(DateInterval(start: F.date(2026, 12, 1), end: F.date(2026, 12, 4))))

        state.type("Dec 1 to 3 " + String(repeating: "to the next paragraph ", count: 1_000), at: F.at(0.1))
        #expect(state.applyValue == nil)
        #expect(state.pressReturn() == .stay)
        #expect(state.preview == .unreadable(state.unreadableMessage))
        #expect(!state.isApplyEnabled)
    }

    @Test(arguments: [false, true])
    func whitespacePasteChecksUTF8LimitBeforeTreatingInputAsBlank(isRange: Bool) throws {
        var state = isRange ? DatePickerState(range: nil, now: F.now, calendar: F.calendar()) : picker(.date, F.now)
        let opening = try #require(state.applyValue)
        let blank = String(repeating: "\u{00a0}", count: 128)
        #expect(blank.utf8.count == 256)
        state.type(blank, at: F.editStart)
        #expect(state.preview == .none)
        #expect(state.pressReturn() == .apply)
        #expect(state.applyValue == opening)

        let phrase = isRange ? "Dec 1 to 3" : "tomorrow"
        state.type(phrase, at: F.at(1))
        let typed = try #require(state.applyValue)
        try #require(typed != opening)
        let oversized = blank + "\t"
        #expect(oversized.utf8.count == 257)
        state.type(oversized, at: F.at(2))
        #expect(state.applyValue == nil)
        #expect(state.pressReturn() == .stay)
        #expect(state.preview == .unreadable(state.unreadableMessage))
        #expect(!state.isApplyEnabled)

        state.type("", at: F.at(3))
        #expect(state.applyValue == opening)
    }

    @Test(arguments: [false, true])
    func editingAfterASettledErrorRestartsThePreviewDebounce(isRange: Bool) throws {
        var state = isRange ? DatePickerState(range: nil, now: F.now, calendar: F.calendar()) : picker(.date, F.now)
        let phrase = isRange ? "last 7 days" : "tomorrow"
        state.type(phrase, at: F.editStart)
        guard case .resolved(let readable) = state.preview else {
            Issue.record("The first phrase must resolve")
            return
        }
        state.type("\(phrase) blue", at: F.at(0.1))
        state.settle(at: F.at(0.6))
        try #require(state.preview == .unreadable(state.unreadableMessage))
        #expect(!state.isApplyEnabled)
        #expect(state.takeAnnouncement(at: F.at(0.6)) == state.unreadableMessage)

        state.type("\(phrase) blue moon", at: F.at(1))
        #expect(state.preview == .pending(lastResolved: readable))
        #expect(state.isApplyEnabled)
        #expect(state.applyValue == nil)

        state.type("\(phrase) blue moons", at: F.at(1.2))
        state.settle(at: F.at(1.5))
        #expect(state.preview == .pending(lastResolved: readable))
        #expect(state.takeAnnouncement(at: F.at(1.5)) == nil)
        #expect(state.applyValue == nil)

        state.settle(at: F.at(1.7))
        #expect(state.preview == .unreadable(state.unreadableMessage))
        #expect(!state.isApplyEnabled)
        #expect(state.takeAnnouncement(at: F.at(1.7)) == state.unreadableMessage)
        #expect(state.pressReturn() == .stay)
        #expect(state.applyValue == nil)
    }

    @Test func returnWithUnreadableTextSettlesAtOnce() {
        var state = picker(.dateAndTime, F.date(2026, 12, 7, 14, 30))
        state.type("blue moon", at: F.editStart)
        #expect(state.pressReturn() == .stay)
        #expect(state.preview == .unreadable(DatePickerState.unreadableDate))
        #expect(!state.isApplyEnabled)
    }

    @Test func unreadableDateBlocksReturnWithAnEditedTime() {
        let initial = F.date(2026, 12, 7, 14, 30)
        var state = picker(.dateAndTime, initial)
        state.type("blue moon", at: F.editStart)
        state.timeText = "4pm"

        #expect(state.pressReturn() == .stay)
        #expect(state.preview == .unreadable(DatePickerState.unreadableDate))
        #expect(!state.isApplyEnabled)
        #expect(state.applyValue == nil)
        #expect(state.typedText == "blue moon")
        #expect(state.timeText == "4pm")
        #expect(state.value == initial)
    }

    @Test func aTypedTimeKeepsTheDay() {
        var state = picker(.dateAndTime, F.date(2026, 12, 11, 14, 30))
        state.type("3pm", at: F.editStart)
        #expect(state.preview == .resolved("Fri, Dec 11, 3:00 PM"))
        #expect(state.applyValue == .date(F.date(2026, 12, 11, 15)))
    }

    @Test func timeOnlyUsesTheRetainedDaysSpringGapRules() {
        let reference = F.date(2027, 3, 13, 23)
        var ordinaryDay = picker(.dateAndTime, F.date(2027, 3, 15, 9), now: reference)
        ordinaryDay.type("2:30am", at: F.editStart)
        #expect(ordinaryDay.preview == .resolved("Mon, Mar 15, 2:30 AM"))
        #expect(ordinaryDay.pressReturn() == .apply)
        #expect(ordinaryDay.applyValue == .date(F.utc("2027-03-15T06:30:00Z")))

        var gapDay = picker(.dateAndTime, nil, optional: true, now: reference)
        gapDay.select(day: F.date(2027, 3, 14))
        gapDay.type("2:30am", at: F.editStart)
        #expect(gapDay.preview == .resolved("Tomorrow, Sun, Mar 14, 3:30 AM"))
        #expect(gapDay.pressReturn() == .apply)
        #expect(gapDay.applyValue == .date(F.utc("2027-03-14T07:30:00Z")))
    }

    @Test func aBareHourOnAnEmptyFieldRollsToTomorrow() {
        var state = picker(.dateAndTime, nil, optional: true)
        state.type("6", at: F.editStart)
        #expect(state.preview == .resolved("Tomorrow, Tue, Dec 8, 6:00 PM"))
        #expect(state.applyValue == .date(F.date(2026, 12, 8, 18)))
    }

    @Test func aBareHourAfterChoosingADayKeepsIt() {
        var state = picker(.dateAndTime, nil, optional: true)
        state.select(day: F.date(2026, 12, 11))
        state.type("6", at: F.editStart)
        #expect(state.preview == .resolved("Fri, Dec 11, 6:00 PM"))
    }

    @Test func aTypedDayKeepsTheTime() {
        var state = picker(.dateAndTime, F.date(2026, 12, 7, 14, 30))
        state.type("tomorrow", at: F.editStart)
        #expect(state.preview == .resolved("Tomorrow, Tue, Dec 8, 2:30 PM"))
        #expect(state.applyAccessibilityLabel == "Apply Tomorrow, 2:30 PM")
        #expect(state.timeText == "2:30 PM")
        #expect(state.pressReturn() == .apply)
        #expect(state.applyValue == .date(F.date(2026, 12, 8, 14, 30)))
    }

    // MARK: Time (D9)

    @Test func timeSteppingSnaps() {
        var state = picker(.dateAndTime, F.date(2026, 12, 7, 14, 32))
        state.stepTime(by: 5)
        #expect(state.applyValue == .date(F.date(2026, 12, 7, 14, 35)))
        #expect(state.timeText == "2:35 PM")
        state.stepTime(by: -5)
        #expect(state.applyValue == .date(F.date(2026, 12, 7, 14, 30)))
        var odd = picker(.dateAndTime, F.date(2026, 12, 7, 14, 32))
        odd.stepTime(by: -5)
        #expect(odd.applyValue == .date(F.date(2026, 12, 7, 14, 30)))
        state.stepTime(by: 60)
        #expect(state.applyValue == .date(F.date(2026, 12, 7, 15, 30)))
        state.stepTime(by: -60)
        #expect(state.applyValue == .date(F.date(2026, 12, 7, 14, 30)))
        var late = picker(.dateAndTime, F.date(2026, 12, 7, 23, 55))
        late.stepTime(by: 5)
        #expect(late.applyValue == .date(F.date(2026, 12, 7, 0, 0)))
    }

    @Test func applyNamesTheEditedTimeBeforeItIsCommitted() {
        var state = picker(.dateAndTime, F.date(2026, 12, 7, 14, 30))
        state.timeText = "3:07 PM"
        #expect(state.applyValue == .date(F.date(2026, 12, 7, 15, 7)))
        #expect(state.applyAccessibilityLabel == "Apply Today, 3:07 PM")
    }

    @Test func typingADayKeepsUncommittedTimeOnTheNewDay() {
        var state = picker(.dateAndTime, F.date(2027, 3, 13, 14, 30))
        state.timeText = "3:07p"
        state.type("Mar 14 2027", at: F.editStart)

        let expected = DatePickerState.Value.date(F.date(2027, 3, 14, 15, 7))
        #expect(state.preview == .resolved("Sun, Mar 14, 2027, 3:07 PM"))
        #expect(state.applyValue == expected)
        #expect(state.pressReturn() == .apply)
        #expect(state.applyValue == expected)
    }

    @Test(arguments: [false, true])
    func typingADayCannotClearAnUnreadableTime(_ blurred: Bool) {
        var state = picker(.dateAndTime, F.date(2026, 12, 7, 14, 30))
        state.timeText = "25:99"
        if blurred { state.commitTimeText() }
        state.type("tomorrow", at: F.editStart)

        #expect(state.timeText == "25:99")
        #expect(state.focusedDay == F.date(2026, 12, 8))
        #expect(state.applyValue == nil)
        #expect(state.pressReturn() == .stay)
        #expect(!state.isApplyEnabled)
        #expect(state.timeError == "Type a time like 2:30 PM.")

        state.type("tomorrow 4pm", at: F.at(1))
        #expect(state.timeError == nil)
        #expect(state.pressReturn() == .apply)
        #expect(state.applyValue == .date(F.date(2026, 12, 8, 16)))
    }

    @Test(arguments: ["typed", "day", "chip"])
    func choosingADayRevalidatesACorrectedTimeOnTheNewDay(_ method: String) {
        let beforeGap = F.date(2027, 3, 13, 1, 30)
        let day = F.date(2027, 3, 14)
        var state = DatePickerState(mode: .dateAndTime, value: beforeGap, now: beforeGap, calendar: us)
        state.timeText = "25:99"
        state.commitTimeText()
        #expect(state.timeError != nil)
        state.timeText = "2:37 AM"

        switch method {
        case "typed": state.type("tomorrow", at: F.editStart)
        case "day": state.select(day: day)
        default: state.chooseChip(.day(.tomorrow))
        }

        let expected = DatePickerState.Value.date(F.date(2027, 3, 14, 3, 37))
        #expect(state.timeError == nil)
        #expect(state.focusedDay == day)
        #expect(state.gridModel.position(of: day) == .selected)
        #expect(state.applyValue == expected)
        #expect(state.applyAccessibilityLabel == "Apply Tomorrow, 3:37 AM")
        if method == "typed" {
            #expect(state.preview == .resolved("Tomorrow, Sun, Mar 14, 3:37 AM"))
        } else {
            #expect(state.timeText == "3:37 AM")
        }
        #expect(state.pressReturn() == .apply)
        #expect(state.applyValue == expected)
    }

    @Test func editingATypedDayDoesNotLoseATimeDraftMatchingTheGapAdjustedTime() {
        let beforeGap = F.date(2027, 3, 13, 2, 30)
        var state = DatePickerState(mode: .dateAndTime, value: beforeGap, now: beforeGap, calendar: us)
        state.timeText = "3:30 AM"
        state.type("Mar 14", at: F.editStart)
        #expect(state.applyValue == .date(F.date(2027, 3, 14, 3, 30)))

        state.type("Mar 15", at: F.at(0.1))
        #expect(state.preview == .resolved("Mon, Mar 15, 3:30 AM"))
        #expect(state.applyValue == .date(F.date(2027, 3, 15, 3, 30)))
    }

    @Test func typedDatePreviewMatchesTheEditedTimeAndReturn() {
        var state = picker(.dateAndTime, F.date(2026, 12, 7, 14, 30))
        state.type("next fri 3pm", at: F.editStart)
        #expect(state.preview == .resolved("Fri, Dec 11, 3:00 PM"))

        state.timeText = "3:07 PM"
        let expected = DatePickerState.Value.date(F.date(2026, 12, 11, 15, 7))
        #expect(state.preview == .resolved("Fri, Dec 11, 3:07 PM"))
        #expect(state.applyAccessibilityLabel == "Apply Fri, Dec 11, 3:07 PM")
        #expect(state.announcement(at: F.at(0.5)) == "Fri, Dec 11, 3:07 PM")
        #expect(state.applyValue == expected)
        #expect(state.pressReturn() == .apply)
        #expect(state.applyValue == expected)
    }

    @Test func invalidTimeHidesTheTypedDateCandidateUntilCorrected() {
        var state = picker(.dateAndTime, F.date(2026, 12, 7, 14, 30))
        state.type("next fri 3pm", at: F.editStart)
        state.timeText = "25:99"
        #expect(state.preview == .none)
        #expect(state.applyAccessibilityLabel == "Apply")
        #expect(state.announcement(at: F.at(0.5)) == nil)
        #expect(state.applyValue == nil)
        #expect(state.pressReturn() == .stay)
        #expect(state.timeError == "Type a time like 2:30 PM.")
        #expect(state.typedText == "next fri 3pm")

        state.timeText = "3:07 PM"
        #expect(state.preview == .resolved("Fri, Dec 11, 3:07 PM"))
        #expect(state.pressReturn() == .apply)
        #expect(state.applyValue == .date(F.date(2026, 12, 11, 15, 7)))
    }

    @Test func steppingUsesTheUncommittedEditRatherThanTheOldTime() {
        var state = picker(.dateAndTime, F.date(2026, 12, 7, 14, 30))
        state.timeText = "3:07 PM"
        state.stepTime(by: 5)
        #expect(state.timeText == "3:10 PM")
        #expect(state.applyValue == .date(F.date(2026, 12, 7, 15, 10)))
    }

    @Test func steppingDoesNotReplaceUnreadableTimeWithAnOldValue() {
        var state = picker(.dateAndTime, F.date(2026, 12, 7, 14, 30))
        state.timeText = "25:99"
        #expect(state.applyValue == nil)
        state.stepTime(by: 5)
        #expect(state.timeText == "25:99")
        #expect(state.timeError != nil)
        #expect(state.pressReturn() == .stay)
    }

    @Test func restoringTheOriginalSpellingAllowsReturnAfterATimeError() {
        let initial = F.date(2026, 12, 7, 14, 30)
        var state = picker(.dateAndTime, initial)
        let originalText = state.timeText
        state.timeText = "25:99"
        state.commitTimeText()
        #expect(!state.isApplyEnabled)
        state.timeText = originalText
        #expect(state.isApplyEnabled)
        #expect(state.pressReturn() == .apply)
        #expect(state.timeError == nil)
        #expect(state.applyValue == .date(initial))
    }

    @Test func typedTimeIsExact() {
        var state = picker(.dateAndTime, F.date(2026, 12, 7, 14, 30))
        state.timeText = "3:07pm"
        state.commitTimeText()
        #expect(state.applyValue == .date(F.date(2026, 12, 7, 15, 7)))
        #expect(state.timeText == "3:07 PM")
        #expect(state.timeError == nil)
    }

    @Test func unreadableTimeTurnsApplyOff() {
        var state = picker(.dateAndTime, F.date(2026, 12, 7, 14, 30))
        state.timeText = "25:99"
        state.commitTimeText()
        #expect(state.timeError == "Type a time like 2:30 PM.")
        #expect(!state.isApplyEnabled)
        #expect(state.applyValue == nil)
        #expect(state.pressReturn() == .stay)
        state.timeText = "noon"
        state.commitTimeText()
        #expect(state.timeError == nil)
        #expect(state.applyValue == .date(F.date(2026, 12, 7, 12)))
        var gb = DatePickerState(
            mode: .dateAndTime, value: F.date(2026, 12, 7, 14, 30), now: now,
            calendar: F.calendar(locale: "en_GB"))
        gb.timeText = "25:99"
        gb.commitTimeText()
        #expect(gb.timeError == "Type a time like 14:30.")
    }

    @Test func leavingTheTimeFieldCannotDiscardAnUnreadableDate() {
        let initial = F.date(2026, 12, 7, 14, 30)
        var state = picker(.dateAndTime, initial)
        state.type("blue moon", at: F.editStart)
        state.timeText = "4pm"

        // The time row commits on blur, before the Apply button handles its click.
        state.commitTimeText()
        #expect(state.pressReturn() == .stay)
        #expect(state.applyValue == nil)
        #expect(state.preview == .unreadable(DatePickerState.unreadableDate))
        #expect(state.typedText == "blue moon")
        #expect(state.timeText == "4pm")
        #expect(state.value == initial)
    }

    @Test func returnCommitsAnEditedTime() {
        var state = picker(.dateAndTime, F.date(2026, 12, 7, 14, 30))
        state.timeText = "4pm"
        #expect(state.pressReturn() == .apply)
        #expect(state.applyValue == .date(F.date(2026, 12, 7, 16)))
    }

    @Test func aNewOptionalValueStartsFromNowRoundedDown() {
        let state = picker(.dateAndTime, nil, optional: true)
        #expect(state.applyValue == .date(DateDefaults.roundedDown(now, calendar: us)))
        #expect(state.applyValue == .date(F.date(2026, 12, 7, 18, 40)))
        #expect(state.timeText == "6:40 PM")
        #expect(state.gridModel.position(of: F.date(2026, 12, 7)) == .selected)
        #expect(!state.showsRemoveDate)
    }

    @Test func removeDate() {
        var state = picker(.dateAndTime, F.date(2026, 12, 11, 14, 30), optional: true)
        #expect(state.showsRemoveDate)
        #expect(state.removeDate() == .apply)
        #expect(state.applyValue == .date(nil))
        var required = picker(.dateAndTime, F.date(2026, 12, 11, 14, 30))
        #expect(!required.showsRemoveDate)
        #expect(required.removeDate() == .stay)
    }

    // MARK: Range (D10)

    @Test func rangeOpensOnTheLastSevenDays() {
        let state = DatePickerState(range: nil, now: now, calendar: us)
        #expect(state.applyValue == .range(F.days((2026, 12, 1), (2026, 12, 7))))
        #expect(state.isSelected(.range(.last7Days)))
        #expect(state.rangeLine == "Dec 1 to 7 · 7 days")
    }

    @Test func rangeSelectionCueShowsBeforeTheFirstDayChoice() {
        let existing = F.days((2026, 12, 1), (2026, 12, 7))
        for range in [nil, existing] {
            var state = DatePickerState(range: range, now: now, calendar: us)
            #expect(state.rangeSelectionCue == "Click the start date, then the end date.")
            state.select(day: F.date(2026, 12, 2))
            #expect(state.rangeSelectionCue == nil)
            state.select(day: F.date(2026, 12, 5))
            #expect(state.rangeSelectionCue == nil)
        }
        let date = picker(.date, nil, optional: true)
        #expect(date.rangeSelectionCue == nil)
    }

    @Test func rangeClicksAreOrdered() {
        var state = DatePickerState(range: nil, now: now, calendar: us)
        state.select(day: F.date(2026, 12, 9))
        #expect(state.applyValue == .range(F.days((2026, 12, 9), (2026, 12, 9))))
        state.select(day: F.date(2026, 12, 1))
        #expect(state.applyValue == .range(F.days((2026, 12, 1), (2026, 12, 9))))
        state.select(day: F.date(2026, 12, 4))
        #expect(state.applyValue == .range(F.days((2026, 12, 4), (2026, 12, 4))))
        state.select(day: F.date(2026, 12, 6), extending: true)
        #expect(state.applyValue == .range(F.days((2026, 12, 4), (2026, 12, 6))))
        state.select(day: F.date(2026, 12, 2), extending: true)
        #expect(state.applyValue == .range(F.days((2026, 12, 2), (2026, 12, 4))))
    }

    @Test func rangeDrag() {
        var state = DatePickerState(range: nil, now: now, calendar: us)
        state.beginDrag(at: F.date(2026, 12, 2))
        state.drag(to: F.date(2026, 12, 4))
        state.drag(to: F.date(2026, 12, 5))
        state.endDrag()
        #expect(state.rangeLine == "Dec 2 to 5 · 4 days")
        #expect(state.applyValue == .range(DateInterval(start: F.date(2026, 12, 2), end: F.date(2026, 12, 6))))
        #expect(state.gridModel.position(of: F.date(2026, 12, 2)) == .start)
        #expect(state.gridModel.position(of: F.date(2026, 12, 3)) == .inRange)
        #expect(state.gridModel.position(of: F.date(2026, 12, 5)) == .end)
        #expect(state.pressReturn() == .apply)
    }

    @Test(arguments: [false, true])
    func selectingATrailingRangeDayPagesFromItsMonth(drag: Bool) throws {
        var state = DatePickerState(range: nil, now: now, calendar: us)
        let december = F.date(2026, 12, 1)
        let january = F.date(2027, 1, 1)
        let february = F.date(2027, 2, 1)
        let cell = try #require(state.displayedMonth.days.first { $0.date == january && !$0.isInPeriod })
        let anchor = drag ? F.date(2026, 12, 31) : january
        let selection = DateInterval(start: anchor, end: F.date(2027, 1, 2))

        if drag {
            state.beginDrag(at: anchor)
            state.drag(to: cell.date)
            #expect(state.displayedMonth.interval.start == december)
            #expect(state.range == selection)
            state.endDrag()
        } else {
            #expect(state.select(day: cell.date) == .stay)
        }

        #expect(state.focusedDay == january)
        #expect(state.displayedMonth.interval.start == january)
        state.page(by: 1)
        #expect(state.focusedDay == february)
        #expect(state.displayedMonth.interval.start == february)
        #expect(state.anchor == anchor)
        #expect(state.applyValue == .range(selection))
    }

    @Test func shiftArrowsExtendFromTheAnchor() {
        var state = DatePickerState(range: nil, now: now, calendar: us)
        state.select(day: F.date(2026, 12, 3))
        state.extend(.right)
        state.extend(.right)
        #expect(state.applyValue == .range(F.days((2026, 12, 3), (2026, 12, 5))))
        state.extend(.up)
        #expect(state.applyValue == .range(F.days((2026, 11, 28), (2026, 12, 3))))
    }

    @Test func pagingKeepsTheAnchorAcrossMonths() {
        var state = DatePickerState(range: nil, now: now, calendar: us)
        state.page(by: -1)
        state.select(day: F.date(2026, 11, 28))
        state.page(by: 1)
        #expect(state.anchor == F.date(2026, 11, 28))
        state.select(day: F.date(2026, 12, 3), extending: true)
        #expect(state.applyValue == .range(F.days((2026, 11, 28), (2026, 12, 3))))
        #expect(state.displayedMonth.interval.start == F.date(2026, 12, 1))
        // November 29 and 30 lead December's Sunday-first grid and carry the band.
        #expect(state.gridModel.isInBand(F.date(2026, 11, 29)))
        #expect(state.gridModel.isInBand(F.date(2026, 11, 30)))
    }

    @Test func typedRangeLooksBackForTheLens() {
        var state = DatePickerState(range: nil, now: now, calendar: us)
        state.type("March", at: F.editStart)
        #expect(state.applyValue == .range(F.days((2026, 3, 1), (2026, 3, 31))))
        #expect(state.displayedMonth.interval.start == F.date(2026, 3, 1))
        state.type("blue moon", at: F.at(1))
        state.settle(at: F.at(2))
        #expect(state.preview == .unreadable(DatePickerState.unreadableRange))
        #expect(!state.isApplyEnabled)
    }

    // MARK: Live updates and the grid model (D6)

    @Test func refreshMovesTodayAndKeepsTheValueAndMonth() {
        var state = picker(.dateAndTime, F.date(2026, 12, 8, 14, 30))
        state.page(by: 1)
        #expect(state.isSelected(.day(.tomorrow)))
        let midnight = F.date(2026, 12, 8, 0, 1)
        state.refresh(now: midnight, calendar: us)
        #expect(state.today == F.date(2026, 12, 8))
        #expect(state.gridModel.isToday(F.date(2026, 12, 8)))
        #expect(state.isSelected(.day(.today)))
        #expect(!state.isSelected(.day(.tomorrow)))
        #expect(state.applyValue == .date(F.date(2026, 12, 8, 14, 30)))
        #expect(state.displayedMonth.interval.start == F.date(2027, 1, 1))
    }

    @Test(arguments: ["3:07pm", "25:99"])
    func liveRefreshKeepsUncommittedTimeText(_ text: String) {
        let initial = F.date(2026, 12, 7, 14, 30)
        var state = picker(.dateAndTime, initial)
        state.timeText = text

        // The presenter refreshes after SwiftUI updates the anchor, including during a time edit.
        state.refresh(now: now, calendar: us)
        state.refresh(now: F.date(2026, 12, 8), calendar: F.calendar(locale: "en_GB"))
        #expect(state.timeText == text)
        #expect(state.value == initial)

        if text == "3:07pm" {
            #expect(state.pressReturn() == .apply)
            #expect(state.applyValue == .date(F.date(2026, 12, 7, 15, 7)))
            #expect(state.timeText == "15:07")
        } else {
            #expect(state.pressReturn() == .stay)
            #expect(state.applyValue == nil)
            #expect(state.timeError == "Type a time like 14:30.")
        }
    }

    @Test func liveRefreshReformatsAnUneditedTimeForTheNewHourCycle() {
        var state = picker(.dateAndTime, F.date(2026, 12, 7, 14, 30))
        #expect(state.timeText == "2:30 PM")
        state.refresh(now: now, calendar: F.calendar(locale: "en_GB"))
        #expect(state.timeText == "14:30")
        #expect(state.pressReturn() == .apply)
        #expect(state.applyValue == .date(F.date(2026, 12, 7, 14, 30)))
    }

    @Test func refreshAfterPagingKeepsTheBrowsedMonthForATypedRange() {
        var state = DatePickerState(range: nil, now: now, calendar: us)
        state.type("March", at: F.editStart)
        #expect(state.displayedMonth.interval.start == F.date(2026, 3, 1))
        state.page(by: 1)
        let aprilGrid = state.marksInterval
        #expect(state.displayedMonth.interval.start == F.date(2026, 4, 1))

        // The presenter refreshes after paging before asking for the new month's marks.
        state.refresh(now: F.date(2026, 12, 8), calendar: us)
        #expect(state.displayedMonth.interval.start == F.date(2026, 4, 1))
        #expect(state.marksInterval == aprilGrid)
        #expect(state.applyValue == .range(F.days((2026, 3, 1), (2026, 3, 31))))
    }

    @Test func midnightDoesNotChangeTheTypedLensRangeUntilAnotherEdit() {
        var state = DatePickerState(range: nil, now: now, calendar: us)
        let selected = F.days((2026, 12, 1), (2026, 12, 7))
        state.type("last 7 days", at: F.editStart)
        #expect(state.applyValue == .range(selected))

        let midnight = F.date(2026, 12, 8, 0, 1)
        state.refresh(now: midnight, calendar: us)
        #expect(state.today == F.date(2026, 12, 8))
        #expect(!state.isSelected(.range(.last7Days)))
        #expect(state.preview == .resolved("Dec 1 to 7 · 7 days"))
        #expect(state.announcement(at: F.at(1)) == "Dec 1 to 7 · 7 days")
        #expect(state.pressReturn() == .apply)
        #expect(state.applyValue == .range(selected))

        state.type("last 7 days ", at: F.at(1))
        #expect(state.applyValue == .range(F.days((2026, 12, 2), (2026, 12, 8))))
    }

    @Test func midnightKeepsTheTypedDateButUpdatesItsPreviewWording() {
        var state = picker(.date, F.date(2026, 12, 7))
        state.type("tomorrow", at: F.editStart)
        #expect(state.preview == .resolved("Tomorrow, Tue, Dec 8"))

        let midnight = F.date(2026, 12, 8, 0, 1)
        state.refresh(now: midnight, calendar: us)
        #expect(state.preview == .resolved("Today, Tue, Dec 8"))
        #expect(state.applyValue == .date(F.date(2026, 12, 8)))
    }

    @Test func marksIntervalFollowsTheShownGrid() {
        var state = picker(.date, F.date(2026, 12, 7))
        #expect(state.marksInterval == DateInterval(start: F.date(2026, 11, 29), end: F.date(2027, 1, 10)))
        state.page(by: -1)
        #expect(state.marksInterval == DateInterval(start: F.date(2026, 11, 1), end: F.date(2026, 12, 13)))
        state.setMarks([F.date(2026, 11, 3, 15), F.date(2026, 11, 20)])
        #expect(state.gridModel.marks == [F.date(2026, 11, 3), F.date(2026, 11, 20)])
        #expect(state.gridModel.isMarked(F.date(2026, 11, 3)))
    }

    @Test func flagsReachTheGridModel() {
        var state = picker(.date, F.date(2026, 12, 7))
        #expect(!state.gridModel.increaseContrast)
        state.increaseContrast = true
        state.reduceMotion = true
        state.hoveredDay = F.date(2026, 12, 9)
        #expect(state.gridModel.increaseContrast)
        #expect(state.gridModel.reduceMotion)
        #expect(state.gridModel.todayRingWidth == 2)
        #expect(state.gridModel.isHovered(F.date(2026, 12, 9)))
    }
}
