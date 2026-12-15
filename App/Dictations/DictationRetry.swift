import Foundation
import HaloCore
import HaloData
import HaloPlatform

/// Transcribes stored audio again (add-dictation-history D9): a retry with another installed engine, or the first
/// pass for an untranscribed item. One transcription runs at a time; a second request waits for the first. Each
/// opens a `.history` session, so it never replaces a live dictation, and its timing logs as `historyPass`.
/// It logs codes only, never the text.
actor DictationRetry {
    /// Why a pass produced no transcript.
    enum Failure: String, Error, Sendable, Equatable {
        case noAudio, noEngine, engineUnavailable, sessionNotFound, invalidAudio, engineFailed, connection
    }

    static let chunkSamples = SpeechAudioFormat.sampleRate

    private let speech: DictationTranscriber
    /// The service's latest status, whoever read it (add-model-self-test D9).
    private let latest: LatestSpeechStatus
    /// Asks the service, which updates `latest`; only while there is no answer yet or a model is still loading.
    private let status: @Sendable () async -> SpeechServiceStatus?
    /// The engine dictation would use for a stored dictation's language, from `latest` (add-model-self-test D9).
    private let route: @MainActor @Sendable (DictationLanguage) -> SpeechRoute
    /// The pass in flight; the next one awaits it.
    private var tail: Task<Void, Never>?
    /// Tests: each timing window as it reads after it was sent and zeroed (add-transcript-player D9).
    private var sentWindow: (@Sendable (UnsafeBufferPointer<Float>) -> Void)?

    func observeSentWindows(_ observe: @escaping @Sendable (UnsafeBufferPointer<Float>) -> Void) {
        sentWindow = observe
    }

    init(
        speech: DictationTranscriber, latest: LatestSpeechStatus,
        status: @escaping @Sendable () async -> SpeechServiceStatus?,
        route: @escaping @MainActor @Sendable (DictationLanguage) -> SpeechRoute
    ) {
        self.speech = speech
        self.latest = latest
        self.status = status
        self.route = route
    }

    /// The app's speech client, finishing every session as a history pass.
    static func live(
        _ client: SpeechServiceClient, route: @escaping @MainActor @Sendable (DictationLanguage) -> SpeechRoute
    ) -> DictationRetry {
        DictationRetry(
            speech: DictationTranscriber(
                prewarm: { _, _ in },
                begin: { try await client.beginSession($0) },
                append: { await client.appendAudio(sessionID: $0, samples: $1) },
                finish: { try await client.finishSession(sessionID: $0, kind: .history) },
                cancel: { await client.cancelSession(sessionID: $0) }),
            latest: client.latest,
            // `prepare()` starts the first load. It would also restart every missing or failed one, so a load that
            // already runs is only read.
            status: { try? await (client.latest.value == nil ? client.prepare() : client.status()) },
            route: route)
    }

    /// The engines other than `current` that can serve `language` now, in `SpeechEngineID` order. Empty when the
    /// service has not answered or no other engine is ready.
    func retryOptions(language: DictationLanguage, current: SpeechEngineID?) async -> [SpeechEngineID] {
        guard let status = await currentStatus() else { return [] }
        return SpeechEngineID.allCases.filter { engine in
            engine != current
                && SpeechServiceStatus.canServe(
                    engine, language: language, ultra: status.engines[.ultra] ?? .notInstalled,
                    v2: status.engines[.parakeetV2] ?? .notInstalled, appleLanguages: Set(status.appleLanguages))
        }
    }

    /// The engine launch recovery should wait for no longer: the one a pass in `language` gets now. Nil while none is
    /// ready, the service has not answered, or only an engine that failed its check serves and its replacement loads.
    func automaticEngine(for language: DictationLanguage) async -> SpeechEngineID? {
        _ = await currentStatus()
        let route = await route(language)
        return route.engine == route.around ? nil : route.engine
    }

    /// False once the service answered and no model is loading: an engine missing now will not arrive by waiting.
    func engineMayArrive() async -> Bool {
        await latest.value?.isLoading ?? true
    }

    private func currentStatus() async -> SpeechServiceStatus? {
        let known = await latest.value
        if let known, !known.isLoading { return known }
        return await status() ?? known
    }

    /// Transcribes `samples` in `language` with `engine`, after any pass already running. Nil is the engine dictation
    /// would use for that language, never one whose failed check dictation goes around.
    func transcribe(
        samples: [Float], language: DictationLanguage, engine: SpeechEngineID?
    ) async -> Result<Transcript, Failure> {
        await queued(frameCount: samples.count, window: { Array(samples[$0]) }, language: language, engine: engine)
    }

    /// Transcribes the recording the detail already holds, lending its windows instead of reading the store again
    /// (add-transcript-player D9). Nil windows (the audio was unloaded meanwhile) end the pass as `noAudio`.
    func transcribe(
        audio: DecryptedAudio, language: DictationLanguage, engine: SpeechEngineID?
    ) async -> Result<Transcript, Failure> {
        await queued(
            frameCount: audio.frameCount, window: { range in audio.withSamples(in: range) { Array($0) } },
            language: language, engine: engine)
    }

    private func queued(
        frameCount: Int, window: @escaping @Sendable (Range<Int>) -> [Float]?, language: DictationLanguage,
        engine: SpeechEngineID?
    ) async -> Result<Transcript, Failure> {
        let previous = tail
        let pass = Task { () -> Result<Transcript, Failure> in
            await previous?.value
            return await self.run(frameCount: frameCount, window: window, language: language, engine: engine)
        }
        tail = Task { _ = await pass.value }
        return await pass.value
    }

    private func run(
        frameCount: Int, window: (Range<Int>) -> [Float]?, language: DictationLanguage, engine: SpeechEngineID?
    ) async -> Result<Transcript, Failure> {
        let label = engine?.rawValue ?? "auto"
        guard frameCount > 0 else { return failed(.noAudio, engine: label) }
        let sessionID = UUID()
        let preferred = if let engine { engine } else { await route(language).preferred }
        do {
            let started = try await speech.begin(
                SpeechSessionRequest(
                    sessionID: sessionID, language: language, kind: .history, preferredEngine: preferred))
            // The service falls back to Automatic when the engine the user picked can no longer serve; that is not a
            // retry. With no pick, any engine that serves will do.
            if let engine, started != engine {
                await speech.cancel(sessionID)
                return failed(.engineUnavailable, engine: label)
            }
        } catch {
            return failed(Self.failure(error), engine: label)
        }
        var start = 0
        while start < frameCount {
            let end = min(start + Self.chunkSamples, frameCount)
            guard var chunk = window(start..<end) else {
                await speech.cancel(sessionID)
                return failed(.noAudio, engine: label)
            }
            await speech.append(sessionID, chunk)
            chunk.withUnsafeMutableBufferPointer { $0.update(repeating: 0) }
            start = end
        }
        do {
            let transcript = try await speech.finish(sessionID)
            HaloLog.app.notice("history retry engine=\(transcript.engine.rawValue, privacy: .public) ok=1")
            return .success(transcript)
        } catch {
            return failed(Self.failure(error), engine: label)
        }
    }

    /// The word times of `audio` (add-transcript-player D4, D5): a `history` session that asks for `wordTimes`, after
    /// any pass already running. It asks for the engine dictation would use for `language`, so it never goes to an
    /// engine whose failed check dictation goes around (add-model-self-test D9); the one that wrote the text does not
    /// matter (D4), and with no pick the service's own table decides.
    /// Cancelling the calling task cancels the session, so the service runs no further window. Nil on any failure: the
    /// transcript still shows, without following.
    func wordTimes(audio: DecryptedAudio, language: DictationLanguage) async -> [TranscriptWord]? {
        let previous = tail
        let pass = Task { () -> [TranscriptWord]? in
            await previous?.value
            return await self.timingPass(audio: audio, language: language)
        }
        tail = Task { _ = await pass.value }
        return await withTaskCancellationHandler {
            await pass.value
        } onCancel: {
            pass.cancel()
        }
    }

    private func timingPass(audio: DecryptedAudio, language: DictationLanguage) async -> [TranscriptWord]? {
        guard !Task.isCancelled, audio.frameCount > 0 else { return nil }
        let sessionID = UUID()
        let preferred = await route(language).preferred
        do {
            _ = try await speech.begin(
                SpeechSessionRequest(
                    sessionID: sessionID, language: language, kind: .history, preferredEngine: preferred,
                    wordTimes: true))
        } catch {
            return nil
        }
        let speech = speech
        let sentWindow = sentWindow
        return await withTaskCancellationHandler {
            var start = 0
            while start < audio.frameCount {
                guard !Task.isCancelled else {
                    await speech.cancel(sessionID)
                    return nil
                }
                let end = min(start + Self.chunkSamples, audio.frameCount)
                guard var chunk = audio.withSamples(in: start..<end, { Array($0) }) else {
                    await speech.cancel(sessionID)
                    return nil
                }
                await speech.append(sessionID, chunk)
                // The client has encoded the window; this copy of decrypted audio is zeroed before it is freed.
                chunk.withUnsafeMutableBufferPointer { $0.update(repeating: 0) }
                chunk.withUnsafeBufferPointer { sentWindow?($0) }
                start = end
            }
            guard !Task.isCancelled else {
                await speech.cancel(sessionID)
                return nil
            }
            return try? await speech.finish(sessionID).words
        } onCancel: {
            Task { await speech.cancel(sessionID) }
        }
    }

    private func failed(_ failure: Failure, engine: String) -> Result<Transcript, Failure> {
        HaloLog.app.error(
            "history retry engine=\(engine, privacy: .public) ok=0 reason=\(failure.rawValue, privacy: .public)")
        return .failure(failure)
    }

    private static func failure(_ error: any Error) -> Failure {
        switch error {
        case SpeechServiceError.noEngine: .noEngine
        case SpeechServiceError.sessionNotFound: .sessionNotFound
        case SpeechServiceError.invalidAudio: .invalidAudio
        case SpeechServiceError.engineFailed: .engineFailed
        default: .connection
        }
    }
}

