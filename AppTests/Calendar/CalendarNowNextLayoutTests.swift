import AppKit
import HaloCore
import HaloUI
import SwiftUI
import Testing

@testable import Halo

/// The now and next line wraps, but never past two lines: the split view measures the detail column at narrow
/// widths, and an unbounded line raised its minimum height above the window's (the content was drawn off screen).
@MainActor @Suite struct CalendarNowNextLayoutTests {
    @Test func theLineStaysWithinTwoLinesAtANarrowWidth() throws {
        let calendar = CalendarSnapshotData.calendar
        let now = CalendarSnapshotData.now
        let events = [
            NowNextEvent(
                key: OccurrenceKey(itemID: "review", instance: .single),
                title: "Quarterly design review with the whole product team", start: now - 1_800,
                end: now + 1_800),
            NowNextEvent(
                key: OccurrenceKey(itemID: "call", instance: .single),
                title: "Customer call about the renewal and the onboarding plan", start: now + 2_400,
                end: now + 4_200),
        ]
        let line = NowNext(events: events, now: now, calendar: calendar, recordServed: false)
        let view = CalendarNowNextLine(line: line) { _ in }
        let narrow = NSHostingController(rootView: view).sizeThatFits(in: CGSize(width: 40, height: 10_000))
        let wide = NSHostingController(rootView: view).sizeThatFits(in: CGSize(width: 2_000, height: 10_000))
        #expect(wide.height > 0)
        #expect(narrow.height <= wide.height * CGFloat(CalendarNowNextLine.maximumLines) + 2)
    }
}
