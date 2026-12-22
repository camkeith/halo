import Foundation
import HaloCore
import Testing

@Suite struct WaveformEnvelopeTests {
    private static func envelope(_ samples: [Float], chunk: Int? = nil) -> WaveformEnvelope {
        var envelope = WaveformEnvelope()
        samples.withUnsafeBufferPointer { buffer in
            guard let chunk else {
                envelope.append(buffer)
                return
            }
            var start = 0
            while start < buffer.count {
                let end = min(buffer.count, start + chunk)
                envelope.append(UnsafeBufferPointer(rebasing: buffer[start..<end]))
                start = end
            }
        }
        envelope.finish()
        return envelope
    }

    @Test func onePeakPerTenMilliseconds() {
        var samples = [Float](repeating: 0, count: 480)
        samples[10] = -0.5
        samples[200] = 0.25
        samples[479] = 0.75
        let envelope = Self.envelope(samples)
        #expect(envelope.peaks == [0.5, 0.25, 0.75])
        #expect(envelope.seconds == 0.03)
    }

    @Test func aTrailingPartialWindowIsTheLastPeak() {
        let envelope = Self.envelope([Float](repeating: 0.1, count: 170))
        #expect(envelope.peaks.count == 2)
    }

    @Test func silenceMapsToTheFloor() {
        let envelope = Self.envelope([Float](repeating: 0, count: 16_000))
        #expect(envelope.columns(width: 200).allSatisfy { $0 == 0 })
        #expect(WaveformEnvelope.height(0, in: 36) == 1)
        #expect(WaveformEnvelope.level(1) == 1)
        #expect(WaveformEnvelope.level(0.001) == 0)
        #expect(abs(WaveformEnvelope.level(0.1) - 0.6) < 0.0001)
    }

    @Test func chunkedFeedingEqualsOnePass() {
        let samples = (0..<50_000).map { Float(sin(Double($0) / 37)) * Float($0 % 977) / 977 }
        #expect(Self.envelope(samples) == Self.envelope(samples, chunk: 333))
        #expect(Self.envelope(samples) == Self.envelope(samples, chunk: 160))
        #expect(Self.envelope(samples) == Self.envelope(samples, chunk: 1))
    }

    @Test func shortColumnsKeepTheirMaxima() {
        // 3 s at 600 pt: 300 peaks over 300 columns, one peak each.
        var peaks = [Float](repeating: 0.01, count: 300)
        peaks[150] = 0.9
        let columns = WaveformEnvelope(peaks: peaks).columns(width: 600)
        #expect(columns.count == 300)
        #expect(columns[150] == 0.9)
        // A recording shorter than the columns stretches.
        #expect(WaveformEnvelope(peaks: [0.2, 0.4]).columns(width: 20).count == 10)
    }

    @Test func fortyFiveMinutesKeepTheirPauses() {
        // Speech bursts of 20 s at 0.5 with a 1 s click, then 40 s of near silence with one click.
        var peaks: [Float] = []
        for _ in 0..<45 {
            peaks += [Float](repeating: 0.5, count: 2_000)
            peaks += [Float](repeating: 0.001, count: 4_000)
            peaks[peaks.count - 2_000] = 0.9
        }
        let columns = WaveformEnvelope(peaks: peaks).columns(width: 600)
        #expect(columns.count == 300)
        // Each column spans 9 s; columns inside the pauses drop to the floor despite the click.
        let floorColumns = columns.filter { WaveformEnvelope.level($0) == 0 }
        #expect(floorColumns.count > 100)
        #expect(columns.contains { WaveformEnvelope.level($0) > 0.8 })
    }

    @Test func tenMinutesReduceQuickly() {
        let samples = [Float](repeating: 0.25, count: 16_000 * 600)
        // This thread's own processor time, the best of three: suites running beside it stretch the wall clock, not
        // the work, and the work is what this bounds.
        let work = (0..<3).map { _ in
            let start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
            _ = Self.envelope(samples, chunk: 160_000)
            return Duration.nanoseconds(Int64(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - start))
        }.min()!
        #expect(work < timingBudget(.milliseconds(50)))
    }
}
