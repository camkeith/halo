import Darwin
import Foundation
import HaloCore
import Synchronization
import Testing

@testable import HaloPlatform

/// Collects each track's journal calls.
final class CollectingSink: MeetingTrackSink {
    struct State {
        var begins: [MeetingTrack: Int] = [:]
        var samples: [MeetingTrack: [Float]] = [:]
        var finished: Set<MeetingTrack> = []
    }

    private let state = Mutex(State())

    func begin(_ track: MeetingTrack, at index: Int) async throws {
        state.withLock { $0.begins[track] = index }
    }

    func append(_ samples: [Float], to track: MeetingTrack) async throws {
        state.withLock { $0.samples[track, default: []] += samples }
    }

    func finish(_ track: MeetingTrack) async throws {
        state.withLock { _ = $0.finished.insert(track) }
    }

    var snapshot: State { state.withLock { $0 } }
}

/// A journal that opens but never takes a second, as a full or failing store would.
final class FailingSink: MeetingTrackSink {
    private let state = Mutex<[MeetingTrack]>([])

    func begin(_ track: MeetingTrack, at index: Int) async throws {}
    func append(_ samples: [Float], to track: MeetingTrack) async throws { throw CocoaError(.fileWriteOutOfSpace) }
    func finish(_ track: MeetingTrack) async throws { state.withLock { $0.append(track) } }

    /// The tracks finished, in order.
    var finished: [MeetingTrack] { state.withLock { $0 } }
}

/// Answers every Me second with one speech flag; counts the updates per track.
final class FlagCaptioner: MeetingCaptioner {
    private let indices = Mutex<[MeetingTrack: [Int]]>([:])
    let meSpeech: Bool

    init(meSpeech: Bool = false) {
        self.meSpeech = meSpeech
    }

    func update(_ track: MeetingTrack, samples: [Float], at index: Int) async -> LiveTranscriptUpdate? {
        indices.withLock { $0[track, default: []].append(index) }
        return LiveTranscriptUpdate(confirmed: [], volatile: "", speech: track == .me ? [meSpeech] : [false])
    }

    func positions(_ track: MeetingTrack) -> [Int] { indices.withLock { $0[track] ?? [] } }
    func count(_ track: MeetingTrack) -> Int { positions(track).count }
}

/// A captioner that does not answer until `release()`, as a hung speech service would.
final class HungCaptioner: MeetingCaptioner {
    private let state = Mutex((calls: 0, waiting: [CheckedContinuation<Void, Never>]()))

    func update(_ track: MeetingTrack, samples: [Float], at index: Int) async -> LiveTranscriptUpdate? {
        await withCheckedContinuation { continuation in
            state.withLock { state in
                state.calls += 1
                state.waiting.append(continuation)
            }
        }
        return nil
    }

    func release() {
        let waiting = state.withLock { state in
            defer { state.waiting = [] }
            return state.waiting
        }
        for waiter in waiting { waiter.resume() }
    }

    var count: Int { state.withLock { $0.calls } }
}

/// A Me source that yields chunks a test hands it; each `timedChunks()` is a new recording.
final class FixtureMic: MeetingMicSource {
    private struct State {
        var continuation: AsyncStream<TimedChunk>.Continuation?
        var tailOnStop: TimedChunk?
        var starts = 0
        var stops = 0
    }

    private let state = Mutex(State())

    func startInput() throws {
        state.withLock { $0.starts += 1 }
    }

    func stopInput() {
        state.withLock { state in
            state.stops += 1
            if let tail = state.tailOnStop { state.continuation?.yield(tail) }
            state.tailOnStop = nil
            state.continuation?.finish()
            state.continuation = nil
        }
    }

    func timedChunks() -> AsyncStream<TimedChunk> {
        let (stream, continuation) = AsyncStream.makeStream(of: TimedChunk.self)
        state.withLock { $0.continuation = continuation }
        return stream
    }

    func flushOnStop(_ chunk: TimedChunk) { state.withLock { $0.tailOnStop = chunk } }

    func deliver(_ chunk: TimedChunk) { state.withLock { _ = $0.continuation?.yield(chunk) } }

