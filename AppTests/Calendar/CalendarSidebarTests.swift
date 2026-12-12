import AppKit
import HaloUI
import SwiftUI
import Testing

@testable import Halo

@MainActor @Suite(.serialized) struct CalendarSidebarTests {
    @Test(arguments: [false, true])
    func showCalendarListRevealsTheSidebar(fromPopover: Bool) async throws {
        _ = NSApplication.shared
        let harness = CalendarSectionHarness(events: [CalendarModelHarness.event("work-event", day: 9, hour: 14)])
        let section = harness.section
        harness.model.setAccessibility(reduceMotion: true)
        let library = LibraryWindowModel(store: nil, defaults: harness.defaults)
        let controller = MainWindowController(model: library, calendar: section)
        let window = controller.window
        window.setFrameAutosaveName("")
        library.state.select(.section(.calendar))
        library.columnVisibility = .detailOnly
        window.orderFront(nil)
        section.setWindowVisible(true)
        defer {
            section.dismissHiddenList()
            window.close()
        }
        let content = try #require(window.contentView)
        try #require(await harness.model.drawn(["work-event"]))
        let work = try #require(section.model.service.calendars.first)
        CalendarVisibility.click(work, .plain, in: section)
        try #require(
            await eventually {
                content.layoutSubtreeIfNeeded()
                return self.checkbox(in: content)?.visibleRect.isEmpty != false
            })
        let previousFlash = section.calendarListFlashID

