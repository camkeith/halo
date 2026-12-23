import AppKit
import ApplicationServices
import Foundation
import HaloCore
import HaloUI
import Observation
import SwiftUI
import Testing

@testable import Halo

/// The Calendar header (add-calendar-views D3, D27, review M11, I9, N3): order, stable frames, the title, the
/// subtitle, Today, the hidden button and week numbers. Fake data, a fake clock and suite-named defaults only.
@MainActor @Suite(.serialized) struct CalendarHeaderTests {
    private var gregorian: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "en_US")
        calendar.timeZone = .current
        return calendar
    }

    // MARK: Order and frames

    @Test(
        .enabled(if: AXIsProcessTrusted()),
        .disabled(if: ProcessInfo.processInfo.environment["HALO_SKIP_CAPTURE_TESTS"] == "1")
    )
    func elementOrderIsVisualOrderAndFramesHoldAcrossMonthTitles() async throws {
        let harness = CalendarSectionHarness()
        let section = harness.section
        section.show(.month, containing: FakeCalendar.date(1, month: 5))
        let (window, identifier) = show(CalendarSectionHeader(section: section), width: 900)
        defer { window.close() }
        _ = AXFrames.read(windowIdentifier: identifier)
        try await Task.sleep(for: .milliseconds(400))
        let may = AXFrames.read(windowIdentifier: identifier)
        let controls = may.filter { ["AXButton", "AXRadioGroup", "AXPopUpButton", "AXMenuButton"].contains($0.role) }
        let labels = controls.map(\.label)
        #expect(labels.starts(with: ["Previous Month", "Today", "Next Month", "May 2026"]), "\(labels)")
        // VoiceOver's order is the visual order, left to right.
        let xs = controls.map(\.frame.minX)
        #expect(xs == xs.sorted(), "\(controls.map { ($0.label, $0.frame.minX) })")

        // A long month title moves nothing but the title.
        section.show(.month, containing: FakeCalendar.date(1, month: 9))
        try await Task.sleep(for: .milliseconds(400))
        let september = AXFrames.read(windowIdentifier: identifier)
        for label in ["Previous Month", "Today", "Next Month"] {
            let original = try #require(frame(label, in: may))
            #expect(original == frame(label, in: september), "\(label)")
        }
        let segments = may.first { $0.role == "AXRadioGroup" }?.frame
        #expect(segments != nil)
        #expect(segments == september.first { $0.role == "AXRadioGroup" }?.frame)
    }

    /// Issue #201: keyboard focus on the period title draws the calendar's own 2 pt graphite ring inside the title,
    /// with rounded corners, and nothing outside it, where the system's heavy square ring used to draw.
    @Test(.disabled(if: ProcessInfo.processInfo.environment["HALO_SKIP_CAPTURE_TESTS"] == "1"))
    func thePeriodTitleDrawsTheCalendarFocusRingNotTheSystemRing() async throws {
        let inset: CGFloat = 24
        let hosting = NSHostingView(
            rootView: PeriodTitleFocusHost(title: "December 6 to 12, 2026").padding(inset)
                .background(HaloTokens.Color.ground.color))
        let size = hosting.fittingSize
        let window = KeyableBorderlessWindow(
            contentRect: NSRect(origin: CGPoint(x: 120, y: 120), size: size), styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.hasShadow = false
        window.appearance = NSAppearance(named: .aqua)
        window.contentView = hosting
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        defer { window.close() }
        try #require(await eventually { window.isKeyWindow })
        try await Task.sleep(for: .milliseconds(600))
        guard let image = try await captureForCheck(window) else { return }
        let bitmap = NSBitmapImageRep(cgImage: image)
        let scale = CGFloat(bitmap.pixelsWide) / size.width
        func rgb(_ x: CGFloat, _ y: CGFloat) -> [Int] {
            let color = bitmap.colorAt(x: Int(x * scale), y: Int(y * scale))?.usingColorSpace(.sRGB)
            let channels = [color?.redComponent, color?.greenComponent, color?.blueComponent]
            return channels.map { Int((($0 ?? 0) * 255).rounded()) }
        }
        func distance(_ a: [Int], _ b: [Int]) -> Int { zip(a, b).map { abs($0 - $1) }.max() ?? 0 }
        let ground = rgb(4, 4)
        let title = CGRect(x: inset, y: inset, width: size.width - 2 * inset, height: size.height - 2 * inset)
        // Nothing is drawn 1 to 4 pt outside the title.
        for offset in [1.5, 2.5, 3.5] as [CGFloat] {
            for point in [
                CGPoint(x: title.minX - offset, y: title.midY), CGPoint(x: title.maxX + offset, y: title.midY),
                CGPoint(x: title.midX, y: title.minY - offset), CGPoint(x: title.midX, y: title.maxY + offset),
            ] {
                #expect(distance(rgb(point.x, point.y), ground) <= 8, "outside \(point): \(rgb(point.x, point.y))")
            }
        }
        // The ring runs 2 pt inside the title's edge, dark against the ground.
        #expect(distance(rgb(title.minX + 1, title.midY), ground) > 60, "\(rgb(title.minX + 1, title.midY))")
        #expect(distance(rgb(title.midX, title.minY + 1), ground) > 60, "\(rgb(title.midX, title.minY + 1))")
        // Its corners are rounded, so the title's corner pixel stays the ground.
        #expect(distance(rgb(title.minX + 0.5, title.minY + 0.5), ground) <= 8)
    }

    @Test func itemsKeepImproveTimelinesOrder() {
        #expect(
            CalendarHeaderItem.items(hiddenShown: true, timeZoneShown: true) == [
                .previous, .today, .next, .title, .hidden, .timeZone, .views,
            ])
        #expect(
            CalendarHeaderItem.items(hiddenShown: false, timeZoneShown: false) == [
                .previous, .today, .next, .title, .views,
            ])
        #expect(CalendarViewKind.week.chordHelp == "Week, \u{2303}\u{2318}2 or W")
    }

    // MARK: Words

    @Test func subtitleStrings() async {
        #expect(CalendarHeaderText.subtitle(count: 14, view: .week) == "14 events this week")
        #expect(CalendarHeaderText.subtitle(count: 0, view: .week) == "No events this week")
        #expect(CalendarHeaderText.subtitle(count: 1, view: .day) == "1 event this day")
        #expect(CalendarHeaderText.subtitle(count: 1_200, view: .year) == "1,200 events this year")
        let harness = CalendarSectionHarness(events: [
            CalendarModelHarness.event("review", day: 8, hour: 10),
            CalendarModelHarness.event("lunch", day: 9, hour: 12),
            CalendarModelHarness.event("next", day: 15, hour: 9),
        ])
        #expect(await harness.model.drawn(["review", "lunch", "next"]))
        #expect(harness.section.subtitle == "2 events this week")
        // The toolbar shows it while Calendar is the section.
        var state = LibraryWindowState()
        state.ownedSections = LibraryOwnerViews.sections
        state.select(.section(.calendar))
        state.ownerSubtitles[.calendar] = harness.section.subtitle
        #expect(state.subtitle == "2 events this week")
    }

    /// "No events" is a claim about the calendar, so it waits for the first read to finish.
    @Test func theSubtitleWaitsForTheFirstRead() async {
        let harness = CalendarSectionHarness()
        #expect(harness.section.subtitle == "")
        #expect(await eventually { harness.section.subtitle == "No events this week" })
    }

    /// The service holds a read one step before its events are drawn. The first words are the count, never "No
    /// events" for that step.
    @Test func theSubtitlesFirstWordsCountTheEvents() async {
        let harness = CalendarSectionHarness(events: [CalendarModelHarness.event("review", day: 8, hour: 10)])
        let deadline = ContinuousClock.now + .seconds(20)
        while harness.section.subtitle.isEmpty, ContinuousClock.now < deadline { await Task.yield() }
        #expect(harness.section.subtitle == "1 event this week")
    }

    @Test(arguments: [CalendarViewKind.month, .year])
    func theSubtitleCountsFloatingEventsOnTheirDisplayDate(view: CalendarViewKind) async {
        // Use a display zone that shifts January 1 at midnight backwards, or December 31 at night forwards,
        // regardless of the Mac's zone. The floating event stays in 2026; the zoned control does not.
        let january = FakeCalendar.date(1, month: 1)
        let shiftsBack = TimeZone.current.secondsFromGMT(for: january) >= 0
        let start = shiftsBack ? january : FakeCalendar.date(31, 23)
        let zone = shiftsBack ? "Etc/GMT+12" : "Pacific/Kiritimati"
        let harness = CalendarSectionHarness(events: [
            FakeCalendar.event(FakeCalendar.fields("floating", start: start, timeZone: nil)),
            FakeCalendar.event(FakeCalendar.fields("zoned", start: start)),
        ]) {
            $0.timeZoneSupport = true
            $0.displayZoneID = zone
        }
        let section = harness.section
        section.show(view, containing: FakeCalendar.date(15, month: shiftsBack ? 1 : 12))
        #expect(await harness.model.drawn(["floating", "zoned"]))
        #expect(section.periodEventCount == 1)
        #expect(section.subtitle == (view == .month ? "1 event this month" : "1 event this year"))
    }

    @Test func theSubtitleCountsTheDaysAtLeastHalfVisible() async {
        let harness = CalendarSectionHarness(events: [
            CalendarModelHarness.event("leaving", day: 7, hour: 10),
            CalendarModelHarness.event("staying", day: 9, hour: 10),
            CalendarModelHarness.event("arriving-first", day: 14, hour: 9),
            CalendarModelHarness.event("arriving-second", day: 14, hour: 11),
        ])
        #expect(await harness.model.drawn(["leaving", "staying", "arriving-first", "arriving-second"]))
        let model = harness.model.model
        let strip = CalendarStripState(
            window: DayStripWindow(around: FakeCalendar.date(7), weekdaysOnly: false, calendar: .current))
        strip.columnWidth = 100
        let coordinator = CalendarStripRepresentable.Coordinator()
        coordinator.attach(to: model)

        coordinator.crossed(offset: 40, strip: strip)
        #expect(harness.section.subtitle == "2 events this week")
        coordinator.crossed(offset: 60, strip: strip)
        #expect(harness.section.subtitle == "3 events this week")
        // The count must move before the strip settles and commits its new period.
        #expect(model.period.interval == CalendarModelHarness.week)
    }

    @Test func theTitleNamesTheDaysAtLeastHalfVisible() {
        #expect(CalendarHeaderText.visibleColumns(offset: 0, columnWidth: 100, count: 7) == 0...6)
        #expect(CalendarHeaderText.visibleColumns(offset: 40, columnWidth: 100, count: 7) == 0...6)
        #expect(CalendarHeaderText.visibleColumns(offset: 60, columnWidth: 100, count: 7) == 1...7)
        let calendar = gregorian
        let days = (8...14).map { FakeCalendar.date($0) }
        let period = DateInterval(start: FakeCalendar.date(7), end: FakeCalendar.date(14))
        #expect(
            CalendarHeaderText.title(view: .week, days: days, period: period, calendar: calendar)
                == "December 8 to 14, 2026")
        let across = (28...31).map { FakeCalendar.date($0) } + (1...3).map { FakeCalendar.date($0, month: 13) }
        #expect(
            CalendarHeaderText.title(view: .week, days: across, period: period, calendar: calendar)
                == "December 28, 2026 to January 3, 2027")
        // The shorter forms, for a header with less room.
        func forms(_ view: CalendarViewKind, _ days: [Date]) -> [String] {
            CalendarHeaderText.TitleForm.allCases.dropFirst().map {
                CalendarHeaderText.title(view: view, days: days, period: period, calendar: calendar, form: $0)
            }
        }
        #expect(forms(.week, days) == ["Dec 8 to 14, 2026", "Dec 8 to 14"])
        #expect(forms(.week, across) == ["Dec 28, 2026 to Jan 3, 2027", "Dec 28 to Jan 3"])
        #expect(
            forms(.week, [FakeCalendar.date(29, month: 11), FakeCalendar.date(5)])
                == ["Nov 29 to Dec 5, 2026", "Nov 29 to Dec 5"])
        #expect(forms(.day, days) == ["Tue, Dec 8, 2026", "Tue, Dec 8"])
        #expect(forms(.month, []) == ["Dec 2026", "Dec 2026"])
        #expect(forms(.year, []) == ["2026", "2026"])
        #expect(
            CalendarHeaderText.title(view: .day, days: [FakeCalendar.date(9)], period: period, calendar: calendar)
                == "Wednesday, December 9, 2026")
        // The section's title follows the strip's leading day as it crosses columns.
        let harness = CalendarSectionHarness()
        harness.model.model.stripPosition = CalendarStripPosition(leadingDay: FakeCalendar.date(8), fraction: 0.2)
        #expect(harness.section.visibleDays == days)
    }

    @Test(arguments: [(FakeCalendar.date(9, 11, 37), 10 * 60 + 37), (FakeCalendar.date(9, 0, 25), 0)])
    func firstShowScrollsNearNowAndReturningKeepsTheAnchor(date: Date, expectedMinute: Int) {
        let harness = CalendarSectionHarness()
        let section = harness.section
        let model = harness.model.model
        // The main window can exist before Calendar is selected, while its clock is not ticking.
        harness.clock.now = date
        section.setVisible(true)
        #expect(model.period.interval.contains(date))
        #expect(model.scrollAnchor.minute == expectedMinute)
        #expect(section.scrollRequest == CalendarScrollRequest(minute: expectedMinute, id: 1))

        model.scrollAnchor.minute = 14 * 60
        section.setVisible(false)
        harness.clock.now = FakeCalendar.date(9, 18)
        section.setVisible(true)
        #expect(model.scrollAnchor.minute == 14 * 60)
        #expect(section.scrollRequest.id == 1)

        // A remounted strip must restore the anchor, not replay the first-open request.
        let strip = DayStripScrollView(frame: NSRect(x: 0, y: 0, width: 960, height: 400))
        let coordinator = CalendarStripRepresentable.Coordinator()
        coordinator.view = strip
        coordinator.attach(to: model)
        coordinator.applyScrollAnchor(model.scrollAnchor, request: section.scrollRequest)
        #expect(model.scrollAnchor.minute == 14 * 60)
    }

    @Test func todayIsAlwaysEnabledAndGoesToTodayOrScrollsToAnHourBeforeNow() async throws {
        let harness = CalendarSectionHarness(events: [CalendarModelHarness.event("review", day: 9, hour: 14)])
        try #require(await harness.model.drawn(["review"]))
        let section = harness.section
        let model = harness.model.model
        // On today's period (now is Wednesday at 11:00): scroll to 10:00 and dismiss the selected event.
        let selection = CalendarObjectKey.event(CalendarModelHarness.key("review"))
        model.selection = selection
        model.openPopover = selection
        let before = section.scrollRequest.id
        section.today()
        #expect(section.scrollRequest.minute == 10 * 60)
        #expect(section.scrollRequest.id == before + 1)
        #expect(model.period.interval == CalendarModelHarness.week)
        #expect(model.selection == nil)
        #expect(model.openPopover == nil)
        // Away from it: Today goes to today's period.
        section.show(.week, containing: FakeCalendar.date(23))
        #expect(!model.period.interval.contains(section.now))
        section.today()
        #expect(model.period.interval.contains(section.now))
        #expect(model.period.view == .week)
        // The palette's Today does the same.
        section.show(.month, containing: FakeCalendar.date(1, month: 3))
        section.perform(.today)
        #expect(model.period.view == .month && model.period.interval.contains(section.now))
    }

    @Test func todayReturnsFromADistantWeekToTheCurrentHours() {
        let harness = CalendarSectionHarness()
        let section = harness.section
        section.show(.week, containing: FakeCalendar.date(23))
        harness.model.model.scrollAnchor.minute = 6 * 60

        section.today()

        #expect(harness.model.model.period.interval.contains(section.now))
        #expect(section.scrollRequest.minute == 10 * 60)
        #expect(section.scrollRequest.id == 1)
    }

    @Test(arguments: [false, true])
    func todayRetargetsAnUnsettledWeek(todayAlreadyOffscreen: Bool) async throws {
        _ = NSApplication.shared
        let harness = CalendarSectionHarness { $0.firstWeekday = 2 }
        let section = harness.section
        let model = section.model
        let today = section.calendar.startOfDay(for: section.now)
        section.setVisible(true)
        section.setWindowVisible(true)
        defer { section.setVisible(false) }
        model.scrollAnchor.minute = 6 * 60
        let host = NSHostingView(rootView: CalendarSectionView(section: section))
        host.frame = NSRect(x: 0, y: 0, width: 960, height: 640)
        try #require(
            await eventually {
                host.layoutSubtreeIfNeeded()
                return self.strip(in: host)?.documentView?.frame.height == section.settings.hourHeight * 24
                    && model.service.access == .fullAccess && model.service.cache.loadedEnd(from: today) != nil
            })
        let strip = try #require(self.strip(in: host))
        let originalOffset = strip.offset
        let column = strip.configuration.columnWidth
        let initialY = strip.contentView.bounds.minY
        let todayY = 10 * section.settings.hourHeight
        try #require(initialY < todayY)

        strip.handle(DayStripScrollSample(dx: -column, dy: 0, phase: .began, time: 0))
        if todayAlreadyOffscreen {
            strip.handle(DayStripScrollSample(dx: -3 * column, dy: 0, phase: .changed, time: 0.05))
        } else {
            // The release velocity sends this spring past today before the next display frame.
            strip.handle(DayStripScrollSample(dx: -0.5 * column, dy: 0, phase: .changed, time: 0.01))
        }
        strip.handle(DayStripScrollSample(dx: 0, dy: 0, phase: .ended, time: 0.06))
        let awayTarget = try #require(strip.settleTarget)
        try #require(awayTarget >= originalOffset + 3 * column - 0.001)
        try #require(section.visibleDays.contains(today) != todayAlreadyOffscreen)
        try #require(model.period.interval == CalendarModelHarness.week)

        section.today()
        try #require(
            await eventually {
                host.layoutSubtreeIfNeeded()
                return abs(strip.contentView.bounds.minY - todayY) < 0.001
            })
        strip.finishSpring()
        #expect(abs(strip.offset - originalOffset) < 0.001)
        #expect(section.visibleDays.contains(today))
        #expect(model.period.interval == CalendarModelHarness.week)
        #expect(abs(strip.contentView.bounds.minY - todayY) < 0.001)
    }

    @Test(arguments: [14, 15])
    func todaySlidesWithinThePrefetchAndFadesBeyondIt(daysAway: Int) throws {
        let harness = CalendarSectionHarness()
        let section = harness.section
        let today = section.calendar.startOfDay(for: section.now)
        let away = try #require(section.calendar.date(byAdding: .day, value: daysAway, to: today))
        section.show(.day, containing: away)

        let strip = CalendarStripState(
            window: DayStripWindow(around: away, weekdaysOnly: false, calendar: section.calendar))
        strip.columnWidth = 100
        let view = DayStripScrollView(frame: NSRect(x: 0, y: 0, width: 960, height: 400))
        let coordinator = CalendarStripRepresentable.Coordinator()
        coordinator.view = view
        coordinator.calendar = section.calendar
        coordinator.follow(period: section.model.period, strip: strip, layoutChanged: false)

        section.today()
        coordinator.follow(period: section.model.period, strip: strip, layoutChanged: false)

        let target = CGFloat(-daysAway) * strip.columnWidth
        if daysAway == 14 {
            #expect(view.settleTarget == target)
            #expect(strip.fades == 0)
        } else {
            #expect(view.settleTarget == nil)
            #expect(strip.offset == target)
            #expect(strip.fades == 1)
        }
    }

    @Test(arguments: [CalendarViewKind.day, .week])
    func goToDateRebasesTheStripBeyondItsDocument(view: CalendarViewKind) throws {
        _ = NSApplication.shared
        let harness = CalendarSectionHarness { $0.firstWeekday = 2 }
        let section = harness.section
        let calendar = section.calendar
        let originalDay = FakeCalendar.date(7)
        section.show(view, containing: originalDay)
        let strip = CalendarStripState(
            window: DayStripWindow(around: originalDay, weekdaysOnly: false, calendar: calendar))
        let scrollView = DayStripScrollView(frame: NSRect(x: 0, y: 0, width: 960, height: 400))
        let coordinator = CalendarStripRepresentable.Coordinator()
        coordinator.view = scrollView
        coordinator.calendar = calendar
        coordinator.follow(period: section.model.period, strip: strip, layoutChanged: false)

        let chosen = try #require(calendar.date(byAdding: .year, value: 6, to: originalDay))
        try #require(!strip.window.contains(chosen))
        let anchor = NSView()
        section.toggleGoToDate(below: anchor)
        let provider = try #require(section.datePicker as? SystemCalendarDatePickerProvider)
        let picker = try #require(provider.goToDateContent)
        picker.picker.dateValue = chosen
        picker.go()
        let period = section.model.period
        #expect(period.view == view)
        #expect(period.interval.contains(chosen))
        coordinator.follow(period: period, strip: strip, layoutChanged: false)

        #expect(strip.window.base == period.interval.start)
        #expect(strip.offset == 0)
        #expect(strip.fades == 1)
        #expect(strip.realizedDays.contains(chosen))
    }

    @Test func theNowAndNextLineJumpsToItsEvents() async throws {
        let harness = CalendarSectionHarness(events: [
            CalendarModelHarness.event("design", title: "Design review", day: 9, hour: 10, minutes: 90),
            CalendarModelHarness.event("sam", title: "1:1 with Sam", day: 9, hour: 14),
        ])
        #expect(await harness.model.drawn(["design", "sam"]))
        let section = harness.section
        let line = try #require(section.nowNext)
        #expect(line.current == CalendarModelHarness.key("design"))
        #expect(line.next == CalendarModelHarness.key("sam"))
        #expect(line.text.contains("Design review") && line.text.contains("1:1 with Sam"))
        section.jump(to: CalendarModelHarness.key("sam"))
        #expect(harness.model.model.selection == .event(CalendarModelHarness.key("sam")))
        #expect(section.scrollRequest.minute == 13 * 60 + 30)
    }

    @Test func nowAndNextReadsTodayWhenFirstOpenedOnADistantPeriod() async throws {
        let harness = CalendarSectionHarness(events: [
            CalendarModelHarness.event("design", title: "Design review", day: 9, hour: 10, minutes: 90),
            CalendarModelHarness.event("sam", title: "1:1 with Sam", day: 9, hour: 14),
        ])
        let section = harness.section
        section.show(.month, containing: FakeCalendar.date(1, month: 3))
        section.setWindowVisible(true)
        section.setVisible(true)
        defer { section.setVisible(false) }

        #expect(await eventually { section.nowNext?.next == CalendarModelHarness.key("sam") })
        let line = try #require(section.nowNext)
        #expect(line.current == CalendarModelHarness.key("design"))
        #expect(harness.model.model.occurrences.isEmpty)

        section.jump(to: CalendarModelHarness.key("sam"))
        #expect(harness.model.model.period.view == .week)
        #expect(harness.model.model.period.interval.contains(section.now))
        #expect(harness.model.model.selection == .event(CalendarModelHarness.key("sam")))
        #expect(section.scrollRequest.minute == 13 * 60 + 30)
        #expect(await harness.model.drawn(["design", "sam"]))
        #expect(harness.model.model.selection == .event(CalendarModelHarness.key("sam")))
    }

    enum NowNextPeriod: CaseIterable {
        case thisWeek, distantWeek, thisYear
    }

    @Test(arguments: NowNextPeriod.allCases)
    func nowAndNextRespectsDeclinedVisibilityInEveryPeriod(period: NowNextPeriod) async throws {
        let callURL = try #require(URL(string: "https://zoom.us/j/123"))
        let harness = CalendarSectionHarness(events: [
            FakeCalendar.event(
                FakeCalendar.fields("accepted-now", start: FakeCalendar.date(9, 10), minutes: 90, hasAttendees: true),
                currentUserStatus: .accepted),
            FakeCalendar.event(
                FakeCalendar.fields("declined-now", start: FakeCalendar.date(9, 10, 30), hasAttendees: true),
                currentUserStatus: .declined),
            FakeCalendar.event(
                FakeCalendar.fields("declined-next", start: FakeCalendar.date(9, 12), hasAttendees: true),
                currentUserStatus: .declined),
            FakeCalendar.event(
                FakeCalendar.fields(
                    "accepted-next", start: FakeCalendar.date(9, 13), hasNotes: true, hasAttendees: true),
                currentUserStatus: .accepted, notes: "Join: \(callURL.absoluteString)"),
        ]) { $0.showDeclined = false }
        let section = harness.section
        switch period {
        case .thisWeek: section.show(.week, containing: section.now)
        case .distantWeek: section.show(.week, containing: FakeCalendar.date(1, month: 3))
        case .thisYear: section.show(.year, containing: section.now)
        }
        section.setWindowVisible(true)
        section.setVisible(true)
        defer { section.setVisible(false) }

        try #require(await eventually { section.nowNext != nil })
        #expect(section.nowNext?.current == CalendarModelHarness.key("accepted-now"))
        #expect(section.nowNext?.next == CalendarModelHarness.key("accepted-next"))
        let occurrences = try #require(harness.model.service.todayOccurrences)
        #expect(occurrences.first { $0.key.itemID == "accepted-next" }?.callLinkURL == callURL)
        if period == .thisYear {
            let key = CalendarModelHarness.key("accepted-next")
            let yearCache = harness.model.service.yearCache
            let yearEvent = try #require(yearCache.occurrences[key])
            #expect(yearEvent.ownStatus == CalendarReplyStatus.none)
            #expect(yearEvent.callLinkURL == nil)
        }

        section.update { $0.showDeclined = true }
        #expect(section.nowNext?.current == CalendarModelHarness.key("declined-now"))
        #expect(section.nowNext?.next == CalendarModelHarness.key("declined-next"))
    }

    /// The grid strikes a canceled meeting through, so the header never announces it, or hides the real next one.
    @Test func aCanceledMeetingIsNeitherNowNorNext() async throws {
        func canceled(_ id: String, at hour: Int) -> FakeCalendarDatabase.Event {
            var fields = FakeCalendar.fields(id, start: FakeCalendar.date(9, hour, 30))
            fields.status = .canceled
            return FakeCalendar.event(fields)
        }
        let harness = CalendarSectionHarness(events: [
            FakeCalendar.event(FakeCalendar.fields("now", start: FakeCalendar.date(9, 10), minutes: 90)),
            canceled("canceled-now", at: 10), canceled("canceled-next", at: 11),
            FakeCalendar.event(FakeCalendar.fields("next", start: FakeCalendar.date(9, 13))),
        ]) { $0.showDeclined = true }
        let section = harness.section
        section.setWindowVisible(true)
        section.setVisible(true)
        defer { section.setVisible(false) }
        try #require(await eventually { section.nowNext != nil })
        #expect(section.nowNext?.current == CalendarModelHarness.key("now"))
        #expect(section.nowNext?.next == CalendarModelHarness.key("next"))
    }

    @Test func nowAndNextFindsFloatingEventsOnTheDisplayDayAndJumpsToTheirWallTime() async throws {
        let sourceDay = FakeCalendar.date(9)
        let shiftsBack = TimeZone.current.secondsFromGMT(for: sourceDay) >= 0
        let zone = shiftsBack ? "Etc/GMT+2" : "Etc/GMT-2"
        let hour = shiftsBack ? 0 : 23
        let start = FakeCalendar.date(9, hour, 40)
        let harness = CalendarSectionHarness(events: [
            FakeCalendar.event(FakeCalendar.fields("floating", start: start, minutes: 15, timeZone: nil)),
            FakeCalendar.event(FakeCalendar.fields("zoned", start: start, minutes: 15)),
        ]) {
            $0.timeZoneSupport = true
            $0.displayZoneID = zone
        }
        let section = harness.section
        let displayedStart = try #require(
            section.calendar.date(from: DateComponents(year: 2026, month: 12, day: 9, hour: hour, minute: 40)))
        let now = displayedStart.addingTimeInterval(-15 * 60)
        let today = try #require(section.calendar.dateInterval(of: .day, for: now))
        try #require(!today.contains(start))
        harness.clock.now = now
        section.show(.month, containing: FakeCalendar.date(1, month: 3))
        section.setWindowVisible(true)
        section.setVisible(true)
        defer { section.setVisible(false) }
        try #require(await eventually { section.nowNext != nil })

        let key = CalendarModelHarness.key("floating")
        #expect(section.nowNext?.next == key)
        section.jump(to: key)
        #expect(harness.model.model.selection == .event(key))
        #expect(section.scrollRequest.minute == hour * 60 + 10)
    }

    @Test func theHiddenButtonNamesWhatIsHidden() {
        #expect(CalendarHeaderText.hidden(calendars: 0, kinds: []) == nil)
        #expect(CalendarHeaderText.hidden(calendars: 2, kinds: []) == "2 calendars hidden")
        #expect(CalendarHeaderText.hidden(calendars: 1, kinds: []) == "1 calendar hidden")
        #expect(CalendarHeaderText.hidden(calendars: 0, kinds: [.dictation]) == "Dictations hidden")
        #expect(CalendarHeaderText.hidden(calendars: 2, kinds: [.dictation]) == "2 calendars and Dictations hidden")
        let source = CalendarFixtureSource(kind: .dictation, items: [])
        let harness = CalendarSectionHarness(haloSources: [source]) { $0.haloKinds.remove(.dictation) }
        #expect(harness.section.hiddenLabel == "Dictations hidden")
        // A kind without a source in this build is never named.
        let meetings = CalendarSectionHarness(haloSources: [source]) { $0.haloKinds.remove(.meeting) }
        #expect(meetings.section.hiddenLabel == nil)
    }

    /// The hidden button is never cut: its whole label where it fits, the short one where the title, the time zone and
    /// the segments leave too little room.
    @Test func theHiddenButtonTakesItsShortFormInANarrowHeader() async throws {
        #expect(CalendarHeaderText.hiddenShort(calendars: 1, kinds: []) == "1 hidden")
        #expect(CalendarHeaderText.hiddenShort(calendars: 2, kinds: [.dictation]) == "3 hidden")
        let section = try await section(hiding: 1)
        let whole = try #require(try Header(section, width: 1_000).hidden).width
        #expect(abs(whole - Self.width(ofButton: "1 calendar hidden")) <= 1)
        let short = try #require(try Header(section, width: 790).hidden).width
        #expect(short <= Self.width(ofButton: "1 hidden") && short >= Self.shortHiddenWidth, "\(short)")
    }

    /// Nothing leaves the column, in any week, down to the smallest window (720 pt, with the sidebar at its ideal 220
    /// or its widest 280), with none, one or two calendars hidden: the arrows and Today keep their place, the views end
    /// at the margin, and the hidden button is never narrower than "1 hidden".
    @Test(arguments: [830, 700, 660, 600, 500, 440] as [CGFloat], [0, 1, 2])
    func theHeaderStaysInItsColumnInEveryWeek(width: CGFloat, hiding count: Int) async throws {
        let section = try await section(hiding: count)
        let leading = try Header(section, width: 1_200).title.minX
        for (day, title) in Self.weeks {
            section.show(.week, containing: day)
            #expect(section.title == title)
            let header = try Header(section, width: width)
            #expect(abs(header.title.minX - leading) <= 1, "\(title): the title starts at \(header.title.minX)")
            #expect((header.hidden != nil) == (count > 0))
            if let hidden = header.hidden {
                #expect(header.title.maxX <= hidden.minX, "\(title)")
                #expect(hidden.width >= Self.shortHiddenWidth, "\(title): \(hidden.width) pt hidden button")
            }
            #expect(
                abs(header.end - (width - HaloTokens.Spacing.lg)) <= 1,
                "\(title): the views end at \(header.end) of \(width)")
            // The shortest title is whole with the sidebar at its ideal width; it shrinks a little before it is cut.
            guard width >= 500 else { continue }
            let shortest = NSHostingView(
                rootView: Text(try #require(section.titles.last))
                    .font(HaloFonts.font(HaloTokens.Typography.titleEmpty).weight(.semibold))
            ).fittingSize.width
            #expect(header.title.width >= shortest * 0.85, "\(title): \(header.title.width) pt title")
        }
    }

    @Test func narrowWeekKeepsItsTitleWithTimeZoneSupport() async throws {
        let section = try await section(hiding: 1)
        section.update {
            $0.timeZoneSupport = true
            $0.displayZoneID = "Europe/London"
        }
        section.show(.week, containing: FakeCalendar.date(9))
        let header = try Header(section, width: 500)
        let title = NSHostingView(
            rootView: Text(try #require(section.titles.last))
                .font(HaloFonts.font(HaloTokens.Typography.titleEmpty).weight(.semibold))
        ).fittingSize.width
        #expect(header.title.width >= title * 0.85)
        #expect(header.end <= 500 - HaloTokens.Spacing.lg + 1)
    }

    /// While its list is open the button stays, also once nothing is hidden any more; it is not cut then either.
    @Test func theHiddenButtonIsNotCutWhenNothingIsHiddenAnyMore() async throws {
        let section = try await section(hiding: 1)
        section.hiddenListRows = section.hiddenRowsToShow
        section.setHiddenCalendars([])
        try #require(section.hiddenLabel == nil && section.hiddenListRows != nil)
        for (day, title) in Self.weeks {
            section.show(.week, containing: day)
            for width in [830, 500] as [CGFloat] {
                let hidden = try #require(try Header(section, width: width).hidden).width
                #expect(hidden >= Self.width(ofButton: "0 hidden") - 11, "\(title) at \(width): \(hidden)")
            }
        }
    }

    /// The views are segments at the default window's width and a menu in the smallest window, whatever the title.
    @Test func theSegmentsTurnIntoAMenuInASmallWindow() async throws {
        let section = try await section(hiding: 1)
        for (day, _) in Self.weeks {
            section.show(.week, containing: day)
            #expect(try Header(section, width: 830).viewsAreSegments)
            #expect(try Header(section, width: 700).viewsAreSegments)
            #expect(try !Header(section, width: 500).viewsAreSegments)
        }
    }

    /// A week in one month, one in two months and one in two years.
    private static let weeks = [
        (FakeCalendar.date(9), "December 6 to 12, 2026"),
        (FakeCalendar.date(1), "November 29 to December 5, 2026"),
        (FakeCalendar.date(30), "December 27, 2026 to January 2, 2027"),
    ]

    /// Two calendars, the first `count` of them hidden.
    private func section(hiding count: Int) async throws -> CalendarSection {
        let harness = CalendarSectionHarness { $0.firstWeekday = 1 }
        harness.model.database.state.withLock { $0.calendars.append(FakeCalendar.calendar("home", title: "Home")) }
        harness.model.refetch()
        let section = harness.section
        try #require(await eventually { section.model.service.calendars.count == 2 })
        section.setHiddenCalendars(Set(section.model.service.calendars.prefix(count).map { HiddenCalendar($0) }))
        try #require(section.hiddenLabel == [nil, "1 calendar hidden", "2 calendars hidden"][count])
        return section
    }

    private static func width(ofButton words: String) -> CGFloat {
        NSHostingView(rootView: Button(words) {}.controlSize(.small)).fittingSize.width
    }

    /// A small button gives up 5 pt of its padding a side before its label changes.
    private static var shortHiddenWidth: CGFloat { width(ofButton: "1 hidden") - 11 }

    /// Where the real header draws its title and its hidden button at `width`, and where its last control ends.
    private struct Header {
        let title: CGRect
        let hidden: CGRect?
        /// Read from the pixels, because the menu has no AppKit view to measure.
        let end: CGFloat
        let viewsAreSegments: Bool

        @MainActor init(_ section: CalendarSection, width: CGFloat) throws {
            let host = NSHostingView(rootView: CalendarSectionHeader(section: section))
            host.frame = NSRect(x: 0, y: 0, width: width, height: 80)
            host.layoutSubtreeIfNeeded()
            func all(_ view: NSView) -> [NSView] { view.subviews.flatMap { [$0] + all($0) } }
            let drawn = all(host)
            // The header's anchors: the title's, then the hidden button's while it shows.
            let anchors = drawn.filter { $0.identifier == CalendarAnchorView.identifier }
                .map { $0.convert($0.bounds, to: host) }.sorted { $0.minX < $1.minX }
            let title = try #require(anchors.first)
            self.title = title
            hidden = anchors.dropFirst().first
            viewsAreSegments = drawn.contains { $0 is NSSegmentedControl }

            let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let scale = CGFloat(bitmap.pixelsWide) / width
            func channels(_ x: Int, _ y: Int) -> [CGFloat] {
                guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { return [0, 0, 0] }
                return [color.redComponent, color.greenComponent, color.blueComponent]
            }
            let rows = Int(title.minY * scale)..<Int(title.maxY * scale)
            let ground = channels(Int(2 * scale), rows.lowerBound)
            let last = (0..<bitmap.pixelsWide).last { x in
                rows.contains { y in zip(channels(x, y), ground).contains { abs($0 - $1) > 0.02 } }
            }
            end = CGFloat(try #require(last) + 1) / scale
        }
    }

    @Test func weekNumberCopy() {
        #expect(CalendarHeaderText.week(of: FakeCalendar.date(7), calendar: gregorian) == "Week 50")
    }

    @Test(
        .enabled(if: AXIsProcessTrusted()),
        .disabled(if: ProcessInfo.processInfo.environment["HALO_SKIP_CAPTURE_TESTS"] == "1")
    )
    func weekNumbersAboveTheGutterAndInMonthOnly() async throws {
        let harness = CalendarSectionHarness { $0.showWeekNumbers = true }
        let section = harness.section
        let (window, identifier) = show(CalendarSectionView(section: section), width: 1000, height: 700)
        defer { window.close() }
        func labels() async throws -> [String] {
            _ = AXFrames.read(windowIdentifier: identifier)
            try await Task.sleep(for: .milliseconds(400))
            return AXFrames.read(windowIdentifier: identifier).map(\.label)
        }
        let week = CalendarHeaderText.week(of: FakeCalendar.date(7), calendar: section.calendar)
        #expect(try await labels().contains(week))
        section.show(.month, containing: FakeCalendar.date(9))
        #expect(try await labels().contains(week))
        section.show(.year, containing: FakeCalendar.date(9))
        let yearLabels = try await labels()
        #expect(yearLabels.contains(section.title))
        #expect(!yearLabels.contains { $0.hasPrefix("Week ") })
    }

    @Test func theStripPositionUpdatesOncePerColumnCrossed() {
        let harness = CalendarSectionHarness()
        let model = harness.model.model
        let strip = CalendarStripState(
            window: DayStripWindow(around: FakeCalendar.date(7), weekdaysOnly: false, calendar: .current))
        strip.columnWidth = 100
        let coordinator = CalendarStripRepresentable.Coordinator()
        coordinator.attach(to: model)
        var writes = 0
        for offset in stride(from: 0.0, through: 260.0, by: 5.0) {
            let flag = ObservationFlag()
            withObservationTracking {
                _ = model.stripPosition
            } onChange: {
                flag.fire()
            }
            coordinator.crossed(offset: CGFloat(offset), strip: strip)
            if flag.fired { writes += 1 }
        }
        // Columns 1, 2 and 3 (from 50, 150 and 250): three changes for 53 frames; column 0 is where it was.
        #expect(writes == 3)
        #expect(model.stripPosition.leadingDay == FakeCalendar.date(10))
    }

    @Test(arguments: [CalendarViewKind.day, .week])
    func retiredStripCannotCommitItsOldTimeZone(view: CalendarViewKind) throws {
        let model = CalendarSectionHarness().model.model
        var local = Calendar(identifier: .gregorian)
        local.timeZone = try #require(TimeZone(identifier: "America/Los_Angeles"))
        var london = local
        london.timeZone = try #require(TimeZone(identifier: "Europe/London"))
        let day = DateComponents(year: 2026, month: 12, day: 7)
        let oldStart = try #require(local.date(from: day))
        let newStart = try #require(london.date(from: day))
        let oldStrip = CalendarStripState(
            window: DayStripWindow(around: oldStart, weekdaysOnly: false, calendar: local))
        let newStrip = CalendarStripState(
            window: DayStripWindow(around: newStart, weekdaysOnly: false, calendar: london))
        let oldCoordinator = CalendarStripRepresentable.Coordinator()
        let newCoordinator = CalendarStripRepresentable.Coordinator()
        oldCoordinator.attach(to: model)
        oldCoordinator.calendar = local
        newCoordinator.attach(to: model)
        oldCoordinator.detach()  // SwiftUI can dismantle the old strip after making its replacement.
        newCoordinator.calendar = london
        newCoordinator.periodColumns = view == .week ? 7 : 1
        let period = CalendarPeriod(view: view, interval: DateInterval(start: newStart, duration: 86_400))
        model.show(period)
        model.stripPosition = CalendarStripPosition(leadingDay: newStart)

        oldCoordinator.crossed(offset: oldStrip.columnWidth, strip: oldStrip)
        #expect(model.stripPosition.leadingDay == newStart)
        oldCoordinator.settled(strip: oldStrip)
        #expect(model.period == period)
        oldCoordinator.detach()  // SwiftUI can dismantle the old strip after making its replacement.
        newStrip.offset = newStrip.columnWidth
        newCoordinator.crossed(offset: newStrip.offset, strip: newStrip)
        newCoordinator.settled(strip: newStrip)
        #expect(model.period.interval.start == newStrip.window.date(atColumn: 1))
        #expect(model.stripPosition.leadingDay == model.period.interval.start)
    }

    // MARK: Helpers

    private func strip(in view: NSView) -> DayStripScrollView? {
        if let strip = view as? DayStripScrollView { return strip }
        for child in view.subviews { if let strip = strip(in: child) { return strip } }
        return nil
    }

    private func show(_ view: some View, width: CGFloat, height: CGFloat = 80) -> (NSWindow, String) {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: width, height: height), styleMask: [.titled], backing: .buffered,
            defer: false)
        window.contentView = NSHostingView(rootView: view.frame(width: width, height: height))
        let identifier = "calendar-header-\(UUID().uuidString)"
        window.setAccessibilityIdentifier(identifier)
        window.orderFront(nil)
        return (window, identifier)
    }

    private func frame(_ label: String, in nodes: [AXFrames.Node]) -> CGRect? {
        nodes.first { $0.label == label }?.frame
    }
}

