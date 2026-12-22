import Foundation
import HaloCore
import Synchronization
import Testing

@testable import HaloPlatform

/// Always-on's recorder (add-always-on D6, tasks 3.3 and 4.2) over scripted seconds: no microphone, no speech
/// service, no store. Speech is a loud tone, a quiet room is faint noise, and the fake detector flags a 256 ms window
/// as speech by its level, so what reaches the sink can be checked sample by sample.
@Suite struct AlwaysOnRecorderTests {
    static let rate = 16_000
    /// Host ticks are nanoseconds (timebase 1/1); the stream starts here.
    static let base: UInt64 = 5_000_000_000_000

    // MARK: Tape

    enum Kind: Equatable {
        case quiet, speech
        /// 256 ms of speech starting `at` samples into a quiet second.
        case burst(at: Int)
    }

    /// The seconds a test plays, from second 0.
    struct Tape {
        var seconds: [Kind] = []

        mutating func quiet(_ count: Int) { seconds += Array(repeating: .quiet, count: count) }
        mutating func speech(_ count: Int = 1) { seconds += Array(repeating: .speech, count: count) }
        mutating func burst(at offset: Int = 6_000) { seconds.append(.burst(at: offset)) }

        func sample(_ index: Int) -> Float {
            let offset = index % AlwaysOnRecorderTests.rate
            return second(index / AlwaysOnRecorderTests.rate)[offset]
        }

        /// One whole second, from tables, so long tapes stay cheap.
        func second(_ second: Int) -> [Float] {
            let kind = second < seconds.count ? seconds[second] : .quiet
            let noiseStart = (second % Self.noiseSeconds) * AlwaysOnRecorderTests.rate
            var samples = Array(Self.noiseTable[noiseStart..<(noiseStart + AlwaysOnRecorderTests.rate)])
            switch kind {
            case .quiet: break
            case .speech: samples = Self.toneTable
            case .burst(let at):
                let end = min(at + 4_096, AlwaysOnRecorderTests.rate)
                samples.replaceSubrange(at..<end, with: Self.toneTable[at..<end])
            }
            return samples
        }

        func samples(_ range: Range<Int>) -> [Float] {
            let rate = AlwaysOnRecorderTests.rate
            var result: [Float] = []
            result.reserveCapacity(range.count)
            var index = range.lowerBound
            while index < range.upperBound {
                let second = index / rate
                let offset = index % rate
                let end = min(range.upperBound - second * rate, rate)
                result += self.second(second)[offset..<end]
                index = second * rate + end
            }
            return result
        }

        /// 440 Hz repeats every 400 samples, so one second's table serves every second.
        static let toneTable = (0..<AlwaysOnRecorderTests.rate).map(tone)
        static let noiseSeconds = 7
        static let noiseTable = (0..<(noiseSeconds * AlwaysOnRecorderTests.rate)).map(noise)

        static func tone(_ index: Int) -> Float { 0.3 * Float(sin(Double(index) * 2 * .pi * 440 / 16_000)) }

        /// Faint, deterministic noise that does not repeat within seven seconds.
        static func noise(_ index: Int) -> Float {
            var x = UInt64(truncatingIfNeeded: index) &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            x ^= x >> 33
            return (Float(x % 2_001) / 1_000 - 1) * 0.001
        }
    }

    // MARK: Fakes

    final class FakeSource: MeetingMicSource {
        struct State {
            var starts = 0
            var stops = 0
            var startError: (any Error)?
            var continuation: AsyncStream<TimedChunk>.Continuation?
        }

        let state = Mutex(State())

        func startInput() throws {
            try state.withLock { state in
                if let error = state.startError { throw error }
                state.starts += 1
            }
        }

        func stopInput() {
            state.withLock { state in
                state.stops += 1
                state.continuation?.finish()
            }
        }

        func timedChunks() -> AsyncStream<TimedChunk> {
            let (stream, continuation) = AsyncStream.makeStream(of: TimedChunk.self)
            state.withLock { $0.continuation = continuation }
            return stream
        }

        var starts: Int { state.withLock { $0.starts } }
        var stops: Int { state.withLock { $0.stops } }
    }

    struct DetectorFailure: Error {}

