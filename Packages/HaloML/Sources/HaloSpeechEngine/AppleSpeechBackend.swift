import AVFoundation
import Foundation
import HaloCore
import Speech
import os

/// Apple `SpeechTranscriber`, the zero-download fallback (add-speech-service D8). It serves only locales whose asset
/// is already installed and never requests a download or a reservation.
public final class AppleSpeechBackend: SpeechRecognizerBackend {
    private static let reservationsLogged = OSAllocatedUnfairLock(initialState: false)

    public init() {}

    /// Each language whose one Apple locale (D4) is in `SpeechTranscriber.installedLocales`, compared as BCP 47.
    public func installedLanguages() async -> Set<DictationLanguage> {
        let firstCall = Self.reservationsLogged.withLock { logged in
            defer { logged = true }
            return !logged
        }
        if firstCall {
            // Whether the app's reservations reach this process (D8, open question 4). Identifiers only.
            let reserved = await AssetInventory.reservedLocales.map { $0.identifier(.bcp47) }.joined(separator: ",")
            HaloLog.speech.notice("apple reservedLocales=\(reserved, privacy: .public)")
        }
        let installed = Set(await SpeechTranscriber.installedLocales.map { $0.identifier(.bcp47) })
        return Set(
            DictationLanguage.allCases.filter { language in
                SpeechRouting.appleLocaleIdentifier(for: language).map {
                    installed.contains(Locale(identifier: $0).identifier(.bcp47))
                } ?? false
            })
    }

    public func makeSession(language: DictationLanguage) async throws -> any TranscriptionSession {
        try await session(language: language, timed: false)
    }

    /// The same session with `.audioTimeRange` on every result run (add-transcript-player D4).
    public func makeTimedSession(language: DictationLanguage) async throws -> any WordTimedSession {
        try await session(language: language, timed: true)
    }

    private func session(language: DictationLanguage, timed: Bool) async throws -> AppleSpeechSession {
        guard let identifier = SpeechRouting.appleLocaleIdentifier(for: language) else {
            throw SpeechServiceError.noEngine(language)
        }
        let locale = Locale(identifier: identifier)
        let transcriber =
            timed
            ? SpeechTranscriber(
                locale: locale, transcriptionOptions: [], reportingOptions: [], attributeOptions: [.audioTimeRange])
            : SpeechTranscriber(locale: locale, preset: .transcription)
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else {
            throw SpeechServiceError.engineFailed(description: "no audio format for \(identifier)")
        }
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        let (stream, input) = AsyncStream<AnalyzerInput>.makeStream()
        try await analyzer.start(inputSequence: stream)
        let results = Task {
            var segments: [AppleSpeechSession.Segment] = []
            for try await result in transcriber.results where result.isFinal {
                segments.append(
                    AppleSpeechSession.Segment(
                        text: String(result.text.characters), words: timed ? Self.words(in: result.text) : []))
            }
            return segments
        }
        return try AppleSpeechSession(analyzer: analyzer, input: input, results: results, format: format)
    }

    /// Each run that carries an audio time range, as one timed word.
    static func words(in text: AttributedString) -> [TranscriptWord] {
        text.runs[\.audioTimeRange].compactMap { range, run -> TranscriptWord? in
            guard let timeRange = range else { return nil }
            let word = String(text[run].characters).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !word.isEmpty, timeRange.start.isNumeric, timeRange.end.isNumeric else { return nil }
            return TranscriptWord(
                text: word, startMilliseconds: Int((timeRange.start.seconds * 1_000).rounded()),
                endMilliseconds: Int((timeRange.end.seconds * 1_000).rounded()))
        }
    }
}

