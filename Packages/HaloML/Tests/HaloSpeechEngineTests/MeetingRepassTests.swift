import Foundation
import HaloCore
import Synchronization
import Testing

@testable import HaloSpeechEngine

/// The post-meeting pass with fake decoders (add-meeting-capture D11): piece and block boundaries, timeline offsets,
/// gating, Apple routing and failure.
@Suite(.timeLimit(.minutes(1))) struct MeetingRepassTests {
    static let second = SpeechAudioFormat.sampleRate

    /// A tone-like signal with 300 ms of silence centered on each of `silences` (seconds).
    static func audio(seconds: Double, silences: [Double]) -> [Float] {
        let count = Int(seconds * Double(second))
        let quiet = silences.map { Int(($0 - 0.15) * Double(second))..<Int(($0 + 0.15) * Double(second)) }
        return (0..<count).map { index in
            quiet.contains { $0.contains(index) } ? 0 : 0.3 + 0.2 * Float(sin(Double(index) * 0.05))
        }
    }

    static func repass(
        _ runner: FakeRunner, gated: [MeetingTimeRange] = [], voice: FakeVoice? = nil
    ) async -> MeetingRepass {
        var gate: VoiceGate?
        if let voice { gate = VoiceGate(stream: await voice.makeStream()) }
        return MeetingRepass(
            decoder: .parakeet(runner), scheduler: AneScheduler(), engine: .ultra, language: .en, echo: nil,
            voice: gate, gatedRanges: gated, echoNotRemoved: false)
    }

    static func feed(_ session: some MeetingSessionHandling, _ samples: [Float]) async {
        var start = 0
        while start < samples.count {
            let end = min(start + second, samples.count)
            _ = await session.append(Array(samples[start..<end]))
            start = end
        }
    }

    static func transcript(_ outcome: MeetingTranscriptOutcome) throws -> MeetingTranscript {
        guard case .transcribed(let transcript) = outcome else { throw FakeError() }
        return transcript
    }

    static let silences = [13.5, 27, 40.5, 54, 67.5]

    @Test func blockBoundaries() {
        let samples = Self.audio(seconds: 75, silences: Self.silences)
        let plan = MeetingRepass.plan(samples)
        let pieceEnds = plan.flatMap { $0 }
        #expect(plan.map(\.count) == [2, 2, 2])
        #expect(pieceEnds.last == samples.count)
        var start = 0
        for end in pieceEnds {
            #expect(end - start <= MeetingRepass.pieceSamples)
            start = end
        }
        start = 0
        for end in MeetingRepass.blockEnds(samples) {
            #expect(end - start <= 30 * Self.second)
            start = end
        }
        for (end, silence) in zip(pieceEnds.dropLast(), Self.silences) {
            #expect(abs(Double(end) / Double(Self.second) - silence) < 0.15, "piece ends at \(end)")
            #expect(samples[end] == 0)
        }
        #expect(MeetingRepass.blockEnds(samples).count == 3)
    }

    @Test func piecesEndWithinTheLastFourSecondsOfSteadyAudio() {
        let samples = [Float](repeating: 0.5, count: 70 * Self.second)
        let plan = MeetingRepass.plan(samples)
        // A tie picks the earliest quiet window: 11 s plus half of 200 ms, so a block of two is 22.2 s.
        #expect(plan.first == [11 * Self.second + Self.second / 10, 22 * Self.second + Self.second / 5])
        #expect(plan.allSatisfy { $0.count <= 2 })
    }

    /// While the track is open, a block waits until its second piece's end is known: a rest of 15 s or less could
    /// still move it.
    @Test func aBlockWaitsForItsSecondPiecesEnd() {
        let samples = Self.audio(seconds: 28, silences: [13.5])
        #expect(MeetingRepass.nextBlock(samples[...], final: false) == nil)
        // The earliest all-silent 200 ms window of the silence at 13.35 to 13.65 s starts at 13.35 s: its middle is 13.45 s.
        #expect(MeetingRepass.nextBlock(samples[...], final: true) == [215_200, 232_800])
        let longer = Self.audio(seconds: 32, silences: [13.5, 27])
        #expect(MeetingRepass.nextBlock(longer[...], final: false) == [215_200, 216_000])
        #expect(MeetingRepass.nextBlock(Array(longer.prefix(10 * Self.second))[...], final: false) == nil)
        #expect(MeetingRepass.nextBlock([Float]()[...], final: true) == nil)
    }

    @Test func eachPieceRunsInsideARepassJobWithTimesOnTheTrack() async throws {
        let runner = FakeRunner(words: { call, _ in
            [TimedWord(text: "piece\(call).", startMilliseconds: 1_000, endMilliseconds: 1_500)]
        })
        let samples = Self.audio(seconds: 75, silences: Self.silences)
        let session = await Self.repass(runner)
        await Self.feed(session, samples)
        let transcript = try Self.transcript(await session.finish())
        let starts = MeetingRepass.plan(samples).flatMap { $0 }.dropLast().map { $0 * 1_000 / Self.second }
        #expect(transcript.segments.map(\.startMilliseconds) == [1_000] + starts.map { $0 + 1_000 })
        #expect(transcript.segments.map(\.text) == (0..<6).map { "piece\($0)." })
        #expect(transcript.segments.allSatisfy { !$0.gated })
        #expect(transcript.audioMilliseconds == 75_000)
        let calls = runner.calls.withLock { $0 }
        #expect(calls.wordJobs == [AneJobKind?](repeating: .meetingRepass, count: 6))
        #expect(calls.wordInputs.flatMap { $0 } == samples)
        #expect(calls.wordInputs.allSatisfy { $0.count <= MeetingRepass.pieceSamples })
    }

    final class Flag: Sendable {
        let value = Mutex(false)
    }

    /// One scheduler job per block: both pieces of a block run inside the job it started, and the next block is a new
    /// job, so the P3 gate (a dictation or a live meeting opening) holds it until the gate clears.
    @Test func aBlocksTwoPiecesShareOneJobAndTheNextBlockWaitsForTheGate() async throws {
        let gate = Gate()
        let blocked = Flag()
        let scheduler = AneScheduler(postJobsBlocked: { blocked.value.withLock { $0 } })
        let runner = FakeRunner(transcribeGate: gate)
        let samples = Self.audio(seconds: 75, silences: Self.silences)
        let session = MeetingRepass(
            decoder: .parakeet(runner), scheduler: scheduler, engine: .ultra, language: .en, echo: nil, voice: nil,
            gatedRanges: [], echoNotRemoved: false)
        let feeding = Task { await Self.feed(session, samples) }
        await eventually("the first piece is decoding") { runner.calls.withLock { $0.wordInputs.count } == 1 }
        blocked.value.withLock { $0 = true }
        gate.open()
        await eventually("the second piece ran in the same job") {
            runner.calls.withLock { $0.wordInputs.count } == 2
        }
        try await Task.sleep(for: .milliseconds(100))
        #expect(runner.calls.withLock { $0.wordInputs.count } == 2)
        blocked.value.withLock { $0 = false }
        await scheduler.dispatchIfIdle()
        await feeding.value
        _ = await session.finish()
        #expect(runner.calls.withLock { $0.wordInputs.count } == 6)
    }

    @Test func aGatedBlockKeepsOnlySpeechWindowsAndMarksItsSegments() async throws {
        let runner = FakeRunner(words: { _, _ in
            [TimedWord(text: "word.", startMilliseconds: 1_000, endMilliseconds: 1_500)]
        })
        // Speech (0.5) for even seconds, leakage (0.1) for odd ones; gating on for the first 20 s only.
        let samples = (0..<(40 * Self.second)).map { ($0 / Self.second).isMultiple(of: 2) ? Float(0.5) : 0.1 }
        let session = await Self.repass(
            runner, gated: [MeetingTimeRange(startMilliseconds: 0, endMilliseconds: 20_000)], voice: FakeVoice())
        await Self.feed(session, samples)
        let transcript = try Self.transcript(await session.finish())
        #expect(transcript.segments.count == runner.calls.withLock { $0.wordInputs.count })
        #expect(transcript.segments.contains { $0.gated } && transcript.segments.contains { !$0.gated })
        #expect(transcript.segments.allSatisfy { $0.gated == ($0.startMilliseconds < 20_000) })
        let decoded = runner.calls.withLock { $0.wordInputs }.flatMap { $0 }
        #expect(decoded.count == samples.count)
        // Inside the gated span no leakage window survives; after it, every sample is untouched.
        let gatedEnd = 20 * Self.second
        for start in stride(from: 0, to: gatedEnd - 4_096, by: 4_096) where samples[start] == 0.1 {
            #expect(decoded[start..<start + 4_096].allSatisfy { $0 == 0 })
        }
        let tail = (gatedEnd / 4_096 + 1) * 4_096
        #expect(Array(decoded[tail...]) == Array(samples[tail...]))
    }

    @Test(arguments: [true, false], [true, false])
    func anIncompleteRepassWindowIsGatedOnlyWhenItOverlapsTheRange(overlaps: Bool, speech: Bool) async throws {
        let runner = FakeRunner()
        let voice = FakeVoice()
        // The tail covers [256, 320) ms. A range in detector padding alone must not gate it.
        let range = MeetingTimeRange(startMilliseconds: overlaps ? 319 : 320, endMilliseconds: 500)
        let session = await Self.repass(runner, gated: [range], voice: voice)
        let full = [Float](repeating: 0.5, count: VoiceGate.windowSamples)
        let tail = [Float](repeating: speech ? 0.5 : 0.1, count: 1_024)
        await Self.feed(session, full + tail)
        let transcript = try Self.transcript(await session.finish())
        let inputs = runner.calls.withLock { $0.wordInputs }
        #expect(inputs == [full + (overlaps && !speech ? [Float](repeating: 0, count: tail.count) : tail)])
        #expect(transcript.audioMilliseconds == 320)
        #expect(voice.counts.withLock { $0.windows } == (overlaps ? 1 : 0))
    }

    @Test func aFailingDecoderReportsWhereItStopped() async throws {
        // Call 2 is the first piece of the second block.
        let runner = FakeRunner(words: { call, _ in
            if call == 2 { throw FakeError() }
            return [TimedWord(text: "fine.", startMilliseconds: 0, endMilliseconds: 500)]
        })
        let samples = Self.audio(seconds: 75, silences: Self.silences)
        let session = await Self.repass(runner)
        await Self.feed(session, samples)
        guard case .failed(let failure) = await session.finish() else {
            Issue.record("the pass did not fail")
            return
        }
        let firstEnd = try #require(MeetingRepass.blockEnds(samples).first)
        #expect(failure.stoppedMilliseconds == firstEnd * 1_000 / Self.second)
        #expect(runner.calls.withLock { $0.wordInputs.count } == 3)
    }

    @Test func japaneseRoutesToTheAppleEngine() async throws {
        let store = try FakeStore()
        defer { store.remove() }
        let runner = FakeRunner()
        let engine = try await MeetingSessionTests.engine(store: store, runner: runner, apple: [.ja])
        let request = SpeechSessionRequest(sessionID: UUID(), language: .ja, kind: .meetingRepass, track: .others)
        guard case .success((let id, let session)) = await engine.beginMeetingSession(request) else {
            Issue.record("the Japanese repass did not open")
            return
        }
        #expect(id == .appleSpeech)
        await Self.feed(session, [Float](repeating: 0.5, count: 40 * Self.second))
        let transcript = try Self.transcript(await session.finish())
        #expect(transcript.engine == .appleSpeech)
        #expect(transcript.segments.map(\.text) == ["apple text", "apple text"])
        #expect(transcript.segments.first?.startMilliseconds == 0)
        #expect(runner.calls.withLock { $0.wordInputs.isEmpty })
    }
}
