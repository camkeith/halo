import AppKit
import HaloCore
import HaloUI
import SwiftUI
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

        fixture.backend.database.state.withLock { $0.grant = .writeOnly }
        for state in [CalendarAccessState.denied, .writeOnly] {
            fixture.backend.database.setAuthorization(state)
            await fixture.service.checkAccess()
            try #require(await eventually { fixture.button(titled: "Open System Settings") != nil })
            #expect(fixture.backend.counters.withLock { $0.accessRequests } == 0)
            let previous = fixture.workspace.opened.count
            try #require(fixture.button(titled: "Open System Settings")).performClick(nil)
            try #require(await eventually { fixture.workspace.opened.count == previous + 1 })
            #expect(fixture.backend.counters.withLock { $0.accessRequests } == (state == .writeOnly ? 1 : 0))
        }
        #expect(
            fixture.workspace.opened.map(\.absoluteString)
                == Array(
                    repeating: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars", count: 2))
        fixture.backend.database.setAuthorization(.restricted)
        await fixture.service.checkAccess()
        #expect(await eventually { fixture.button(titled: "Open System Settings") == nil })
        #expect(fixture.button(titled: "Show My Calendar") == nil)
    }

    @Test func writeOnlySettingsRecoveryRequestsFullAccessOnce() async throws {
        let fixture = try AccessFixture(authorization: .writeOnly)
        defer { fixture.close() }
        let clock = TestClock()
        let deadline = clock.now.advanced(by: .seconds(1))
        fixture.backend.counters.withLock {
            $0.beforeNextAccessRequest = { try? await clock.sleep(until: deadline, tolerance: nil) }
        }
        defer { clock.advance(by: .seconds(1)) }
        try #require(await eventually { fixture.button(titled: "Open System Settings") != nil })
        #expect(fixture.backend.counters.withLock { $0.accessRequests } == 0)
        try #require(fixture.button(titled: "Open System Settings")).performClick(nil)
        try #require(await eventually { clock.sleepers == 1 })
        #expect(await eventually { fixture.button(titled: "Open System Settings")?.isEnabled == false })
        #expect(fixture.workspace.opened.isEmpty)

        await fixture.section.openCalendarAccessSettings()
        #expect(fixture.backend.counters.withLock { $0.accessRequests } == 1)
        #expect(fixture.workspace.opened.isEmpty)
        clock.advance(by: .seconds(1))

        let key = CalendarModelHarness.key("review")
        try #require(await eventually { fixture.section.model.occurrences[key] != nil })
        #expect(fixture.service.access == .fullAccess)
        #expect(fixture.backend.counters.withLock { $0.resets } == 1)
        #expect(fixture.workspace.opened.isEmpty)
        #expect(await eventually { fixture.button(titled: "Open System Settings") == nil })
    }

    /// "Day starts at" stands beside its time. A grouped form lines up the tops, and the field is taller than the words.
    @Test func theWorkingHoursLabelsStandBesideTheirFields() async throws {
        let fixture = try AccessFixture(authorization: .fullAccess)
        defer { fixture.close() }
        let pane = fixture.pane
        fixture.window.appearance = NSAppearance(named: .aqua)
        try #require(
            await eventually {
                pane.layoutSubtreeIfNeeded()
                return CalendarSettingsTimeInput.fields(in: pane) != nil
            })
        let fields = try #require(CalendarSettingsTimeInput.fields(in: pane))
        let rep = try #require(pane.bitmapImageRepForCachingDisplay(in: pane.bounds))
        pane.cacheDisplay(in: pane.bounds, to: rep)
        let scale = CGFloat(rep.pixelsHigh) / pane.bounds.height
        for field in [fields.0, fields.1] {
            let frame = field.convert(field.bounds, to: pane)
            let middle = pane.isFlipped ? frame.midY : pane.bounds.height - frame.midY
            // The words' first capital, "D", leading in the card, which starts well before the field.
            let ink = (Int((middle - 20) * scale)...Int((middle + 20) * scale)).filter { y in
                (Int(112 * scale)..<Int(132 * scale)).contains { x in
                    (rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB)?.brightnessComponent ?? 1) < 0.5
                }
            }
            let words = CGFloat((ink.first ?? 0) + (ink.last ?? 0)) / 2 / scale
            #expect(abs(words - middle) <= 2.5, "words \(words), field \(middle)")
        }
    }

    @Test func weekNumbersCheckboxRoundTripsTheSetting() throws {
        let fixture = try AccessFixture(authorization: .fullAccess)
        defer { fixture.close() }

        let checkbox = try #require(fixture.button(titled: "Show week numbers"))
        let store = CalendarSettingsStore(defaults: fixture.defaults)
        #expect(checkbox.state == .off)
        #expect(!store.load().showWeekNumbers)

        checkbox.performClick(nil)
        #expect(fixture.section.settings.showWeekNumbers)
        #expect(store.load().showWeekNumbers)

        checkbox.performClick(nil)
        #expect(!fixture.section.settings.showWeekNumbers)
        #expect(!store.load().showWeekNumbers)
    }

    @Test(
        .enabled(if: AXIsProcessTrusted()),
        .disabled(if: ProcessInfo.processInfo.environment["HALO_SKIP_CAPTURE_TESTS"] == "1")
    )
    func weekNumbersCheckboxUpdatesTheMountedCalendar() async throws {
        let fixture = try AccessFixture(authorization: .fullAccess)
        defer { fixture.close() }
        let checkbox = try #require(fixture.button(titled: "Show week numbers"))
        let section = fixture.section
        let day = FakeCalendar.date(9)
        let calendarWindow = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1000, height: 700), styleMask: [.titled], backing: .buffered,
            defer: false)
        calendarWindow.isReleasedWhenClosed = false
        defer { calendarWindow.close() }
        calendarWindow.contentView = NSHostingView(rootView: CalendarSectionView(section: section))
        let identifier = "calendar-week-numbers-\(UUID())"
        calendarWindow.setAccessibilityIdentifier(identifier)
        calendarWindow.orderFront(nil)

        func showsWeekRows(_ count: Int) async -> Bool {
            await eventually {
                let labels = AXFrames.read(windowIdentifier: identifier).map(\.label)
                return labels.contains(section.title) && labels.filter { $0.hasPrefix("Week ") }.count == count
            }
        }

        section.show(.week, containing: day)
        try #require(await showsWeekRows(0))
        checkbox.performClick(nil)
        #expect(await showsWeekRows(1))

        section.show(.month, containing: day)
        #expect(await showsWeekRows(6))
        checkbox.performClick(nil)
        #expect(await showsWeekRows(0))

        checkbox.performClick(nil)
        try #require(await showsWeekRows(6))
        section.show(.year, containing: day)
        #expect(await showsWeekRows(0))
    }

    @Test func firstWeekdayPickerUpdatesTheMountedWeekAndMiniMonth() async throws {
        var calendar = Calendar.current
        calendar.locale = Locale(identifier: "en_US")
        calendar.firstWeekday = 2
        let fixture = try AccessFixture(authorization: .fullAccess, calendar: calendar)
        defer { fixture.close() }
        let section = fixture.section
        section.show(.week, containing: FakeCalendar.date(9))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1000, height: 700), styleMask: [.titled], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let identifier = "calendar-first-weekday-\(UUID())"
        window.setAccessibilityIdentifier(identifier)
        let content = NSHostingView(
            rootView: HStack {
                CalendarMiniMonthView(section: section)
                CalendarSectionView(section: section)
            })
        window.contentView = content
        window.orderFront(nil)

        func miniMonth(start: Date, lastDay: Date, firstWeekday: Int) -> Bool {
            content.layoutSubtreeIfNeeded()
            guard let picker = descendant(NSDatePicker.self, in: content) else { return false }
            let last = picker.dateValue.addingTimeInterval(picker.timeInterval)
            return picker.calendar?.firstWeekday == firstWeekday && picker.dateValue == start
                && section.calendar.isDate(last, inSameDayAs: lastDay)
        }
        func heading(_ left: String, isBefore right: String) -> Bool {
            let headings = AXFrames.read(windowIdentifier: identifier).filter { $0.role == "AXStaticText" }
            guard let a = headings.first(where: { $0.label == left }),
                let b = headings.first(where: { $0.label == right })
            else { return false }
            return a.frame.minX < b.frame.minX
        }

        try #require(
            await eventually { miniMonth(start: FakeCalendar.date(7), lastDay: FakeCalendar.date(13), firstWeekday: 2) }
        )
        let key = CalendarModelHarness.key("review")
        try #require(await eventually { section.model.occurrences[key] != nil })
        section.model.openPopover = .event(key)
        fixture.pane.layoutSubtreeIfNeeded()
        let choice = try #require(descendant(NSPopUpButton.self, in: fixture.pane, label: "First day of week"))
        #expect(choice.titleOfSelectedItem == "System")
        choice.selectItem(withTitle: "Sunday")
        #expect(choice.sendAction(choice.action, to: choice.target))

        let saved = CalendarSettingsStore(defaults: fixture.defaults)
        #expect(saved.load().firstWeekday == 1)
        #expect(section.model.openPopover == nil)
        #expect(section.model.period.interval.start == FakeCalendar.date(6))
        #expect(
            await eventually { miniMonth(start: FakeCalendar.date(6), lastDay: FakeCalendar.date(12), firstWeekday: 1) }
        )
        let weekday = Date.FormatStyle.dateTime.weekday(.wide).month(.wide).day()
        let verifyHeadings = AXIsProcessTrusted()
        if verifyHeadings {
            let sunday = FakeCalendar.date(6).formatted(weekday)
            let monday = FakeCalendar.date(7).formatted(weekday)
            #expect(await eventually { heading(sunday, isBefore: monday) })
        }
        section.show(.month, containing: FakeCalendar.date(9))
        let shortWeekday = Date.FormatStyle.dateTime.weekday(.abbreviated)
        let sun = FakeCalendar.date(6).formatted(shortWeekday)
        let mon = FakeCalendar.date(7).formatted(shortWeekday)
        if verifyHeadings {
            #expect(await eventually { heading(sun, isBefore: mon) })
        }

        choice.selectItem(withTitle: "System")
        #expect(choice.sendAction(choice.action, to: choice.target))
        #expect(saved.load().firstWeekday == nil)
        if verifyHeadings {
            #expect(await eventually { heading(mon, isBefore: sun) })
        }
        section.show(.week, containing: FakeCalendar.date(9))
        #expect(
            await eventually { miniMonth(start: FakeCalendar.date(7), lastDay: FakeCalendar.date(13), firstWeekday: 2) }
        )
    }

    @Test func timeZoneSupportChangesTheMountedWeekAndMiniMonth() async throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.firstWeekday = 2
        calendar.timeZone = try #require(TimeZone(identifier: "America/Los_Angeles"))
        let london = try #require(TimeZone(identifier: "Europe/London"))
        let fixture = try AccessFixture(authorization: .fullAccess, calendar: calendar)
        defer { fixture.close() }
        let section = fixture.section
        section.setDisplayZone(london)
        let monday = DateComponents(year: 2026, month: 12, day: 7)
        let localStart = try #require(calendar.date(from: monday))
        var londonCalendar = calendar
        londonCalendar.timeZone = london
        let londonStart = try #require(londonCalendar.date(from: monday))
        section.show(.week, containing: localStart)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1000, height: 700), styleMask: [.titled], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let content = NSHostingView(
            rootView: HStack {
                CalendarMiniMonthView(section: section)
                CalendarSectionView(section: section)
            })
        window.contentView = content
        window.orderFront(nil)

        func showsWeek(start: Date, zone: TimeZone) -> Bool {
            content.layoutSubtreeIfNeeded()
            let picker = descendant(NSDatePicker.self, in: content)
            let strip = section.model.weekStrip
            return picker?.timeZone == zone && picker?.dateValue == start
                && strip?.window.calendar.timeZone == zone && strip?.visibleDays.first == start
                && section.model.period.interval.start == start
        }

        func expectMountedWeek(start: Date, zone: TimeZone, sourceLocation: SourceLocation = #_sourceLocation) async {
            guard !(await eventually { showsWeek(start: start, zone: zone) }) else { return }
            Issue.record(
                "Mounted week did not converge to \(start) in \(zone.identifier)", sourceLocation: sourceLocation)
            let picker = descendant(NSDatePicker.self, in: content)
            let strip = section.model.weekStrip
            #expect(picker?.timeZone == zone, sourceLocation: sourceLocation)
            #expect(picker?.dateValue == start, sourceLocation: sourceLocation)
            #expect(strip?.window.calendar.timeZone == zone, sourceLocation: sourceLocation)
            #expect(strip?.visibleDays.first == start, sourceLocation: sourceLocation)
            #expect(section.model.period.interval.start == start, sourceLocation: sourceLocation)
        }

        let key = CalendarModelHarness.key("review")
        try #require(await eventually { showsWeek(start: localStart, zone: calendar.timeZone) })
        try #require(await eventually { section.model.occurrences[key] != nil })
        section.model.openPopover = .event(key)
        let checkbox = try #require(fixture.button(titled: "Time zone support"))
        let store = CalendarSettingsStore(defaults: fixture.defaults)
        #expect(checkbox.state == .off)
        checkbox.performClick(nil)
        #expect(store.load().timeZoneSupport)
        #expect(section.model.openPopover == nil)
        await expectMountedWeek(start: londonStart, zone: london)

        checkbox.performClick(nil)
        #expect(!store.load().timeZoneSupport)
        #expect(store.load().displayZoneID == london.identifier)
        await expectMountedWeek(start: localStart, zone: calendar.timeZone)
    }

    @Test func declinedCheckboxUpdatesTheCalendarEventCount() async throws {
        let fixture = try AccessFixture(authorization: .fullAccess)
        defer { fixture.close() }
        fixture.backend.database.add(
            FakeCalendar.event(
                FakeCalendar.fields("declined", start: FakeCalendar.date(9, 14), hasAttendees: true),
                currentUserStatus: .declined))
        let section = fixture.section
        section.show(.week, containing: FakeCalendar.date(9))
        let key = CalendarModelHarness.key("declined")
        try #require(await eventually { section.model.occurrences[key]?.ownStatus == .declined })

        let checkbox = try #require(fixture.button(titled: "Show declined events"))
        let store = CalendarSettingsStore(defaults: fixture.defaults)
        #expect(checkbox.state == .off)
        #expect(section.periodEventCount == 1)
        checkbox.performClick(nil)
        #expect(store.load().showDeclined)
        #expect(section.periodEventCount == 2)
        checkbox.performClick(nil)
        #expect(!store.load().showDeclined)
        #expect(section.periodEventCount == 1)
    }

    @Test func showInCalendarListsOnlySourcedKindsAndSharesVisibilityWithTheDayLedger() async throws {
        let item = CalendarHaloItem(
            id: "fixture-dictation", kind: .dictation, start: FakeCalendar.date(9, 11),
            end: FakeCalendar.date(9, 11, 1), title: "Synthetic dictation")
        let source = CalendarFixtureSource(kind: .dictation, items: [item])
        let fixture = try AccessFixture(authorization: .fullAccess, haloSources: [source])
        defer { fixture.close() }
        let section = fixture.section
        section.show(.day, containing: item.start)
        func ledgerItems() -> [CalendarHaloItem] {
            CalendarDayLedgerView(model: section.model, settings: section.settings, calendar: section.calendar)
                .haloItems
        }
        try #require(await eventually { ledgerItems() == [item] })
        let checkbox = try #require(fixture.button(titled: "Dictations"))
        #expect(fixture.button(titled: "Meetings") == nil)
        #expect(fixture.button(titled: "Recordings") == nil)
        for label in ["Default duration", "Default alert", "Default calendar"] {
            #expect(descendant(NSControl.self, in: fixture.pane, label: label) == nil)
        }
        #expect(checkbox.state == .on)
        let store = CalendarSettingsStore(defaults: fixture.defaults)
        checkbox.performClick(nil)
        #expect(!store.load().haloKinds.contains(.dictation))
        #expect(section.hiddenLabel == "Dictations hidden")
        #expect(ledgerItems().isEmpty)
        checkbox.performClick(nil)
        #expect(store.load().haloKinds.contains(.dictation))
        #expect(section.hiddenLabel == nil)
        #expect(ledgerItems() == [item])
    }

    @Test func workingHoursAndWeekControlsDriveTheCalendar() async throws {
        let fixture = try AccessFixture(authorization: .fullAccess)
        defer { fixture.close() }
        let section = fixture.section
        section.show(.week, containing: FakeCalendar.date(9))
        let host = NSHostingView(rootView: CalendarSectionView(section: section))
        host.frame = NSRect(x: 0, y: 0, width: 960, height: 640)
        func hasStrip(columns: Int, snap: Int) -> Bool {
            host.layoutSubtreeIfNeeded()
            guard let strip = descendant(DayStripScrollView.self, in: host) else { return false }
            return strip.configuration.periodColumns == columns && strip.configuration.unit.columns == snap
        }
        try #require(await eventually { hasStrip(columns: 7, snap: 1) })

        fixture.pane.layoutSubtreeIfNeeded()
        let (start, end) = try #require(CalendarSettingsTimeInput.fields(in: fixture.pane))
        let days = try #require(descendant(NSPopUpButton.self, in: fixture.pane, label: "Days per week"))
        let swipe = try #require(descendant(NSPopUpButton.self, in: fixture.pane, label: "Swipe moves by"))
        let weekday = try #require(descendant(NSPopUpButton.self, in: fixture.pane, label: "First day of week"))
        #expect(start.stringValue == CalendarSettingsTimeInput.formatted(8 * 60))
        #expect(end.stringValue == CalendarSettingsTimeInput.formatted(18 * 60))
        #expect(days.titleOfSelectedItem == "7")
        #expect(swipe.titleOfSelectedItem == "Day")
        #expect(weekday.titleOfSelectedItem == "System")

        try await CalendarSettingsTimeInput.enter("9:17am", in: start)
        try #require(await eventually { section.settings.dayStart == 557 })
        try await CalendarSettingsTimeInput.enter("17:43", in: end)
        try #require(await eventually { section.settings.dayEnd == 1063 })
        let grid = CalendarWeekGrid(
            days: [section.calendar.startOfDay(for: section.now)], occurrences: [], calendar: section.calendar,
            settings: section.settings, dayWidth: 112, allDayOpen: false)
        #expect(grid.grounds(column: 0, now: section.now).map(\.minutes) == [0..<557, 557..<1063, 1063..<1440])

        days.selectItem(withTitle: "5")
        #expect(days.sendAction(days.action, to: days.target))
        try #require(await eventually { hasStrip(columns: 5, snap: 1) })
        swipe.selectItem(withTitle: "Week")
        #expect(swipe.sendAction(swipe.action, to: swipe.target))
        #expect(await eventually { hasStrip(columns: 5, snap: 5) })
        let saved = CalendarSettingsStore(defaults: fixture.defaults).load()
        #expect(saved.dayStart == 557)
        #expect(saved.dayEnd == 1063)
        #expect(saved.daysPerWeek == 5)
        #expect(saved.swipeByWeek)
    }

    private func descendant<T: NSView>(_ type: T.Type, in view: NSView, label: String? = nil) -> T? {
        if let match = view as? T, label == nil || match.accessibilityLabel() == label { return match }
        return view.subviews.lazy.compactMap { descendant(type, in: $0, label: label) }.first
    }

    @MainActor private final class AccessFixture {
        let backend: FakeCalendarBackend
        let service: CalendarService
        let section: CalendarSection
        let workspace = FakeCalendarWorkspace()
        let controller: SettingsWindowController
        let defaults: UserDefaults
        let window: NSWindow
        let pane: NSView

        init(
            authorization: CalendarAccessState, calendar: Calendar = .current,
            haloSources: [any CalendarHaloItemSource] = []
        ) throws {
            let database = FakeCalendarDatabase(authorization: authorization)
            database.add(CalendarModelHarness.event("review", day: 9, hour: 11))
            backend = FakeCalendarBackend(database: database)
            service = CalendarService(
                store: CalendarStore(backend: backend), center: NotificationCenter(),
                workspaceCenter: NotificationCenter())
            let model = CalendarModel(
                service: service, period: CalendarPeriod(view: .week, interval: CalendarModelHarness.week),
                haloSources: haloSources)
            defaults = try #require(UserDefaults(suiteName: "CalendarSettingsTests.\(UUID())"))
            let library = LibraryWindowModel(store: nil, defaults: defaults)
            section = CalendarSection(
                model: model, settingsStore: CalendarSettingsStore(defaults: defaults),
                clock: FakeCalendarClock(now: FakeCalendar.date(9, 11)),
                router: CalendarDefaultRouter(workspace: workspace, library: library),
                datePicker: SystemCalendarDatePickerProvider(), calendar: calendar)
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

@MainActor enum CalendarSettingsTimeInput {
    static func fields(in pane: NSView) -> (NSTextField, NSTextField)? {
        func editableFields(in view: NSView) -> [NSTextField] {
            guard !view.isHidden else { return [] }
            if let text = view as? NSTextField, text.isEditable, !text.bounds.isEmpty {
                return [text]
            }
            return view.subviews.flatMap { editableFields(in: $0) }
        }
        let fields = editableFields(in: pane)
        // SwiftUI's grouped form exposes the row labels separately from the two native editors.
        guard fields.count == 2 else { return nil }
        let top = fields[0].convert(fields[0].bounds, to: nil).midY
        let bottom = fields[1].convert(fields[1].bounds, to: nil).midY
        guard top != bottom else { return nil }
        return top > bottom ? (fields[0], fields[1]) : (fields[1], fields[0])
    }

    static func formatted(_ minute: Int) -> String {
        DateEntryFormat.timeText(
            Date(timeIntervalSinceReferenceDate: Double(minute) * 60), timeZone: .gmt, calendar: .autoupdatingCurrent)
    }

    static func enter(_ text: String, in field: NSTextField) async throws {
        let window = try #require(field.window)
        try #require(!field.bounds.isEmpty)
        try #require(window.makeFirstResponder(field))
        try #require(await eventually { field.currentEditor() != nil })
        let editor = try #require(field.currentEditor() as? NSTextView)
        editor.selectAll(nil)
        for character in text {
            window.sendEvent(Key.character(String(character)).event(in: window))
        }
        try #require(editor.string == text)
        window.sendEvent(Key.returnKey.event(in: window))
    }
}
