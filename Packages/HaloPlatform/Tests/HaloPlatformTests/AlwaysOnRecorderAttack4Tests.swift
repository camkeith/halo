import Dispatch
import Foundation
import HaloCore
import Synchronization
import Testing

@testable import HaloPlatform

/// Auditor's fourth round of attacks (head bb9e1d5ed): late zeroing after the recorder stops (`AlwaysOnRewrites`),
/// out-of-order closes, the own-sound padding, the device-change gate and backward steps.
@Suite struct AlwaysOnRecorderAttack4Tests {
    typealias T = AlwaysOnRecorderTests
    typealias Timing = AlwaysOnRecorderTimingTests
    static let rate = 16_000

    static func sample(_ second: Double) -> Int { Int((second * Double(rate)).rounded()) }
    static func loud(_ samples: some Collection<Float>) -> Int { samples.filter { abs($0) > 0.01 }.count }
    static func timebase() -> MachTimebase { MachTimebase(numer: 1, denom: 1) }

    // MARK: A key-down that reaches the recorder while it stops

    /// A source whose `stopInput` blocks the main actor until the test lets it go, so a signal can reach the
    /// recorder while `stop(at:)` waits for the input to stop.
    final class BlockingSource: MeetingMicSource {
        let entered = Atomic<Bool>(false)
        let gate = DispatchSemaphore(value: 0)

        func startInput() throws {}
        func stopInput() {
            entered.store(true, ordering: .sequentiallyConsistent)
            gate.wait()
        }
        func timedChunks() -> AsyncStream<TimedChunk> { AsyncStream { $0.finish() } }
    }

