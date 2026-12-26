import AppKit
import HaloCore
import HaloUI
import SwiftUI
import Testing

@testable import Halo

@MainActor @Suite(.serialized) struct CalendarNarrowLayoutTests {
    @Test(arguments: [CalendarViewKind.day, .week])
    func laysOutOverlappingEventsAtNarrowWidths(_ view: CalendarViewKind) async throws {
        let harness = CalendarSectionHarness(events: [
            CalendarModelHarness.event("a", day: 9, hour: 9),
            CalendarModelHarness.event("b", day: 9, hour: 9),
        ])
        harness.section.setWindowVisible(true)
        harness.section.setVisible(true)
        try #require(await eventually { harness.model.model.occurrences.count == 2 })
        harness.section.show(view, containing: FakeCalendar.date(9))
        let host = NSHostingView(rootView: CalendarSectionView(section: harness.section))
        host.sizingOptions = []
        // The first layout can be empty before the window assigns its final size.
        host.setFrameSize(view == .day ? .zero : NSSize(width: 150, height: 540))
        host.layoutSubtreeIfNeeded()
        host.setFrameSize(NSSize(width: 900, height: 540))
        host.layoutSubtreeIfNeeded()
        #expect(harness.model.model.occurrences.count == 2)
    }
}
