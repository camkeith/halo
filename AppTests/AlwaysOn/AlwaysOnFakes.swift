import Foundation
import HaloCore
import HaloPlatform
import Synchronization

@testable import Halo

struct AlwaysOnTestFailure: Error {}

/// The store seam in memory: every call in order, the samples each conversation holds, and calls that can fail or
/// wait. Nothing is encrypted or written to disk.
final class InMemoryAlwaysOnLibrary: AlwaysOnLibrary {
    enum Call: Equatable {
        case create(String, language: String?, textExpiresAt: Date?)
        case beginPiece(String, startOffsetMs: Int)
        case append(String, samples: Int)
        case dictation(String, Range<Int>)
        case finishPiece(String)
        case finish(String, endedAt: Date)
        case discard(String)
        case zero(String, Range<Int>)
        case again(String)
        case count(textBefore: Date?, audioBefore: Date?)
        case retention(textSeconds: TimeInterval?, audioSeconds: TimeInterval)
        case trashAll
        case eraseAll
    }

    struct Conversation: Equatable {
        var startedAt: Date
        var endedAt: Date?
        /// Samples by their place in the conversation; a gap between pieces has none.
        var samples: [Int: Float] = [:]
        var next = 0
        var audioExpiresAt: Date?
        var trashed = false
    }

    private struct State {
        var calls: [Call] = []
        var conversations: [String: Conversation] = [:]
        var begun = 0
        var failing: Set<String> = []
        var held: Set<String> = []
        var waiters: [(String, CheckedContinuation<Void, Never>)] = []
        var waiting: [AlwaysOnWaitingConversation] = []
        var waitingReads = 0
        var wordless: Set<String> = []
        var unread: Set<String> = []
        var count = 0
        var bytes = 0
    }

    private let state = Mutex(State())

    var calls: [Call] { state.withLock { $0.calls } }
    var conversations: [String: Conversation] { state.withLock { $0.conversations } }
    /// How often the waiting conversations were asked for.
    var waitingReads: Int { state.withLock { $0.waitingReads } }

    /// The next calls named `call` throw until `recover`.
    func fail(_ call: String) { state.withLock { _ = $0.failing.insert(call) } }
    func recover(_ call: String) { state.withLock { _ = $0.failing.remove(call) } }
    /// Calls named `call` wait until `release`.
    func hold(_ call: String) { state.withLock { _ = $0.held.insert(call) } }

    func release(_ call: String) {
        let ready = state.withLock { state -> [CheckedContinuation<Void, Never>] in
            state.held.remove(call)
            let ready = state.waiters.filter { $0.0 == call }.map(\.1)
            state.waiters.removeAll { $0.0 == call }
            return ready
        }
        for waiter in ready { waiter.resume() }
    }

    func setWaiting(_ waiting: [AlwaysOnWaitingConversation]) { state.withLock { $0.waiting = waiting } }
    func setWordless(_ ids: Set<String>) { state.withLock { $0.wordless = ids } }
    /// These have no words and audio that no pass has read, so they are neither discarded nor written.
    func setUnread(_ ids: Set<String>) { state.withLock { $0.unread = ids } }
    func setCount(_ count: Int) { state.withLock { $0.count = count } }
    func setBytes(_ bytes: Int) { state.withLock { $0.bytes = bytes } }

    private func enter(_ name: String, _ call: Call? = nil) async throws {
        if let call { state.withLock { $0.calls.append(call) } }
        await withCheckedContinuation { continuation in
            let waits = state.withLock { state -> Bool in
                guard state.held.contains(name) else { return false }
                state.waiters.append((name, continuation))
                return true
            }
            if !waits { continuation.resume() }
        }
        if state.withLock({ $0.failing.contains(name) }) { throw AlwaysOnTestFailure() }
    }

    func createHeard(id: UUID, startedAt: Date, language: String?, textExpiresAt: Date?) async throws -> String {
        // Named by order, so a test can say which.
        let id = state.withLock { state -> String in
            state.begun += 1
            return "conversation-\(state.begun)"
        }
        try await enter("create", .create(id, language: language, textExpiresAt: textExpiresAt))
        state.withLock { $0.conversations[id] = Conversation(startedAt: startedAt) }
        return id
    }

    func beginHeardPiece(id: String, startOffsetMs: Int, createdAt: Date, audioExpiresAt: Date) async throws {
        try await enter("beginPiece", .beginPiece(id, startOffsetMs: startOffsetMs))
        state.withLock { state in
            state.conversations[id]?.next = startOffsetMs * 16
            state.conversations[id]?.audioExpiresAt = audioExpiresAt
        }
    }

