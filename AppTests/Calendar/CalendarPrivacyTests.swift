import AppKit
import HaloCore
import HaloData
import OSLog
import Testing

@testable import Halo

@MainActor @Suite(.serialized) struct CalendarPrivacyTests {
    @Test func hiddenSearchDoesNotKeepEventDataPastTheCalendarCacheDeadline() async throws {
        let clock = TestClock()
        let (section, _) = makeSection(clock: clock, marker: "CalendarPrivacySearchSentinel")
        let model = section.model
        let service = model.service
        section.setVisible(true)
        section.setWindowVisible(true)
        try #require(await eventually { model.occurrences.count == 2 })
        section.beginSearch()
        await section.loadSearch(try #require(section.searchScope))
        try #require(section.searchRows(query: "CalendarPrivacySearchSentinel")?.count == 1)

        // The window becomes occluded without the search view disappearing.
        section.setWindowVisible(false)
        clock.advance(by: CalendarService.dropAfter)
        try #require(await eventually { model.occurrences.isEmpty })
        #expect(service.cache.occurrences.isEmpty)
        #expect(service.todayOccurrences == nil)
        #expect(section.searchSnapshot == nil, "A hidden search must not retain its original event payload.")
    }

    @Test func calendarReadsKeepSentinelFieldsOutOfLogsAndTheLibrary() async throws {
        let fixture = try await LibraryTestStore()
        defer { fixture.remove() }

        let library = LibraryWindowModel(store: fixture.store, defaults: LibraryTestStore.defaults())
        await library.storeOpened()
        let before = try libraryFiles(in: fixture.support)
        try #require(!before.isEmpty)

        let marker = "CalendarPrivacy\(UUID().uuidString.replacingOccurrences(of: "-", with: ""))"
        let clock = TestClock()
        let loggedAfter = Date.now
        let (section, backend) = makeSection(
            clock: clock, marker: marker, sources: [DictationCalendarSource(store: fixture.store, history: nil)])
        let model = section.model
        let controller = MainWindowController(model: library, calendar: section)
        let window = controller.window
        window.setFrameAutosaveName("")
        defer {
            section.popovers.dismissEventImmediately()
            window.close()
        }
        library.state.select(.section(.calendar))
        NSApp.activate()
        controller.show()
        let host = try #require(window.contentView)
        try #require(await eventually { window.isKeyWindow && model.occurrences.count == 2 })
        let key = CalendarModelHarness.key("private")
        let occurrence = try #require(model.occurrences[key])
        #expect(occurrence.title == "\(marker)Title")
        #expect(occurrence.location == "\(marker)Location")
        #expect(occurrence.url?.absoluteString == "https://example.invalid/\(marker)URL")
        #expect(occurrence.callLinkURL?.absoluteString == "https://meet.google.com/\(marker)Call")

        let anchor = NSView(frame: NSRect(x: 100, y: 100, width: 70, height: 30))
        host.addSubview(anchor)
        section.popovers.openWeekEvent(occurrence, in: model, calendar: section.calendar, at: anchor)
        try #require(window.childWindows?.contains(where: \.isVisible) == true)
        try #require(await eventually { model.presentedEventDetail?.invitees.map(\.displayName) == ["\(marker)Guest"] })
        #expect(model.presentedEventDetail?.notes?.contains("\(marker)Note") == true)
        section.popovers.dismissEventImmediately()
        #expect(window.childWindows?.contains(where: \.isVisible) != true)
        #expect(model.presentedEventDetail == nil)
        let other = try #require(model.occurrences[CalendarModelHarness.key("other")])
        section.popovers.openWeekEvent(other, in: model, calendar: section.calendar, at: anchor)
        try #require(await eventually { model.presentedEventDetail?.key == other.key })
        #expect(model.presentedEventDetail?.invitees.isEmpty == true)
        #expect(model.presentedEventDetail?.notes == nil)
        section.popovers.dismissEventImmediately()

        let strip = try #require(allViews(in: host).compactMap { $0 as? DayStripScrollView }.first)
        let period = model.period
        strip.handle(DayStripScrollSample(dx: -strip.configuration.columnWidth, dy: 0, phase: .began, time: 1))
        strip.handle(DayStripScrollSample(dx: 0, dy: 0, phase: .ended, time: 1.02))
        strip.finishSpring()
        try #require(model.period != period)
        let fetchCount = backend.fetchCount
        library.state.lens.query = marker
        try #require(await eventually { section.searchRows(query: marker)?.map(\.id) == [.event(key)] })
        #expect(backend.fetchCount > fetchCount)
        library.state.lens.query = ""
        try #require(await eventually { section.searchSnapshot == nil })
        #expect(model.presentedEventDetail == nil)

        let log = try OSLogStore(scope: .currentProcessIdentifier)
        let predicate = NSPredicate(format: "subsystem == %@", HaloLog.subsystem)
        var messages: [OSLogEntryLog] = []
        try #require(
            await eventually {
                messages =
                    ((try? log.getEntries(at: log.position(date: loggedAfter), matching: predicate))
                    ?? AnySequence([])).compactMap { $0 as? OSLogEntryLog }.filter { $0.date >= loggedAfter }
                return messages.contains { $0.composedMessage.hasPrefix("calendar fetch events=2 ") }
                    && messages.contains { $0.composedMessage == "calendar access state=fullAccess" }
            }, "The unified log must contain this fixture's Calendar activity.")
        #expect(!messages.contains { $0.composedMessage.contains(marker) })
        let calendarLines = messages.filter { $0.category == "calendar" }.map(\.composedMessage)
        let forms = try [
            #"calendar fetch events=\d+ ms=\d+ gen=\d+"#,
            #"calendar changed coalesced=\d+ ms=\d+"#,
            #"calendar access state=(notDetermined|fullAccess|denied|restricted|writeOnly)"#,
            #"calendar popover detail ms=\d+"#,
            #"calendar strip settle days=-?\d+ ms=\d+"#,
        ].map { try Regex($0) }
        #expect(!calendarLines.isEmpty)
        #expect(calendarLines.allSatisfy { line in forms.contains { line.wholeMatch(of: $0) != nil } })
        for scope in [SearchScope.dictation, .meeting, .note] {
            #expect(try await fixture.store.search(scope, query: marker).isEmpty)
        }
        // Compare the encrypted database and WAL, not the volatile shared-memory file. This also checks tables
        // that aren't indexed for search, without adding a database inspection API to production.
        #expect(try libraryFiles(in: fixture.support) == before)

    }

