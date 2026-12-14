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
