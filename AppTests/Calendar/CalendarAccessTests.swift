import AppKit
import HaloCore
import HaloUI
import SwiftUI
import Synchronization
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

    /// The banner asks only once macOS has said that nobody was asked, so it never flashes in a calendar with access.
    @Test(arguments: [CalendarAccessState.notDetermined, .fullAccess])
    func theBannerWaitsForTheFirstCheck(_ access: CalendarAccessState) async {
        let harness = CalendarSectionHarness()
        harness.model.database.setAuthorization(access)
        let service = harness.model.service
        #expect(!service.hasCheckedAccess)
        #expect(!harness.section.showsCalendarAccessPrompt)
        #expect(await eventually { service.hasCheckedAccess })
        #expect(harness.section.showsCalendarAccessPrompt == (access == .notDetermined))
    }

    @Test(arguments: [CalendarAccessState.denied, .writeOnly])
    func recoveryButtonOpensCalendarsSettingsWhenFullAccessIsUnavailable(_ access: CalendarAccessState) async throws {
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
        database.state.withLock { $0.grant = access }
        await service.checkAccess()
        #expect(await eventually { model.occurrences.isEmpty })
        try #require(
            await eventually {
                host.layoutSubtreeIfNeeded()
                return button(titled: "Open System Settings", in: host) != nil
            }, "Calendar needs a recovery action after losing full access.")
        #expect(backend.counters.withLock { $0.accessRequests } == 0)
        try #require(button(titled: "Open System Settings", in: host)).performClick(nil)
        try #require(await eventually { !workspace.opened.isEmpty })
        #expect(
            workspace.opened.map(\.absoluteString) == [
                "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars"
            ])
        #expect(backend.counters.withLock { $0.accessRequests } == (access == .writeOnly ? 1 : 0))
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

    @Test func aSlowFirstReadDrawsSkeletonBlocksButARefreshKeepsTheGrid() async throws {
        let database = FakeCalendarDatabase()
        let event = CalendarModelHarness.event("review", day: 9, hour: 11)
        database.add(event)
        let backend = FakeCalendarBackend(database: database)
        let clock = TestClock()
        let service = CalendarService(
            store: CalendarStore(backend: backend),
            clock: CalendarSyncClock(now: { clock.now.offset }, sleep: { try await clock.sleep(for: $0) }),
            center: NotificationCenter(), workspaceCenter: NotificationCenter())
        let period = CalendarPeriod(view: .week, interval: CalendarModelHarness.week)
        let model = CalendarModel(service: service, period: period)
        let defaults = try #require(UserDefaults(suiteName: "CalendarAccessTests.\(UUID())"))
        let section = CalendarSection(
            model: model, settingsStore: CalendarSettingsStore(defaults: defaults),
            clock: FakeCalendarClock(now: FakeCalendar.date(9, 11)), router: CalendarFixtureRouter(),
            datePicker: SystemCalendarDatePickerProvider())
        let initial = holdNextRead(backend)
        defer { initial.release.signal() }
        section.setVisible(true)
        section.setWindowVisible(true)
        defer { section.setVisible(false) }
        try #require(await eventually { initial.entered.withLock { $0 } })
        let blank = try columnImage(model: model)
        #expect(await eventually { clock.sleepers == 1 })
        clock.advance(by: .milliseconds(299))
        #expect(try columnImage(model: model) == blank)
        clock.advance(by: .milliseconds(1))
        try #require(
            await eventually { (try? columnImage(model: model)).map { $0 != blank } == true },
            "The Week column should draw placeholders after 300 ms of a held first read.")
        initial.release.signal()

        try #require(await eventually { model.occurrences[CalendarModelHarness.key("review")] != nil })
        #expect(!service.skeletonDue)
        let loaded = try columnImage(model: model)
        let refresh = holdNextRead(backend)
        defer { refresh.release.signal() }
        service.refreshCommand()
        try #require(await eventually { refresh.entered.withLock { $0 } })
        clock.advance(by: .milliseconds(300))
        await Task.yield()
        #expect(clock.sleepers == 0)
        #expect(try columnImage(model: model) == loaded)
        refresh.release.signal()
    }

    private func columnImage(model: CalendarModel) throws -> Data {
        let calendar = Calendar.current
        let now = FakeCalendar.date(9, 11)
        let grid = CalendarWeekGrid(
            days: [calendar.startOfDay(for: now)], occurrences: Array(model.occurrences.values), calendar: calendar,
            settings: CalendarSettings(), dayWidth: 112, allDayOpen: false)
        let context = CalendarGridContext(
            grid: grid, model: model, selection: nil, isFocused: false, now: now, increaseContrast: false,
            select: { _ in }, openDay: { _ in }, popovers: CalendarPopoverCoordinator(), beforeOpenEvent: {})
        let column = CalendarDayColumnView(
            context: context, dayIndex: 0, titleSize: 12, width: 120, height: grid.layout.dayHeight)
        let renderer = ImageRenderer(content: column.environment(\.colorScheme, .light))
        let bitmap = NSBitmapImageRep(cgImage: try #require(renderer.cgImage))
        return try #require(bitmap.representation(using: .png, properties: [:]))
    }

    private func holdNextRead(_ backend: FakeCalendarBackend) -> FetchGate {
        let gate = FetchGate()
        backend.counters.withLock {
            $0.afterNextEventSnapshot = {
                gate.entered.withLock { $0 = true }
                _ = gate.release.wait(timeout: .now() + waitLimit(.seconds(10)) / .seconds(1))
            }
        }
        return gate
    }

    private final class FetchGate: Sendable {
        let entered = Mutex(false)
        let release = DispatchSemaphore(value: 0)
    }

    private func showMyCalendar(in view: NSView) -> NSButton? {
        button(titled: "Show My Calendar", in: view)
    }

    private func button(titled title: String, in view: NSView) -> NSButton? {
        if let button = view as? NSButton, button.title == title { return button }
        return view.subviews.lazy.compactMap { button(titled: title, in: $0) }.first
    }
}