    func appendHeardAudio(id: String, samples: [Float]) async throws {
        try await enter("append", .append(id, samples: samples.count))
        state.withLock { state in
            guard var conversation = state.conversations[id] else { return }
            for sample in samples {
                conversation.samples[conversation.next] = sample
                conversation.next += 1
            }
            state.conversations[id] = conversation
        }
    }

    func addHeardDictation(id: String, samples: Range<Int>) async throws {
        try await enter("dictation", .dictation(id, samples))
    }

    func finishHeardPiece(id: String) async throws { try await enter("finishPiece", .finishPiece(id)) }

    func finishHeard(id: String, endedAt: Date) async throws {
        try await enter("finish", .finish(id, endedAt: endedAt))
        state.withLock { $0.conversations[id]?.endedAt = endedAt }
    }

    /// As the store does: only a conversation without words goes. One no test calls wordless has words, unless
    /// nothing was ever written to it.
    func discardHeard(id: String) async throws -> Bool {
        try await enter("discard", .discard(id))
        return state.withLock { state in
            guard state.wordless.contains(id) || state.conversations[id]?.samples.isEmpty == true else { return false }
            state.conversations[id] = nil
            state.waiting.removeAll { $0.id == id }
            return true
        }
    }

    func zeroHeard(id: String, samples: Range<Int>) async throws {
        try await enter("zero", .zero(id, samples))
        state.withLock { state in
            for sample in samples where state.conversations[id]?.samples[sample] != nil {
                state.conversations[id]?.samples[sample] = 0
            }
        }
    }

    func transcribeHeardAgain(id: String) async throws { try await enter("again", .again(id)) }

    func heardHasWords(id: String) async throws -> Bool {
        try await enter("words")
        return state.withLock { !$0.wordless.contains(id) && !$0.unread.contains(id) }
    }

    func waitingHeard() async throws -> [AlwaysOnWaitingConversation] {
        try await enter("waiting")
        return state.withLock { state in
            state.waitingReads += 1
            return state.waiting
        }
    }

    func heardCount(textBefore: Date?, audioBefore: Date?) async throws -> Int {
        try await enter("count", .count(textBefore: textBefore, audioBefore: audioBefore))
        return state.withLock { $0.count }
    }

    func heardBytes() async throws -> Int {
        try await enter("bytes")
        return state.withLock { $0.bytes }
    }

    func applyHeardWindows(textSeconds: TimeInterval?, audioSeconds: TimeInterval, at instant: Date) async throws {
        try await enter("retention", .retention(textSeconds: textSeconds, audioSeconds: audioSeconds))
    }

    func trashAllHeard(at time: Date) async throws -> [String] {
        try await enter("trashAll", .trashAll)
        return state.withLock { state in
            for id in state.conversations.keys { state.conversations[id]?.trashed = true }
            return Array(state.conversations.keys)
        }
    }

    func deleteAllHeardNow() async throws -> Int {
        try await enter("eraseAll", .eraseAll)
        return state.withLock { state in
            defer { state.conversations = [:] }
            return state.conversations.count
        }
    }
}

/// A recorder that keeps what it was told, in order, and reports what a test sends.
final class FakeAlwaysOnRecorder: AlwaysOnRecording {
    enum Call: Equatable {
        case start
        case stop(UInt64, signalsDelivered: Bool)
        case keyDown(UUID, at: UInt64)
        case settled(UUID, at: UInt64)
        case ownSound(Bool, at: UInt64)
    }

    private struct State {
        var calls: [Call] = []
        var held = false
        var waiters: [CheckedContinuation<Void, Never>] = []
    }

    let events: AsyncStream<AlwaysOnRecorderEvent>
    private let continuation: AsyncStream<AlwaysOnRecorderEvent>.Continuation
    private let state = Mutex(State())
    private let refusesToStart: Bool
    /// Hears of every call as it comes, for the order between recorders and other seams.
    private let heard: @Sendable (Call) -> Void

    init(refusesToStart: Bool = false, holdsStart: Bool = false, heard: @escaping @Sendable (Call) -> Void = { _ in }) {
        self.refusesToStart = refusesToStart
        self.heard = heard
        (events, continuation) = AsyncStream.makeStream(of: AlwaysOnRecorderEvent.self)
        state.withLock { $0.held = holdsStart }
    }

    var calls: [Call] { state.withLock { $0.calls } }
    var stops: Int { calls.count { if case .stop = $0 { true } else { false } } }
    var keyDowns: [UUID] { calls.compactMap { if case .keyDown(let id, _) = $0 { id } else { nil } } }
    var ownSounds: [Bool] { calls.compactMap { if case .ownSound(let playing, _) = $0 { playing } else { nil } } }

    func report(_ event: AlwaysOnRecorderEvent) { continuation.yield(event) }

