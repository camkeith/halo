import Foundation
import HaloCore
import Testing

@testable import HaloPlatform

/// Auditor's third round of attacks (head d5cc90f42): late zeroing through the sink, the stop holdback, the
/// per-chunk anchors and the gate floor across a break.
@Suite struct AlwaysOnRecorderAttack3Tests {
    typealias T = AlwaysOnRecorderTests
    typealias Timing = AlwaysOnRecorderTimingTests
    static let rate = 16_000

    static func sample(_ second: Double) -> Int { Int((second * Double(rate)).rounded()) }
    static func loud(_ samples: some Collection<Float>) -> Int { samples.filter { abs($0) > 0.01 }.count }

    static func zeroOps(_ rig: T.Rig) async -> [T.FakeSink.Op] {
        await rig.sink.ops.filter { if case .zeroed = $0 { true } else { false } }
    }

    // MARK: Late signals and the five-minute window

    /// A key-down whose signal is 1 s, 4 min 59 s or 5 min 1 s late in a long talk: nothing dictated stays written.
    @Test(arguments: [1.0, 299.0, 301.0])
    func aLateKeyDownInsideTheWindowLeavesNothingWritten(late: Double) async throws {
        var rig = T.Rig()
        rig.tape.quiet(10)
        rig.tape.speech(330)
        rig.tape.quiet(40)
        await rig.detector.setRecords(false)
        var feeder = Timing.Feeder(rig)
        feeder.chunk = Self.rate
        try await rig.recorder.start()
        let instant = 20.25
        await feeder.play(to: instant + late)
        let id = UUID()
        await rig.recorder.dictation(
            .keyDown(sessionID: id, uptimeNanoseconds: T.host(instant)), at: T.host(instant + late))
        await feeder.play(to: instant + late + 0.5)
        await rig.recorder.dictation(Timing.cancelled(id), at: T.host(instant + late + 0.5))
        await feeder.play(to: 380)
        let leaked = await Timing.loudWritten(rig, tape: Self.sample(instant)..<Self.sample(instant + late + 0.5))
        #expect(leaked == 0, "late \(late): \(leaked) dictated samples stay written")
        // What came after the dictation settled is kept.
        let after = await Timing.loudWritten(
            rig, tape: Self.sample(instant + late + 0.5)..<Self.sample(instant + late + 2.5))
        #expect(after > Self.sample(1.9), "late \(late): only \(after) samples after the dictation kept")
    }

    /// 5 min 4 s late: the oldest seconds are past the window; what is still remembered is zeroed, and at most the
    /// first remembered second's worth stays.
    @Test func aKeyDownPastTheWindowLeavesOnlyTheForgottenSeconds() async throws {
        var rig = T.Rig()
        rig.tape.quiet(10)
        rig.tape.speech(330)
        rig.tape.quiet(40)
        await rig.detector.setRecords(false)
        var feeder = Timing.Feeder(rig)
        feeder.chunk = Self.rate
        try await rig.recorder.start()
        let instant = 20.25
        let late = 304.0
        await feeder.play(to: instant + late)
        let id = UUID()
        await rig.recorder.dictation(
            .keyDown(sessionID: id, uptimeNanoseconds: T.host(instant)), at: T.host(instant + late))
        await feeder.play(to: instant + late + 0.5)
        await rig.recorder.dictation(Timing.cancelled(id), at: T.host(instant + late + 0.5))
        await feeder.play(to: 380)
        let leaked = await Timing.loudWritten(rig, tape: Self.sample(instant)..<Self.sample(instant + late + 0.5))
        #expect(leaked > 0 && leaked <= 3 * Self.rate, "leaked \(leaked)")
        let leakedAfterWindow = await Timing.loudWritten(
            rig, tape: Self.sample(instant + 4)..<Self.sample(instant + late + 0.5))
        #expect(leakedAfterWindow == 0)
    }

