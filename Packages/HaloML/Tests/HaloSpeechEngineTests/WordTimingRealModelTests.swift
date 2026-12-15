import Foundation
import HaloCore
import Testing

@testable import HaloSpeechEngine

/// The finished word timing pass on the installed Parakeet Ultra (add-transcript-player A9.3). Opt-in only:
/// `TEST_RUNNER_HALO_MODEL_TESTS=1 make test`. About 60 s of `say` audio is made in a temporary directory that is
/// deleted at once; nothing is written to the repository or the store. Prints the pass time and the coverage.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["HALO_MODEL_TESTS"] == "1"), .serialized)
struct WordTimingRealModelTests {
    static let script = """
        Good morning everyone. This is the weekly update for the harbor project, and I want to keep it short. \
        The design review moved to Tuesday afternoon, so please bring the new drawings and the cost sheet. \
        Maria finished the survey of the north pier, and the results look better than we expected. \
        The concrete is in good shape, but two of the railings need to be replaced before the summer. \
        Daniel is talking to the supplier about the steel, and he will send a quote by the end of the week. \
        On the software side, the booking page is almost ready. We still have to test it on older phones, \
        and the payment screen needs a clearer message when a card is declined. \
        Finally, please remember that the office is closed on Friday for the holiday. \
        If anything urgent comes up, call me on my mobile, and I will answer as soon as I can. \
        Thank you all, and have a good week.
        """

    @Test func aMinuteOfSpeechIsTimedInUnderASecondWithNinetyPercentCoverage() async throws {
        let runner = try RealModelTests.runner(await RealModelTests.ultra.value, .ultra)
        let samples = try RealModelTests().speech(Self.script)
        let seconds = Double(samples.count) / Double(SpeechAudioFormat.sampleRate)
        #expect(seconds > 45)

        let batch = try await runner.transcribe(samples, language: .en)
        let clock = ContinuousClock()
        let start = clock.now
        let words = try await WordTimingPass.run(
            samples: samples, runner: runner, scheduler: AneScheduler(), engine: .ultra, language: .en,
            isCancelled: { false })
        let elapsed = clock.now - start
        let milliseconds =
            Double(elapsed.components.seconds) * 1_000
            + Double(elapsed.components.attoseconds) / 1e15
        let timeline = WordTimeline(shownText: batch.text, words: words, language: .en)
        let scripted = WordTimeline(shownText: Self.script, words: words, language: .en)
        print(
            "WordTimingRealModelTests: audio=\(Int(seconds)) s pass=\(Int(milliseconds)) ms words=\(words.count) "
                + "coverageBatch=\(timeline.coverage) coverageScript=\(scripted.coverage)")
        #expect(milliseconds < 1_000)
        #expect(timeline.coverage >= 0.9)
        #expect(zip(words, words.dropFirst()).allSatisfy { $0.startMilliseconds <= $1.startMilliseconds })
        #expect((words.last?.endMilliseconds ?? 0) <= Int(seconds * 1_000) + 1)
    }
}
