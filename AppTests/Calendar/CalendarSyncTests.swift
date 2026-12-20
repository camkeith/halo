import AppKit
import Foundation
import HaloCore
import SwiftUI
import Synchronization
import Testing

@testable import Halo

/// The live sync rules (add-calendar-views D9, L6, reviews E5, E6, E10, E11): the observer while visible, coalescing,
/// refresh sources, time refetches, prefetch for the day strip, fetch generations and the 5-minute drop. Timers run
/// on a `TestClock`; fetch delays are real, inside the fake backend.
@MainActor @Suite struct CalendarSyncTests {
    let database = FakeCalendarDatabase()
    let backend: FakeCalendarBackend
    let clock = TestClock()
    let center = NotificationCenter()
    let workspace = NotificationCenter()
    let service: CalendarService
    let week = DateInterval(start: FakeCalendar.date(7), end: FakeCalendar.date(14))

    init() {
        backend = FakeCalendarBackend(database: database)
        let clock = clock
        service = CalendarService(
            store: CalendarStore(backend: backend),
            clock: CalendarSyncClock(now: { clock.now.offset }, sleep: { try await clock.sleep(for: $0) }),
            center: center, workspaceCenter: workspace)
    }

    private var fetches: Int { backend.fetchCount }
    private var refreshes: Int { backend.counters.withLock { $0.sourceRefreshes } }

    /// Shows Week and waits for its first fetch to apply.
    private func appear(_ interval: DateInterval? = nil) async {
        service.updateVisibility(sectionShown: true, windowVisible: true)
        service.show(interval ?? week, scale: .days)
        #expect(await eventually { service.cache.covers(interval ?? week) })
    }

    /// Lets pending main-actor work and the store queue settle.
    private func settle() async {
        for _ in 0..<5 {
            await service.store.forget(UUID())
            await Task.yield()
        }
    }

    private func advance(_ milliseconds: Int) {
        clock.advance(by: .milliseconds(milliseconds))
    }

    /// Posts one change message and waits for its coalescing timer to start.
    private func postChange() async {
        backend.postChange()
        #expect(await eventually { clock.sleepers == 1 })
    }

    private func days(_ count: Int, from interval: DateInterval) -> DateInterval {
        let calendar = Calendar.current
        return DateInterval(
            start: calendar.date(byAdding: .day, value: count, to: interval.start)!,
            end: calendar.date(byAdding: .day, value: count, to: interval.end)!)
    }

    // MARK: Coalescing

    @Test func fiveMessagesIn100msMakeOneFetch120msAfterTheLast() async {
        await appear()
        let base = fetches
        for index in 0..<5 {
            if index > 0 { advance(25) }
            await postChange()
        }
        advance(119)
        await settle()
        #expect(fetches == base)
        advance(1)
        #expect(await eventually { fetches == base + 1 })
        await settle()
        #expect(fetches == base + 1)
    }

    @Test func messagesEvery100msFetchWithin500msOfTheFirst() async {
        await appear()
        let base = fetches
        await postChange()
        for _ in 0..<4 {
            advance(100)
            await postChange()
        }
        // 400 ms after the first message: still coalescing.
        await settle()
        #expect(fetches == base)
        advance(100)
        #expect(await eventually { fetches == base + 1 })
    }

    @Test func aMessageDuringAFetchMakesExactlyOneMore() async {
        await appear()
        backend.counters.withLock { $0.fetchDelay = .milliseconds(200) }
        let base = fetches
        service.refreshCommand()
        #expect(await eventually { fetches == base + 1 })
        for _ in 0..<3 { backend.postChange() }
        #expect(clock.sleepers == 0)
        #expect(await eventually { fetches == base + 2 })
        try? await Task.sleep(for: .milliseconds(450))
        #expect(fetches == base + 2)
    }

    // MARK: Observer and visibility

