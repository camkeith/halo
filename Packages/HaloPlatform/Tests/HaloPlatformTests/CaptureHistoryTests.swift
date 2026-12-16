import Darwin
import Testing

@testable import HaloPlatform

@Suite struct CaptureHistoryTests {
    /// Host ticks are nanoseconds, so instants are exact.
    private let timebase = mach_timebase_info_data_t(numer: 1, denom: 1)
    private let t0: UInt64 = 1_000_000_000

    /// Two 480-frame cycles at 48 kHz: 160 history samples (10 ms) each.
    private func twoCycles() -> CaptureHistory {
        var history = CaptureHistory()
        history.append(
            [Float](repeating: 0, count: 320),
            anchors: [
                .init(sampleIndex: 0, hostTime: t0, sampleRate: 48_000),
                .init(sampleIndex: 160, hostTime: t0 + 10_000_000, sampleRate: 48_000),
            ])
        return history
    }

    @Test func indexInsideACycleIsSamplePrecise() {
        let history = twoCycles()
        for sample in 0..<160 {
            // 62,500 ns per 16 kHz sample.
            #expect(history.index(at: t0 + UInt64(sample) * 62_500, timebase: timebase) == sample)
            #expect(history.index(at: t0 + 10_000_000 + UInt64(sample) * 62_500, timebase: timebase) == 160 + sample)
        }
        // A third of a sample rounds down, two thirds round up.
        #expect(history.index(at: t0 + 62_500 * 4 + 20_000, timebase: timebase) == 4)
        #expect(history.index(at: t0 + 62_500 * 4 + 42_000, timebase: timebase) == 5)
    }

    @Test func indexIsClampedToItsCycle() {
        var history = CaptureHistory()
        // A gap of 50 ms between two 10 ms cycles (a rebuild).
        history.append(
            [Float](repeating: 0, count: 320),
            anchors: [
                .init(sampleIndex: 0, hostTime: t0, sampleRate: 48_000),
                .init(sampleIndex: 160, hostTime: t0 + 60_000_000, sampleRate: 48_000),
            ])
        #expect(history.index(at: t0 + 30_000_000, timebase: timebase) == 160)
    }

    @Test func instantBeforeTheFirstAnchorIsTheFirstSample() {
        let history = twoCycles()
        #expect(history.index(at: t0 - 5_000_000, timebase: timebase) == 0)
        #expect(history.index(at: 0, timebase: timebase) == 0)
    }

    @Test func noAnchorsGivesTheNextSample() {
        #expect(CaptureHistory().index(at: t0, timebase: timebase) == 0)
    }

    @Test func thirtyOneSecondsKeepTheLastThirty() {
        var history = CaptureHistory()
        // 31 s in 10 ms cycles; sample values equal their index.
        for cycle in 0..<3_100 {
            let start = cycle * 160
            history.append(
                (start..<(start + 160)).map { Float($0) },
                anchors: [
                    .init(sampleIndex: start, hostTime: t0 + UInt64(cycle) * 10_000_000, sampleRate: 48_000)
                ])
        }
        #expect(history.endIndex == 496_000)
        #expect(history.oldestIndex == 16_000)
        #expect(history.samples(from: 0, to: 16_010) == (16_000..<16_010).map { Float($0) })
        #expect(history.samples(from: 495_990, to: 500_000) == (495_990..<496_000).map { Float($0) })
        // A read across the ring's wrap point.
        #expect(history.samples(from: 479_995, to: 480_005) == (479_995..<480_005).map { Float($0) })
        // An instant whose cycle has left the ring clamps to the oldest sample.
        #expect(history.index(at: t0, timebase: timebase) == 16_000)
        #expect(history.index(at: t0 + 3_000 * 10_000_000 + 62_500 * 7, timebase: timebase) == 480_007)
    }

    @Test func clearZeroesEverySample() {
        var history = twoCycles()
        history.append([Float](repeating: 0.5, count: 48_000), anchors: [])
        #expect(history.storage.contains { $0 != 0 })
        history.clear()
        #expect(history.storage.allSatisfy { $0 == 0 })
        #expect(history.endIndex == 0)
        #expect(history.anchorCount == 0)
        #expect(history.samples(from: 0, to: 480_000).isEmpty)
        #expect(history.index(at: t0, timebase: timebase) == 0)
    }
}
