import CryptoKit
import FluidAudio
import Foundation
import HaloCore
import Synchronization
import Testing

@testable import HaloSpeechEngine

/// Blocks callers of `wait()` until `open()`.
final class Gate: Sendable {
    private let state = Mutex<(isOpen: Bool, waiters: [CheckedContinuation<Void, Never>])>((false, []))

    func wait() async {
        await withCheckedContinuation { continuation in
            let resumeNow = state.withLock { state in
                if state.isOpen { return true }
                state.waiters.append(continuation)
                return false
            }
            if resumeNow { continuation.resume() }
        }
    }

    func open() {
        let waiters = state.withLock { state in
            state.isOpen = true
            defer { state.waiters = [] }
            return state.waiters
        }
        for waiter in waiters { waiter.resume() }
    }
}

/// A counting semaphore for tests: `acquire()` waits until `release()` grants a permit.
final class Permits: Sendable {
    private let state = Mutex<(available: Int, waiters: [CheckedContinuation<Void, Never>])>((0, []))

    func acquire() async {
        await withCheckedContinuation { continuation in
            let resumeNow = state.withLock { state in
                if state.available > 0 {
                    state.available -= 1
                    return true
                }
                state.waiters.append(continuation)
                return false
            }
            if resumeNow { continuation.resume() }
        }
    }

    func release(_ count: Int = 1) {
        let resumed = state.withLock { state -> [CheckedContinuation<Void, Never>] in
            var resumed: [CheckedContinuation<Void, Never>] = []
            for _ in 0..<count {
                if state.waiters.isEmpty { state.available += 1 } else { resumed.append(state.waiters.removeFirst()) }
            }
            return resumed
        }
        for waiter in resumed { waiter.resume() }
    }
}

/// Polls `condition` for up to five seconds and records an issue if it never holds.
func eventually(
    _ comment: Comment, sourceLocation: SourceLocation = #_sourceLocation, _ condition: @Sendable () async -> Bool
) async {
    let deadline = ContinuousClock.now + waitLimit(.seconds(5))
    while ContinuousClock.now < deadline {
        if await condition() { return }
        try? await Task.sleep(for: .milliseconds(5))
    }
    Issue.record(comment, sourceLocation: sourceLocation)
}

/// Observes a low-priority job's result after it finishes so the test cannot donate its priority to the job.
func atLowPriority<T: Sendable>(
    _ operation: @escaping @Sendable () async throws -> T, sourceLocation: SourceLocation = #_sourceLocation
) async throws -> T {
    let finished = Mutex(false)
    let job = Task.detached(priority: .low) {
        defer { finished.withLock { $0 = true } }
        return try await operation()
    }
    defer { job.cancel() }
    let deadline = ContinuousClock.now + waitLimit(.seconds(5))
    while !finished.withLock({ $0 }), ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(5))
    }
    try #require(finished.withLock { $0 }, "Low-priority job did not finish", sourceLocation: sourceLocation)
    return try await job.value
}

/// A clock that moves only when the test says so.
final class ManualClock: Sendable {
    private let start = ContinuousClock.now
    private let offset = Mutex<Duration>(.zero)

    var now: ContinuousClock.Instant { start + offset.withLock { $0 } }

    var read: SpeechClock { { self.now } }

    func advance(by duration: Duration) {
        offset.withLock { $0 += duration }
    }
}

struct FakeError: Error {}

/// Records every call; `transcribeGate` and `prewarmGate` block those calls until opened.
final class FakeRunner: ParakeetRunner {
    struct Calls {
        var batchInputs: [[Float]] = []
        var batchLanguages: [DictationLanguage] = []
        var transcribePriorities: [TaskPriority] = []
        var prewarmCount = 0
        var prewarmPriorities: [TaskPriority] = []
        var slidingSessions: [FakeSlidingSession] = []
        var wordInputs: [[Float]] = []
        /// The scheduler slot each `transcribeWords` call ran inside (nil outside every slot).
        var wordJobs: [AneJobKind?] = []
        /// The scheduler slot of every `transcribe` and `transcribeWords` call, in the order they started.
        var jobOrder: [AneJobKind?] = []
    }

