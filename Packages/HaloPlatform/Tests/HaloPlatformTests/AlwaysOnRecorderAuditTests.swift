import Foundation
import HaloCore
import Testing

@testable import HaloPlatform

/// The code auditor's repros from rounds 1 to 3, kept as regression tests.
@Suite struct AuditReproAlwaysOnR3Tests {
    typealias T = AlwaysOnRecorderTests
    typealias F = AlwaysOnRecorderTimingTests.Feeder
    static let rate = 16_000

    static func cancelled(_ id: UUID) -> DictationSignal {
        .settled(sessionID: id, outcome: .cancelled, endToInsertMilliseconds: nil, engine: nil)
    }
    static func loud(_ s: some Collection<Float>) -> Int { s.filter { abs($0) > 0.01 }.count }
    static func sample(_ second: Double) -> Int { Int((second * Double(rate)).rounded()) }

    // MARK: Round 1 and 2 repros, ported to dictation(_:at:)

    @Test func r1LateKeyDownStillZeroesTheDictation() async throws {
        var rig = T.Rig()
        rig.tape.quiet(10)
        rig.tape.speech(10)
        rig.tape.quiet(40)
        try await rig.recorder.start()
        await rig.play(0..<15)
        let id = UUID()
        await rig.recorder.dictation(.keyDown(sessionID: id, uptimeNanoseconds: T.host(14.5)), at: T.host(15))
        await rig.recorder.dictation(Self.cancelled(id), at: T.host(16.25))
        await rig.play(15..<60)
        let samples = await rig.sink.pieces.first?.samples ?? []
        let leaked = samples[Self.sample(6.5)..<Self.sample(8.25)].filter { $0 != 0 }.count
        #expect(leaked == 0, "dictated samples written: \(leaked)")
    }

    @Test func r1DriftingDeviceClockStillZeroesTheDictation() async throws {
        var rig = T.Rig()
        rig.tape.quiet(90)
        rig.tape.speech(20)
        rig.tape.quiet(40)
        let skew = 1.001
        func host(_ i: Int) -> UInt64 { T.base + UInt64((Double(i) / Double(Self.rate) * skew * 1e9).rounded()) }
        try await rig.recorder.start()
        var index = 0
        func play(until second: Int) async {
            while index < second * Self.rate {
                await rig.recorder.ingest(
                    TimedChunk(samples: rig.tape.samples(index..<(index + 1_600)), hostTime: host(index)))
                index += 1_600
                if index % Self.rate == 0 { await rig.recorder.settled() }
            }
        }
        await play(until: 99)
        let id = UUID()
        await rig.recorder.dictation(
            .keyDown(sessionID: id, uptimeNanoseconds: host(100 * Self.rate)), at: host(100 * Self.rate))
        await rig.recorder.dictation(Self.cancelled(id), at: host(102 * Self.rate))
        await play(until: 150)
        let samples = await rig.sink.pieces.first?.samples ?? []
        let leaked = samples[((100 - 88) * Self.rate)..<((102 - 88) * Self.rate)].filter { $0 != 0 }.count
        #expect(leaked == 0, "dictated samples written: \(leaked)")
    }

    @Test func r2KeyDownJustInsideTheHoldbackNeverReachesTheDetector() async throws {
        var rig = T.Rig()
        rig.tape.quiet(10)
        rig.tape.speech(10)
        rig.tape.quiet(40)
        try await rig.recorder.start()
        var feeder = F(rig)
        await feeder.play(to: 14.9)
        let id = UUID()
        await rig.recorder.dictation(.keyDown(sessionID: id, uptimeNanoseconds: T.host(14.0)), at: T.host(14.9))
        await feeder.play(to: 18)
        await rig.recorder.dictation(Self.cancelled(id), at: T.host(18))
        await feeder.play(to: 60)
        let heard = await rig.detector.received.values.reduce(0) { $0 + Self.loud($1) }
        let outside =
            Self.loud(rig.tape.samples((10 * Self.rate)..<(14 * Self.rate)))
            + Self.loud(rig.tape.samples((18 * Self.rate)..<(20 * Self.rate)))
        #expect(heard <= outside, "dictated samples sent to the detector: \(heard - outside)")
    }