    /// The key-down's signal reaches Always-on after Off (a Pause, a lock, a quit) but within 5 minutes: the spec
    /// says the written part is sealed again as silence.
    @Test(arguments: [false, true])
    func aLateKeyDownAfterOffZeroesWhatWasWritten(delivered: Bool) async throws {
        var rig = T.Rig()
        rig.tape.quiet(10)
        rig.tape.speech(20)
        rig.tape.quiet(40)
        var feeder = Timing.Feeder(rig)
        try await rig.recorder.start()
        await feeder.play(to: 20)
        await rig.recorder.stop(at: T.host(20), signalsDelivered: delivered)
        let id = UUID()
        await rig.recorder.dictation(.keyDown(sessionID: id, uptimeNanoseconds: T.host(15)), at: T.host(20))
        await rig.recorder.dictation(Timing.cancelled(id), at: T.host(20))
        // The zero goes through the owner's rewrites after the recorder's last write.
        await rig.recorder.settled()
        let leaked = await Timing.loudWritten(rig, tape: Self.sample(15)..<Self.sample(20))
        #expect(leaked == 0, "delivered \(delivered): \(leaked) dictated samples stay written after Off")
    }

    /// After a journal failure the recorder ends; a late key-down for audio written before the failure.
    @Test func aLateKeyDownAfterAJournalFailureZeroesWhatWasWritten() async throws {
        var rig = T.Rig()
        rig.tape.quiet(10)
        rig.tape.speech(20)
        rig.tape.quiet(40)
        var feeder = Timing.Feeder(rig)
        try await rig.recorder.start()
        await feeder.play(to: 18)
        await rig.sink.fail(on: "audio")
        await feeder.play(to: 20)
        let id = UUID()
        await rig.recorder.dictation(.keyDown(sessionID: id, uptimeNanoseconds: T.host(14)), at: T.host(20))
        await rig.recorder.dictation(Timing.cancelled(id), at: T.host(20))
        await rig.recorder.settled()
        let leaked = await Timing.loudWritten(rig, tape: Self.sample(14)..<Self.sample(20))
        #expect(leaked == 0, "\(leaked) dictated samples stay written after a journal failure")
    }

    /// Overlapping late signals: a dictation, Halo's own sound inside it, and a second dictation, all late, with
    /// their ranges overlapping. Everything from the first key-down to the last settle is zero, nothing crashes, and
    /// the spans are dictation spans only for the dictations.
    @Test func overlappingLateSignalsZeroTheirUnion() async throws {
        var rig = T.Rig()
        rig.tape.quiet(10)
        rig.tape.speech(40)
        rig.tape.quiet(40)
        var feeder = Timing.Feeder(rig)
        try await rig.recorder.start()
        await feeder.play(to: 25)
        let a = UUID()
        let b = UUID()
        await rig.recorder.dictation(.keyDown(sessionID: a, uptimeNanoseconds: T.host(15)), at: T.host(25))
        await rig.recorder.ownSound(playing: true, at: T.host(16))
        await rig.recorder.dictation(Timing.cancelled(a), at: T.host(25.2))
        await feeder.play(to: 26)
        await rig.recorder.ownSound(playing: false, at: T.host(26))
        await rig.recorder.dictation(.keyDown(sessionID: b, uptimeNanoseconds: T.host(17)), at: T.host(26))
        await rig.recorder.dictation(Timing.cancelled(b), at: T.host(26.5))
        await feeder.play(to: 90)
        #expect(await Timing.loudWritten(rig, tape: Self.sample(15)..<Self.sample(26.5)) == 0)
        #expect(await Timing.loudWritten(rig, tape: Self.sample(26.5)..<Self.sample(28)) > 0)
        let zeros = await Self.zeroOps(rig)
        #expect(zeros.count >= 2)
        for op in zeros {
            if case .zeroed(let number, let lower, let upper) = op {
                #expect(number == 0 && lower < upper)
            }
        }
    }

