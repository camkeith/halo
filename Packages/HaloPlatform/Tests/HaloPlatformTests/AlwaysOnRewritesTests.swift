import Foundation
import HaloCore
import Synchronization
import Testing

@testable import HaloPlatform

/// `AlwaysOnRewrites` after the fourth audit round (add-always-on D6.8): signals to a stopped recorder or the owner
/// reach the running recorder, each recorder's zeros have their own queue, a late settle cuts the open span, and the
/// owner can drain the queues at quit.
@Suite struct AlwaysOnRewritesTests {
    typealias T = AlwaysOnRecorderTests
    typealias Timing = AlwaysOnRecorderTimingTests
    static let rate = 16_000

    static func sample(_ second: Double) -> Int { Int((second * Double(rate)).rounded()) }
    static func timebase() -> MachTimebase { MachTimebase(numer: 1, denom: 1) }

    /// Loud samples of `sink` whose host second, less `shift`, is in `range`.
    static func loudWritten(_ sink: T.FakeSink, tape range: Range<Int>, shift: Double = 0) async -> Int {
        let pieces = await sink.pieces
        let conversations = await sink.conversations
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

    /// Polls `check` until it holds or the wait runs out; true when it held.
    static func eventually(_ check: () async -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + waitLimit(.seconds(5))
        while ContinuousClock.now < deadline {
            if await check() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return await check()
    }

    // MARK: Forwarding to the running recorder

    /// A dictation during the second recorder whose signals reach the stopped first recorder, or the owner: the
    /// running recorder mutes it while it runs, and none of it stays after it stops.
    @Test(arguments: [false, true])
    func aSignalToAStoppedRecorderOrTheOwnerMutesTheRunningOne(viaOwner: Bool) async throws {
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
        second.tape.quiet(10)
        second.tape.speech(30)
        second.tape.quiet(40)
        var next = Timing.Feeder(second)
        next.host = { T.host(Double($0) / Double(AlwaysOnRecorderTimingTests.rate) + 100) }
        try await second.recorder.start()
        await next.play(to: 20)
        let id = UUID()
        if viaOwner {
            rewrites.dictation(.keyDown(sessionID: id, uptimeNanoseconds: T.host(115)), at: T.host(120))
            rewrites.dictation(Timing.cancelled(id), at: T.host(122))
        } else {
            await first.recorder.dictation(.keyDown(sessionID: id, uptimeNanoseconds: T.host(115)), at: T.host(120))
            await first.recorder.dictation(Timing.cancelled(id), at: T.host(122))
        }
        await next.play(to: 60)
        let whileRunning = await Self.loudWritten(second.sink, tape: Self.sample(15)..<Self.sample(22), shift: 100)
        #expect(whileRunning == 0, "\(whileRunning) dictated samples written while the newer recorder runs")
        let kept = await Self.loudWritten(second.sink, tape: Self.sample(22)..<Self.sample(40), shift: 100)
        #expect(kept > Self.sample(15), "only \(kept) samples kept after the dictation")
        await second.recorder.stop(at: T.host(160))
        #expect(await rewrites.drain(timeout: waitLimit(.seconds(5))))
        #expect(await Self.loudWritten(second.sink, tape: Self.sample(15)..<Self.sample(22), shift: 100) == 0)
        let earlier = await Self.loudWritten(first.sink, tape: 0..<Self.sample(20))
        #expect(earlier > Self.sample(7), "the first recorder kept \(earlier) samples")
    }

    /// A late key-down reached the first recorder, which then stopped; the controller replays it to the next
    /// recorder (task 5.12), and the settle reaches that one: the first recorder's span still ends at the settle.
    @Test func aReplayedKeyDownSettlingInTheNextRecorderMakesTheSpan() async throws {
        let rewrites = AlwaysOnRewrites(timebase: Self.timebase())
        var first = T.Rig(rewrites: rewrites)
        first.tape.quiet(10)
        first.tape.speech(12)
        first.tape.quiet(40)
        var feeder = Timing.Feeder(first)
        try await first.recorder.start()
        await feeder.play(to: 17)
        let id = UUID()
        await first.recorder.dictation(.keyDown(sessionID: id, uptimeNanoseconds: T.host(14)), at: T.host(17))
        await feeder.play(to: 18)
        await first.recorder.stop(at: T.host(18))
        var second = T.Rig(rewrites: rewrites)
        second.tape.quiet(60)
        try await second.recorder.start()
        await second.recorder.dictation(.keyDown(sessionID: id, uptimeNanoseconds: T.host(14)), at: T.host(19))
        await second.recorder.dictation(Timing.cancelled(id), at: T.host(14.5))
        await second.recorder.settled()
        let spans = await first.sink.shape.compactMap { op -> Range<Int>? in
            if case .lateDictation(_, let start, let end) = op { start..<end } else { nil }
        }
        // The conversation starts at tape 8, 2 s before the speech.
        #expect(spans.contains(Self.sample(6)..<Self.sample(6.5)), "\(spans)")
        #expect(spans.allSatisfy { $0.upperBound <= Self.sample(6.5) }, "\(spans)")
        #expect(await Timing.loudWritten(first, tape: Self.sample(14)..<Self.sample(18)) == 0)
    }

    // MARK: Spans

    /// A late key-down while released seconds wait for their flags; they are written under the open mute, and the
    /// settle comes after them: they stay zero, and the span ends at the settle.
    @Test func aLateSettleCutsTheSpanOfSecondsWrittenUnderTheOpenMute() async throws {
        var rig = T.Rig()
        rig.tape.quiet(10)
        rig.tape.speech(12)
        rig.tape.quiet(40)
        var feeder = Timing.Feeder(rig)
        try await rig.recorder.start()
        await feeder.play(to: 13)
        await rig.detector.hold()
        await feeder.play(to: 17, settle: false)
        let id = UUID()
        await rig.recorder.dictation(.keyDown(sessionID: id, uptimeNanoseconds: T.host(14)), at: T.host(17))
        await rig.detector.release()
        await rig.recorder.settled()
        await rig.recorder.dictation(Timing.cancelled(id), at: T.host(14.5))
        await feeder.play(to: 70)
        let shape = await rig.sink.shape
        let spans = shape.compactMap { op -> Range<Int>? in
            switch op {
            case .dictation(let start, let end), .lateDictation(_, let start, let end): start..<end
            default: nil
            }
        }
        // The conversation starts at tape 8, so the settle is at sample 6.5 s of it.
        let past = spans.reduce(0) { $0 + max(0, $1.upperBound - max($1.lowerBound, Self.sample(6.5))) }
        #expect(past == 0, "\(past) samples after the settle marked as dictation: \(spans)")
        #expect(spans.contains { $0.lowerBound == Self.sample(6) }, "\(spans)")
        #expect(await Timing.loudWritten(rig, tape: Self.sample(14)..<Self.sample(14.5)) == 0)
    }

    /// Halo's own sound given to the owner while a recorder runs: the running recorder mutes it.
    @Test func anOwnSoundGivenToTheOwnerMutesTheRunningRecorder() async throws {
        let rewrites = AlwaysOnRewrites(timebase: Self.timebase())
        var rig = T.Rig(rewrites: rewrites)
        rig.tape.quiet(10)
        rig.tape.speech(20)
        rig.tape.quiet(40)
        var feeder = Timing.Feeder(rig)
        try await rig.recorder.start()
        await feeder.play(to: 15)
        rewrites.ownSound(playing: true, at: T.host(15))
        rewrites.ownSound(playing: false, at: T.host(16))
        #expect(await rewrites.drain(timeout: waitLimit(.seconds(5))))
        await feeder.play(to: 70)
        #expect(await Timing.loudWritten(rig, tape: Self.sample(15)..<Self.sample(16.1)) == 0)
        #expect(await Timing.loudWritten(rig, tape: Self.sample(16.1)..<Self.sample(20)) > Self.sample(3.8))
    }

    /// A stop given to the owner is padded by the running recorder's output latency, as its own stops are (D6.9).
    @Test func anOwnSoundStopGivenToTheOwnerTakesTheRecordersPadding() async throws {
        let rewrites = AlwaysOnRewrites(timebase: Self.timebase())
        var rig = T.Rig(rewrites: rewrites, outputLatency: 0.5)
        rig.tape.quiet(10)
        rig.tape.speech(20)
        rig.tape.quiet(40)
        var feeder = Timing.Feeder(rig)
        try await rig.recorder.start()
        await feeder.play(to: 15)
        rewrites.ownSound(playing: true, at: T.host(15))
        rewrites.ownSound(playing: false, at: T.host(16))
        #expect(await rewrites.drain(timeout: waitLimit(.seconds(5))))
        await feeder.play(to: 70)
        #expect(await Timing.loudWritten(rig, tape: Self.sample(15)..<Self.sample(16.6)) == 0)
        let after = Self.sample(16.7)..<Self.sample(20)
        #expect(await Timing.loudWritten(rig, tape: after) == Timing.loud(rig.tape.samples(after)))
    }

    /// Overlapping key-downs both 3 s late, the second from an earlier instant on another path: the written seconds
    /// between the two instants are zeroed too, with their span.
    @Test func lateOverlappingKeyDownsZeroWrittenSecondsFromTheEarlierInstant() async throws {
        var rig = T.Rig()
        rig.tape.quiet(10)
        rig.tape.speech(20)
        rig.tape.quiet(40)
        var feeder = Timing.Feeder(rig)
        try await rig.recorder.start()
        await feeder.play(to: 18)
        let a = UUID()
        let b = UUID()
        await rig.recorder.dictation(.keyDown(sessionID: a, uptimeNanoseconds: T.host(15.2)), at: T.host(18))
        await rig.recorder.dictation(.keyDown(sessionID: b, uptimeNanoseconds: T.host(14.2)), at: T.host(18))
        await rig.recorder.dictation(Timing.cancelled(a), at: T.host(18.5))
        await rig.recorder.dictation(Timing.cancelled(b), at: T.host(18.5))
        await feeder.play(to: 70)
        let leaked = await Timing.loudWritten(rig, tape: Self.sample(14.2)..<Self.sample(18.5))
        #expect(leaked == 0, "\(leaked) samples of the earlier key-down written")
        let shape = await rig.sink.shape
        #expect(shape.contains(.lateDictation(conversation: 0, Self.sample(6.2), Self.sample(7.2))), "\(shape)")
    }

    /// A key-down on time while the detector's replies lag, so the released seconds take the open mute and wait in
    /// memory; the settle comes after them, from an instant inside them: the span ends at the settle.
    @Test func aLateSettleCutsTheRangesOfReleasedSecondsNotYetWritten() async throws {
        var rig = T.Rig()
        rig.tape.quiet(10)
        rig.tape.speech(12)
        rig.tape.quiet(40)
        var feeder = Timing.Feeder(rig)
        try await rig.recorder.start()
        await feeder.play(to: 14)
        let id = UUID()
        await rig.recorder.dictation(.keyDown(sessionID: id, uptimeNanoseconds: T.host(14)), at: T.host(14))
        await rig.detector.hold()
        await feeder.play(to: 17.5, settle: false)
        await rig.recorder.dictation(Timing.cancelled(id), at: T.host(14.5))
        await rig.detector.release()
        await feeder.play(to: 70)
        let spans = await rig.sink.shape.compactMap { op -> Range<Int>? in
            switch op {
            case .dictation(let start, let end), .lateDictation(_, let start, let end): start..<end
            default: nil
            }
        }
        let past = spans.reduce(0) { $0 + max(0, $1.upperBound - max($1.lowerBound, Self.sample(6.5))) }
        #expect(past == 0, "\(past) samples after the settle marked as dictation: \(spans)")
        #expect(spans.contains(Self.sample(6)..<Self.sample(6.5)), "\(spans)")
        #expect(await Timing.loudWritten(rig, tape: Self.sample(14)..<Self.sample(14.5)) == 0)
    }

    // MARK: Queues

    /// A sink whose appends wait while it is closed, counting those that started.
    actor GatedSink: AlwaysOnSink {
        var pieces: [(conversation: Int, offset: Int, samples: [Float])] = []
        var conversations: [UInt64] = []
        var closed = false
        var waiting = 0
        var waiters: [CheckedContinuation<Void, Never>] = []

        func close() { closed = true }

        func open() {
            closed = false
            for waiter in waiters { waiter.resume() }
            waiters = []
        }

        func beginConversation(at hostTime: UInt64) async throws { conversations.append(hostTime) }
        func beginPiece(at offset: Int) async throws { pieces.append((conversations.count - 1, offset, [])) }
        func append(_ samples: [Float]) async throws {
            if closed {
                waiting += 1
                await withCheckedContinuation { waiters.append($0) }
            }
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

    /// The detector fails while appends are still on their way to the sink, and a late key-down then reaches the
    /// stopped recorder: its zero lands after those appends (code audit N5, mutant QD on the failure path).
    @Test func aZeroAfterAFailureWaitsForTheLastAppends() async throws {
        let detector = T.FakeDetector()
        let sink = GatedSink()
        let recorder = AlwaysOnRecorder(
            .init(
                source: T.FakeSource(), detector: detector, sink: sink, timebase: Self.timebase(),
                beginActivity: { {} }, rewrites: AlwaysOnRewrites(timebase: Self.timebase()), outputLatency: { 0 }))
        var tape = T.Tape()
        tape.quiet(10)
        tape.speech(20)
        func ingest(_ second: Int) async {
            await recorder.ingest(
                TimedChunk(
                    samples: tape.samples((second * Self.rate)..<((second + 1) * Self.rate)),
                    hostTime: T.host(Double(second))))
        }
        try await recorder.start()
        for second in 0..<14 {
            await ingest(second)
            await recorder.settled()
        }
        await sink.close()
        for second in 14..<18 { await ingest(second) }
        #expect(await Self.eventually { await sink.waiting > 0 })
        await detector.set(.failFlags)
        await ingest(18)
        #expect(await Self.eventually { await recorder.reported.contains(.speechUnavailable) })
        let id = UUID()
        await recorder.dictation(.keyDown(sessionID: id, uptimeNanoseconds: T.host(12)), at: T.host(19))
        await recorder.dictation(Timing.cancelled(id), at: T.host(19))
        try await Task.sleep(for: .milliseconds(100))
        await sink.open()
        await recorder.settled()
        var leaked = 0
        let conversations = await sink.conversations
        let pieces = await sink.pieces
        for piece in pieces {
            let first = Self.sample((Double(conversations[piece.conversation]) - Double(T.base)) / 1e9) + piece.offset
            for (index, value) in piece.samples.enumerated() where abs(value) > 0.01 && first + index >= 12 * Self.rate
            {
                leaked += 1
            }
        }
        #expect(pieces.reduce(0) { $0 + $1.samples.count } > Self.sample(5))
        #expect(leaked == 0, "\(leaked) dictated samples written after the zero")
    }

    /// Two recorders run at once on one `AlwaysOnRewrites` (not what the owner does), and the newer one stops: a
    /// zero of its seconds is not held behind the older one, which still runs, and `drain` does not wait for it.
    @Test func aStoppedRecordersZeroIsNotHeldBehindAnotherThatRuns() async throws {
        let rewrites = AlwaysOnRewrites(timebase: Self.timebase())
        var older = T.Rig(rewrites: rewrites)
        older.tape.quiet(10)
        older.tape.speech(30)
        var feeder = Timing.Feeder(older)
        try await older.recorder.start()
        await feeder.play(to: 20)
        var newer = T.Rig(rewrites: rewrites)
        newer.tape.quiet(10)
        newer.tape.speech(12)
        newer.tape.quiet(40)
        var next = Timing.Feeder(newer)
        next.host = { T.host(Double($0) / Double(AlwaysOnRecorderTimingTests.rate) + 100) }
        try await newer.recorder.start()
        await next.play(to: 20)
        await newer.recorder.stop(at: T.host(120))
        let id = UUID()
        rewrites.dictation(.keyDown(sessionID: id, uptimeNanoseconds: T.host(15)), at: T.host(121))
        rewrites.dictation(Timing.cancelled(id), at: T.host(121))
        #expect(
            await Self.eventually {
                await Self.loudWritten(newer.sink, tape: Self.sample(15)..<Self.sample(20), shift: 100) == 0
            })
        #expect(await rewrites.drain(timeout: waitLimit(.seconds(5))))
        await older.recorder.stop(at: T.host(21))
    }

    // MARK: Drain

    /// A sink whose zero waits until the test lets it go.
    actor HeldSink: AlwaysOnSink {
        var zeros = 0
        var holding = true
        var waiters: [CheckedContinuation<Void, Never>] = []

        func release() {
            holding = false
            for waiter in waiters { waiter.resume() }
            waiters = []
        }

        func beginConversation(at hostTime: UInt64) async throws {}
        func beginPiece(at offset: Int) async throws {}
        func append(_ samples: [Float]) async throws {}
        func dictation(from start: Int, to end: Int) async throws {}
        func zero(conversation number: Int, from start: Int, to end: Int) async throws {
            if holding { await withCheckedContinuation { waiters.append($0) } }
            zeros += 1
        }
        func dictation(conversation number: Int, from start: Int, to end: Int) async throws {}
        func endPiece() async throws {}
        func endConversation() async throws {}
    }

    /// At quit the owner drains with a bound: false while a stopped recorder's zero has not returned, true once it
    /// has.
    @Test func drainWaitsForQueuedZerosWithABound() async throws {
        let rewrites = AlwaysOnRewrites(timebase: Self.timebase())
        let sink = HeldSink()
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
            await recorder.settled()
        }
        await recorder.stop(at: T.host(20))
        #expect(await rewrites.drain(timeout: waitLimit(.seconds(5))))
        let id = UUID()
        await recorder.dictation(.keyDown(sessionID: id, uptimeNanoseconds: T.host(15)), at: T.host(25))
        let started = ContinuousClock.now
        #expect(await !rewrites.drain(timeout: .milliseconds(200)))
        #expect(ContinuousClock.now - started < waitLimit(.seconds(5)))
        await sink.release()
        #expect(await rewrites.drain(timeout: waitLimit(.seconds(5))))
        #expect(await sink.zeros == 1)
    }
}

/// The output latency Always-on pads Halo's own sound with, cached by the route observer (code audit N10).
@Suite struct OutputRouteLatencyTests {
    @Test func theObserverReadsTheLatencyAtInitAndAtEachRouteChange() {
        let reported = Locked<Double>(0.04)
        let observer = OutputRouteObserver(onChange: { _ in }, latency: { reported.value })
        #expect(observer.outputLatency == 0.04)
        // Kept until the next route change, so a stop reads no Core Audio property.
        reported.set(1.5)
        #expect(observer.outputLatency == 0.04)
        observer.refresh()
        #expect(observer.outputLatency == 1.5)
    }
}
