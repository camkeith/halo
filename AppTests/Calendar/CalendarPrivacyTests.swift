import AppKit
import HaloCore
import HaloData
import OSLog
import Testing

@testable import Halo

@MainActor @Suite(.serialized) struct CalendarPrivacyTests {
    @Test func theCalendarPermissionSentenceNoLongerPromisesThatTheCalendarStaysOnThisMac() throws {
        let usage = try #require(
            Bundle.main.object(forInfoDictionaryKey: "NSCalendarsFullAccessUsageDescription") as? String)
        #expect(usage.contains("only if you allow that"))
        #expect(!usage.contains("stays on this Mac"))
    }

    /// The switch and the legal text go in together (add-calendar-editing L1): a build that can change a calendar says
    /// so, and one that cannot does not.
    @Test func thePolicyAndTermsDescribeCalendarChangesExactlyWhenThisBuildCanMakeThem() throws {
        let folder = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appending(path: "docs/legal")
        let policy = try String(contentsOf: folder.appending(path: "privacy.md"), encoding: .utf8)
        let terms = try String(contentsOf: folder.appending(path: "terms.md"), encoding: .utf8)
        #expect(policy.contains("- **Calendar changes.**") == CalendarEditing.isAvailable)
        #expect(
            policy.contains("nothing from your calendar leaves your Mac through Halo") == !CalendarEditing.isAvailable)
        #expect(terms.contains("Halo saves the events you add, change or delete") == CalendarEditing.isAvailable)
    }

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

    @Test(arguments: [true, false])
    func mountedSearchDropsItsSnapshotBeforeReplacementReadsFinish(revokeAccess: Bool) async throws {
        let marker = "CalendarScopeSentinel"
        let source = SearchScopeHaloSource(title: "\(marker) old dictation")
        let (section, backend) = makeSection(clock: TestClock(), marker: marker, sources: [source])
        let service = section.model.service
        let library = LibraryWindowModel(store: nil, defaults: LibraryTestStore.defaults())
        let controller = MainWindowController(model: library, calendar: section)
        let window = controller.window
        window.setFrameAutosaveName("")
        defer { window.close() }
        library.state.select(.section(.calendar))
        NSApp.activate()
        controller.showUnoccluded()
        try #require(await eventually { !service.calendars.isEmpty })
        let calendar = try #require(service.calendars.first)
        library.state.lens.query = marker
        try #require(await eventually { section.searchRows(query: marker)?.count == 2 })
        section.selectedSearchResult = .event(CalendarModelHarness.key("private"))

        let oldGate = SearchScopeReadGate()
        let newGate = SearchScopeReadGate()
        await source.set(title: "\(marker) old dictation", gate: oldGate)
        let oldScope = try #require(section.searchScope)
        // Keep one real search in flight even when SwiftUI cancels its own task on scope change.
        let staleRead = Task { await section.loadSearch(oldScope) }
        defer {
            staleRead.cancel()
            Task {
                await oldGate.release()
                await newGate.release()
            }
        }
        try #require(await eventually { oldGate.entered.fired })
        await source.set(title: "\(marker) new dictation", gate: newGate)

        if revokeAccess {
            backend.database.setAuthorization(.denied)
            await service.checkAccess()
        } else {
            section.setHiddenCalendars([HiddenCalendar(calendar)])
        }
        #expect(section.searchSnapshot == nil, "Purge EventKit data while the Halo source is blocked.")
        #expect(section.selectedSearchResult == nil)
        try #require(await eventually { newGate.entered.fired })

        if revokeAccess {
            backend.database.update(itemID: "private") { $0.fields.title = "\(marker) new event" }
            backend.database.setAuthorization(.fullAccess)
            await service.checkAccess()
            #expect(section.searchSnapshot == nil)
        }
        let expected = revokeAccess ? ["\(marker) new event", "\(marker) new dictation"] : ["\(marker) new dictation"]
        await newGate.release()
        try #require(await eventually { section.searchRows(query: marker)?.map(\.title) == expected })
        await oldGate.release()
        await staleRead.value
        #expect(section.searchRows(query: marker)?.map(\.title) == expected)
    }

    @Test func lateSearchCannotRestorePrivateCalendarLabelsWhileAccessIsDenied() async throws {
        let marker = "CalendarDeniedSentinel"
        let calendarName = "Private calendar label"
        let source = SearchScopeHaloSource(title: "\(marker) old dictation")
        let (section, backend) = makeSection(clock: TestClock(), marker: marker, sources: [source])
        backend.database.state.withLock { $0.calendars[0].title = calendarName }
        let model = section.model
        let service = model.service
        section.setVisible(true)
        section.setWindowVisible(true)
        defer { section.setVisible(false) }
        try #require(await eventually { model.occurrences.count == 2 })
        section.beginSearch()
        let grantedScope = try #require(section.searchScope)
        await section.loadSearch(grantedScope)
        let key = CalendarObjectKey.event(CalendarModelHarness.key("private"))
        try #require(section.searchRows(query: calendarName)?.contains { $0.id == key } == true)
        section.selectedSearchResult = key

        let oldGate = SearchScopeReadGate()
        await source.set(title: "\(marker) old dictation", gate: oldGate)
        let staleRead = Task { await section.loadSearch(grantedScope) }
        defer {
            staleRead.cancel()
            Task { await oldGate.release() }
        }
        try #require(await eventually { oldGate.entered.fired })

        backend.database.setAuthorization(.denied)
        await service.checkAccess()
        #expect(service.access == .denied)
        #expect(section.searchSnapshot == nil)
        #expect(section.selectedSearchResult == nil)
        #expect(!section.openSearchResult(query: calendarName))
        try #require(await eventually { model.occurrences.isEmpty })
        #expect(service.calendars.isEmpty)
        #expect(section.nowNext == nil)
        let fetchesAfterDenial = backend.fetchCount

        let ready = SearchScopeReadGate()
        await ready.release()
        await source.set(title: "\(marker) current dictation", gate: ready)
        await section.loadSearch(try #require(section.searchScope))
        try #require(section.searchRows(query: marker)?.map(\.title) == ["\(marker) current dictation"])
        await oldGate.release()
        await staleRead.value

        #expect(section.searchRows(query: marker)?.map(\.title) == ["\(marker) current dictation"])
        #expect(section.searchRows(query: calendarName)?.isEmpty == true)
        #expect(backend.fetchCount == fetchesAfterDenial)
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
        let captureURL = fixture.support.appending(path: "calendar-privacy.ndjson")
        let stream = Process()
        stream.executableURL = URL(filePath: "/usr/bin/log")
        stream.arguments = [
            "stream", "--level", "info", "--style", "ndjson", "--type", "log", "--timeout", "45",
            "--process", String(ProcessInfo.processInfo.processIdentifier), "--predicate",
            "subsystem == '\(HaloLog.subsystem)'",
        ]
        func stopStream() {
            if stream.isRunning {
                stream.interrupt()
                stream.waitUntilExit()
            }
        }
        defer { stopStream() }
        let launch = Result {
            guard
                FileManager.default.createFile(
                    atPath: captureURL.path, contents: nil, attributes: [.posixPermissions: 0o600])
            else { throw CocoaError(.fileWriteUnknown) }
            let output = try FileHandle(forWritingTo: captureURL)
            defer { try? output.close() }
            stream.standardOutput = output
            try stream.run()
        }
        // The probe has its own identifier so it can never satisfy the sentinel check.
        let probe = Logger(subsystem: HaloLog.subsystem, category: "calendar-privacy-test")
        func observedBoundary() async throws -> Bool {
            let token = UUID().uuidString
            let deadline = ContinuousClock.now + waitLimit(.seconds(5))
            while stream.isRunning, ContinuousClock.now < deadline {
                probe.info("calendar privacy probe \(token, privacy: .public)")
                try await Task.sleep(for: .milliseconds(50))
                if try Data(contentsOf: captureURL).range(of: Data(token.utf8)) != nil { return true }
            }
            return false
        }
        let subscribed = (try? await observedBoundary()) == true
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
        controller.showUnoccluded()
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

        for scope in [SearchScope.dictation, .meeting, .note] {
            #expect(try await fixture.store.search(scope, query: marker).isEmpty)
        }
        // Compare the encrypted database and WAL, not the volatile shared-memory file. This also checks tables
        // that aren't indexed for search, without adding a database inspection API to production.
        #expect(try libraryFiles(in: fixture.support) == before)

        try launch.get()
        let drained = try await observedBoundary()
        stopStream()
        #expect(subscribed && drained, "The live Calendar privacy capture must observe both probe boundaries.")
        let output = try String(contentsOf: captureURL, encoding: .utf8)
        var calendarLines: [String] = []
        var leaked = false
        for line in output.split(separator: "\n") where !line.hasPrefix("Filtering the log data using ") {
            let row = try #require(try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
            if row["finished"] as? Int == 1 { continue }
            // Reject loss events and unknown rows so a partial capture cannot pass its privacy assertion.
            try #require(row["eventType"] as? String == "logEvent")
            let message = try #require(row["eventMessage"] as? String)
            leaked = leaked || message.contains(marker)
            if row["category"] as? String == "calendar" { calendarLines.append(message) }
        }
        #expect(!leaked, "A Halo log message contained the Calendar fixture sentinel.")
        #expect(calendarLines.contains("calendar access state=fullAccess"))
        #expect(calendarLines.contains { $0.hasPrefix("calendar fetch events=2 ") })
        let forms = try [
            #"calendar fetch events=\d+ ms=\d+ gen=\d+"#,
            #"calendar changed coalesced=\d+ ms=\d+"#,
            #"calendar access state=(notDetermined|fullAccess|denied|restricted|writeOnly)"#,
            #"calendar popover detail ms=\d+"#,
            #"calendar strip settle days=-?\d+ ms=\d+"#,
        ].map { try Regex($0) }
        #expect(calendarLines.allSatisfy { line in forms.contains { line.wholeMatch(of: $0) != nil } })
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

private actor SearchScopeHaloSource: CalendarHaloItemSource {
    nonisolated let kind = CalendarHaloKind.dictation
    private var title: String
    private var gate: SearchScopeReadGate?

    init(title: String) { self.title = title }

    func set(title: String, gate: SearchScopeReadGate) {
        self.title = title
        self.gate = gate
    }

    func items(in interval: DateInterval) async throws -> [CalendarHaloItem] {
        // Only the year-spanning search read waits, not the grid's reads.
        guard interval.duration > 365 * 24 * 60 * 60 else { return [] }
        let capturedTitle = title
        await gate?.wait()
        let start = FakeCalendar.date(9, 11)
        return [CalendarHaloItem(id: "dictation", kind: kind, start: start, end: start, title: capturedTitle)]
    }

    nonisolated func changes() -> AsyncStream<Void> { AsyncStream { $0.finish() } }
}

private actor SearchScopeReadGate {
    nonisolated let entered = ObservationFlag()
    private var open = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        entered.fire()
        guard !open else { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func release() {
        open = true
        for waiter in waiters { waiter.resume() }
        waiters.removeAll()
    }
}
