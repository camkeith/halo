import Foundation
import Testing

@testable import HaloUI

@Suite struct DatePickerAccessibilityTests {
    private let us = PickerFixture.calendar()
    private let now = PickerFixture.now
    private typealias F = PickerFixture

    @Test func dayLabelNamesTodaySelectedAndItems() {
        var state = DatePickerState(mode: .date, value: F.date(2026, 12, 7), now: now, calendar: us)
        state.setMarks([F.date(2026, 12, 7, 9), F.date(2026, 12, 9)])
        let grid = state.gridModel
        #expect(grid.accessibilityLabel(for: F.date(2026, 12, 7)) == "Monday, December 7, today, selected, has items")
        #expect(grid.accessibilityLabel(for: F.date(2026, 12, 9)) == "Wednesday, December 9, has items")
        #expect(grid.accessibilityLabel(for: F.date(2026, 12, 10)) == "Thursday, December 10")
        #expect(grid.title == "December 2026")
    }

    @Test func rangePositions() {
        var state = DatePickerState(range: nil, now: now, calendar: us)
        state.beginDrag(at: F.date(2026, 12, 2))
        state.drag(to: F.date(2026, 12, 4))
        state.endDrag()
        let grid = state.gridModel
        #expect(grid.accessibilityLabel(for: F.date(2026, 12, 2)) == "Wednesday, December 2, start of range")
        #expect(grid.accessibilityLabel(for: F.date(2026, 12, 3)) == "Thursday, December 3, in range")
        #expect(grid.accessibilityLabel(for: F.date(2026, 12, 4)) == "Friday, December 4, end of range")
        #expect(grid.accessibilityLabel(for: F.date(2026, 12, 5)) == "Saturday, December 5")
    }

    @Test func selectedCivilDaysLimitTheBandToDatesInsideTheInterval() {
        let friday = F.date(2026, 12, 11)
        let weekend = F.date(2026, 12, 12)
        let outside = F.date(2026, 12, 18)
        let interval = DateInterval(start: friday, end: outside)
        let grid = CalendarGrid.month(containing: friday, calendar: us)
        let partial = MonthGridModel(
            grid: grid, today: now, selection: interval, selectedDays: [F.date(2026, 12, 11, 14), outside],
            selectionEnds: false)
        #expect(partial.position(of: friday) == .inRange)
        #expect(partial.position(of: outside) == nil)
        #expect(partial.accessibilityLabel(for: weekend) == "Saturday, December 12")
        let continuous = MonthGridModel(grid: grid, today: now, selection: interval, selectionEnds: false)
        #expect(continuous.accessibilityLabel(for: weekend) == "Saturday, December 12, in range")
    }

    @Test func typedLineNamesTheInputForItsMode() {
        let date = DatePickerState(mode: .date, value: nil, now: now, calendar: us)
        let range = DatePickerState(range: nil, now: now, calendar: us)
        #expect(date.typedAccessibilityLabel == "Type a date")
        #expect(range.typedAccessibilityLabel == "Type a range")
    }