    @Test func aMountedCalendarInAnUnshownMainWindowDoesNotObserveOrTick() async {
        _ = NSApplication.shared
        let defaults = UserDefaults(suiteName: "CalendarSyncTests.\(UUID())")!
        let library = LibraryWindowModel(
            store: nil, defaults: defaults, currentDate: { FakeCalendar.date(8, 9) }, notificationCenter: center,
            workspaceNotificationCenter: workspace)
        let minuteClock = LibraryCalendarClock(library: library)
        let section = CalendarSection(
            model: CalendarModel(service: service, period: CalendarPeriod(view: .week, interval: week)),
            settingsStore: CalendarSettingsStore(defaults: defaults), clock: minuteClock,
            router: CalendarFixtureRouter(), datePicker: SystemCalendarDatePickerProvider())
        let controller = MainWindowController(
            model: library, calendar: section)
        controller.window.setFrameAutosaveName("")
        #expect(!controller.window.occlusionState.contains(.visible))

        // This is the same lifecycle entry used by the Calendar root's onAppear.
        section.setVisible(true)
        defer { section.setVisible(false) }
        #expect(!minuteClock.isSurfaceVisible)
        await settle()
        #expect(backend.observers.count == 0)
        #expect(fetches == 0)

        // Simulate an uncovered window without ordering a window front in the test runner.
        section.setWindowVisible(true)
        #expect(minuteClock.isSurfaceVisible)
        #expect(await eventually { backend.observers.count == 1 && service.cache.covers(week) })
        let beforeCover = fetches

        // The controller reads the actual (not visible) state of its window on the occlusion callback.
        controller.windowDidChangeOcclusionState(
            Notification(name: NSWindow.didChangeOcclusionStateNotification, object: controller.window))
        #expect(!minuteClock.isSurfaceVisible)
        #expect(backend.observers.count == 0)
        backend.postChange()
        await settle()
        #expect(fetches == beforeCover)

        section.setWindowVisible(true)
        #expect(minuteClock.isSurfaceVisible)
        #expect(await eventually { backend.observers.count == 1 && fetches == beforeCover + 1 })
    }

    @Test func theObserverRunsOnlyWhileVisible() async {
        await appear()
        #expect(await eventually { backend.observers.count == 1 })

        service.updateVisibility(sectionShown: false, windowVisible: true)
        #expect(backend.observers.count == 0)
        let hiddenBase = fetches
        backend.postChange()
        await settle()
        #expect(await eventually { clock.sleepers == 1 })  // only the 5-minute drop
        #expect(fetches == hiddenBase)

        service.updateVisibility(sectionShown: true, windowVisible: true)
        #expect(await eventually { backend.observers.count == 1 })
        #expect(await eventually { fetches == hiddenBase + 1 })

        // The window is fully covered, then uncovered.
        service.updateVisibility(sectionShown: true, windowVisible: false)
        #expect(backend.observers.count == 0)
        service.updateVisibility(sectionShown: true, windowVisible: true)
        #expect(await eventually { backend.observers.count == 1 })
        #expect(await eventually { fetches == hiddenBase + 2 })
    }

    @Test func appearingRefetchesAndShowsAChangeMadeWhileHidden() async throws {
        database.add(FakeCalendar.event(FakeCalendar.fields("a", title: "Plan", start: FakeCalendar.date(8, 14))))
        await appear()
        #expect(service.cache.occurrences.values.map(\.title) == ["Plan"])
        service.updateVisibility(sectionShown: false, windowVisible: true)
        database.update(itemID: "a") { $0.fields.title = "Plan review" }
        service.updateVisibility(sectionShown: true, windowVisible: true)
        #expect(await eventually { service.cache.occurrences.values.map(\.title) == ["Plan review"] })
    }

    @Test(arguments: [false, true])
    func refreshResolvesNewUniqueHiddenCalendarWithoutNotification(manual: Bool) async throws {
        let replacement = FakeCalendar.calendar("replacement", title: "Work")
        let other = FakeCalendar.calendar("other", title: "Work")
        database.state.withLock { $0.calendars = [replacement, other] }
        database.add(
            FakeCalendar.event(
                FakeCalendar.fields("event", calendar: replacement.id, start: FakeCalendar.date(8, 14), hasNotes: true),
                notes: "Fixture note"))
        service.setHidden([HiddenCalendar(CalendarEventMapper.calendarInfo(FakeCalendar.work))])
        await appear()
        try #require(service.cache.occurrences.count == 1)
        let notesBefore = backend.counters.withLock { $0.noteReads }
        if !manual { service.updateVisibility(sectionShown: false, windowVisible: true) }
        let renamed = FakeCalendar.calendar(other.id, title: "Personal")
        database.state.withLock { $0.calendars = [replacement, renamed] }

        if manual {
            service.refreshCommand()
        } else {
            service.updateVisibility(sectionShown: true, windowVisible: true)
        }
        try #require(await eventually { service.hiddenCalendarIDs == [replacement.id] })
        #expect(service.cache.occurrences.isEmpty)
        #expect(backend.counters.withLock { $0.fetches.last?.calendarIDs } == [other.id])
        #expect(backend.counters.withLock { $0.noteReads } == notesBefore)
    }