    private func libraryFiles(in support: URL) throws -> [String: Data] {
        let root = StoreLocation.root(applicationSupport: support, bundleIdentifier: "io.github.camkeith.halo.dev")
        let files = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
        return try Dictionary(
            uniqueKeysWithValues: files.filter {
                $0.lastPathComponent == "halo.db" || $0.lastPathComponent == "halo.db-wal"
            }.map { ($0.lastPathComponent, try Data(contentsOf: $0)) })
    }

    private func makeSection(clock: TestClock, marker: String, sources: [any CalendarHaloItemSource] = [])
        -> (CalendarSection, FakeCalendarBackend)
    {
        let database = FakeCalendarDatabase()
        database.add(
            FakeCalendar.event(
                FakeCalendar.fields(
                    "private", title: "\(marker)Title", start: FakeCalendar.date(9, 10),
                    location: "\(marker)Location", url: URL(string: "https://example.invalid/\(marker)URL"),
                    hasNotes: true, hasAttendees: true),
                participants: .init(
                    organizer: nil, attendees: [FakeCalendar.person("\(marker)Guest", email: "guest@example.invalid")]),
                notes: "\(marker)Note https://meet.google.com/\(marker)Call"),
            CalendarModelHarness.event("other", title: "Other event", day: 9, hour: 14))
        let backend = FakeCalendarBackend(database: database)
        let service = CalendarService(
            store: CalendarStore(backend: backend),
            clock: CalendarSyncClock(now: { clock.now.offset }, sleep: { try await clock.sleep(for: $0) }),
            center: NotificationCenter(), workspaceCenter: NotificationCenter())
        let model = CalendarModel(
            service: service, period: CalendarPeriod(view: .week, interval: CalendarModelHarness.week),
            haloSources: sources, accessibility: { CalendarAccessibility(reduceMotion: false, increaseContrast: false) }
        )
        return (
            CalendarSection(
                model: model, settingsStore: CalendarSettingsStore(defaults: LibraryTestStore.defaults()),
                clock: FakeCalendarClock(now: FakeCalendar.date(9, 11)), router: CalendarFixtureRouter(),
                datePicker: SystemCalendarDatePickerProvider()), backend
        )
    }
}
