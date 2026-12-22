import AppKit
import HaloData
import HaloUI
import SwiftUI
import Testing

@testable import Halo

extension LibraryWindowModelTests {
    /// add-date-picker 12.9: the retired Home Calendar mode must not hide either end of a rolling week.
    @Test(.disabled(if: ProcessInfo.processInfo.environment["HALO_SKIP_CAPTURE_TESTS"] == "1"))
    func migratedHomeShowsBothRollingLensDatesAndSidebarOpensCalendar() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let suite = "HomeRollingLensNativeTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let modeKey = "library.mode.home"
        defaults.set("calendar", forKey: modeKey)
        let calendar = PickerRig.calendar
        let clock = FakeCalendarClock(now: PickerRig.now)
        let older = try await fixture.store.insertDictation(
            rawText: "Synthetic December 1 dictation", cleanedText: nil, bundleID: nil,
            createdAt: PickerRig.date(2026, 12, 1, 12))
        let newer = try await fixture.store.insertDictation(
            rawText: "Synthetic December 7 dictation", cleanedText: nil, bundleID: nil,
            createdAt: PickerRig.date(2026, 12, 7, 12))
        for (title, date) in [
            ("Synthetic November 30 control", PickerRig.date(2026, 11, 30, 12)),
            ("Synthetic December 8 control", PickerRig.date(2026, 12, 8)),
        ] {
            try await fixture.store.insertDictation(rawText: title, cleanedText: nil, bundleID: nil, createdAt: date)
        }
        let pasteboard = NSPasteboard(name: NSPasteboard.Name(suite))
        defer { pasteboard.releaseGlobally() }
        let library = LibraryWindowModel(
            store: fixture.store, defaults: defaults, pasteboard: pasteboard, calendar: calendar)
        library.state.fixedNow = clock.now
        await library.storeOpened()

        #expect(calendar.firstWeekday == 1)
        // The migrated mode is forgotten once for the Overview (add-home-dashboard D2); this check is about the rail.
        #expect(defaults.string(forKey: modeKey) == nil)
        #expect(library.state.mode == .overview)
        library.state.setMode(.timeline)
        #expect(library.state.destination == .section(.home))
        #expect(library.state.mode == .timeline)
        #expect(library.state.notice == .calendarMoved)
        #expect(library.state.visibleRowIDs.count == 4)

        let dictations = await DictationsModelTests().makeModel(fixture.store, speech: ScriptedSpeech([]).transcriber)
        let database = FakeCalendarDatabase()
        let eventTitle = "Synthetic Calendar sidebar check"
        database.add(
            FakeCalendar.event(
                FakeCalendar.fields(
                    "rolling-lens-event", title: eventTitle, start: PickerRig.date(2026, 12, 7, 19))))
        let service = CalendarService(
            store: CalendarStore(backend: FakeCalendarBackend(database: database)),
            center: NotificationCenter(), workspaceCenter: NotificationCenter())
        let section = AppDelegate.makeCalendarSection(
            library: library, service: service, settingsStore: CalendarSettingsStore(defaults: defaults),
            clock: clock, baseCalendar: calendar, localStore: fixture.store, history: nil)
        let controller = MainWindowController(model: library, dictations: dictations, calendar: section)
        let window = controller.window
        defer { window.close() }
        // Above other apps' windows, which would hide the calendar from its reads (see `showUnoccluded`).
        window.level = .floating
        try await PickerRig.activate(window)
        try await requirePickerCondition("the All time Lens menu") {
            self.lensRangeButton(in: window, titled: "All time") != nil
        }
        let menu = try #require(lensRangeButton(in: window, titled: "All time"))
        #expect(trackLensRangeMenu(menu, choosing: "Last 7 days") == ["All time"])
        let interval = DateInterval(start: PickerRig.date(2026, 12, 1), end: PickerRig.date(2026, 12, 8))
        try await requirePickerCondition("the Last 7 days Lens to apply the inclusive calendar days") {
            library.state.lens.rangePreset == .last7Days && library.state.effectiveLens.range == interval
                && self.lensRangeButton(in: window, titled: "Last 7 days") != nil
        }
        let expectedIDs = [newer, older].map { LibraryWindowState.rowID(.dictation, $0) }
        // The rail reads oldest first: each day's header and dictation, the gap
        // to now, the now line and the runway.
        #expect(library.state.visibleRowIDs == expectedIDs.reversed())
        try await openDictation(older, row: 1, rowCount: 7, using: controller, dictations: dictations)
        try await openDictation(newer, row: 3, rowCount: 7, using: controller, dictations: dictations)

        let viewMenu = MainMenu.viewMenu(controller: { controller })
        let list = try #require(viewMenu.item(withTitle: "as List"))
        let action = try #require(list.action)
        try #require(controller.validateMenuItem(list))
        try #require(NSApp.sendAction(action, to: controller, from: list))
        try await requirePickerCondition("Home List to retain Last 7 days") {
            library.state.mode == .list && library.state.lens.rangePreset == .last7Days
                && library.state.effectiveLens.range == interval
                && self.lensRangeButton(in: window, titled: "Last 7 days") != nil
        }
        #expect(defaults.string(forKey: modeKey) == "list")
        #expect(library.state.visibleRowIDs == expectedIDs)
        try await openDictation(newer, row: 0, rowCount: 2, using: controller, dictations: dictations)
        try await openDictation(older, row: 1, rowCount: 2, using: controller, dictations: dictations)