    /// Yields `value` in 100 ms chunks from `from` to `to` seconds after `base`.
    func deliver(_ value: Float, from: Double, to: Double, base: UInt64) {
        let continuation = state.withLock { $0.continuation }
        var second = from
        while second < to - 1e-9 {
            continuation?.yield(
                TimedChunk(
                    samples: [Float](repeating: value, count: 1_600),
                    hostTime: base + SyntheticInput.ticks(seconds: second)))
            second += 0.1
        }
    }

    var starts: Int { state.withLock { $0.starts } }
}

/// An Others source whose one recording the test sends itself.
private final class SenderSource: SystemAudioSource {
    private let sender: SystemAudioRecording.Sender

    init(_ sender: SystemAudioRecording.Sender) { self.sender = sender }

    func start() throws -> SystemAudioRecording { sender.recording }
    func stop() { sender.finish() }
}

@MainActor @Suite struct MeetingRecorderTests {
    static let appleSilicon = MachTimebase(numer: 125, denom: 3)

    private struct Rig {
        let base: UInt64
        let clock: Locked<UInt64>
        let sink = CollectingSink()
        let captioner: FlagCaptioner
        let probe: FakeProbe
        let recorder: MeetingRecorder
        let events = Locked<[MeetingRecorderEvent]>([])

        @MainActor init(
            mic: any MeetingMicSource, system: (any SystemAudioSource)?, base: UInt64, meSpeech: Bool = false,
            probeNonZero: Bool = false, candidate: Bool = true
        ) {
            self.base = base
            let clock = Locked(base)
            self.clock = clock
            captioner = FlagCaptioner(meSpeech: meSpeech)
            probe = FakeProbe(samples: probeNonZero ? [0, 0.2] : [0, 0])
            recorder = MeetingRecorder(
                MeetingRecorder.Dependencies(
                    mic: mic, sink: sink, captioner: captioner, probe: probe,
                    timebase: MeetingRecorderTests.appleSilicon,
                    now: { clock.value }, candidateRunsOutput: { candidate }),
                system: system)
            let events = events
            recorder.onEvent = { events.append($0) }
        }

        func at(_ seconds: Double) -> UInt64 { base + SyntheticInput.ticks(seconds: seconds) }

        func setNow(_ seconds: Double) { clock.set(at(seconds)) }

        /// Waits until the recorder placed `samples` on each listed track.
        @MainActor func placed(_ samples: Int, on tracks: [MeetingTrack] = [.me, .others]) async -> Bool {
            await eventually { tracks.allSatisfy { recorder.timeline.position(of: $0) >= samples } }
        }

        var gaps: [MeetingGap] {
            events.value.compactMap { event in
                if case .gap(let gap) = event { return gap }
                return nil
            }
        }
    }

    private static func base() -> UInt64 { mach_absolute_time() + SyntheticInput.ticks(seconds: 1) }

    @Test func tracksStayEqualInLengthAndAreNeverMixed() async throws {
        #expect(MachTimebase.live == Self.appleSilicon)
        let hub = HubRig(signal: { _ in 0.25 })
        let client = hub.hub.client()
        let base = Self.base()
        let system = SyntheticSystemAudio(startHostTime: base)
        let rig = Rig(mic: client, system: system, base: base)
        try rig.recorder.start()
        await hub.step(282, hostTimes: HubRig.times(from: base))
        system.step(30)
        #expect(await rig.placed(48_000))
        rig.setNow(3)
        rig.recorder.process(through: rig.at(3))
        await rig.recorder.stop()

        let state = rig.sink.snapshot
        let me = try #require(state.samples[.me])
        let others = try #require(state.samples[.others])
        #expect(me.count == 48_000)
        #expect(others.count == me.count)
        #expect(state.begins == [.me: 0, .others: 0])
        #expect(state.finished == [.me, .others])
        // Others is the tap's fixture exactly; Me is the microphone's level, never the tone.
        #expect(others == SyntheticSystemAudio.tone + SyntheticSystemAudio.tone + SyntheticSystemAudio.tone)
        #expect(me[1_000...].allSatisfy { abs($0 - 0.25) < 0.01 })
        #expect(rig.recorder.level > MicrophoneCapture.floor)
    }

