import Foundation
import HaloCore
import Testing

@testable import HaloPlatform

/// Always-on's recorder against late signals and a drifting input clock (add-always-on D6): each second is anchored to
/// its chunk's host time and held back 1 s before the gate, the detector or the sink sees it.
@Suite struct AlwaysOnRecorderTimingTests {
    typealias T = AlwaysOnRecorderTests
    static let rate = 16_000

    /// Plays the rig's tape in chunks stamped with `host(sample)`, as the hub stamps them.
    struct Feeder {
        let rig: T.Rig
        var position = 0
        var chunk = 1_600
        var host: @Sendable (Int) -> UInt64 = { T.host(Double($0) / Double(AlwaysOnRecorderTimingTests.rate)) }

        init(_ rig: T.Rig) { self.rig = rig }

        /// Plays up to tape second `second`, settling at each whole second unless `settle` is off.
        mutating func play(to second: Double, settle: Bool = true) async {
            let end = Int((second * Double(AlwaysOnRecorderTimingTests.rate)).rounded())
            while position < end {
                let count = min(chunk, end - position)
                await rig.recorder.ingest(
                    TimedChunk(samples: rig.tape.samples(position..<(position + count)), hostTime: host(position)))
                position += count
                if settle, position % AlwaysOnRecorderTimingTests.rate == 0 { await rig.recorder.settled() }
            }
            if settle { await rig.recorder.settled() }
        }
    }

    static func cancelled(_ id: UUID) -> DictationSignal {
        .settled(sessionID: id, outcome: .cancelled, endToInsertMilliseconds: nil, engine: nil)
    }

    /// Each second maps at the input's real rate between its own anchor and the next second's, so drift leaves only
    /// rounding: one sample.
    static func tolerance(_: Double) -> Int { 1 }

    static func sample(_ second: Double) -> Int { Int((second * Double(rate)).rounded()) }

    /// Samples louder than the tape's room noise.
    static func loud(_ samples: some Collection<Float>) -> Int { samples.filter { abs($0) > 0.01 }.count }

    // MARK: Late key-down

