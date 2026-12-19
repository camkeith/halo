import AppKit
import Foundation
import HaloCore
import HaloUI
import SwiftUI
import Testing

@testable import Halo

/// Month and Year (add-calendar-views D4): six rows always, two-line pill titles broken at a word, "+N more" counts,
/// day numbers and Year days opening Day, a month title opening Month, the neutral Year shading and
/// the 4 by 3 or 3 by 4 grid. Fake data only.
@MainActor @Suite struct CalendarMonthYearViewTests {
    private let calendar = Calendar.current

    /// Every character 6 pt wide, lines 15 and 14 pt.
    private struct FixedMeasure: EventBlockTextMeasuring {
        func width(of text: String, role: EventBlockTextRole) -> CGFloat { CGFloat(text.count) * 6 }
        func lineHeight(of role: EventBlockTextRole) -> CGFloat { role == .title ? 15 : 14 }
        var glyphWidth: CGFloat { 12 }
    }

    private func occurrence(_ id: String, title: String? = nil, day: Int, hour: Int, month: Int = 12, days: Int = 0)
        -> CalendarOccurrence
    {
        let start = FakeCalendar.date(day, hour, month: month)
        let end = calendar.date(byAdding: .day, value: days, to: start)!.addingTimeInterval(3600)
        return CalendarOccurrence(
            key: OccurrenceKey(itemID: id, instance: .single), occurrenceDate: start, calendarID: "work",
            color: FakeCalendar.blue, title: title ?? id, start: start, end: end)
    }

    private func month(_ month: Date, _ items: [CalendarOccurrence], cell: CGSize = CGSize(width: 120, height: 100))
        -> MonthLayout<OccurrenceKey>
    {
        CalendarMonthGrid.layout(
            month: month, occurrences: items, settings: CalendarSettings(), calendar: calendar,
            today: FakeCalendar.date(9, 11), cellSize: cell, measure: FixedMeasure())
    }

    @Test func monthAlwaysHasSixRows() {
        // February 2026 starts on a Sunday and fills four weeks; December 2026 needs five.
        for start in [FakeCalendar.date(1, month: 2), FakeCalendar.date(1), FakeCalendar.date(1, month: 8)] {
            let layout = month(start, [])
            #expect(layout.rows.count == 6)
            #expect(layout.rows.allSatisfy { $0.count == 7 })
        }
    }