    @Test func accessRevokedWhileRunningDropsEverything() async {
        database.add(FakeCalendar.event(FakeCalendar.fields("a", start: FakeCalendar.date(8, 14))))
        await appear()
        #expect(service.cache.occurrences.count == 1)
        database.setAuthorization(.denied)
        backend.postChange()
        #expect(await eventually { service.access == .denied })
        #expect(service.cache.occurrences.isEmpty)
        #expect(backend.observers.count == 0)
    }

    @Test func aFailedFetchKeepsWhatIsDrawnAndTryAgainFetches() async {
        database.add(FakeCalendar.event(FakeCalendar.fields("a", start: FakeCalendar.date(8, 14))))
        await appear()
        backend.counters.withLock { $0.failFetches = true }
        service.refreshCommand()
        #expect(await eventually { service.fetchFailed })
        #expect(service.cache.occurrences.count == 1)
        backend.counters.withLock { $0.failFetches = false }
        service.retry()
        #expect(await eventually { !service.fetchFailed })
    }

    // MARK: Refresh sources

    @Test func refreshSourcesOnActivationAppearWakeAndCommandOnly() async {
        await appear()
        #expect(await eventually { refreshes == 1 })

        center.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        workspace.post(name: NSWorkspace.didWakeNotification, object: nil)
        await settle()
        #expect(refreshes == 1)  // within the minute

        advance(61_000)
        center.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        #expect(await eventually { refreshes == 2 })
        advance(61_000)
        workspace.post(name: NSWorkspace.didWakeNotification, object: nil)
        #expect(await eventually { refreshes == 3 })

        service.refreshCommand()
        service.refreshCommand()
        #expect(await eventually { refreshes == 5 })

        advance(61_000)
        service.updateVisibility(sectionShown: false, windowVisible: true)
        service.updateVisibility(sectionShown: true, windowVisible: true)
        #expect(await eventually { refreshes == 6 })

        // An hour of idling while visible: no timer refreshes or fetches.
        await settle()
        let idleFetches = fetches
        #expect(clock.sleepers == 0)
        advance(3_600_000)
        await settle()
        #expect(refreshes == 6)
        #expect(fetches == idleFetches)
    }

    // MARK: Time

    @Test func timeZoneClockAndDayChangesRefetch() async {
        await appear()
        var expected = fetches
        for name in [Notification.Name.NSSystemTimeZoneDidChange, .NSSystemClockDidChange, .NSCalendarDayChanged] {
            center.post(name: name, object: nil)
            expected += 1
            #expect(await eventually { fetches == expected })
            await settle()
        }
        #expect(fetches == expected)
    }

    // MARK: Prefetch and the day strip

    @Test func dayAndWeekKeep14DaysLoadedEachSide() async {
        await appear()
        let fetched = backend.counters.withLock { $0.fetches.last!.interval }
        let calendar = Calendar.current
        #expect(fetched.start <= calendar.date(byAdding: .day, value: -14, to: week.start)!)
        #expect(fetched.end >= calendar.date(byAdding: .day, value: 14, to: week.end)!)
        #expect(service.cache.covers(days(7, from: week)))
        #expect(service.cache.covers(days(-7, from: week)))
    }

    @Test func aFetchAheadStartsAfterTheStripMoves7Days() async {
        await appear()
        let base = fetches
        service.show(days(6, from: week), scale: .days)
        await settle()
        #expect(fetches == base)
        service.show(days(7, from: week), scale: .days)
        #expect(await eventually { fetches == base + 1 })
    }

    @Test func aFlickNeverShowsAColumnWithoutItsEvents() async {
        for day in -30...60 {
            let start = Calendar.current.date(byAdding: .day, value: day, to: FakeCalendar.date(7, 10))!
            database.add(FakeCalendar.event(FakeCalendar.fields("d\(day)", start: start)))
        }
        backend.counters.withLock { $0.fetchDelay = .milliseconds(50) }
        await appear()
        let base = fetches
        let target = days(14, from: week)
        #expect(service.cache.covers(target))
        #expect(service.cache.occurrences(in: target).count == 7)
        service.show(target, scale: .days)
        #expect(await eventually { fetches == base + 1 })
    }

