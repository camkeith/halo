import Foundation
import HaloCore
import Testing

@testable import HaloUI

@Suite struct GraphTimeStripTests {
    private func date(_ text: String) -> Date { LibraryTestSupport.instant(text) }

    @Test func movingTypedBoundsPreservesLocalClockAcrossSpringForward() {
        let calendar = LibraryTestSupport.calendar("America/Los_Angeles")
        let range = DateInterval(start: date("2026-03-07T23:07:00Z"), end: date("2026-03-07T23:22:00Z"))
        var brush = TimeStripBrush(selection: range, calendar: calendar) { _ in }
        brush.nudge(.window, by: 1)
        #expect(brush.displayed.start == date("2026-03-08T22:07:00Z"))
        #expect(brush.displayed.end == date("2026-03-08T22:22:00Z"))
        brush.cancel()
        brush.beginDrag(.end)
        brush.previewDrag(by: 1)
        #expect(brush.displayed.end == date("2026-03-08T22:22:00Z"))
        brush.cancel()
        brush.finishDrag()
        #expect(brush.displayed == range)
    }

    @Test func drawingPreviewCanCancelAndCommitOnce() {
        let calendar = LibraryTestSupport.calendar("America/Los_Angeles")
        let initial = DateInterval(start: date("2026-03-06T08:00:00Z"), end: date("2026-03-09T07:00:00Z"))
        let drawn = DateInterval(start: date("2026-03-08T08:00:00Z"), end: date("2026-03-09T07:00:00Z"))
        var commits: [DateInterval] = []
        var brush = TimeStripBrush(selection: initial, calendar: calendar) { commits.append($0) }
        brush.previewDraw(drawn)
        #expect(brush.displayed == drawn && commits.isEmpty)
        brush.cancel()
        brush.applyKeyboard()
        #expect(brush.displayed == initial && commits.isEmpty)
        brush.previewDraw(drawn)
        brush.applyKeyboard()
        brush.applyKeyboard()
        #expect(brush.selection == drawn && commits == [drawn])
    }

    @Test func duringUsesHalfOpenPointsAndIntervals() {
        let start = date("2026-03-08T08:00:00Z")
        let end = date("2026-03-09T07:00:00Z")
        let range = GraphTimeFilter.during(DateInterval(start: start, end: end))
        #expect(range.includes(.point(start)))
        #expect(!range.includes(.point(end)))
        #expect(range.includes(.interval(start: start.addingTimeInterval(-60), end: start.addingTimeInterval(60))))
        #expect(!range.includes(.interval(start: start.addingTimeInterval(-60), end: start)))
        #expect(!range.includes(.interval(start: end, end: nil)))
        #expect(range.includes(.interval(start: start, end: nil)))
        #expect(!range.includes(.interval(start: start, end: start)))
        #expect(!GraphTimeFilter.during(nil).includes(.interval(start: start, end: start)))
    }

    @Test func exactEndHandleIncludesTheReplacementAtTheBoundary() {
        let zone = LibraryTestSupport.calendar("America/Los_Angeles")
        let first = date("2026-11-01T08:30:00Z")
        let second = date("2026-11-01T09:30:00Z")
        let selection = DateInterval(start: first, end: second)
        let strip = GraphTimeStrip(mode: .asOf, brush: TimeStripBrush(selection: selection, calendar: zone) { _ in })
        let scope = strip.committedFilter(committedRange: selection)
        #expect(scope == .asOf(second))
        #expect(!scope.includes(.interval(start: first, end: second)))
        #expect(scope.includes(.interval(start: second, end: nil)))
        #expect(!scope.includes(.point(first)))
        #expect(scope.includes(.point(second)))
    }

    @Test func previewAndCancelPreserveTheSharedLens() throws {
        let calendar = LibraryTestSupport.calendar("America/Los_Angeles")
        let now = date("2026-03-08T18:00:00Z")
        let initial = try #require(DateRangePreset.last7Days.interval(now: now, calendar: calendar))
        var lens = Lens(tagPaths: ["Work/Design"], query: "archive")
        lens.rangePreset = .last7Days
        let original = lens
        var commits = 0
        var strip = GraphTimeStrip(
            mode: .during,
            brush: TimeStripBrush(selection: initial, calendar: calendar) {
                commits += 1
                lens.commitFixedRange($0)
            })

        strip.brush.beginDrag(.start)
        strip.brush.previewDrag(by: 1)
        #expect(strip.isPreviewing)
        #expect(strip.canvasFilter(committedRange: initial) != strip.committedFilter(committedRange: initial))
        #expect(lens == original && commits == 0)

        strip.brush.cancel()
        strip.brush.finishDrag()
        #expect(!strip.isPreviewing)
        #expect(strip.canvasFilter(committedRange: initial) == .during(initial))
        #expect(lens == original && commits == 0)

        strip.brush.nudge(.start, by: 1)
        let preview = strip.canvasFilter(committedRange: initial)
        strip.brush.applyKeyboard()
        strip.brush.applyKeyboard()
        #expect(strip.committedFilter(committedRange: lens.range) == preview)
        #expect(lens.rangePreset == nil && commits == 1)
        #expect(lens.tagPaths == original.tagPaths && lens.query == original.query)
    }

    @Test func allTimeCanPreviewFiniteBoundsAndReturnToUnbounded() {
        let calendar = LibraryTestSupport.calendar("America/Los_Angeles")
        let extent = DateInterval(start: date("2026-03-06T08:00:00Z"), end: date("2026-03-09T07:00:00Z"))
        var strip = GraphTimeStrip(
            mode: .during, brush: TimeStripBrush(selection: extent, calendar: calendar) { _ in })
        #expect(strip.committedFilter(committedRange: nil) == .during(nil))
        strip.brush.nudge(.start, by: 1)
        #expect(strip.canvasFilter(committedRange: nil) == .during(strip.brush.displayed))
        #expect(strip.committedFilter(committedRange: nil) == .during(nil))
        strip.brush.cancel()
        #expect(strip.canvasFilter(committedRange: nil) == .during(nil))
    }

    @Test func presetsUseCivilDaysAndTheGregorianYear() throws {
        let calendar = LibraryTestSupport.calendar("America/Los_Angeles")
        let now = date("2026-03-08T18:00:00Z")
        let seven = try #require(GraphTimePreset.last7Days.interval(now: now, calendar: calendar))
        let thirty = try #require(GraphTimePreset.last30Days.interval(now: now, calendar: calendar))
        let ninety = try #require(GraphTimePreset.last90Days.interval(now: now, calendar: calendar))
        let year = try #require(GraphTimePreset.year.interval(now: now, calendar: calendar))
        #expect(seven.end == date("2026-03-09T07:00:00Z"))
        #expect(seven.duration == 7 * 86_400 - 3_600)
        #expect(thirty.duration == 30 * 86_400 - 3_600)
        #expect(ninety.duration == 90 * 86_400 - 3_600)
        #expect(year.start == date("2026-01-01T08:00:00Z"))
        #expect(year.end == date("2027-01-01T08:00:00Z"))
        #expect(GraphTimePreset.all.interval(now: now, calendar: calendar) == nil)
    }
}
