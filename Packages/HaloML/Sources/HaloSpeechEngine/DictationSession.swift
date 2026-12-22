import Foundation
import HaloCore

/// A Parakeet session (add-speech-service D5): buffers up to 15 s for one batch pass at the end, and promotes itself
/// to a sliding-window session when the audio grows past that. Sliding appends and `finish()` both run through
/// `AneScheduler` as `jobKind`, so dictation and always-on can share one runner without overlapping a model call.
/// Apple sessions do not use this type (D8).
///
/// Word boosting (add-personalization D6): a batch finish waits for a pending boost session until `boostDeadline`
/// (30 ms live) and rescores inside the decode's scheduler job; a promotion passes the boost session only when it is
/// already built.
actor DictationSession: TranscriptionSession {
    /// Equals FluidAudio's `ASRConstants.maxModelSamples` (15 s at 16 kHz): the batch path's single encoder window.
    static let batchLimitSamples = 240_000

    /// How long a batch finish waits for a vocabulary that is still being built.
    static let boostWait: Duration = .milliseconds(30)

    static let liveBoostDeadline: BoostDeadline = { try? await Task.sleep(for: boostWait) }

    private let runner: any ParakeetRunner
    private let scheduler: AneScheduler
    private let engine: SpeechEngineID
    private let language: DictationLanguage
    /// Dictation finals and dictation sliding appends use `.dictationFinal`. No session kind uses `.alwaysOnLive`
    /// since always-on became speech flags only (add-always-on D7). History retries and recovery use
    /// `.historyPass` (add-dictation-history D9), and so do model self-tests (add-model-self-test D5). Internal so
    /// tests can read it.
    let jobKind: AneJobKind
    private let rewarm: @Sendable () async -> Void
    private let boost: PendingBoost?
    private let boostDeadline: BoostDeadline
    private var buffer: [Float] = []
    private var sliding: (any SlidingSession)?
    /// Whether the sliding window was opened with a boost session.
    private var slidingBoosted = false
    private var failure: (any Error)?

    /// `rewarm` runs on each append while the session is still in batch mode; the engine lets the scheduler's
    /// residency window decide whether a prewarm actually runs (D6).
    init(
        runner: any ParakeetRunner, scheduler: AneScheduler, engine: SpeechEngineID, language: DictationLanguage,
        jobKind: AneJobKind = .dictationFinal, boost: PendingBoost? = nil,
        boostDeadline: @escaping BoostDeadline = DictationSession.liveBoostDeadline,
        rewarm: @escaping @Sendable () async -> Void
    ) {
        self.runner = runner
        self.scheduler = scheduler
        self.engine = engine
        self.language = language
        self.jobKind = jobKind
        self.boost = boost
        self.boostDeadline = boostDeadline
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
                var boostSession: (any BoostSession)?
                if case .ready(let built) = boost?.readiness { boostSession = built }
                let session = try await runner.makeSlidingSession(language: language, boost: boostSession)
                sliding = session
                slidingBoosted = boostSession != nil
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

    /// Speech time (add-speech-timing D2, D3) comes from the batch pass inside the decode's job, rescored or not,
    /// or from the sliding window's updates.
    func finish() async throws -> (
        text: String, mode: TranscriptionMode, boost: BoostOutcome?, speechMilliseconds: Int?
    ) {
        if let failure { throw failure }
        if let sliding {
            let result = try await scheduler.run(jobKind, engine: engine) { try await sliding.finish() }
            return (
                result.text, .slidingWindow, slidingOutcome(result.boostReplacements), result.speechMilliseconds
            )
        }
        guard !buffer.isEmpty else { return ("", .batch, nil, nil) }
        let (runner, samples, language, jobKind) = (runner, buffer, language, jobKind)
        // The deadline starts now and runs while the decode does; the job takes the result after the decode.
        let waiter = boost.map { pending in
            Task(priority: .userInitiated) { [boostDeadline] in await pending.wait(deadline: boostDeadline) }
        }
        let (text, outcome, speechMilliseconds) = try await scheduler.run(jobKind, engine: engine) {
            () async throws -> (String, BoostOutcome?, Int?) in
            let pass = try await runner.transcribe(samples, language: language)
            // Rescoring replaces words; it does not move audio, so the pass's timing serves both branches.
            let speechMilliseconds = pass.speechMilliseconds
            switch await waiter?.value {
            case nil, .notRequested?, .ready(nil)?:
                return (pass.text, nil, speechMilliseconds)
            case .building?:
                return (pass.text, .skipped(.late), speechMilliseconds)
            case .ready(let session?)?:
                // Rescoring shares the decode's job, so nothing else lands on the ANE between them.
                let (text, outcome) = await Self.rescore(pass, samples: samples, with: session)
                return (text, outcome, speechMilliseconds)
            }
        }
        return (text, .batch, outcome, speechMilliseconds)
    }

    func cancel() async {
        buffer = []
        await sliding?.cancel()
    }

    /// One batch rescoring inside a `boost` signpost interval.
    private static func rescore(
        _ pass: ParakeetPass, samples: [Float], with session: any BoostSession
    ) async -> (String, BoostOutcome?) {
        let signposter = HaloLog.signposter
        let interval = signposter.beginInterval("boost", id: signposter.makeSignpostID())
        defer { signposter.endInterval("boost", interval) }
        let start = ContinuousClock.now
        let rescored = await session.rescore(text: pass.text, tokenTimings: pass.tokenTimings, audioSamples: samples)
        let ms = Int((ContinuousClock.now - start) / .milliseconds(1))
        return (rescored?.text ?? pass.text, .rescored(replacements: rescored?.replacements ?? [], milliseconds: ms))
    }

    /// A boosted window reports its replacements. An unboosted one is late when a vocabulary was sent and its
    /// session was still building at promotion, or arrived after it.
    private func slidingOutcome(_ replacements: [BoostReplacement]?) -> BoostOutcome? {
        if let replacements { return .rescored(replacements: replacements, milliseconds: nil) }
        guard !slidingBoosted, let boost else { return nil }
        switch boost.readiness {
        case .notRequested, .ready(nil): return nil
        case .building, .ready(.some): return .skipped(.late)
        }
    }
}
