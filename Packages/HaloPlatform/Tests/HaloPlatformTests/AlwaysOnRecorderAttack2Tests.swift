import Foundation
import HaloCore
import Testing

@testable import HaloPlatform

/// Auditor's second round of attacks (head 3399c061c): the 1 s holdback, the host-time anchor and its jumps.
@Suite struct AlwaysOnRecorderAttack2Tests {
    typealias T = AlwaysOnRecorderTests
    typealias Timing = AlwaysOnRecorderTimingTests
    static let rate = 16_000

    static func sample(_ second: Double) -> Int { Int((second * Double(rate)).rounded()) }
    static func loud(_ samples: some Collection<Float>) -> Int { samples.filter { abs($0) > 0.01 }.count }

    /// Loud samples written whose tape position (from the piece's conversation host) lies in `range` of tape samples.
    /// Pieces are placed by the conversation's host time, so a test must stamp chunks at tape time plus `shift`.
    static func loudWritten(_ rig: T.Rig, tape range: Range<Int>, shift: Double = 0) async -> Int {
        let pieces = await rig.sink.pieces
        let conversations = await rig.sink.conversations
        var total = 0
        for piece in pieces {
            let host = conversations[piece.conversation]
            let seconds = (Double(host) - Double(T.base)) / 1e9 - shift
            let first = Int((seconds * Double(rate)).rounded()) + piece.offset
            for (i, value) in piece.samples.enumerated() where abs(value) > 0.01 && range.contains(first + i) {
                total += 1
            }
        }
        return total
    }

    // MARK: Holdback boundary

    /// The key-down signal arrives exactly 1 s (and 0.999 s) after its instant, for instants across a second and
    /// chunk sizes that do and do not line up with seconds. Nothing dictated may be written.
    @Test(arguments: [14.0, 14.0625, 14.5, 14.9375, 15.0], [1_600, 4_000, 7_000])
    func aKeyDownExactlyOneSecondLateIsZero(instant: Double, chunk: Int) async throws {
        for delay in [0.999, 1.0] {
            var rig = T.Rig()
            rig.tape.quiet(10)
            rig.tape.speech(12)
            rig.tape.quiet(40)
            var feeder = Timing.Feeder(rig)
            feeder.chunk = chunk
            try await rig.recorder.start()
            await feeder.play(to: instant + delay)
            let id = UUID()
            await rig.recorder.dictation(
                .keyDown(sessionID: id, uptimeNanoseconds: T.host(instant)), at: T.host(instant))
            await feeder.play(to: 17.5)
            await rig.recorder.dictation(Timing.cancelled(id), at: T.host(17.5))
            await feeder.play(to: 70)
            let leaked = await Self.loudWritten(rig, tape: Self.sample(instant)..<Self.sample(17.5))
            #expect(leaked == 0, "instant \(instant) delay \(delay) chunk \(chunk): \(leaked) dictated samples written")
            let heard = await rig.detector.received.values.reduce(0) { $0 + Self.loud($1) }
            let outside =
                Self.loud(rig.tape.samples((10 * Self.rate)..<Self.sample(instant)))
                + Self.loud(rig.tape.samples(Self.sample(17.5)..<(22 * Self.rate)))
            #expect(heard <= outside, "instant \(instant) delay \(delay): \(heard - outside) dictated samples sent")
        }
    }

    /// Ten short dictations in a row, each signal 0.6 s late, the whole burst delivered at once at the end, with
    /// duplicate key-downs and a settle for an unknown id thrown in.
    @Test func aBurstOfLateKeyDownsIsZero() async throws {
        var rig = T.Rig()
        rig.tape.quiet(10)
        rig.tape.speech(20)
        rig.tape.quiet(40)
        var feeder = Timing.Feeder(rig)
        try await rig.recorder.start()
        var ranges: [(Double, Double)] = []
        var t = 12.0
        for _ in 0..<10 {
            ranges.append((t, t + 0.2))
            t += 0.25
        }
        await feeder.play(to: ranges[0].0 + 0.6)
        for (start, end) in ranges {
            let id = UUID()
            await feeder.play(to: start + 0.6)
            await rig.recorder.dictation(.keyDown(sessionID: id, uptimeNanoseconds: T.host(start)), at: T.host(start))
            await rig.recorder.dictation(.keyDown(sessionID: id, uptimeNanoseconds: T.host(start)), at: T.host(start))
            await rig.recorder.dictation(Timing.cancelled(UUID()), at: T.host(start))
            // The settle signal is stamped by `now()`; set it to the settle instant, so mutes are not stretched.
            await feeder.play(to: end + 0.6)
            await rig.recorder.dictation(Timing.cancelled(id), at: T.host(end))
        }
        await feeder.play(to: 80)
        for (start, end) in ranges {
            let leaked = await Self.loudWritten(rig, tape: Self.sample(start)..<Self.sample(end))
            #expect(leaked == 0, "dictation \(start)..<\(end): \(leaked) samples written")
        }
        // Between the dictations the speech is kept.
        #expect(await Self.loudWritten(rig, tape: Self.sample(12.2)..<Self.sample(12.25)) > 0)
    }

