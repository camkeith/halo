import AppKit
import HaloCore
import HaloUI
import Testing

@testable import Halo

/// The snapshot fixture must draw its events: every `calendar-popover-*` entry opens one by its item id.
@MainActor @Suite struct CalendarSectionSnapshotTests {
    @Test func fixtureWindowLoadsTheWeekItShows() async throws {
        _ = NSApplication.shared
        let window = CalendarSectionSnapshot.window()
        defer { window.orderOut(nil) }
        // Above other apps' windows, which would hide the calendar from its reads (see `showUnoccluded`).
        window.level = .floating
        window.makeKeyAndOrderFront(nil)
        window.contentView?.layoutSubtreeIfNeeded()
        let section = try #require(CalendarSectionSnapshot.section(of: window))
        let deadline = ContinuousClock.now + waitLimit(.seconds(5))
        while section.model.occurrences.isEmpty, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        let service = section.model.service
        #expect(service.access == .fullAccess, "access \(service.access)")
        let occluded = !window.occlusionState.contains(.visible)
        #expect(
            service.isVisible,
            "shown \(section.sectionShown) window \(section.windowVisible) occluded \(occluded) key \(window.isKeyWindow)"
        )
        #expect(!service.fetchFailed)
        #expect(section.model.occurrences.keys.contains { $0.itemID == "design-review" })
    }

    /// A replacement section view can appear before the old one disappears; the late disappearance never hides it.
    @Test func aReplacedViewDisappearingLateKeepsTheSectionShown() throws {
        _ = NSApplication.shared
        let window = CalendarSectionSnapshot.window()
        let section = try #require(CalendarSectionSnapshot.section(of: window))
        let old = UUID()
        let replacement = UUID()
        section.viewAppeared(old)
        section.viewAppeared(replacement)
        section.viewDisappeared(old)
        #expect(section.sectionShown)
        section.viewDisappeared(replacement)
        #expect(!section.sectionShown)
    }
    /// A replacement header can appear before the old one leaves, which had cleared Go to Date and the hidden list.
    @Test func aReplacedHeaderLeavingLateKeepsItsActions() throws {
        _ = NSApplication.shared
        let window = CalendarSectionSnapshot.window()
        let section = try #require(CalendarSectionSnapshot.section(of: window))
        let old = UUID()
        let replacement = UUID()
        section.mountedHeader = old
        section.mountedHeader = replacement
        section.activatePeriodTitle = {}
        section.activateHiddenList = {}
        section.headerDisappeared(old)
        #expect(section.activatePeriodTitle != nil && section.activateHiddenList != nil)
        section.headerDisappeared(replacement)
        #expect(section.activatePeriodTitle == nil && section.activateHiddenList == nil)
    }

    /// `calendar-popover-deleted-elsewhere` drew the moved state, because the event the fixture had removed still
    /// answered a refresh, and then no state, because it was gone before the popover had read it.
    @Test func theDeletedEntryDrawsTheDeletedState() async throws {
        _ = NSApplication.shared
        let entry = try #require(WindowSnapshot.windows.first { $0.name == "calendar-popover-deleted-elsewhere" })
        let window = entry.make()
        defer { window.orderOut(nil) }
        window.level = .floating
        window.makeKeyAndOrderFront(nil)
        window.contentView?.layoutSubtreeIfNeeded()
        let section = try #require(CalendarSectionSnapshot.section(of: window))
        let close = try #require(try await entry.afterShow?(window))
        defer { close() }
        #expect(await eventually { section.model.deletedWeekEvent?.itemID == "dinner" })
    }

    /// EventKit hands an all-day or floating event over at its wall clock in the Mac's time zone, and the store reads
    /// it in `TimeZone.current`. The fixture wrote Los Angeles wall clocks, so on a Mac in UTC (the CI runner) every
    /// all-day event covered two days: Wednesday's birthday took Thursday's first Month row and pushed the dentist into
    /// "+3 more", leaving `calendar-popover-month-pill` no pill to open.
    @Test(arguments: ["UTC", "Asia/Tokyo", "Europe/London", "America/Los_Angeles", "Pacific/Honolulu"])
    func fixtureAllDayAndFloatingEventsKeepTheirDaysOnEveryMac(_ identifier: String) throws {
        typealias D = CalendarSnapshotData
        let system = try #require(TimeZone(identifier: identifier))
        let display = D.calendar
        func occurrences(_ events: [CalendarFixtureBackend.Event]) throws -> [CalendarOccurrence] {
            let backend = CalendarFixtureBackend(events: events, systemZone: system)
            return try backend.events(in: DateInterval(start: D.at(1), end: D.at(31)), calendarIDs: nil).map {
                CalendarEventMapper.occurrence(
                    $0.fields, calendar: nil, participants: nil, notes: nil, fetchZone: system)
            }
        }
        // As drawn in Los Angeles, by item id (the standup's first occurrence).
        let shown = Dictionary(
            try occurrences(D.events + D.moreEvents).map { event in
                let projected = CalendarWeekGrid.project(event, to: display.timeZone)
                return (event.key.itemID, DateInterval(start: projected.start, end: projected.end))
            }, uniquingKeysWith: { first, _ in first })
        #expect(shown["mom-birthday"] == DateInterval(start: D.at(9), end: D.at(10)))
        #expect(shown["offsite"] == DateInterval(start: D.at(11), end: D.at(13)))
        #expect(shown["yoga"]?.start == D.at(8, 7))
        #expect(shown["design-review"]?.start == D.at(7, 13, 30))

        // The month-pill entry's window: cells about 114 by 89 pt.
        let month = CalendarMonthGrid.layout(
            month: D.at(1), occurrences: try occurrences(D.events), settings: CalendarSettings(), calendar: display,
            today: D.now, cellSize: CGSize(width: 114, height: 89))
        let thursday = try #require(month.rows.joined().first { $0.date == D.at(10) })
        #expect(thursday.orderedKeys.first?.itemID == "dentist")
        #expect(thursday.pills.first?.key.itemID == "dentist")
    }
}
