import AppKit
import HaloCore
import HaloUI
import Testing

@testable import Halo

/// Where Day and Week draw their columns: the day names, the all-day bars and the hours share one set of columns that
/// ends at the grid's edge, whatever the all-day strip holds. Fake data only.
@MainActor @Suite(.serialized) struct CalendarColumnPlacementTests {
    /// An all-day event `days` long from December `first`, shown in `view` around Wednesday, December 9.
    struct Case: Sendable, CustomTestStringConvertible {
        let view: CalendarViewKind
        let first: Int
        let days: Int
        /// The window's content width: the default window beside its sidebar, or the narrowest beside the widest.
        let width: CGFloat

        var testDescription: String { "\(view) \(days) days from \(first) at \(width)" }
    }

    nonisolated static let defaultWidth = HaloTokens.Layout.mainWindowWidthIdeal - HaloTokens.Layout.sidebarIdeal
    nonisolated static let narrowestWidth = HaloTokens.Layout.mainWindowWidthMin - HaloTokens.Layout.sidebarMax
    /// The Day ledger and its rule beside the hours.
    nonisolated static let ledgerWidth: CGFloat = 281

    nonisolated static let cases = [defaultWidth, narrowestWidth].flatMap { width in
        [
            // Day prepares yesterday and tomorrow too, so a bar reaches past the day on either side.
            Case(view: .day, first: 9, days: 1, width: width),
            Case(view: .day, first: 8, days: 2, width: width),
            Case(view: .day, first: 9, days: 2, width: width),
            Case(view: .day, first: 8, days: 3, width: width),
            Case(view: .day, first: 5, days: 9, width: width),
            // The week of Monday, December 7 to 13, and the days beside it.
            Case(view: .week, first: 8, days: 3, width: width),
            Case(view: .week, first: 6, days: 9, width: width),
            Case(view: .week, first: 1, days: 21, width: width),
        ]
    }

