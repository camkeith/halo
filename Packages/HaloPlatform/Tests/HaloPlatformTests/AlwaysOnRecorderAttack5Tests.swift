import Foundation
import HaloCore
import Synchronization
import Testing

@testable import HaloPlatform

/// Run audit round 5 (temporary): late, overlapping and forwarded signals across stop, restart and failure, and the
/// drain at quit.
@Suite struct AlwaysOnRecorderAttack5Tests {
    typealias T = AlwaysOnRecorderTests
    typealias Timing = AlwaysOnRecorderTimingTests
    typealias R = AlwaysOnRewritesTests
    static let rate = 16_000

    static func sample(_ second: Double) -> Int { Int((second * Double(rate)).rounded()) }
    static func timebase() -> MachTimebase { MachTimebase(numer: 1, denom: 1) }

    /// Doubt 1: a key-down reaches the owner while no recorder runs, then a recorder starts during the dictation.
    /// Without task 5.12's replay the new recorder keeps the dictation; with it, nothing is kept.
    @Test(arguments: [false, true]) func aRecorderStartedMidDictation(replay: Bool) async throws {
        let rewrites = AlwaysOnRewrites(timebase: Self.timebase())
        var first = T.Rig(rewrites: rewrites)
        first.tape.quiet(10)
        first.tape.speech(8)
        first.tape.quiet(40)
        var feeder = Timing.Feeder(first)
        try await first.recorder.start()
        await feeder.play(to: 20)
        await first.recorder.stop(at: T.host(20))
        let id = UUID()
        // The key-down at 104 reaches the owner at 104, with no recorder running.
        rewrites.dictation(.keyDown(sessionID: id, uptimeNanoseconds: T.host(104)), at: T.host(104))
        #expect(await rewrites.drain(timeout: waitLimit(.seconds(5))))
        var second = T.Rig(rewrites: rewrites)
        second.tape.quiet(10)
        second.tape.speech(30)
        second.tape.quiet(40)
        var next = Timing.Feeder(second)
        next.host = { T.host(Double($0) / Double(AlwaysOnRecorderTimingTests.rate) + 100) }
        try await second.recorder.start()
        if replay {
            await second.recorder.dictation(.keyDown(sessionID: id, uptimeNanoseconds: T.host(104)), at: T.host(105))
        }
        await next.play(to: 18)
        await second.recorder.dictation(Timing.cancelled(id), at: T.host(118))
        await next.play(to: 70)
        let kept = await R.loudWritten(second.sink, tape: Self.sample(10)..<Self.sample(18), shift: 100)
        print("AUDIT r5 A1 replay=\(replay) kept=\(kept)")
        if replay {
            #expect(kept == 0, "\(kept) dictated samples kept with the replay")
        } else {
            // Documented: task 5.12's replay is what covers it.
            #expect(kept > 0)
        }
    }

    /// Doubt 3 for Halo's own sound: the stop of an earlier sound, on a stale path, reaches the running recorder
    /// after the start of the next sound (a direct signal overtook it). Own sound has no id, so the stale stop ends
    /// the new mute.
    @Test func aStaleOwnSoundStopAfterTheNextStart() async throws {
        var rig = T.Rig()
        rig.tape.quiet(10)
        rig.tape.speech(20)
        rig.tape.quiet(40)
        var feeder = Timing.Feeder(rig)
        try await rig.recorder.start()
        await feeder.play(to: 15)
        await rig.recorder.ownSound(playing: true, at: T.host(15))
        // The stop of a sound that ended at 12, overtaken.
        await rig.recorder.ownSound(playing: false, at: T.host(12))
        await feeder.play(to: 16)
        await rig.recorder.ownSound(playing: false, at: T.host(16))
        await feeder.play(to: 70)
        let leaked = await Timing.loudWritten(rig, tape: Self.sample(15)..<Self.sample(16.1))
        print("AUDIT r5 A2 ownSound leaked=\(leaked)")
        #expect(leaked == 0, "\(leaked) samples of Halo's own sound written")
    }

    /// The same race through `AlwaysOnRewrites`: the stale stop is forwarded, the next start goes direct.
    @Test func aForwardedOwnSoundStopRacingADirectStart() async throws {
        let rewrites = AlwaysOnRewrites(timebase: Self.timebase())
        var rig = T.Rig(rewrites: rewrites)
        rig.tape.quiet(10)
        rig.tape.speech(20)
        rig.tape.quiet(40)
        var feeder = Timing.Feeder(rig)
        try await rig.recorder.start()
        await feeder.play(to: 15)
        rewrites.ownSound(playing: false, at: T.host(12))
        await rig.recorder.ownSound(playing: true, at: T.host(15))
        #expect(await rewrites.drain(timeout: waitLimit(.seconds(5))))
        await feeder.play(to: 16)
        await rig.recorder.ownSound(playing: false, at: T.host(16))
        await feeder.play(to: 70)
        let leaked = await Timing.loudWritten(rig, tape: Self.sample(15)..<Self.sample(16.1))
        print("AUDIT r5 A2b forwarded ownSound leaked=\(leaked)")
        #expect(leaked == 0, "\(leaked) samples of Halo's own sound written")
    }