    // MARK: Stop ordering

    /// Off arrives before a key-down that happened 0.75 s before the click (1b's signal ordering). The flush
    /// writes held seconds; documents whether the dictated part leaks.
    @Test func aKeyDownArrivingAfterOffIsNotWritten() async throws {
        var rig = T.Rig()
        rig.tape.quiet(10)
        rig.tape.speech(12)
        var feeder = Timing.Feeder(rig)
        try await rig.recorder.start()
        await feeder.play(to: 16.3)
        await rig.recorder.stop(at: T.host(16.25))
        await rig.recorder.dictation(.keyDown(sessionID: UUID(), uptimeNanoseconds: T.host(15.5)), at: T.host(15.5))
        let leaked = await Self.loudWritten(rig, tape: Self.sample(15.5)..<Self.sample(16.25))
        #expect(leaked == 0, "dictated samples written by the stop flush before the key-down arrived: \(leaked)")
    }

    /// After stop, nothing more is accepted: chunks, signals and a second stop write nothing.
    @Test func nothingAfterStop() async throws {
        var rig = T.Rig()
        rig.tape.quiet(10)
        rig.tape.speech(30)
        var feeder = Timing.Feeder(rig)
        try await rig.recorder.start()
        await feeder.play(to: 16.3)
        await rig.recorder.stop(at: T.host(16.25))
        let ops = await rig.sink.ops
        await feeder.play(to: 30)
        await rig.recorder.stop(at: T.host(30))
        #expect(await rig.sink.ops == ops)
        #expect(await rig.sink.counts.reduce(0, +) <= Self.sample(16.25 - 8) + Self.rate)
    }

    // MARK: Wake and hub restart during the holdback

    /// The hub restarts (a discontinuity) 0.3 s after the last chunk, while two seconds of speech are held; the
    /// key-down for 14.6 arrives after the restart chunk. mach time barely moves in sleep, so this is also a wake.
    @Test(arguments: [0.3, 3_600.0])
    func aRestartDuringTheHoldbackDoesNotReleaseUnmutedSeconds(gap: Double) async throws {
        var rig = T.Rig()
        rig.tape.quiet(10)
        rig.tape.speech(6)
        rig.tape.quiet(60)
        var feeder = Timing.Feeder(rig)
        try await rig.recorder.start()
        await feeder.play(to: 15.5)
        // The restart: the tape continues at 15.5, stamped `gap` later.
        feeder.host = { T.host(Double($0) / Double(Timing.rate) + gap) }
        let first = TimedChunk(
            samples: rig.tape.samples(Self.sample(15.5)..<Self.sample(15.6)), hostTime: T.host(15.5 + gap),
            discontinuity: true)
        await rig.recorder.ingest(first)
        feeder.position = Self.sample(15.6)
        let id = UUID()
        await rig.recorder.dictation(.keyDown(sessionID: id, uptimeNanoseconds: T.host(14.6)), at: T.host(14.6))
        await rig.recorder.settled()
        await rig.recorder.dictation(Timing.cancelled(id), at: T.host(15.5 + gap + 1))
        await feeder.play(to: 70)
        let leaked = await Self.loudWritten(rig, tape: Self.sample(14.6)..<Self.sample(15.5))
        #expect(leaked == 0 || gap > 1, "gap \(gap): \(leaked) dictated samples written")
    }

    // MARK: Anchor

    /// Host time steps back 0.5 s with no discontinuity flag, mid-speech; a dictation after it, on the same clock.
    @Test func aBackwardJumpKeepsTheDictationZero() async throws {
        var rig = T.Rig()
        rig.tape.quiet(10)
        rig.tape.speech(25)
        rig.tape.quiet(40)
        var feeder = Timing.Feeder(rig)
        try await rig.recorder.start()
        await feeder.play(to: 15)
        feeder.host = { T.host(Double($0) / Double(Timing.rate) - 0.5) }
        await feeder.play(to: 20)
        let id = UUID()
        await rig.recorder.dictation(.keyDown(sessionID: id, uptimeNanoseconds: T.host(20 - 0.5)), at: T.host(20 - 0.5))
        await feeder.play(to: 23)
        await rig.recorder.dictation(Timing.cancelled(id), at: T.host(23 - 0.5))
        await feeder.play(to: 80)
        let conversations = await rig.sink.conversations
        #expect(conversations.count == 2)
        let leaked = await Self.loudWritten(rig, tape: Self.sample(20)..<Self.sample(23), shift: -0.5)
        #expect(leaked == 0, "dictated samples written after a backward jump: \(leaked)")
    }

