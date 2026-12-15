import FluidAudio
import Foundation
import HaloCore

/// A session that can return word times (add-transcript-player D4). Only a `history` session that asked for
/// `wordTimes` is one; dictation and always-on sessions never are, so their path and reply do not change.
public protocol WordTimedSession: TranscriptionSession {
    /// The recognized words with their times in the recording. `isCancelled` is checked between windows (Parakeet) or
    /// as results arrive (Apple); a cancelled pass throws `WordTimingCancelled` and returns no words.
    func finishWithWords(isCancelled: @escaping @Sendable () -> Bool) async throws -> (
        text: String, words: [TranscriptWord]
    )
}

/// Thrown when the app cancelled a timing pass (`cancelSession`) or its task was cancelled.
public struct WordTimingCancelled: Error, Equatable {
    public init() {}
}

/// The Parakeet timing pass: the recording in windows of at most 15 s overlapping by 1 s (`TimingWindows`), each one
/// batch decode on a fresh decoder state as its own `historyPass` job, so a dictation final waits for at most the one
/// window in flight. Word times come from FluidAudio's token timings (`buildWordTimings`), offset by the window start.
/// Never the sliding window, never CTC boosting, never cleanup.
enum WordTimingPass {
    static func run(
        samples: [Float], runner: any ParakeetRunner, scheduler: AneScheduler, engine: SpeechEngineID,
        language: DictationLanguage, isCancelled: @escaping @Sendable () -> Bool
    ) async throws -> [TranscriptWord] {
        var results: [(window: TimingWindows.Window, words: [TranscriptWord])] = []
        let rate = Double(SpeechAudioFormat.sampleRate)
        for window in TimingWindows.plan(sampleCount: samples.count) {
            if isCancelled() || Task.isCancelled { throw WordTimingCancelled() }
            var chunk = Array(samples[window.start..<window.end])
            if window.padding > 0 { chunk.append(contentsOf: repeatElement(0, count: window.padding)) }
            let offset = Double(window.start) / rate
            let limit = Double(window.end) / rate
            let words = try await scheduler.run(.historyPass, engine: engine) { [chunk] in
                let pass = try await runner.transcribe(chunk, language: language)
                return Self.words(from: pass.tokenTimings, offsetSeconds: offset, limitSeconds: limit)
            }
            results.append((window, words))
        }
        if isCancelled() || Task.isCancelled { throw WordTimingCancelled() }
        return TimingWindows.stitch(results)
    }

    /// Token timings to words in recording milliseconds; a word in the padding is clipped to the window's end.
    static func words(from timings: [TokenTiming], offsetSeconds: Double, limitSeconds: Double) -> [TranscriptWord] {
        buildWordTimings(from: timings).compactMap { word in
            let start = offsetSeconds + word.startTime
            guard start < limitSeconds else { return nil }
            let end = min(offsetSeconds + word.endTime, limitSeconds)
            return TranscriptWord(
                text: word.word, startMilliseconds: Int((start * 1_000).rounded()),
                endMilliseconds: Int((max(end, start) * 1_000).rounded()))
        }
    }
}

/// A `history` session that asked for word times on a Parakeet engine: buffers the whole recording (no promotion to
/// the sliding window) and runs `WordTimingPass` at finish.
actor TimedHistorySession: WordTimedSession {
    private let runner: any ParakeetRunner
    private let scheduler: AneScheduler
    private let engine: SpeechEngineID
    private let language: DictationLanguage
    private var buffer: [Float] = []

    init(runner: any ParakeetRunner, scheduler: AneScheduler, engine: SpeechEngineID, language: DictationLanguage) {
        self.runner = runner
        self.scheduler = scheduler
        self.engine = engine
        self.language = language
    }

    func append(_ samples: [Float]) async {
        buffer.append(contentsOf: samples)
    }

    /// No speech time: a timing pass reports words, not speech time (add-speech-timing applies to dictation passes).
    func finish() async throws -> (
        text: String, mode: TranscriptionMode, boost: BoostOutcome?, speechMilliseconds: Int?
    ) {
        let (text, _) = try await finishWithWords(isCancelled: { false })
        return (text, .batch, nil, nil)
    }

    func finishWithWords(isCancelled: @escaping @Sendable () -> Bool) async throws -> (
        text: String, words: [TranscriptWord]
    ) {
        let samples = buffer
        buffer = []
        let words = try await WordTimingPass.run(
            samples: samples, runner: runner, scheduler: scheduler, engine: engine, language: language,
            isCancelled: isCancelled)
        return (words.map(\.text).joined(separator: " "), words)
    }

    func cancel() async {
        buffer = []
    }
}

/// The timing pass's one log line: the engine, milliseconds and a code; never the text, a word count or a length
/// (CLAUDE.md section 8).
public enum WordTimingLogLine {
    public static func line(engine: SpeechEngineID, milliseconds: Int, failure: String?) -> String {
        if let failure { return "history timing engine=\(engine.rawValue) ms=\(milliseconds) ok=0 reason=\(failure)" }
        return "history timing engine=\(engine.rawValue) ms=\(milliseconds) ok=1"
    }
}

/// The Apple timing cap (add-transcript-player D4): Apple's word ranges are contiguous and absorb pauses, so a word
/// longer than 1.2 s keeps only its last 1.2 s. A heuristic, taken only by Japanese, Chinese or a Mac without Parakeet.
public enum AppleWordTiming {
    public static let maxWordMilliseconds = 1_200

    public static func capped(_ words: [TranscriptWord]) -> [TranscriptWord] {
        words.map { word in
            var word = word
            if word.endMilliseconds - word.startMilliseconds > maxWordMilliseconds {
                word.startMilliseconds = word.endMilliseconds - maxWordMilliseconds
            }
            return word
        }
    }
}
