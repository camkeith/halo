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

    @Test(arguments: [CalendarAccessState.denied, .writeOnly])
    func recoveryButtonOpensCalendarsSettingsWithoutRequestingAccess(_ access: CalendarAccessState) async throws {
        _ = NSApplication.shared
        let database = FakeCalendarDatabase()
        database.add(CalendarModelHarness.event("review", day: 9, hour: 11))
        let backend = FakeCalendarBackend(database: database)
        let service = CalendarService(
            store: CalendarStore(backend: backend), center: NotificationCenter(), workspaceCenter: NotificationCenter())
        let week = CalendarModelHarness.week
        let model = CalendarModel(service: service, period: CalendarPeriod(view: .week, interval: week))
        let defaults = try #require(UserDefaults(suiteName: "CalendarAccessTests.\(UUID())"))
        let workspace = FakeCalendarWorkspace()
        let library = LibraryWindowModel(store: nil, defaults: defaults)
        let section = CalendarSection(
            model: model, settingsStore: CalendarSettingsStore(defaults: defaults),
            clock: FakeCalendarClock(now: FakeCalendar.date(9, 11)),
            router: CalendarDefaultRouter(workspace: workspace, library: library),
            datePicker: SystemCalendarDatePickerProvider())
        let ownerView = LibraryOwnerViews.make(library: library, dictations: nil, calendar: section)
        let host = NSHostingView(rootView: try #require(ownerView(.section(.calendar))))
        host.frame = NSRect(x: 0, y: 0, width: 1000, height: 600)
        section.setVisible(true)
        section.setWindowVisible(true)
        defer { section.setVisible(false) }
        try #require(await eventually { model.occurrences[CalendarModelHarness.key("review")] != nil })
        #expect(button(titled: "Open System Settings", in: host) == nil)

        database.setAuthorization(access)
        await service.checkAccess()
        #expect(await eventually { model.occurrences.isEmpty })
        try #require(
            await eventually {
                host.layoutSubtreeIfNeeded()
                return button(titled: "Open System Settings", in: host) != nil
            }, "Calendar needs a recovery action after losing full access.")
        try #require(button(titled: "Open System Settings", in: host)).performClick(nil)
        try #require(await eventually { !workspace.opened.isEmpty })
        #expect(
            workspace.opened.map(\.absoluteString) == [
                "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars"
            ])
        #expect(backend.counters.withLock { $0.accessRequests } == 0)
        #expect(model.period.interval == week)
        #expect(showMyCalendar(in: host) == nil)

        database.setAuthorization(.restricted)
        await service.checkAccess()
        #expect(
            await eventually {
                host.layoutSubtreeIfNeeded()
                return button(titled: "Open System Settings", in: host) == nil
            })
        #expect(showMyCalendar(in: host) == nil)
    }

    @Test func retryButtonRecoversTheOpenWeekWithoutClearingItsEvents() async throws {
        _ = NSApplication.shared
        let event = CalendarModelHarness.event("review", day: 9, hour: 11)
        let harness = CalendarSectionHarness(events: [event])
        let section = harness.section
        let model = section.model
        let service = model.service
        let backend = harness.model.backend
        let key = CalendarModelHarness.key("review")
        let period = model.period
        let host = NSHostingView(rootView: CalendarSectionView(section: section))
        host.frame = NSRect(x: 0, y: 0, width: 1000, height: 600)
        section.setVisible(true)
        section.setWindowVisible(true)
        defer { section.setVisible(false) }

        try #require(await eventually { model.occurrences[key] != nil })
        let original = try #require(model.occurrences[key])
        host.layoutSubtreeIfNeeded()
        #expect(button(titled: "Try Again", in: host) == nil)
        backend.counters.withLock { $0.failFetches = true }
        service.refreshCommand()
        try #require(await eventually { service.fetchFailed })
        #expect(model.occurrences[key] == original)
        try #require(
            await eventually {
                host.layoutSubtreeIfNeeded()
                return button(titled: "Try Again", in: host) != nil
            }, "A failed Calendar read must offer Try Again in the open section.")

        backend.database.update(itemID: "review") { $0.fields.title = "Updated review" }
        backend.counters.withLock { $0.failFetches = false }
        try #require(button(titled: "Try Again", in: host)).performClick(nil)
        #expect(await eventually { model.occurrences[key]?.title == "Updated review" })
        #expect(!service.fetchFailed)
        #expect(model.period == period)
        #expect(
            await eventually {
                host.layoutSubtreeIfNeeded()
                return button(titled: "Try Again", in: host) == nil
            })
    }

    private func showMyCalendar(in view: NSView) -> NSButton? {
        button(titled: "Show My Calendar", in: view)
    }

    private func button(titled title: String, in view: NSView) -> NSButton? {
        if let button = view as? NSButton, button.title == title { return button }
        return view.subviews.lazy.compactMap { button(titled: title, in: $0) }.first
    }
}
