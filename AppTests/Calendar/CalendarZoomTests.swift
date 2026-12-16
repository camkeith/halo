import AppKit
import Foundation
import HaloCore
import HaloUI
import Testing

@testable import Halo

/// add-calendar-views D4, D20, U11: View › Zoom In and Zoom Out (⌘+ ⌘−) and the pinch step the hour height of Day
/// and Week, stop at the ends, keep the minute at the top, and are stored; Month and Year keep their size.
@MainActor @Suite(.serialized) struct CalendarZoomTests {
    @Test func zoomStepsThroughTheHeightsAndStopsAtTheEnds() {
        let fixture = Fixture()
        defer { fixture.close() }
        #expect(fixture.section.settings.hourHeight == 48)
        var heights: [CGFloat] = []
        while fixture.controller.canPerform(.zoom(1)) {
            fixture.controller.perform(.zoom(1))
            heights.append(fixture.section.settings.hourHeight)
        }
        #expect(heights == [64, 80, 96])
        heights = []
        while fixture.controller.canPerform(.zoom(-1)) {
            fixture.controller.perform(.zoom(-1))
            heights.append(fixture.section.settings.hourHeight)
        }
        #expect(heights == [80, 64, 48, 40, 32])
        #expect(!fixture.controller.canPerform(.zoom(-1)))
        #expect(CalendarSettingsStore(defaults: fixture.defaults).load().hourHeight == 32)
        #expect(EventBlockFontMeasure.titleSize(forHourHeight: fixture.section.settings.hourHeight) == 12)
    }

    @Test func zoomKeepsTheMinuteAtTheTop() {
        let fixture = Fixture()
        defer { fixture.close() }
        fixture.section.model.scrollAnchor.minute = 600
        let before = fixture.section.scrollRequest.id
        fixture.controller.perform(.zoom(1))
        #expect(fixture.section.scrollRequest.minute == 600)
        #expect(fixture.section.scrollRequest.id == before + 1)
        #expect(fixture.section.model.scrollAnchor.minute == 600)
    }

    @Test func monthAndYearDoNotZoom() {
        let fixture = Fixture()
        defer { fixture.close() }
        for index in [3, 4] {
            fixture.controller.perform(.view(index))
            #expect(!fixture.controller.canPerform(.zoom(1)))
            #expect(!fixture.controller.canPerform(.zoom(-1)))
            fixture.section.zoom(1)
            #expect(fixture.section.settings.hourHeight == 48)
        }
    }

    @Test func pinchStepsTheSameWay() {
        let fixture = Fixture()
        defer { fixture.close() }
        let strip = DayStripScrollView(frame: NSRect(x: 0, y: 0, width: 400, height: 400))
        strip.zoom = { [section = fixture.section] in section.zoom($0) }
        var pinch = CalendarZoom.Pinch()
        for delta in [0.1, 0.2, 0.3] as [CGFloat] {
            let steps = pinch.add(delta)
            if steps != 0 { strip.zoom?(steps) }
        }
        #expect(fixture.section.settings.hourHeight == 80)
    }

    @Test func viewMenuCommandsChangeTheViewAndPeriod() {
        let fixture = Fixture()
        defer { fixture.close() }
        let names: [CalendarViewKind] = [.day, .week, .month, .year]
        for (index, view) in names.enumerated() {
            #expect(fixture.controller.canPerform(.view(index + 1)))
            fixture.controller.perform(.view(index + 1))
            #expect(fixture.section.model.period.view == view)
        }
        fixture.controller.perform(.view(2))
        let week = fixture.section.model.period
        fixture.controller.perform(.period(1))
        #expect(fixture.section.model.period.interval.start > week.interval.start)
        fixture.controller.perform(.period(-1))
        #expect(fixture.section.model.period == week)
        // Without a mounted strip, a day step moves the period by a day.
        fixture.controller.perform(.view(1))
        let day = fixture.section.model.period.interval.start
        fixture.controller.perform(.day(1))
        #expect(
            Calendar.current.dateComponents([.day], from: day, to: fixture.section.model.period.interval.start).day == 1
        )
        fixture.controller.perform(.view(3))
        #expect(!fixture.controller.canPerform(.day(1)))
    }

    @Test func viewKeysChangeTheView() {
        let fixture = Fixture()
        defer { fixture.close() }
        for (key, view) in [("m", CalendarViewKind.month), ("Y", .year), ("d", .day), ("w", .week)] {
            #expect(fixture.section.handleViewKey(key))
            #expect(fixture.section.model.period.view == view)
        }
        #expect(!fixture.section.handleViewKey("x"))
    }

    @Test func commandsNeedCalendarShowing() {
        let fixture = Fixture()
        defer { fixture.close() }
        fixture.controller.model.state.select(.section(.dictations))
        #expect(!fixture.controller.canPerform(.view(1)))
        #expect(!fixture.controller.canPerform(.zoom(1)))
        fixture.controller.perform(.zoom(1))
        #expect(fixture.section.settings.hourHeight == 48)
    }

    @MainActor final class Fixture {
        let defaults = LibraryTestStore.defaults()
        let harness = CalendarModelHarness(events: [])
        let section: CalendarSection
        let controller: MainWindowController

        init() {
            let library = LibraryWindowModel(store: nil, defaults: defaults)
            section = CalendarSection(
                model: harness.model, settingsStore: CalendarSettingsStore(defaults: defaults),
                clock: FakeCalendarClock(now: FakeCalendar.date(9, 11)), router: CalendarFixtureRouter(),
                datePicker: SystemCalendarDatePickerProvider())
            controller = MainWindowController(model: library, calendar: section)
            controller.window.setFrameAutosaveName("")
            controller.model.state.select(.section(.calendar))
        }

        func close() { controller.window.close() }
    }
}
