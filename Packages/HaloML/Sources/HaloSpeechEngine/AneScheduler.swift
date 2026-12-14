import HaloCore

/// The classes of Core ML work on the Parakeet models (add-speech-service D7; always-on kinds from D32).
public enum AneJobKind: Sendable {
    /// Batch finals, a promoted session's `finish()`, load-time warm-up.
    case dictationFinal
    /// Sliding-window hops while an always-on stretch is open (9 s hop keeps Ultra resident).
    case alwaysOnLive
    /// A history retry or crash-recovery pass over stored audio (add-dictation-history D9): queued, never dropped,
    /// after finals and always-on live, so a live dictation's final never waits behind more than the job running.
    case historyPass
    /// Diarization and SoundAnalysis after an always-on stretch closes.
    case alwaysOnPost
    /// Prewarm and re-warm.
    case background

    var priority: TaskPriority {
        switch self {
        case .dictationFinal: .userInitiated
        case .alwaysOnLive, .historyPass, .background: .utility
        case .alwaysOnPost: .background
        }
    }
}

/// The one place Halo submits Core ML work for the Parakeet models (D7). One job runs at a time; queued finals run
/// before always-on live, then history passes, then post and background, in arrival order within a class; a
/// background job is dropped, never queued, when any job is running or queued or when its engine was used inside
/// the residency window (D6).
public actor AneScheduler {
    /// A use under 2 s ago counts as warm (D6). Not the ANE's 9 to 11 s memory release: in `HaloSpeech.xpc` the
    /// encoder took 37 ms 2 to 2.8 s after its last call and 60 ms 6.5 s after (task 9.3).
    public static let residencyWindow: Duration = .seconds(2)

    private let now: SpeechClock
    private var running = false
    private var waiting: [(kind: AneJobKind, resume: CheckedContinuation<Void, Never>)] = []
    private var lastUses: [SpeechEngineID: ContinuousClock.Instant] = [:]

    public init(clock: @escaping SpeechClock = { .now }) {
        self.now = clock
    }

    /// When `engine` last finished a job, or nil if it never ran one.
    public func lastUse(of engine: SpeechEngineID) -> ContinuousClock.Instant? {
        lastUses[engine]
    }

    // MARK: Test support

    /// The kinds waiting for the slot, in arrival order; tests wait on it instead of sleeping.
    var queuedKinds: [AneJobKind] { waiting.map(\.kind) }

    /// When set (tests only), no job runs below this priority, so an ordering test does not wait on `.background` QoS
    /// under load. Nil in the app and the service.
    @TaskLocal static var minimumJobPriority: TaskPriority?

    /// The priority `run` gives a job of this kind: the kind's own, raised to the minimum a test binds.
    static func jobPriority(for kind: AneJobKind) -> TaskPriority {
        minimumJobPriority.map { max($0, kind.priority) } ?? kind.priority
    }

    /// Runs `job` after the job in flight and any higher-priority jobs queued before it, at the priority of `kind`.
    public func run<T: Sendable>(
        _ kind: AneJobKind, engine: SpeechEngineID, _ job: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        if running {
            await withCheckedContinuation { waiting.append((kind, $0)) }
        } else {
            running = true
        }
        defer { jobEnded(engine: engine) }
        // An unstructured task, not a task group: a group child runs at the caller's priority whatever
        // `addTask(priority:)` says, so a final submitted from a low-priority XPC call would run low. Awaiting the
        // task only escalates it, and cancellation is forwarded.
        let task = Task(priority: Self.jobPriority(for: kind)) { try await job() }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    /// Starts `job` at `priority` unless the scheduler is busy or `engine` is still resident; returns false when
    /// dropped. A failure of `job` is the submitter's to log.
    @discardableResult
    public func submitBackground(
        engine: SpeechEngineID, priority: TaskPriority = .utility,
        job: @escaping @Sendable () async throws -> Void
    ) -> Bool {
        guard !running else { return false }
        if let last = lastUses[engine], now() - last < Self.residencyWindow { return false }
        running = true
        Task(priority: priority) {
            try? await job()
            self.jobEnded(engine: engine)
        }
        return true
    }

    /// Records the engine's use and hands the slot to the first queued final, else always-on live, else a history
    /// pass, else the first queued job.
    private func jobEnded(engine: SpeechEngineID) {
        lastUses[engine] = now()
        guard !waiting.isEmpty else {
            running = false
            return
        }
        let index =
            waiting.firstIndex { $0.kind == .dictationFinal }
            ?? waiting.firstIndex { $0.kind == .alwaysOnLive }
            ?? waiting.firstIndex { $0.kind == .historyPass }
            ?? 0
        waiting.remove(at: index).resume.resume()
    }
}
