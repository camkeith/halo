import CryptoKit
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

/// Polls `condition` for up to five seconds and records an issue if it never holds.
func eventually(
    _ comment: Comment, sourceLocation: SourceLocation = #_sourceLocation, _ condition: @Sendable () async -> Bool
) async {
    let deadline = ContinuousClock.now + .seconds(5)
    while ContinuousClock.now < deadline {
        if await condition() { return }
        try? await Task.sleep(for: .milliseconds(5))
    }
    Issue.record(comment, sourceLocation: sourceLocation)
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
    }

    let calls = Mutex(Calls())
    let transcribeGate: Gate?
    let prewarmGate: Gate?
    let text: @Sendable ([Float]) -> String
    /// Shared by every sliding session this runner opens, so a test can see overlapping appends.
    let appends = AppendTracker()

    let words: @Sendable (_ call: Int, _ samples: [Float]) throws -> [TimedWord]

    init(
        transcribeGate: Gate? = nil, prewarmGate: Gate? = nil,
        text: @escaping @Sendable ([Float]) -> String = { _ in "fake text" },
        words: @escaping @Sendable (_ call: Int, _ samples: [Float]) throws -> [TimedWord] = { _, _ in [] }
    ) {
        self.transcribeGate = transcribeGate
        self.prewarmGate = prewarmGate
        self.text = text
        self.words = words
    }

    func transcribeWords(_ samples: [Float], language: DictationLanguage) async throws -> [TimedWord] {
        let job = AneScheduler.currentJob
        let call = calls.withLock {
            $0.wordInputs.append(samples)
            $0.wordJobs.append(job)
            $0.batchLanguages.append(language)
            return $0.wordInputs.count - 1
        }
        await transcribeGate?.wait()
        return try words(call, samples)
    }

    func transcribe(_ samples: [Float], language: DictationLanguage) async throws -> String {
        let priority = Task.currentPriority
        calls.withLock {
            $0.batchInputs.append(samples)
            $0.batchLanguages.append(language)
            $0.transcribePriorities.append(priority)
        }
        await transcribeGate?.wait()
        return text(samples)
    }

    func makeSlidingSession(language: DictationLanguage) async throws -> any SlidingSession {
        let session = FakeSlidingSession(language: language, appends: appends)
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

/// Records every sample in order, its language, cancellation and the priority of `append` and `finish()`.
final class FakeSlidingSession: SlidingSession {
    struct Calls {
        var samples: [Float] = []
        var appendPriorities: [TaskPriority] = []
        var finishPriority: TaskPriority?
        var cancelled = false
    }

    let language: DictationLanguage
    let calls = Mutex(Calls())
    private let appends: AppendTracker

    init(language: DictationLanguage, appends: AppendTracker = AppendTracker()) {
        self.language = language
        self.appends = appends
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

    func finish() async throws -> String {
        let priority = Task.currentPriority
        return calls.withLock {
            $0.finishPriority = priority
            return "sliding \($0.samples.count)"
        }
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

    func finish() async throws -> (text: String, mode: TranscriptionMode) {
        calls.withLock { $0.finished = true }
        return ("apple text", .batch)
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
        cleanupSpec = spec("s1", Self.cleanupContents)
    }

    /// Stand-ins for the Silero VAD and LocalVQE pins.
    let voiceSpec: ModelSpec
    let echoSpec: ModelSpec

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
