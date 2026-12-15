import Foundation
import HaloCore
import Testing

@Suite struct TimeRulerTests {
    private static func labels(_ duration: Double, _ width: Double) -> [String] {
        TimeRuler.ticks(duration: duration, width: width).compactMap(\.label)
    }

    @Test func threeSecondsAtSixHundredPoints() {
        #expect(Self.labels(3, 600) == ["0:00", "0:01", "0:02"])
    }

    @Test func twelveSecondsAtFourHundredPoints() {
        #expect(TimeRuler.step(duration: 12, width: 400) == 2)
        #expect(Self.labels(12, 400) == ["0:00", "0:02", "0:04", "0:06", "0:08", "0:10"])
    }

    @Test func longerRecordingsPickLargerSteps() {
        #expect(TimeRuler.step(duration: 90, width: 600) == 10)
        #expect(TimeRuler.step(duration: 47 * 60, width: 600) == 300)
        #expect(TimeRuler.step(duration: 2 * 3600 + 300, width: 600) == 600)
        #expect(Self.labels(2 * 3600 + 300, 600).contains("1:00:00"))
    }

    @Test(arguments: [(3.0, 600.0), (12.0, 400.0), (90.0, 600.0), (2820.0, 600.0), (7500.0, 600.0), (0.6, 300.0)])
    func labelsAreAtLeastFortyEightPointsApart(duration: Double, width: Double) {
        let labelled = TimeRuler.ticks(duration: duration, width: width).filter { $0.label != nil }
        for (a, b) in zip(labelled, labelled.dropFirst()) { #expect(b.x - a.x >= 48) }
        for tick in labelled { #expect(tick.x <= width - TimeRuler.endMargin || tick.seconds == 0) }
    }

    @Test func labelsAreElapsedTimesNeverClockTimes() {
        #expect(TimeRuler.label(seconds: 7.9) == "0:07")
        #expect(TimeRuler.label(seconds: 724) == "12:04")
        #expect(TimeRuler.label(seconds: 3729) == "1:02:09")
        #expect(TimeRuler.label(seconds: -1) == "0:00")
        for tick in TimeRuler.ticks(duration: 2820, width: 600) {
            if let label = tick.label {
                #expect(!label.contains("AM") && !label.contains("PM"))
            }
        }
    }

    @Test func minorTicksAppearOnlyWhenTheyFit() {
        let ticks = TimeRuler.ticks(duration: 12, width: 400)
        let minors = ticks.filter { !$0.isMajor }
        #expect(!minors.isEmpty)
        for (a, b) in zip(ticks.sorted { $0.x < $1.x }, ticks.sorted { $0.x < $1.x }.dropFirst()) {
            #expect(b.x - a.x >= 8 - 0.0001)
        }
    }
}