    @Test(arguments: [-1, 1])
    func twoFlicksDuringSlowFetchesNeverShowAnEmptyColumnOrDropAResult(direction: Int) async throws {
        _ = NSApplication.shared
        let calendar = Calendar.current
        for day in -40...40 {
            let start = calendar.date(byAdding: .day, value: day, to: FakeCalendar.date(7, 10))!
            database.add(FakeCalendar.event(FakeCalendar.fields("d\(day)", start: start)))
        }
        let model = CalendarModel(
            service: service, period: CalendarPeriod(view: .week, interval: week),
            accessibility: { CalendarAccessibility(reduceMotion: false, increaseContrast: false) })
        await appear()
        try #require(await eventually { model.occurrences.count >= 35 })
        let host = NSHostingView(
            rootView: CalendarDayWeekView(
                model: model, settings: CalendarSettings(), calendar: calendar, now: week.start, isFocused: true))
        host.frame = NSRect(x: 0, y: 0, width: 960, height: 640)
        host.layoutSubtreeIfNeeded()
        let strip = try #require(findDayStrip(in: host))
        let width = strip.configuration.columnWidth
        let origin = strip.offset
        let delta = CGFloat(-direction) * width
        let held = holdNextEventSnapshot()
        defer { held.release.signal() }

        strip.handle(DayStripScrollSample(dx: delta, dy: 0, phase: .began, time: 1))
        strip.handle(DayStripScrollSample(dx: 6 * delta, dy: 0, phase: .changed, time: 1.02))
        try #require(await eventually { held.entered.withLock { $0 } }, "Fetch starts before the gesture settles")
        #expect(model.period.interval == week)
        strip.handle(DayStripScrollSample(dx: 0, dy: 0, phase: .ended, time: 1.03))
        strip.finishSpring()
        #expect(abs(strip.offset - (origin - 14 * delta)) < 0.001)
        expectEveryDayHasItsEvent(model: model)
        let edge = strip.offset
        strip.handle(DayStripScrollSample(dx: delta, dy: 0, phase: .began, time: 2))
        strip.handle(DayStripScrollSample(dx: 8 * delta, dy: 0, phase: .changed, time: 2.02))
        #expect(strip.offset == edge)
        strip.handle(DayStripScrollSample(dx: 0, dy: 0, phase: .ended, time: 2.03))
        strip.finishSpring()
        #expect(strip.offset == edge)
        expectEveryDayHasItsEvent(model: model)
        held.release.signal()

        let next = days(direction * 21, from: week)
        let nextLastDay = direction > 0 ? 27 : -21
        let nextKey = OccurrenceKey(itemID: "d\(nextLastDay)", instance: .single)
        try #require(await eventually { service.cache.covers(next) && model.occurrences[nextKey] != nil })
        host.layoutSubtreeIfNeeded()
        strip.handle(DayStripScrollSample(dx: delta, dy: 0, phase: .began, time: 3))
        strip.handle(DayStripScrollSample(dx: 6 * delta, dy: 0, phase: .changed, time: 3.02))
        strip.handle(DayStripScrollSample(dx: 0, dy: 0, phase: .ended, time: 3.03))
        strip.finishSpring()
        let traveled = calendar.dateComponents([.day], from: week.start, to: model.period.interval.start).day!
        #expect(direction * traveled >= 21)
        expectEveryDayHasItsEvent(model: model)
    }

    private func expectEveryDayHasItsEvent(model: CalendarModel) {
        let calendar = Calendar.current
        let start = model.period.interval.start
        let covered = service.cache.covers(model.period.interval)
        #expect(covered)
        for column in 0..<7 {
            let day = calendar.date(byAdding: .day, value: column, to: start)!
            let offset = calendar.dateComponents([.day], from: week.start, to: day).day!
            let key = OccurrenceKey(itemID: "d\(offset)", instance: .single)
            #expect(model.occurrences[key] != nil)
        }
    }

    private func findDayStrip(in view: NSView) -> DayStripScrollView? {
        if let strip = view as? DayStripScrollView { return strip }
        for subview in view.subviews { if let strip = findDayStrip(in: subview) { return strip } }
        return nil
    }

    // MARK: Generations

