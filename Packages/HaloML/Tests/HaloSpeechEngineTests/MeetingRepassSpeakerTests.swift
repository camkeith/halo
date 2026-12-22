import Foundation
import HaloCore
import Synchronization
import Testing

@testable import HaloSpeechEngine

/// The final pass with speaker separation (add-meeting-speakers D3, D4, task 1.6), with fake decoders and a fake
/// separator.
@Suite(.timeLimit(.minutes(1))) struct MeetingRepassSpeakerTests {
    static let second = SpeechAudioFormat.sampleRate

    /// "Hi there. I agree with that. Yes." over 6 s, decoded as one piece.
    static let words = [
        TimedWord(text: "Hi", startMilliseconds: 0, endMilliseconds: 300),
        TimedWord(text: "there.", startMilliseconds: 400, endMilliseconds: 800),
        TimedWord(text: "I", startMilliseconds: 1_000, endMilliseconds: 1_200),
        TimedWord(text: "agree", startMilliseconds: 1_300, endMilliseconds: 1_600),
        TimedWord(text: "with", startMilliseconds: 1_700, endMilliseconds: 1_900),
        TimedWord(text: "that.", startMilliseconds: 2_000, endMilliseconds: 2_400),
        TimedWord(text: "Yes.", startMilliseconds: 5_000, endMilliseconds: 5_400),
    ]

    /// Speaker ids as FluidAudio numbers them: 2 never speaks during a word, 0 says "Yes.", 1 the rest.
    static let turns = [
        SpeakerTurn(speaker: 2, start: 2_600, end: 2_900),
        SpeakerTurn(speaker: 1, start: 0, end: 2_500),
        SpeakerTurn(speaker: 0, start: 4_900, end: 5_600),
    ]

    static func separation(
        _ fake: FakeSeparation?, gate: SeparationGate = SeparationGate(openSessions: { 0 })
    ) -> MeetingRepass.Separation {
        MeetingRepass.Separation(load: { fake }, gate: gate)
    }

    static func repass(
        _ runner: FakeRunner, separation: MeetingRepass.Separation?, limit: Int = MeetingRepass.separationLimitSamples,
        gated: [MeetingTimeRange] = [], voice: FakeVoice? = nil
    ) async -> MeetingRepass {
        var gate: VoiceGate?
        if let voice { gate = VoiceGate(stream: await voice.makeStream()) }
        return MeetingRepass(
            decoder: .parakeet(runner), scheduler: AneScheduler(), engine: .ultra, language: .en, echo: nil,
            voice: gate, gatedRanges: gated, echoNotRemoved: false, separation: separation, separationLimit: limit)
    }

    static let audio = [Float](repeating: 0.25, count: 6 * second)

    @Test func withoutASeparatorTheTranscriptHasNoSpeakers() async throws {
        let runner = FakeRunner(words: { call, _ in call == 0 ? Self.words : [] })
        let session = await Self.repass(runner, separation: nil)
        await MeetingRepassTests.feed(session, Self.audio)
        let transcript = try MeetingRepassTests.transcript(await session.finish())
        #expect(transcript.speakers == nil)
        #expect(transcript.segments.map(\.text) == ["Hi there.", "I agree with that.", "Yes."])
        #expect(transcript.segments.allSatisfy { $0.speaker == nil })
        #expect(await session.keptSampleCount == 0)
    }

    @Test func aSeparatorSplitsAndNumbersSpeakersByFirstSegment() async throws {
        let runner = FakeRunner(words: { call, _ in call == 0 ? Self.words : [] })
        let fake = FakeSeparation { _ in Self.turns }
        let session = await Self.repass(runner, separation: Self.separation(fake))
        await MeetingRepassTests.feed(session, Self.audio)
        let transcript = try MeetingRepassTests.transcript(await session.finish())
        #expect(transcript.segments.map(\.text) == ["Hi there.", "I agree with that.", "Yes."])
        #expect(transcript.segments.map(\.speaker) == [0, 0, 1])
        // Renumbered by first segment (FluidAudio's 1 is first), speech time from the turns; 2 owns no word.
        #expect(
            transcript.speakers == [
                SeparatedSpeaker(speechMilliseconds: 2_500), SeparatedSpeaker(speechMilliseconds: 700),
            ])
        #expect(fake.calls.withLock { $0.sampleCounts } == [Self.audio.count])
        #expect(await session.keptSampleCount == 0)
    }

    @Test func theSeparatorSeesTheAudioAsSixteenBitSamples() async throws {
        let seen = Mutex<[Int16]>([])
        let fake = FakeSeparation { samples in
            seen.withLock { $0 = samples }
            return []
        }
        let runner = FakeRunner(words: { _, _ in [] })
        let session = await Self.repass(runner, separation: Self.separation(fake))
        await MeetingRepassTests.feed(session, [0.25, -1, 2, -3, .nan, 0] + [Float](repeating: 0, count: 10))
        let transcript = try MeetingRepassTests.transcript(await session.finish())
        #expect(seen.withLock { Array($0.prefix(6)) } == [8_192, -32_767, 32_767, -32_767, 32_767, 0])
        #expect(transcript.speakers == [])
        #expect(transcript.segments.isEmpty)
    }

    @Test func aFailingSeparatorGivesThePlainTranscript() async throws {
        let runner = FakeRunner(words: { call, _ in call == 0 ? Self.words : [] })
        let fake = FakeSeparation { _ in throw FakeError() }
        let session = await Self.repass(runner, separation: Self.separation(fake))
        await MeetingRepassTests.feed(session, Self.audio)
        let transcript = try MeetingRepassTests.transcript(await session.finish())
        #expect(transcript.speakers == nil)
        #expect(transcript.segments.map(\.text) == ["Hi there.", "I agree with that.", "Yes."])
        #expect(transcript.segments.allSatisfy { $0.speaker == nil })
    }

    /// When separation cannot run, the transcript is exactly the one the pass writes without it: cut block by block,
    /// so a line that runs on into the next block is not joined to it there.
    @Test func aFailedSeparationWritesTheUnseparatedCut() async throws {
        let words: @Sendable (Int, [Float]) -> [TimedWord] = { call, _ in
            call % 2 == 0
                ? [TimedWord(text: "so on.", startMilliseconds: 100, endMilliseconds: 600)]
                : [TimedWord(text: "and", startMilliseconds: 10_000, endMilliseconds: 10_400)]
        }
        let samples = MeetingRepassTests.audio(seconds: 75, silences: MeetingRepassTests.silences)
        let plain = await Self.repass(FakeRunner(words: words), separation: nil)
        await MeetingRepassTests.feed(plain, samples)
        let expected = try MeetingRepassTests.transcript(await plain.finish()).segments
        let failing = await Self.repass(
            FakeRunner(words: words), separation: Self.separation(FakeSeparation { _ in throw FakeError() }))
        await MeetingRepassTests.feed(failing, samples)
        let transcript = try MeetingRepassTests.transcript(await failing.finish())
        #expect(transcript.speakers == nil)
        #expect(transcript.segments == expected)
        #expect(expected.map(\.text).contains("and"))
    }

    @Test func aMissingModelGivesThePlainTranscript() async throws {
        let runner = FakeRunner(words: { call, _ in call == 0 ? Self.words : [] })
        let session = await Self.repass(runner, separation: Self.separation(nil))
        await MeetingRepassTests.feed(session, Self.audio)
        let transcript = try MeetingRepassTests.transcript(await session.finish())
        #expect(transcript.speakers == nil)
        #expect(transcript.segments.count == 3)
    }

    @Test func overTheLimitTheAudioIsDroppedAndNothingSeparates() async throws {
        let runner = FakeRunner(words: { call, _ in call == 0 ? Self.words : [] })
        let fake = FakeSeparation { _ in Self.turns }
        let session = await Self.repass(runner, separation: Self.separation(fake), limit: 5 * Self.second)
        await MeetingRepassTests.feed(session, Self.audio)
        #expect(await session.keptSampleCount == 0)
        let transcript = try MeetingRepassTests.transcript(await session.finish())
        #expect(transcript.speakers == nil)
        #expect(transcript.segments.map(\.text) == ["Hi there.", "I agree with that.", "Yes."])
        #expect(fake.calls.withLock { $0.sampleCounts }.isEmpty)
    }

    /// The model load gives way to an open dictation or live meeting, and to the second after it closed (D3).
    @Test func theModelLoadWaitsWhileASessionIsOpen() async throws {
        let runner = FakeRunner(words: { call, _ in call == 0 ? Self.words : [] })
        let fake = FakeSeparation { _ in Self.turns }
        let clock = SpeakerSeparatorTests.ManualClock()
        let open = Mutex(1)
        let loads = Mutex(0)
        let gate = SeparationGate(
            openSessions: { open.withLock { $0 } }, now: { clock.now },
            sleep: { _ in Issue.record("blocked a thread") },
            pause: { duration in
                clock.advance(duration)
                try await Task.sleep(for: .milliseconds(1))
            })
        let separation = MeetingRepass.Separation(
            load: {
                loads.withLock { $0 += 1 }
                return fake
            }, gate: gate)
        let session = await Self.repass(runner, separation: separation)
        await MeetingRepassTests.feed(session, Self.audio)
        let finishing = Task { await session.finish() }
        await eventually("the load is waiting") { gate.pausedMilliseconds >= 200 }
        #expect(loads.withLock { $0 } == 0)
        open.withLock { $0 = 0 }
        let closedAt = clock.now
        let transcript = try MeetingRepassTests.transcript(await finishing.value)
        #expect(loads.withLock { $0 } == 1)
        #expect(clock.now - closedAt >= .seconds(1) - SeparationGate.step)
        #expect(transcript.segments.map(\.speaker) == [0, 0, 1])
    }

    @Test func aCancelWhileTheLoadWaitsEndsThePassWithoutLoading() async throws {
        let runner = FakeRunner(words: { call, _ in call == 0 ? Self.words : [] })
        let loads = Mutex(0)
        let gate = SeparationGate(openSessions: { 1 }, pause: { _ in try await Task.sleep(for: .milliseconds(1)) })
        let separation = MeetingRepass.Separation(
            load: {
                loads.withLock { $0 += 1 }
                return FakeSeparation()
            }, gate: gate)
        let session = await Self.repass(runner, separation: separation)
        await MeetingRepassTests.feed(session, Self.audio)
        let finishing = Task { await session.finish() }
        await eventually("the load is waiting") { gate.pausedMilliseconds > 0 }
        await session.cancel()
        guard case .failed(let failure) = await finishing.value else {
            Issue.record("a cancelled finish did not fail")
            return
        }
        #expect(failure.error == .sessionNotFound)
        #expect(loads.withLock { $0 } == 0)
        #expect(await session.keptSampleCount == 0)
    }

    @Test func aCancelDuringFinishStopsTheSeparatorAndFreesTheAudio() async throws {
        let runner = FakeRunner(words: { call, _ in call == 0 ? Self.words : [] })
        let fake = FakeSeparation(waitsForCancel: true)
        let session = await Self.repass(runner, separation: Self.separation(fake))
        await MeetingRepassTests.feed(session, Self.audio)
        let finishing = Task { await session.finish() }
        await eventually("the separator is running") { !fake.calls.withLock { $0.sampleCounts.isEmpty } }
        await session.cancel()
        guard case .failed(let failure) = await finishing.value else {
            Issue.record("a cancelled finish did not fail")
            return
        }
        #expect(failure.error == .sessionNotFound)
        #expect(fake.calls.withLock { $0.sawCancel && $0.ended })
        #expect(await session.keptSampleCount == 0)
    }

    @Test func aGatedSegmentStaysGatedWhenSplitBySpeaker() async throws {
        let runner = FakeRunner(words: { call, _ in call == 0 ? Self.words : [] })
        let fake = FakeSeparation { _ in Self.turns }
        let session = await Self.repass(
            runner, separation: Self.separation(fake),
            gated: [MeetingTimeRange(startMilliseconds: 0, endMilliseconds: 3_000)], voice: FakeVoice())
        await MeetingRepassTests.feed(session, Self.audio)
        let transcript = try MeetingRepassTests.transcript(await session.finish())
        #expect(transcript.segments.map(\.gated) == [true, true, false])
        #expect(transcript.segments.map(\.speaker) == [0, 0, 1])
    }

    /// Japanese and Chinese decode with Apple; with separation, Apple gives word times (and Japanese joins them without
    /// spaces). Untimed full stops join the word before them. When it gives no times, leaves a letter untimed or its
    /// timed finish fails, the block is one span with all of Apple's text and no speaker.
    @Test(arguments: TimedAppleBackend.Mode.allCases) func appleDecodesWithWordTimesWhenSeparating(
        mode: TimedAppleBackend.Mode
    ) async throws {
        let apple = TimedAppleBackend(mode: mode)
        let fake = FakeSeparation { _ in
            [SpeakerTurn(speaker: 0, start: 0, end: 900), SpeakerTurn(speaker: 1, start: 1_000, end: 2_000)]
        }
        let session = MeetingRepass(
            decoder: .apple(apple), scheduler: AneScheduler(), engine: .appleSpeech, language: .ja, echo: nil,
            voice: nil, gatedRanges: [], echoNotRemoved: false, separation: Self.separation(fake))
        await MeetingRepassTests.feed(session, [Float](repeating: 0.25, count: 2 * Self.second))
        let transcript = try MeetingRepassTests.transcript(await session.finish())
        switch mode {
        case .timed, .partial:
            #expect(transcript.segments.map(\.text) == ["こんにちは。", "はい。"])
            #expect(transcript.segments.map(\.speaker) == [0, 1])
            #expect(transcript.speakers?.count == 2)
        case .letters:
            // Apple's own text, every character of it, rather than only the timed runs.
            #expect(transcript.segments.map(\.text) == ["こんにちは。はい。"])
            #expect(transcript.segments.map(\.speaker) == [nil])
            #expect(transcript.speakers == [])
        case .none, .finishFails:
            #expect(transcript.segments.map(\.text) == ["apple text"])
            #expect(transcript.segments.map(\.speaker) == [nil])
            #expect(transcript.speakers == [])
        }
    }

    /// Untimed punctuation joins the timed word beside it: closing marks the word before, opening marks the word
    /// after; an untimed letter, digit or reordering is no join.
    @Test func untimedPunctuationJoinsItsNeighbour() {
        func words(_ texts: String...) -> [TimedWord] {
            texts.enumerated().map {
                TimedWord(text: $1, startMilliseconds: $0 * 100, endMilliseconds: $0 * 100 + 50)
            }
        }
        func join(_ words: [TimedWord], _ text: String) -> [String]? {
            MeetingRepass.joiningUntimed(words, text)?.map(\.text)
        }
        #expect(join(words("こんにちは", "はい"), "こんにちは。はい。") == ["こんにちは。", "はい。"])
        #expect(join(words("こんにちは", "。"), "こんにちは。\n") == ["こんにちは", "。"])
        #expect(join(words("こんにちは"), "「こんにちは」") == ["「こんにちは」"])
        #expect(join(words("Hi", "Jon"), "Hi, Jon!") == ["Hi,", "Jon!"])
        #expect(join(words("Hi", "there."), "Hi there.") == ["Hi", "there."])
        #expect(join(words("こんにちは"), "こんにちは。はい。") == nil)
        #expect(join(words("Hi"), "Hi 2") == nil)
        #expect(join(words("there", "Hi"), "Hi there") == nil)
        #expect(join([], " ") == [])
        #expect(join([], "。") == nil)
        // Opening marks join the word after, so a turn that starts at the next word takes its bracket or quote.
        #expect(join(words("Hi", "Jon"), "Hi (Jon)") == ["Hi", "(Jon)"])
        #expect(join(words("Hi", "Jon"), "Hi(Jon)") == ["Hi", "(Jon)"])
        #expect(join(words("はい", "こんにちは"), "はい「こんにちは」") == ["はい", "「こんにちは」"])
        #expect(join(words("Hi", "Jon"), "Hi, \"Jon\"") == ["Hi,", "\"Jon\""])
        #expect(join(words("Hi", "Jon"), "Hi, \u{201C}Jon\u{201D}") == ["Hi,", "\u{201C}Jon\u{201D}"])
        #expect(join(words("said", "go", "Then"), "said \"go.\" Then") == ["said", "\"go.\"", "Then"])
        #expect(join(words("a", "b"), "a, (b") == ["a,", "(b"])
        // French spacing: a mark with spaces on both sides, or a closing one, stays with the word before.
        #expect(
            join(words("dit", "bonjour", "Jon"), "dit \u{00AB} bonjour \u{00BB} Jon")
                == ["dit", "\u{00AB}bonjour\u{00BB}", "Jon"])
        #expect(join(words("Bonjour", "Jon"), "Bonjour ! Jon") == ["Bonjour!", "Jon"])
        #expect(join(words("bonjour", "Jon"), "bonjour \u{00BB}. Jon") == ["bonjour\u{00BB}.", "Jon"])
        #expect(MeetingRepass.joiningUntimed(words("Hi"), "Hi.")?.first?.startMilliseconds == 0)
        // The notes chore: a run of marks between whitespace is decided whole, by its spacing first.
        #expect(join(words("Quoi", "Non"), "Quoi ?! Non") == ["Quoi?!", "Non"])
        #expect(join(words("Bon", "alors"), "Bon ... alors") == ["Bon...", "alors"])
        #expect(join(words("Wait", "what"), "Wait -- what") == ["Wait--", "what"])
        #expect(
            join(words("sagte", "Hallo", "und"), "sagte \u{201E}Hallo\u{201C} und")
                == ["sagte", "\u{201E}Hallo\u{201C}", "und"])
        #expect(
            join(words("sagte", "Hej", "och"), "sagte \u{00BB}Hej\u{00AB} och") == [
                "sagte", "\u{00BB}Hej\u{00AB}", "och",
            ])
        #expect(
            join(words("\u{4ED6}\u{8BF4}", "\u{597D}"), "\u{4ED6}\u{8BF4}\u{FF1A}\u{201C}\u{597D}\u{201D}") == [
                "\u{4ED6}\u{8BF4}\u{FF1A}", "\u{201C}\u{597D}\u{201D}",
            ])
    }
}