    @Test func fieldValueAndHint() {
        let value = F.date(2026, 12, 7, 14, 30, in: "America/Los_Angeles")
        #expect(
            DateEntryFormat.accessibilityValue(value, hasTime: true, timeZone: F.losAngeles, calendar: us, now: now)
                == "Today, 2:30 PM, Pacific Standard Time")
        #expect(
            DateEntryFormat.accessibilityValue(nil, hasTime: true, timeZone: F.newYork, calendar: us, now: now)
                == "Add Date")
        #expect(DateEntryFormat.fieldHint == "Opens a calendar.")
    }

    @Test func applyNamesTheValue() {
        var state = DatePickerState(mode: .dateAndTime, value: F.date(2026, 12, 11, 15), now: now, calendar: us)
        #expect(state.applyAccessibilityLabel == "Apply Fri, Dec 11, 3:00 PM")
        state.type("blue moon", at: F.editStart)
        state.settle(at: F.at(1))
        #expect(state.applyAccessibilityLabel == "Apply")
        let range = DatePickerState(range: nil, now: now, calendar: us)
        #expect(range.applyAccessibilityLabel == "Apply Dec 1 to 7")
        let date = DatePickerState(mode: .date, value: F.date(2026, 12, 8), now: now, calendar: us)
        #expect(date.applyAccessibilityLabel == "Apply Tomorrow")
    }

    @Test func stepAndMonthButtons() {
        #expect(DatePickerState.laterLabel == "Later by 5 minutes")
        #expect(DatePickerState.earlierLabel == "Earlier by 5 minutes")
        #expect(DatePickerState.laterHelp == "Later by 5 minutes (Up Arrow)")
        #expect(DatePickerState.earlierHelp == "Earlier by 5 minutes (Down Arrow)")
        #expect(DatePickerState.stepHint == "Hold Shift for an hour.")
        #expect(DatePickerState.previousMonthLabel == "Previous Month")
        #expect(DatePickerState.nextMonthHelp == "Next Month (Page Down)")
        #expect(!DatePickerState.laterLabel.contains("Arrow"))
    }

    @Test func settledPreviewIsAnnouncedOnce() {
        var state = DatePickerState(mode: .dateAndTime, value: F.date(2026, 12, 7, 14, 30), now: now, calendar: us)
        state.type("next fri 3pm", at: F.editStart)
        #expect(state.announcement(at: F.at(0.3)) == nil)
        #expect(state.takeAnnouncement(at: F.at(0.5)) == "Fri, Dec 11, 3:00 PM")
        #expect(state.takeAnnouncement(at: F.at(0.9)) == nil)
    }

    @Test func unreadableTextIsAnnouncedWhenItSettles() {
        var state = DatePickerState(mode: .date, value: F.date(2026, 12, 7), now: now, calendar: us)
        state.type("blue moon", at: F.editStart)
        #expect(state.announcement(at: F.at(0.2)) == nil)
        #expect(state.takeAnnouncement(at: F.at(0.6)) == DatePickerState.unreadableDate)
        var range = DatePickerState(range: nil, now: now, calendar: us)
        range.type("blue moon", at: F.editStart)
        #expect(range.takeAnnouncement(at: F.at(0.5)) == DatePickerState.unreadableRange)
    }

    @Test func submittingUnreadableTextAnnouncesItImmediatelyAndOnlyOncePerEdit() {
        var state = DatePickerState(range: nil, now: now, calendar: us)
        for (index, text) in ["b", "bl", "blue"].enumerated() {
            let time = F.at(Double(index) * 0.1)
            state.type(text, at: time)
            #expect(state.takeAnnouncement(at: time) == nil)
        }
        #expect(state.pressReturn() == .stay)
        #expect(state.takeAnnouncement(at: F.at(0.2)) == DatePickerState.unreadableRange)
        #expect(state.pressReturn() == .stay)
        #expect(state.takeAnnouncement(at: F.at(0.3)) == nil)
        state.settle(at: F.at(1))
        #expect(state.takeAnnouncement(at: F.at(1)) == nil)

        state.type("blue moon", at: F.at(2))
        #expect(state.pressReturn() == .stay)
        #expect(state.takeAnnouncement(at: F.at(2)) == DatePickerState.unreadableRange)
    }

    @Test func noAnnouncementWhileTyping() {
        var state = DatePickerState(mode: .dateAndTime, value: F.date(2026, 12, 7, 14, 30), now: now, calendar: us)
        let edits = ["t", "to", "tom", "tomo", "tomorrow"]
        var announced: [String] = []
        for (index, text) in edits.enumerated() {
            let time = F.at(0.2 * Double(index))
            state.type(text, at: time)
            if let text = state.takeAnnouncement(at: time.advanced(by: .milliseconds(190))) { announced.append(text) }
        }
        #expect(announced.isEmpty)
        if let text = state.takeAnnouncement(at: F.at(0.8 + 0.5)) { announced.append(text) }
        #expect(announced == ["Tomorrow, Tue, Dec 8, 2:30 PM"])
    }

    @Test func debounceIsAFunctionOfEditTimes() {
        let edit = F.at(1)
        #expect(!DatePickerState.announcementDue(lastEdit: nil, announced: nil, at: F.at(5)))
        #expect(!DatePickerState.announcementDue(lastEdit: edit, announced: nil, at: F.at(1.49)))
        #expect(DatePickerState.announcementDue(lastEdit: edit, announced: nil, at: F.at(1.5)))
        #expect(!DatePickerState.announcementDue(lastEdit: edit, announced: edit, at: F.at(3)))
    }

    @Test func timeErrorIsAnnouncedAtOnce() {
        var state = DatePickerState(mode: .dateAndTime, value: F.date(2026, 12, 7, 14, 30), now: now, calendar: us)
        state.timeText = "25:99"
        state.commitTimeText()
        #expect(state.takeAnnouncement(at: F.editStart) == "Type a time like 2:30 PM.")
        #expect(state.takeAnnouncement(at: F.at(1)) == nil)
        #expect(state.pressReturn() == .stay)
        #expect(state.takeAnnouncement(at: F.at(2)) == nil)
        state.timeText = "26:99"
        #expect(state.pressReturn() == .stay)
        #expect(state.takeAnnouncement(at: F.at(3)) == "Type a time like 2:30 PM.")
    }
}