    /// Lets a held `start()` return.
    func release() {
        let waiters = state.withLock { state in
            state.held = false
            defer { state.waiters = [] }
            return state.waiters
        }
        for waiter in waiters { waiter.resume() }
    }

    private func add(_ call: Call) {
        state.withLock { $0.calls.append(call) }
        heard(call)
    }

    func start() async throws {
        add(.start)
        await withCheckedContinuation { continuation in
            let waits = state.withLock { state -> Bool in
                if state.held { state.waiters.append(continuation) }
                return state.held
            }
            if !waits { continuation.resume() }
        }
        if refusesToStart { throw AlwaysOnTestFailure() }
    }

    func stop(at hostTime: UInt64, signalsDelivered: Bool) async {
        add(.stop(hostTime, signalsDelivered: signalsDelivered))
    }

    func dictation(_ signal: DictationSignal, at hostTime: UInt64) async {
        switch signal {
        case .keyDown(let id, _): add(.keyDown(id, at: hostTime))
        case .settled(let id, _, _, _, _): add(.settled(id, at: hostTime))
        }
    }

    func ownSound(playing: Bool, at hostTime: UInt64) async { add(.ownSound(playing, at: hostTime)) }
}

/// What several seams did, in one order.
final class AlwaysOnOrder: Sendable {
    private let entries = Mutex<[String]>([])
    var all: [String] { entries.withLock { $0 } }
    func note(_ entry: String) { entries.withLock { $0.append(entry) } }
}

/// 100 ms chunks of quiet room or a loud tone, at the instants the test chooses. Host ticks are nanoseconds.
final class ScriptedMicrophone: MeetingMicSource {
    static let base: UInt64 = 5_000_000_000_000

    static func instant(_ seconds: Double) -> UInt64 { base + UInt64(seconds * 1_000_000_000) }

    private let continuation = Mutex<AsyncStream<TimedChunk>.Continuation?>(nil)

    func startInput() throws {}
    func stopInput() { continuation.withLock { $0?.finish() } }

    func timedChunks() -> AsyncStream<TimedChunk> {
        let (stream, continuation) = AsyncStream.makeStream(of: TimedChunk.self)
        self.continuation.withLock { $0 = continuation }
        return stream
    }

    func play(from start: Double, to end: Double, speech: Bool) {
        for tenth in Int(start * 10)..<Int(end * 10) {
            let samples = (0..<1_600).map { sample -> Float in
                let index = tenth * 1_600 + sample
                guard speech else { return index.isMultiple(of: 2) ? 0.0005 : -0.0005 }
                return 0.3 * Float(sin(Double(index) * 2 * .pi * 440 / 16_000)) + 0.001
            }
            let chunk = TimedChunk(samples: samples, hostTime: Self.instant(Double(tenth) / 10))
            continuation.withLock { _ = $0?.yield(chunk) }
        }
    }
}

/// Flags each 256 ms window that is loud, as the voice detector would.
final class LoudnessSpeech: AlwaysOnSpeech {
    private let pending = Mutex<[UUID: [Float]]>([:])

    func beginSession(_ request: SpeechSessionRequest) async throws -> SpeechEngineID { .ultra }

    func appendAudioForUpdate(sessionID: UUID, samples: [Float]) async throws -> LiveTranscriptUpdate {
        let flags = pending.withLock { pending -> [Bool] in
            var held = pending[sessionID, default: []] + samples
            var flags: [Bool] = []
            while held.count >= 4_096 {
                flags.append(held.prefix(4_096).contains { $0 > 0.1 })
                held.removeFirst(4_096)
            }
            pending[sessionID] = held
            return flags
        }
        return LiveTranscriptUpdate(confirmed: [], volatile: "", speech: flags)
    }

    func cancelSession(sessionID: UUID) async {}
}

/// The controller over fakes: no microphone, speech service, store or notification, and its own defaults suite.
@MainActor final class AlwaysOnRig {
    static let builtIn = InputDevice(name: "Built-in", uid: "built-in", transport: .builtIn)
    static let bluetooth = InputDevice(name: "Headset", uid: "headset", transport: .bluetooth)

    /// The Mac as `AlwaysOnEnvironment` reads it.
    var input: InputDevice? = AlwaysOnRig.builtIn
    var session = AlwaysOnEnvironment.Session(locked: false, onConsole: true)
    var freeSpace: Int64 = 100_000_000_000
    var libraryOpen = true
    var speechReady = true
    var termsAccepted = true
    var hostNow: UInt64 = 1_000
    /// False: nothing shows toasts, as in a build without a presenter.
    var showsToasts = true
    /// How the next recorders are made.
    var refusesToStart = false
    var holdsStart = false