    @Test func monthAndYearUseDisplayDaysForFloatingAndAllDayEvents() throws {
        var fetch = Calendar(identifier: .gregorian)
        fetch.locale = Locale(identifier: "en_US")
        fetch.timeZone = try #require(TimeZone(identifier: "America/Los_Angeles"))
        var display = fetch
        display.timeZone = try #require(TimeZone(identifier: "Europe/London"))
        func date(_ day: Int, _ hour: Int = 0, in calendar: Calendar) throws -> Date {
            let date = calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour))
            return try #require(date)
        }
        let evening = try date(7, 20, in: fetch)
        let events = [
            FakeCalendar.fields("Floating", start: evening, timeZone: nil),
            FakeCalendar.fields("Zoned", start: evening, timeZone: fetch.timeZone),
            FakeCalendar.fields("All day", start: try date(7, in: fetch), end: try date(8, in: fetch), allDay: true),
        ].map {
            CalendarEventMapper.occurrence($0, calendar: nil, participants: nil, notes: nil, fetchZone: fetch.timeZone)
        }
        let december = try date(1, in: display)
        let seventh = try date(7, in: display)
        let eighth = try date(8, in: display)
        let month = CalendarMonthGrid.layout(
            month: december, occurrences: events, settings: CalendarSettings(), calendar: display, today: seventh,
            cellSize: CGSize(width: 200, height: 120), measure: FixedMeasure())
        let first = try #require(month.rows.joined().first { $0.date == seventh })
        let second = try #require(month.rows.joined().first { $0.date == eighth })
        #expect(Set(first.pills.map(\.key)) == [events[0].key, events[2].key])
        #expect(second.pills.map(\.key) == [events[1].key])
        let floatingTime = CalendarTimeText.time(try date(7, 20, in: display), calendar: display)
        #expect(first.pills.first { $0.key == events[0].key }?.time == floatingTime)

        let year = CalendarYearGrid.layout(
            year: december, occurrences: events, settings: CalendarSettings(), calendar: display, today: seventh,
            width: 1200)
        let days = year.months[11].days
        #expect(days.first { $0.date == seventh }?.shade == YearLayout.shade(forCount: 2))
        #expect(days.first { $0.date == eighth }?.shade == YearLayout.shade(forCount: 1))
    }

    @Test func aPillTitleWrapsToTwoLinesAtAWord() throws {
        let title = "Quarterly planning review"
        let event = occurrence("plan", title: title, day: 8, hour: 10)
        func pill(atWidth width: CGFloat) throws -> MonthPill<OccurrenceKey> {
            let layout = month(FakeCalendar.date(1), [event], cell: CGSize(width: width, height: 100))
            let day = try #require(layout.rows.joined().first { calendar.isDate($0.date, inSameDayAs: event.start) })
            return try #require(day.pills.first)
        }
        let wide = try pill(atWidth: 320)
        #expect(wide.titleLines == [title])
        let time = try #require(wide.time)
        let measure = FixedMeasure()
        let chrome = 6 * MonthLayout<OccurrenceKey>.horizontalPadding + MonthLayout<OccurrenceKey>.dotWidth
        let width =
            chrome + measure.width(of: time, role: .time) + measure.width(of: "Quarterly planning", role: .title)
        #expect(try pill(atWidth: width).titleLines == ["Quarterly planning", "review"])
    }

    @Test func moreCountsTheHiddenEvents() throws {
        let items = (0..<10).map { occurrence("e\($0)", day: 8, hour: 8 + $0) }
        let layout = month(FakeCalendar.date(1), items, cell: CGSize(width: 120, height: 90))
        let cell = try #require(
            layout.rows.joined().first { calendar.isDate($0.date, inSameDayAs: FakeCalendar.date(8)) })
        #expect(cell.hiddenCount > 0)
        #expect(cell.pills.count + cell.hiddenCount == 10)
        #expect(cell.moreLabel == "+\(cell.hiddenCount) more")
    }

    @Test func aDayNumberOpensDayOnThatDate() {
        let harness = CalendarSectionHarness()
        harness.section.show(.month, containing: FakeCalendar.date(9))
        #expect(harness.model.model.period.view == .month)
        harness.section.openDay(FakeCalendar.date(15))
        #expect(harness.model.model.period.view == .day)
        #expect(harness.model.model.period.interval.start == FakeCalendar.date(15))
    }

    @Test func yearShadesInFourNeutralStepsNeverACalendarColorOrGold() {
        #expect([0, 1, 2, 3, 4, 5, 9].map(YearLayout.shade(forCount:)) == [0, 1, 1, 2, 2, 3, 3])
        let tokens = (0...3).map(YearLayout.shadeToken)
        #expect(Set(tokens.map(\.light)).count == 4)
        let gold = [HaloTokens.Color.goldInk, HaloTokens.Color.goldWash]
        #expect(tokens.allSatisfy { !gold.contains($0) })
        // A shade is a stone token, never the calendar's color.
        let blue = FakeCalendar.blue.light
        let blueHex =
            UInt32(blue.red * 255) << 16 | UInt32(blue.green * 255) << 8 | UInt32(blue.blue * 255)
        #expect(tokens.allSatisfy { $0.light != blueHex })
        // Counts come from the events, every day an event covers counted.
        let layout = CalendarYearGrid.layout(
            year: FakeCalendar.date(1), occurrences: [occurrence("trip", day: 8, hour: 10, days: 2)],
            settings: CalendarSettings(), calendar: calendar, today: FakeCalendar.date(9), width: 1200)
        let december = layout.months[11].days.filter(\.isInMonth)
        #expect(december.filter { $0.shade == 1 }.map(\.dayNumber) == [8, 9, 10])
    }

    @Test func yearNavigationUsesTheTargetMonthAndDay() {
        let harness = CalendarSectionHarness()
        let section = harness.section
        section.show(.year, containing: FakeCalendar.date(9))
        #expect(harness.model.model.period.view == .year)
        section.openDay(FakeCalendar.date(3, month: 3))
        #expect(harness.model.model.period.view == .day)
        #expect(harness.model.model.period.interval.start == FakeCalendar.date(3, month: 3))
        section.show(.year, containing: FakeCalendar.date(9))
        section.openMonth(FakeCalendar.date(1, month: 6))
        #expect(harness.model.model.period.view == .month)
        #expect(harness.model.model.period.interval.start == FakeCalendar.date(1, month: 6))
    }

    @Test(
        .enabled(if: AXIsProcessTrusted()),
        .disabled(if: ProcessInfo.processInfo.environment["HALO_SKIP_CAPTURE_TESTS"] == "1")
    )
    func mountedYearTitleAndDayOpenTheirOwnDates() async throws {
        let harness = CalendarSectionHarness()
        let section = harness.section
        let june = FakeCalendar.date(1, month: 6)
        section.show(.year, containing: june)
        let size = NSSize(width: 960, height: 640)
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let identifier = UUID().uuidString
        window.setAccessibilityIdentifier(identifier)
        window.contentView = NSHostingView(rootView: CalendarYearView(section: section))
        // Its clicks are posted at screen points, so no other app's window may cover it.
        window.level = .floating
        window.makeKeyAndOrderFront(nil)
        let screen = try #require(NSScreen.screens.first)
        func button(_ label: String) async throws -> AXFrames.Node {
            func node() -> AXFrames.Node? {
                AXFrames.read(windowIdentifier: identifier).first {
                    $0.role == "AXButton" && $0.label == label && !$0.frame.isEmpty
                }
            }
            try #require(await eventually { node() != nil })
            return try #require(node())
        }
        func clickButton(_ label: String) async throws {
            let rect = try await button(label).frame
            let point = window.convertPoint(fromScreen: NSPoint(x: rect.midX, y: screen.frame.maxY - rect.midY))
            // Until a layout pass the scroll view's content takes no clicks (macOS 27.3), though AX lists it.
            window.contentView?.layoutSubtreeIfNeeded()
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = try #require(
                    NSEvent.mouseEvent(
                        with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                        windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1,
                        pressure: type == .leftMouseDown ? 1 : 0))
                NSApp.postEvent(event, atStart: false)
            }
        }
        try await clickButton(june.formatted(.dateTime.month(.wide)))
        try #require(await eventually { section.model.period.view == .month })
        #expect(section.model.period.interval.start == june)
        section.show(.year, containing: june)
        let title = june.formatted(.dateTime.month(.wide))
        let axTitle = try await button(title)
        try #require(AXUIElementPerformAction(axTitle.element, kAXPressAction as CFString) == .success)
        try #require(await eventually { section.model.period.view == .month })
        #expect(section.model.period.interval.start == june)
        for (character, keyCode) in [("\r", UInt16(36)), (" ", UInt16(49))] {
            section.show(.year, containing: june)
            let target = try await button(title)
            let result = AXUIElementSetAttributeValue(target.element, kAXFocusedAttribute as CFString, kCFBooleanTrue)
            try #require(result == .success)
            let event = try #require(
                NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, characters: character,
                    charactersIgnoringModifiers: character, isARepeat: false, keyCode: keyCode))
            NSApp.sendEvent(event)
            let release = try #require(
                NSEvent.keyEvent(
                    with: .keyUp, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, characters: character,
                    charactersIgnoringModifiers: character, isARepeat: false, keyCode: keyCode))
            NSApp.sendEvent(release)
            try #require(await eventually { section.model.period.view == .month })
            #expect(section.model.period.interval.start == june)
        }
        section.show(.year, containing: june)
        let day = FakeCalendar.date(3, month: 6)
        try await clickButton(day.formatted(.dateTime.month(.wide).day()))
        try #require(await eventually { section.model.period.view == .day })
        #expect(section.model.period.interval.start == day)

        section.show(.year, containing: june)
        // A press that leaves the title before its release, and a scroll over it, keep Year (7.4a).
        let titleRect = try await button(june.formatted(.dateTime.month(.wide))).frame
        let inside = window.convertPoint(
            fromScreen: NSPoint(x: titleRect.midX, y: screen.frame.maxY - titleRect.midY))
        let outside = NSPoint(x: inside.x + 2 * titleRect.width, y: inside.y + 80)
        for (type, point) in [
            (NSEvent.EventType.leftMouseDown, inside), (.leftMouseDragged, outside), (.leftMouseUp, outside),
        ] {
            NSApp.postEvent(
                try #require(
                    NSEvent.mouseEvent(
                        with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                        windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1,
                        pressure: type == .leftMouseUp ? 0 : 1)), atStart: false)
        }
        try await Task.sleep(for: .milliseconds(300))
        #expect(section.model.period.view == .year, "A drag off the title opens nothing.")
    }

    @Test func yearIsFourByThreeOrThreeByFourUnder900Points() {
        let wide = YearLayout(year: FakeCalendar.date(1), counts: [:], calendar: calendar, today: Date(), width: 1200)
        #expect(wide.columns == 4 && wide.rows == 3)
        let narrow = YearLayout(year: FakeCalendar.date(1), counts: [:], calendar: calendar, today: Date(), width: 899)
        #expect(narrow.columns == 3 && narrow.rows == 4)
    }

    @Test func monthAndYearDrawInAHostingView() {
        let harness = CalendarSectionHarness()
        harness.section.show(.month, containing: FakeCalendar.date(9))
        let view = NSHostingView(rootView: CalendarSectionView(section: harness.section))
        view.frame = NSRect(x: 0, y: 0, width: 960, height: 640)
        view.layoutSubtreeIfNeeded()
        harness.section.show(.year, containing: FakeCalendar.date(9))
        view.layoutSubtreeIfNeeded()
        #expect(view.fittingSize.width >= 0)
    }
}
