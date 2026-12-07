import HaloCore

/// A Parakeet session (add-speech-service D5): buffers up to 15 s for one batch pass at the end, and promotes itself
/// to a sliding-window session when the audio grows past that. Sliding appends and `finish()` both run through
/// `AneScheduler` as `jobKind`, so dictation and always-on can share one runner without overlapping a model call.
/// Apple sessions do not use this type (D8).
actor DictationSession: TranscriptionSession {
    /// Equals FluidAudio's `ASRConstants.maxModelSamples` (15 s at 16 kHz): the batch path's single encoder window.
    static let batchLimitSamples = 240_000

    private let runner: any ParakeetRunner
    private let scheduler: AneScheduler
    private let engine: SpeechEngineID
    private let language: DictationLanguage
    /// Dictation finals and dictation sliding appends use `.dictationFinal`. Always-on hops, including each
    /// sliding append, and the stretch final use `.alwaysOnLive` (D32). History retries and recovery use
    /// `.historyPass` (add-dictation-history D9), and so do model self-tests (add-model-self-test D5). Internal so
    /// tests can read it.
    let jobKind: AneJobKind
    private let rewarm: @Sendable () async -> Void
    private var buffer: [Float] = []
    private var sliding: (any SlidingSession)?
    private var failure: (any Error)?

    /// `rewarm` runs on each append while the session is still in batch mode; the engine lets the scheduler's
    /// residency window decide whether a prewarm actually runs (D6).
    init(
        runner: any ParakeetRunner, scheduler: AneScheduler, engine: SpeechEngineID, language: DictationLanguage,
        jobKind: AneJobKind = .dictationFinal, rewarm: @escaping @Sendable () async -> Void
    ) {
        self.runner = runner
        self.scheduler = scheduler
        self.engine = engine
        self.language = language
        self.jobKind = jobKind
        self.rewarm = rewarm
    }

    func append(_ samples: [Float]) async {
        guard failure == nil else { return }
        do {
            if let sliding {
                // streamAudio runs the encoder. It has to take the scheduler slot, or a dictation final
                // on the same runner overlaps it.
                try await scheduler.run(jobKind, engine: engine) { try await sliding.append(samples) }
            } else if buffer.count + samples.count <= Self.batchLimitSamples {
                buffer += samples
                await rewarm()
            } else {
                let session = try await runner.makeSlidingSession(language: language)
                sliding = session
                let buffered = buffer
                buffer = []
                try await scheduler.run(jobKind, engine: engine) {
                    if !buffered.isEmpty { try await session.append(buffered) }
                    try await session.append(samples)
                }
            }
        } catch {
            failure = error
        }
    }

    func finish() async throws -> (text: String, mode: TranscriptionMode) {
        if let failure { throw failure }
        if let sliding {
            let text = try await scheduler.run(jobKind, engine: engine) { try await sliding.finish() }
            return (text, .slidingWindow)
        }
        guard !buffer.isEmpty else { return ("", .batch) }
        let (runner, samples, language, jobKind) = (runner, buffer, language, jobKind)
        let text = try await scheduler.run(jobKind, engine: engine) {
            try await runner.transcribe(samples, language: language)
        }
        return (text, .batch)
    }

    func cancel() async {
        buffer = []
        await sliding?.cancel()
    }
}