    actor FakeDetector: AlwaysOnDetector {
        enum Mode { case normal, failOpen, failFlags, emptyFlags, extraFlags }

        var mode = Mode.normal
        var holding = false
        var waiters: [CheckedContinuation<Void, Never>] = []
        var opened: [UUID] = []
        var closed: [UUID] = []
        /// Samples received per session, in order, when `records` is on.
        var received: [UUID: [Float]] = [:]
        var records = true
        private(set) var sentSamples = 0
        private var remainder: [UUID: [Float]] = [:]

        func set(_ mode: Mode) { self.mode = mode }
        func setRecords(_ records: Bool) { self.records = records }
        func hold() { holding = true }

        func release() {
            holding = false
            let waiting = waiters
            waiters = []
            for waiter in waiting { waiter.resume() }
        }

        func open() async throws -> UUID {
            if mode == .failOpen { throw DetectorFailure() }
            let id = UUID()
            opened.append(id)
            received[id] = []
            remainder[id] = []
            return id
        }

        func flags(_ samples: [Float], session: UUID) async throws -> [Bool] {
            if holding { await withCheckedContinuation { waiters.append($0) } }
            if mode == .failFlags { throw DetectorFailure() }
            sentSamples += samples.count
            if records { received[session, default: []] += samples }
            guard mode != .emptyFlags else { return [] }
            var pending = (remainder[session] ?? []) + samples
            var flags: [Bool] = []
            while pending.count >= 4_096 {
                let rms = (pending[0..<4_096].reduce(0) { $0 + $1 * $1 } / 4_096).squareRoot()
                // Speech when the tone fills more than half of the window.
                flags.append(rms > 0.15)
                pending.removeFirst(4_096)
            }
            remainder[session] = pending
            if mode == .extraFlags { flags += [true, true, true, true, true, true, true, true] }
            return flags
        }

        func close(_ session: UUID) async { closed.append(session) }
    }

    struct SinkFailure: Error {}

    actor FakeSink: AlwaysOnSink {
        enum Op: Equatable {
            case conversation(UInt64)
            case piece(Int)
            case audio(Int)
            case dictation(Int, Int)
            case zeroed(conversation: Int, Int, Int)
            /// A late dictation span in conversation `conversation`.
            case lateDictation(conversation: Int, Int, Int)
            case endPiece
            case endConversation
        }

        struct Piece {
            var conversation: Int
            var offset: Int
            var samples: [Float] = []
        }

        var ops: [Op] = []
        var pieces: [Piece] = []
        var keepsSamples = true
        /// Samples written per piece.
        var counts: [Int] = []
        var conversations: [UInt64] = []
        /// Throws on the first op of this kind.
        var failOn: String?

        func fail(on kind: String) { failOn = kind }
        func setKeepsSamples(_ keeps: Bool) { keepsSamples = keeps }

        private func check(_ kind: String) throws {
            if failOn == kind {
                failOn = nil
                throw SinkFailure()
            }
        }

        func beginConversation(at hostTime: UInt64) async throws {
            try check("conversation")
            ops.append(.conversation(hostTime))
            conversations.append(hostTime)
        }

        func beginPiece(at offset: Int) async throws {
            try check("piece")
            ops.append(.piece(offset))
            pieces.append(Piece(conversation: conversations.count - 1, offset: offset))
            counts.append(0)
        }

        func append(_ samples: [Float]) async throws {
            try check("audio")
            ops.append(.audio(samples.count))
            counts[counts.count - 1] += samples.count
            if keepsSamples { pieces[pieces.count - 1].samples += samples }
        }

        func dictation(from start: Int, to end: Int) async throws {
            ops.append(.dictation(start, end))
        }

        /// Zeroes the written samples `start..<end` of conversation `number`, wherever its pieces hold them.
        func zero(conversation number: Int, from start: Int, to end: Int) async throws {
            ops.append(.zeroed(conversation: number, start, end))
            for index in pieces.indices where pieces[index].conversation == number {
                let lower = max(start - pieces[index].offset, 0)
                let upper = min(end - pieces[index].offset, pieces[index].samples.count)
                guard lower < upper else { continue }
                for sample in lower..<upper { pieces[index].samples[sample] = 0 }
            }
        }

        func dictation(conversation number: Int, from start: Int, to end: Int) async throws {
            ops.append(.lateDictation(conversation: number, start, end))
        }

        func endPiece() async throws { ops.append(.endPiece) }
        func endConversation() async throws { ops.append(.endConversation) }

        /// The ops without the audio appends.
        var shape: [Op] { ops.filter { if case .audio = $0 { false } else { true } } }
    }

    final class Activity: Sendable {
        let counts = Mutex((begun: 0, ended: 0))
    }

    static func host(_ second: Double) -> UInt64 { base + UInt64((second * 1e9).rounded()) }

    static func cancelled(_ id: UUID) -> DictationSignal {
        .settled(sessionID: id, outcome: .cancelled, endToInsertMilliseconds: nil, engine: nil)
    }

    struct Rig {
        let recorder: AlwaysOnRecorder
        let source = FakeSource()
        let detector = FakeDetector()
        let sink = FakeSink()
        let activity = Activity()
        var tape = Tape()

