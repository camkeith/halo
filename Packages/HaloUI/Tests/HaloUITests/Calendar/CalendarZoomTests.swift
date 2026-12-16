import CoreGraphics
import Testing

@testable import HaloUI

/// add-calendar-views D4, U11: ⌘+ and ⌘− step the hour height and the block text; a pinch steps the same way.
/// The section's mounted zoom (the top minute kept, Month and Year unchanged) is `CalendarZoomTests` in AppTests.
@Suite struct CalendarZoomStepTests {
    @Test func stepsThroughTheHeightsAndStopsAtTheEnds() {
        var height: CGFloat = 48
        var upward: [CGFloat] = []
        for _ in 0..<4 {
            height = CalendarZoom.hourHeight(from: height, steps: 1)
            upward.append(height)
        }
        #expect(upward == [64, 80, 96, 96])
        var downward: [CGFloat] = []
        for _ in 0..<6 {
            height = CalendarZoom.hourHeight(from: height, steps: -1)
            downward.append(height)
        }
        #expect(downward == [80, 64, 48, 40, 32, 32])
        #expect(CalendarZoom.hourHeight(from: 50, steps: 1) == 64)
    }

    @Test func blockTextFollowsTheHeight() {
        let sizes = TimeGridLayout<String>.hourHeights.map(CalendarZoom.titleSize(forHourHeight:))
        #expect(sizes == [12, 12, 12, 13, 14, 16])
    }

    @Test func pinchStepsOncePerQuarterAndDropsAPartialStep() {
        var pinch = CalendarZoom.Pinch()
        #expect(pinch.add(0.1) == 0)
        #expect(pinch.add(0.2) == 1)
        #expect(pinch.add(0.5) == 2)
        #expect(pinch.add(-0.35) == -1)
        pinch.end()
        #expect(pinch.add(0.2) == 0)
        #expect(pinch.add(-0.6) == -1)
    }
}