        #expect(section.activatePeriodTitle == nil)
        let primary = library.state.registry.visibleSections(in: .primary)
        let calendarRow = try #require(primary.firstIndex(of: .calendar))
        try await requirePickerCondition("the mounted Calendar sidebar row") {
            guard let table = self.sidebarTable(in: window), table.numberOfRows > calendarRow else { return false }
            return table.rowView(atRow: calendarRow, makeIfNecessary: false)?.window === window
        }
        let sidebar = try #require(sidebarTable(in: window))
        try clickRow(calendarRow, in: sidebar, window: window)
        try await requirePickerCondition("the sidebar click to mount Calendar and load its synthetic event") {
            library.state.destination == .section(.calendar) && section.activatePeriodTitle != nil
                && section.model.occurrences.values.contains { $0.title == eventTitle }
        }
    }

    @Test(.disabled(if: ProcessInfo.processInfo.environment["HALO_SKIP_CAPTURE_TESTS"] == "1"))
    func sourcesCanBeOpenedFromTheSidebarWithoutTakingAPrimaryShortcut() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let suite = "VaultSidebarTest.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let registry = LibrarySectionRegistry(shipped: LibrarySectionRegistry.shipping.shipped.union([.sources]))
        let library = LibraryWindowModel(store: fixture.store, registry: registry, defaults: defaults)
        await library.storeOpened()
        let controller = MainWindowController(model: library, sources: { AnyView(Text("Synthetic source")) })
        let window = controller.window
        defer { window.close() }
        try await PickerRig.activate(window)
        try await requirePickerCondition("the mounted last sidebar row") {
            guard let table = self.sidebarTable(in: window), table.numberOfRows > 0 else { return false }
            return table.rowView(atRow: table.numberOfRows - 1, makeIfNecessary: false)?.window === window
        }
        let table = try #require(sidebarTable(in: window))
        try clickRow(table.numberOfRows - 1, in: table, window: window)
        try await requirePickerCondition("the Sources sidebar row to open its section") {
            library.state.destination == .section(.sources) && library.state.ownedSections.contains(.sources)
        }
        #expect(registry.primaryShortcutDigit(for: .sources) == nil)
        #expect(
            registry.primaryShortcutDigit(for: .notes)
                == LibrarySectionRegistry.shipping.primaryShortcutDigit(for: .notes))
    }

    private func openDictation(
        _ id: String, row: Int, rowCount: Int, using controller: MainWindowController, dictations: DictationsModel
    ) async throws {
        let window = controller.window
        let library = controller.model
        try await requirePickerCondition("the Home table row for \(id) to be mounted") {
            window.contentView?.layoutSubtreeIfNeeded()
            guard let table = collectionTable(in: window), table.numberOfRows == rowCount else { return false }
            return table.action == NSSelectorFromString("didClick:")
                && table.rowView(atRow: row, makeIfNecessary: false)?.window === window
        }
        let table = try #require(collectionTable(in: window))
        // The rail opens at now, which can leave the older day under the Lens bar.
        table.scrollRowToVisible(max(0, row - 1))
        try await Task.sleep(for: .milliseconds(200))
        try clickRow(row, in: table, window: window)
        try await requirePickerCondition("one click to open dictation \(id) from Home") {
            library.state.path == [.item(.dictation, id)] && dictations.state.detail?.id == id
        }
        #expect(library.state.destination == .section(.home))
        controller.perform(.back)
        try #require(library.state.path.isEmpty)
    }

    private func sidebarTable(in window: NSWindow) -> NSTableView? {
        guard let content = window.contentView,
            let split = allViews(in: content).compactMap({ $0 as? NSSplitView }).first,
            let sidebar = split.arrangedSubviews.first
        else { return nil }
        return allViews(in: sidebar).compactMap { $0 as? NSTableView }.first
    }

    private func clickRow(_ row: Int, in table: NSTableView, window: NSWindow) throws {
        try #require(NSApp.isActive && window.isKeyWindow && table.window === window)
        let rect = table.rect(ofRow: row).intersection(table.visibleRect)
        try #require(!rect.isEmpty)
        let point = table.convert(NSPoint(x: rect.minX + min(rect.width / 2, 100), y: rect.midY), to: nil)
        let click = try [NSEvent.EventType.leftMouseDown, .leftMouseUp].map { type in
            try #require(
                NSEvent.mouseEvent(
                    with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1,
                    pressure: type == .leftMouseUp ? 0 : 1))
        }
        // The native table can track mouse-up from inside mouse-down. Queue both events before yielding.
        for event in click { NSApp.postEvent(event, atStart: false) }
    }
}