        /// `detector` replaces the fake detector, for a test of another one. `rewrites` is the owner's late
        /// zeroing, shared by a test's recorders; `outputLatency` is the output device's, in seconds.
        init(
            detector other: (any AlwaysOnDetector)? = nil, rewrites: AlwaysOnRewrites? = nil,
            outputLatency: Double = 0
        ) {
            let activity = activity
            recorder = AlwaysOnRecorder(
                .init(
                    source: source, detector: other ?? detector, sink: sink, timebase: MachTimebase(numer: 1, denom: 1),
                    beginActivity: {
                        activity.counts.withLock { $0.begun += 1 }
                        return { activity.counts.withLock { $0.ended += 1 } }
                    },
                    rewrites: rewrites ?? AlwaysOnRewrites(timebase: MachTimebase(numer: 1, denom: 1)),
                    outputLatency: { outputLatency }))
        }

        /// Plays the tape's seconds `range` in chunks of `chunk` samples, settling after each second unless the
        /// detector is held.
        func play(_ range: Range<Int>, chunk: Int = 16_000, settle: Bool = true) async {
            var index = range.lowerBound * AlwaysOnRecorderTests.rate
            let end = range.upperBound * AlwaysOnRecorderTests.rate
            while index < end {
                let count = min(chunk, end - index)
                await recorder.ingest(
                    TimedChunk(
                        samples: tape.samples(index..<(index + count)),
                        hostTime: AlwaysOnRecorderTests.host(Double(index) / Double(AlwaysOnRecorderTests.rate))))
                index += count
                // Settles after each chunk that completes a second, whatever the chunk size, so replies never race.
                let rate = AlwaysOnRecorderTests.rate
                if settle, index / rate != (index - count) / rate { await recorder.settled() }
            }
        }

        func play(through second: Int, from first: Int = 0) async { await play(first..<(second + 1)) }

        /// The tape's samples of seconds `range` as they would reach the sink.
        func expected(seconds range: ClosedRange<Int>) -> [Float] {
            tape.samples(
                (range.lowerBound * AlwaysOnRecorderTests.rate)..<((range.upperBound + 1) * AlwaysOnRecorderTests.rate))
        }
    }

    // MARK: Quiet

    @Test func aQuietRoomMakesNoDetectorCallAndNoSinkCall() async throws {
        var rig = Rig()
        rig.tape.quiet(180)
        try await rig.recorder.start()
        await rig.play(0..<180)
        #expect(await rig.detector.opened.isEmpty)
        #expect(await rig.sink.ops.isEmpty)
        #expect(await rig.recorder.bufferedSeconds <= ConversationCutter.lead + 1)
        await rig.recorder.stop(at: Self.host(180))
        #expect(await rig.sink.ops.isEmpty)
        #expect(rig.source.starts == 1)
        #expect(rig.source.stops == 1)
    }

    /// Digital silence, as from a muted input, too.
    @Test func digitalSilenceMakesNoCall() async throws {
        let rig = Rig()
        try await rig.recorder.start()
        for second in 0..<60 {
            await rig.recorder.ingest(
                TimedChunk(samples: [Float](repeating: 0, count: Self.rate), hostTime: Self.host(Double(second))))
        }
        await rig.recorder.settled()
        #expect(await rig.detector.opened.isEmpty)
        #expect(await rig.sink.ops.isEmpty)
    }

    // MARK: Pieces

    @Test func aWordStartsAPieceTwoSecondsEarlier() async throws {
        var rig = Rig()
        rig.tape.quiet(10)
        rig.tape.speech()
        rig.tape.quiet(40)
        try await rig.recorder.start()
        await rig.play(0..<51)
        let sink = rig.sink
        #expect(await sink.shape == [.conversation(Self.host(8)), .piece(0), .endPiece])
        let pieces = await sink.pieces
        #expect(pieces.count == 1)
        #expect(pieces.first?.samples == rig.expected(seconds: 8...12))
        // The detector heard the gate's pre-roll first, so its session starts at second 8.
        let opened = await rig.detector.opened
        #expect(opened.count == 1)
        let heard = await rig.detector.received[opened[0]] ?? []
        #expect(Array(heard.prefix(3 * Self.rate)) == rig.expected(seconds: 8...10))
    }

    @Test func aReplyThreeSecondsLateGivesTheSamePiece() async throws {
        var rig = Rig()
        rig.tape.quiet(10)
        rig.tape.speech()
        rig.tape.quiet(40)
        try await rig.recorder.start()
        await rig.play(0..<10)
        await rig.detector.hold()
        await rig.play(10..<14, settle: false)
        #expect(await rig.sink.ops.isEmpty)
        await rig.detector.release()
        await rig.recorder.settled()
        await rig.play(14..<51)
        #expect(await rig.sink.shape == [.conversation(Self.host(8)), .piece(0), .endPiece])
        #expect(await rig.sink.pieces.first?.samples == rig.expected(seconds: 8...12))
    }