    let calls = Mutex(Calls())
    let transcribeGate: Gate?
    let prewarmGate: Gate?
    let text: @Sendable ([Float]) -> String
    /// Shared by every sliding session this runner opens, so a test can see overlapping appends.
    let appends = AppendTracker()
    /// What each boosted sliding session reports from its windows.
    let slidingReplacements: [BoostReplacement]
    /// The token timings each batch pass returns (add-transcript-player D4).
    let timings: @Sendable ([Float]) -> [TokenTiming]
    /// When set, each batch pass waits for one permit before it returns.
    let permits: Permits?
    /// What each sliding session reports as its speech time.
    let slidingSpeechMilliseconds: Int?

    let words: @Sendable (_ call: Int, _ samples: [Float]) throws -> [TimedWord]

    init(
        transcribeGate: Gate? = nil, prewarmGate: Gate? = nil,
        text: @escaping @Sendable ([Float]) -> String = { _ in "fake text" },
        words: @escaping @Sendable (_ call: Int, _ samples: [Float]) throws -> [TimedWord] = { _, _ in [] },
        slidingReplacements: [BoostReplacement] = [],
        timings: @escaping @Sendable ([Float]) -> [TokenTiming] = { _ in
            [TokenTiming(token: "fake", tokenId: 1, startTime: 0, endTime: 0.1, confidence: 1)]
        },
        permits: Permits? = nil, slidingSpeechMilliseconds: Int? = nil
    ) {
        self.transcribeGate = transcribeGate
        self.prewarmGate = prewarmGate
        self.text = text
        self.slidingReplacements = slidingReplacements
        self.timings = timings
        self.permits = permits
        self.slidingSpeechMilliseconds = slidingSpeechMilliseconds
        self.words = words
    }

    /// Batch timings with one 0.1 s token at each onset, in seconds (add-speech-timing).
    static func onsets(_ starts: [Double]) -> @Sendable ([Float]) -> [TokenTiming] {
        { _ in starts.map { TokenTiming(token: "fake", tokenId: 1, startTime: $0, endTime: $0 + 0.1, confidence: 1) } }
    }

    func transcribeWords(_ samples: [Float], language: DictationLanguage) async throws -> [TimedWord] {
        let job = AneScheduler.currentJob
        let call = calls.withLock {
            $0.wordInputs.append(samples)
            $0.wordJobs.append(job)
            $0.jobOrder.append(job)
            $0.batchLanguages.append(language)
            return $0.wordInputs.count - 1
        }
        await transcribeGate?.wait()
        return try words(call, samples)
    }

    func transcribe(_ samples: [Float], language: DictationLanguage) async throws -> ParakeetPass {
        let priority = Task.currentPriority
        let job = AneScheduler.currentJob
        calls.withLock {
            $0.jobOrder.append(job)
            $0.batchInputs.append(samples)
            $0.batchLanguages.append(language)
            $0.transcribePriorities.append(priority)
        }
        await transcribeGate?.wait()
        await permits?.acquire()
        return ParakeetPass(text: text(samples), tokenTimings: timings(samples))
    }

    func makeSlidingSession(language: DictationLanguage, boost: (any BoostSession)?) async throws
        -> any SlidingSession
    {
        let session = FakeSlidingSession(
            language: language, appends: appends, boost: boost, replacements: slidingReplacements,
            speechMilliseconds: slidingSpeechMilliseconds)
        calls.withLock { $0.slidingSessions.append(session) }
        return session
    }

    func prewarm() async throws {
        let priority = Task.currentPriority
        calls.withLock {
            $0.prewarmCount += 1
            $0.prewarmPriorities.append(priority)
        }
        await prewarmGate?.wait()
    }
}

/// Counts sliding appends that are inside the model call at once. `gate` holds them there.
final class AppendTracker: Sendable {
    struct Counts: Sendable {
        var current = 0
        var max = 0
        var started = 0
    }

    let counts = Mutex(Counts())
    let gate = Mutex<Gate?>(nil)

