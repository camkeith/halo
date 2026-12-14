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
    private let status: @Sendable () async -> SpeechServiceStatus?
    /// The last status. Asking the service (`prepare()`) restarts every missing or failed model load, so it is asked
    /// only while there is no answer yet or a model is still loading; `noteStatus` takes the app's own answers.
    private var cached: SpeechServiceStatus?
    /// The pass in flight; the next one awaits it.
    private var tail: Task<Void, Never>?

    init(speech: DictationTranscriber, status: @escaping @Sendable () async -> SpeechServiceStatus?) {
        self.speech = speech
        self.status = status
    }

    /// The app's speech client, finishing every session as a history pass.
    static func live(_ client: SpeechServiceClient) -> DictationRetry {
        DictationRetry(
            speech: DictationTranscriber(
                prewarm: { _, _ in },
                begin: { try await client.beginSession($0) },
                append: { await client.appendAudio(sessionID: $0, samples: $1) },
                finish: { try await client.finishSession(sessionID: $0, kind: .history) },
                cancel: { await client.cancelSession(sessionID: $0) }),
            status: { try? await client.prepare() })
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

    /// The engine Automatic would use for `language` now; nil while none is ready or the service has not answered.
    func automaticEngine(for language: DictationLanguage) async -> SpeechEngineID? {
        await currentStatus()?.engine(for: language)
    }

    /// False once the service answered and no model is loading: an engine missing now will not arrive by waiting.
    func engineMayArrive() -> Bool {
        cached.map(Self.isLoading) ?? true
    }

    /// A status the app read from the service for itself (launch, the status item), so no extra `prepare()` runs.
    func noteStatus(_ status: SpeechServiceStatus) {
        cached = status
    }

    private func currentStatus() async -> SpeechServiceStatus? {
        if let cached, !Self.isLoading(cached) { return cached }
        if let fresh = await status() { cached = fresh }
        return cached
    }

    private static func isLoading(_ status: SpeechServiceStatus) -> Bool {
        status.engines.values.contains(.loading)
    }

    /// Transcribes `samples` in `language` with `engine` (nil is Automatic), after any pass already running.
    func transcribe(
        samples: [Float], language: DictationLanguage, engine: SpeechEngineID?
    ) async -> Result<Transcript, Failure> {
        let previous = tail
        let pass = Task { () -> Result<Transcript, Failure> in
            await previous?.value
            return await self.run(samples: samples, language: language, engine: engine)
        }
        tail = Task { _ = await pass.value }
        return await pass.value
    }

    private func run(
        samples: [Float], language: DictationLanguage, engine: SpeechEngineID?
    ) async -> Result<Transcript, Failure> {
        let label = engine?.rawValue ?? "auto"
        guard !samples.isEmpty else { return failed(.noAudio, engine: label) }
        let sessionID = UUID()
        do {
            let started = try await speech.begin(
                SpeechSessionRequest(sessionID: sessionID, language: language, kind: .history, preferredEngine: engine))
            // The service falls back to Automatic when the chosen engine can no longer serve; that is not a retry.
            if let engine, started != engine {
                await speech.cancel(sessionID)
                return failed(.engineUnavailable, engine: label)
            }
        } catch {
            return failed(Self.failure(error), engine: label)
        }
        var start = 0
        while start < samples.count {
            let end = min(start + Self.chunkSamples, samples.count)
            await speech.append(sessionID, Array(samples[start..<end]))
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

    /// The word times of `audio` (add-transcript-player D4, D5): a `history` session that asks for `wordTimes`, with
    /// the recording's own engine when it can still serve, after any pass already running. Cancelling the calling
    /// task cancels the session, so the service runs no further window. Nil on any failure: the transcript still
    /// shows, without following.
    func wordTimes(
        audio: DecryptedAudio, language: DictationLanguage, engine: SpeechEngineID?
    ) async -> [TranscriptWord]? {
        let previous = tail
        let pass = Task { () -> [TranscriptWord]? in
            await previous?.value
            return await self.timingPass(audio: audio, language: language, engine: engine)
        }
        tail = Task { _ = await pass.value }
        return await withTaskCancellationHandler {
            await pass.value
        } onCancel: {
            pass.cancel()
        }
    }

    private func timingPass(
        audio: DecryptedAudio, language: DictationLanguage, engine: SpeechEngineID?
    ) async -> [TranscriptWord]? {
        guard !Task.isCancelled, audio.frameCount > 0 else { return nil }
        let sessionID = UUID()
        do {
            _ = try await speech.begin(
                SpeechSessionRequest(
                    sessionID: sessionID, language: language, kind: .history, preferredEngine: engine, wordTimes: true))
        } catch {
            return nil
        }
        let speech = speech
        return await withTaskCancellationHandler {
            var start = 0
            while start < audio.frameCount {
                guard !Task.isCancelled else {
                    await speech.cancel(sessionID)
                    return nil
                }
                let end = min(start + Self.chunkSamples, audio.frameCount)
                guard let chunk = audio.withSamples(in: start..<end, { Array($0) }) else {
                    await speech.cancel(sessionID)
                    return nil
                }
                await speech.append(sessionID, chunk)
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
    /// model and its milliseconds, and the replacement log. A pass that cleans to nothing keeps its raw words.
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
            replacements: DictationHistory.stored(personalized.replacements))
    }
}
