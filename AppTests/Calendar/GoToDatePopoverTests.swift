import AppKit
import HaloUI
import SwiftUI
import Testing

@testable import Halo

@MainActor @Suite(.serialized) struct GoToDatePopoverTests {
    @Test(arguments: ["section", "window", "search"])
    func leavingTheGridDismissesThePickerWithoutRestoringTitleFocus(surface: String) throws {
        let harness = CalendarSectionHarness()
        let presenter = FakeGoToDatePresenter()
        let provider = SystemCalendarDatePickerProvider(presenter: presenter)
        let section = CalendarSection(
            model: harness.model.model, settingsStore: CalendarSettingsStore(defaults: harness.defaults),
            clock: harness.clock, router: harness.router, datePicker: provider)
        section.setVisible(true)
        section.setWindowVisible(true)
        let period = section.model.period
        let anchor = NSView()
        var restores = 0
        section.toggleGoToDate(below: anchor) { restores += 1 }
        try #require(provider.isGoToDateShown)

        switch surface {
        case "section": section.setVisible(false)
        case "window": section.setWindowVisible(false)
        default: section.beginSearch()
        }

        #expect(!provider.isGoToDateShown)
        #expect(provider.goToDateContent == nil)
        #expect(restores == 0)
        #expect(section.model.period == period)
    }