    @Test func anOlderResultForTheSameIntervalIsIgnored() {
        let december = DateInterval(start: FakeCalendar.date(1), end: FakeCalendar.date(31))
        let old = occurrence("a", title: "Old", day: 8)
        let new = occurrence("a", title: "New", day: 8)
        var cache = CalendarOccurrenceCache()
        let newer = cache.apply(CalendarFetch(generation: 5, interval: december, occurrences: [new]))
        let older = cache.apply(CalendarFetch(generation: 4, interval: december, occurrences: [old]))
        #expect(newer)
        #expect(!older)
        #expect(cache.occurrences.values.map(\.title) == ["New"])
    }

    @Test func anOlderResultIsMergedForDaysNoNewerFetchCovered() {
        let december = DateInterval(start: FakeCalendar.date(1), end: FakeCalendar.date(31))
        let lateDecember = DateInterval(start: FakeCalendar.date(15), end: FakeCalendar.date(31))
        var cache = CalendarOccurrenceCache()
        cache.apply(CalendarFetch(generation: 5, interval: lateDecember, occurrences: [occurrence("late", day: 20)]))
        let older = CalendarFetch(
            generation: 4, interval: december,
            occurrences: [
                occurrence("early", day: 3), occurrence("gone", day: 22), occurrence("late", title: "Stale", day: 20),
            ])
        let applied = cache.apply(older)
        #expect(applied)
        #expect(Set(cache.occurrences.keys.map(\.itemID)) == ["early", "late"])
        #expect(cache.occurrences.values.first { $0.key.itemID == "late" }?.title == "Event")
        #expect(cache.covers(december))
    }

    @Test func removalIsPerFetchedIntervalAndNeverMeansDeleted() {
        var cache = CalendarOccurrenceCache()
        let firstWeek = DateInterval(start: FakeCalendar.date(1), end: FakeCalendar.date(8))
        let secondWeek = DateInterval(start: FakeCalendar.date(8), end: FakeCalendar.date(15))
        cache.apply(
            CalendarFetch(
                generation: 1, interval: DateInterval(start: FakeCalendar.date(1), end: FakeCalendar.date(15)),
                occurrences: [occurrence("a", day: 3), occurrence("b", day: 10)]))
        cache.apply(CalendarFetch(generation: 2, interval: firstWeek, occurrences: []))
        #expect(cache.occurrences.keys.map(\.itemID) == ["b"])
        cache.apply(CalendarFetch(generation: 3, interval: secondWeek, occurrences: [occurrence("b", day: 10)]))
        #expect(cache.occurrences.keys.map(\.itemID) == ["b"])
    }

