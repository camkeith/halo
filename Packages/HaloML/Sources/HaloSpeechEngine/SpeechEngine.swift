import Foundation
import HaloCore
import XPC
import os

/// The speech service's state (add-speech-service D3, D4, D6): which Parakeet models are loaded, which Apple languages
/// are installed, the one ANE scheduler, the cleanup model host (add-dictation-cleanup D7) and word boosting
/// (add-personalization D6). Nothing loads in `init`; loading starts on the first speech request, and the boosting
/// model on `prepareBoosting`.
public actor SpeechEngine {
    private static let parakeetEngines: [SpeechEngineID] = [.ultra, .parakeetV2]

    private var states: [SpeechEngineID: SpeechEngineState] = [.ultra: .notInstalled, .parakeetV2: .notInstalled]
    private var runners: [SpeechEngineID: any ParakeetRunner] = [:]
    private var appleLanguages: Set<DictationLanguage> = []
    private let scheduler: AneScheduler
    private let loader: ParakeetLoader
    private let apple: any SpeechRecognizerBackend
    private let root: URL
    private let specs: [SpeechEngineID: ModelSpec]
    private let keepAlive: @Sendable () -> Void
    private let voiceSpec: ModelSpec
    private let echoSpec: ModelSpec
    private let voiceLoader: VoiceActivityLoader
    private let echoLoader: EchoCancellerLoader
    /// The verified, loaded voice detector and echo canceller, kept once loaded; a missing or failed one is looked
    /// for again at the next session, so a later download is picked up (add-meeting-capture D10).
    private var voiceDetector: Task<(any VoiceActivityDetector)?, Never>?
    private var echoCanceller: Task<(any EchoCanceller)?, Never>?
    /// Open dictation and live meeting sessions; while any is open the scheduler holds the P3 class (D8).
    private let blocking: OSAllocatedUnfairLock<Int>
    /// When the last of them closed; a speaker separation waits one more second after it (add-meeting-speakers D3).
    private let lastBlockingClose = OSAllocatedUnfairLock<ContinuousClock.Instant?>(initialState: nil)
    private let clock: SpeechClock
    private let separationSpec: ModelSpec
    private let separationLoader: SpeakerSeparationLoader
    private let boostDeadline: BoostDeadline
    /// The word-boosting model; the responder calls it directly for `prepareBoosting` and `setVocabulary`.
    public nonisolated let boosting: WordBoosting
    private var keptAlive = false
    /// The s1-mini host; the responder asks it for cleanup.
    public let cleanup: CleanupEngine
    /// The cleanup load's state as this actor last saw it, so `status` stays synchronous.
    private var cleanupState: SpeechEngineState = .notInstalled
    private var loadsStarted = false
    /// The running load sequence; a new one waits for it, so models load one at a time.
    private var loads: Task<Void, Never>?

    /// `keepAlive` runs once, after the first model is ready; live, it holds an XPC transaction so launchd does not
    /// idle-exit the service (D3 step 6). `boostDeadline` defaults to a 30 ms sleep (add-personalization D6).
    public init(
        loader: @escaping ParakeetLoader = ParakeetBackend.liveLoader,
        apple: any SpeechRecognizerBackend = AppleSpeechBackend(),
        clock: @escaping SpeechClock = { .now },
        root: URL = ModelStoreLocation.defaultRoot(),
        specs: [SpeechEngineID: ModelSpec] = [
            .ultra: HaloCore.ModelRegistry.parakeetUltra, .parakeetV2: HaloCore.ModelRegistry.parakeetV2,
        ],
        keepAlive: @escaping @Sendable () -> Void = { xpc_transaction_begin() },
        voiceSpec: ModelSpec = HaloCore.ModelRegistry.sileroVad,
        echoSpec: ModelSpec = HaloCore.ModelRegistry.localVqe,
        voiceLoader: @escaping VoiceActivityLoader = VoiceGate.liveLoader,
        echoLoader: @escaping EchoCancellerLoader = EchoRemoval.liveLoader,
        cleanup: CleanupEngine = CleanupEngine(),
        boostBackend: any BoostBackend = CtcBoostBackend(),
        boostSpec: ModelSpec = HaloCore.ModelRegistry.parakeetCtc110m,
        boostDeadline: BoostDeadline? = nil,
        separationSpec: ModelSpec = HaloCore.ModelRegistry.speakerSeparation,
        separationLoader: @escaping SpeakerSeparationLoader = SpeakerSeparator.liveLoader
    ) {
        self.cleanup = cleanup
        self.clock = clock
        self.separationSpec = separationSpec
        self.separationLoader = separationLoader
        let blocking = OSAllocatedUnfairLock(initialState: 0)
        self.blocking = blocking
        self.scheduler = AneScheduler(clock: clock, postJobsBlocked: { blocking.withLock { $0 > 0 } })
        self.boosting = WordBoosting(backend: boostBackend, spec: boostSpec, root: root)
        self.boostDeadline = boostDeadline ?? DictationSession.liveBoostDeadline
        self.loader = loader
        self.apple = apple
        self.root = root
        self.specs = specs
        self.keepAlive = keepAlive
        self.voiceSpec = voiceSpec
        self.echoSpec = echoSpec
        self.voiceLoader = voiceLoader
        self.echoLoader = echoLoader
    }

    /// The responder reports each session it opens; dictation and live meeting sessions hold the P3 class (D8).
    public nonisolated func sessionOpened(_ kind: SpeechSessionKind) {
        guard Self.blocksPostJobs(kind) else { return }
        blocking.withLock { $0 += 1 }
    }

    /// The responder reports each session it finishes, cancels or replaces; the last blocking one releases the P3 class.
    public nonisolated func sessionClosed(_ kind: SpeechSessionKind) {
        guard Self.blocksPostJobs(kind) else { return }
        blocking.withLock { $0 = max(0, $0 - 1) }
        lastBlockingClose.withLock { $0 = clock() }
        let scheduler = scheduler
        Task { await scheduler.dispatchIfIdle() }
    }

    /// How many open sessions hold the P3 class.
    nonisolated var blockingSessions: Int { blocking.withLock { $0 } }

    private static func blocksPostJobs(_ kind: SpeechSessionKind) -> Bool {
        kind == .dictation || kind == .meetingLive
    }

    var status: SpeechServiceStatus {
        get async {
            SpeechServiceStatus(
                engines: states, appleLanguages: DictationLanguage.allCases.filter { appleLanguages.contains($0) },
                cleanup: cleanupState, boosting: await boosting.state)
        }
    }

    /// Refreshes the Apple languages and returns the status without starting or restarting any load, so a failed
    /// load stays visible to a model self-test's wait (add-model-self-test D2 step 2).
    public func currentStatus() async -> SpeechServiceStatus {
        appleLanguages = await apple.installedLanguages()
        return await status
    }

    /// Refreshes the Apple languages, starts loading every model that is not installed or failed (without waiting
    /// for it) and returns the status at once. Idempotent: a loading or ready model is not loaded again.
    public func prepare() async -> SpeechServiceStatus {
        appleLanguages = await apple.installedLanguages()
        startLoads()
        return await status
    }

    /// Starts the load sequence once per process; the responder calls it from `prewarm` and `beginSession`.
    public func startLoadsIfNeeded() {
        guard !loadsStarted else { return }
        startLoads()
    }

    /// Chooses the session's engine once (D4) and opens a session on it. Once `finishing` returns true, appends start
    /// no re-warm, so the final does not queue behind one (D7). Always-on is not a kind here: it opens through
    /// `beginMeetingSession` (add-always-on D7). History sessions use
    /// `AneScheduler.historyPass` (add-dictation-history D9), and so do self-test sessions, which re-warm at
    /// `.utility` (add-model-self-test D5). A Parakeet session takes its boost session from `boost`
    /// (add-personalization D6); Apple sessions are never boosted.
    public func beginSession(
        language: DictationLanguage, kind: SpeechSessionKind = .dictation,
        finishing: @escaping @Sendable () -> Bool = { false }, preferred: SpeechEngineID? = nil,
        boost: PendingBoost? = nil, wordTimes: Bool = false
    ) async -> Result<(SpeechEngineID, any TranscriptionSession), SpeechServiceError> {
        let jobKind: AneJobKind
        switch kind {
        case .dictation: jobKind = .dictationFinal
        case .history, .selfTest: jobKind = .historyPass
        case .meetingLive, .meetingRepass, .alwaysOn:
            // Meeting sessions never open as dictation sessions (add-meeting-capture D8, D9), and neither does an
            // always-on session: it is speech flags only, with no decode (add-always-on D7).
            return .failure(.engineFailed(description: "meeting session kind"))
        }
        // A timing pass honours `preferred` like any session: the app sends dictation's route, never the engine that
        // wrote the text (add-transcript-player D4, add-model-self-test D20).
        var engine = route(language, preferred: preferred)
        if engine == nil || engine == .appleSpeech {
            appleLanguages = await apple.installedLanguages()
            engine = route(language, preferred: preferred)
        }
        guard let engine else { return .failure(.noEngine(language)) }
        HaloLog.speech.notice(
            "session begin engine=\(engine.rawValue, privacy: .public) language=\(language.rawValue, privacy: .public)"
        )
        // Word times only for a history session that asked (add-transcript-player D4); never boosted.
        if kind == .history, wordTimes {
            if let runner = runners[engine] {
                return .success(
                    (
                        engine,
                        TimedHistorySession(runner: runner, scheduler: scheduler, engine: engine, language: language)
                    ))
            }
            do {
                return .success((engine, try await apple.makeTimedSession(language: language)))
            } catch {
                return .failure(.engineFailed(description: String(describing: error)))
            }
        }
        if let runner = runners[engine] {
            let (scheduler, job) = (scheduler, Self.prewarmJob(runner, engine: engine))
            let rewarmPriority: TaskPriority = kind == .dictation ? .userInitiated : .utility
            let session = DictationSession(
                runner: runner, scheduler: scheduler, engine: engine, language: language, jobKind: jobKind,
                boost: boost, boostDeadline: boostDeadline,
                rewarm: {
                    guard !finishing() else { return }
                    await scheduler.submitBackground(engine: engine, priority: rewarmPriority, job: job)
                })
            return .success((engine, session))
        }
        do {
            return .success((engine, try await apple.makeSession(language: language)))
        } catch {
            return .failure(.engineFailed(description: String(describing: error)))
        }
    }

    /// Opens a `meetingLive`, `meetingRepass` or `alwaysOn` session on the language's engine (add-meeting-capture D9
    /// to D11; add-always-on D7). A language nothing can serve fails with `noEngine`. A live session decodes captions
    /// with the Parakeet runner that serves the language, or returns only speech flags when Apple serves it; the voice
    /// detector is attached when installed. A repass decodes with that runner or with Apple; echo removal and the
    /// voice detector are attached only when the request needs them and they are installed. An always-on session has
    /// no runner and needs the voice detector: speech flags only, no decode and no neural engine work, so a quiet room
    /// costs nothing. Without the detector it fails with `engineFailed`, never with a session that answers no flags.
    func beginMeetingSession(
        _ request: SpeechSessionRequest
    ) async -> Result<(SpeechEngineID, any MeetingSessionHandling), SpeechServiceError> {
        let language = request.language
        var engine = route(language)
        if engine == nil || engine == .appleSpeech {
            appleLanguages = await apple.installedLanguages()
            engine = route(language)
        }
        guard let engine else { return .failure(.noEngine(language)) }
        HaloLog.speech.notice(
            "\(request.kind.rawValue, privacy: .public) begin engine=\(engine.rawValue, privacy: .public) language=\(language.rawValue, privacy: .public)"
        )
        switch request.kind {
        case .meetingLive:
            var voice: VoiceGate?
            if let detector = await loadedVoiceDetector() { voice = VoiceGate(stream: await detector.makeStream()) }
            let session = MeetingSession(
                runner: runners[engine], scheduler: scheduler, engine: engine, language: language, voice: voice)
            return .success((engine, session))
        case .meetingRepass:
            let decoder: MeetingRepass.Decoder = runners[engine].map { .parakeet($0) } ?? .apple(apple)
            // Ranges arrive over XPC: an inverted, negative or overflowing one is dropped, never trapped on.
            let gatedRanges = (request.gatedRanges ?? []).filter(Self.isPlausible)
            let speakerRanges = (request.speakerRanges ?? []).filter(Self.isPlausible)
            let wantsEcho = request.echoReference == true && !speakerRanges.isEmpty
            let canceller = wantsEcho ? await loadedEchoCanceller() : nil
            let echo = canceller.map { EchoRemoval(canceller: $0, speakerRanges: speakerRanges) }
            var voice: VoiceGate?
            if !gatedRanges.isEmpty, let detector = await loadedVoiceDetector() {
                voice = VoiceGate(stream: await detector.makeStream())
            }
            let session = MeetingRepass(
                decoder: decoder, scheduler: scheduler, engine: engine, language: language, echo: echo, voice: voice,
                gatedRanges: gatedRanges, echoNotRemoved: wantsEcho && canceller == nil,
                separation: request.separateSpeakers == true ? speakerSeparation() : nil)
            return .success((engine, session))
        case .alwaysOn:
            // Required, not optional: a session without flags would record a room nobody speaks in (D7).
            guard let detector = await loadedVoiceDetector() else {
                return .failure(.engineFailed(description: "no voice detector"))
            }
            let session = MeetingSession(
                runner: nil, scheduler: scheduler, engine: engine, language: language,
                voice: VoiceGate(stream: await detector.makeStream()))
            return .success((engine, session))
        case .dictation, .history, .selfTest:
            return .failure(.engineFailed(description: "not a meeting session kind"))
        }
    }

    /// A meeting range the service can index: from 0 to at most a week, start before or at end.
    static func isPlausible(_ range: MeetingTimeRange) -> Bool {
        range.startMilliseconds >= 0 && range.endMilliseconds >= range.startMilliseconds
            && range.endMilliseconds <= 7 * 86_400_000
    }

    private func loadedVoiceDetector() async -> (any VoiceActivityDetector)? {
        let (root, spec, load) = (root, voiceSpec, voiceLoader)
        let task = voiceDetector ?? Task { await Self.loadVerified(spec, root: root, load: load) }
        voiceDetector = task
        let detector = await task.value
        if detector == nil, voiceDetector == task { voiceDetector = nil }
        return detector
    }

    /// A repass's speaker separation (add-meeting-speakers D2 to D4), nil when the model is not installed. The model
    /// is verified and loaded only when the pass reaches its end, and dropped with the pass; the gate pauses it while a
    /// dictation or live meeting is open and for one second after.
    func speakerSeparation() -> MeetingRepass.Separation? {
        let (root, spec, load) = (root, separationSpec, separationLoader)
        guard FileManager.default.fileExists(atPath: ModelStoreLocation.installDirectory(for: spec, root: root).path)
        else {
            HaloLog.speech.notice("meeting speakers failed reason=model")
            return nil
        }
        let (blocking, lastClose, clock) = (blocking, lastBlockingClose, clock)
        let gate = SeparationGate(
            openSessions: { blocking.withLock { $0 } }, lastClosed: { lastClose.withLock { $0 } }, now: clock)
        return MeetingRepass.Separation(load: { await Self.loadVerified(spec, root: root, load: load) }, gate: gate)
    }

    private func loadedEchoCanceller() async -> (any EchoCanceller)? {
        let (root, spec, load) = (root, echoSpec, echoLoader)
        let task = echoCanceller ?? Task { await Self.loadVerified(spec, root: root, load: load) }
        echoCanceller = task
        let canceller = await task.value
        if canceller == nil, echoCanceller == task { echoCanceller = nil }
        return canceller
    }

    /// Verifies the install directory with `ModelVerifier`, then loads it; nil when it is not installed, fails
    /// verification or fails to load. Never downloads.
    private static func loadVerified<Model: Sendable>(
        _ spec: ModelSpec, root: URL, load: @Sendable (URL) async throws -> Model
    ) async -> Model? {
        let directory = ModelStoreLocation.installDirectory(for: spec, root: root)
        guard FileManager.default.fileExists(atPath: directory.path) else { return nil }
        do {
            try ModelVerifier.verify(spec, in: directory)
            let model = try await load(directory)
            HaloLog.speech.notice("model \(spec.id, privacy: .public) state=ready")
            return model
        } catch {
            HaloLog.speech.notice(
                "model \(spec.id, privacy: .public) state=failed error=\(String(describing: type(of: error)), privacy: .public)"
            )
            return nil
        }
    }

    /// Key-down: runs one encoder-only call on the engine that would serve `language`, unless the scheduler is busy
    /// or the engine ran inside the residency window (D6). Apple needs nothing (its model is out of process).
    public func prewarm(language: DictationLanguage, preferred: SpeechEngineID? = nil) async {
        guard let engine = route(language, preferred: preferred), let runner = runners[engine] else { return }
        let ran = await scheduler.submitBackground(engine: engine, job: Self.prewarmJob(runner, engine: engine))
        HaloLog.speech.notice(
            "prewarm \(ran ? "run" : "skipped", privacy: .public) engine=\(engine.rawValue, privacy: .public)")
    }

    private func route(_ language: DictationLanguage, preferred: SpeechEngineID? = nil) -> SpeechEngineID? {
        SpeechServiceStatus.engine(
            for: language, preferred: preferred, ultra: states[.ultra] ?? .notInstalled,
            v2: states[.parakeetV2] ?? .notInstalled, appleLanguages: appleLanguages)
    }

    /// The encoder call inside a `prewarm` signpost interval; a failure is logged with its case only and never
    /// reaches the caller.
    private static func prewarmJob(
        _ runner: any ParakeetRunner, engine: SpeechEngineID
    ) -> @Sendable () async throws -> Void {
        {
            let signposter = HaloLog.signposter
            let interval = signposter.beginInterval("prewarm", id: signposter.makeSignpostID())
            defer { signposter.endInterval("prewarm", interval) }
            do {
                try await runner.prewarm()
            } catch {
                HaloLog.speech.error(
                    "prewarm failed engine=\(engine.rawValue, privacy: .public) error=\(String(describing: type(of: error)), privacy: .public)"
                )
            }
        }
    }

    /// Marks each model that is not installed or failed as loading and loads them in order, Ultra first and s1-mini
    /// last (never in parallel with an ANE compile), after any sequence already running.
    private func startLoads() {
        loadsStarted = true
        let pending = Self.parakeetEngines.filter { Self.needsLoad(states[$0]) }
        let cleanupPending = Self.needsLoad(cleanupState)
        guard !pending.isEmpty || cleanupPending else { return }
        for engine in pending { transition(engine, to: .loading, reason: "prepare") }
        if cleanupPending { cleanupState = .loading }
        let previous = loads
        loads = Task {
            await previous?.value
            for engine in pending { await load(engine) }
            if cleanupPending { await loadCleanup() }
        }
    }

    private static func needsLoad(_ state: SpeechEngineState?) -> Bool {
        switch state {
        case .notInstalled, .failed, nil: true
        case .loading, .ready: false
        }
    }

    /// The s1-mini load, inside a `modelLoad` signpost interval; logs its state code and milliseconds only.
    private func loadCleanup() async {
        let signposter = HaloLog.signposter
        let interval = signposter.beginInterval("modelLoad", id: signposter.makeSignpostID())
        defer { signposter.endInterval("modelLoad", interval) }
        let start = ContinuousClock.now
        let state = await cleanup.load(root: root)
        cleanupState = state
        let ms = Int((ContinuousClock.now - start) / .milliseconds(1))
        HaloLog.speech.notice(
            "cleanup load state=\(Self.code(state), privacy: .public) ms=\(ms, privacy: .public)")
        if case .failed(let description) = state {
            HaloLog.speech.notice("cleanup load failure=\(description, privacy: .private)")
        }
        if state == .ready, !keptAlive {
            keptAlive = true
            keepAlive()
        }
    }

    private static func code(_ state: SpeechEngineState) -> String {
        switch state {
        case .notInstalled: "notInstalled"
        case .loading: "loading"
        case .ready: "ready"
        case .failed: "failed"
        }
    }

    /// D3 steps 1 to 5 for one model, inside a `modelLoad` signpost interval.
    private func load(_ engine: SpeechEngineID) async {
        guard let spec = specs[engine] else {
            transition(engine, to: .notInstalled, reason: "no registry entry")
            return
        }
        let signposter = HaloLog.signposter
        let interval = signposter.beginInterval("modelLoad", id: signposter.makeSignpostID())
        defer { signposter.endInterval("modelLoad", interval) }
        let start = ContinuousClock.now
        switch await ParakeetBackend.prepare(spec: spec, engine: engine, root: root, load: loader) {
        case .notInstalled:
            transition(engine, to: .notInstalled, reason: "no install directory")
        case .failed(let description):
            transition(engine, to: .failed(description: description), reason: "prepare failed")
        case .loaded(let runner):
            do {
                let prewarm = Self.prewarmJob(runner, engine: engine)
                let silence = [Float](repeating: 0, count: SpeechAudioFormat.sampleRate)
                try await scheduler.run(.dictationFinal, engine: engine) {
                    try await prewarm()
                    _ = try await runner.transcribe(silence, language: .en)
                }
            } catch {
                transition(engine, to: .failed(description: "warm-up failed: \(error)"), reason: "warm-up failed")
                return
            }
            runners[engine] = runner
            let ms = Int((ContinuousClock.now - start) / .milliseconds(1))
            transition(engine, to: .ready, reason: ms > 1_000 ? "loaded ms=\(ms) compile" : "loaded ms=\(ms)")
            if !keptAlive {
                keptAlive = true
                keepAlive()
            }
        }
    }

    /// Logs the state and a fixed `reason` publicly; a failure's description (which can name the install path) only
    /// privately.
    private func transition(_ engine: SpeechEngineID, to state: SpeechEngineState, reason: String) {
        states[engine] = state
        let name = Self.code(state)
        let id = specs[engine]?.id ?? "none"
        HaloLog.speech.notice(
            "model \(engine.rawValue, privacy: .public) id=\(id, privacy: .public) state=\(name, privacy: .public) reason=\(reason, privacy: .public)"
        )
        if case .failed(let description) = state {
            HaloLog.speech.notice(
                "model \(engine.rawValue, privacy: .public) failure=\(description, privacy: .private)")
        }
    }
}
