import AppKit
import HaloCore
import HaloUI
import SwiftUI
import Testing

@testable import Halo

@MainActor @Suite(.serialized) struct OverflowPopoverTests {
    @Test func monthMoreOpensAChildPopoverWithoutLeavingMonth() async throws {
        let day = FakeCalendar.date(9)
        let events = [
            CalendarModelHarness.event("late", title: "Late review", day: 9, hour: 15),
            FakeCalendar.event(
                FakeCalendar.fields("all", title: "Away", start: day, end: FakeCalendar.date(10), allDay: true)),
            CalendarModelHarness.event("early", title: "Early review", day: 9, hour: 9),
            CalendarModelHarness.event("mid", title: "Midday review", day: 9, hour: 12),
            CalendarModelHarness.event("neighbor", title: "Neighbor", day: 10, hour: 9),
        ]
        let harness = CalendarModelHarness(events: events)
        try #require(await harness.drawn(["late", "all", "early", "mid", "neighbor"]))
        harness.setAccessibility(reduceMotion: true)
        let defaults = try #require(UserDefaults(suiteName: "OverflowPopoverTests.\(UUID())"))
        let section = CalendarSection(
            model: harness.model, settingsStore: CalendarSettingsStore(defaults: defaults),
            clock: FakeCalendarClock(now: day), router: CalendarFixtureRouter(),
            datePicker: SystemCalendarDatePickerProvider())
        section.openMonth(day)
        let month = harness.model.period
        let cell = CGSize(width: 100, height: 60)
        let layout = CalendarMonthGrid.layout(
            month: month.interval.start, occurrences: Array(harness.model.occurrences.values),
            settings: section.settings, calendar: section.calendar, today: day, cellSize: cell)
        let row = try #require(layout.rows.firstIndex { $0.contains { $0.date == day } })
        let column = try #require(layout.rows[row].firstIndex { $0.date == day })
        let busy = layout.rows[row][column]
        try #require(busy.moreLabel != nil)
        #expect(busy.orderedKeys.map(\.itemID) == ["all", "early", "mid", "late"])
        #expect(busy.pills.count < busy.orderedKeys.count)
        let window = NSWindow(
            contentRect: NSRect(x: 160, y: 200, width: 700, height: 384), styleMask: [.titled], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: CalendarMonthView(section: section))
        window.contentView = host
        window.setContentSize(NSSize(width: 700, height: 384))
        window.orderFront(nil)
        defer {
            section.popovers.dismissMonthOverflow()
            window.close()
        }
        try #require(await eventually { window.isVisible })
        host.layoutSubtreeIfNeeded()
        let pillsHeight = busy.pills.reduce(CGFloat.zero) { $0 + $1.height + 1 }
        let fromTop = 24 + CGFloat(row) * cell.height + 22 + 1 + pillsHeight + 6
        let point = host.convert(
            NSPoint(x: CGFloat(column) * cell.width + 24, y: host.isFlipped ? fromTop : host.bounds.height - fromTop),
            to: nil)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = try #require(
                NSEvent.mouseEvent(
                    with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1,
                    pressure: type == .leftMouseDown ? 1 : 0))
            window.sendEvent(event)
        }
        try #require(
            await eventually {
                harness.model.period != month || window.childWindows?.contains(where: \.isVisible) == true
            }, "The Month overflow control must handle the click.")
        #expect(harness.model.period == month)
        let visibleChild = window.childWindows?.first(where: \.isVisible)
        let child = try #require(visibleChild)
        let clickOnScreen = window.convertPoint(toScreen: point)
        #expect(
            child.frame.insetBy(dx: -24, dy: -24).contains(clickOnScreen), "The popover must meet the clicked cell.")
    }
}