    @Test(arguments: cases)
    func aLongAllDayEventLeavesTheHoursUnderTheirDay(_ shown: Case) async throws {
        let rig = try CalendarGridRig(events: [
            FakeCalendar.event(
                FakeCalendar.fields(
                    "trip", title: "Trip", start: FakeCalendar.date(shown.first),
                    end: FakeCalendar.date(shown.first + shown.days), allDay: true)),
            CalendarModelHarness.event("review", day: 9, hour: 12),
        ])
        defer { rig.close() }
        let grid = try await mount(shown, in: rig)

        // The hours fill the grid from its leading edge.
        let hours = grid.convert(grid.bounds, to: rig.host)
        #expect(abs(hours.minX) < 0.5, "The hours start at \(hours.minX).")
        #expect(abs(hours.width - gridWidth(shown)) < 0.5, "The hours are \(hours.width) wide.")
        // Wednesday's block stands in Wednesday's column.
        let column = grid.configuration.columnWidth
        let day = shown.view == .day ? 0 : 2
        let leading = TimeGutterView.width + CGFloat(day) * column
        let block = try #require(frames(of: "review", in: rig).first)
        #expect(block.minX >= leading && block.maxX <= leading + column, "\(block) in the column from \(leading)")
        // The bar covers that column too, one hit area for each visible day.
        let bars = frames(of: "trip", in: rig)
        #expect(
            bars.contains { abs($0.minX - leading) <= 1 && abs($0.maxX - leading - column) <= 1 },
            "\(bars) for the column from \(leading), \(column) wide")
    }

    struct ScrollBar: Sendable, CustomTestStringConvertible {
        let view: CalendarViewKind
        let style: NSScroller.Style

        var testDescription: String { "\(view) \(style == .legacy ? "always" : "when scrolling")" }
    }

    /// With a mouse, or with scroll bars set to Always, the bar stands beside the hours: the columns end before it, in
    /// the header as in the hours, so the last day's edge and its dictation marks are never under it.
    @Test(arguments: [
        ScrollBar(view: .day, style: .overlay), ScrollBar(view: .day, style: .legacy),
        ScrollBar(view: .week, style: .overlay), ScrollBar(view: .week, style: .legacy),
    ])
    func theColumnsEndBeforeAScrollBarThatIsAlwaysShown(_ shown: ScrollBar) async throws {
        // Sunday, December 13 is the week's last column.
        let last = shown.view == .day ? 9 : 13
        let rig = try CalendarGridRig(events: [
            FakeCalendar.event(
                FakeCalendar.fields(
                    "trip", title: "Trip", start: FakeCalendar.date(last), end: FakeCalendar.date(last + 1),
                    allDay: true)),
            CalendarModelHarness.event("review", day: last, hour: 12),
        ])
        defer { rig.close() }
        let period = Case(view: shown.view, first: last, days: 1, width: Self.defaultWidth)
        let grid = try await mount(period, in: rig)
        grid.scrollerStyle = shown.style
        let columns = shown.view == .day ? 1 : 7
        func columnsEnd() -> CGFloat { TimeGutterView.width + grid.configuration.columnWidth * CGFloat(columns) }
        #expect(
            await eventually {
                rig.host.layoutSubtreeIfNeeded()
                return abs(columnsEnd() - grid.contentSize.width) < 0.5
                    && grid.documentView?.frame.width == grid.contentSize.width
            }, "The columns end at \(columnsEnd()), the hours at \(grid.contentSize.width).")
        let bar = grid.bounds.width - grid.contentSize.width
        #expect(shown.style == .legacy ? bar > 10 : bar == 0, "The scroll bar takes \(bar).")
        // The header's bar ends with its column, 1 pt inside it, and so does the block's.
        #expect(
            await eventually {
                rig.host.layoutSubtreeIfNeeded()
                return frames(of: "trip", in: rig).last.map { abs($0.maxX - columnsEnd() + 1) < 0.5 } == true
            }, "\(frames(of: "trip", in: rig)) for the column to \(columnsEnd())")
        #expect(frames(of: "review", in: rig).last.map { $0.maxX <= columnsEnd() } == true)
    }

    // MARK: Mounting

    /// The grid of `shown` once its columns have the window's width.
    private func mount(_ shown: Case, in rig: CalendarGridRig) async throws -> DayStripScrollView {
        _ = try await rig.ready(["trip", "review"])
        rig.section.show(shown.view, containing: FakeCalendar.date(9))
        rig.window.setContentSize(NSSize(width: shown.width, height: 540))
        let columns = shown.view == .day ? 1 : 7
        var found: DayStripScrollView?
        try #require(
            await eventually {
                rig.host.layoutSubtreeIfNeeded()
                found = views(DayStripScrollView.self, in: rig.host).first
                guard let grid = found, grid.configuration.periodColumns == columns else { return false }
                // Within a scroll bar's width of the window's.
                let drawn = TimeGutterView.width + grid.configuration.columnWidth * CGFloat(columns)
                return abs(drawn - gridWidth(shown)) < 20 && !frames(of: "review", in: rig).isEmpty
            }, "The grid must fill the window.")
        return try #require(found)
    }

    private func gridWidth(_ shown: Case) -> CGFloat {
        shown.view == .day ? shown.width - Self.ledgerWidth : shown.width
    }

    /// The frames of an event's hit areas in the window: its block, or a bar's visible days.
    private func frames(of itemID: String, in rig: CalendarGridRig) -> [CGRect] {
        views(CalendarEventPointerView.HitView.self, in: rig.host)
            .filter { $0.key?.itemID == itemID }
            .map { $0.convert($0.bounds, to: rig.host) }
            .sorted { $0.minX < $1.minX }
    }

    private func views<V: NSView>(_ type: V.Type, in view: NSView) -> [V] {
        (view as? V).map { [$0] } ?? view.subviews.flatMap { views(type, in: $0) }
    }
}