    /// Doubt 2: a closed early-settle mute inside an open late one; the open one settles first, inside the closed
    /// one. Zeros must stay; only the label may go.
    @Test func aClosedMuteInsideAnOpenOneKeepsItsZeros() async throws {
        var rig = T.Rig()
        rig.tape.quiet(10)
        rig.tape.speech(12)
        rig.tape.quiet(40)
        var feeder = Timing.Feeder(rig)
        try await rig.recorder.start()
        await feeder.play(to: 13)
        await rig.detector.hold()
        await feeder.play(to: 18, settle: false)
        let a = UUID()
        let b = UUID()
        await rig.recorder.dictation(.keyDown(sessionID: a, uptimeNanoseconds: T.host(14)), at: T.host(18))
        await rig.recorder.dictation(Timing.cancelled(b), at: T.host(16.5))
        await rig.recorder.dictation(.keyDown(sessionID: b, uptimeNanoseconds: T.host(15.5)), at: T.host(18))
        await rig.detector.release()
        await rig.recorder.settled()
        await rig.recorder.dictation(Timing.cancelled(a), at: T.host(15))
        await feeder.play(to: 70)
        let leaked = await Timing.loudWritten(rig, tape: Self.sample(14)..<Self.sample(16.5))
        let spans = await rig.sink.shape.compactMap { op -> Range<Int>? in
            switch op {
            case .dictation(let start, let end), .lateDictation(_, let start, let end): start..<end
            default: nil
            }
        }
        print("AUDIT r5 A3 leaked=\(leaked) spans=\(spans)")
        #expect(leaked == 0, "\(leaked) dictated samples kept")
    }

    /// A sink whose appends never return until released.
    actor StuckSink: AlwaysOnSink {
        var stuck = true
        var waiters: [CheckedContinuation<Void, Never>] = []
        func release() {
            stuck = false
            for waiter in waiters { waiter.resume() }
            waiters = []
        }
        func beginConversation(at hostTime: UInt64) async throws {}
        func beginPiece(at offset: Int) async throws {}
        func append(_ samples: [Float]) async throws {
            if stuck { await withCheckedContinuation { waiters.append($0) } }
        }
        func dictation(from start: Int, to end: Int) async throws {}
        func zero(conversation number: Int, from start: Int, to end: Int) async throws {}
        func dictation(conversation number: Int, from start: Int, to end: Int) async throws {}
        func endPiece() async throws {}
        func endConversation() async throws {}
    }

    /// `stop` waits for the sink without a bound, so task 5.12 bounds the whole quit, stop and drain, by 2 s (D6.8).
    @Test func aStopWaitsForAStoreThatDoesNotAnswer() async throws {
        let sink = StuckSink()
        let rewrites = AlwaysOnRewrites(timebase: Self.timebase())
        let recorder = AlwaysOnRecorder(
            .init(
                source: T.FakeSource(), detector: T.FakeDetector(), sink: sink, timebase: Self.timebase(),
                beginActivity: { {} }, rewrites: rewrites, outputLatency: { 0 }))
        var tape = T.Tape()
        tape.quiet(10)
        tape.speech(12)
        tape.quiet(10)
        try await recorder.start()
        for second in 0..<20 {
            await recorder.ingest(
                TimedChunk(
                    samples: tape.samples((second * Self.rate)..<((second + 1) * Self.rate)),
                    hostTime: T.host(Double(second))))
            try await Task.sleep(for: .milliseconds(20))
        }
        let done = Atomic<Bool>(false)
        let stopping = Task {
            await recorder.stop(at: T.host(20))
            done.store(true, ordering: .sequentiallyConsistent)
        }
        try await Task.sleep(for: .seconds(1))
        let returned = done.load(ordering: .sequentiallyConsistent)
        print("AUDIT r5 A4 stopReturnedWithin1s=\(returned)")
        await sink.release()
        // Bounded, so a deadlock in `stop` fails the test instead of holding the suite.
        let finished = await R.eventually { done.load(ordering: .sequentiallyConsistent) }
        #expect(!returned, "stop returned before the store answered")
        #expect(finished, "stop did not return after the store answered")
        if finished { await stopping.value }
    }

    /// An own sound that starts while `stop` waits for the input: the flushed seconds are zeroed.
    @Test func anOwnSoundDuringTheStopsWaitIsZeroed() async throws {
        let source = AlwaysOnRecorderAttack4Tests.BlockingSource()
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
        let stopping = Task { await recorder.stop(at: T.host(17), signalsDelivered: true) }
        while !source.entered.load(ordering: .sequentiallyConsistent) { try await Task.sleep(for: .milliseconds(5)) }
        await recorder.ownSound(playing: true, at: T.host(12.5))
        source.gate.signal()
        await detector.release()
        await stopping.value
        #expect(await rewrites.drain(timeout: waitLimit(.seconds(5))))
        let pieces = await sink.pieces
        let conversations = await sink.conversations
        var leaked = 0
        var total = 0
        for piece in pieces {
            let first = Self.sample((Double(conversations[piece.conversation]) - Double(T.base)) / 1e9) + piece.offset
            for (index, value) in piece.samples.enumerated() where abs(value) > 0.01 {
                total += 1
                if first + index >= Self.sample(12.5) { leaked += 1 }
            }
        }
        print("AUDIT r5 A5 leaked=\(leaked) total=\(total)")
        #expect(total > 0)
        #expect(leaked == 0, "\(leaked) samples after the own sound kept")
    }