/// One `SpeechAnalyzer` run: 16 kHz Float32 chunks converted to the analyzer's format, at most 1 s per buffer (one
/// large buffer silently lost text, 09).
actor AppleSpeechSession: WordTimedSession {
    /// One final result: its text and, for a timed session, its words.
    struct Segment: Sendable {
        var text: String
        var words: [TranscriptWord]
    }

    private let analyzer: SpeechAnalyzer
    private let input: AsyncStream<AnalyzerInput>.Continuation
    private let results: Task<[Segment], any Error>
    private let sourceFormat: AVAudioFormat
    private let converter: AVAudioConverter

    init(
        analyzer: SpeechAnalyzer, input: AsyncStream<AnalyzerInput>.Continuation, results: Task<[Segment], any Error>,
        format: AVAudioFormat
    ) throws {
        guard
            let sourceFormat = AVAudioFormat(
                commonFormat: .pcmFormatFloat32, sampleRate: Double(SpeechAudioFormat.sampleRate), channels: 1,
                interleaved: false),
            let converter = AVAudioConverter(from: sourceFormat, to: format)
        else { throw SpeechServiceError.engineFailed(description: "no converter to the analyzer's audio format") }
        self.analyzer = analyzer
        self.input = input
        self.results = results
        self.sourceFormat = sourceFormat
        self.converter = converter
    }

    func append(_ samples: [Float]) async {
        var start = 0
        while start < samples.count {
            let end = min(start + SpeechAudioFormat.sampleRate, samples.count)
            if let buffer = convert(samples[start..<end]) { input.yield(AnalyzerInput(buffer: buffer)) }
            start = end
        }
    }

    /// No speech time: Apple's word ranges absorb pauses, so the 1 s bridge cannot apply (add-speech-timing D4).
    func finish() async throws -> (
        text: String, mode: TranscriptionMode, boost: BoostOutcome?, speechMilliseconds: Int?
    ) {
        let segments = try await finalSegments()
        return (Self.text(of: segments), .batch, nil, nil)
    }

    /// The timed finish: words capped to their last 1.2 s (`AppleWordTiming`). Apple's model runs out of process and
    /// never takes the Parakeet slot; a cancellation is checked as results arrive and ends the analyzer.
    func finishWithWords(isCancelled: @escaping @Sendable () -> Bool) async throws -> (
        text: String, words: [TranscriptWord]
    ) {
        let analyzer = analyzer
        let watcher = Task {
            while !Task.isCancelled {
                if isCancelled() {
                    await analyzer.cancelAndFinishNow()
                    return
                }
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
        defer { watcher.cancel() }
        let segments = try await finalSegments()
        if isCancelled() || Task.isCancelled { throw WordTimingCancelled() }
        let words = TimingWindows.monotonic(AppleWordTiming.capped(segments.flatMap(\.words)))
        return (Self.text(of: segments), words)
    }

    private func finalSegments() async throws -> [Segment] {
        // Flush what the converter still holds (resampling keeps a tail).
        if let tail = convert(nil) { input.yield(AnalyzerInput(buffer: tail)) }
        input.finish()
        try await analyzer.finalizeAndFinishThroughEndOfInput()
        return try await results.value
    }

    private static func text(of segments: [Segment]) -> String {
        segments.map { $0.text.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: " ")
    }

    func cancel() async {
        input.finish()
        await analyzer.cancelAndFinishNow()
        results.cancel()
    }

    /// Converts one chunk of at most 1 s, or flushes the converter when `samples` is nil.
    private func convert(_ samples: ArraySlice<Float>?) -> AVAudioPCMBuffer? {
        let frames = samples?.count ?? 0
        let ratio = converter.outputFormat.sampleRate / sourceFormat.sampleRate
        let capacity = AVAudioFrameCount((Double(frames) * ratio).rounded(.up)) + 1_024
        guard let output = AVAudioPCMBuffer(pcmFormat: converter.outputFormat, frameCapacity: capacity) else {
            return nil
        }
        // The converter calls its input block synchronously inside convert(to:error:withInputFrom:).
        nonisolated(unsafe) var source: AVAudioPCMBuffer?
        if let samples, !samples.isEmpty,
            let buffer = AVAudioPCMBuffer(pcmFormat: sourceFormat, frameCapacity: AVAudioFrameCount(frames)),
            let channel = buffer.floatChannelData?[0]
        {
            samples.withUnsafeBufferPointer { channel.update(from: $0.baseAddress!, count: frames) }
            buffer.frameLength = AVAudioFrameCount(frames)
            source = buffer
        }
        let flushing = samples == nil
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, inputStatus in
            if let buffer = source {
                source = nil
                inputStatus.pointee = .haveData
                return buffer
            }
            inputStatus.pointee = flushing ? .endOfStream : .noDataNow
            return nil
        }
        guard status != .error, output.frameLength > 0 else { return nil }
        return output
    }
}
