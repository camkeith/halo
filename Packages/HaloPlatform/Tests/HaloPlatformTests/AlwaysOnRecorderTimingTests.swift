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
                // Settles after each chunk that completes a second, whatever the chunk size, so replies never race.
                let rate = AlwaysOnRecorderTimingTests.rate
                if settle, position / rate != (position - count) / rate { await rig.recorder.settled() }
            }
            if settle { await rig.recorder.settled() }
        }
    }

    static func cancelled(_ id: UUID) -> DictationSignal {
        .settled(sessionID: id, outcome: .cancelled, endToInsertMilliseconds: nil, engine: nil)
    }

    /// A host time maps through the anchor of the chunk that holds it at the nominal rate, so drift moves it by at
    /// most one chunk's drift (under 2 samples at 1,000 ppm with 1,600-sample chunks), plus one for rounding.
    static func tolerance(_ ppm: Double, chunk: Int = 1_600) -> Int {
        Int((abs(ppm) / 1_000_000 * Double(chunk)).rounded(.up)) + 1
    }

    static func sample(_ second: Double) -> Int { Int((second * Double(rate)).rounded()) }

    /// Samples louder than the tape's room noise.
    static func loud(_ samples: some Collection<Float>) -> Int { samples.filter { abs($0) > 0.01 }.count }

    /// Loud samples in the sink whose tape position is in `range`, placing each piece by its conversation's host
    /// time (chunks stamped at tape time plus `shift`).
    static func loudWritten(_ rig: T.Rig, tape range: Range<Int>, shift: Double = 0) async -> Int {
        let pieces = await rig.sink.pieces
        let conversations = await rig.sink.conversations
        var total = 0
        for piece in pieces {
            let seconds = (Double(conversations[piece.conversation]) - Double(T.base)) / 1e9 - shift
            let first = Int((seconds * Double(rate)).rounded()) + piece.offset
            for (index, value) in piece.samples.enumerated() where abs(value) > 0.01 && range.contains(first + index) {
                total += 1
            }
        }
        return total
    }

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
        await rig.recorder.dictation(.keyDown(sessionID: id, uptimeNanoseconds: T.host(instant)), at: T.host(instant))
        await feeder.play(to: 16.25)
        await rig.recorder.dictation(Self.cancelled(id), at: T.host(16.25))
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
        await rig.recorder.dictation(.keyDown(sessionID: id, uptimeNanoseconds: T.host(14.7)), at: T.host(14.7))
        await feeder.play(to: 20)
        await rig.recorder.dictation(Self.cancelled(id), at: T.host(20))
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
        await rig.recorder.dictation(.keyDown(sessionID: id, uptimeNanoseconds: T.host(14.5)), at: T.host(14.5))
        await rig.detector.release()
        await rig.recorder.settled()
        await feeder.play(to: 17.5)
        await rig.recorder.dictation(Self.cancelled(id), at: T.host(17.5))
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
        await rig.recorder.dictation(
            .keyDown(sessionID: id, uptimeNanoseconds: T.host(0) - 2_000_000_000), at: T.host(0) - 2_000_000_000)
        await feeder.play(to: 4)
        await rig.recorder.dictation(Self.cancelled(id), at: T.host(4))
        await feeder.play(to: 60)
        let samples = await rig.sink.pieces.first?.samples ?? []
        let heard = await rig.detector.received.values.reduce(0) { $0 + Self.loud($1) }
        #expect(heard <= Self.loud(rig.tape.samples((4 * Self.rate)..<(20 * Self.rate))))
        #expect(await rig.sink.conversations.first.map { $0 >= T.host(2) } ?? false)
        #expect(!samples.isEmpty)
        #expect(await rig.sink.shape.contains { if case .dictation = $0 { true } else { false } })
    }

    // MARK: Signals later than the holdback

    /// A key-down 3 s late, with a prompt detector: the seconds already written are zeroed through the sink, the rest
    /// never reach it, so nothing dictated is kept, and the zeroed range becomes a span once the dictation settles.
    @Test func aKeyDownThreeSecondsLateZeroesWhatWasWritten() async throws {
        var rig = T.Rig()
        rig.tape.quiet(10)
        rig.tape.speech(10)
        rig.tape.quiet(40)
        var feeder = Feeder(rig)
        try await rig.recorder.start()
        await feeder.play(to: 17)
        let id = UUID()
        await rig.recorder.dictation(.keyDown(sessionID: id, uptimeNanoseconds: T.host(14)), at: T.host(17))
        await feeder.play(to: 18.5)
        await rig.recorder.dictation(Self.cancelled(id), at: T.host(18))
        await feeder.play(to: 60)
        #expect(await Self.loudWritten(rig, tape: Self.sample(14)..<Self.sample(18)) == 0)
        #expect(await Self.loudWritten(rig, tape: Self.sample(18)..<Self.sample(20)) > 0)
        let ops = await rig.sink.ops
        let zeroed = ops.compactMap { op -> T.FakeSink.Op? in if case .zeroed = op { op } else { nil } }
        #expect(zeroed == [.zeroed(conversation: 0, Self.sample(14 - 8), Self.sample(16 - 8))])
        // The late part's span comes at the settle, after the key-down's zero; the rest is an ordinary span.
        let late = try #require(ops.firstIndex(of: .lateDictation(conversation: 0, Self.sample(6), Self.sample(8))))
        #expect(late > (ops.firstIndex(of: zeroed[0]) ?? Int.max))
        #expect(ops.contains(.dictation(Self.sample(8), Self.sample(10))))
    }

    /// A key-down whose instant is inside a written second (mutant Z5): the zero starts at the instant, and the
    /// part of that second before it stays written.
    @Test func aLateZeroStartsAtTheInstantInsideASecond() async throws {
        var rig = T.Rig()
        rig.tape.quiet(10)
        rig.tape.speech(10)
        rig.tape.quiet(40)
        var feeder = Feeder(rig)
        try await rig.recorder.start()
        await feeder.play(to: 17)
        let id = UUID()
        await rig.recorder.dictation(.keyDown(sessionID: id, uptimeNanoseconds: T.host(14.4)), at: T.host(17))
        await rig.recorder.dictation(Self.cancelled(id), at: T.host(17))
        await feeder.play(to: 60)
        #expect(await Self.loudWritten(rig, tape: Self.sample(14.4)..<Self.sample(17)) == 0)
        let before = await Self.loudWritten(rig, tape: Self.sample(14)..<Self.sample(14.4))
        #expect(before >= Self.loud(rig.tape.samples(Self.sample(14)..<Self.sample(14.4))) - 1)
        #expect(await rig.sink.ops.contains(.zeroed(conversation: 0, Self.sample(6.4), Self.sample(8))))
    }

    /// A late key-down and its settle 0.5 s later (code audit N4): written audio from the key-down is zeroed to the
    /// written end, as the settle is not known yet, but the span ends at the settle, and seconds written after the
    /// settle arrived keep what follows it.
    @Test func aLateKeyDownSpanEndsAtItsSettle() async throws {
        var rig = T.Rig()
        rig.tape.quiet(10)
        rig.tape.speech(12)
        rig.tape.quiet(40)
        var feeder = Feeder(rig)
        try await rig.recorder.start()
        await feeder.play(to: 17.5)
        let id = UUID()
        await rig.recorder.dictation(.keyDown(sessionID: id, uptimeNanoseconds: T.host(14.0)), at: T.host(14.0))
        await rig.recorder.dictation(Self.cancelled(id), at: T.host(14.5))
        await feeder.play(to: 70)
        let shape = await rig.sink.shape
        #expect(shape.contains(.zeroed(conversation: 0, Self.sample(6), Self.sample(8))), "\(shape)")
        #expect(shape.contains(.lateDictation(conversation: 0, Self.sample(6), Self.sample(6.5))), "\(shape)")
        #expect(!shape.contains { if case .dictation = $0 { true } else { false } }, "\(shape)")
        // Tape 16 on was not written when the signals came: it is kept.
        let kept = await Self.loudWritten(rig, tape: Self.sample(16)..<Self.sample(17.5))
        #expect(kept == Self.loud(rig.tape.samples(Self.sample(16)..<Self.sample(17.5))))
    }

    /// A key-down whose signal comes after its conversation ended at a break and the next one began: both are
    /// zeroed from the key-down on, each by its own number.
    @Test func aLateKeyDownZeroesAnEndedConversationToo() async throws {
        var rig = T.Rig()
        rig.tape.quiet(10)
        rig.tape.speech(14)
        rig.tape.quiet(40)
        var feeder = Feeder(rig)
        try await rig.recorder.start()
        await feeder.play(to: 16)
        // A break at tape 16: the hub restarted, and the next chunk is stamped 0.5 s later.
        feeder.host = { T.host(Double($0) / Double(AlwaysOnRecorderTimingTests.rate) + 0.5) }
        await feeder.play(to: 22)
        let id = UUID()
        await rig.recorder.dictation(.keyDown(sessionID: id, uptimeNanoseconds: T.host(13)), at: T.host(22.5))
        await rig.recorder.dictation(Self.cancelled(id), at: T.host(22.5))
        await feeder.play(to: 80)
        #expect(await rig.sink.conversations.count == 2)
        #expect(await Self.loudWritten(rig, tape: Self.sample(13)..<Self.sample(16)) == 0)
        #expect(await Self.loudWritten(rig, tape: Self.sample(16)..<Self.sample(22), shift: 0.5) == 0)
        let numbers = await rig.sink.ops.compactMap { op -> Int? in
            if case .zeroed(let number, _, _) = op { number } else { nil }
        }
        #expect(numbers == [0, 1])
    }

    /// Halo's own sound whose start signal comes 3 s late is zeroed in what was written too, without a span.
    @Test func ownSoundThreeSecondsLateZeroesWhatWasWritten() async throws {
        var rig = T.Rig()
        rig.tape.quiet(10)
        rig.tape.speech(10)
        rig.tape.quiet(40)
        var feeder = Feeder(rig)
        try await rig.recorder.start()
        await feeder.play(to: 17)
        await rig.recorder.ownSound(playing: true, at: T.host(14))
        await rig.recorder.ownSound(playing: false, at: T.host(15))
        await feeder.play(to: 60)
        // When the late start arrived the end was not known, so what was written by then is zero to its end; the
        // seconds written after the end are kept.
        #expect(await Self.loudWritten(rig, tape: Self.sample(14)..<Self.sample(15)) == 0)
        #expect(await Self.loudWritten(rig, tape: Self.sample(17)..<Self.sample(18)) > 0)
        let ops = await rig.sink.ops
        let zeroed = ops.compactMap { op -> Int? in if case .zeroed(_, let lower, _) = op { lower } else { nil } }
        #expect(zeroed == [Self.sample(14 - 8)])
        #expect(!ops.contains { if case .dictation = $0 { true } else { false } })
        #expect(!ops.contains { if case .lateDictation = $0 { true } else { false } })
    }

    /// Halo's own sound whose start comes late while released seconds wait for flags (mutant Z11): those seconds are
    /// zeroed from the start to the padded stop when they are written, with no span, and what follows is kept.
    @Test func aLateOwnSoundOnUnwrittenSecondsMakesNoSpan() async throws {
        var rig = T.Rig()
        rig.tape.quiet(10)
        rig.tape.speech(12)
        rig.tape.quiet(40)
        var feeder = Feeder(rig)
        try await rig.recorder.start()
        await feeder.play(to: 13)
        await rig.detector.hold()
        await feeder.play(to: 17, settle: false)
        await rig.recorder.ownSound(playing: true, at: T.host(14.25))
        await rig.recorder.ownSound(playing: false, at: T.host(14.5))
        await rig.detector.release()
        await rig.recorder.settled()
        await feeder.play(to: 70)
        #expect(await Self.loudWritten(rig, tape: Self.sample(14.25)..<Self.sample(14.6)) == 0)
        let kept = await Self.loudWritten(rig, tape: Self.sample(14.6)..<Self.sample(16))
        #expect(kept == Self.loud(rig.tape.samples(Self.sample(14.6)..<Self.sample(16))))
        let shape = await rig.sink.shape
        #expect(!shape.contains { if case .dictation = $0 { true } else { false } }, "\(shape)")
        #expect(!shape.contains { if case .lateDictation = $0 { true } else { false } }, "\(shape)")
    }

    /// A stale stop of an earlier sound, landing after the next sound's start, ends the earlier sound at its instant
    /// (D6.10): both sounds stay muted, and the gap between them that was still held back is kept, since no own
    /// sound played then.
    @Test func aStaleOwnSoundStopAfterTheNextStartEndsTheEarlierSound() async throws {
        var rig = T.Rig()
        rig.tape.quiet(10)
        rig.tape.speech(20)
        rig.tape.quiet(40)
        var feeder = Feeder(rig)
        try await rig.recorder.start()
        await feeder.play(to: 12)
        await rig.recorder.ownSound(playing: true, at: T.host(12))
        await feeder.play(to: 15)
        await rig.recorder.ownSound(playing: true, at: T.host(15))
        await rig.recorder.ownSound(playing: false, at: T.host(12.5))
        await feeder.play(to: 16)
        await rig.recorder.ownSound(playing: false, at: T.host(16))
        await feeder.play(to: 70)
        #expect(await Self.loudWritten(rig, tape: Self.sample(12)..<Self.sample(12.6)) == 0)
        #expect(await Self.loudWritten(rig, tape: Self.sample(15)..<Self.sample(16.1)) == 0)
        let gap = await Self.loudWritten(rig, tape: Self.sample(14)..<Self.sample(15))
        #expect(gap == Self.loud(rig.tape.samples(Self.sample(14)..<Self.sample(15))), "gap kept \(gap)")
        let kept = await Self.loudWritten(rig, tape: Self.sample(16.2)..<Self.sample(18))
        #expect(kept == Self.loud(rig.tape.samples(Self.sample(16.2)..<Self.sample(18))), "kept \(kept)")
    }

    /// A stray stop from just before the next start, padded past it, ends nothing, since no own sound played at its
    /// instant (D6.10): the sound is muted until its own stop.
    @Test func aStrayOwnSoundStopPaddedPastTheNextStartDoesNotEndIt() async throws {
        var rig = T.Rig()
        rig.tape.quiet(10)
        rig.tape.speech(20)
        rig.tape.quiet(40)
        var feeder = Feeder(rig)
        try await rig.recorder.start()
        await feeder.play(to: 15)
        await rig.recorder.ownSound(playing: false, at: T.host(14.95))
        await rig.recorder.ownSound(playing: true, at: T.host(15))
        await feeder.play(to: 16)
        await rig.recorder.ownSound(playing: false, at: T.host(16))
        await feeder.play(to: 70)
        let leaked = await Self.loudWritten(rig, tape: Self.sample(15)..<Self.sample(16.1))
        #expect(leaked == 0, "\(leaked) samples of Halo's own sound written")
    }

    /// A sound whose stop has its start's instant, and arrives first, still ends: at one instant a start sorts before
    /// a stop (D6.10), so the mute ends at the padded stop and later speech is kept.
    @Test func anOwnSoundStopAtItsStartsInstantArrivingFirstEndsTheMute() async throws {
        var rig = T.Rig()
        rig.tape.quiet(10)
        rig.tape.speech(20)
        rig.tape.quiet(40)
        var feeder = Feeder(rig)
        try await rig.recorder.start()
        await feeder.play(to: 15)
        await rig.recorder.ownSound(playing: false, at: T.host(15))
        await rig.recorder.ownSound(playing: true, at: T.host(15))
        await feeder.play(to: 70)
        #expect(await Self.loudWritten(rig, tape: Self.sample(15)..<Self.sample(15.1)) == 0)
        let kept = await Self.loudWritten(rig, tape: Self.sample(15.2)..<Self.sample(29))
        #expect(kept == Self.loud(rig.tape.samples(Self.sample(15.2)..<Self.sample(29))), "kept \(kept)")
    }

    /// The written seconds kept for late signals stay within the five-minute window during a long talk.
    @Test func writtenSecondsAreKeptForFiveMinutesOnly() async throws {
        var rig = T.Rig()
        rig.tape.quiet(10)
        rig.tape.speech(420)
        var feeder = Feeder(rig)
        feeder.chunk = Self.rate
        try await rig.recorder.start()
        await feeder.play(to: 430)
        let kept = await rig.recorder.rememberedSeconds
        #expect(kept >= 300 && kept <= 302)
    }

    /// A settled signal that reaches the recorder late ends the mute at its own instant, not at its arrival.
    @Test func aSettledInstantEndsTheMuteThere() async throws {
        var rig = T.Rig()
        rig.tape.quiet(10)
        rig.tape.speech(10)
        rig.tape.quiet(40)
        var feeder = Feeder(rig)
        try await rig.recorder.start()
        await feeder.play(to: 14)
        let id = UUID()
        await rig.recorder.dictation(.keyDown(sessionID: id, uptimeNanoseconds: T.host(14.5)), at: T.host(14.5))
        await feeder.play(to: 16.75)
        await rig.recorder.dictation(Self.cancelled(id), at: T.host(16.25))
        await rig.recorder.ownSound(playing: true, at: T.host(17))
        await feeder.play(to: 17.75)
        await rig.recorder.ownSound(playing: false, at: T.host(17.25))
        await feeder.play(to: 60)
        let samples = await rig.sink.pieces.first?.samples ?? []
        #expect(Self.loud(samples[Self.sample(6.5)..<Self.sample(8.25)]) == 0)
        #expect(
            Array(samples[Self.sample(8.25)..<Self.sample(9)]) == rig.tape.samples(Self.sample(16.25)..<Self.sample(17))
        )
        // The own sound's mute ends 100 ms after its stop (no output latency in the rig).
        #expect(Self.loud(samples[Self.sample(9)..<Self.sample(9.35)]) == 0)
        #expect(
            Array(samples[Self.sample(9.35)..<Self.sample(10)])
                == rig.tape.samples(Self.sample(17.35)..<Self.sample(18)))
        #expect(await rig.sink.shape.contains(.dictation(Self.sample(6.5), Self.sample(8.25))))
    }

    /// A key-down more than the holdback late whose instant is in the first second not yet written (an auditor's
    /// test, mutant B5): nothing from it on is written.
    @Test func aVeryLateKeyDownInTheFirstUnwrittenSecondIsZero() async throws {
        var rig = T.Rig()
        rig.tape.quiet(10)
        rig.tape.speech(12)
        rig.tape.quiet(40)
        var feeder = Feeder(rig)
        try await rig.recorder.start()
        await feeder.play(to: 14)
        await rig.detector.hold()
        await feeder.play(to: 17, settle: false)
        let written = await rig.sink.counts.reduce(0, +) / Self.rate
        let instant = Double(8 + written) + 0.3
        let id = UUID()
        await rig.recorder.dictation(.keyDown(sessionID: id, uptimeNanoseconds: T.host(instant)), at: T.host(17))
        await rig.detector.release()
        await rig.recorder.settled()
        await feeder.play(to: 17.5)
        await rig.recorder.dictation(Self.cancelled(id), at: T.host(17.5))
        await feeder.play(to: 70)
        #expect(await Self.loudWritten(rig, tape: Self.sample(instant)..<Self.sample(17.5)) == 0)
    }

    /// A piece written through some second, then a stalled detector and a key-down more than the holdback late in
    /// the first unwritten second (an auditor's test, mutant R9): nothing from the key-down on is written.
    @Test func aVeryLateKeyDownInAnOpenPieceZeroesEveryUnwrittenSecond() async throws {
        var rig = T.Rig()
        rig.tape.quiet(10)
        rig.tape.speech(10)
        rig.tape.quiet(40)
        try await rig.recorder.start()
        await rig.play(0..<15)
        let written = await rig.sink.counts.reduce(0, +) / Self.rate
        await rig.detector.hold()
        await rig.play(15..<18, settle: false)
        let instant = 8.0 + Double(written) + 0.2
        let id = UUID()
        await rig.recorder.dictation(.keyDown(sessionID: id, uptimeNanoseconds: T.host(instant)), at: T.host(18))
        await rig.detector.release()
        await rig.recorder.settled()
        await rig.recorder.dictation(Self.cancelled(id), at: T.host(18.5))
        await rig.play(18..<60)
        #expect(await Self.loudWritten(rig, tape: Self.sample(instant)..<Self.sample(18.5)) == 0)
    }

    /// A 90 ms forward gap between chunks inside a second, with no discontinuity, just before a key-down (an
    /// auditor's test): the mute maps through the chunk after the gap, so nothing dictated escapes.
    @Test func aSmallGapInsideASecondMapsTheMute() async throws {
        var rig = T.Rig()
        rig.tape.quiet(10)
        rig.tape.speech(12)
        rig.tape.quiet(40)
        var feeder = Feeder(rig)
        try await rig.recorder.start()
        await feeder.play(to: 14.2)
        feeder.host = { T.host(Double($0) / Double(AlwaysOnRecorderTimingTests.rate) + 0.09) }
        await feeder.play(to: 14.5)
        let id = UUID()
        // Tape 14.4 is at host 14.49.
        await rig.recorder.dictation(.keyDown(sessionID: id, uptimeNanoseconds: T.host(14.49)), at: T.host(14.59))
        await feeder.play(to: 17)
        await rig.recorder.dictation(Self.cancelled(id), at: T.host(17.09))
        await feeder.play(to: 70)
        #expect(await Self.loudWritten(rig, tape: Self.sample(14.4)..<Self.sample(17)) == 0)
        #expect(await Self.loudWritten(rig, tape: Self.sample(14.2)..<Self.sample(14.4)) > 0)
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
        await rig.recorder.dictation(.keyDown(sessionID: id, uptimeNanoseconds: T.host(10)), at: T.host(10))
        await feeder.play(to: 40)
        await rig.recorder.dictation(Self.cancelled(id), at: T.host(40))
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

    // MARK: After the recorder ends

    /// Pause, then Resume with a new recorder and a new sink sharing the owner's rewrites: a key-down from before the
    /// Pause that reaches the new recorder zeroes what the first one wrote, in the first one's sink, and its settle
    /// makes that a span there. The new recorder's sink gets nothing for it.
    @Test func aLateKeyDownAfterResumeZeroesWhatTheLastRecorderWrote() async throws {
        let rewrites = AlwaysOnRewrites(timebase: MachTimebase(numer: 1, denom: 1))
        var first = T.Rig(rewrites: rewrites)
        first.tape.quiet(10)
        first.tape.speech(12)
        first.tape.quiet(40)
        var feeder = Feeder(first)
        try await first.recorder.start()
        await feeder.play(to: 20)
        await first.recorder.stop(at: T.host(20))
        var second = T.Rig(rewrites: rewrites)
        second.tape.quiet(60)
        try await second.recorder.start()
        let id = UUID()
        await second.recorder.dictation(.keyDown(sessionID: id, uptimeNanoseconds: T.host(15.5)), at: T.host(21))
        await second.recorder.dictation(Self.cancelled(id), at: T.host(21))
        await second.recorder.settled()
        #expect(await Self.loudWritten(first, tape: Self.sample(15.5)..<Self.sample(20)) == 0)
        #expect(await Self.loudWritten(first, tape: Self.sample(14)..<Self.sample(15.5)) > Self.sample(1.4))
        let shape = await first.sink.shape
        #expect(shape.contains { if case .zeroed(0, Self.sample(7.5), _) = $0 { true } else { false } }, "\(shape)")
        #expect(shape.contains { if case .lateDictation(0, Self.sample(7.5), _) = $0 { true } else { false } })
        #expect(await second.sink.ops.isEmpty)
    }

    /// With no recorder running, the owner gives the signals to its rewrites itself: they zero what the last
    /// recorder wrote, and a key-down from before anything was written zeroes nothing.
    @Test func theOwnerZeroesWithNoRecorderRunning() async throws {
        let rewrites = AlwaysOnRewrites(timebase: MachTimebase(numer: 1, denom: 1))
        var rig = T.Rig(rewrites: rewrites)
        rig.tape.quiet(10)
        rig.tape.speech(12)
        rig.tape.quiet(40)
        var feeder = Feeder(rig)
        try await rig.recorder.start()
        await feeder.play(to: 20)
        await rig.recorder.stop(at: T.host(20))
        let ops = await rig.sink.ops
        rewrites.dictation(.keyDown(sessionID: UUID(), uptimeNanoseconds: T.host(60)), at: T.host(60))
        await rewrites.idle()
        #expect(await rig.sink.ops == ops)
        rewrites.ownSound(playing: true, at: T.host(16))
        await rewrites.idle()
        #expect(await Self.loudWritten(rig, tape: Self.sample(16)..<Self.sample(20)) == 0)
        #expect(await Self.loudWritten(rig, tape: Self.sample(14)..<Self.sample(16)) > Self.sample(1.9))
        #expect(!(await rig.sink.ops.contains { if case .lateDictation = $0 { true } else { false } }))
    }

    /// The written seconds stay zeroable after a stop for as long as nothing newer is written: 5 minutes of quiet
    /// later the owner still zeroes them.
    @Test func zeroingStaysPossibleFiveMinutesAfterAStop() async throws {
        let rewrites = AlwaysOnRewrites(timebase: MachTimebase(numer: 1, denom: 1))
        var rig = T.Rig(rewrites: rewrites)
        rig.tape.quiet(10)
        rig.tape.speech(12)
        rig.tape.quiet(40)
        var feeder = Feeder(rig)
        try await rig.recorder.start()
        await feeder.play(to: 20)
        await rig.recorder.stop(at: T.host(20))
        let id = UUID()
        rewrites.dictation(.keyDown(sessionID: id, uptimeNanoseconds: T.host(15)), at: T.host(320))
        rewrites.dictation(Self.cancelled(id), at: T.host(320))
        await rewrites.idle()
        #expect(await Self.loudWritten(rig, tape: Self.sample(15)..<Self.sample(20)) == 0)
        let shape = await rig.sink.shape
        #expect(
            shape.contains { if case .lateDictation(0, Self.sample(7), _) = $0 { true } else { false } }, "\(shape)")
    }

    /// A second whose last chunk steps 50 ms back: its end is the end of the chunk before (mutant C3), so a late
    /// key-down between the two ends still zeroes that chunk's tail. The zero runs on to the second's end, over the
    /// stepped chunk too, toward silence.
    @Test func aLateKeyDownBeforeTheEndOfASecondWhoseLastChunkSteppedBack() async throws {
        var rig = T.Rig()
        rig.tape.quiet(10)
        rig.tape.speech(12)
        rig.tape.quiet(40)
        var feeder = Feeder(rig)
        feeder.chunk = 320
        try await rig.recorder.start()
        await feeder.play(to: 13.98)
        feeder.host = { T.host(Double($0) / Double(AlwaysOnRecorderTimingTests.rate) - 0.05) }
        await feeder.play(to: 17)
        let id = UUID()
        await rig.recorder.dictation(.keyDown(sessionID: id, uptimeNanoseconds: T.host(13.965)), at: T.host(17))
        await rig.recorder.dictation(Self.cancelled(id), at: T.host(17))
        await feeder.play(to: 70)
        let leaked = await Self.loudWritten(rig, tape: Self.sample(13.965)..<Self.sample(13.98))
        #expect(leaked == 0, "\(leaked) samples after the key-down written")
        let before = Self.sample(13)..<Self.sample(13.96)
        #expect(await Self.loudWritten(rig, tape: before) == Self.loud(rig.tape.samples(before)))
    }

    /// Halo's own sound ended 20 ms before a run's first sample, and the run's second chunk steps 50 ms back, so its
    /// first 20 ms come from before that end: they are muted, since a mute is kept for the jump limit past the
    /// oldest second in memory (mutant C7, no margin, drops it before the second is released).
    @Test func aMuteEndingInsideABackwardStepAtARunsStartIsApplied() async throws {
        var rig = T.Rig()
        rig.tape.quiet(2)
        rig.tape.speech(12)
        rig.tape.quiet(40)
        try await rig.recorder.start()
        await rig.recorder.ownSound(playing: true, at: T.host(9))
        await rig.recorder.ownSound(playing: false, at: T.host(9.88))
        var position = 0
        while position < Self.sample(40) {
            let count = position == 0 ? 160 : 1_600
            let seconds = Double(position) / Double(Self.rate)
            await rig.recorder.ingest(
                TimedChunk(
                    samples: rig.tape.samples(position..<(position + count)),
                    hostTime: T.host(10 + seconds - (position == 0 ? 0 : 0.05))))
            position += count
            if position / Self.rate != (position - count) / Self.rate { await rig.recorder.settled() }
        }
        await rig.recorder.settled()
        let first = try #require(await rig.sink.pieces.first)
        #expect(first.offset == 0)
        // A mute is one range in the second, so it also covers the first chunk, whose samples come after its end.
        #expect(first.samples[0..<480].allSatisfy { $0 == 0 })
        #expect(first.samples[480..<800].contains { $0 != 0 })
    }

    /// A written second stretched by gaps under the jump limit (mutant A3): its end is its last chunk's end, so a
    /// late key-down in its tail still zeroes it.
    @Test func aLateKeyDownInTheTailOfAGappedSecondZeroesIt() async throws {
        var rig = T.Rig()
        rig.tape.quiet(10)
        rig.tape.speech(12)
        rig.tape.quiet(40)
        var feeder = Feeder(rig)
        // A 90 ms gap after each chunk from tape 14.5 to 14.9: second 14 ends at host 15.36.
        feeder.host = { position in
            let t = Double(position) / Double(AlwaysOnRecorderTimingTests.rate)
            let gaps = t < 14.55 ? 0 : min(0.45, 0.09 * ((t - 14.5) * 10).rounded())
            return T.host(t + gaps)
        }
        try await rig.recorder.start()
        await feeder.play(to: 18)
        let id = UUID()
        // Host 15.3 is tape 14.94, in the last chunk of second 14.
        await rig.recorder.dictation(.keyDown(sessionID: id, uptimeNanoseconds: T.host(15.3)), at: T.host(18.45))
        await rig.recorder.dictation(Self.cancelled(id), at: T.host(18.45))
        await feeder.play(to: 70)
        #expect(await Self.loudWritten(rig, tape: Self.sample(14.94)..<Self.sample(18)) == 0)
        let before = await Self.loudWritten(rig, tape: Self.sample(14)..<Self.sample(14.9))
        #expect(before == Self.loud(rig.tape.samples(Self.sample(14)..<Self.sample(14.9))))
    }

    /// A break during a dictation (mutant G4): the new run's gate already heard the room, so the dictation's zeros
    /// stay out of its floor and the room after the dictation sends nothing to the detector.
    @Test func aNewRunUnderADictationKeepsTheRoomOutOfTheDetector() async throws {
        var rig = T.Rig()
        rig.tape.quiet(100)
        var feeder = Feeder(rig)
        try await rig.recorder.start()
        await feeder.play(to: 10)
        let id = UUID()
        await rig.recorder.dictation(.keyDown(sessionID: id, uptimeNanoseconds: T.host(10)), at: T.host(10))
        await feeder.play(to: 15)
        feeder.host = { T.host(Double($0) / Double(AlwaysOnRecorderTimingTests.rate) + 1) }
        await feeder.play(to: 45)
        await rig.recorder.dictation(Self.cancelled(id), at: T.host(46))
        await feeder.play(to: 100)
        #expect(await rig.detector.sentSamples == 0)
        #expect(await rig.sink.ops.isEmpty)
    }

    /// Off reaches the recorder before a key-down that happened 0.75 s before the click (an auditor's test): with no
    /// promise that every signal was delivered, the stop writes no second still in the holdback, so nothing dictated
    /// is written.
    @Test func aKeyDownArrivingAfterOffIsNotWritten() async throws {
        var rig = T.Rig()
        rig.tape.quiet(10)
        rig.tape.speech(12)
        var feeder = Feeder(rig)
        try await rig.recorder.start()
        await feeder.play(to: 16.3)
        await rig.recorder.stop(at: T.host(16.25))
        await rig.recorder.dictation(.keyDown(sessionID: UUID(), uptimeNanoseconds: T.host(15.5)), at: T.host(16.3))
        #expect(await Self.loudWritten(rig, tape: Self.sample(15.5)..<Self.sample(16.25)) == 0)
        // What was past the holdback (through second 14) is written.
        #expect(await rig.sink.counts.reduce(0, +) == (14 - 8 + 1) * Self.rate)
    }

    /// Off reaches the recorder 0.5 s after the click, in the middle of speech, with every signal delivered: nothing
    /// heard after the click was sent to the detector or written.
    @Test func aLateOffSendsAndWritesNothingAfterTheClick() async throws {
        var rig = T.Rig()
        rig.tape.quiet(10)
        rig.tape.speech(30)
        var feeder = Feeder(rig)
        try await rig.recorder.start()
        await feeder.play(to: 16.75)
        await rig.recorder.stop(at: T.host(16.25), signalsDelivered: true)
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
        await rig.recorder.dictation(.keyDown(sessionID: id, uptimeNanoseconds: T.host(14.5)), at: T.host(14.5))
        await feeder.play(to: 16.5)
        await rig.recorder.stop(at: T.host(16.25), signalsDelivered: true)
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
    /// speech is zero where it was spoken, to within one chunk's drift.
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
        let keyDown = host(start + 5 * Self.rate)
        await rig.recorder.dictation(.keyDown(sessionID: id, uptimeNanoseconds: keyDown), at: keyDown)
        await feeder.play(to: Double(quietSeconds + 8))
        await rig.recorder.dictation(Self.cancelled(id), at: host(start + 8 * Self.rate))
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

    /// Off after drift lands where the click was, to within one chunk's drift.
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
        await rig.recorder.stop(at: host(start + 3 * Self.rate + 4_000), signalsDelivered: true)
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