/// The dictionary and snippets a pass outside a dictation applies (Retry, Transcribe, launch recovery;
/// add-personalization D23): as dictation last copied them, with no names on screen, no boosting and no clipboard read.
@MainActor
struct RetryVocabulary {
    var glossary: AppGlossary = .empty
    var snippets: SnippetSet = .empty
    var commonWords: @MainActor (Set<String>, DictationLanguage) -> CommonWords = { _, _ in CommonWords() }
}

/// Cleans a retried or recovered transcript the way dictation does, with no caret context (add-dictation-cleanup
/// D11): `DictationCleanup.run` with the user's cleanup settings, for the app the dictation went to.
@MainActor
struct DictationRetryCleanup {
    let settings: CleanupSettings
    let cleaner: DictationCleaner
    let lowPower: @MainActor () -> Bool
    let clock: any InsertionClock

    /// The store fields for a pass's words, through `DictationPersonalization` with `vocabulary` (add-personalization
    /// D23): the snapped raw text, the text Halo would insert (cleaned with `cleanup`, else as snapped), the cleanup
    /// model and its milliseconds, the replacement log, and the pass's speech time and word count (add-speech-timing
    /// D5, D7). A pass that cleans to nothing keeps its raw words.
    static func fields(
        _ transcript: Transcript, bundleID: String?, cleanup: DictationRetryCleanup?,
        vocabulary: RetryVocabulary = RetryVocabulary()
    ) async -> DictationTextFields {
        let glossary = vocabulary.glossary
        let lookups =
            glossary.glossary.isEmpty
            ? CommonWords() : vocabulary.commonWords(SnapPass.lookupWords(transcript.text), transcript.language)
        let words = glossary.termWords.merging(lookups)
        var cleaned: CleanedTranscript?
        let personalized = await DictationPersonalization.run(
            transcript: transcript, glossary: glossary.glossary, commonWords: words, snippets: vocabulary.snippets,
            variables: SnippetVariables(date: Date(), clipboard: nil),
            clean: { text in
                guard let cleanup else { return CleanStep.identity(text) }
                let result = await DictationCleanup.run(
                    text: text, language: transcript.language, bundleID: bundleID, context: nil,
                    settings: cleanup.settings, cleaner: cleanup.cleaner, lowPower: cleanup.lowPower(),
                    clock: cleanup.clock, glossary: glossary.glossary, commonWords: words)
                cleaned = result
                return CleanStep(text: result.text, ruleText: result.ruleText, modelRan: result.route == .model)
            })
        let shown = personalized.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let history = cleaned?.historyFields
        return DictationTextFields(
            rawText: personalized.rawText, cleanedText: shown.isEmpty ? personalized.rawText : shown,
            cleanupModel: history?.cleanupModel, cleanupMilliseconds: history?.cleanupMilliseconds,
            engine: transcript.engine.rawValue, language: transcript.language.rawValue, audioMilliseconds: nil,
            decodeMilliseconds: transcript.decodeMilliseconds,
            replacements: DictationHistory.stored(personalized.replacements),
            speechMilliseconds: transcript.speechMilliseconds,
            wordCount: SpeakingWords.count(transcript.text, language: transcript.language))
    }
}