    @Test(.disabled(if: ProcessInfo.processInfo.environment["HALO_SKIP_CAPTURE_TESTS"] == "1"))
    func theHomeSectionChordClosesTheNativePicker() async throws {
        let harness = CalendarSectionHarness()
        let provider = SharedCalendarDatePickerProvider(calendar: harness.section.calendar, now: harness.clock.now)
        let section = CalendarSection(
            model: harness.model.model, settingsStore: CalendarSettingsStore(defaults: harness.defaults),
            clock: harness.clock, router: harness.router, datePicker: provider)
        let library = LibraryWindowModel(store: nil, defaults: harness.defaults)
        let controller = MainWindowController(model: library, calendar: section)
        let window = controller.window
        window.setFrameAutosaveName("")
        defer {
            provider.closeGoToDate()
            window.close()
        }
        library.state.select(.section(.calendar))
        try await PickerRig.activate(window)
        section.setWindowVisible(true)
        try #require(await eventually { section.activatePeriodTitle != nil })

        controller.goToDate(nil)
        try #require(
            await eventually { provider.isGoToDateShown && window.childWindows?.contains(where: \.isVisible) == true })
        let child = try #require(window.childWindows?.first(where: PickerRig.isPicker))
        let menu = MainMenu.viewMenu(controller: { controller })
        let home = try #require(menu.item(withTitle: "Home"))
        home.target = controller
        let chord = try #require(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [.command], timestamp: 0,
                windowNumber: child.windowNumber, context: nil, characters: "1", charactersIgnoringModifiers: "1",
                isARepeat: false, keyCode: 18))
        #expect(menu.performKeyEquivalent(with: chord))
        #expect(library.state.destination == .section(.home))
        #expect(await eventually { !provider.isGoToDateShown && !child.isVisible })
    }

    @Test(.disabled(if: ProcessInfo.processInfo.environment["HALO_SKIP_CAPTURE_TESTS"] == "1"))
    func sharedPickerTypesAndAppliesThroughTheCalendarMenu() async throws {
        let harness = CalendarSectionHarness()
        let now = FakeCalendar.date(9, 11)
        let calendar = harness.section.calendar
        let provider = SharedCalendarDatePickerProvider(calendar: calendar, now: now)
        let section = CalendarSection(
            model: harness.model.model, settingsStore: CalendarSettingsStore(defaults: harness.defaults),
            clock: harness.clock, router: harness.router, datePicker: provider, calendar: calendar)
        let library = LibraryWindowModel(store: nil, defaults: harness.defaults)
        let controller = MainWindowController(model: library, calendar: section)
        let window = controller.window
        defer {
            provider.closeGoToDate(restoreFocus: false)
            window.close()
        }
        section.show(.year, containing: now)
        library.state.select(.section(.calendar))
        try await PickerRig.activate(window)
        try #require(await eventually { section.activatePeriodTitle != nil })

        let view = MainMenu.viewMenu(controller: { controller })
        let item = try #require(view.item(withTitle: "Go to Date…"))
        item.target = controller
        // AppKit compares the unmodified character with the item's lowercase key and checks Shift separately.
        let chord = try #require(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [.shift, .command], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, characters: "T", charactersIgnoringModifiers: "t",
                isARepeat: false, keyCode: 17))
        try #require(view.performKeyEquivalent(with: chord))
        try await requirePickerCondition("a key shared Go to Date picker") {
            window.childWindows?.contains { $0.isKeyWindow && $0.isVisible && PickerRig.isPicker($0) } == true
        }
        let child = try #require(window.childWindows?.first { $0.isKeyWindow && PickerRig.isPicker($0) })
        let date = try #require(calendar.date(from: DateComponents(year: 2027, month: 3, day: 1)))
        for character in "next March" {
            NSApp.sendEvent(Key.character(String(character)).event(in: child))
        }
        try await requirePickerCondition("the March parse and Apply preview") {
            provider.state.value == date
                && AXItem.picker(in: child).items.contains {
                    $0.id == DatePickerIdentifier.apply && $0.label == provider.state.applyAccessibilityLabel
                }
        }
        NSApp.sendEvent(Key.returnKey.event(in: child))
        try await requirePickerCondition("Go to Date to close while leaving Year focused on March 1") {
            !provider.isGoToDateShown && !child.isVisible && section.model.period.view == .year
                && section.yearDateFocus == date
        }
    }

    @Test func viewMenuBindsTheGoToDateShortcut() throws {
        let menu = withAppMenusKept { MainMenu.make(registry: .shipping) }
        let view = try #require(menu.items.compactMap(\.submenu).first { $0.title == "View" })
        let item = try #require(view.items.first { $0.title == "Go to Date…" })
        #expect(item.keyEquivalent.lowercased() == "t")
        #expect(item.keyEquivalentModifierMask == [.command, .shift])
        let problems = ShortcutCollisions.check(
            items: ShortcutCollisions.items(in: menu), table: LibraryShortcuts.table(registry: .shipping))
        #expect(problems.isEmpty, "\(problems)")
    }

    @Test func escapeRestoresTheTitleButAnOutsideClickLeavesFocusAlone() throws {
        let harness = CalendarSectionHarness()
        let presenter = FakeGoToDatePresenter()
        let provider = SystemCalendarDatePickerProvider(presenter: presenter)
        let section = CalendarSection(
            model: harness.model.model, settingsStore: CalendarSettingsStore(defaults: harness.defaults),
            clock: harness.clock, router: harness.router, datePicker: provider)
        let period = section.model.period
        let anchor = NSView()
        var restores = 0
        section.toggleGoToDate(below: anchor) { restores += 1 }
        let picker = try #require(provider.goToDateContent)
        picker.view.cancelOperation(nil)
        #expect(!provider.isGoToDateShown)
        #expect(restores == 1)
        #expect(section.model.period == period)

        section.toggleGoToDate(below: anchor) { restores += 1 }
        let click = try #require(
            NSEvent.mouseEvent(
                with: .leftMouseDown, location: .zero, modifierFlags: [], timestamp: 1, windowNumber: 0, context: nil,
                eventNumber: 7, clickCount: 1, pressure: 1))
        presenter.systemClose(click)
        #expect(!provider.isGoToDateShown)
        #expect(restores == 1)
        #expect(section.model.period == period)
    }

    @Test func theShortcutCancelsAnOpenPickerWithoutApplying() throws {
        let harness = CalendarSectionHarness()
        let section = harness.section
        let period = section.model.period
        let anchor = NSView()
        section.toggleGoToDate(below: anchor)
        let provider = try #require(section.datePicker as? SystemCalendarDatePickerProvider)
        let picker = try #require(provider.goToDateContent)
        let event = try #require(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [.command, .shift], timestamp: 0, windowNumber: 0,
                context: nil, characters: "T", charactersIgnoringModifiers: "T", isARepeat: false, keyCode: 17))

        #expect(picker.view.performKeyEquivalent(with: event))
        #expect(!provider.isGoToDateShown)
        #expect(section.model.period == period)
    }

    @Test(arguments: [false, true])
    func weekendNavigationShowsTheRequestedDayFromFiveDayWeek(useToday: Bool) async throws {
        let harness = CalendarSectionHarness {
            $0.daysPerWeek = 5
            $0.firstWeekday = 2
            $0.swipeByWeek = true
        }
        let section = harness.section
        let saturday = FakeCalendar.date(12)
        let sunday = FakeCalendar.date(13)
        harness.clock.now = FakeCalendar.date(12, 14, 18)
        section.show(.week, containing: FakeCalendar.date(11))
        let host = NSHostingView(rootView: CalendarSectionView(section: section))
        host.frame = NSRect(x: 0, y: 0, width: 960, height: 480)
        try #require(
            await eventually {
                host.layoutSubtreeIfNeeded()
                return section.activatePeriodTitle != nil && self.strip(in: host)?.configuration.periodColumns == 5
            })
        let previousScroll = section.scrollRequest.id

        if useToday {
            section.perform(.today)
        } else {
            section.activatePeriodTitle?()
            let provider = try #require(section.datePicker as? SystemCalendarDatePickerProvider)
            let picker = try #require(provider.goToDateContent)
            picker.picker.dateValue = saturday
            picker.goButton.performClick(nil)
            #expect(!provider.isGoToDateShown)
        }

        try #require(section.model.period.view == .day)
        try #require(
            await eventually {
                host.layoutSubtreeIfNeeded()
                return self.strip(in: host)?.configuration.periodColumns == 1
            })
        let day = try #require(strip(in: host))
        #expect(section.model.stripPosition.leadingDay == saturday)
        #expect(section.settings.daysPerWeek == 5)
        if useToday {
            #expect(section.scrollRequest.id == previousScroll + 1)
            let nearNow = CGFloat(13 * 60 + 18) / 60 * section.settings.hourHeight
            #expect(abs(day.contentView.bounds.minY - nearNow) < 0.001)
        }
        // Settle the real strip one column each way. A header-only change would land on the wrong days.
        #expect(day.accessibilityScroll(towardLaterDays: true))
        day.finishSpring()
        #expect(section.model.period.interval.start == sunday)
        #expect(day.accessibilityScroll(towardLaterDays: false))
        day.finishSpring()
        #expect(section.model.period.interval.start == saturday)
    }

    private func strip(in view: NSView) -> DayStripScrollView? {
        (view as? DayStripScrollView) ?? view.subviews.lazy.compactMap { strip(in: $0) }.first
    }

    @Test func applyingADateKeepsYearAndReopensOnTheChosenDay() throws {
        let harness = CalendarSectionHarness()
        let section = harness.section
        section.show(.year, containing: section.now)
        let chosen = try #require(section.calendar.date(from: DateComponents(year: 2027, month: 11, day: 23)))
        let anchor = NSView()
        let provider = try #require(section.datePicker as? SystemCalendarDatePickerProvider)

        section.toggleGoToDate(below: anchor)
        let picker = try #require(provider.goToDateContent)
        picker.picker.dateValue = chosen
        picker.goButton.performClick(nil)

        #expect(section.model.period.view == .year)
        #expect(section.model.period.interval.contains(chosen))
        section.toggleGoToDate(below: anchor)
        let reopened = try #require(provider.goToDateContent)
        #expect(reopened.chosenDay == chosen)
    }

    @Test func sharedMiniMonthBandMatchesTheFiveVisibleWeekdays() {
        let harness = CalendarSectionHarness { $0.daysPerWeek = 5 }
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "en_US")
        calendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        func day(_ number: Int) -> Date {
            calendar.date(from: DateComponents(year: 2026, month: 12, day: number))!
        }
        let provider = SharedCalendarDatePickerProvider(calendar: calendar, now: harness.clock.now)
        let section = CalendarSection(
            model: harness.model.model, settingsStore: CalendarSettingsStore(defaults: harness.defaults),
            clock: harness.clock, router: harness.router, datePicker: provider, calendar: calendar)
        let friday = day(11)
        section.model.stripPosition = CalendarStripPosition(leadingDay: friday)
        let visible = [11, 14, 15, 16, 17].map(day)
        #expect(section.visibleDays == visible)
        let month = CalendarMiniMonthView(section: section).monthModel(containing: friday)
        let selected = month.grid.days.map(\.date).filter { month.position(of: $0) == .inRange }
        #expect(selected == visible)
        for weekendDay in [day(12), day(13)] {
            #expect(!month.accessibilityLabel(for: weekendDay).contains("in range"))
        }

        for view in [CalendarViewKind.month, .year] {
            section.show(view, containing: friday)
            let wholePeriod = CalendarMiniMonthView(section: section).monthModel(containing: friday)
            #expect(wholePeriod.position(of: day(12)) == .inRange)
            #expect(wholePeriod.position(of: day(13)) == .inRange)
        }
    }

    @Test func sharedMiniMonthFitsTheSidebarAndFollowsVisibleDatesAndEvents() async throws {
        let harness = CalendarSectionHarness(
            events: [CalendarModelHarness.event("overnight", day: 9, hour: 23, minutes: 120)]
        ) { $0.firstWeekday = 2 }
        let provider = SharedCalendarDatePickerProvider(calendar: harness.section.calendar, now: harness.clock.now)
        let section = CalendarSection(
            model: harness.model.model, settingsStore: CalendarSettingsStore(defaults: harness.defaults),
            clock: harness.clock, router: harness.router, datePicker: provider)
        try #require(await harness.model.drawn(["overnight"]))

        let miniMonth = CalendarMiniMonthView(section: section)
        let first = miniMonth.monthModel(containing: FakeCalendar.date(7))
        #expect(first.calendar.firstWeekday == 2)
        #expect(first.selection == CalendarModelHarness.week)
        #expect(first.position(of: FakeCalendar.date(7)) == .inRange)
        #expect(first.position(of: FakeCalendar.date(13)) == .inRange)
        #expect(first.isToday(FakeCalendar.date(9)))
        #expect(first.marks == [FakeCalendar.date(9), FakeCalendar.date(10)])
        let mounted = NSHostingView(rootView: miniMonth)
        #expect(mounted.fittingSize.width > 0)
        #expect(mounted.fittingSize.width <= HaloTokens.Layout.sidebarMin)

        section.model.stripPosition = CalendarStripPosition(leadingDay: FakeCalendar.date(8))
        let shifted = miniMonth.monthModel(containing: FakeCalendar.date(8))
        #expect(shifted.selection == DateInterval(start: FakeCalendar.date(8), end: FakeCalendar.date(15)))
        #expect(shifted.position(of: FakeCalendar.date(7)) == nil)
        #expect(shifted.position(of: FakeCalendar.date(14)) == .inRange)

        let work = try #require(section.model.service.calendars.first)
        CalendarVisibility.click(work, .plain, in: section)
        #expect(await eventually { miniMonth.monthModel(containing: FakeCalendar.date(8)).marks.isEmpty })
    }
}