    @Test(.serialized, arguments: [false, true])
    func hidingCalendarDropsVisibleDetailsAndRejectsAnOlderFetch(identifierChanged: Bool) async throws {
        _ = NSApplication.shared
        let personal = FakeCalendar.calendar("personal", title: "Personal")
        let work = identifierChanged ? FakeCalendar.calendar("work-new", title: "Work") : FakeCalendar.work
        database.state.withLock { $0.calendars = [work, personal] }
        let review = OccurrenceKey(itemID: "review", instance: .single)
        let neighbor = OccurrenceKey(itemID: "neighbor", instance: .single)
        let kept = OccurrenceKey(itemID: "kept", instance: .single)
        database.add(
            FakeCalendar.event(
                FakeCalendar.fields("review", calendar: work.id, start: FakeCalendar.date(8, 14), hasAttendees: true),
                participants: .init(
                    organizer: nil, attendees: [FakeCalendar.person("Guest", email: "guest@example.com")])),
            FakeCalendar.event(FakeCalendar.fields("neighbor", calendar: work.id, start: FakeCalendar.date(2, 14))),
            FakeCalendar.event(FakeCalendar.fields("kept", calendar: personal.id, start: FakeCalendar.date(8, 15))))
        let model = CalendarModel(
            service: service, period: CalendarPeriod(view: .week, interval: week),
            accessibility: { CalendarAccessibility(reduceMotion: true, increaseContrast: false) })
        let defaults = try #require(UserDefaults(suiteName: "CalendarSyncTests.\(UUID())"))
        let section = CalendarSection(
            model: model, settingsStore: CalendarSettingsStore(defaults: defaults),
            clock: FakeCalendarClock(now: FakeCalendar.date(8, 14)),
            router: CalendarFixtureRouter(), datePicker: SystemCalendarDatePickerProvider())
        await appear()
        try #require(
            await eventually {
                Set(model.occurrences.keys) == [review, neighbor, kept] && service.todayOccurrences?.count == 2
            })
        let window = NSWindow(
            contentRect: NSRect(x: 240, y: 240, width: 320, height: 300), styleMask: [.titled], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        let anchor = NSView(frame: NSRect(x: 50, y: 90, width: 100, height: 40))
        try #require(window.contentView).addSubview(anchor)
        window.orderFront(nil)
        defer {
            section.popovers.dismissEvent(at: anchor)
            window.close()
        }
        try #require(await eventually { window.isVisible })
        model.selection = .event(review)
        let event = try #require(model.occurrences[review])
        section.popovers.openWeekEvent(event, in: model, calendar: section.calendar, at: anchor)
        let child = try #require(window.childWindows?.first(where: { $0.isVisible }))
        let detail = CalendarEventPopoverView(
            model: model, source: .week(review), calendar: section.calendar, close: {})
        try #require(await eventually { model.presentedEventDetail?.invitees.map(\.displayName) == ["Guest"] })
        #expect(detail.currentEvent?.key == review)

        let stale = holdNextEventSnapshot()
        defer { stale.release.signal() }
        service.refreshCommand()
        try #require(await eventually { stale.entered.withLock { $0 } })
        var clickedCalendar = try #require(service.calendars.first { $0.id == work.id })
        if identifierChanged { clickedCalendar.id = FakeCalendar.work.id }
        CalendarVisibility.click(clickedCalendar, .plain, in: section)
        #expect(Set(service.cache.occurrences.keys) == [kept])
        #expect(service.cache.covers(week))
        #expect(Set(model.occurrences.keys) == [kept])
        #expect(model.selection == nil)
        #expect(model.openPopover == nil)
        #expect(model.presentedEventDetail == nil)
        #expect(detail.currentEvent == nil)
        #expect(!child.isVisible)

        // The old control's action may arrive before SwiftUI removes the block.
        section.popovers.openWeekEvent(event, in: model, calendar: section.calendar, at: anchor)
        #expect(model.openPopover == nil)
        #expect(window.childWindows?.contains(where: \.isVisible) != true)

        database.update(itemID: "kept") { $0.fields.title = "Fresh personal event" }
        let fresh = holdNextEventSnapshot()
        defer { fresh.release.signal() }
        stale.release.signal()
        try #require(await eventually { fresh.entered.withLock { $0 } })
        #expect(Set(service.cache.occurrences.keys) == [kept])
        #expect(Set(model.occurrences.keys) == [kept])
        #expect(model.presentedEventDetail == nil)
        fresh.release.signal()
        try #require(await eventually { model.occurrences[kept]?.title == "Fresh personal event" })
        #expect(Set(model.occurrences.keys) == [kept])
    }