    /// Off while the detector's replies lag (the piece is open, its last seconds released but not answered), and a
    /// key-down 3.5 s late reaches the recorder during `stop`'s wait for the input. The seconds the stop journals
    /// after that must not keep the dictation.
    @Test(arguments: [0, 1, 2])
    func aKeyDownArrivingWhileTheRecorderStopsIsZeroed(when: Int) async throws {
        let source = BlockingSource()
        let detector = T.FakeDetector()
        let sink = T.FakeSink()
        let rewrites = AlwaysOnRewrites(timebase: Self.timebase())
        let recorder = AlwaysOnRecorder(
            .init(
                source: source, detector: detector, sink: sink, timebase: Self.timebase(),
                beginActivity: { {} }, rewrites: rewrites, outputLatency: { 0 }))
        var tape = T.Tape()
        tape.quiet(10)
        tape.speech(20)
        tape.quiet(20)
        func play(_ from: Double, _ to: Double, settle: Bool) async {
            var position = Self.sample(from)
            while position < Self.sample(to) {
                await recorder.ingest(
                    TimedChunk(
                        samples: tape.samples(position..<(position + 1_600)),
                        hostTime: T.host(Double(position) / Double(Self.rate))))
                position += 1_600
                if settle, position % Self.rate == 0 { await recorder.settled() }
            }
        }
        try await recorder.start()
        await play(0, 14, settle: true)
        await detector.hold()
        await play(14, 17, settle: false)
        let id = UUID()
        // when 0: before the stop; 1: during the stop's wait for the input; 2: after the stop returned.
        if when == 0 {
            await recorder.dictation(.keyDown(sessionID: id, uptimeNanoseconds: T.host(12.5)), at: T.host(16))
        }
        let stopping = Task { await recorder.stop(at: T.host(17)) }
        if when >= 1 {
            while !source.entered.load(ordering: .sequentiallyConsistent) {
                try await Task.sleep(for: .milliseconds(5))
            }
        }
        if when == 1 {
            await recorder.dictation(.keyDown(sessionID: id, uptimeNanoseconds: T.host(12.5)), at: T.host(16))
        }
        source.gate.signal()
        await detector.release()
        await stopping.value
        if when == 2 {
            await recorder.dictation(.keyDown(sessionID: id, uptimeNanoseconds: T.host(12.5)), at: T.host(16))
        }
        await recorder.dictation(Timing.cancelled(id), at: T.host(17))
        await rewrites.idle()
        let pieces = await sink.pieces
        let conversations = await sink.conversations
        var leaked = 0
        var before = 0
        for piece in pieces {
            let first = Self.sample((Double(conversations[piece.conversation]) - Double(T.base)) / 1e9) + piece.offset
            for (index, value) in piece.samples.enumerated() where abs(value) > 0.01 {
                if first + index >= Self.sample(12.5) {
                    leaked += 1
                } else if first + index >= 11 * Self.rate {
                    before += 1
                }
            }
        }
        #expect(
            leaked == 0, "key-down \(["before", "during", "after"][when]) the stop: \(leaked) dictated samples written")
        let shape = await sink.shape
        let counts = await sink.counts
        #expect(before > Self.sample(1.4), "only \(before) samples before the key-down; \(shape) \(counts)")
    }

    // MARK: Resume

    /// A late key-down reaches the first recorder while it runs; it pauses, a second recorder starts, and the settle
    /// reaches the second one. The first recorder's zeroed range should still become a dictation span.
    @Test func aSettleReachingTheNextRecorderStillMakesTheSpan() async throws {
        let rewrites = AlwaysOnRewrites(timebase: Self.timebase())
        var first = T.Rig(rewrites: rewrites)
        first.tape.quiet(10)
        first.tape.speech(12)
        first.tape.quiet(40)
        var feeder = Timing.Feeder(first)
        try await first.recorder.start()
        await feeder.play(to: 20)
        let id = UUID()
        await first.recorder.dictation(.keyDown(sessionID: id, uptimeNanoseconds: T.host(15)), at: T.host(20))
        await first.recorder.stop(at: T.host(20.5))
        var second = T.Rig(rewrites: rewrites)
        second.tape.quiet(60)
        try await second.recorder.start()
        await second.recorder.dictation(Timing.cancelled(id), at: T.host(21))
        await second.recorder.settled()
        #expect(await Timing.loudWritten(first, tape: Self.sample(15)..<Self.sample(20)) == 0)
        let shape = await first.sink.shape
        #expect(
            shape.contains { if case .lateDictation(0, Self.sample(7), _) = $0 { true } else { false } }, "\(shape)")
    }

    /// The first recorder writes 90 s of talk and pauses; the second writes 290 s more. A key-down from 5 s before
    /// the pause reaches the second recorder 290 s late: the first recorder's last 5 s are zeroed.
    @Test func aKeyDownAlmostFiveMinutesLateAcrossAResume() async throws {
        let rewrites = AlwaysOnRewrites(timebase: Self.timebase())
        var first = T.Rig(rewrites: rewrites)
        first.tape.quiet(10)
        first.tape.speech(100)
        var feeder = Timing.Feeder(first)
        feeder.chunk = Self.rate
        try await first.recorder.start()
        await feeder.play(to: 100)
        await first.recorder.stop(at: T.host(100))
        var second = T.Rig(rewrites: rewrites)
        second.tape.quiet(3)
        second.tape.speech(400)
        await second.detector.setRecords(false)
        var next = Timing.Feeder(second)
        next.chunk = Self.rate
        next.host = { T.host(100 + Double($0) / Double(AlwaysOnRecorderTimingTests.rate)) }
        try await second.recorder.start()
        await next.play(to: 290)
        #expect(await second.sink.counts.reduce(0, +) > 250 * Self.rate)
        let id = UUID()
        await second.recorder.dictation(.keyDown(sessionID: id, uptimeNanoseconds: T.host(95)), at: T.host(390))
        await second.recorder.dictation(Timing.cancelled(id), at: T.host(390))
        await second.recorder.settled()
        let leaked = await Timing.loudWritten(first, tape: Self.sample(95)..<Self.sample(100))
        #expect(leaked == 0, "\(leaked) dictated samples of the first recorder stay written")
    }

    /// A stale path: a signal reaches the stopped first recorder while the second one runs. Its zero of the first
    /// recorder's seconds is queued behind a zero of the running recorder's seconds, which waits until that one
    /// stops. Measures whether a second late key-down for the first recorder is applied while the second runs.
    @Test func aZeroForAStoppedRecorderIsNotHeldBehindARunningOne() async throws {
        let rewrites = AlwaysOnRewrites(timebase: Self.timebase())
        var first = T.Rig(rewrites: rewrites)
        first.tape.quiet(10)
        first.tape.speech(12)
        first.tape.quiet(40)
        var feeder = Timing.Feeder(first)
        try await first.recorder.start()
        await feeder.play(to: 20)
        await first.recorder.stop(at: T.host(20))
        var second = T.Rig(rewrites: rewrites)
        second.tape.quiet(3)
        second.tape.speech(30)
        var next = Timing.Feeder(second)
        next.host = { T.host(21 + Double($0) / Double(AlwaysOnRecorderTimingTests.rate)) }
        try await second.recorder.start()
        await next.play(to: 10)
        #expect(await second.sink.counts.reduce(0, +) > 0)
        let a = UUID()
        await first.recorder.dictation(.keyDown(sessionID: a, uptimeNanoseconds: T.host(18)), at: T.host(31))
        await first.recorder.dictation(Timing.cancelled(a), at: T.host(31))
        let b = UUID()
        await first.recorder.dictation(.keyDown(sessionID: b, uptimeNanoseconds: T.host(15)), at: T.host(31.1))
        await first.recorder.dictation(Timing.cancelled(b), at: T.host(31.1))
        var leaked = Int.max
        for _ in 0..<100 {
            leaked = await Timing.loudWritten(first, tape: Self.sample(15)..<Self.sample(18))
            if leaked == 0 { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(leaked == 0, "\(leaked) samples wait for the running recorder to stop")
        await second.recorder.stop(at: T.host(31.5))
        await rewrites.idle()
    }

    /// A recorder built without the owner's rewrites (task 5.12 not wired yet) still zeroes its own seconds after it
    /// stopped.
    @Test func aRecorderWithItsOwnRewritesZeroesAfterItStops() async throws {
        var rig = T.Rig()
        rig.tape.quiet(10)
        rig.tape.speech(12)
        rig.tape.quiet(40)
        var feeder = Timing.Feeder(rig)
        try await rig.recorder.start()
        await feeder.play(to: 20)
        await rig.recorder.stop(at: T.host(20))
        let id = UUID()
        await rig.recorder.dictation(.keyDown(sessionID: id, uptimeNanoseconds: T.host(15)), at: T.host(25))
        await rig.recorder.dictation(Timing.cancelled(id), at: T.host(25))
        await rig.recorder.settled()
        #expect(await Timing.loudWritten(rig, tape: Self.sample(15)..<Self.sample(20)) == 0)
        #expect(await Timing.loudWritten(rig, tape: Self.sample(13)..<Self.sample(15)) > Self.sample(1.9))
    }

    // MARK: Overlapping dictations and out-of-order closes

    /// Two dictations overlap, and the second key-down's instant is earlier than the first's (two paths). The
    /// union must be zero.
    @Test func overlappingKeyDownsZeroFromTheEarlierInstant() async throws {
        var rig = T.Rig()
        rig.tape.quiet(10)
        rig.tape.speech(20)
        rig.tape.quiet(40)
        var feeder = Timing.Feeder(rig)
        try await rig.recorder.start()
        await feeder.play(to: 15.5)
        let a = UUID()
        let b = UUID()
        await rig.recorder.dictation(.keyDown(sessionID: a, uptimeNanoseconds: T.host(15.2)), at: T.host(15.5))
        await rig.recorder.dictation(.keyDown(sessionID: b, uptimeNanoseconds: T.host(14.8)), at: T.host(15.5))
        await feeder.play(to: 17)
        await rig.recorder.dictation(Timing.cancelled(a), at: T.host(17))
        await rig.recorder.dictation(Timing.cancelled(b), at: T.host(17))
        await feeder.play(to: 70)
        let leaked = await Timing.loudWritten(rig, tape: Self.sample(14.8)..<Self.sample(17))
        #expect(leaked == 0, "\(leaked) samples of the earlier key-down written")
    }

    /// The settle and then the key-down both come after the seconds were written: the range from the key-down to
    /// the settle is zero and a span at once, and what follows the settle is kept.
    @Test func aLateSettleBeforeALateKeyDown() async throws {
        var rig = T.Rig()
        rig.tape.quiet(10)
        rig.tape.speech(20)
        rig.tape.quiet(40)
        var feeder = Timing.Feeder(rig)
        try await rig.recorder.start()
        await feeder.play(to: 19)
        let id = UUID()
        await rig.recorder.dictation(Timing.cancelled(id), at: T.host(15.5))
        await rig.recorder.dictation(.keyDown(sessionID: id, uptimeNanoseconds: T.host(15)), at: T.host(19))
        await feeder.play(to: 70)
        #expect(await Timing.loudWritten(rig, tape: Self.sample(15)..<Self.sample(15.5)) == 0)
        #expect(await Timing.loudWritten(rig, tape: Self.sample(15.5)..<Self.sample(19)) > Self.sample(3.4))
        let shape = await rig.sink.shape
        #expect(
            shape.contains(.lateDictation(conversation: 0, Self.sample(7), Self.sample(7.5))), "\(shape)")
    }

    /// Both own-sound signals come late and out of order, after the seconds were written; with a 0.3 s output
    /// latency the mute ends at the stop plus 0.4 s.
    @Test func aLateOwnSoundStopBeforeItsLateStart() async throws {
        var rig = T.Rig(outputLatency: 0.3)
        rig.tape.quiet(10)
        rig.tape.speech(20)
        rig.tape.quiet(40)
        var feeder = Timing.Feeder(rig)
        try await rig.recorder.start()
        await feeder.play(to: 19)
        await rig.recorder.ownSound(playing: false, at: T.host(15.5))
        await rig.recorder.ownSound(playing: true, at: T.host(15))
        await feeder.play(to: 70)
        #expect(await Timing.loudWritten(rig, tape: Self.sample(15)..<Self.sample(15.9)) == 0)
        let kept = await Timing.loudWritten(rig, tape: Self.sample(15.9)..<Self.sample(19))
        #expect(kept == Self.loud(rig.tape.samples(Self.sample(15.9)..<Self.sample(19))), "kept \(kept)")
    }

    /// The own sound's padding: a stop at 16 with a 0.25 s output latency mutes to 16.35, on time, and keeps what
    /// follows.
    @Test func theOwnSoundMuteEndsAfterTheLatencyAndPadding() async throws {
        var rig = T.Rig(outputLatency: 0.25)
        rig.tape.quiet(10)
        rig.tape.speech(20)
        rig.tape.quiet(40)
        var feeder = Timing.Feeder(rig)
        try await rig.recorder.start()
        await feeder.play(to: 15)
        await rig.recorder.ownSound(playing: true, at: T.host(15))
        await feeder.play(to: 16)
        await rig.recorder.ownSound(playing: false, at: T.host(16))
        await feeder.play(to: 70)
        #expect(await Timing.loudWritten(rig, tape: Self.sample(15)..<Self.sample(16.35)) == 0)
        let kept = await Timing.loudWritten(rig, tape: Self.sample(16.35)..<Self.sample(18))
        #expect(kept == Self.loud(rig.tape.samples(Self.sample(16.35)..<Self.sample(18))), "kept \(kept)")
    }

    /// An absurd output latency is capped at 1 s.
    @Test func anOutputLatencyOverASecondIsCapped() async throws {
        var rig = T.Rig(outputLatency: 30)
        rig.tape.quiet(10)
        rig.tape.speech(20)
        rig.tape.quiet(40)
        var feeder = Timing.Feeder(rig)
        try await rig.recorder.start()
        await feeder.play(to: 15)
        await rig.recorder.ownSound(playing: true, at: T.host(15))
        await feeder.play(to: 16)
        await rig.recorder.ownSound(playing: false, at: T.host(16))
        await feeder.play(to: 70)
        #expect(await Timing.loudWritten(rig, tape: Self.sample(15)..<Self.sample(17.1)) == 0)
        #expect(await Timing.loudWritten(rig, tape: Self.sample(17.1)..<Self.sample(20)) > Self.sample(2.8))
    }

    // MARK: Backward steps

    /// A backward step under the limit and a key-down 3 s late at a host time both chunks claim: the zero through
    /// the sink starts at the earliest sample either chunk maps there.
    @Test(arguments: [0.05, 0.099])
    func aLateKeyDownAfterABackwardStep(step: Double) async throws {
        var rig = T.Rig()
        rig.tape.quiet(10)
        rig.tape.speech(12)
        rig.tape.quiet(40)
        var feeder = Timing.Feeder(rig)
        try await rig.recorder.start()
        await feeder.play(to: 14.2)
        feeder.host = { T.host(Double($0) / Double(AlwaysOnRecorderTimingTests.rate) - step) }
        await feeder.play(to: 18)
        let host = 14.2 - step + 0.01
        let id = UUID()
        await rig.recorder.dictation(.keyDown(sessionID: id, uptimeNanoseconds: T.host(host)), at: T.host(18))
        await rig.recorder.dictation(Timing.cancelled(id), at: T.host(18))
        await feeder.play(to: 70)
        let leaked = await Timing.loudWritten(rig, tape: Self.sample(host)..<Self.sample(18))
        #expect(leaked == 0, "step \(step): \(leaked) samples after the key-down")
    }

    /// A backward step over the limit (150 ms and 2 s) starts a new run; a key-down on time just after it is zero
    /// on the new run's clock, and nothing crashes.
    @Test(arguments: [0.15, 2.0])
    func aKeyDownAfterABackwardJump(step: Double) async throws {
        var rig = T.Rig()
        rig.tape.quiet(10)
        rig.tape.speech(12)
        rig.tape.quiet(40)
        var feeder = Timing.Feeder(rig)
        try await rig.recorder.start()
        await feeder.play(to: 14.2)
        feeder.host = { T.host(Double($0) / Double(AlwaysOnRecorderTimingTests.rate) - step) }
        await feeder.play(to: 14.5)
        let id = UUID()
        // Tape 14.4 on the new clock.
        await rig.recorder.dictation(
            .keyDown(sessionID: id, uptimeNanoseconds: T.host(14.4 - step)), at: T.host(14.5 - step))
        await feeder.play(to: 17)
        await rig.recorder.dictation(Timing.cancelled(id), at: T.host(17 - step))
        await feeder.play(to: 70)
        let leaked = await Timing.loudWritten(rig, tape: Self.sample(14.4)..<Self.sample(17), shift: -step)
        #expect(await rig.sink.conversations.count >= 1)
        let pieces = await rig.sink.pieces
        let conversations = await rig.sink.conversations
        // Only the new run's pieces: those whose conversation starts after the step.
        var newRunLeaked = 0
        for piece in pieces where conversations[piece.conversation] >= T.host(14.2 - step) {
            let first =
                Self.sample((Double(conversations[piece.conversation]) - Double(T.base)) / 1e9 + step) + piece.offset
            for (index, value) in piece.samples.enumerated() where abs(value) > 0.01 {
                if (Self.sample(14.4)..<Self.sample(17)).contains(first + index) { newRunLeaked += 1 }
            }
        }
        #expect(newRunLeaked == 0, "step \(step): \(newRunLeaked) dictated samples (all pieces: \(leaked))")
    }

    // MARK: Device changes

    /// A device change in the middle of a dictation, into a louder room where the talk goes on: the dictation is
    /// zero on both sides of the break, and the talk after it settles is kept.
    @Test func aDeviceChangeMidDictation() async throws {
        var rig = T.Rig()
        rig.tape.quiet(10)
        rig.tape.speech(30)
        rig.tape.quiet(40)
        try await rig.recorder.start()
        var position = 0
        var host = T.host(0)
        let id = UUID()
        while position < 80 * Self.rate {
            if position == 14 * Self.rate {
                await rig.recorder.dictation(.keyDown(sessionID: id, uptimeNanoseconds: host), at: host)
            }
            if position == 18 * Self.rate { await rig.recorder.dictation(Timing.cancelled(id), at: host) }
            let louder = position >= 16 * Self.rate
            let samples = rig.tape.samples(position..<(position + 1_600)).map { louder ? $0 * 2 : $0 }
            await rig.recorder.ingest(
                TimedChunk(samples: samples, hostTime: host, deviceChanged: position == 16 * Self.rate))
            position += 1_600
            host += 100_000_000
            if position % Self.rate == 0 { await rig.recorder.settled() }
        }
        await rig.recorder.settled()
        let pieces = await rig.sink.pieces
        let conversations = await rig.sink.conversations
        var leaked = 0
        var after = 0
        for piece in pieces {
            let first = Self.sample((Double(conversations[piece.conversation]) - Double(T.base)) / 1e9) + piece.offset
            for (index, value) in piece.samples.enumerated() where abs(value) > 0.02 {
                let at = first + index
                if (14 * Self.rate)..<(18 * Self.rate) ~= at { leaked += 1 }
                if (18 * Self.rate)..<(40 * Self.rate) ~= at { after += 1 }
            }
        }
        #expect(leaked == 0, "\(leaked) dictated samples written across the device change")
        #expect(after > 15 * Self.rate, "only \(Double(after) / Double(Self.rate)) s of talk after the dictation kept")
    }

    /// A noisy room (noise 150 times louder, about -21 dBFS), then a break to a quiet microphone and talk 5 s later:
    /// with or without the device mark, the floor comes down and the talk is kept.
    @Test(arguments: [true, false])
    func aQuieterMicrophoneThenTalk(deviceChanged: Bool) async throws {
        var rig = T.Rig()
        rig.tape.quiet(40)
        rig.tape.speech(20)
        rig.tape.quiet(40)
        await rig.detector.setRecords(false)
        try await rig.recorder.start()
        var position = 0
        var host = T.host(0)
        while position < 100 * Self.rate {
            let noisy = position < 35 * Self.rate
            let samples = rig.tape.samples(position..<(position + 1_600)).map { noisy ? $0 * 150 : $0 }
            let mark = position == 35 * Self.rate
            await rig.recorder.ingest(
                TimedChunk(
                    samples: samples, hostTime: host, discontinuity: mark && !deviceChanged,
                    deviceChanged: mark && deviceChanged))
            position += 1_600
            host += 100_000_000
            if position % Self.rate == 0 { await rig.recorder.settled() }
        }
        await rig.recorder.settled()
        let written = await rig.sink.counts.reduce(0, +)
        #expect(written >= 18 * Self.rate, "deviceChanged \(deviceChanged): \(Double(written) / Double(Self.rate)) s")
    }

    // MARK: Test gaps found by mutants

    /// A stray own-sound stop (no sound open) followed, much later, by a whole sound: the stale stop must not end
    /// the new sound's mute before it starts (mutant P4).
    @Test func aStrayOwnSoundStopDoesNotUnmuteTheNextSound() async throws {
        var rig = T.Rig()
        rig.tape.quiet(10)
        rig.tape.speech(20)
        rig.tape.quiet(40)
        var feeder = Timing.Feeder(rig)
        try await rig.recorder.start()
        await feeder.play(to: 12)
        await rig.recorder.ownSound(playing: false, at: T.host(12))
        await feeder.play(to: 15)
        await rig.recorder.ownSound(playing: true, at: T.host(15))
        await feeder.play(to: 16)
        await rig.recorder.ownSound(playing: false, at: T.host(16))
        await feeder.play(to: 70)
        let leaked = await Timing.loudWritten(rig, tape: Self.sample(15)..<Self.sample(16.1))
        #expect(leaked == 0, "\(leaked) samples of Halo's own sound written")
    }

    /// A sink whose appends take 300 ms, so the stop returns only after they land.
    actor SlowSink: AlwaysOnSink {
        var pieces: [(conversation: Int, offset: Int, samples: [Float])] = []
        var conversations: [UInt64] = []
        func beginConversation(at hostTime: UInt64) async throws { conversations.append(hostTime) }
        func beginPiece(at offset: Int) async throws { pieces.append((conversations.count - 1, offset, [])) }
        func append(_ samples: [Float]) async throws {
            try await Task.sleep(for: .milliseconds(300))
            pieces[pieces.count - 1].samples += samples
        }
        func dictation(from start: Int, to end: Int) async throws {}
        func zero(conversation number: Int, from start: Int, to end: Int) async throws {
            for index in pieces.indices where pieces[index].conversation == number {
                let lower = max(start - pieces[index].offset, 0)
                let upper = min(end - pieces[index].offset, pieces[index].samples.count)
                guard lower < upper else { continue }
                for sample in lower..<upper { pieces[index].samples[sample] = 0 }
            }
        }
        func dictation(conversation number: Int, from start: Int, to end: Int) async throws {}
        func endPiece() async throws {}
        func endConversation() async throws {}
    }

    /// A late key-down reaches the recorder after `stop` set it finished but while its last appends are still on
    /// their way to a slow sink: the zero must wait for them (mutant F4).
    @Test func aZeroAfterTheStopWaitsForTheLastAppends() async throws {
        let detector = T.FakeDetector()
        let sink = SlowSink()
        let source = T.FakeSource()
        let recorder = AlwaysOnRecorder(
            .init(
                source: source, detector: detector, sink: sink, timebase: Self.timebase(), beginActivity: { {} },
                rewrites: AlwaysOnRewrites(timebase: Self.timebase()), outputLatency: { 0 }))
        var tape = T.Tape()
        tape.quiet(10)
        tape.speech(20)
        var position = 0
        try await recorder.start()
        while position < Self.sample(20) {
            await recorder.ingest(
                TimedChunk(
                    samples: tape.samples(position..<(position + Self.rate)),
                    hostTime: T.host(Double(position) / Double(Self.rate))))
            position += Self.rate
            await recorder.settled()
        }
        let stopping = Task { await recorder.stop(at: T.host(20), signalsDelivered: true) }
        try await Task.sleep(for: .milliseconds(100))
        let id = UUID()
        await recorder.dictation(.keyDown(sessionID: id, uptimeNanoseconds: T.host(12)), at: T.host(20))
        await recorder.dictation(Timing.cancelled(id), at: T.host(20))
        await stopping.value
        await recorder.settled()
        var leaked = 0
        for piece in await sink.pieces {
            let first =
                Self.sample((Double(await sink.conversations[piece.conversation]) - Double(T.base)) / 1e9)
                + piece.offset
            for (index, value) in piece.samples.enumerated() where abs(value) > 0.01 && first + index >= 12 * Self.rate
            {
                leaked += 1
            }
        }
        #expect(await sink.pieces.reduce(0) { $0 + $1.samples.count } > 0)
        #expect(leaked == 0, "\(leaked) dictated samples written after the zero")
    }

    /// Halo's own sound starts after the recorder stopped, and its signal reaches the stopped recorder: what was
    /// written from that instant is zeroed (mutant F2).
    @Test func anOwnSoundReachingAStoppedRecorderZeroes() async throws {
        var rig = T.Rig()
        rig.tape.quiet(10)
        rig.tape.speech(12)
        rig.tape.quiet(40)
        var feeder = Timing.Feeder(rig)
        try await rig.recorder.start()
        await feeder.play(to: 20)
        await rig.recorder.stop(at: T.host(20))
        await rig.recorder.ownSound(playing: true, at: T.host(16))
        await rig.recorder.ownSound(playing: false, at: T.host(21))
        await rig.recorder.settled()
        #expect(await Timing.loudWritten(rig, tape: Self.sample(16)..<Self.sample(20)) == 0)
        #expect(await Timing.loudWritten(rig, tape: Self.sample(14)..<Self.sample(16)) > Self.sample(1.9))
    }
}