    @Test func aDictationMutesOnlyTheMeTrack() async throws {
        let base = Self.base()
        let mic = FixtureMic()
        let system = SyntheticSystemAudio(startHostTime: base)
        let rig = Rig(mic: mic, system: system, base: base)
        try rig.recorder.start()
        mic.deliver(0.5, from: 0, to: 20, base: base)
        system.step(200)
        #expect(await rig.placed(320_000))
        // keyDown arrives in uptime nanoseconds; settle is when the signal arrives.
        let keyDown = Self.appleSilicon.nanoseconds(rig.at(10))
        let id = UUID()
        rig.recorder.dictation(.keyDown(sessionID: id, uptimeNanoseconds: keyDown))
        rig.setNow(14)
        rig.recorder.dictation(
            .settled(sessionID: id, outcome: .cancelled, endToInsertMilliseconds: nil, engine: nil, cleanupModel: nil))
        rig.setNow(20)
        rig.recorder.process(through: rig.at(20))
        await rig.recorder.stop()

        let state = rig.sink.snapshot
        let me = try #require(state.samples[.me])
        let others = try #require(state.samples[.others])
        #expect(me.count == 320_000)
        let firstZero = try #require(me.firstIndex(of: 0))
        #expect(abs(firstZero - 160_000) <= 1)
        let lastZero = try #require(me.lastIndex(of: 0))
        #expect(abs(lastZero + 1 - 224_000) <= 1)
        #expect(me[firstZero...lastZero].allSatisfy { $0 == 0 })
        #expect(me[..<firstZero].allSatisfy { $0 == 0.5 })
        #expect(me[(lastZero + 1)...].allSatisfy { $0 == 0.5 })
        #expect(others == Array(repeating: SyntheticSystemAudio.tone, count: 20).flatMap { $0 })
        let gap = try #require(rig.gaps.first { $0.reason == .dictation })
        #expect(gap.track == .me)
        #expect(abs(gap.start - 160_000) <= 1)
        #expect(abs(gap.end - 224_000) <= 1)
    }

    @Test func pauseAndResumeAddPausedSpans() async throws {
        let base = Self.base()
        let mic = FixtureMic()
        let system = SyntheticSystemAudio(startHostTime: base)
        let rig = Rig(mic: mic, system: system, base: base)
        try rig.recorder.start()
        mic.deliver(0.5, from: 0, to: 5, base: base)
        system.step(50)
        #expect(await rig.placed(80_000))
        rig.setNow(5)
        rig.recorder.process(through: rig.at(5))
        rig.recorder.pause()
        #expect(!system.isRunning)
        system.step(30)
        rig.setNow(8)
        try rig.recorder.resume()
        #expect(system.isRunning)
        #expect(mic.starts == 2)
        mic.deliver(0.5, from: 8, to: 10, base: base)
        system.step(20)
        #expect(await rig.placed(160_000))
        rig.setNow(10)
        rig.recorder.process(through: rig.at(10))
        await rig.recorder.stop()

        let state = rig.sink.snapshot
        let me = try #require(state.samples[.me])
        #expect(me.count == 160_000)
        #expect(state.samples[.others]?.count == 160_000)
        #expect(me[80_000..<128_000].allSatisfy { $0 == 0 })
        #expect(me[128_000...].allSatisfy { $0 == 0.5 })
        let paused = rig.gaps.filter { $0.reason == .paused }
        #expect(Set(paused.map(\.track)) == [.me, .others])
        #expect(paused.allSatisfy { $0.start == 80_000 && $0.end == 128_000 })
    }

    enum TailDelivery: CaseIterable { case beforePause, whilePaused, afterResume }

