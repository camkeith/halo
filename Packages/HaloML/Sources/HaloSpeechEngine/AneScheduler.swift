import HaloCore

/// The classes of Core ML work on the Parakeet models (add-speech-service D7; always-on kinds from D32; meeting kinds
/// from add-meeting-capture D8).
public enum AneJobKind: Sendable {
    /// Batch finals, a promoted session's `finish()`, load-time warm-up.
    case dictationFinal
    /// One live meeting window's decode (P1, never shed): after finals, before always-on live.
    case meetingLive
    /// Sliding-window hops while an always-on stretch is open (9 s hop keeps Ultra resident). No session kind uses
    /// it since always-on became speech flags only (add-always-on D7); the kind and its place in the queue stay.
    case alwaysOnLive
    /// A history retry or crash-recovery pass over stored audio (add-dictation-history D9): queued, never dropped,
    /// after finals and always-on live, so a live dictation's final never waits behind more than the job running.
    case historyPass
    /// Diarization and SoundAnalysis after an always-on stretch closes (P3).
    case alwaysOnPost
    /// One block of the post-meeting pass (P3, the class it shares with `alwaysOnPost`). It runs at `.utility`, not
    /// `.background`: at `.background` the ASR of 10 minutes took 7.6 s against 4.9 s, which breaks the repass budget
    /// and makes a dictation that arrives during a block wait longer (add-meeting-capture task 6.8). The P3 gate, not
    /// the priority, keeps it away from dictation and live meetings.
    case meetingRepass
    /// Prewarm and re-warm.
    case background

    var priority: TaskPriority {
        switch self {
        case .dictationFinal: .userInitiated
        case .meetingLive, .meetingRepass, .alwaysOnLive, .historyPass, .background: .utility
        case .alwaysOnPost: .background
        }
    }

    /// The P3 class: these start only while no dictation and no live meeting session is open (D8).
    var isPostClass: Bool { self == .alwaysOnPost || self == .meetingRepass }
}

/// The one place Halo submits Core ML work for the Parakeet models (D7). One job runs at a time; queued finals run
/// before live meeting windows, then always-on live, then history passes, then the P3 class (always-on post and
/// meeting repass blocks, in arrival order), in arrival order within a class; a background job is dropped, never
/// queued, when any job is running or queued or when its engine was used inside the residency window (D6). A P3 job
/// starts only while `postJobsBlocked` returns false, read again before each one (add-meeting-capture D8); after the
/// last blocking session closes, `dispatchIfIdle()` starts the waiting P3 jobs.
public actor AneScheduler {
    /// A use under 2 s ago counts as warm (D6). Not the ANE's 9 to 11 s memory release: in `HaloSpeech.xpc` the
    /// encoder took 37 ms 2 to 2.8 s after its last call and 60 ms 6.5 s after (task 9.3).
    public static let residencyWindow: Duration = .seconds(2)

    /// The kind of the slot the current task runs inside, nil outside every slot; tests use it to prove a model call
    /// held the slot (add-meeting-capture D8).
    @TaskLocal public static var currentJob: AneJobKind?

    private let now: SpeechClock
    private let postJobsBlocked: @Sendable () -> Bool
    private var running = false
    private var waiting: [(kind: AneJobKind, resume: CheckedContinuation<Void, Never>)] = []
    private var lastUses: [SpeechEngineID: ContinuousClock.Instant] = [:]

    /// `postJobsBlocked` is true while a dictation or a live meeting session is open in the service.
    public init(clock: @escaping SpeechClock = { .now }, postJobsBlocked: @escaping @Sendable () -> Bool = { false }) {
        self.now = clock
        self.postJobsBlocked = postJobsBlocked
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
        if running || (kind.isPostClass && postJobsBlocked()) {
            await withCheckedContinuation { waiting.append((kind, $0)) }
        } else {
            running = true
        }
        defer { jobEnded(engine: engine) }
        // An unstructured task, not a task group: a group child runs at the caller's priority whatever
        // `addTask(priority:)` says, so a final submitted from a low-priority XPC call would run low. Awaiting the
        // task only escalates it, and cancellation is forwarded.
        let task = Task(priority: Self.jobPriority(for: kind)) {
            try await Self.$currentJob.withValue(kind) { try await job() }
        }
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
            try? await Self.$currentJob.withValue(.background) { try await job() }
            self.jobEnded(engine: engine)
        }
        return true
    }

    /// Starts the next eligible queued job when nothing runs; the service calls it when a session that blocks the P3
    /// class closes.
    public func dispatchIfIdle() {
        guard !running else { return }
        startNext()
    }

    /// Records the engine's use and hands the slot to the next eligible job.
    private func jobEnded(engine: SpeechEngineID) {
        lastUses[engine] = now()
        running = false
        startNext()
    }

    /// The first queued final, else live meeting window, else always-on live, else history pass, else the first P3
    /// job while no blocking session is open.
    private func startNext() {
        let index =
            waiting.firstIndex { $0.kind == .dictationFinal }
            ?? waiting.firstIndex { $0.kind == .meetingLive }
            ?? waiting.firstIndex { $0.kind == .alwaysOnLive }
            ?? waiting.firstIndex { $0.kind == .historyPass }
            ?? waiting.firstIndex { !$0.kind.isPostClass }
            ?? (postJobsBlocked() ? nil : waiting.firstIndex { $0.kind.isPostClass })
        guard let index else { return }
        running = true
        waiting.remove(at: index).resume.resume()
    }
}