    /// Marks one append as inside the model call and returns the gate it should wait on.
    func enter() -> Gate? {
        counts.withLock { counts in
            counts.started += 1
            counts.current += 1
            if counts.current > counts.max { counts.max = counts.current }
        }
        return gate.withLock { $0 }
    }

    func leave() { counts.withLock { $0.current -= 1 } }
}

/// Records every sample in order, its language, its boost session, cancellation and the priority of `append` and
/// `finish()`. A boosted session reports `replacements` from its windows; every session reports
/// `speechMilliseconds`.
final class FakeSlidingSession: SlidingSession {
    struct Calls {
        var samples: [Float] = []
        var appendPriorities: [TaskPriority] = []
        var finishPriority: TaskPriority?
        var cancelled = false
    }

    let language: DictationLanguage
    let boost: (any BoostSession)?
    let calls = Mutex(Calls())
    let speechMilliseconds: Int?
    private let appends: AppendTracker
    private let replacements: [BoostReplacement]

    init(
        language: DictationLanguage, appends: AppendTracker = AppendTracker(), boost: (any BoostSession)? = nil,
        replacements: [BoostReplacement] = [], speechMilliseconds: Int? = nil
    ) {
        self.language = language
        self.appends = appends
        self.boost = boost
        self.replacements = replacements
        self.speechMilliseconds = speechMilliseconds
    }

    func append(_ samples: [Float]) async throws {
        let gate = appends.enter()
        await gate?.wait()
        defer { appends.leave() }
        let priority = Task.currentPriority
        calls.withLock {
            $0.samples += samples
            $0.appendPriorities.append(priority)
        }
    }

    func finish() async throws -> (
        text: String, boostReplacements: [BoostReplacement]?, speechMilliseconds: Int?
    ) {
        let priority = Task.currentPriority
        let text = calls.withLock {
            $0.finishPriority = priority
            return "sliding \($0.samples.count)"
        }
        return (text, boost == nil ? nil : replacements, speechMilliseconds)
    }

    func cancel() async {
        calls.withLock { $0.cancelled = true }
    }
}

/// The Apple seam with a fixed set of installed languages.
final class FakeAppleBackend: SpeechRecognizerBackend {
    let languages: Set<DictationLanguage>
    let sessions = Mutex<[FakeAppleSession]>([])

    init(languages: Set<DictationLanguage>) {
        self.languages = languages
    }

    func installedLanguages() async -> Set<DictationLanguage> {
        languages
    }

    func makeSession(language: DictationLanguage) async throws -> any TranscriptionSession {
        let session = FakeAppleSession(language: language)
        sessions.withLock { $0.append(session) }
        return session
    }
}

final class FakeAppleSession: TranscriptionSession {
    struct Calls {
        var samples: [Float] = []
        var finished = false
        var cancelled = false
    }

    let language: DictationLanguage
    let calls = Mutex(Calls())

    init(language: DictationLanguage) {
        self.language = language
    }

    func append(_ samples: [Float]) async {
        calls.withLock { $0.samples += samples }
    }

    func finish() async throws -> (
        text: String, mode: TranscriptionMode, boost: BoostOutcome?, speechMilliseconds: Int?
    ) {
        calls.withLock { $0.finished = true }
        return ("apple text", .batch, nil, nil)
    }

    func cancel() async {
        calls.withLock { $0.cancelled = true }
    }
}

/// Records the directories it is asked to load; returns `runners[engine]`, or throws for `failing` engines.
final class FakeLoader: Sendable {
    let runners: [SpeechEngineID: FakeRunner]
    let failing: Set<SpeechEngineID>
    let gate: Gate?
    let loads = Mutex<[(directory: URL, engine: SpeechEngineID)]>([])

    init(runners: [SpeechEngineID: FakeRunner], failing: Set<SpeechEngineID> = [], gate: Gate? = nil) {
        self.runners = runners
        self.failing = failing
        self.gate = gate
    }

    var load: ParakeetLoader {
        { directory, engine in
            self.loads.withLock { $0.append((directory, engine)) }
            await self.gate?.wait()
            guard !self.failing.contains(engine), let runner = self.runners[engine] else { throw FakeError() }
            return runner
        }
    }
}

