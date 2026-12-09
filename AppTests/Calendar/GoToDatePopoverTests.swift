import AppKit
import HaloUI
import Testing

@testable import Halo

@MainActor @Suite struct GoToDatePopoverTests {
    @Test func viewMenuBindsTheGoToDateShortcut() throws {
        let menu = withAppMenusKept { MainMenu.make() }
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
}