    /// The own sound's stop reaches the recorder before its start (two paths, out of order). The mute must not stay
    /// open for the rest of the run.
    @Test func anOwnSoundStopBeforeItsStartDoesNotMuteForever() async throws {
        var rig = T.Rig()
        rig.tape.quiet(10)
        rig.tape.speech(40)
        rig.tape.quiet(40)
        var feeder = Timing.Feeder(rig)
        try await rig.recorder.start()
        await feeder.play(to: 15.6)
        await rig.recorder.ownSound(playing: false, at: T.host(15.5))
        await rig.recorder.ownSound(playing: true, at: T.host(15.0))
        await feeder.play(to: 90)
        let kept = await Timing.loudWritten(rig, tape: Self.sample(20)..<Self.sample(50))
        #expect(kept > Self.sample(25), "only \(kept) samples kept after an out-of-order own sound")
    }

    /// The settled signal reaches the recorder before its key-down. The mute must not stay open forever.
    @Test func aSettledBeforeItsKeyDownDoesNotMuteForever() async throws {
        var rig = T.Rig()
        rig.tape.quiet(10)
        rig.tape.speech(40)
        rig.tape.quiet(40)
        var feeder = Timing.Feeder(rig)
        try await rig.recorder.start()
        await feeder.play(to: 15.6)
        let id = UUID()
        await rig.recorder.dictation(Timing.cancelled(id), at: T.host(15.5))
        await rig.recorder.dictation(.keyDown(sessionID: id, uptimeNanoseconds: T.host(15.0)), at: T.host(15.6))
        await feeder.play(to: 90)
        let kept = await Timing.loudWritten(rig, tape: Self.sample(20)..<Self.sample(50))
        #expect(kept > Self.sample(25), "only \(kept) samples kept after an out-of-order settle")
    }

    // MARK: stop(at:signalsDelivered:)

    /// With every signal delivered, a key-down 0.4 s before the click is applied to the held seconds the stop
    /// writes: zeros from it, a span to the click (what follows it is zero fill, not dictation), and nothing after
    /// the click.
    @Test func aDeliveredKeyDownBeforeOffIsZeroInTheFlush() async throws {
        var rig = T.Rig()
        rig.tape.quiet(10)
        rig.tape.speech(20)
        var feeder = Timing.Feeder(rig)
        try await rig.recorder.start()
        await feeder.play(to: 16.3)
        let id = UUID()
        await rig.recorder.dictation(.keyDown(sessionID: id, uptimeNanoseconds: T.host(15.85)), at: T.host(16.25))
        await rig.recorder.stop(at: T.host(16.25), signalsDelivered: true)
        #expect(await Timing.loudWritten(rig, tape: Self.sample(15.85)..<Self.sample(17)) == 0)
        #expect(await Timing.loudWritten(rig, tape: Self.sample(15)..<Self.sample(15.85)) > Self.sample(0.8))
        #expect(await rig.sink.counts.reduce(0, +) == (17 - 8) * Self.rate)
        let shape = await rig.sink.shape
        #expect(shape.contains(.dictation(Self.sample(15.85 - 8), Self.sample(16.25 - 8))), "\(shape)")
    }

    /// Two stops with different promises: the second changes nothing.
    @Test func aSecondStopWritesNothing() async throws {
        var rig = T.Rig()
        rig.tape.quiet(10)
        rig.tape.speech(20)
        var feeder = Timing.Feeder(rig)
        try await rig.recorder.start()
        await feeder.play(to: 16.3)
        await rig.recorder.stop(at: T.host(16.25))
        let ops = await rig.sink.ops
        await rig.recorder.stop(at: T.host(16.25), signalsDelivered: true)
        await feeder.play(to: 20)
        #expect(await rig.sink.ops == ops)
    }

    // MARK: Per-chunk anchors

