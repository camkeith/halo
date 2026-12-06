import Foundation
import HaloPlatform
import Testing

@Suite struct CaptureMeterTests {
    @Test func gateOpensAtFloorPlusSixAndClosesAtPlusThree() {
        var meter = CaptureMeter(noiseFloorDBFS: -60)
        let quiet = [Float](repeating: 0, count: 160)
        // Constant buffers lose a little into the high residual; aim well above the thresholds.
        let open = loudSamples(dbfs: -50)  // above floor + 6
        let hold = loudSamples(dbfs: -55)  // between open (−54) and close (−57)
        let close = loudSamples(dbfs: -58)  // below close

        #expect(!meter.process(samples: quiet, durationSeconds: 0.01).gateOpen)
        let opened = meter.process(samples: open, durationSeconds: 0.01)
        #expect(opened.gateOpened)
        #expect(opened.gateOpen)
        #expect(meter.process(samples: hold, durationSeconds: 0.01).gateOpen)
        let closed = meter.process(samples: close, durationSeconds: 0.01)
        #expect(!closed.gateOpen)
        #expect(!closed.gateOpened)
    }

    @Test func digitalSilenceArmsAfterTwoPointFiveSecondsBelowThreshold() {
        var meter = CaptureMeter(noiseFloorDBFS: -100)
        let quiet = [Float](repeating: 0, count: 160)
        var reading = meter.process(samples: quiet, durationSeconds: 2.4)
        #expect(!reading.digitalSilence)
        reading = meter.process(samples: quiet, durationSeconds: 0.2)
        #expect(reading.digitalSilence)
        let loud = loudSamples(dbfs: -40)
        reading = meter.process(samples: loud, durationSeconds: 0.01)
        #expect(!reading.digitalSilence)
    }

    @Test func dualBandSplitsEnergy() {
        var meter = CaptureMeter(noiseFloorDBFS: -100)
        // A slow wave concentrates in the low pole; a rapid alternate concentrates in the high residual.
        var slow: [Float] = []
        slow.reserveCapacity(320)
        for i in 0..<320 {
            slow.append(Float(sin(Double(i) * 0.02)))
        }
        let slowReading = meter.process(samples: slow, durationSeconds: 0.02)
        meter.reset()
        var fast: [Float] = []
        fast.reserveCapacity(320)
        for i in 0..<320 {
            fast.append(i % 2 == 0 ? 0.9 : -0.9)
        }
        let fastReading = meter.process(samples: fast, durationSeconds: 0.02)
        #expect(slowReading.lowDBFS > slowReading.highDBFS)
        #expect(fastReading.highDBFS > fastReading.lowDBFS)
    }

    @Test func processingEstimateIsAudioTimesRealtimeFactor() {
        #expect(ProcessingEstimate.make(audioSeconds: 2, realtimeFactor: 0.4).seconds == 0.8)
        #expect(ProcessingEstimate.make(audioSeconds: -1, realtimeFactor: 2).seconds == 0)
    }

    private func loudSamples(dbfs: Double) -> [Float] {
        let amplitude = Float(pow(10, dbfs / 20))
        return [Float](repeating: amplitude, count: 160)
    }
}
