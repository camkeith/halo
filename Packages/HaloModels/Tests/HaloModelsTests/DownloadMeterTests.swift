import HaloModels
import Testing

/// `DownloadMeter` with synthetic instants: no clock is read and nothing waits.
@Suite struct DownloadMeterTests {
    private let start = ContinuousClock.now
    private let rate: Int64 = 10_000_000

    /// Samples every 100 ms at 10 MB/s for `seconds`.
    private func steady(seconds: Double) -> DownloadMeter {
        var meter = DownloadMeter()
        for tick in 0...Int(seconds * 10) {
            meter.record(completedBytes: rate * Int64(tick) / 10, at: start + .milliseconds(tick * 100))
        }
        return meter
    }

    @Test func steadyRateReadsTenMegabytesPerSecond() throws {
        let meter = steady(seconds: 5)
        let measured = try #require(meter.bytesPerSecond)
        #expect(abs(measured - 10_000_000) / 10_000_000 < 0.01)
        // 50 MB done of 632.1 MB at 10 MB/s.
        let left = try #require(meter.secondsLeft(totalBytes: 632_100_000))
        #expect(abs(left - 58.21) < 0.6)
        #expect(meter.secondsLeft(totalBytes: 40_000_000) == 0)
    }

    @Test func nothingBeforeOneSecondOfSamples() {
        let early = steady(seconds: 0.9)
        #expect(early.bytesPerSecond == nil)
        #expect(early.secondsLeft(totalBytes: 632_100_000) == nil)
        #expect(DownloadMeter().bytesPerSecond == nil)
        #expect(steady(seconds: 1).bytesPerSecond != nil)
    }

    @Test func stallDropsTheRate() throws {
        var meter = steady(seconds: 5)
        let before = try #require(meter.bytesPerSecond)
        let stalledAt = rate * 5
        for tick in 1...20 {
            meter.record(completedBytes: stalledAt, at: start + .seconds(5) + .milliseconds(tick * 100))
        }
        let during = try #require(meter.bytesPerSecond)
        #expect(during < before / 2)
        for tick in 21...40 {
            meter.record(completedBytes: stalledAt, at: start + .seconds(5) + .milliseconds(tick * 100))
        }
        #expect(meter.bytesPerSecond == 0)
        #expect(meter.secondsLeft(totalBytes: 632_100_000) == nil)
    }

    @Test func countGoingBackwardsStartsOver() {
        var meter = steady(seconds: 5)
        meter.record(completedBytes: 1_000, at: start + .seconds(6))
        #expect(meter.bytesPerSecond == nil)
    }
}