    /// A forward gap of `gap` between chunks at tape 14.2, with the key-down in the gap or just after it: nothing
    /// dictated escapes and no more than a sample of what came before is muted.
    @Test(arguments: [0.001, 0.05, 0.099], [0.5, 1.5])
    func aKeyDownInOrAfterAGapMapsToTheNextChunk(gap: Double, where position: Double) async throws {
        var rig = T.Rig()
        rig.tape.quiet(10)
        rig.tape.speech(12)
        rig.tape.quiet(40)
        var feeder = Timing.Feeder(rig)
        try await rig.recorder.start()
        await feeder.play(to: 14.2)
        feeder.host = { T.host(Double($0) / Double(AlwaysOnRecorderTimingTests.rate) + gap) }
        await feeder.play(to: 14.5)
        // 0.5: in the middle of the gap (host 14.2 to 14.2 + gap); 1.5: as far after it.
        let host = 14.2 + gap * position
        let tapeStart = position < 1 ? 14.2 : 14.2 + gap * 0.5
        let id = UUID()
        await rig.recorder.dictation(.keyDown(sessionID: id, uptimeNanoseconds: T.host(host)), at: T.host(14.5 + gap))
        await feeder.play(to: 17)
        await rig.recorder.dictation(Timing.cancelled(id), at: T.host(17 + gap))
        await feeder.play(to: 70)
        let leaked = await Timing.loudWritten(rig, tape: Self.sample(tapeStart)..<Self.sample(17))
        #expect(leaked == 0, "gap \(gap) at \(position): \(leaked) dictated samples written")
        let before = await Timing.loudWritten(rig, tape: Self.sample(14.0)..<Self.sample(tapeStart))
        let tapeBefore = Self.loud(rig.tape.samples(Self.sample(14.0)..<Self.sample(tapeStart)))
        #expect(before >= tapeBefore - 2, "gap \(gap) at \(position): \(before) of \(tapeBefore) kept before")
    }

    /// A 101 ms gap is a new run: the conversation ends, the next starts at the gap, and a key-down after it is zero.
    @Test func aGapJustOverTheLimitStartsANewRun() async throws {
        var rig = T.Rig()
        rig.tape.quiet(10)
        rig.tape.speech(12)
        rig.tape.quiet(40)
        var feeder = Timing.Feeder(rig)
        try await rig.recorder.start()
        await feeder.play(to: 14.2)
        feeder.host = { T.host(Double($0) / Double(AlwaysOnRecorderTimingTests.rate) + 0.101) }
        await feeder.play(to: 14.5)
        let id = UUID()
        await rig.recorder.dictation(
            .keyDown(sessionID: id, uptimeNanoseconds: T.host(14.4 + 0.101)), at: T.host(14.5 + 0.101))
        await feeder.play(to: 17)
        await rig.recorder.dictation(Timing.cancelled(id), at: T.host(17.101))
        await feeder.play(to: 70)
        #expect(await rig.sink.conversations.count == 2)
        #expect(await Timing.loudWritten(rig, tape: Self.sample(14.4)..<Self.sample(17), shift: 0.101) == 0)
    }

    /// A backward step of `step` (under the jump limit) between chunks at tape 14.2, and a key-down at a host time
    /// both chunks claim. Measures how much of the dictation is written.
    @Test(arguments: [0.05, 0.099])
    func aBackwardStepUnderTheLimit(step: Double) async throws {
        var rig = T.Rig()
        rig.tape.quiet(10)
        rig.tape.speech(12)
        rig.tape.quiet(40)
        var feeder = Timing.Feeder(rig)
        try await rig.recorder.start()
        await feeder.play(to: 14.2)
        feeder.host = { T.host(Double($0) / Double(AlwaysOnRecorderTimingTests.rate) - step) }
        await feeder.play(to: 14.5)
        // Host 14.2 - step + 0.01: tape 14.21 by the later chunk, tape 14.2 - step + 0.01 by the earlier one.
        let host = 14.2 - step + 0.01
        let id = UUID()
        await rig.recorder.dictation(.keyDown(sessionID: id, uptimeNanoseconds: T.host(host)), at: T.host(14.5 - step))
        await feeder.play(to: 17)
        await rig.recorder.dictation(Timing.cancelled(id), at: T.host(17 - step))
        await feeder.play(to: 70)
        let byLater = await Timing.loudWritten(rig, tape: Self.sample(14.21)..<Self.sample(17))
        let byEarlier = await Timing.loudWritten(rig, tape: Self.sample(host)..<Self.sample(14.21))
        #expect(byLater == 0)
        #expect(byEarlier == 0, "step \(step): \(byEarlier) samples after the key-down by the earlier chunk's clock")
    }