/// An Apple backend whose timed sessions return two Japanese sentences with every character timed, leave the full
/// stops untimed, leave a word untimed, fail to finish, or that has no timed session.
final class TimedAppleBackend: SpeechRecognizerBackend {
    enum Mode: CaseIterable, Sendable {
        case timed, partial, letters, finishFails, none
    }

    let mode: Mode

    init(mode: Mode) {
        self.mode = mode
    }

    func installedLanguages() async -> Set<DictationLanguage> { [.ja] }

    func makeSession(language: DictationLanguage) async throws -> any TranscriptionSession {
        FakeAppleSession(language: language)
    }

    func makeTimedSession(language: DictationLanguage) async throws -> any WordTimedSession {
        guard mode != .none else { throw SpeechServiceError.noEngine(language) }
        return Session(mode: mode)
    }

    final class Session: WordTimedSession {
        let mode: Mode

        init(mode: Mode) {
            self.mode = mode
        }

        func append(_ samples: [Float]) async {}
        func finish() async throws -> (
            text: String, mode: TranscriptionMode, boost: BoostOutcome?, speechMilliseconds: Int?
        ) { ("", .batch, nil, nil) }
        func cancel() async {}
        func finishWithWords(isCancelled: @escaping @Sendable () -> Bool) async throws -> (
            text: String, words: [TranscriptWord]
        ) {
            if mode == .finishFails { throw SpeechServiceError.noEngine(.ja) }
            let words = [
                TranscriptWord(text: "こんにちは", startMilliseconds: 0, endMilliseconds: 500),
                TranscriptWord(text: "。", startMilliseconds: 500, endMilliseconds: 600),
                TranscriptWord(text: "はい", startMilliseconds: 1_100, endMilliseconds: 1_500),
                TranscriptWord(text: "。", startMilliseconds: 1_500, endMilliseconds: 1_600),
            ]
            switch mode {
            case .partial: return ("こんにちは。はい。", words.filter { $0.text != "。" })
            case .letters: return ("こんにちは。はい。", words.filter { $0.text != "はい" })
            default: return ("こんにちは。はい。", words)
            }
        }
    }
}