    /// Round 2 informational residual (N1), now expected to be zero.
    @Test func r2KeyDownThreeSecondsLateLeavesNothing() async throws {
        var rig = T.Rig()
        rig.tape.quiet(10)
        rig.tape.speech(10)
        rig.tape.quiet(40)
        try await rig.recorder.start()
        await rig.play(0..<17)
        let id = UUID()
        await rig.recorder.dictation(.keyDown(sessionID: id, uptimeNanoseconds: T.host(14.0)), at: T.host(17))
        await rig.recorder.dictation(Self.cancelled(id), at: T.host(18))
        await rig.play(17..<60)
        let samples = await rig.sink.pieces.first?.samples ?? []
        let leaked = Self.loud(samples[(6 * Self.rate)..<(10 * Self.rate)])
        #expect(leaked == 0)
    }

    /// Ten seconds late, across a piece end (30 s of quiet between): the ended piece is zeroed too.
    @Test func r3KeyDownTenSecondsLate() async throws {
        var rig = T.Rig()
        rig.tape.quiet(10)
        rig.tape.speech(10)
        rig.tape.quiet(40)
        try await rig.recorder.start()
        await rig.play(0..<24)
        let id = UUID()
        await rig.recorder.dictation(.keyDown(sessionID: id, uptimeNanoseconds: T.host(14.0)), at: T.host(24))
        await rig.recorder.dictation(Self.cancelled(id), at: T.host(24))
        await rig.play(24..<60)
        let samples = await rig.sink.pieces.first?.samples ?? []
        let leaked = Self.loud(samples[(6 * Self.rate)..<min(samples.count, 14 * Self.rate)])
        #expect(leaked == 0, "leaked \(leaked)")
    }

    // MARK: New probes

    /// Nine 90 ms gaps inside one second (each under the jump limit). The release test uses the second's first host
    /// time plus 2 s nominal, so the second leaves the holdback well under 1 s after its true end. A key-down 0.5 s late
    /// near the end of that second then reaches the detector.
    @Test(arguments: [true, false]) func gapsInsideASecondShortenTheHoldback(gaps withGaps: Bool) async throws {
        var rig = T.Rig()
        rig.tape.quiet(10)
        rig.tape.speech(4)
        rig.tape.burst(at: 15_200)
        rig.tape.quiet(40)
        try await rig.recorder.start()
        let rate = Self.rate
        @Sendable func host(_ position: Int) -> UInt64 {
            let t = Double(position) / Double(rate)
            guard withGaps else { return T.host(t) }
            let gaps: Double
            if t < 14 { gaps = 0 } else if t >= 15 { gaps = 0.81 } else { gaps = 0.09 * floor((t - 14) * 10 + 1e-9) }
            return T.host(t + gaps)
        }
        var feeder = F(rig)
        feeder.host = host
        let instant = host(Self.sample(14.95))
        // The signal arrives 0.5 s after the key-down instant, on the input's host times.
        let arrival = Double(instant - T.base) / 1e9 + 0.5 - (withGaps ? 0.81 : 0)
        await feeder.play(to: arrival)
        let id = UUID()
        await rig.recorder.dictation(.keyDown(sessionID: id, uptimeNanoseconds: instant), at: instant + 500_000_000)
        await feeder.play(to: 18)
        await rig.recorder.dictation(Self.cancelled(id), at: host(Self.sample(18)))
        await feeder.play(to: 70)
        let heard = await rig.detector.received.values.reduce(0) { $0 + Self.loud($1) }
        let outside = Self.loud(rig.tape.samples(Self.sample(10)..<Self.sample(14)))
        let leakedToDetector = heard - outside
        #expect(leakedToDetector <= 0, "dictated samples sent to the detector: \(leakedToDetector)")
    }

