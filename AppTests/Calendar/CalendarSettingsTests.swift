import AppKit
import HaloCore
import Synchronization
import Testing

@testable import Halo

@MainActor @Suite struct CalendarSettingsTests {
    @Test func settingsCanGrantCalendarAccessAfterDismissingTheBanner() async throws {
        let fixture = try AccessFixture(authorization: .notDetermined)
        defer { fixture.close() }
        fixture.section.dismissCalendarAccessPrompt()
        #expect(!fixture.section.showsCalendarAccessPrompt)
        #expect(fixture.backend.fetchCount == 0)

        let grant = try #require(fixture.button(titled: "Show My Calendar"))
        grant.performClick(nil)
        let key = CalendarModelHarness.key("review")
        try #require(await eventually { fixture.section.model.occurrences[key] != nil })
        #expect(fixture.service.access == .fullAccess)
        #expect(fixture.backend.counters.withLock { $0.accessRequests } == 1)
        #expect(fixture.backend.counters.withLock { $0.resets } == 1)
        #expect(await eventually { fixture.button(titled: "Show My Calendar") == nil })
        #expect(fixture.button(titled: "Open System Settings") == nil)
    }

    @Test func revocationOffersRecoveryInTheSameSettingsPane() async throws {
        let fixture = try AccessFixture(authorization: .fullAccess)
        defer { fixture.close() }
        try #require(await eventually { fixture.service.access == .fullAccess })
        #expect(fixture.button(titled: "Open System Settings") == nil)

        for state in [CalendarAccessState.denied, .writeOnly] {
            fixture.backend.database.setAuthorization(state)
            await fixture.service.checkAccess()
            try #require(await eventually { fixture.button(titled: "Open System Settings") != nil })
            let previous = fixture.workspace.opened.count
            try #require(fixture.button(titled: "Open System Settings")).performClick(nil)
            try #require(await eventually { fixture.workspace.opened.count == previous + 1 })
        }
        #expect(
            fixture.workspace.opened.map(\.absoluteString)
                == Array(
                    repeating: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars", count: 2))
        #expect(fixture.backend.counters.withLock { $0.accessRequests } == 0)

        fixture.backend.database.setAuthorization(.restricted)
        await fixture.service.checkAccess()
        #expect(await eventually { fixture.button(titled: "Open System Settings") == nil })
        #expect(fixture.button(titled: "Show My Calendar") == nil)
    }

    @MainActor private final class AccessFixture {
        let backend: FakeCalendarBackend
        let service: CalendarService
        let section: CalendarSection
        let workspace = FakeCalendarWorkspace()
        let controller: SettingsWindowController
        let window: NSWindow
        let pane: NSView

        init(authorization: CalendarAccessState) throws {
            let database = FakeCalendarDatabase(authorization: authorization)
            database.add(CalendarModelHarness.event("review", day: 9, hour: 11))
            backend = FakeCalendarBackend(database: database)
            service = CalendarService(
                store: CalendarStore(backend: backend), center: NotificationCenter(),
                workspaceCenter: NotificationCenter())
            let model = CalendarModel(
                service: service, period: CalendarPeriod(view: .week, interval: CalendarModelHarness.week))
            let defaults = try #require(UserDefaults(suiteName: "CalendarSettingsTests.\(UUID())"))
            let library = LibraryWindowModel(store: nil, defaults: defaults)
            section = CalendarSection(
                model: model, settingsStore: CalendarSettingsStore(defaults: defaults),
                clock: FakeCalendarClock(now: FakeCalendar.date(9, 11)),
                router: CalendarDefaultRouter(workspace: workspace, library: library),
                datePicker: SystemCalendarDatePickerProvider())
            var sources = SettingsWindowTests.sources(.init())
            sources.calendar = section
            controller = SettingsWindowController(sources: sources)
            controller.show(tab: "Calendar")
            window = try #require(controller.window)
            let tabs = try #require(window.contentViewController as? NSTabViewController)
            pane = try #require(tabs.tabView.selectedTabViewItem?.viewController?.view)
            section.setVisible(true)
            section.setWindowVisible(true)
        }

        func close() {
            section.setVisible(false)
            window.close()
        }

        func button(titled title: String) -> NSButton? {
            pane.layoutSubtreeIfNeeded()
            return button(titled: title, in: pane)
        }

        private func button(titled title: String, in view: NSView) -> NSButton? {
            if let button = view as? NSButton, button.title == title { return button }
            return view.subviews.lazy.compactMap { self.button(titled: title, in: $0) }.first
        }
    }
}