/// A temporary model store with few-byte test models standing in for Ultra, v2 and s1-mini, verified by the real
/// `ModelVerifier` (add-speech-service D12).
struct FakeStore {
    let root: URL
    let specs: [SpeechEngineID: ModelSpec]
    let cleanupSpec: ModelSpec

    private static let contents = ["Encoder.mlmodelc/model.mil": "encoder", "parakeet_vocab.json": "{}"]
    private static let cleanupContents = ["s1.gguf": "gguf"]

    init() throws {
        root = FileManager.default.temporaryDirectory.appending(path: "halo-speech-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        func spec(_ name: String, _ contents: [String: String] = Self.contents) -> ModelSpec {
            let files = contents.keys.sorted().map { path in
                let data = Data(contents[path]!.utf8)
                let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
                return ModelFile(path: path, size: Int64(data.count), sha256: digest)
            }
            return ModelSpec(
                id: name, repo: "test/\(name)", revision: String(repeating: "a", count: 40), files: files,
                license: "test", attribution: "test")
        }
        specs = [.ultra: spec("ultra"), .parakeetV2: spec("v2")]
        voiceSpec = spec("silero")
        echoSpec = spec("localvqe")
        separationSpec = spec("speakers")
        cleanupSpec = spec("s1", Self.cleanupContents)
    }

    /// Stand-ins for the Silero VAD and LocalVQE pins.
    let voiceSpec: ModelSpec
    let echoSpec: ModelSpec
    /// Stand-in for the speaker separation pin (add-meeting-speakers).
    let separationSpec: ModelSpec