    /// A key-down signal that arrives after stop (no signalsDelivered) whose instant is older than the holdback:
    /// the released seconds were written by the flush, and the owner's rewrites zero them afterwards.
    @Test func aLateKeyDownAfterStopStillZeroes() async throws {
        var rig = T.Rig()
        rig.tape.quiet(10)
        rig.tape.speech(12)
        var feeder = F(rig)
        try await rig.recorder.start()
        await feeder.play(to: 16.3)
        await rig.recorder.stop(at: T.host(16.25))
        await rig.recorder.dictation(.keyDown(sessionID: UUID(), uptimeNanoseconds: T.host(13.5)), at: T.host(16.3))
        await rig.recorder.settled()
        let samples = await rig.sink.pieces.first?.samples ?? []
        let leaked = Self.loud(samples[Self.sample(5.5)..<min(samples.count, Self.sample(7))])
        #expect(leaked == 0, "dictated samples kept after a stop: \(leaked)")
    }

    /// A key-down and its settle both stamped early (0.5 s dictation) but delivered 3 s late: how much
    /// non-dictated audio is zeroed and marked as a dictation span.
    @Test func lateSignalsOverZero() async throws {
        var rig = T.Rig()
        rig.tape.quiet(10)
        rig.tape.speech(12)
        rig.tape.quiet(40)
        var feeder = F(rig)
        try await rig.recorder.start()
        await feeder.play(to: 17.5)
        let id = UUID()
        await rig.recorder.dictation(.keyDown(sessionID: id, uptimeNanoseconds: T.host(14.0)), at: T.host(14.0))
        await rig.recorder.dictation(Self.cancelled(id), at: T.host(14.5))
        await feeder.play(to: 70)
        let samples = await rig.sink.pieces.first?.samples ?? []
        let zeroedAfterSettle =
            Self.sample(16.5) - Self.sample(14.5) - Self.loud(samples[Self.sample(6.5)..<Self.sample(8.5)])
        let ops = await rig.sink.ops
        #expect(Self.loud(samples[Self.sample(6)..<Self.sample(6.5)]) == 0)
        // The zeroed range runs to what was written when the key-down came; only the dictated part is a span.
        #expect(zeroedAfterSettle > 0)
        #expect(ops.contains(.lateDictation(conversation: 0, Self.sample(6), Self.sample(6.5))))
        #expect(!ops.contains { if case .dictation = $0 { true } else { false } })
    }
    /// A key-down whose instant falls strictly inside a 90 ms gap between two chunks (mutant A2): the mute must start
    /// at the first sample after the gap.
    @Test func aKeyDownInsideAGapMutesFromTheNextChunk() async throws {
        var rig = T.Rig()
        rig.tape.quiet(10)
        rig.tape.speech(12)
        rig.tape.quiet(40)
        var feeder = F(rig)
        try await rig.recorder.start()
        await feeder.play(to: 14.2)
        feeder.host = { T.host(Double($0) / Double(AlwaysOnRecorderTimingTests.rate) + 0.09) }
        await feeder.play(to: 14.5)
        let id = UUID()
        // Host 14.25 is inside the gap: tape 14.1's chunk ends at host 14.2, tape 14.2's starts at host 14.29.
        await rig.recorder.dictation(.keyDown(sessionID: id, uptimeNanoseconds: T.host(14.25)), at: T.host(14.59))
        await feeder.play(to: 17)
        await rig.recorder.dictation(Self.cancelled(id), at: T.host(17.09))
        await feeder.play(to: 70)
        let leaked = await AlwaysOnRecorderTimingTests.loudWritten(rig, tape: Self.sample(14.2)..<Self.sample(17))
        #expect(leaked == 0)
    }
}
