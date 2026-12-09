import AppKit
import HaloUI
import Testing

@testable import Halo

@MainActor @Suite struct CalendarSidebarTests {
    @Test func calendarCheckboxHidesEventsAndRemembersARenamedIdentifier() async throws {
        _ = NSApplication.shared
        let suite = "CalendarSidebarTests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let first = makeSection(calendarID: "work-original", defaults: defaults)
        let library = LibraryWindowModel(store: nil, defaults: defaults)
        let controller = MainWindowController(model: library, calendar: first)
        let content = try #require(controller.window.contentView)
        defer { first.setWindowVisible(false) }

        content.layoutSubtreeIfNeeded()
        #expect(checkbox(in: content) == nil)
        library.state.select(.section(.calendar))
        first.setVisible(true)
        first.setWindowVisible(true)
        let key = CalendarModelHarness.key("work-event")
        try #require(await eventually { first.model.occurrences[key] != nil })
        #expect(first.hiddenLabel == nil)
        try #require(
            await eventually {
                content.layoutSubtreeIfNeeded()
                return checkbox(in: content) != nil
            }, "Selecting Calendar should expose the Work checkbox without opening a popover.")
        let row = try #require(checkbox(in: content))
        #expect(row.state == .on)
        row.performClick(nil)
        #expect(first.model.occurrences[key] == nil)
        #expect(library.state.destination == .section(.calendar))
        #expect(
            await eventually {
                content.layoutSubtreeIfNeeded()
                return row.state == .off
            })

        let reopened = makeSection(calendarID: "work-after-sync", defaults: defaults)
        reopened.setVisible(true)
        reopened.setWindowVisible(true)
        defer { reopened.setWindowVisible(false) }
        try #require(await eventually { reopened.model.service.calendars.map(\.id) == ["work-after-sync"] })
        #expect(reopened.model.service.hiddenCalendarIDs.contains("work-after-sync"))
        #expect(reopened.model.occurrences[key] == nil)
    }

    @Test func miniMonthFollowsTheWeekStripAndKeepsYearOnDaySelection() async throws {
        _ = NSApplication.shared
        let harness = CalendarSectionHarness { $0.firstWeekday = 2 }
        let section = harness.section
        let library = LibraryWindowModel(store: nil, defaults: harness.defaults)
        let controller = MainWindowController(model: library, calendar: section)
        let content = try #require(controller.window.contentView)
        content.layoutSubtreeIfNeeded()
        #expect(descendant(NSDatePicker.self, in: content) == nil)

        library.state.select(.section(.calendar))
        section.setVisible(true)
        section.setWindowVisible(true)
        defer { section.setWindowVisible(false) }
        try #require(
            await eventually {
                content.layoutSubtreeIfNeeded()
                return descendant(NSDatePicker.self, in: content) != nil
            }, "The Calendar sidebar should mount its mini month.")
        let picker = try #require(descendant(NSDatePicker.self, in: content))
        let initialWeek = CalendarModelHarness.week
        #expect(picker.datePickerMode == .range)
        #expect(picker.dateValue == initialWeek.start)
        #expect(picker.calendar?.firstWeekday == 2)
        try #require(
            await eventually {
                content.layoutSubtreeIfNeeded()
                return descendant(DayStripScrollView.self, in: content)?.configuration.columnWidth ?? 0 > 1
            })
        let strip = try #require(descendant(DayStripScrollView.self, in: content))
        strip.move(byColumns: 1)
        strip.finishSpring()
        try #require(section.model.period.interval.start == FakeCalendar.date(8))
        #expect(
            await eventually {
                content.layoutSubtreeIfNeeded()
                return picker.dateValue == FakeCalendar.date(8)
            })
        #expect(
            section.calendar.isDate(
                picker.dateValue.addingTimeInterval(picker.timeInterval),
                inSameDayAs: FakeCalendar.date(14)))

        section.showView(.year)
        let year = section.model.period
        try #require(year.view == .year)
        try #require(
            await eventually {
                content.layoutSubtreeIfNeeded()
                return picker.dateValue == year.interval.start
            })
        let chosen = FakeCalendar.date(18, month: 1)
        picker.dateValue = chosen
        picker.timeInterval = 0
        #expect(picker.sendAction(picker.action, to: picker.target))
        #expect(section.model.period == year)
        #expect(section.yearDateFocus == chosen)

        library.state.select(.section(.home))
        #expect(
            await eventually {
                content.layoutSubtreeIfNeeded()
                return descendant(NSDatePicker.self, in: content) == nil
            })
    }

    private func descendant<T: NSView>(_ type: T.Type, in view: NSView) -> T? {
        if let found = view as? T { return found }
        return view.subviews.lazy.compactMap { descendant(type, in: $0) }.first
    }

    private func makeSection(calendarID: String, defaults: UserDefaults) -> CalendarSection {
        let database = FakeCalendarDatabase(calendars: [FakeCalendar.calendar(calendarID, title: "Work")])
        let now = FakeCalendar.date(9, 11)
        database.add(FakeCalendar.event(FakeCalendar.fields("work-event", calendar: calendarID, start: now)))
        let service = CalendarService(
            store: CalendarStore(backend: FakeCalendarBackend(database: database)),
            center: NotificationCenter(), workspaceCenter: NotificationCenter())
        let period = CalendarPeriod(view: .week, interval: CalendarModelHarness.week)
        return CalendarSection(
            model: CalendarModel(service: service, period: period),
            settingsStore: CalendarSettingsStore(defaults: defaults), clock: FakeCalendarClock(now: now),
            router: CalendarFixtureRouter(), datePicker: SystemCalendarDatePickerProvider())
    }

    private func checkbox(in view: NSView) -> NSButton? {
        if let button = view as? NSButton, button.title == "Work" { return button }
        return view.subviews.lazy.compactMap { checkbox(in: $0) }.first
    }
}