    let library = InMemoryAlwaysOnLibrary()
    let rewrites = AlwaysOnRewrites(timebase: MachTimebase(numer: 1, denom: 1))
    /// The 30 s waits between tries of speech recognition.
    let retry = TestClock()
    /// Demand drops and recorder calls, in order.
    let order = AlwaysOnOrder()
    let settings: AlwaysOnSettings
    private(set) var controller: AlwaysOnController!
    private(set) var environment: AlwaysOnEnvironment!
    private(set) var recorders: [FakeAlwaysOnRecorder] = []
    private(set) var toasts: [NoticeCenter.FeatureToast] = []
    private(set) var retired = 0
    private(set) var announced: [String] = []
    private(set) var termsAsked = 0
    /// Each open consent sheet's Turn On button.
    private(set) var consents: [@MainActor () -> Void] = []
    private(set) var log: [String] = []
    private let suite: String
    /// The run before this one: its stored choices go with it.
    private let earlier: AlwaysOnRig?

    /// `earlier` is the last run of Halo, whose stored choices this one reads. `prepare` writes what a run that is
    /// not played here left. `make` builds a recorder of the test's own, and `store` takes the place of `library`.
    init(
        after earlier: AlwaysOnRig? = nil, consented: Bool = true, quitBound: Duration = .seconds(2),
        store: (any AlwaysOnLibrary)? = nil, prepare: (AlwaysOnSettings) -> Void = { _ in },
        make: (@MainActor (AlwaysOnRig) -> any AlwaysOnRecording)? = nil
    ) {
        self.earlier = earlier
        suite = earlier?.suite ?? "io.github.camkeith.halo.always-on-tests.\(UUID().uuidString)"
        settings = AlwaysOnSettings(defaults: UserDefaults(suiteName: suite)!, domain: suite)
        if consented, earlier == nil { settings.recordConsent(at: Date(timeIntervalSince1970: 0)) }
        prepare(settings)
        environment = AlwaysOnEnvironment(
            sources: AlwaysOnEnvironment.Sources(
                events: { AsyncStream { _ in } }, resolvedInput: { [weak self] in self?.input },
                microphoneAllowed: { true }, lid: { .open }, secureInput: { false },
                freeSpace: { [weak self] in self?.freeSpace }, power: { .mains },
                session: { [weak self] in self?.session ?? .unknown },
                tick: { try await Task.sleep(for: .seconds(3_600)) }))
        let clock = retry
        let order = order
        var dependencies = AlwaysOnController.Dependencies(
            settings: settings, environment: environment,
            library: { [weak self] in self?.libraryOpen == true ? store ?? self?.library : nil },
            termsAccepted: { [weak self] in self?.termsAccepted == true },
            askForTerms: { [weak self] in self?.termsAsked += 1 },
            speechReady: { [weak self] in self?.speechReady == true },
            makeRecorder: { [weak self] _ in
                guard let self else { return FakeAlwaysOnRecorder() }
                if let make { return make(self) }
                let number = recorders.count + 1
                let recorder = FakeAlwaysOnRecorder(refusesToStart: refusesToStart, holdsStart: holdsStart) { call in
                    switch call {
                    case .start: order.note("start \(number)")
                    case .stop: order.note("stop \(number)")
                    case .keyDown: order.note("keyDown \(number)")
                    case .settled: order.note("settled \(number)")
                    case .ownSound(let playing, _): order.note("ownSound \(playing) \(number)")
                    }
                }
                recorders.append(recorder)
                return recorder
            },
            dropDemand: { order.note("drop") }, rewrites: rewrites,
            showConsent: { [weak self] in self?.consents.append($0) },
            toast: { [weak self] toast in
                guard let self, showsToasts else { return false }
                toasts.append(toast)
                return true
            },
            retireToast: { [weak self] _ in self?.retired += 1 },
            announce: { [weak self] in self?.announced.append($0) })
        dependencies.now = { Date(timeIntervalSince1970: 1_000) }
        dependencies.hostNow = { [weak self] in self?.hostNow ?? 0 }
        dependencies.log = { [weak self] in self?.log.append($0) }
        dependencies.speechRetry = { try await clock.sleep(for: .seconds(30)) }
        dependencies.quitBound = quitBound
        controller = AlwaysOnController(dependencies)
    }

    isolated deinit { UserDefaults.standard.removePersistentDomain(forName: suite) }

    /// Waits until the serial path has done everything asked of it so far.
    func settle() async { await controller.settle() }

    /// Always-on turned on with its first recorder running.
    static func recording(quitBound: Duration = .seconds(2)) async -> AlwaysOnRig {
        let rig = AlwaysOnRig(quitBound: quitBound)
        rig.controller.turnOn(from: .menu)
        await rig.settle()
        return rig
    }
}
