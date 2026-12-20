import AppKit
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
}