    /// Writes a meeting model's files into its install directory.
    func install(_ spec: ModelSpec) throws {
        for (path, text) in Self.contents {
            let url = ModelStoreLocation.installDirectory(for: spec, root: root).appending(path: path)
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
    }

    func directory(_ engine: SpeechEngineID) -> URL {
        ModelStoreLocation.installDirectory(for: specs[engine]!, root: root)
    }

    /// Writes the engine's files into its install directory.
    func install(_ engine: SpeechEngineID) throws {
        for (path, text) in Self.contents {
            let url = directory(engine).appending(path: path)
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
    }

    /// Writes the cleanup model's file into its install directory.
    func installCleanup() throws {
        let directory = ModelStoreLocation.installDirectory(for: cleanupSpec, root: root)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for (path, text) in Self.cleanupContents {
            try Data(text.utf8).write(to: directory.appending(path: path))
        }
    }

    func remove() {
        try? FileManager.default.removeItem(at: root)
    }
}

/// Counts calls of the engine's `keepAlive` hook.
final class CallCounter: Sendable {
    let count = Mutex(0)

    var hook: @Sendable () -> Void { { self.count.withLock { $0 += 1 } } }
}

/// A voice detector whose streams call a window speech when `speech` says so; counts streams and windows.
final class FakeVoice: VoiceActivityDetector {
    struct Counts {
        var streams = 0
        var windows = 0
    }

    let counts = Mutex(Counts())
    let speech: @Sendable ([Float]) -> Bool

    /// By default a window is speech when its first sample is at least 0.3.
    init(speech: @escaping @Sendable ([Float]) -> Bool = { ($0.first ?? 0) >= 0.3 }) {
        self.speech = speech
    }

    func makeStream() async -> any VoiceActivityStream {
        counts.withLock { $0.streams += 1 }
        return FakeVoiceStream(detector: self)
    }

    final class FakeVoiceStream: VoiceActivityStream {
        let detector: FakeVoice

        init(detector: FakeVoice) {
            self.detector = detector
        }

        func isSpeech(_ window: [Float]) async throws -> Bool {
            #expect(window.count == 4_096)
            detector.counts.withLock { $0.windows += 1 }
            return detector.speech(window)
        }
    }
}
/// A boost session that returns `result` from batch rescoring and runs `onRescore` first.
final class FakeBoostSession: BoostSession {
    struct Rescore: Sendable {
        var text: String
        var tokenCount: Int
        var sampleCount: Int
    }

    let termCount: Int
    let result: BoostRescore?
    let onRescore: @Sendable () async -> Void
    let rescores = Mutex<[Rescore]>([])

    init(termCount: Int = 1, result: BoostRescore? = nil, onRescore: @escaping @Sendable () async -> Void = {}) {
        self.termCount = termCount
        self.result = result
        self.onRescore = onRescore
    }

    func rescore(text: String, tokenTimings: [TokenTiming], audioSamples: [Float]) async -> BoostRescore? {
        let rescore = Rescore(text: text, tokenCount: tokenTimings.count, sampleCount: audioSamples.count)
        rescores.withLock { $0.append(rescore) }
        await onRescore()
        return result
    }

    func configure(_ manager: SlidingWindowAsrManager) async throws {}
}

/// A loaded boosting model: records each vocabulary and its thresholds, waits on `gate` and returns `session`.
final class FakeBoostModel: BoostModel {
    struct Build: Sendable {
        var terms: [BoostTerm]
        var thresholds: VocabularyBoostingSession.Thresholds
    }

    let session: FakeBoostSession?
    let gate: Gate?
    let builds = Mutex<[Build]>([])

    init(session: FakeBoostSession? = FakeBoostSession(), gate: Gate? = nil) {
        self.session = session
        self.gate = gate
    }

    func makeSession(terms: [BoostTerm], thresholds: VocabularyBoostingSession.Thresholds) async throws
        -> (any BoostSession)?
    {
        builds.withLock { $0.append(Build(terms: terms, thresholds: thresholds)) }
        await gate?.wait()
        return session
    }
}

/// Records each directory it loads; returns `model`, or throws when `failing`. Keeps only a weak reference to what it
/// returned, so a test can see the engine release it.
final class FakeBoostBackend: BoostBackend {
    final class Weak: @unchecked Sendable {
        weak var model: FakeBoostModel?
    }

    let makeModel: @Sendable () -> FakeBoostModel
    let failing: Bool
    let loads = Mutex<[URL]>([])
    let lastLoaded = Weak()

    init(failing: Bool = false, makeModel: @escaping @Sendable () -> FakeBoostModel = { FakeBoostModel() }) {
        self.failing = failing
        self.makeModel = makeModel
    }

    func load(from directory: URL) async throws -> any BoostModel {
        loads.withLock { $0.append(directory) }
        if failing { throw FakeError() }
        let model = makeModel()
        lastLoaded.model = model
        return model
    }
}

extension FakeStore {
    /// A few-byte stand-in for the boosting model, verified by the real `ModelVerifier`.
    static let boostContents = ["AudioEncoder.mlmodelc/model.mil": "ctc", "vocab.json": "{}"]

    var boostSpec: ModelSpec {
        let files = Self.boostContents.keys.sorted().map { path in
            let data = Data(Self.boostContents[path]!.utf8)
            let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            return ModelFile(path: path, size: Int64(data.count), sha256: digest)
        }
        return ModelSpec(
            id: "ctc", repo: "test/ctc", revision: String(repeating: "b", count: 40), files: files, license: "test",
            attribution: "test")
    }

    var boostDirectory: URL { ModelStoreLocation.installDirectory(for: boostSpec, root: root) }

    /// Writes the boosting stand-in's files; `corrupt` flips one file's content.
    func installBoost(corrupt: Bool = false) throws {
        for (path, text) in Self.boostContents {
            let url = boostDirectory.appending(path: path)
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data((corrupt && path == "vocab.json" ? "{x" : text).utf8).write(to: url)
        }
    }
}
/// Counts cleanup loads; `gate` holds them, `failing` makes them throw. A loaded runner echoes the request upper-cased.
final class FakeCleanupLoader: Sendable {
    struct Runner: CleanupRunner {
        func generate(_ request: CleanupModelRequest, arrival: ContinuousClock.Instant) async -> CleanupModelReply {
            CleanupModelReply(text: request.text.uppercased(), failure: nil, modelMilliseconds: 5)
        }
    }

    let calls = Mutex(0)
    let failing: Mutex<Bool>
    let gate: Gate?

    init(failing: Bool = false, gate: Gate? = nil) {
        self.failing = Mutex(failing)
        self.gate = gate
    }

    var load: CleanupLoader {
        { _, _ in
            self.calls.withLock { $0 += 1 }
            await self.gate?.wait()
            if self.failing.withLock({ $0 }) { throw FakeError() }
            return Runner()
        }
    }
}

/// An echo canceller whose streams behave like LocalVQE's timing: output is aligned with input but delivered one
/// 256-sample hop late, in whole 4,096-sample calls, and `flush()` returns the rest. Each output sample is the input
/// minus the reference, so a test can see which samples went through it. Records every stream's input.
final class FakeEcho: EchoCanceller {
    let streams = Mutex<[FakeEchoStream]>([])

    func makeStream() async throws -> any EchoStream {
        let stream = FakeEchoStream()
        streams.withLock { $0.append(stream) }
        return stream
    }

    final class FakeEchoStream: EchoStream {
        struct State {
            var mic: [Float] = []
            var reference: [Float] = []
            var pending: [Float] = []
            var emitted = 0
            var flushed = false
        }

        let state = Mutex(State())

        func enhance(mic: [Float], reference: [Float]) async throws -> [Float] {
            state.withLock { state in
                state.mic += mic
                state.reference += reference
                state.pending += zip(mic, reference).map { $0 - $1 }
                // Whole 4,096-sample calls complete; each returns its samples less the one-hop delay line.
                let ready = (state.mic.count / 4_096) * 4_096 - 256
                guard ready > state.emitted else { return [] }
                let count = ready - state.emitted
                defer {
                    state.pending.removeFirst(count)
                    state.emitted = ready
                }
                return Array(state.pending.prefix(count))
            }
        }

        func flush() async throws -> [Float] {
            state.withLock { state in
                state.flushed = true
                defer {
                    state.emitted += state.pending.count
                    state.pending = []
                }
                return state.pending
            }
        }
    }
}

/// Counts loader calls of a meeting model and returns `model`.
final class MeetingModelLoader<Model: Sendable>: Sendable {
    let model: Model
    let directories = Mutex<[URL]>([])

    init(_ model: Model) {
        self.model = model
    }

    var load: @Sendable (URL) async throws -> Model {
        { directory in
            self.directories.withLock { $0.append(directory) }
            return self.model
        }
    }
}

/// A `CleanupModel` with a fixed reply that records each request.
final class FakeCleanupModel: CleanupModel {
    let reply: CleanupModelReply
    let requests = Mutex<[CleanupModelRequest]>([])

    init(reply: CleanupModelReply) {
        self.reply = reply
    }

    func generate(_ request: CleanupModelRequest) async -> CleanupModelReply {
        requests.withLock { $0.append(request) }
        return reply
    }
}

/// A speaker separation that returns fixed turns, or, with `waitsForCancel`, runs until its gate is cancelled
/// (add-meeting-speakers D3, D4). Records the sample count of each run.
final class FakeSeparation: SpeakerSeparation {
    struct Calls {
        var sampleCounts: [Int] = []
        var sawCancel = false
        var ended = false
    }

    let calls = Mutex(Calls())
    let waitsForCancel: Bool
    let result: @Sendable ([Int16]) throws -> [SpeakerTurn]

    init(waitsForCancel: Bool = false, result: @escaping @Sendable ([Int16]) throws -> [SpeakerTurn] = { _ in [] }) {
        self.waitsForCancel = waitsForCancel
        self.result = result
    }

    func turns(in samples: [Int16], gate: SeparationGate) async throws -> [SpeakerTurn] {
        calls.withLock { $0.sampleCounts.append(samples.count) }
        defer { calls.withLock { $0.ended = true } }
        if waitsForCancel {
            while !gate.isCancelled { try await Task.sleep(for: .milliseconds(5)) }
            calls.withLock { $0.sawCancel = true }
            throw CancellationError()
        }
        return try result(samples)
    }
}