    /// The key-down reaches the recorder 100 ms or 0.5 s after its instant, early or late in its second. Nothing
    /// dictated reaches the detector or the sink, and the span starts at the instant.
    @Test(arguments: [0.1, 0.5], [14.05, 14.95])
    func aLateKeyDownIsZeroEverywhere(late: Double, instant: Double) async throws {
        var rig = T.Rig()
        rig.tape.quiet(10)
        rig.tape.speech(10)
        rig.tape.quiet(40)
        var feeder = Feeder(rig)
        try await rig.recorder.start()
        await feeder.play(to: instant + late)
        let id = UUID()
        await rig.recorder.dictation(.keyDown(sessionID: id, uptimeNanoseconds: T.host(instant)))
        await feeder.play(to: 16.25)
        rig.clock.set(second: 16.25)
        await rig.recorder.dictation(Self.cancelled(id))
        await feeder.play(to: 60)
        let samples = await rig.sink.pieces.first?.samples ?? []
        let start = Self.sample(instant - 8)
        let end = Self.sample(16.25 - 8)
        #expect(samples.count > end)
        #expect(Self.loud(samples[start..<min(end, samples.count)]) == 0)
        #expect(
            Array(samples[(start - 1_600)..<start])
                == rig.tape.samples((start + 8 * Self.rate - 1_600)..<(start + 8 * Self.rate)))
        #expect(await rig.sink.shape.contains(.dictation(start, end)))
        let heard = await rig.detector.received.values.reduce(0) { $0 + Self.loud($1) }
        let outside =
            Self.loud(rig.tape.samples((10 * Self.rate)..<Self.sample(instant)))
            + Self.loud(rig.tape.samples(Self.sample(16.25)..<(20 * Self.rate)))
        #expect(heard <= outside, "dictated samples sent to the detector: \(heard - outside)")
    }

    /// The owner speaks at key-down in a quiet room and the signal is 300 ms late: no conversation.
    @Test func aLateKeyDownInAQuietRoomStoresNothing() async throws {
        var rig = T.Rig()
        rig.tape.quiet(14)
        rig.tape.burst(at: 11_200)
        rig.tape.speech(5)
        rig.tape.quiet(40)
        var feeder = Feeder(rig)
        try await rig.recorder.start()
        await feeder.play(to: 15)
        let id = UUID()
        await rig.recorder.dictation(.keyDown(sessionID: id, uptimeNanoseconds: T.host(14.7)))
        await feeder.play(to: 20)
        rig.clock.set(second: 20)
        await rig.recorder.dictation(Self.cancelled(id))
        await feeder.play(to: 60)
        #expect(await rig.sink.pieces.isEmpty)
    }

    /// A key-down later than the holdback: its seconds were sent, but those not written yet are zeroed before the
    /// sink gets them.
    @Test func aKeyDownLaterThanTheHoldbackStaysOutOfTheSink() async throws {
        var rig = T.Rig()
        rig.tape.quiet(10)
        rig.tape.speech(10)
        rig.tape.quiet(40)
        var feeder = Feeder(rig)
        try await rig.recorder.start()
        await feeder.play(to: 14)
        await rig.detector.hold()
        await feeder.play(to: 16, settle: false)
        let id = UUID()
        await rig.recorder.dictation(.keyDown(sessionID: id, uptimeNanoseconds: T.host(14.5)))
        await rig.detector.release()
        await rig.recorder.settled()
        await feeder.play(to: 17.5)
        rig.clock.set(second: 17.5)
        await rig.recorder.dictation(Self.cancelled(id))
        await feeder.play(to: 60)
        let samples = await rig.sink.pieces.first?.samples ?? []
        let start = Self.sample(14.5 - 8)
        let end = Self.sample(17.5 - 8)
        #expect(Self.loud(samples[start..<end]) == 0)
        #expect(await rig.sink.shape.contains(.dictation(start, end)))
    }

    /// A dictation that began before the recorder started (its key-down replayed by `signals(replayingUnsettled:)`)
    /// is zero from the first sample until it settles.
    @Test func aDictationInProgressAtStartIsZeroUntilItSettles() async throws {
        var rig = T.Rig()
        rig.tape.speech(20)
        rig.tape.quiet(40)
        var feeder = Feeder(rig)
        try await rig.recorder.start()
        let id = UUID()
        await rig.recorder.dictation(.keyDown(sessionID: id, uptimeNanoseconds: T.host(0) - 2_000_000_000))
        await feeder.play(to: 4)
        rig.clock.set(second: 4)
        await rig.recorder.dictation(Self.cancelled(id))
        await feeder.play(to: 60)
        let samples = await rig.sink.pieces.first?.samples ?? []
        let heard = await rig.detector.received.values.reduce(0) { $0 + Self.loud($1) }
        #expect(heard <= Self.loud(rig.tape.samples((4 * Self.rate)..<(20 * Self.rate))))
        #expect(await rig.sink.conversations.first.map { $0 >= T.host(2) } ?? false)
        #expect(!samples.isEmpty)
        #expect(await rig.sink.shape.contains { if case .dictation = $0 { true } else { false } })
    }

    // MARK: The gate around dictations and breaks

    /// Thirty seconds of dictation in a quiet room leave the gate's floor at the room, so the room's own noise does
    /// not open it afterwards and the detector is never asked.
    @Test func aLongDictationDoesNotOpenTheGateOnTheRoom() async throws {
        var rig = T.Rig()
        rig.tape.quiet(100)
        var feeder = Feeder(rig)
        try await rig.recorder.start()
        await feeder.play(to: 10)
        let id = UUID()
        await rig.recorder.dictation(.keyDown(sessionID: id, uptimeNanoseconds: T.host(10)))
        await feeder.play(to: 40)
        rig.clock.set(second: 40)
        await rig.recorder.dictation(Self.cancelled(id))
        await feeder.play(to: 100)
        #expect(await rig.detector.opened.isEmpty)
        #expect(await rig.sink.ops.isEmpty)
    }

    /// A break in the input in the middle of speech ends the conversation, and the new run, which starts in speech,
    /// opens the next one: the gate keeps its floor across the break.
    @Test func speechAfterABreakStartsTheNextConversation() async throws {
        var rig = T.Rig()
        rig.tape.quiet(10)
        rig.tape.speech(30)
        rig.tape.quiet(40)
        var feeder = Feeder(rig)
        try await rig.recorder.start()
        await feeder.play(to: 20)
        await rig.recorder.ingest(
            TimedChunk(
                samples: rig.tape.samples((20 * Self.rate)..<(20 * Self.rate + 1_600)), hostTime: T.host(21),
                discontinuity: true))
        feeder.position = 20 * Self.rate + 1_600
        feeder.host = { T.host(1 + Double($0) / Double(AlwaysOnRecorderTimingTests.rate)) }
        await feeder.play(to: 80)
        #expect(await rig.sink.conversations == [T.host(8), T.host(21)])
    }

    // MARK: Late Off

    /// Off reaches the recorder 0.5 s after the click, in the middle of speech: nothing heard after the click was
    /// sent to the detector or written.
    @Test func aLateOffSendsAndWritesNothingAfterTheClick() async throws {
        var rig = T.Rig()
        rig.tape.quiet(10)
        rig.tape.speech(30)
        var feeder = Feeder(rig)
        try await rig.recorder.start()
        await feeder.play(to: 16.75)
        await rig.recorder.stop(at: T.host(16.25))
        // Seconds 8 to 14 were released; 15 and 16 were still held back.
        #expect(await rig.detector.sentSamples <= 7 * Self.rate)
        let samples = await rig.sink.pieces.first?.samples ?? []
        let cut = Self.sample(16.25 - 8)
        #expect(samples.count > cut && samples.count <= (16 - 8 + 1) * Self.rate)
        #expect(samples[cut...].allSatisfy { $0 == 0 })
        #expect(Array(samples[..<cut]) == rig.expected(seconds: 8...16).prefix(cut).map { $0 })
        #expect(await rig.sink.shape.last == .endConversation)
    }

    /// Off during a dictation whose seconds are still held: zeros only, and nothing past the click.
    @Test func stopDuringADictationWritesZerosOnly() async throws {
        var rig = T.Rig()
        rig.tape.quiet(10)
        rig.tape.speech(10)
        var feeder = Feeder(rig)
        try await rig.recorder.start()
        await feeder.play(to: 14)
        let id = UUID()
        await rig.recorder.dictation(.keyDown(sessionID: id, uptimeNanoseconds: T.host(14.5)))
        await feeder.play(to: 16.5)
        await rig.recorder.stop(at: T.host(16.25))
        let samples = await rig.sink.pieces.first?.samples ?? []
        #expect(Self.loud(samples[min(Self.sample(6.5), samples.count)...]) == 0)
        #expect(samples.count <= (16 - 8 + 1) * Self.rate)
    }

    /// Off while the detector is slow writes the speech and its 2 s tail, never the silence after it.
    @Test func stopWithASlowDetectorWritesNoSilenceBeyondTheTail() async throws {
        var rig = T.Rig()
        rig.tape.quiet(10)
        rig.tape.speech()
        rig.tape.quiet(40)
        var feeder = Feeder(rig)
        try await rig.recorder.start()
        await feeder.play(to: 13)
        await rig.detector.hold()
        await feeder.play(to: 35, settle: false)
        await rig.recorder.stop(at: T.host(35))
        await rig.detector.release()
        #expect(await rig.sink.counts.reduce(0, +) == (12 - 8 + 1) * Self.rate)
    }

    // MARK: Drift

    /// The input's clock runs off host time; each chunk carries its true host time. A dictation in the middle of
    /// speech is zero where it was spoken, to within a sample.
    @Test(arguments: [(50.0, 7_200), (1_000.0, 100), (-1_000.0, 100)])
    func aDictationAfterDriftIsZeroWhereItWasSpoken(ppm: Double, quietSeconds: Int) async throws {
        var rig = T.Rig()
        rig.tape.quiet(quietSeconds)
        rig.tape.speech(20)
        rig.tape.quiet(40)
        let scale = 1 + ppm / 1_000_000
        func host(_ sample: Int) -> UInt64 { T.host(Double(sample) / Double(Self.rate) * scale) }
        var feeder = Feeder(rig)
        feeder.host = { T.host(Double($0) / Double(AlwaysOnRecorderTimingTests.rate) * scale) }
        feeder.chunk = Self.rate
        try await rig.recorder.start()
        let start = quietSeconds * Self.rate
        await feeder.play(to: Double(quietSeconds - 5))
        feeder.chunk = 1_600
        await feeder.play(to: Double(quietSeconds + 5))
        let id = UUID()
        await rig.recorder.dictation(.keyDown(sessionID: id, uptimeNanoseconds: host(start + 5 * Self.rate)))
        await feeder.play(to: Double(quietSeconds + 8))
        rig.clock.value.withLock { $0 = host(start + 8 * Self.rate) }
        await rig.recorder.dictation(Self.cancelled(id))
        await feeder.play(to: Double(quietSeconds + 60))
        let piece = try #require(await rig.sink.pieces.first)
        // The conversation starts with the 2 s lead before the speech.
        let shape = await rig.sink.shape
        let span = shape.compactMap { op -> (Int, Int)? in
            if case .dictation(let lower, let upper) = op { (lower, upper) } else { nil }
        }
        let tolerance = Self.tolerance(ppm)
        #expect(span.count == 1)
        if let (lower, upper) = span.first {
            #expect(abs(lower - 7 * Self.rate) <= tolerance && abs(upper - 10 * Self.rate) <= tolerance)
        }
        #expect(Self.loud(piece.samples[(7 * Self.rate + tolerance)..<(10 * Self.rate - tolerance)]) == 0)
        #expect(Self.loud(piece.samples[(10 * Self.rate + 1)..<(11 * Self.rate)]) > 0)
    }

    /// Off after drift lands where the click was, to within a sample.
    @Test(arguments: [(50.0, 7_200), (1_000.0, 100), (-1_000.0, 100)])
    func offAfterDriftCutsAtTheClick(ppm: Double, quietSeconds: Int) async throws {
        var rig = T.Rig()
        rig.tape.quiet(quietSeconds)
        rig.tape.speech(2)
        rig.tape.quiet(40)
        let scale = 1 + ppm / 1_000_000
        func host(_ sample: Int) -> UInt64 { T.host(Double(sample) / Double(Self.rate) * scale) }
        var feeder = Feeder(rig)
        feeder.host = { T.host(Double($0) / Double(AlwaysOnRecorderTimingTests.rate) * scale) }
        feeder.chunk = Self.rate
        try await rig.recorder.start()
        let start = quietSeconds * Self.rate
        await feeder.play(to: Double(quietSeconds - 5))
        feeder.chunk = 1_600
        await feeder.play(to: Double(quietSeconds) + 4.5)
        // The click at tape second start + 3.25; second start + 3 is still held back.
        await rig.recorder.stop(at: host(start + 3 * Self.rate + 4_000))
        let piece = try #require(await rig.sink.pieces.first)
        #expect(piece.samples.count == 6 * Self.rate)
        let cut = 5 * Self.rate + 4_000
        let first = start - 2 * Self.rate
        let tolerance = Self.tolerance(ppm)
        #expect(Array(piece.samples[..<(cut - tolerance)]) == rig.tape.samples(first..<(first + cut - tolerance)))
        #expect(piece.samples[(cut + tolerance)...].allSatisfy { $0 == 0 })
    }

    // MARK: Jumps

    /// A chunk that starts 0.5 s after the last one ended, with no discontinuity flag, is a new run: the conversation
    /// ends there, and the speech that goes on after it starts another at the jump, placed by the new host times.
    @Test func aJumpInHostTimeEndsTheConversation() async throws {
        var rig = T.Rig()
        rig.tape.quiet(10)
        rig.tape.speech(10)
        rig.tape.quiet(15)
        rig.tape.speech(5)
        rig.tape.quiet(40)
        var feeder = Feeder(rig)
        try await rig.recorder.start()
        await feeder.play(to: 15)
        feeder.host = { T.host(Double($0) / Double(AlwaysOnRecorderTimingTests.rate) + 0.5) }
        await feeder.play(to: 80)
        #expect(await rig.sink.conversations == [T.host(8), T.host(15.5)])
        // The first ends at the jump: 8 to 13 were released before it, 14 was not.
        #expect(await rig.sink.counts.first == (13 - 8 + 1) * Self.rate)
    }

    /// Jitter of a few milliseconds per chunk is not a jump: the same conversation as without it.
    @Test func jitterIsNotAJump() async throws {
        func record(jitter: Double) async throws -> ([UInt64], [Int]) {
            var rig = T.Rig()
            rig.tape.quiet(10)
            rig.tape.speech(30)
            rig.tape.quiet(40)
            var feeder = Feeder(rig)
            feeder.host = { sample in
                let offset = Double((sample / 1_600) % 5 - 2) * jitter
                return T.host(1 + Double(sample) / Double(AlwaysOnRecorderTimingTests.rate) + offset)
            }
            try await rig.recorder.start()
            await feeder.play(to: 80)
            return (await rig.sink.conversations, await rig.sink.counts)
        }
        let steady = try await record(jitter: 0)
        let jittered = try await record(jitter: 0.002)
        #expect(steady.0.count == 1)
        #expect(jittered.0.count == 1)
        if let a = steady.0.first, let b = jittered.0.first { #expect(max(a, b) - min(a, b) <= 4_000_000) }
        #expect(jittered.1 == steady.1)
    }

    // MARK: Flag mapping

    /// A flag belongs to the second holding its middle sample, and a second is decided once the next flag's middle
    /// is past its end.
    @Test func flagsMapByTheirMiddleSample() {
        // Flag 23 starts in second 5 (94,208) and has its middle in second 6 (96,256).
        #expect(AlwaysOnRecorder.second(ofFlag: 23) == 6)
        #expect(AlwaysOnRecorder.second(ofFlag: 3) == 0)
        #expect(AlwaysOnRecorder.second(ofFlag: 4) == 1)
        // After 3 flags the next middle is 14,336: nothing decided. After 4 it is 18,432: second 0 is.
        #expect(AlwaysOnRecorder.decidedSeconds(afterFlags: 3) == 0)
        #expect(AlwaysOnRecorder.decidedSeconds(afterFlags: 4) == 1)
        // After 23 flags the next middle (flag 23) is in second 6: seconds 0 to 5 are decided, 6 is not.
        #expect(AlwaysOnRecorder.decidedSeconds(afterFlags: 23) == 6)
    }
}
