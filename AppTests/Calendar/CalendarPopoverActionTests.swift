import AppKit
import HaloCore
import SwiftUI
import Testing

@testable import Halo

@MainActor @Suite(.serialized) struct CalendarPopoverActionTests {
    @Test(arguments: [CalendarViewKind.week, .day])
    func openInCalendarLaunchesTheCalendarAppOnceWithoutEditing(_ view: CalendarViewKind) async throws {
        let fixture = try Fixture(hasCalendarApp: true)
        defer { fixture.closeDetails() }
        let surface = try await fixture.openDetails(in: view)
        let button = try #require(await openButton(in: surface), "Expected Open in Calendar in \(view) details.")
        #expect(button.toolTip == "Opens the Calendar app")
        #expect(fixture.workspace.launched.isEmpty)
        let before = fixture.harness.model.occurrences

        button.performClick(nil)

        try #require(await eventually { !fixture.workspace.launched.isEmpty })
        await fixture.harness.refetchAndSettle()
        #expect(fixture.workspace.launched == [FakeCalendarWorkspace.calendarApp])
        #expect(fixture.workspace.opened.isEmpty)
        #expect(fixture.harness.model.occurrences == before)
        #expect(fixture.harness.model.selection == .event(fixture.key))
    }

    @Test(arguments: [CalendarViewKind.week, .day])
    func openInCalendarIsOmittedWhenNoCalendarAppIsAvailable(_ view: CalendarViewKind) async throws {
        let fixture = try Fixture(hasCalendarApp: false)
        defer { fixture.closeDetails() }
        let surface = try await fixture.openDetails(in: view)
        surface.layoutSubtreeIfNeeded()
        #expect(findOpenButton(in: surface) == nil)
        #expect(fixture.workspace.launched.isEmpty)
    }

    private func openButton(in surface: NSView) async -> NSButton? {
        _ = await eventually {
            surface.layoutSubtreeIfNeeded()
            return findOpenButton(in: surface) != nil
        }
        return findOpenButton(in: surface)
    }

    private func findOpenButton(in view: NSView) -> NSButton? {
        if let button = view as? NSButton, button.title == "Open in Calendar" { return button }
        return view.subviews.lazy.compactMap { findOpenButton(in: $0) }.first
    }

    @MainActor private final class Fixture {
        let harness = CalendarModelHarness(events: [CalendarModelHarness.event("review", day: 9, hour: 11)])
        let key = CalendarModelHarness.key("review")
        let workspace = FakeCalendarWorkspace()
        let section: CalendarSection
        let window: NSWindow
        let anchor = NSView(frame: NSRect(x: 50, y: 90, width: 100, height: 40))

        init(hasCalendarApp: Bool) throws {
            _ = NSApplication.shared
            if !hasCalendarApp { workspace.apps = [:] }
            let defaults = try #require(UserDefaults(suiteName: "CalendarPopoverActionTests.\(UUID())"))
            section = CalendarSection(
                model: harness.model, settingsStore: CalendarSettingsStore(defaults: defaults),
                clock: FakeCalendarClock(now: FakeCalendar.date(9, 11)),
                router: CalendarDefaultRouter(
                    workspace: workspace, library: LibraryWindowModel(store: nil, defaults: defaults)),
                datePicker: SystemCalendarDatePickerProvider())
            window = NSWindow(
                contentRect: NSRect(x: 240, y: 240, width: 480, height: 360), styleMask: [.titled], backing: .buffered,
                defer: false)
            window.isReleasedWhenClosed = false
            harness.setAccessibility(reduceMotion: true)
        }

        func openDetails(in view: CalendarViewKind) async throws -> NSView {
            try #require(await harness.drawn(["review"]))
            let event = try #require(harness.model.occurrences[key])
            if view == .day {
                section.setVisible(true)
                section.setWindowVisible(true)
                section.openDay(event.start)
                harness.model.selection = .event(key)
                try #require(harness.model.dayLedgerEvent?.key == key)
                let host = NSHostingView(rootView: CalendarSectionView(section: section))
                host.frame = NSRect(x: 0, y: 0, width: 1000, height: 600)
                host.layoutSubtreeIfNeeded()
                return host
            }
            try #require(window.contentView).addSubview(anchor)
            window.orderFront(nil)
            try #require(await eventually { window.isVisible })
            harness.model.selection = .event(key)
            section.popovers.openWeekEvent(event, in: harness.model, calendar: section.calendar, at: anchor)
            return try #require(window.childWindows?.first(where: \.isVisible)?.contentView)
        }

        func closeDetails() {
            section.setVisible(false)
            section.popovers.dismissEvent(at: anchor)
            window.close()
        }
    }
}