    @Test func aWordAtTheStartOfTheStreamHasNoLeadBeforeIt() async throws {
        var rig = Rig()
        rig.tape.quiet(1)
        rig.tape.speech()
        rig.tape.quiet(35)
        try await rig.recorder.start()
        await rig.play(0..<37)
        #expect(await rig.sink.shape == [.conversation(Self.host(0)), .piece(0), .endPiece])
        #expect(await rig.sink.pieces.first?.samples == rig.expected(seconds: 0...3))
    }

    @Test func silenceAfterAWordReachesTheSinkOnlyWhenSpeechReturns() async throws {
        var rig = Rig()
        rig.tape.quiet(10)
        rig.tape.speech()
        rig.tape.quiet(20)
        rig.tape.speech()
        rig.tape.quiet(40)
        try await rig.recorder.start()
        await rig.play(through: 30)
        #expect(await rig.sink.pieces.first?.samples == rig.expected(seconds: 8...12))
        // Seconds 13 to 28 wait; second 29 waits for 30's flags, and 30 is held back.
        #expect(await rig.recorder.waitingSeconds == 16)
        await rig.play(31..<34)
        #expect(await rig.sink.pieces.first?.samples == rig.expected(seconds: 8...31))
        #expect(await rig.recorder.waitingSeconds == 0)
        await rig.play(34..<72)
        #expect(await rig.sink.pieces.count == 1)
        #expect(await rig.sink.pieces.first?.samples == rig.expected(seconds: 8...33))
    }