/// Reads labels, roles and frames of a window's accessibility tree on this process (as `AXTree` does, with frames).
@MainActor enum AXFrames {
    struct Node {
        let element: AXUIElement
        let role: String
        let label: String
        let frame: CGRect
    }

    static func read(windowIdentifier: String) -> [Node] {
        let app = AXUIElementCreateApplication(getpid())
        guard
            let window = children(of: app).first(where: {
                string($0, kAXIdentifierAttribute) == windowIdentifier
            })
        else { return [] }
        var nodes: [Node] = []
        visit(window, depth: 0, into: &nodes)
        return nodes
    }

    private static func visit(_ element: AXUIElement, depth: Int, into nodes: inout [Node]) {
        guard depth < 40 else { return }
        let role = string(element, kAXRoleAttribute) ?? ""
        var label = string(element, kAXDescriptionAttribute) ?? ""
        if label.isEmpty { label = string(element, kAXTitleAttribute) ?? "" }
        if label.isEmpty, role == "AXStaticText" { label = string(element, kAXValueAttribute) ?? "" }
        nodes.append(Node(element: element, role: role, label: label, frame: frame(element)))
        for child in children(of: element) { visit(child, depth: depth + 1, into: &nodes) }
    }

    private static func frame(_ element: AXUIElement) -> CGRect {
        var position = CGPoint.zero
        var size = CGSize.zero
        var value: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &value) == .success, let value {
            AXValueGetValue(value as! AXValue, .cgPoint, &position)
        }
        if AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &value) == .success, let value {
            AXValueGetValue(value as! AXValue, .cgSize, &size)
        }
        return CGRect(origin: position, size: size)
    }

    private static func string(_ element: AXUIElement, _ attribute: String) -> String? {
        var value: CFTypeRef?
        AXUIElementSetMessagingTimeout(element, 2)
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return value as? String
    }

    private static func children(of element: AXUIElement) -> [AXUIElement] {
        var value: CFTypeRef?
        AXUIElementSetMessagingTimeout(element, 2)
        guard AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &value) == .success,
            let array = value as? [AnyObject]
        else { return [] }
        return array.map { $0 as! AXUIElement }
    }
}

/// The period title alone, focused as the keyboard focuses it.
private struct PeriodTitleFocusHost: View {
    let title: String
    @FocusState private var focused: Bool

    var body: some View {
        CalendarPeriodTitleButton(titles: [title], focus: $focused) {}
            .onAppear { focused = true }
    }
}

private final class KeyableBorderlessWindow: NSWindow {
    override var canBecomeKey: Bool { true }
}