    /// A late key-down forwarded through the owner while the running recorder fails (detector): the signal goes to
    /// `rewrites` after the failure and still zeroes what was written.
    @Test func aForwardedKeyDownAcrossAFailure() async throws {
        let rewrites = AlwaysOnRewrites(timebase: Self.timebase())
        var rig = T.Rig(rewrites: rewrites)
        rig.tape.quiet(10)
        rig.tape.speech(20)
        rig.tape.quiet(20)
        var feeder = Timing.Feeder(rig)
        try await rig.recorder.start()
        await feeder.play(to: 20)
        await rig.detector.set(.failFlags)
        let id = UUID()
        rewrites.dictation(.keyDown(sessionID: id, uptimeNanoseconds: T.host(13)), at: T.host(21))
        await feeder.play(to: 22, settle: false)
        rewrites.dictation(Timing.cancelled(id), at: T.host(21.5))
        #expect(await rewrites.drain(timeout: waitLimit(.seconds(5))))
        let reported = await rig.recorder.reported
        let leaked = await Timing.loudWritten(rig, tape: Self.sample(13)..<Self.sample(21.5))
        print("AUDIT r5 A6 reported=\(reported) leaked=\(leaked)")
        #expect(leaked == 0, "\(leaked) dictated samples kept")
    }

    /// Two recorders started back to back with signals given to the owner between the first stop and the second
    /// start, and during the second's start: every key-down is applied to written audio somewhere.
    @Test func ownerSignalsAroundARestart() async throws {
        let rewrites = AlwaysOnRewrites(timebase: Self.timebase())
        var first = T.Rig(rewrites: rewrites)
        first.tape.quiet(10)
        first.tape.speech(20)
        first.tape.quiet(40)
        var feeder = Timing.Feeder(first)
        try await first.recorder.start()
        await feeder.play(to: 25)
        await first.recorder.stop(at: T.host(25))
        let a = UUID()
        rewrites.dictation(.keyDown(sessionID: a, uptimeNanoseconds: T.host(20)), at: T.host(26))
        var second = T.Rig(rewrites: rewrites)
        second.tape.quiet(10)
        second.tape.speech(20)
        second.tape.quiet(40)
        var next = Timing.Feeder(second)
        next.host = { T.host(Double($0) / Double(AlwaysOnRecorderTimingTests.rate) + 100) }
        async let started: Void = second.recorder.start()
        rewrites.dictation(Timing.cancelled(a), at: T.host(26.5))
        try await started
        await next.play(to: 70)
        #expect(await rewrites.drain(timeout: waitLimit(.seconds(5))))
        let leaked = await Timing.loudWritten(first, tape: Self.sample(20)..<Self.sample(25))
        let spans = await first.sink.shape.filter { if case .lateDictation = $0 { true } else { false } }
        print("AUDIT r5 A7 leaked=\(leaked) spans=\(spans)")
        #expect(leaked == 0)
        #expect(!spans.isEmpty)
    }

    /// The stop-hop regression made deterministic: the forwarded key-down is handled before the input stops.
    @Test func aKeyDownHandledDuringTheStopsWaitIsZeroed() async throws {
        let source = AlwaysOnRecorderAttack4Tests.BlockingSource()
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
        let stopping = Task { await recorder.stop(at: T.host(17)) }
        while !source.entered.load(ordering: .sequentiallyConsistent) { try await Task.sleep(for: .milliseconds(5)) }
        let id = UUID()
        await recorder.dictation(.keyDown(sessionID: id, uptimeNanoseconds: T.host(12.5)), at: T.host(16))
        let drained = await rewrites.drain(timeout: waitLimit(.seconds(5)))
        source.gate.signal()
        await detector.release()
        await stopping.value
        await recorder.dictation(Timing.cancelled(id), at: T.host(17))
        #expect(await rewrites.drain(timeout: waitLimit(.seconds(5))))
        let pieces = await sink.pieces
        let conversations = await sink.conversations
        var leaked = 0
        var total = 0
        for piece in pieces {
            let first = Self.sample((Double(conversations[piece.conversation]) - Double(T.base)) / 1e9) + piece.offset
            for (index, value) in piece.samples.enumerated() where abs(value) > 0.01 {
                total += 1
                if first + index >= Self.sample(12.5) { leaked += 1 }
            }
        }
        print("AUDIT r5 A8 drained=\(drained) leaked=\(leaked) total=\(total)")
        #expect(total > 0)
        #expect(leaked == 0, "\(leaked) dictated samples kept")
    }
}
