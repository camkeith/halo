import Foundation
import HaloCore
import Testing

@Suite struct EnergyGateTests {
    /// Deterministic room noise: uniform samples of the given amplitude from a fixed linear congruential generator.
    struct Noise {
        var seed: UInt32 = 0x1234_5678
        mutating func samples(_ count: Int, amplitude: Float) -> [Float] {
            (0..<count).map { _ in
                seed = seed &* 1_664_525 &+ 1_013_904_223
                return (Float(seed >> 8) / Float(1 << 24) * 2 - 1) * amplitude
            }
        }
    }

    static func tone(_ count: Int, amplitude: Float) -> [Float] {
        (0..<count).map { amplitude * sin(Float($0) * 2 * .pi * 220 / 16_000) }
    }

    static let frame = EnergyGate.frameSamples

    // MARK: Energy gate

    @Test func aQuietMinuteNeverOpens() {
        var gate = EnergyGate()
        var noise = Noise()
        var events: [EnergyGate.Event] = []
        for _ in 0..<60 { events += gate.process(noise.samples(16_000, amplitude: 0.001)) }
        #expect(events.isEmpty)
        #expect(!gate.isOpen)
    }

    @Test func speechOpensWithTwoSecondsOfPreRollAndTwoSecondsBelowCloseIt() {
        var noise = Noise()
        let quietBefore = 320 * Self.frame
        let loud = 32 * Self.frame
        var input = noise.samples(quietBefore, amplitude: 0.001)
        input += Self.tone(loud, amplitude: 0.2)
        input += noise.samples(4 * 16_000, amplitude: 0.001)

        var gate = EnergyGate()
        let events = gate.process(input)
        let toneStart = Int64(quietBefore)
        #expect(
            events == [
                .opened(keepFrom: toneStart - 32_000),
                .closed(at: toneStart + Int64(loud) + Int64(EnergyGate.closeFrames * Self.frame)),
            ])
        #expect(EnergyGate.preRollSamples == 32_000)

        // The chunk size never changes a decision.
        var chunked = EnergyGate()
        var chunkedEvents: [EnergyGate.Event] = []
        var index = 0
        while index < input.count {
            let end = min(input.count, index + 1_000)
            chunkedEvents += chunked.process(Array(input[index..<end]))
            index = end
        }
        #expect(chunkedEvents == events)
    }

    @Test func oneLoudFrameDoesNotOpen() {
        var noise = Noise()
        var input = noise.samples(100 * Self.frame, amplitude: 0.001)
        input += Self.tone(Self.frame, amplitude: 0.2)
        input += noise.samples(100 * Self.frame, amplitude: 0.001)
        var gate = EnergyGate()
        #expect(gate.process(input).isEmpty)
    }

    @Test func preRollNeverStartsBeforeTheStream() {
        var noise = Noise()
        var input = noise.samples(4 * Self.frame, amplitude: 0.001)
        input += Self.tone(8 * Self.frame, amplitude: 0.2)
        var gate = EnergyGate()
        #expect(gate.process(input) == [.opened(keepFrom: 0)])
    }

    @Test func theFloorFollowsALouderRoom() {
        // A fan starts and stays on: once the floor has caught up, the gate closes and stays closed.
        var noise = Noise()
        var gate = EnergyGate()
        _ = gate.process(noise.samples(10 * 16_000, amplitude: 0.001))
        var events: [EnergyGate.Event] = []
        for _ in 0..<90 { events += gate.process(noise.samples(16_000, amplitude: 0.01)) }
        #expect(!gate.isOpen)
        #expect(events.count == 2)
        let tail = gate.process(noise.samples(60 * 16_000, amplitude: 0.01))
        #expect(tail.isEmpty)
    }


    @Test func anExactZeroSignalNeverOpens() {
        var gate = EnergyGate()
        var events: [EnergyGate.Event] = []
        for _ in 0..<120 { events += gate.process([Float](repeating: 0, count: 16_000)) }
        #expect(events.isEmpty)
        #expect(!gate.isOpen)
    }

    @Test func speechAfterDigitalSilenceStillOpens() {
        var gate = EnergyGate()
        let quiet = 320 * Self.frame
        var events = gate.process([Float](repeating: 0, count: quiet))
        events += gate.process(Self.tone(16_000, amplitude: 0.2))
        #expect(events == [.opened(keepFrom: Int64(quiet) - 32_000)])
    }
}