    /// Many gaps under the limit, one after each 100 ms chunk, stretch a second over almost 2 s of host time. A
    /// key-down 0.9 s late, near the end of such a second, must still be applied before that second reaches the
    /// detector.
    @Test func manySmallGapsDoNotShortenTheHoldback() async throws {
        var rig = T.Rig()
        rig.tape.quiet(10)
        rig.tape.speech(20)
        rig.tape.quiet(40)
        var feeder = Timing.Feeder(rig)
        let rate = Self.rate
        @Sendable func host(_ position: Int) -> UInt64 {
            let gaps = position >= 12 * rate ? (position - 12 * rate) / 1_600 : 0
            return T.host(Double(position) / Double(rate) + 0.099 * Double(gaps))
        }
        feeder.host = host
        try await rig.recorder.start()
        await feeder.play(to: 15.4)
        let instant = host(Self.sample(14.9))
        let id = UUID()
        await rig.recorder.dictation(
            .keyDown(sessionID: id, uptimeNanoseconds: instant), at: instant + 900_000_000)
        await feeder.play(to: 16)
        await rig.recorder.dictation(Timing.cancelled(id), at: host(Self.sample(16)))
        await feeder.play(to: 70)
        let heard = await rig.detector.received.values.reduce(0) { $0 + Self.loud($1) }
        let outside =
            Self.loud(rig.tape.samples((10 * Self.rate)..<Self.sample(14.9)))
            + Self.loud(rig.tape.samples(Self.sample(16)..<(30 * Self.rate)))
        #expect(heard <= outside, "\(heard - outside) dictated samples sent to the detector (\(heard) vs \(outside))")
        // Written: per sample count, the conversation starts at tape 8 with no shift before 12 s.
        #expect(await Timing.loudWritten(rig, tape: Self.sample(14.9)..<Self.sample(16)) == 0)
    }

    // MARK: The gate floor across a break

    /// A break to a louder room (a new microphone, 18 dB more noise, no speech): the device change starts a new
    /// floor, learned from the new room, so the detector is fed no room tone and nothing is written.
    @Test func aBreakToALouderRoomFeedsTheDetectorOnlyUntilTheFloorAdapts() async throws {
        var rig = T.Rig()
        rig.tape.quiet(200)
        await rig.detector.setRecords(false)
        var feeder = Timing.Feeder(rig)
        try await rig.recorder.start()
        await feeder.play(to: 40)
        var position = 40 * Self.rate
        var host = T.host(41)
        while position < 200 * Self.rate {
            let samples = rig.tape.samples(position..<(position + 1_600)).map { $0 * 8 }
            await rig.recorder.ingest(
                TimedChunk(samples: samples, hostTime: host, deviceChanged: position == 40 * Self.rate))
            position += 1_600
            host += 100_000_000
            if position % Self.rate == 0 { await rig.recorder.settled() }
        }
        await rig.recorder.settled()
        let sent = await rig.detector.sentSamples
        #expect(await rig.sink.ops.isEmpty)
        #expect(sent == 0, "detector fed \(Double(sent) / Double(Self.rate)) s of room tone")
    }

    /// The recorder starts under a 30 s dictation, then a quiet room: the zeros entered the floor before the room was
    /// heard, so the room opens the gate once, and the floor is then learned from it at once. The cost is about 4 s of
    /// room tone (the 2 s pre-roll and the 2 s close) instead of about a minute (D6.7).
    @Test func aStartUnderALongDictationThenTheRoom() async throws {
        var rig = T.Rig()
        rig.tape.quiet(200)
        await rig.detector.setRecords(false)
        var feeder = Timing.Feeder(rig)
        try await rig.recorder.start()
        let id = UUID()
        await rig.recorder.dictation(.keyDown(sessionID: id, uptimeNanoseconds: T.host(0) - 1), at: T.host(0))
        await feeder.play(to: 30)
        await rig.recorder.dictation(Timing.cancelled(id), at: T.host(30))
        await feeder.play(to: 200)
        let sent = await rig.detector.sentSamples
        #expect(await rig.sink.ops.isEmpty)
        #expect(sent <= 5 * Self.rate, "detector fed \(Double(sent) / Double(Self.rate)) s of room tone")
    }
}