        if fromPopover {
            try #require(await eventually { section.activateHiddenList != nil })
            try #require(
                await eventually {
                    content.layoutSubtreeIfNeeded()
                    section.showHiddenList()
                    return window.childWindows?.contains(where: \.isVisible) == true
                })
            let childContent = try #require(window.childWindows?.first(where: \.isVisible)?.contentView)
            try #require(
                await eventually {
                    childContent.layoutSubtreeIfNeeded()
                    return self.button("Show Calendar List", in: childContent) != nil
                }, "The hidden calendars popover must offer Show Calendar List.")
            let reveal = try #require(button("Show Calendar List", in: childContent))
            reveal.performClick(nil)
        } else {
            let view = MainMenu.viewMenu(controller: { controller })
            let reveal = try #require(
                view.items.first { $0.title == "Show Calendar List" }, "The View menu must offer Show Calendar List.")
            view.delegate?.menuNeedsUpdate?(view)
            #expect(!reveal.isHidden)
            #expect((reveal.target as? NSMenuItemValidation)?.validateMenuItem(reveal) == true)
            let action = try #require(reveal.action)
            #expect(NSApp.sendAction(action, to: reveal.target, from: reveal))
        }

        #expect(section.hiddenCalendarCount == 1)
        #expect(await eventually { window.childWindows?.contains(where: \.isVisible) != true })
        #expect(
            await eventually {
                content.layoutSubtreeIfNeeded()
                guard let row = self.checkbox(in: content) else { return false }
                return !row.visibleRect.isEmpty && row.state == .off
            })
        #expect(library.columnVisibility == .all)
        #expect(await eventually { section.calendarListFlashID == previousFlash + 1 })
        #expect(!section.beginCalendarListFlash(for: section.calendarListRevealID))
    }

    private func button(_ title: String, in view: NSView) -> NSButton? {
        if let button = view as? NSButton, button.title == title { return button }
        return view.subviews.lazy.compactMap { self.button(title, in: $0) }.first
    }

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

    @Test func hidingAndSoloingSameTitleCalendarsFollowExactIDsBeforeResyncFallback() async throws {
        _ = NSApplication.shared
        let suite = "CalendarSidebarTests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let first = FakeCalendar.calendar("a-original", title: "Work")
        let second = FakeCalendar.calendar("b-shown", title: "Work")
        let replacement = FakeCalendar.calendar("c-replacement", title: "Work")
        let now = FakeCalendar.date(9, 11)
        let database = FakeCalendarDatabase(calendars: [first, second])
        let backend = FakeCalendarBackend(database: database)
        let firstKey = CalendarModelHarness.key("first-event")
        let secondKey = CalendarModelHarness.key("second-event")
        database.add(
            FakeCalendar.event(FakeCalendar.fields("first-event", calendar: first.id, start: now)),
            FakeCalendar.event(FakeCalendar.fields("second-event", calendar: second.id, start: now)))
        let section = makeSection(backend: backend, defaults: defaults)
        let library = LibraryWindowModel(store: nil, defaults: defaults)
        let controller = MainWindowController(model: library, calendar: section)
        let content = try #require(controller.window.contentView)
        library.state.select(.section(.calendar))
        section.setVisible(true)
        section.setWindowVisible(true)
        defer { section.setWindowVisible(false) }
        try #require(await eventually { section.model.occurrences.count == 2 })
        try #require(
            await eventually {
                content.layoutSubtreeIfNeeded()
                return checkboxes(in: content).count == 2
            })
        let rows = checkboxes(in: content).sorted { lhs, rhs in
            lhs.convert(lhs.bounds, to: nil).midY > rhs.convert(rhs.bounds, to: nil).midY
        }

        rows[0].performClick(nil)
        #expect(section.model.occurrences[firstKey] == nil)
        #expect(section.model.occurrences[secondKey] != nil)
        #expect(section.hiddenCalendarCount == 1)
        #expect(
            await eventually {
                content.layoutSubtreeIfNeeded()
                return rows.map(\.state) == [.off, .on]
            })
        #expect(section.hiddenRowsToShow?.calendarIDs == [first.id])

        rows[0].performClick(nil)
        try #require(await eventually { section.model.occurrences.count == 2 })
        let solo = try #require(section.model.service.calendars.first { $0.id == second.id })
        CalendarVisibility.click(solo, .only, in: section)
        #expect(section.model.service.hiddenCalendarIDs == [first.id])
        #expect(section.model.occurrences[secondKey] != nil)
        #expect(
            await eventually {
                content.layoutSubtreeIfNeeded()
                return rows.map(\.state) == [.off, .on]
            })

        // Both same-source/title candidates remain visible when no exact ID can break the tie.
        database.state.withLock { $0.calendars = [second, replacement] }
        database.update(itemID: "first-event") { $0.fields.calendarID = replacement.id }
        backend.postChange()
        try #require(await eventually { section.model.service.calendars.contains { $0.id == replacement.id } })
        #expect(section.hiddenCalendarCount == 0)
        #expect(section.model.occurrences.count == 2)

        // A later catalog update leaves exactly one valid fallback, without hiding the soloed calendar.
        let renamedSecond = FakeCalendar.calendar(second.id, title: "Personal")
        database.state.withLock { $0.calendars = [renamedSecond, replacement] }
        backend.postChange()
        try #require(await eventually { section.model.service.calendars.contains { $0.title == "Personal" } })
        #expect(section.model.service.hiddenCalendarIDs == [replacement.id])
        #expect(section.model.occurrences[firstKey] == nil)
        #expect(section.model.occurrences[secondKey] != nil)
        #expect(
            await eventually {
                content.layoutSubtreeIfNeeded()
                return checkboxes(in: content).map(\.state) == [.off]
            })
        let syncedRow = try #require(checkbox(in: content))
        syncedRow.performClick(nil)
        #expect(await eventually { section.model.occurrences.count == 2 })
        #expect(section.model.hiddenCalendars.isEmpty)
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
        return makeSection(backend: FakeCalendarBackend(database: database), defaults: defaults)
    }

    private func makeSection(backend: FakeCalendarBackend, defaults: UserDefaults) -> CalendarSection {
        let service = CalendarService(
            store: CalendarStore(backend: backend),
            center: NotificationCenter(), workspaceCenter: NotificationCenter())
        let period = CalendarPeriod(view: .week, interval: CalendarModelHarness.week)
        return CalendarSection(
            model: CalendarModel(service: service, period: period),
            settingsStore: CalendarSettingsStore(defaults: defaults),
            clock: FakeCalendarClock(now: FakeCalendar.date(9, 11)),
            router: CalendarFixtureRouter(), datePicker: SystemCalendarDatePickerProvider())
    }

    private func checkbox(in view: NSView) -> NSButton? { checkboxes(in: view).first }

    private func checkboxes(in view: NSView) -> [NSButton] {
        if let button = view as? NSButton, button.title == "Work" { return [button] }
        return view.subviews.flatMap { checkboxes(in: $0) }
    }
}
