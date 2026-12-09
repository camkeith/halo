import AppKit
import HaloCore
import SwiftUI
import Testing

@testable import Halo

@MainActor @Suite struct CalendarAccessTests {
    @Test func showMyCalendarGrantsAccessAndFillsTheOpenWeek() async throws {
        _ = NSApplication.shared
        let database = FakeCalendarDatabase(authorization: .notDetermined)
        database.add(CalendarModelHarness.event("review", day: 9, hour: 11))
        let backend = FakeCalendarBackend(database: database)
        let service = CalendarService(
            store: CalendarStore(backend: backend), center: NotificationCenter(), workspaceCenter: NotificationCenter())
        let week = CalendarModelHarness.week
        let model = CalendarModel(service: service, period: CalendarPeriod(view: .week, interval: week))
        let defaults = try #require(UserDefaults(suiteName: "CalendarAccessTests.\(UUID())"))
        let section = CalendarSection(
            model: model, settingsStore: CalendarSettingsStore(defaults: defaults),
            clock: FakeCalendarClock(now: FakeCalendar.date(9, 11)), router: CalendarFixtureRouter(),
            datePicker: SystemCalendarDatePickerProvider())
        let ownerView = LibraryOwnerViews.make(
            library: LibraryWindowModel(store: nil, defaults: defaults), dictations: nil, calendar: section)
        let host = NSHostingView(rootView: try #require(ownerView(.section(.calendar))))
        host.frame = NSRect(x: 0, y: 0, width: 1000, height: 600)
        section.setVisible(true)
        section.setWindowVisible(true)
        defer { section.setVisible(false) }

        #expect(service.access == .notDetermined)
        #expect(backend.fetchCount == 0)
        #expect(model.occurrences.isEmpty)
        try #require(
            await eventually {
                host.layoutSubtreeIfNeeded()
                return showMyCalendar(in: host) != nil
            }, "The owned Calendar section must offer Show My Calendar before it can read events.")
        let button = try #require(showMyCalendar(in: host))
        button.performClick(nil)

        #expect(await eventually { model.occurrences[CalendarModelHarness.key("review")] != nil })
        #expect(service.access == .fullAccess)
        #expect(backend.counters.withLock { $0.accessRequests } == 1)
        #expect(backend.counters.withLock { $0.resets } == 1)
        #expect(service.cache.covers(week))
        #expect(model.period.interval == week)
        #expect(
            await eventually {
                host.layoutSubtreeIfNeeded()
                return showMyCalendar(in: host) == nil
            })
    }

    private func showMyCalendar(in view: NSView) -> NSButton? {
        if let button = view as? NSButton, button.title == "Show My Calendar" { return button }
        return view.subviews.lazy.compactMap { showMyCalendar(in: $0) }.first
    }
}