    @Test(arguments: TailDelivery.allCases)
    func pauseDropsTheMicTailAtTheSampleBoundary(delivery: TailDelivery) async throws {
        let base = Self.base()
        let mic = FixtureMic()
        let system = SyntheticSystemAudio(startHostTime: base)
        let rig = Rig(mic: mic, system: system, base: base)
        try rig.recorder.start()
        mic.deliver(0.5, from: 0, to: 5, base: base)
        system.step(50)
        try #require(await rig.placed(80_000))

        // A timed reader can finish with its queued partial chunk. The first half precedes the pause.
        let beforePause = [Float](repeating: 0.375, count: 800)
        let privateTail = [Float](repeating: -0.875, count: 800)
        let tail = TimedChunk(samples: beforePause + privateTail, hostTime: rig.at(5))
        if delivery == .beforePause {
            mic.deliver(tail)
            try #require(await rig.placed(81_600, on: [.me]))
        } else {
            mic.flushOnStop(tail)
        }
        rig.setNow(5.05)
        rig.recorder.pause()
        if delivery == .whilePaused {
            try #require(await rig.placed(80_800, on: [.me]))
        }

        system.step(30)
        rig.setNow(8)
        try rig.recorder.resume()
        if delivery == .afterResume { rig.recorder.process(through: rig.at(8)) }
        mic.deliver(0.25, from: 8, to: 10, base: base)
        system.step(20)
        try #require(await rig.placed(160_000))
        rig.setNow(10)
        rig.recorder.process(through: rig.at(10))
        await rig.recorder.stop()

        let me = try #require(rig.sink.snapshot.samples[.me])
        let others = try #require(rig.sink.snapshot.samples[.others])
        try #require(me.count == 160_000 && others.count == 160_000)
        #expect(me[..<80_000].allSatisfy { $0 == 0.5 })
        #expect(me[80_000..<80_800].allSatisfy { $0 == 0.375 }, "The valid pre-pause microphone tail was discarded")
        #expect(me[80_800..<128_000].allSatisfy { $0 == 0 }, "Paused journal contains microphone samples")
        #expect(me[128_000...].allSatisfy { $0 == 0.25 })
        #expect(Array(others[..<80_000]) == Array(repeating: SyntheticSystemAudio.tone, count: 5).flatMap { $0 })
        #expect(others[80_000..<128_000].allSatisfy { $0 == 0 })
        #expect(Array(others[128_000...]) == SyntheticSystemAudio.tone + SyntheticSystemAudio.tone)
        #expect(
            rig.gaps.filter { $0.track == .me && $0.reason == .paused } == [
                MeetingGap(track: .me, start: 80_800, end: 128_000, reason: .paused)
            ])
    }

    @Test func stoppingWhilePausedKeepsOnlyTheValidMicTail() async throws {
        let base = Self.base()
        let mic = FixtureMic()
        let rig = Rig(mic: mic, system: nil, base: base)
        try rig.recorder.start()
        let valid = [Float](repeating: 0.375, count: 800)
        let privateTail = [Float](repeating: -0.875, count: 800)
        mic.flushOnStop(TimedChunk(samples: valid + privateTail, hostTime: base))
        rig.setNow(0.05)
        rig.recorder.pause()
        await rig.recorder.stop()

        let me = try #require(rig.sink.snapshot.samples[.me])
        try #require(me.count == 16_000)
        #expect(me[..<800].allSatisfy { $0 == 0.375 })
        #expect(me[800...].allSatisfy { $0 == 0 })
    }

    @Test(arguments: [false, true])
    func rapidResumeKeepsTheQueuedCallTailBeforePause(crossesResume: Bool) async throws {
        let base = Self.base()
        let mic = FixtureMic()
        let chunkSize = crossesResume ? 1_600 : 800
        let fixture =
            [Float](repeating: 0.5, count: 80_000) + [Float](repeating: 0.375, count: 800)
            + [Float](repeating: -0.875, count: chunkSize - 800) + [Float](repeating: 0.75, count: 80_000 - chunkSize)
        let system = SyntheticSystemAudio(fixture: fixture, startHostTime: base, chunkSize: chunkSize)
        let rig = Rig(mic: mic, system: system, base: base)
        try rig.recorder.start()
        mic.deliver(0.5, from: 0, to: 5, base: base)
        system.step(80_000 / chunkSize)
        try #require(await rig.placed(80_000))

        // Keep the last pre-pause system chunk queued until after both commands return.
        system.step()
        rig.setNow(5.05)
        rig.recorder.pause()
        if !crossesResume { system.step(59) }
        let resumeSample = crossesResume ? 81_200 : 128_000
        let freshStart = system.position
        rig.setNow(Double(resumeSample) / 16_000)
        try rig.recorder.resume()
        mic.deliver(0.25, from: Double(freshStart) / 16_000, to: 10, base: base)
        system.step((160_000 - freshStart) / chunkSize)
        try #require(await rig.placed(160_000))
        rig.setNow(10)
        rig.recorder.process(through: rig.at(10))
        await rig.recorder.stop()

        let others = try #require(rig.sink.snapshot.samples[.others])
        try #require(others.count == 160_000)
        #expect(others[80_000..<80_800].allSatisfy { $0 == 0.375 }, "The queued call tail was replaced with silence")
        #expect(others[80_800..<freshStart].allSatisfy { $0 == 0 })
        #expect(others[freshStart...].allSatisfy { $0 == 0.75 })
        #expect(rig.gaps.contains(MeetingGap(track: .others, start: 80_800, end: resumeSample, reason: .paused)))
    }

    @Test func aQueuedFailureCannotStopTheResumedCallTap() async throws {
        let base = Self.base()
        let mic = FixtureMic()
        let system = SyntheticSystemAudio(startHostTime: base)
        let rig = Rig(mic: mic, system: system, base: base)
        try rig.recorder.start()
        system.step(10)
        try #require(await rig.placed(16_000, on: [.others]))

        system.post(.unavailable)
        rig.setNow(1)
        rig.recorder.pause()
        system.step(10)
        rig.setNow(2)
        try rig.recorder.resume()
        try #require(await rig.placed(32_000, on: [.me]))
        system.step(10)
        let placed = await eventually {
            rig.recorder.timeline.position(of: .others) >= 48_000 || rig.events.value.contains(.othersUnavailable)
        }
        try #require(placed)
        #expect(rig.recorder.timeline.position(of: .others) == 48_000)
        #expect(rig.recorder.othersRecording)
        #expect(!rig.events.value.contains(.othersUnavailable))
        // The identical event from the current capture still ends the Others track.
        system.post(.unavailable)
        try #require(await eventually { rig.events.value.contains(.othersUnavailable) })
        #expect(!rig.recorder.othersRecording)
        rig.setNow(3)
        await rig.recorder.stop()
    }

    @Test(arguments: [false, true])
    func aFailedTapRestartCanResumeWithOneSource(replaceSource: Bool) async throws {
        let base = Self.base()
        let mic = FixtureMic()
        let first = SyntheticSystemAudio(startHostTime: base)
        let rig = Rig(mic: mic, system: first, base: base)
        try rig.recorder.start()
        mic.deliver(0.5, from: 0, to: 1, base: base)
        first.step(10)
        try #require(await rig.placed(16_000))

        rig.setNow(1)
        rig.recorder.pause()
        first.step(10)
        first.failNextStart(with: CocoaError(.featureUnsupported))
        rig.setNow(2)
        try rig.recorder.resume()
        #expect(!rig.recorder.othersRecording)
        #expect(first.startRequests == 2)
        rig.recorder.pause()

        let next = replaceSource ? SyntheticSystemAudio(startHostTime: base) : first
        next.step(replaceSource ? 30 : 10)
        if replaceSource { rig.recorder.startOthers(next) }
        let priorAttempts = next.startRequests
        rig.setNow(3)
        try rig.recorder.resume()
        #expect(next.startRequests == priorAttempts + 1, "A resumed tap must install exactly one consumer")
        #expect(rig.recorder.othersRecording)
        mic.deliver(0.25, from: 3, to: 4, base: base)
        next.step(10)
        try #require(await rig.placed(64_000))
        rig.setNow(4)
        await rig.recorder.stop()

        let others = try #require(rig.sink.snapshot.samples[.others])
        try #require(others.count == 64_000)
        #expect(Array(others[48_000...]) == SyntheticSystemAudio.tone)
    }

    @Test func losingTheOthersTrackKeepsMeRecording() async throws {
        let base = Self.base()
        let mic = FixtureMic()
        let system = SyntheticSystemAudio(startHostTime: base)
        let rig = Rig(mic: mic, system: system, base: base)
        try rig.recorder.start()
        mic.deliver(0.5, from: 0, to: 5, base: base)
        system.step(50)
        #expect(await rig.placed(80_000))
        rig.setNow(5)
        system.post(.unavailable)
        #expect(await eventually { rig.events.value.contains(.othersUnavailable) })
        #expect(!rig.recorder.othersRecording)
        mic.deliver(0.5, from: 5, to: 8, base: base)
        #expect(await rig.placed(128_000, on: [.me]))
        rig.setNow(8)
        rig.recorder.process(through: rig.at(8))
        await rig.recorder.stop()

        let state = rig.sink.snapshot
        let me = try #require(state.samples[.me])
        #expect(me.count == 128_000)
        #expect(me.allSatisfy { $0 == 0.5 })
        #expect(state.samples[.others]?.count == 128_000)
        #expect(rig.gaps.contains(MeetingGap(track: .others, start: 80_000, end: 128_000, reason: .othersUnavailable)))
    }

    enum Hole: CaseIterable {
        case none, clockDrift, lostMoment, idleTap, tooLate, rebuilt, stalled, rebuiltThenIdle, lostAndBack
    }

    /// Where the call may have spoken unheard (add-notch-meetings D13), over 20 s of a call. The seconds already saved
    /// as silence count when the tap was broken, and not when it was idle because nothing played.
    @Test(arguments: Hole.allCases) func theRecorderSaysWhereTheCallIsMissing(hole: Hole) async throws {
        let base = Self.base()
        let mic = FixtureMic()
        let system = SystemAudioRecording.Sender()
        let source = SenderSource(system)
        let rig = Rig(mic: mic, system: source, base: base)
        try rig.recorder.start()
        func sample(_ second: Double) -> Int { Int((second * 16_000).rounded()) }
        /// The call plays from `start` to `end`.
        func play(_ start: Double, _ end: Double, on sender: SystemAudioRecording.Sender) async {
            sender.chunks.yield(
                TimedChunk(
                    samples: [Float](repeating: 0.1, count: sample(end) - sample(start)), hostTime: rig.at(start),
                    discontinuity: true))
            #expect(await rig.placed(sample(end), on: [.others]))
        }
        /// The app saves every second up to `second`.
        func save(_ second: Double) {
            rig.setNow(second)
            rig.recorder.process(through: rig.at(second))
        }
        func post(_ event: SystemAudioEvent, on sender: SystemAudioRecording.Sender, at second: Double) async {
            rig.setNow(second)
            let before = rig.events.value.count
            sender.events.yield(event)
            #expect(await eventually { rig.events.value.count > before })
        }
        await play(0, 8, on: system)
        var missing: [Range<Double>] = []
        switch hole {
        case .none: await play(8, 9, on: system)
        case .clockDrift: await play(8.015, 9, on: system)
        case .lostMoment:
            await play(8.025, 9, on: system)
            missing = [8..<8.025]
        case .idleTap:
            save(15)
            await play(15.25, 16, on: system)
            missing = [15..<15.25]
        case .tooLate:
            // The app saved up to 9 s before the audio of 8 to 9.5 s arrived.
            save(9)
            await play(8, 9.5, on: system)
            missing = [8..<9]
        case .rebuilt:
            await post(.rebuilt(.output), on: system, at: 8.5)
            save(9)
            await play(9.5, 10, on: system)
            missing = [8..<8.5, 8.5..<9.5]
        case .stalled:
            save(11)
            await post(.rebuilt(.stalled), on: system, at: 12)
            save(12)
            await play(12.5, 13, on: system)
            missing = [8..<12, 12..<12.5]
        case .rebuiltThenIdle:
            // The tap was idle for a minute before the change, so only what a stall can hide counts.
            save(68)
            await post(.rebuilt(.output), on: system, at: 68)
            save(70)
            await play(70.5, 71, on: system)
            missing = [63..<68, 70..<70.5]
        case .lostAndBack:
            save(11)
            await post(.unavailable, on: system, at: 12)
            #expect(!rig.recorder.othersRecording)
            save(14)
            let again = SystemAudioRecording.Sender()
            rig.recorder.startOthers(SenderSource(again))
            save(15)
            await play(15.5, 16, on: again)
            missing = [8..<12, 12..<14, 14..<15.5]
        }
        #expect(
            rig.events.value.compactMap { if case .othersMissing(let range) = $0 { range } else { nil } }
                == missing.map { sample($0.lowerBound)..<sample($0.upperBound) })
        await rig.recorder.stop()
    }

    @Test func othersStartedLateHaveAnUnavailableSpanBeforeThem() async throws {
        let base = Self.base()
        let mic = FixtureMic()
        let rig = Rig(mic: mic, system: nil, base: base)
        try rig.recorder.start()
        mic.deliver(0.5, from: 0, to: 40, base: base)
        #expect(await rig.placed(640_000, on: [.me]))
        rig.setNow(40)
        rig.recorder.process(through: rig.at(40))
        let system = SyntheticSystemAudio(startHostTime: base)
        system.step(400)
        rig.recorder.startOthers(system)
        mic.deliver(0.5, from: 40, to: 42, base: base)
        system.step(20)
        #expect(await rig.placed(672_000))
        rig.setNow(42)
        rig.recorder.process(through: rig.at(42))
        await rig.recorder.stop()

        let state = rig.sink.snapshot
        #expect(state.begins == [.me: 0, .others: 640_000])
        #expect(state.samples[.me]?.count == 672_000)
        #expect(state.samples[.others] == SyntheticSystemAudio.tone + SyntheticSystemAudio.tone)
        #expect(rig.gaps == [MeetingGap(track: .others, start: 0, end: 640_000, reason: .othersUnavailable)])
    }

    @Test func othersAllowedWhilePausedStartAtResume() async throws {
        let base = Self.base()
        let mic = FixtureMic()
        let rig = Rig(mic: mic, system: nil, base: base)
        try rig.recorder.start()
        mic.deliver(0.5, from: 0, to: 5, base: base)
        #expect(await rig.placed(80_000, on: [.me]))
        rig.setNow(5)
        rig.recorder.pause()
        let system = SyntheticSystemAudio(startHostTime: base)
        system.step(80)
        rig.recorder.startOthers(system)
        #expect(!system.isRunning)
        #expect(system.starts == 0)
        #expect(!rig.recorder.othersRecording)
        rig.setNow(8)
        try rig.recorder.resume()
        #expect(system.isRunning)
        #expect(rig.recorder.othersRecording)
        #expect(system.starts == 1)
        mic.deliver(0.5, from: 8, to: 10, base: base)
        system.step(20)
        #expect(await rig.placed(160_000))
        rig.setNow(10)
        rig.recorder.process(through: rig.at(10))
        await rig.recorder.stop()

        let state = rig.sink.snapshot
        let begin = try #require(state.begins[.others])
        #expect(begin == 80_000)
        #expect(state.finished.contains(.others))
        let others = try #require(state.samples[.others])
        try #require(others.count == 80_000)
        #expect(others[..<48_000].allSatisfy { $0 == 0 })
        #expect(Array(others[48_000...]) == SyntheticSystemAudio.tone + SyntheticSystemAudio.tone)
        #expect(rig.captioner.positions(.others).first == begin)
        #expect(rig.gaps.allSatisfy { !($0.track == .others && $0.reason == .paused) })
    }

    @Test func returningToInPersonWhilePausedCancelsThePendingTap() async throws {
        let base = Self.base()
        let mic = FixtureMic()
        let rig = Rig(mic: mic, system: nil, base: base)
        let system = SyntheticSystemAudio(startHostTime: base)

        try rig.recorder.start()
        rig.recorder.pause()
        rig.recorder.startOthers(system)
        rig.recorder.stopOthers()
        try rig.recorder.resume()
        #expect(system.starts == 0)
        #expect(!rig.recorder.othersRecording)

        mic.deliver(0.5, from: 0, to: 1, base: base)
        #expect(await rig.placed(16_000, on: [.me]))
        rig.setNow(1)
        await rig.recorder.stop()
        #expect(rig.sink.snapshot.begins == [.me: 0])
        #expect(rig.captioner.count(.others) == 0)
    }

    @Test func aJournalThatStopsTakingSecondsIsReportedOnce() async throws {
        let base = Self.base()
        let mic = FixtureMic()
        let clock = Locked(base)
        let events = Locked<[MeetingRecorderEvent]>([])
        let sink = FailingSink()
        let recorder = MeetingRecorder(
            MeetingRecorder.Dependencies(
                mic: mic, sink: sink, captioner: FlagCaptioner(), probe: FakeProbe(samples: [0, 0]),
                timebase: Self.appleSilicon, now: { clock.value }, candidateRunsOutput: { false }),
            system: nil)
        recorder.onEvent = { events.append($0) }
        try recorder.start()
        mic.deliver(0.5, from: 0, to: 3, base: base)
        #expect(await eventually { recorder.timeline.position(of: .me) >= 48_000 })
        for second in 1...3 {
            clock.set(base + SyntheticInput.ticks(seconds: Double(second)))
            recorder.process(through: clock.value)
        }
        #expect(await eventually { events.value.contains(.journalFailed(.me)) })
        await recorder.stop()
        #expect(events.value.filter { $0 == .journalFailed(.me) }.count == 1)
        // The failed journal is still finished once, so the store keeps its complete frames at once (D6).
        #expect(sink.finished == [.me])
    }

    /// D6: the journal never waits for live captions. With a captioner that never answers, every second still
    /// reaches the sink, and the stop finishes the journal and returns after the bounded caption wait.
    @Test func aHungCaptionerNeverHoldsTheJournalOrTheStop() async throws {
        let base = Self.base()
        let mic = FixtureMic()
        let clock = Locked(base)
        let sink = CollectingSink()
        let captioner = HungCaptioner()
        let recorder = MeetingRecorder(
            MeetingRecorder.Dependencies(
                mic: mic, sink: sink, captioner: captioner, probe: FakeProbe(samples: [0, 0]),
                timebase: Self.appleSilicon, now: { clock.value }, candidateRunsOutput: { false }),
            system: nil)
        try recorder.start()
        mic.deliver(0.5, from: 0, to: 3, base: base)
        #expect(await eventually { recorder.timeline.position(of: .me) >= 48_000 })
        for second in 1...3 {
            clock.set(base + SyntheticInput.ticks(seconds: Double(second)))
            recorder.process(through: clock.value)
        }
        #expect(await eventually { sink.snapshot.samples[.me]?.count == 48_000 })
        #expect(await eventually { captioner.count == 1 })
        let started = ContinuousClock.now
        await recorder.stop()
        #expect(sink.snapshot.finished == [.me])
        #expect(started.duration(to: .now) < MeetingRecorder.captionDrainLimit + .seconds(2))
        captioner.release()
    }

    @Test func inPersonCreatesNoSystemSource() async throws {
        let base = Self.base()
        let mic = FixtureMic()
        let rig = Rig(mic: mic, system: nil, base: base)
        try rig.recorder.start()
        mic.deliver(0.5, from: 0, to: 2, base: base)
        #expect(await rig.placed(32_000, on: [.me]))
        rig.setNow(2)
        rig.recorder.process(through: rig.at(2))
        await rig.recorder.stop()

        let state = rig.sink.snapshot
        #expect(state.begins == [.me: 0])
        #expect(state.samples[.others] == nil)
        #expect(rig.events.value.allSatisfy { if case .captions(.me, _) = $0 { true } else { false } })
    }

    /// Feeds one second at a time and waits for its caption, so the Me speech flags reach the zeros rule.
    private func zeros(_ rig: Rig, mic: FixtureMic, system: SyntheticSystemAudio, seconds: Int) async {
        for second in 1...seconds {
            mic.deliver(0.5, from: Double(second - 1), to: Double(second), base: rig.base)
            system.deliverZeros(seconds: 1)
            _ = await rig.placed(second * 16_000)
            rig.setNow(Double(second))
            rig.recorder.process(through: rig.at(Double(second)))
            _ = await eventually { rig.captioner.count(.me) >= second && rig.captioner.count(.others) >= second }
        }
    }

    @Test func sixtySecondsOfZerosRunTheProbeOnceAndReportNotGranted() async throws {
        let base = Self.base()
        let mic = FixtureMic()
        let system = SyntheticSystemAudio(startHostTime: base)
        let rig = Rig(mic: mic, system: system, base: base, meSpeech: true)
        try rig.recorder.start()
        await zeros(rig, mic: mic, system: system, seconds: 70)
        #expect(await eventually { rig.events.value.contains(.othersSilent) })
        await rig.recorder.stop()
        #expect(rig.probe.runCount == 1)
        #expect(rig.events.value.filter { $0 == .othersSilent }.count == 1)
    }

    @Test func aGrantedProbeReportsNothing() async throws {
        let base = Self.base()
        let mic = FixtureMic()
        let system = SyntheticSystemAudio(startHostTime: base)
        let rig = Rig(mic: mic, system: system, base: base, meSpeech: true, probeNonZero: true)
        try rig.recorder.start()
        await zeros(rig, mic: mic, system: system, seconds: 62)
        #expect(await eventually { rig.probe.runCount == 1 })
        await rig.recorder.stop()
        #expect(!rig.events.value.contains(.othersSilent))
    }

    @Test func thirtySecondsOfZerosRunNoProbe() async throws {
        let base = Self.base()
        let mic = FixtureMic()
        let system = SyntheticSystemAudio(startHostTime: base)
        let rig = Rig(mic: mic, system: system, base: base, meSpeech: true)
        try rig.recorder.start()
        await zeros(rig, mic: mic, system: system, seconds: 30)
        await rig.recorder.stop()
        #expect(rig.probe.runCount == 0)
        #expect(!rig.events.value.contains(.othersSilent))
    }
}