    @Test func silenceThatLastsThirtySecondsIsNeverWritten() async throws {
        var rig = Rig()
        rig.tape.quiet(10)
        rig.tape.speech()
        rig.tape.quiet(35)
        rig.tape.speech()
        rig.tape.quiet(35)
        try await rig.recorder.start()
        var mostWaiting = 0
        var mostBuffered = 0
        for second in 0..<rig.tape.seconds.count {
            await rig.play(second..<(second + 1))
            mostWaiting = max(mostWaiting, await rig.recorder.waitingSeconds)
            mostBuffered = max(mostBuffered, await rig.recorder.bufferedSeconds)
        }
        #expect(
            await rig.sink.shape == [
                .conversation(Self.host(8)), .piece(0), .endPiece, .piece((44 - 8) * Self.rate), .endPiece,
            ])
        let pieces = await rig.sink.pieces
        #expect(pieces.map(\.samples) == [rig.expected(seconds: 8...12), rig.expected(seconds: 44...48)])
        #expect(mostWaiting <= ConversationCutter.pieceGap)
        #expect(mostBuffered <= ConversationCutter.pieceGap + 2)
    }

    /// Flags of 256 ms land in their own second, with one session open for ten minutes.
    @Test func flagsLandInTheRightSecondOverTenMinutes() async throws {
        var rig = Rig()
        rig.tape.quiet(10)
        for _ in 0..<30 {
            rig.tape.burst()
            rig.tape.quiet(19)
        }
        rig.tape.quiet(20)
        try await rig.recorder.start()
        let total = rig.tape.seconds.count
        await rig.play(0..<total)
        // The last burst is in second 590: its tail ends at 592 and the piece at 620.
        #expect(await rig.sink.shape == [.conversation(Self.host(8)), .piece(0), .endPiece])
        let samples = await rig.sink.pieces.first?.samples ?? []
        #expect(samples.count == (592 - 8 + 1) * Self.rate)
        #expect(samples == rig.expected(seconds: 8...592))
        #expect(await rig.eventsSoFar() == [.pieceEnded(seconds: 585)])
        #expect(await rig.detector.opened.count == 1)
    }

    /// Each burst its own piece, 40 s apart, so each begins exactly 2 s before its own second.
    @Test func everyBurstBeginsItsPieceTwoSecondsBefore() async throws {
        var rig = Rig()
        rig.tape.quiet(10)
        for _ in 0..<6 {
            rig.tape.burst(at: 12_000)
            rig.tape.quiet(39)
        }
        try await rig.recorder.start()
        await rig.play(0..<rig.tape.seconds.count)
        let pieces = await rig.sink.pieces
        // Each burst ends its second, where the windows cross into the next one.
        #expect(pieces.map(\.offset) == (0..<6).map { $0 * 40 * Self.rate })
        for (number, piece) in pieces.enumerated() {
            let second = 10 + number * 40
            #expect(piece.samples == rig.expected(seconds: (second - 2)...(second + 2)))
        }
    }

    // MARK: Conversations

    /// Task 4.2: a quiet hour between two words; no detector session stays open through it.
    @Test func anHourOfSilenceBetweenTwoWords() async throws {
        var rig = Rig()
        rig.tape.quiet(10)
        rig.tape.speech()
        rig.tape.quiet(3_600)
        rig.tape.speech()
        rig.tape.quiet(40)
        try await rig.recorder.start()
        await rig.play(0..<45)
        let afterFirst = await rig.detector.sentSamples
        #expect(await rig.detector.closed.count == 1)
        await rig.play(45..<3_610)
        #expect(await rig.detector.sentSamples == afterFirst)
        await rig.play(3_610..<rig.tape.seconds.count)
        #expect(
            await rig.sink.shape == [
                .conversation(Self.host(8)), .piece(0), .endPiece, .endConversation,
                .conversation(Self.host(3_609)), .piece(0), .endPiece,
            ])
        #expect(
            await rig.sink.pieces.map(\.samples) == [
                rig.expected(seconds: 8...12), rig.expected(seconds: 3_609...3_613),
            ])
        #expect(await rig.detector.opened.count == 2)
        #expect(await rig.detector.closed.count == 2)
        await rig.recorder.stop(at: Self.host(Double(rig.tape.seconds.count)))
        #expect(await rig.sink.shape.last == .endConversation)
    }

    @Test func twentyFiveMinutesOfSpeechIsOneConversation() async throws {
        var rig = Rig()
        rig.tape.quiet(10)
        rig.tape.speech(25 * 60)
        rig.tape.quiet(40)
        await rig.sink.setKeepsSamples(false)
        await rig.detector.setRecords(false)
        try await rig.recorder.start()
        await rig.play(0..<rig.tape.seconds.count)
        // Past 25 minutes the first quiet second ends it, without a tail.
        #expect(await rig.sink.shape == [.conversation(Self.host(8)), .piece(0), .endPiece, .endConversation])
        #expect(await rig.sink.counts == [(1_509 - 8 + 1) * Self.rate])
        #expect(await rig.eventsSoFar() == [.pieceEnded(seconds: 1_502), .conversationEnded(seconds: 1_502)])
    }

    @Test func thirtyMinutesOfSpeechIsCutThere() async throws {
        var rig = Rig()
        rig.tape.quiet(2)
        rig.tape.speech(32 * 60)
        await rig.sink.setKeepsSamples(false)
        await rig.detector.setRecords(false)
        try await rig.recorder.start()
        await rig.play(0..<rig.tape.seconds.count)
        let shape = await rig.sink.shape
        #expect(
            Array(shape.prefix(5)) == [
                .conversation(Self.host(0)), .piece(0), .endPiece, .endConversation,
                .conversation(Self.host(1_800)),
            ])
        #expect(await rig.sink.counts.first == 1_800 * Self.rate)
    }

    @Test func aHoleInTheStreamEndsTheConversation() async throws {
        var rig = Rig()
        rig.tape.quiet(10)
        rig.tape.speech(3)
        try await rig.recorder.start()
        await rig.play(0..<13)
        // The stream starts again after a hole, at a new host time.
        await rig.recorder.ingest(
            TimedChunk(samples: [Float](repeating: 0, count: Self.rate), hostTime: Self.host(100), discontinuity: true))
        await rig.recorder.settled()
        #expect(await rig.sink.shape == [.conversation(Self.host(8)), .piece(0), .endPiece, .endConversation])
        #expect(await rig.sink.pieces.first?.samples == rig.expected(seconds: 8...12))
    }

    // MARK: Muting

    @Test func aDictationIsZeroInTheSinkAndTheDetector() async throws {
        var rig = Rig()
        rig.tape.quiet(10)
        rig.tape.speech(10)
        rig.tape.quiet(40)
        try await rig.recorder.start()
        await rig.play(0..<14)
        let id = UUID()
        await rig.recorder.dictation(.keyDown(sessionID: id, uptimeNanoseconds: Self.host(14.5)), at: Self.host(14.5))
        await rig.recorder.dictation(Self.cancelled(id), at: Self.host(16.25))
        await rig.play(14..<60)
        var expected = rig.expected(seconds: 8...21)
        let zeroStart = Int(6.5 * Double(Self.rate))
        let zeroEnd = Int(8.25 * Double(Self.rate))
        for index in zeroStart..<zeroEnd { expected[index] = 0 }
        #expect(await rig.sink.pieces.first?.samples == expected)
        #expect(
            await rig.sink.shape == [.conversation(Self.host(8)), .piece(0), .dictation(zeroStart, zeroEnd), .endPiece])
        let session = await rig.detector.opened[0]
        let heard = await rig.detector.received[session] ?? []
        #expect(heard.count >= zeroEnd)
        #expect(heard[zeroStart..<zeroEnd].allSatisfy { $0 == 0 })
        #expect(heard[zeroStart - 1] != 0 || Tape.tone(8 * Self.rate + zeroStart - 1) == 0)
        #expect(heard[zeroEnd] != 0 || Tape.tone(8 * Self.rate + zeroEnd) == 0)
    }

    /// A key-down that arrives after its second was assembled still keeps that second's rest out of the sink.
    @Test func aLateKeyDownZeroesTheSecondsNotYetWritten() async throws {
        var rig = Rig()
        rig.tape.quiet(10)
        rig.tape.speech(10)
        rig.tape.quiet(40)
        try await rig.recorder.start()
        // Second 12 is in memory, its flags not all back yet.
        await rig.play(0..<13)
        let id = UUID()
        await rig.recorder.dictation(.keyDown(sessionID: id, uptimeNanoseconds: Self.host(12.5)), at: Self.host(12.5))
        await rig.recorder.dictation(Self.cancelled(id), at: Self.host(14))
        await rig.play(13..<60)
        var expected = rig.expected(seconds: 8...21)
        let zeroStart = Int(4.5 * Double(Self.rate))
        let zeroEnd = 6 * Self.rate
        for index in zeroStart..<zeroEnd { expected[index] = 0 }
        #expect(await rig.sink.pieces.first?.samples == expected)
        #expect(
            await rig.sink.shape == [.conversation(Self.host(8)), .piece(0), .dictation(zeroStart, zeroEnd), .endPiece])
    }

    @Test func rangesMerge() {
        #expect(AlwaysOnRecorder.merged([5..<9, 0..<3, 3..<4, 8..<12]) == [0..<4, 5..<12])
        #expect(AlwaysOnRecorder.merged([]) == [])
    }

    @Test func overlappingDictationsMuteUntilTheLastSettles() async throws {
        var rig = Rig()
        rig.tape.quiet(10)
        rig.tape.speech(10)
        rig.tape.quiet(40)
        try await rig.recorder.start()
        await rig.play(0..<12)
        let first = UUID()
        let second = UUID()
        await rig.recorder.dictation(.keyDown(sessionID: first, uptimeNanoseconds: Self.host(12)), at: Self.host(12))
        await rig.recorder.dictation(
            .keyDown(sessionID: second, uptimeNanoseconds: Self.host(12.5)), at: Self.host(12.5))
        await rig.recorder.dictation(Self.cancelled(first), at: Self.host(13))
        // An unknown id changes nothing.
        await rig.recorder.dictation(Self.cancelled(UUID()), at: Self.host(13))
        await rig.recorder.dictation(Self.cancelled(second), at: Self.host(14))
        await rig.play(12..<60)
        let samples = await rig.sink.pieces.first?.samples ?? []
        let start = (12 - 8) * Self.rate
        #expect(samples[start..<(start + 2 * Self.rate)].allSatisfy { $0 == 0 })
        #expect(await rig.sink.shape.contains(.dictation(start, start + 2 * Self.rate)))
    }

    /// The mute ends 100 ms plus the output latency after the stop instant (D6.9): 13.14 s with 40 ms of latency.
    @Test func halosOwnSoundIsZeroWithoutASpan() async throws {
        var rig = Rig(outputLatency: 0.04)
        rig.tape.quiet(10)
        rig.tape.speech(10)
        rig.tape.quiet(40)
        try await rig.recorder.start()
        await rig.play(0..<12)
        await rig.recorder.ownSound(playing: true, at: Self.host(12))
        await rig.recorder.ownSound(playing: true, at: Self.host(12.5))
        await rig.recorder.ownSound(playing: false, at: Self.host(13))
        await rig.play(12..<60)
        let samples = await rig.sink.pieces.first?.samples ?? []
        let start = (12 - 8) * Self.rate
        let end = start + Self.rate + 2_240
        #expect(samples[start..<end].allSatisfy { $0 == 0 })
        #expect(samples[end] == rig.tape.sample(13 * Self.rate + 2_240))
        #expect(samples[end] != 0)
        #expect(!(await rig.sink.shape.contains { if case .dictation = $0 { true } else { false } }))
    }

    // MARK: Stop

    @Test func stopWritesNothingLaterThanItsHostTime() async throws {
        var rig = Rig()
        rig.tape.quiet(10)
        rig.tape.speech(2)
        rig.tape.quiet(10)
        try await rig.recorder.start()
        await rig.play(0..<14)
        // Half of second 14 has come: 12 waits for 13's flags, and 13 is still held back.
        await rig.recorder.ingest(
            TimedChunk(samples: rig.tape.samples((14 * Self.rate)..<(14 * Self.rate + 8_000)), hostTime: Self.host(14)))
        await rig.recorder.stop(at: Self.host(13.25), signalsDelivered: true)
        let samples = await rig.sink.pieces.first?.samples ?? []
        #expect(samples.count == (13 - 8 + 1) * Self.rate)
        let cut = (13 - 8) * Self.rate + 4_000
        #expect(Array(samples.prefix(cut)) == Array(rig.expected(seconds: 8...13).prefix(cut)))
        #expect(samples[cut...].allSatisfy { $0 == 0 })
        #expect(await rig.sink.shape == [.conversation(Self.host(8)), .piece(0), .endPiece, .endConversation])
        #expect(rig.source.stops == 1)
        let counts = rig.activity.counts.withLock { $0 }
        #expect(counts.begun == 1 && counts.ended == 1)
    }

    @Test func stopDropsTheSilenceThatWaits() async throws {
        var rig = Rig()
        rig.tape.quiet(10)
        rig.tape.speech()
        rig.tape.quiet(20)
        try await rig.recorder.start()
        await rig.play(0..<31)
        await rig.recorder.stop(at: Self.host(31))
        #expect(await rig.sink.pieces.first?.samples == rig.expected(seconds: 8...12))
        #expect(await rig.sink.shape == [.conversation(Self.host(8)), .piece(0), .endPiece, .endConversation])
    }

    @Test func stopTwiceAndChunksAfterStopDoNothing() async throws {
        var rig = Rig()
        rig.tape.quiet(10)
        rig.tape.speech(3)
        try await rig.recorder.start()
        await rig.play(0..<13)
        await rig.recorder.stop(at: Self.host(13))
        let ops = await rig.sink.ops
        await rig.recorder.stop(at: Self.host(14))
        await rig.play(13..<20)
        #expect(await rig.sink.ops == ops)
        #expect(rig.source.stops == 1)
        // A stopped recorder does not start again.
        try await rig.recorder.start()
        #expect(rig.source.starts == 1)
    }

    @Test func stopBeforeStartMeansStartDoesNothing() async throws {
        let rig = Rig()
        await rig.recorder.stop(at: Self.host(0))
        try await rig.recorder.start()
        #expect(rig.source.starts == 0)
        #expect(rig.activity.counts.withLock { $0.begun } == 0)
    }

    @Test func aStopDuringStartWins() async throws {
        let rig = Rig()
        async let started: Void = rig.recorder.start()
        async let stopped: Void = rig.recorder.stop(at: Self.host(0))
        _ = try await (started, stopped)
        #expect(rig.source.starts == rig.source.stops)
        let counts = rig.activity.counts.withLock { $0 }
        #expect(counts.begun == counts.ended)
    }

    @Test func aFailedStartCanBeTriedAgain() async throws {
        let rig = Rig()
        rig.source.state.withLock { $0.startError = MicrophoneCaptureError.noInputDevice }
        await #expect(throws: MicrophoneCaptureError.self) { try await rig.recorder.start() }
        #expect(rig.activity.counts.withLock { $0.begun } == 0)
        rig.source.state.withLock { $0.startError = nil }
        try await rig.recorder.start()
        #expect(rig.source.starts == 1)
    }

    // MARK: Failures

    @Test(arguments: [FakeDetector.Mode.failFlags, .emptyFlags])
    func aDetectorFailureEndsTheConversation(_ mode: FakeDetector.Mode) async throws {
        var rig = Rig()
        rig.tape.quiet(10)
        rig.tape.speech(10)
        try await rig.recorder.start()
        // Through second 13 is released (14 is held back).
        await rig.play(0..<15)
        await rig.detector.set(mode)
        await rig.play(15..<21)
        #expect(
            await rig.eventsSoFar() == [.pieceEnded(seconds: 6), .conversationEnded(seconds: 6), .speechUnavailable])
        #expect(await rig.sink.shape == [.conversation(Self.host(8)), .piece(0), .endPiece, .endConversation])
        #expect(await rig.sink.pieces.first?.samples == rig.expected(seconds: 8...13))
        #expect(rig.source.stops == 1)
        let counts = rig.activity.counts.withLock { $0 }
        #expect(counts.ended == 1)
    }

    @Test func aDetectorThatCannotOpenReportsSpeechUnavailable() async throws {
        var rig = Rig()
        rig.tape.quiet(10)
        rig.tape.speech(3)
        try await rig.recorder.start()
        await rig.detector.set(.failOpen)
        await rig.play(0..<13)
        #expect(await rig.sink.ops.isEmpty)
        #expect(await rig.eventsSoFar() == [.speechUnavailable])
    }

    /// While the detector is held nothing here waits on it: the events are read straight from the recorder and the
    /// detector is released before any barrier, so a wrong reply limit fails instead of hanging the run.
    @Test(.timeLimit(.minutes(1))) func aReplyThatDoesNotComeForThirtySecondsEndsIt() async throws {
        var rig = Rig()
        rig.tape.quiet(10)
        rig.tape.speech(50)
        try await rig.recorder.start()
        await rig.play(0..<15)
        await rig.detector.hold()
        // The reply for second 14 is 29 s late (43 is released, 44 held back).
        await rig.play(15..<45, settle: false)
        #expect(await rig.recorder.waitingSeconds == 0)
        #expect(await rig.recorder.reported.isEmpty)
        await rig.play(45..<46, settle: false)
        let reported = await rig.recorder.reported
        await rig.detector.release()
        #expect(reported == [.pieceEnded(seconds: 6), .conversationEnded(seconds: 6), .speechUnavailable])
        await rig.recorder.settled()
        #expect(await rig.sink.shape == [.conversation(Self.host(8)), .piece(0), .endPiece, .endConversation])
        #expect(await rig.sink.pieces.first?.samples == rig.expected(seconds: 8...13))
        #expect(rig.source.stops == 1)
    }

    @Test func extraFlagsDoNotCrashOrInventSeconds() async throws {
        var rig = Rig()
        rig.tape.quiet(10)
        rig.tape.speech()
        rig.tape.quiet(40)
        try await rig.recorder.start()
        await rig.detector.set(.extraFlags)
        await rig.play(0..<51)
        let pieces = await rig.sink.pieces
        #expect(pieces.first?.offset == 0)
        #expect(pieces.allSatisfy { $0.samples.count % Self.rate == 0 })
    }

    @Test func aSinkErrorStopsRecording() async throws {
        var rig = Rig()
        rig.tape.quiet(10)
        rig.tape.speech(10)
        try await rig.recorder.start()
        await rig.sink.fail(on: "audio")
        await rig.play(0..<20)
        #expect(await rig.eventsSoFar().last == .journalFailed)
        // The ends are still tried, so the store closes what it opened.
        #expect(await rig.sink.shape == [.conversation(Self.host(8)), .piece(0), .endPiece, .endConversation])
        #expect(await rig.sink.pieces.first?.samples.isEmpty == true)
        #expect(rig.source.stops == 1)
    }

    // MARK: Chunking

    @Test(arguments: [1, 333, 4_096, 7_777, 40_000])
    func anyChunkSizeGivesTheSamePiece(_ chunk: Int) async throws {
        var rig = Rig()
        rig.tape.quiet(10)
        rig.tape.speech()
        rig.tape.quiet(35)
        try await rig.recorder.start()
        if chunk == 1 {
            // One sample at a time is slow: only the seconds around the word go that way, with the detector held so
            // no reply races the samples.
            await rig.play(0..<9)
            await rig.detector.hold()
            await rig.play(9..<12, chunk: 1, settle: false)
            await rig.detector.release()
            await rig.recorder.settled()
            await rig.play(12..<46)
        } else {
            await rig.play(0..<46, chunk: chunk)
            await rig.recorder.settled()
        }
        #expect(await rig.sink.shape == [.conversation(Self.host(8)), .piece(0), .endPiece])
        #expect(await rig.sink.pieces.first?.samples == rig.expected(seconds: 8...12))
    }

    @Test func anEmptyChunkChangesNothing() async throws {
        var rig = Rig()
        rig.tape.quiet(3)
        try await rig.recorder.start()
        await rig.recorder.ingest(TimedChunk(samples: [], hostTime: Self.host(0)))
        await rig.play(0..<3)
        #expect(await rig.sink.ops.isEmpty)
    }

    @Test func chunksFromTheSourceAreRead() async throws {
        var rig = Rig()
        rig.tape.quiet(10)
        rig.tape.speech()
        rig.tape.quiet(35)
        try await rig.recorder.start()
        let continuation = rig.source.state.withLock { $0.continuation }
        let sink = rig.sink
        let recorder = rig.recorder
        // A second at a time with a settle between: all 46 at once could run 30 s of input ahead of the detector's
        // replies under load, which the recorder takes for a lost service.
        for second in 0..<46 {
            continuation?.yield(
                TimedChunk(
                    samples: rig.tape.samples((second * Self.rate)..<((second + 1) * Self.rate)),
                    hostTime: Self.host(Double(second))))
            await recorder.settled()
        }
        // The source's chunks reach the recorder on its own task, so this polls, for as long as the load needs.
        let deadline = ContinuousClock.now + waitLimit(.seconds(20))
        var done = false
        while !done, ContinuousClock.now < deadline {
            await recorder.settled()
            done = await sink.shape.contains(.endPiece)
            if !done { try await Task.sleep(for: .milliseconds(10)) }
        }
        #expect(await sink.pieces.first?.samples == rig.expected(seconds: 8...12))
    }
}

extension AlwaysOnRecorderTests.Rig {
    /// The events the recorder reported so far, without waiting for more.
    func eventsSoFar() async -> [AlwaysOnRecorderEvent] {
        await recorder.settled()
        return await recorder.reported
    }
}