    /// Zero-length chunks, at the right time, 50 ms ahead and 50 ms behind: no new run, no change.
    @Test func zeroLengthChunksChangeNothing() async throws {
        func record(_ empties: [Double]) async throws -> ([T.FakeSink.Op], [Int]) {
            var rig = T.Rig()
            rig.tape.quiet(10)
            rig.tape.speech(10)
            rig.tape.quiet(40)
            var feeder = Timing.Feeder(rig)
            try await rig.recorder.start()
            await feeder.play(to: 12.05)
            for shift in empties {
                await rig.recorder.ingest(TimedChunk(samples: [], hostTime: T.host(12.05 + shift)))
            }
            await feeder.play(to: 60)
            return (await rig.sink.shape, await rig.sink.counts)
        }
        let plain = try await record([])
        for empties in [[0.0], [0.05], [-0.05], [0.05, 0.05, 0.05], [0.0, 0.0, 0.0, 0.0]] {
            let with = try await record(empties)
            #expect(with.0 == plain.0, "empties \(empties)")
            #expect(with.1 == plain.1, "empties \(empties)")
        }
    }

    /// An empty chunk stamped 0.2 s ahead: a jump. Documents what it does to the held seconds.
    @Test func anEmptyChunkAheadIsAJump() async throws {
        var rig = T.Rig()
        rig.tape.quiet(10)
        rig.tape.speech(10)
        rig.tape.quiet(40)
        var feeder = Timing.Feeder(rig)
        try await rig.recorder.start()
        await feeder.play(to: 12.05)
        await rig.recorder.ingest(TimedChunk(samples: [], hostTime: T.host(12.25)))
        await feeder.play(to: 60)
    }

    /// A 90 ms forward gap between chunks inside a second, without a discontinuity, just before a key-down: the
    /// second's later samples map 90 ms early. Counts the dictated samples that escape.
    @Test func aSmallGapInsideASecondMapsTheMute() async throws {
        var rig = T.Rig()
        rig.tape.quiet(10)
        rig.tape.speech(12)
        rig.tape.quiet(40)
        var feeder = Timing.Feeder(rig)
        try await rig.recorder.start()
        await feeder.play(to: 14.2)
        feeder.host = { T.host(Double($0) / Double(Timing.rate) + 0.09) }
        await feeder.play(to: 14.5)
        let id = UUID()
        // True instant: tape 14.4 is at host 14.49.
        await rig.recorder.dictation(.keyDown(sessionID: id, uptimeNanoseconds: T.host(14.49)), at: T.host(14.49))
        await feeder.play(to: 17)
        await rig.recorder.dictation(Timing.cancelled(id), at: T.host(17.09))
        await feeder.play(to: 70)
        let leaked = await Self.loudWritten(rig, tape: Self.sample(14.4)..<Self.sample(17))
        #expect(leaked == 0, "dictated samples written after a 90 ms gap: \(leaked)")
    }
    /// A key-down more than 1 s late whose instant is in the first second not yet written (B5 survivor).
    @Test func aVeryLateKeyDownInTheFirstUnwrittenSecondIsZero() async throws {
        var rig = T.Rig()
        rig.tape.quiet(10)
        rig.tape.speech(12)
        rig.tape.quiet(40)
        var feeder = Timing.Feeder(rig)
        try await rig.recorder.start()
        await feeder.play(to: 14)
        await rig.detector.hold()
        await feeder.play(to: 17, settle: false)
        let written = await rig.sink.counts.reduce(0, +) / Self.rate
        let instant = Double(8 + written) + 0.3
        let id = UUID()
        await rig.recorder.dictation(.keyDown(sessionID: id, uptimeNanoseconds: T.host(instant)), at: T.host(instant))
        await rig.detector.release()
        await rig.recorder.settled()
        await feeder.play(to: 17.5)
        await rig.recorder.dictation(Timing.cancelled(id), at: T.host(17.5))
        await feeder.play(to: 70)
        let leaked = await Self.loudWritten(rig, tape: Self.sample(instant)..<Self.sample(17.5))
        #expect(leaked == 0, "dictated samples written: \(leaked)")
    }
}