    @Test func catalogChangeClosesAnOpenEventWhenItsCalendarBecomesHidden() async throws {
        let replacement = FakeCalendar.calendar("replacement", title: "Work")
        let other = FakeCalendar.calendar("other", title: "Work")
        database.state.withLock { $0.calendars = [replacement, other] }
        database.add(
            FakeCalendar.event(
                FakeCalendar.fields(
                    "event", calendar: replacement.id, start: FakeCalendar.date(8, 14), hasNotes: true,
                    hasAttendees: true),
                participants: .init(
                    organizer: nil, attendees: [FakeCalendar.person("Fixture guest", email: "guest@example.com")]),
                notes: "Fixture note"))
        let model = CalendarModel(
            service: service, period: CalendarPeriod(view: .week, interval: week),
            accessibility: { CalendarAccessibility(reduceMotion: true, increaseContrast: false) })
        model.setHiddenCalendars([HiddenCalendar(CalendarEventMapper.calendarInfo(FakeCalendar.work))])
        await appear()
        let key = OccurrenceKey(itemID: "event", instance: .single)
        try #require(await eventually { model.occurrences[key] != nil })
        let event = try #require(model.occurrences[key])
        let presenter = CalendarPopoverCoordinator()
        let window = NSWindow(
            contentRect: NSRect(x: 240, y: 240, width: 420, height: 340), styleMask: [.titled], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        let anchor = NSView(frame: NSRect(x: 100, y: 140, width: 100, height: 40))
        try #require(window.contentView).addSubview(anchor)
        window.orderFront(nil)
        defer {
            presenter.dismissGridPopovers()
            window.close()
        }
        model.selection = .event(key)
        presenter.openWeekEvent(event, in: model, calendar: .current, at: anchor)
        let visibleChild = window.childWindows?.first(where: \.isVisible)
        let child = try #require(visibleChild)
        try #require(await eventually { model.presentedEventDetail?.invitees.count == 1 })
        #expect(model.presentedEventDetail?.notes == "Fixture note")
        let readsBefore = backend.counters.withLock { $0.attendeeReads }

        let renamed = FakeCalendar.calendar(other.id, title: "Personal")
        database.state.withLock { $0.calendars = [replacement, renamed] }
        await postChange()
        advance(120)
        try #require(await eventually { service.hiddenCalendarIDs == [replacement.id] })
        #expect(model.occurrences.isEmpty)
        #expect(model.openPopover == nil)
        let detailWasCleared = model.presentedEventDetail == nil
        #expect(detailWasCleared)
        #expect(model.selection == nil)
        #expect(await eventually { !child.isVisible })
        #expect(backend.counters.withLock { $0.attendeeReads } == readsBefore)
    }

    // MARK: Cache lifetime

    @Test(arguments: [CalendarService.Scale.days, .month, .year])
    func distantJumpsKeepOnlyTheCurrentPrefetch(scale: CalendarService.Scale) async throws {
        let periods = [week, days(1_500, from: week), days(-1_500, from: week)]
        let today = DateInterval(start: FakeCalendar.date(8), end: FakeCalendar.date(9))
        service.showToday(today, in: .current)
        for (index, period) in periods.enumerated() {
            let prefetch = CalendarService.fetchInterval(for: period, scale: scale)
            let shown = Calendar.current.date(byAdding: .day, value: 1, to: period.start)!
            database.add(FakeCalendar.event(FakeCalendar.fields("shown-\(index)", start: shown)))
            database.add(
                FakeCalendar.event(
                    FakeCalendar.fields("prefetched-\(index)", start: prefetch.end.addingTimeInterval(-3_600))))
        }
        service.updateVisibility(sectionShown: true, windowVisible: true)
        for (index, period) in periods.enumerated() {
            service.show(period, scale: scale)
            let prefetch = CalendarService.fetchInterval(for: period, scale: scale)
            try #require(await eventually { (scale == .year ? service.yearCache : service.cache).covers(prefetch) })
            let active = scale == .year ? service.yearCache : service.cache
            #expect(active.loaded == [prefetch])
            #expect(Set(active.occurrences.keys.map(\.itemID)) == ["shown-\(index)", "prefetched-\(index)"])
            #expect(service.todayOccurrences?.map(\.key.itemID) == ["shown-0"])
        }

        // Switching scale must not leave an inactive cache holding the last visited range.
        let other: CalendarService.Scale = scale == .year ? .days : .year
        service.show(week, scale: other)
        try #require(await eventually { (other == .year ? service.yearCache : service.cache).covers(week) })
        let inactive = other == .year ? service.cache : service.yearCache
        #expect(inactive.occurrences.isEmpty)
        #expect(inactive.loaded.isEmpty)
        #expect(inactive.latestGeneration == nil)
    }

    @Test func aDelayedFetchDoesNotRestoreAnEvictedRange() async throws {
        let old = OccurrenceKey(itemID: "old", instance: .single)
        let next = days(-100, from: week)
        database.add(FakeCalendar.event(FakeCalendar.fields(old.itemID, start: FakeCalendar.date(8, 14))))
        database.add(FakeCalendar.event(FakeCalendar.fields("next", start: next.start)))
        await appear()
        let stale = holdNextEventSnapshot()
        defer { stale.release.signal() }
        service.refreshCommand()
        try #require(await eventually { stale.entered.withLock { $0 } })
        service.show(next, scale: .days)
        #expect(service.cache.occurrences[old] == nil)
        #expect(service.cache.loaded.isEmpty)
        #expect(service.cache.latestGeneration == nil)

        let fresh = holdNextEventSnapshot()
        defer { fresh.release.signal() }
        stale.release.signal()
        try #require(await eventually { fresh.entered.withLock { $0 } })
        #expect(service.cache.occurrences.isEmpty)
        #expect(service.cache.loaded.isEmpty)
        #expect(service.cache.latestGeneration == nil)

        fresh.release.signal()
        try #require(await eventually { service.cache.covers(next) })
        #expect(Set(service.cache.occurrences.keys.map(\.itemID)) == ["next"])
        #expect(service.cache.loaded == [CalendarService.fetchInterval(for: next, scale: .days)])
    }

    @Test func eventDataIsDropped5MinutesAfterTheLastSurfaceHides() async {
        database.add(FakeCalendar.event(FakeCalendar.fields("a", start: FakeCalendar.date(8, 14))))
        await appear()
        service.updateVisibility(sectionShown: false, windowVisible: true)
        #expect(await eventually { clock.sleepers == 1 })
        advance(299_000)
        await settle()
        #expect(service.cache.occurrences.count == 1)
        advance(1_000)
        #expect(await eventually { service.cache.occurrences.isEmpty })
        #expect(service.cache.loaded.isEmpty)
    }

    enum Reopen: CaseIterable {
        case afterStaleRead, beforeStaleRead, atDeadline
    }

    @Test(arguments: Reopen.allCases)
    func aFetchStartedBeforeHiddenExpiryCannotPublish(reopen: Reopen) async throws {
        let day = DateInterval(start: FakeCalendar.date(8), end: FakeCalendar.date(9))
        let model = CalendarModel(service: service, period: CalendarPeriod(view: .week, interval: week))
        service.showToday(day, in: .current)
        database.add(FakeCalendar.event(FakeCalendar.fields("a", title: "Old", start: FakeCalendar.date(8, 14))))
        await appear()
        try #require(await eventually { model.occurrences.count == 1 && service.todayOccurrences?.count == 1 })

        let stale = holdNextEventSnapshot()
        defer { stale.release.signal() }
        service.refreshCommand()
        try #require(await eventually { stale.entered.withLock { $0 } })
        service.updateVisibility(sectionShown: false, windowVisible: true)
        try #require(await eventually { clock.sleepers == 1 })
        advance(300_000)
        if reopen == .atDeadline { service.updateVisibility(sectionShown: true, windowVisible: true) }
        try #require(await eventually { model.occurrences.isEmpty && !service.cache.covers(week) })
        #expect(service.todayOccurrences == nil)

        database.update(itemID: "a") { $0.fields.title = "Fresh" }
        let fresh = holdNextEventSnapshot()
        defer { fresh.release.signal() }
        if reopen == .beforeStaleRead { service.updateVisibility(sectionShown: true, windowVisible: true) }
        stale.release.signal()
        if reopen == .afterStaleRead {
            await settle()
            #expect(service.cache.occurrences.isEmpty)
            #expect(model.occurrences.isEmpty)
            service.updateVisibility(sectionShown: true, windowVisible: true)
        }

        try #require(await eventually { fresh.entered.withLock { $0 } })
        #expect(service.cache.loaded.isEmpty)
        #expect(service.cache.occurrences.isEmpty)
        #expect(service.yearCache.occurrences.isEmpty)
        #expect(service.todayOccurrences == nil)
        #expect(model.occurrences.isEmpty)
        fresh.release.signal()
        try #require(await eventually { model.occurrences.values.map(\.title) == ["Fresh"] })
        #expect(service.todayOccurrences?.map(\.title) == ["Fresh"])
    }

    private final class FetchGate: Sendable {
        let entered = Mutex(false)
        let release = DispatchSemaphore(value: 0)
    }

    private func holdNextEventSnapshot() -> FetchGate {
        let gate = FetchGate()
        backend.counters.withLock {
            $0.afterNextEventSnapshot = {
                gate.entered.withLock { $0 = true }
                _ = gate.release.wait(timeout: .now() + waitLimit(.seconds(10)) / .seconds(1))
            }
        }
        return gate
    }

    @Test func showingAgainWithinFiveMinutesKeepsTheCache() async {
        database.add(FakeCalendar.event(FakeCalendar.fields("a", start: FakeCalendar.date(8, 14))))
        await appear()
        service.updateVisibility(sectionShown: false, windowVisible: true)
        #expect(await eventually { clock.sleepers == 1 })
        advance(200_000)
        service.updateVisibility(sectionShown: true, windowVisible: true)
        #expect(clock.sleepers == 0)
        advance(200_000)
        await settle()
        #expect(service.cache.occurrences.count == 1)
    }

    private func occurrence(_ itemID: String, title: String = "Event", day: Int) -> CalendarOccurrence {
        CalendarOccurrence(
            key: OccurrenceKey(itemID: itemID, instance: .single), occurrenceDate: FakeCalendar.date(day, 9),
            calendarID: "work", color: FakeCalendar.blue, title: title, start: FakeCalendar.date(day, 9),
            end: FakeCalendar.date(day, 10))
    }
}
