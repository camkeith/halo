import Foundation
import HaloCore
import HaloModels
import HaloPlatform
import Observation
import Synchronization
import Testing

@testable import Halo

/// The model self-test orchestrator with fakes (add-model-self-test D14): a fake speech service, a fake sample, fake
/// quiet gates, a test clock and a `UserDefaults(suiteName:)` store. Nothing touches the real service, the
/// synthesizer, the model store or the app's defaults. Every wait has a 5 s deadline.
@Suite @MainActor struct ModelSelfTestsTests {
    private static let ultra = ModelRegistry.parakeetUltra.id
    private static let v2 = ModelRegistry.parakeetV2.id
    private static let s1 = ModelRegistry.s1MiniQ4KM.id
    private static let apple = ModelSelfTestStore.appleSpeechID
    private static let installed = ModelReadiness.ready(URL(filePath: "/nonexistent"))
    /// Keeps every word the rules keep, so the output guard accepts it.
    private nonisolated static let goodCleanup = "This is a quick check that cleanup works on this computer."

    @Test func probeWaitsOnlyForInstalledModelsWithChecks() {
        let ctc = ModelRegistry.parakeetCtc110m.id
        let readiness: [ModelSpec.ID: ModelReadiness] = [
            Self.ultra: Self.installed, Self.s1: Self.installed, Self.v2: .verifying,
            ctc: Self.installed, Self.apple: Self.installed,
        ]
        #expect(ModelSelfTests.installedCheckIDs(readiness: readiness) == [Self.ultra, Self.s1])
        #expect(ModelSelfTests.installedCheckIDs(readiness: [ctc: Self.installed]).isEmpty)
    }

    @MainActor @Observable final class FakeInstalls: SelfTestInstalls {
        var readiness: [ModelSpec.ID: ModelReadiness] = [:]
        var installCompletions: [ModelSpec.ID: Int] = [:]
    }

    @MainActor final class FakeGate {
        private(set) var held = false
        private let stream: AsyncStream<Bool>
        private let continuation: AsyncStream<Bool>.Continuation
        private var trackedIterator: AsyncStream<Bool>.Iterator?
        private(set) var changeRequests = 0

        init() {
            (stream, continuation) = AsyncStream.makeStream(of: Bool.self)
        }

        var gate: QuietGate { QuietGate(isHeld: { [unowned self] in held }, heldChanges: stream) }

        /// Each next request acknowledges that the listener handled the preceding event.
        var trackedGate: QuietGate {
            QuietGate(
                isHeld: { [unowned self] in held },
                heldChanges: AsyncStream(unfolding: { [weak self] in await self?.nextTrackedChange() }))
        }

        private func nextTrackedChange() async -> Bool? {
            changeRequests += 1
            var iterator = trackedIterator ?? stream.makeAsyncIterator()
            let change = await iterator.next(isolation: MainActor.shared)
            trackedIterator = iterator
            return change
        }

        func set(_ held: Bool) {
            self.held = held
            continuation.yield(held)
        }
    }

    /// The speech service: records every call. `finish` advances the clock by `finishLatency` and answers the
    /// session's engine's transcript; `cleanup` advances it by the next `cleanupLatencies` entry.
    final class FakeService: SpeechStatusSource {
        struct State {
            var status = SpeechServiceStatus(engines: [:], appleLanguages: [])
            var prepares = 0
            var restartsFailedUltra = false
            var statusReads = 0
            var begins: [SpeechSessionRequest] = []
            var sessions: [UUID: SpeechEngineID] = [:]
            var appendCalls = 0
            var finishes = 0
            var cancels: [UUID] = []
            var transcripts: [SpeechEngineID: String] = [:]
            var holdAppend = false
            var holdFinish = false
            var appendWaiter: CheckedContinuation<Void, Never>?
            var finishWaiter: CheckedContinuation<Void, Never>?
            var cleanupDeadlines: [Int] = []
            var cleanupReply: @Sendable (CleanupModelRequest) -> CleanupModelReply = { _ in
                CleanupModelReply(text: ModelSelfTestsTests.goodCleanup, failure: nil, modelMilliseconds: 50)
            }
            var cleanupLatencies: [Duration] = [.milliseconds(500), .milliseconds(190)]
            var events: [String] = []
        }

        let state = Mutex(State())
        /// Every answer reaches it, as the client's do.
        let latest = LatestSpeechStatus()
        let clock: TestClock
        let finishLatency = Duration.milliseconds(71)

        init(clock: TestClock) {
            self.clock = clock
        }

        func read<T: Sendable>(_ body: (State) -> T) -> T { state.withLock { body($0) } }
        func update(_ body: (inout State) -> Void) { state.withLock { body(&$0) } }

        func releaseAppend() {
            state.withLock { state -> CheckedContinuation<Void, Never>? in
                state.holdAppend = false
                defer { state.appendWaiter = nil }
                return state.appendWaiter
            }?.resume()
        }

        func releaseFinish(holdNext: Bool = false) {
            state.withLock { state -> CheckedContinuation<Void, Never>? in
                state.holdFinish = holdNext
                defer { state.finishWaiter = nil }
                return state.finishWaiter
            }?.resume()
        }

        func prepare() async -> SpeechServiceStatus {
            let answer = state.withLock { state in
                state.prepares += 1
                if state.restartsFailedUltra, case .failed? = state.status.engines[.ultra] {
                    state.status.engines[.ultra] = .loading
                }
                return state.status
            }
            latest.note(answer)
            return answer
        }

        func status() async -> SpeechServiceStatus {
            let answer = state.withLock { state in
                state.statusReads += 1
                return state.status
            }
            latest.note(answer)
            return answer
        }

        var service: SelfTestService {
            SelfTestService(
                latest: latest, prepare: { [self] in await prepare() },
                status: { [self] in await status() },
                begin: { [self] request in
                    state.withLock { state in
                        state.begins.append(request)
                        state.events.append("begin")
                        let engine = request.preferredEngine ?? .ultra
                        state.sessions[request.sessionID] = engine
                        return engine
                    }
                },
                append: { [self] _, _ in
                    state.withLock { $0.appendCalls += 1 }
                    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                        state.withLock { state -> CheckedContinuation<Void, Never>? in
                            guard state.holdAppend else { return continuation }
                            state.appendWaiter = continuation
                            return nil
                        }?.resume()
                    }
                },
                finish: { [self] sessionID in
                    state.withLock { $0.finishes += 1 }
                    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                        state.withLock { state -> CheckedContinuation<Void, Never>? in
                            guard state.holdFinish else { return continuation }
                            state.finishWaiter = continuation
                            return nil
                        }?.resume()
                    }
                    clock.advance(by: finishLatency)
                    return state.withLock { state in
                        let engine = state.sessions[sessionID] ?? .ultra
                        let text = state.transcripts[engine] ?? ModelSelfTestSample.sentence
                        return Transcript(
                            text: text, engine: engine, language: .en, mode: .batch, audioMilliseconds: 4_450,
                            decodeMilliseconds: 60)
                    }
                },
                cancel: { [self] sessionID in state.withLock { $0.cancels.append(sessionID) } },
                cleanup: { [self] request in
                    let (reply, latency) = state.withLock { state in
                        state.cleanupDeadlines.append(request.deadlineMilliseconds)
                        state.events.append("cleanup")
                        let latency = state.cleanupLatencies.isEmpty ? .zero : state.cleanupLatencies.removeFirst()
                        return (state.cleanupReply(request), latency)
                    }
                    clock.advance(by: latency)
                    return reply
                })
        }
    }

    @MainActor final class Harness {
        let clock = TestClock()
        let service: FakeService
        let installs = FakeInstalls()
        let quiet = FakeGate()
        let tryIt = FakeGate()
        let suiteName = "ModelSelfTestsTests.\(UUID().uuidString)"
        let defaults: UserDefaults
        var pin: SpeechEngineID?
        var language = DictationLanguage.en
        /// 4.375 s at 16 kHz: five appends.
        var sample: Result<[Float], SelfTestSampleError> = .success([Float](repeating: 0.1, count: 70_000))
        private(set) var model: ModelSelfTests!

        init(readiness: [ModelSpec.ID: ModelReadiness] = [ModelSelfTestsTests.ultra: ModelSelfTestsTests.installed]) {
            service = FakeService(clock: clock)
            defaults = UserDefaults(suiteName: suiteName)!
            installs.readiness = readiness
            service.update {
                $0.status = SpeechServiceStatus(engines: [.ultra: .ready, .parakeetV2: .ready], appleLanguages: [])
                $0.status.cleanup = .ready
            }
        }

        func makeStore(osBuild: String = "25B78") -> ModelSelfTestStore {
            ModelSelfTestStore(defaults: defaults, osBuild: osBuild, appBuild: "1")
        }

        /// Model ids `onFailure` reported, in order.
        private(set) var reportedFailures: [String] = []

        /// Results an earlier launch stored, by engine.
        func store(_ outcomes: [SpeechEngineID: ModelSelfTestRecord.Outcome], osBuild: String = "25B78") {
            let store = makeStore(osBuild: osBuild)
            for (engine, outcome) in outcomes {
                let id = ModelSelfTests.modelID(for: engine)
                store.save(ModelSelfTestRecord(modelID: id, stamp: store.currentStamp(for: id), outcome: outcome))
            }
        }

        @discardableResult func start(osBuild: String = "25B78", quietGate: QuietGate? = nil) -> ModelSelfTests {
            let model = make(osBuild: osBuild, quietGate: quietGate)
            model.start()
            return model
        }

        /// The checks as the app creates them, before the launch `refresh()` ends and `start()` runs.
        func make(osBuild: String = "25B78", quietGate: QuietGate? = nil) -> ModelSelfTests {
            let model = ModelSelfTests(
                installs: installs, service: service.service, store: makeStore(osBuild: osBuild),
                quiet: quietGate ?? quiet.gate,
                tryIt: tryIt.gate, speechPin: { [unowned self] in pin }, language: { [unowned self] in language },
                makeSample: { [unowned self] in try sample.get() }, clock: clock)
            model.onFailure = { [unowned self] in reportedFailures.append($0) }
            self.model = model
            return model
        }

        var begins: Int { service.read { $0.begins.count } }
        func phase(_ id: String) -> ModelCheckPhase? { model.checks[id] }

        func cleanUp() {
            defaults.removePersistentDomain(forName: suiteName)
        }
    }

    private static func passed(_ ms: Int?, _ engine: SpeechEngineID?) -> ModelCheckPhase {
        .passed(milliseconds: ms, engine: engine)
    }

    /// Lets the model's tasks run.
    private func settle() async {
        for _ in 0..<50 { await Task.yield() }
    }

    // MARK: Speech check (D2)

    @Test("install then pass") func installThenPass() async {
        let harness = Harness()
        defer { harness.cleanUp() }
        harness.installs.installCompletions[Self.ultra] = 1
        harness.start()
        #expect(await eventually { harness.phase(Self.ultra) == Self.passed(71, .ultra) })
        let request = harness.service.read { $0.begins.first }
        #expect(request?.kind == .selfTest)
        #expect(request?.preferredEngine == .ultra)
        #expect(request?.language == .en)
        #expect(harness.service.read { $0.appendCalls } == 5)
        #expect(harness.service.read { $0.prepares } == 1)
        let stored = harness.makeStore().records[Self.ultra]
        #expect(stored?.outcome == .passed(milliseconds: 71, engine: .ultra))
        #expect(stored?.stamp == harness.makeStore().currentStamp(for: Self.ultra))
    }

    @Test("mismatch fails") func mismatchFails() async {
        let harness = Harness()
        defer { harness.cleanUp() }
        harness.service.update { $0.transcripts[.ultra] = "hello there how are you" }
        harness.start()
        #expect(await eventually { harness.phase(Self.ultra) == .failed(.transcriptMismatch) })
        // A lasting failure tells the app once, so it can show its in-app notice (D11).
        #expect(harness.reportedFailures == [Self.ultra])
    }

    @Test("load failure is recorded on the first status read") func loadFailureOnFirstRead() async {
        let harness = Harness()
        defer { harness.cleanUp() }
        harness.service.update { $0.status.engines[.ultra] = .failed(description: "compile") }
        harness.start()
        #expect(await eventually { harness.phase(Self.ultra) == .failed(.loadFailed) })
        #expect(harness.service.read { $0.statusReads } == 1)
        #expect(harness.service.read { $0.prepares } == 1)
        #expect(harness.begins == 0)
    }

    @Test("a Settings status refresh leaves a failed load visible to the check")
    func settingsRefreshDoesNotRestartLoad() async throws {
        let harness = Harness()
        defer { harness.cleanUp() }
        harness.service.update {
            $0.restartsFailedUltra = true
            $0.status.engines[.ultra] = .loading
        }
        harness.start()
        try #require(await eventually { harness.clock.sleepers == 1 })
        harness.service.update { $0.status.engines[.ultra] = .failed(description: "compile") }

        #expect(harness.model.isChecking)
        let status = await AppDelegate.refreshSpeechStatus(harness.service, checking: harness.model.isChecking)
        #expect(status?.engines[.ultra] == .failed(description: "compile"))
        harness.clock.advance(by: .seconds(181))
        #expect(await eventually { harness.phase(Self.ultra)?.isFailed == true })
        #expect(harness.phase(Self.ultra) == .failed(.loadFailed))
        #expect(harness.makeStore().records[Self.ultra]?.outcome == .failed(.loadFailed))
        #expect(harness.service.read { $0.prepares } == 1)

        // With no check waiting, Settings starts a load that is not running, as `prepare` always did.
        #expect(!harness.model.isChecking)
        _ = await AppDelegate.refreshSpeechStatus(harness.service, checking: harness.model.isChecking)
        #expect(harness.service.read { $0.prepares } == 2)
    }

    @Test("load timeout") func loadTimeout() async {
        let harness = Harness()
        defer { harness.cleanUp() }
        harness.service.update { $0.status.engines[.ultra] = .loading }
        harness.start()
        #expect(await eventually { harness.clock.sleepers > 0 })
        guard case .checking? = harness.phase(Self.ultra) else {
            Issue.record("Ultra should be checking while it loads")
            return
        }
        harness.clock.advance(by: .seconds(181))
        #expect(await eventually { harness.phase(Self.ultra) == .failed(.loadTimedOut) })
        // A load that outlasted the wait says nothing lasting about the model: nothing is stored, and no notice.
        #expect(harness.makeStore().records[Self.ultra] == nil)
        #expect(harness.reportedFailures.isEmpty)
    }

    @Test("a connection failure is not stored and the next launch checks again")
    func connectionFailureChecksAgainNextLaunch() async {
        let harness = Harness()
        defer { harness.cleanUp() }
        let failing = harness.service.service
        let model = ModelSelfTests(
            installs: harness.installs,
            service: SelfTestService(
                latest: failing.latest, prepare: { throw CancellationError() }, status: failing.status,
                begin: failing.begin,
                append: failing.append, finish: failing.finish, cancel: failing.cancel, cleanup: failing.cleanup),
            store: harness.makeStore(), quiet: harness.quiet.gate, tryIt: harness.tryIt.gate, speechPin: { nil },
            language: { .en }, makeSample: { [Float](repeating: 0.1, count: 16_000) }, clock: harness.clock)
        model.start()
        #expect(await eventually { model.checks[Self.ultra] == .failed(.connection) })
        #expect(harness.makeStore().records[Self.ultra] == nil)
        harness.start()
        #expect(await eventually { harness.phase(Self.ultra) == Self.passed(71, .ultra) })
        #expect(harness.makeStore().records[Self.ultra]?.outcome == .passed(milliseconds: 71, engine: .ultra))
    }

    /// The speech client fails a session at once when its service dies (QA RES-4). That says nothing about the model.
    @Test("a session lost with its service is not stored and raises no notice") func lostSessionIsNotStored() async {
        let harness = Harness()
        defer { harness.cleanUp() }
        let failing = harness.service.service
        let model = ModelSelfTests(
            installs: harness.installs,
            service: SelfTestService(
                latest: failing.latest, prepare: failing.prepare, status: failing.status, begin: failing.begin,
                append: failing.append,
                finish: { _ in throw SpeechServiceError.sessionNotFound }, cancel: failing.cancel,
                cleanup: failing.cleanup),
            store: harness.makeStore(), quiet: harness.quiet.gate, tryIt: harness.tryIt.gate, speechPin: { nil },
            language: { .en }, makeSample: { [Float](repeating: 0.1, count: 16_000) }, clock: harness.clock)
        var failures: [String] = []
        model.onFailure = { failures.append($0) }
        model.start()
        #expect(await eventually { model.checks[Self.ultra] == .failed(.connection) })
        #expect(harness.makeStore().records[Self.ultra] == nil)
        #expect(failures.isEmpty)
    }

    @Test("a registry model with no check gets no check, prepare or record") func modelWithoutACheckIsSkipped()
        async
    {
        let other = ModelRegistry.parakeetCtc110m.id
        let harness = Harness(readiness: [Self.ultra: Self.installed, other: Self.installed])
        defer { harness.cleanUp() }
        harness.installs.installCompletions[other] = 1
        let model = harness.start()
        #expect(await eventually { harness.phase(Self.ultra) == Self.passed(71, .ultra) })
        model.checkAgain(other)
        await settle()
        #expect(model.checks[other] == nil)
        #expect(harness.service.read { $0.prepares } == 1)
        #expect(harness.makeStore().records[other] == nil)
    }

    @Test("no English voice passes without a time") func noVoicePassesWithoutATime() async {
        let harness = Harness()
        defer { harness.cleanUp() }
        harness.sample = .failure(.noVoice)
        harness.start()
        #expect(await eventually { harness.phase(Self.ultra) == Self.passed(nil, .ultra) })
        #expect(harness.begins == 0)
        // Nothing ran through the model, so the next launch tries again.
        #expect(harness.makeStore().records[Self.ultra] == nil)
    }

    @Test("a synthesis error checks again", arguments: [SelfTestSampleError.timedOut, .empty])
    func synthesisErrorChecksAgain(_ error: SelfTestSampleError) async throws {
        let harness = Harness()
        defer { harness.cleanUp() }
        let usableSample = harness.sample
        harness.sample = .failure(error)
        harness.start()
        try #require(await eventually { harness.phase(Self.ultra) == .queued && harness.clock.sleepers == 1 })
        #expect(harness.begins == 0)
        #expect(harness.makeStore().records[Self.ultra] == nil)

        harness.sample = usableSample
        harness.clock.advance(by: .seconds(5))
        #expect(await eventually { harness.phase(Self.ultra) == Self.passed(71, .ultra) })
        #expect(harness.begins == 1)
        #expect(harness.makeStore().records[Self.ultra]?.outcome == .passed(milliseconds: 71, engine: .ultra))
    }

    @Test(
        "a sample that keeps failing passes without a time after two more tries",
        arguments: [
            SelfTestSampleError.timedOut, .empty,
        ])
    func repeatedSynthesisErrorPassesWithoutATime(_ error: SelfTestSampleError) async throws {
        let harness = Harness()
        defer { harness.cleanUp() }
        harness.sample = .failure(error)
        harness.start()
        try #require(await eventually { harness.phase(Self.ultra) == .queued && harness.clock.sleepers == 1 })
        harness.clock.advance(by: .seconds(5))
        try #require(await eventually { harness.phase(Self.ultra) == .queued && harness.clock.sleepers == 1 })
        harness.clock.advance(by: .seconds(10))
        // The third failure ends the check: the engine's ready state is the proof, and Try it stops waiting.
        #expect(await eventually { harness.phase(Self.ultra) == Self.passed(nil, .ultra) })
        #expect(harness.begins == 0)
        #expect(harness.makeStore().records[Self.ultra] == nil)
    }

    // MARK: Triggers (D6)

    @Test("stale stamp re-runs once and a matching record runs nothing") func staleStampRerunsOnce() async {
        let harness = Harness()
        defer { harness.cleanUp() }
        harness.makeStore(osBuild: "25A00").save(
            ModelSelfTestRecord(
                modelID: Self.ultra, stamp: harness.makeStore(osBuild: "25A00").currentStamp(for: Self.ultra),
                outcome: .passed(milliseconds: 50, engine: .ultra)))
        harness.start()
        #expect(await eventually { harness.phase(Self.ultra) == Self.passed(71, .ultra) })
        #expect(harness.begins == 1)
        #expect(harness.makeStore().records[Self.ultra]?.stamp.osBuild == "25B78")
        harness.start()
        await settle()
        #expect(harness.phase(Self.ultra) == Self.passed(71, .ultra))
        #expect(harness.begins == 1)
    }

    // MARK: Getting ready after a macOS update (D16)

    private func saveRecord(_ harness: Harness, stamp: ModelSelfTestStamp, id: String = ModelSelfTestsTests.ultra) {
        harness.makeStore().save(
            ModelSelfTestRecord(modelID: id, stamp: stamp, outcome: .passed(milliseconds: 50, engine: .ultra)))
    }

    @Test("an OS update marks the recompile until the engine is ready") func osUpdateMarksTheRecompile() async throws {
        let harness = Harness()
        defer { harness.cleanUp() }
        saveRecord(harness, stamp: harness.makeStore(osBuild: "25A00").currentStamp(for: Self.ultra))
        harness.service.update {
            $0.status.engines[.ultra] = .loading
            $0.status.appleLanguages = [.en]
        }
        let model = harness.start()
        #expect(model.gettingReadyAfterUpdate(pin: nil))
        try #require(await eventually { harness.clock.sleepers > 0 })
        #expect(model.gettingReadyAfterUpdate(pin: nil))
        // A pin on Apple Speech means the dictation never waited on Parakeet Ultra.
        #expect(model.gettingReadyAfterUpdate(pin: .appleSpeech) == false)
        harness.service.update { $0.status.engines[.ultra] = .ready }
        harness.clock.advance(by: .seconds(1))
        #expect(await eventually { model.gettingReadyAfterUpdate(pin: nil) == false })
        #expect(await eventually { harness.phase(Self.ultra) == Self.passed(71, .ultra) })
    }

    @Test("an app build or revision change is not a recompile") func appBuildChangeIsNotARecompile() async {
        let harness = Harness()
        defer { harness.cleanUp() }
        var stamp = harness.makeStore().currentStamp(for: Self.ultra)
        stamp.appBuild = "0"
        saveRecord(harness, stamp: stamp)
        harness.service.update { $0.status.engines[.ultra] = .loading }
        let model = harness.start()
        #expect(harness.phase(Self.ultra) != nil)
        #expect(model.gettingReadyAfterUpdate(pin: nil) == false)
    }

    @Test("a recompile of an engine dictation does not use shows nothing")
    func otherEngineRecompileShowsNothing() async {
        let harness = Harness(readiness: [Self.ultra: Self.installed, Self.v2: Self.installed])
        defer { harness.cleanUp() }
        let old = harness.makeStore(osBuild: "25A00")
        saveRecord(harness, stamp: harness.makeStore().currentStamp(for: Self.ultra))
        saveRecord(harness, stamp: old.currentStamp(for: Self.v2), id: Self.v2)
        harness.service.update { $0.status.engines[.parakeetV2] = .loading }
        let model = harness.start()
        #expect(model.gettingReadyAfterUpdate(pin: nil) == false)
        #expect(model.gettingReadyAfterUpdate(pin: .parakeetV2))
    }

    /// Apple Speech writes Japanese and Mandarin, so those dictations never wait on Parakeet Ultra's recompile.
    @Test(
        "a Parakeet recompile shows nothing for a language Apple Speech writes", arguments: [DictationLanguage.ja, .zh])
    func recompileOutsideTheLanguageShowsNothing(language: DictationLanguage) async throws {
        let harness = Harness()
        defer { harness.cleanUp() }
        harness.language = language
        saveRecord(harness, stamp: harness.makeStore(osBuild: "25A00").currentStamp(for: Self.ultra))
        harness.service.update {
            $0.status.engines[.ultra] = .loading
            $0.status.appleLanguages = [.en, language]
        }
        let model = harness.start()
        try #require(await eventually { harness.clock.sleepers > 0 })
        #expect(model.gettingReadyAfterUpdate(pin: nil) == false)
        harness.language = .en
        #expect(model.gettingReadyAfterUpdate(pin: nil))
    }

    /// Parakeet TDT v2 writes English only: with no Parakeet Ultra, Apple Speech writes German while v2 recompiles.
    @Test("a v2 recompile shows nothing for a German dictation") func v2RecompileShowsNothingForGerman() async throws {
        let harness = Harness(readiness: [Self.v2: Self.installed])
        defer { harness.cleanUp() }
        harness.language = .de
        saveRecord(harness, stamp: harness.makeStore(osBuild: "25A00").currentStamp(for: Self.v2), id: Self.v2)
        harness.service.update {
            $0.status.engines = [.ultra: .notInstalled, .parakeetV2: .loading]
            $0.status.appleLanguages = [.en, .de]
        }
        let model = harness.start()
        try #require(await eventually { harness.clock.sleepers > 0 })
        #expect(model.gettingReadyAfterUpdate(pin: nil) == false)
        harness.language = .en
        #expect(model.gettingReadyAfterUpdate(pin: nil))
    }

    @Test("Check Again during the recompile is not an update wait") func checkAgainClearsTheMark() async throws {
        let harness = Harness()
        defer { harness.cleanUp() }
        saveRecord(harness, stamp: harness.makeStore(osBuild: "25A00").currentStamp(for: Self.ultra))
        harness.service.update { $0.status.engines[.ultra] = .failed(description: "compile") }
        let model = harness.start()
        #expect(await eventually { harness.phase(Self.ultra) == .failed(.loadFailed) })
        #expect(model.gettingReadyAfterUpdate(pin: nil) == false)
        harness.service.update { $0.status.engines[.ultra] = .loading }
        model.checkAgain(Self.ultra)
        #expect(model.gettingReadyAfterUpdate(pin: nil) == false)
    }

    @Test("refresh with a matching record runs nothing") func refreshRunsNothing() async {
        let harness = Harness(readiness: [Self.ultra: .verifying])
        defer { harness.cleanUp() }
        let store = harness.makeStore()
        store.save(
            ModelSelfTestRecord(
                modelID: Self.ultra, stamp: store.currentStamp(for: Self.ultra),
                outcome: .passed(milliseconds: 71, engine: .ultra)))
        harness.start()
        harness.installs.readiness[Self.ultra] = Self.installed
        #expect(await eventually { harness.phase(Self.ultra) == Self.passed(71, .ultra) })
        await settle()
        #expect(harness.service.read { $0.prepares } == 0)
        #expect(harness.begins == 0)
    }

    @Test("verify runs nothing") func verifyRunsNothing() async {
        let harness = Harness()
        defer { harness.cleanUp() }
        let store = harness.makeStore()
        store.save(
            ModelSelfTestRecord(
                modelID: Self.ultra, stamp: store.currentStamp(for: Self.ultra),
                outcome: .passed(milliseconds: 71, engine: .ultra)))
        harness.start()
        #expect(harness.phase(Self.ultra) == Self.passed(71, .ultra))
        harness.installs.readiness[Self.ultra] = .verifying
        await settle()
        harness.installs.readiness[Self.ultra] = Self.installed
        await settle()
        #expect(harness.phase(Self.ultra) == Self.passed(71, .ultra))
        #expect(harness.service.read { $0.prepares } == 0)
        #expect(harness.begins == 0)
    }

    @Test("no record at launch runs once") func noRecordRunsOnce() async {
        let harness = Harness()
        defer { harness.cleanUp() }
        harness.start()
        #expect(await eventually { harness.phase(Self.ultra) == Self.passed(71, .ultra) })
        harness.installs.readiness[Self.ultra] = .verifying
        await settle()
        harness.installs.readiness[Self.ultra] = Self.installed
        await settle()
        #expect(harness.begins == 1)
    }

    @Test func passingCheckPreservesUndecodableHistory() async throws {
        let harness = Harness()
        defer { harness.cleanUp() }
        let store = harness.makeStore()
        store.save(
            ModelSelfTestRecord(
                modelID: Self.v2, stamp: store.currentStamp(for: Self.v2),
                outcome: .passed(milliseconds: 71, engine: .parakeetV2)))
        let key = ModelSelfTestStore.key
        let valid = try #require(harness.defaults.string(forKey: key))
        let unreadable = String(valid.dropLast()) + ",\"legacy\":null}"
        harness.defaults.set(unreadable, forKey: key)

        harness.start()
        try #require(await eventually { harness.phase(Self.ultra) == Self.passed(71, .ultra) })
        #expect(harness.defaults.string(forKey: key) == unreadable)
    }

    @Test("the OS build read is non-empty") func osBuildIsRead() {
        #expect(!SystemBuild.os.isEmpty)
    }

    @Test("removal cancels and deletes the record") func removalCancelsAndDeletes() async {
        let harness = Harness()
        defer { harness.cleanUp() }
        let old = harness.makeStore(osBuild: "25A00")
        old.save(
            ModelSelfTestRecord(
                modelID: Self.ultra, stamp: old.currentStamp(for: Self.ultra),
                outcome: .passed(milliseconds: 50, engine: .ultra)))
        harness.service.update { $0.holdAppend = true }
        harness.start()
        #expect(await eventually { harness.service.read { $0.appendWaiter != nil } })
        let session = harness.service.read { $0.begins.first?.sessionID }
        harness.installs.readiness[Self.ultra] = .missing
        #expect(await eventually { harness.service.read { $0.cancels.contains { $0 == session } } })
        #expect(harness.phase(Self.ultra) == nil)
        #expect(harness.makeStore().records[Self.ultra] == nil)
        harness.service.releaseAppend()
        await settle()
        #expect(harness.phase(Self.ultra) == nil)
        #expect(harness.makeStore().records[Self.ultra] == nil)
        #expect(harness.service.read { $0.finishes } == 0)
    }

    @Test("stored JSON holds only the id, stamp, time and engine") func storedJSONHasNoUserData() async throws {
        let harness = Harness()
        defer { harness.cleanUp() }
        harness.start()
        #expect(await eventually { harness.phase(Self.ultra) == Self.passed(71, .ultra) })
        let json = try #require(harness.defaults.string(forKey: ModelSelfTestStore.key))
        let object = try JSONSerialization.jsonObject(with: Data(json.utf8))
        var keys = Set<String>()
        func collect(_ value: Any) {
            guard let dictionary = value as? [String: Any] else { return }
            for (key, inner) in dictionary {
                keys.insert(key)
                collect(inner)
            }
        }
        let records = try #require(object as? [String: Any])
        for record in records.values { collect(record) }
        let allowed: Set = [
            "modelID", "stamp", "osBuild", "appBuild", "revision", "outcome", "passed", "milliseconds", "engine",
        ]
        #expect(keys.isSubset(of: allowed))
        #expect(keys.contains("milliseconds") && keys.contains("engine"))
        #expect(!json.contains("sentence"))
    }

    // MARK: Quiet (D7)

    @Test("held gate during append cancels the open session") func heldDuringAppendCancels() async {
        let harness = Harness()
        defer { harness.cleanUp() }
        harness.service.update { $0.holdAppend = true }
        harness.start()
        #expect(await eventually { harness.service.read { $0.appendWaiter != nil } })
        let first = harness.service.read { $0.begins.first?.sessionID }
        harness.quiet.set(true)
        #expect(await eventually { harness.service.read { $0.cancels.contains { $0 == first } } })
        harness.service.releaseAppend()
        await settle()
        #expect(harness.service.read { $0.finishes } == 0)
        #expect(harness.begins == 1)
        harness.quiet.set(false)
        #expect(await eventually { harness.phase(Self.ultra) == Self.passed(71, .ultra) })
        #expect(harness.begins == 2)
    }

    @Test("held gate during the finish drops the result") func heldDuringFinishDrops() async {
        let harness = Harness()
        defer { harness.cleanUp() }
        harness.service.update { $0.holdFinish = true }
        harness.start()
        #expect(await eventually { harness.service.read { $0.finishWaiter != nil } })
        harness.quiet.set(true)
        harness.service.releaseFinish()
        await settle()
        guard case .checking? = harness.phase(Self.ultra) else {
            Issue.record("the dropped result must not be published")
            return
        }
        #expect(harness.makeStore().records[Self.ultra] == nil)
        #expect(harness.service.read { $0.cancels.isEmpty })
        harness.quiet.set(false)
        #expect(await eventually { harness.phase(Self.ultra) == Self.passed(71, .ultra) })
        #expect(harness.service.read { $0.finishes } == 2)
    }

    @Test("a gate held then released during finish still drops the result")
    func heldThenReleasedDuringFinish() async throws {
        let harness = Harness()
        defer {
            harness.service.releaseFinish()
            harness.cleanUp()
        }
        harness.service.update { $0.holdFinish = true }
        harness.start(quietGate: harness.quiet.trackedGate)
        try #require(await eventually { harness.service.read { $0.finishWaiter != nil } })

        harness.quiet.set(true)
        try #require(await eventually { harness.quiet.changeRequests >= 2 })
        harness.quiet.set(false)
        try #require(await eventually { harness.quiet.changeRequests >= 3 })
        #expect(!harness.quiet.held)
        harness.service.releaseFinish(holdNext: true)

        try #require(
            await eventually {
                harness.service.read { $0.finishes == 2 && $0.finishWaiter != nil }
                    || harness.phase(Self.ultra)?.isPassed == true
            })
        if case .checking? = harness.phase(Self.ultra) {
        } else {
            Issue.record("the overlapped result must not be published")
        }
        #expect(harness.makeStore().records[Self.ultra] == nil)
        #expect(harness.service.read { $0.finishes } == 2)
        #expect(harness.service.read { $0.cancels.isEmpty })

        harness.service.releaseFinish()
        #expect(await eventually { harness.phase(Self.ultra) == Self.passed(71, .ultra) })
    }

    @Test("no start while Try it is busy") func noStartWhileTryItBusy() async {
        let harness = Harness()
        defer { harness.cleanUp() }
        harness.tryIt.set(true)
        harness.start()
        #expect(await eventually { harness.service.read { $0.statusReads } >= 1 })
        await settle()
        #expect(harness.begins == 0)
        harness.tryIt.set(false)
        #expect(await eventually { harness.phase(Self.ultra) == Self.passed(71, .ultra) })
    }

    @Test("routed engine runs before a queued cleanup check") func routedEngineFirst() async {
        let harness = Harness(readiness: [Self.ultra: Self.installed, Self.s1: Self.installed])
        defer { harness.cleanUp() }
        harness.service.update { $0.status.engines[.ultra] = .loading }
        harness.quiet.set(true)
        harness.start()
        // S1-mini is ready first and waits for quiet; Ultra becomes ready during that wait.
        #expect(await eventually { harness.clock.sleepers > 0 })
        harness.service.update { $0.status.engines[.ultra] = .ready }
        harness.clock.advance(by: .seconds(1))
        #expect(await eventually { harness.service.read { $0.statusReads } >= 2 && harness.clock.sleepers == 0 })
        await settle()
        harness.quiet.set(false)
        #expect(await eventually { harness.phase(Self.s1)?.isPassed == true })
        #expect(harness.phase(Self.ultra) == Self.passed(71, .ultra))
        #expect(harness.service.read { $0.events.first } == "begin")
    }

    // MARK: Cleanup check (D4, D10)

    @Test("cleanup check sends a warm-up then a timed request") func cleanupWarmUpThenTimed() async {
        let harness = Harness(readiness: [Self.s1: Self.installed])
        defer { harness.cleanUp() }
        let model = harness.start()
        #expect(await eventually { harness.phase(Self.s1) == Self.passed(190, nil) })
        #expect(harness.service.read { $0.cleanupDeadlines } == [2_000, 1_000])
        #expect(model.cleanupModelAllowed())
    }

    @Test("cleanup guard trip fails the check") func cleanupGuardTripFails() async {
        let harness = Harness(readiness: [Self.s1: Self.installed])
        defer { harness.cleanUp() }
        harness.service.update {
            $0.cleanupReply = { _ in
                CleanupModelReply(
                    text: "Completely unrelated words appear here instead.", failure: nil, modelMilliseconds: 9)
            }
        }
        let model = harness.start()
        #expect(await eventually { harness.phase(Self.s1) == .failed(.cleanupFailed) })
        #expect(harness.service.read { $0.cleanupDeadlines } == [2_000])
        #expect(!model.cleanupModelAllowed())
    }

    @Test("cleanup model failure fails the check") func cleanupFailureFails() async {
        let harness = Harness(readiness: [Self.s1: Self.installed])
        defer { harness.cleanUp() }
        harness.service.update {
            $0.cleanupReply = { _ in CleanupModelReply(text: nil, failure: .modelFailed, modelMilliseconds: nil) }
        }
        harness.start()
        #expect(await eventually { harness.phase(Self.s1) == .failed(.cleanupFailed) })
    }

    @Test("a missed cleanup deadline waits and checks again, then passes with the gate open")
    func cleanupDeadlineMissRetries() async {
        let harness = Harness(readiness: [Self.s1: Self.installed])
        defer { harness.cleanUp() }
        let calls = Mutex(0)
        harness.service.update {
            // The warm-up and the first timed run miss the deadline on a busy Mac; the next run answers.
            $0.cleanupReply = { _ in
                let call = calls.withLock { count in
                    count += 1
                    return count
                }
                return call <= 2
                    ? CleanupModelReply(text: nil, failure: .deadline, modelMilliseconds: nil)
                    : CleanupModelReply(text: ModelSelfTestsTests.goodCleanup, failure: nil, modelMilliseconds: 50)
            }
            $0.cleanupLatencies = [.milliseconds(2_000), .milliseconds(1_000), .milliseconds(400), .milliseconds(150)]
        }
        let model = harness.start()
        #expect(await eventually { harness.phase(Self.s1) == .queued && harness.clock.sleepers > 0 })
        #expect(model.cleanupModelAllowed())
        #expect(harness.makeStore().records[Self.s1] == nil)
        harness.clock.advance(by: .seconds(5))
        #expect(await eventually { harness.phase(Self.s1) == Self.passed(150, nil) })
        #expect(harness.service.read { $0.cleanupDeadlines } == [2_000, 1_000, 2_000, 1_000])
        #expect(model.cleanupModelAllowed())
        #expect(harness.makeStore().records[Self.s1]?.outcome == .passed(milliseconds: 150, engine: nil))
    }

    @Test("cleanup load failure is recorded as loadFailed") func cleanupLoadFailed() async {
        let harness = Harness(readiness: [Self.s1: Self.installed])
        defer { harness.cleanUp() }
        harness.service.update { $0.status.cleanup = .failed(description: "llama") }
        let model = harness.start()
        #expect(await eventually { harness.phase(Self.s1) == .failed(.loadFailed) })
        #expect(harness.service.read { $0.cleanupDeadlines.isEmpty })
        #expect(!model.cleanupModelAllowed())
    }

    /// The load outlasted the wait, which says nothing lasting about S1-mini: the model may answer once it is in.
    @Test("a cleanup load that timed out keeps the gate open") func cleanupLoadTimeoutKeepsTheGate() async {
        let harness = Harness(readiness: [Self.s1: Self.installed])
        defer { harness.cleanUp() }
        harness.service.update { $0.status.cleanup = .loading }
        let model = harness.start()
        #expect(await eventually { harness.clock.sleepers > 0 })
        harness.clock.advance(by: .seconds(180))
        #expect(await eventually { harness.phase(Self.s1) == .failed(.loadTimedOut) })
        #expect(model.cleanupModelAllowed())
    }

    /// The service stopped during the check: the next dictation reaches the model in the restarted service.
    @Test("a lost connection keeps the cleanup gate open") func cleanupConnectionLossKeepsTheGate() async {
        let harness = Harness(readiness: [Self.s1: Self.installed])
        defer { harness.cleanUp() }
        let failing = harness.service.service
        let model = ModelSelfTests(
            installs: harness.installs,
            service: SelfTestService(
                latest: failing.latest, prepare: failing.prepare, status: failing.status, begin: failing.begin,
                append: failing.append,
                finish: failing.finish, cancel: failing.cancel, cleanup: { _ in throw CancellationError() }),
            store: harness.makeStore(), quiet: harness.quiet.gate, tryIt: harness.tryIt.gate, speechPin: { nil },
            language: { .en }, makeSample: { [Float](repeating: 0.1, count: 16_000) }, clock: harness.clock)
        model.start()
        #expect(await eventually { model.checks[Self.s1] == .failed(.connection) })
        #expect(model.cleanupModelAllowed())
    }

    @Test("check again after a cleanup failure reaches the model") func checkAgainReachesTheModel() async {
        let harness = Harness(readiness: [Self.s1: Self.installed])
        defer { harness.cleanUp() }
        harness.service.update {
            $0.cleanupReply = { _ in CleanupModelReply(text: nil, failure: .modelFailed, modelMilliseconds: nil) }
        }
        let model = harness.start()
        #expect(await eventually { harness.phase(Self.s1) == .failed(.cleanupFailed) })
        #expect(!model.cleanupModelAllowed())
        harness.service.update {
            $0.cleanupReply = { _ in
                CleanupModelReply(text: ModelSelfTestsTests.goodCleanup, failure: nil, modelMilliseconds: 50)
            }
            $0.cleanupLatencies = [.milliseconds(400), .milliseconds(120)]
        }
        model.checkAgain(Self.s1)
        #expect(await eventually { harness.phase(Self.s1) == Self.passed(120, nil) })
        #expect(harness.service.read { $0.cleanupDeadlines } == [2_000, 2_000, 1_000])
        #expect(harness.service.read { $0.prepares } == 2)
        #expect(model.cleanupModelAllowed())
    }

    // MARK: Route-around and fallback (D9)

    /// Ultra fails its check and v2 passes.
    private func ultraFailedV2Passed() async -> Harness {
        let harness = Harness(readiness: [Self.ultra: Self.installed, Self.v2: Self.installed])
        harness.service.update { $0.transcripts[.ultra] = "nothing like the expected words" }
        harness.start()
        _ = await eventually {
            harness.phase(Self.ultra) == .failed(.transcriptMismatch)
                && harness.phase(Self.v2) == Self.passed(71, .parakeetV2)
        }
        return harness
    }

    @Test("route-around prefers a passed v2") func routeAroundPrefersV2() async {
        let harness = await ultraFailedV2Passed()
        defer { harness.cleanUp() }
        #expect(harness.phase(Self.v2) == Self.passed(71, .parakeetV2))
        #expect(harness.model.preferredEngine(pin: nil) == .parakeetV2)
        #expect(harness.model.fallback(for: Self.ultra) == nil)
        harness.service.update { $0.transcripts[.ultra] = nil }
        harness.model.checkAgain(Self.ultra)
        #expect(await eventually { harness.phase(Self.ultra) == Self.passed(71, .ultra) })
        #expect(harness.model.preferredEngine(pin: nil) == nil)
    }

    /// A pass over a stored dictation asks for that dictation's language, not the dictation language now.
    @Test("a stored dictation's language decides its route") func routeForAnotherLanguage() async {
        let harness = await ultraFailedV2Passed()
        defer { harness.cleanUp() }
        harness.service.update { $0.status.appleLanguages = [.de] }
        await harness.model.readStatus()
        #expect(harness.model.speechRoute(pin: nil).preferred == .parakeetV2)
        #expect(harness.model.speechRoute(pin: nil, language: .de).preferred == .appleSpeech)
    }

    /// The service's own table already skips an engine whose load failed, so the route comes from the checks.
    @Test("route-around uses a passed v2 when ultra failed to load") func routeAroundAfterLoadFailureUsesV2() async {
        let harness = Harness(readiness: [Self.ultra: Self.installed, Self.v2: Self.installed])
        defer { harness.cleanUp() }
        harness.service.update { $0.status.engines[.ultra] = .failed(description: "load") }
        let model = harness.start()
        #expect(await eventually { harness.phase(Self.v2) == Self.passed(71, .parakeetV2) })
        #expect(harness.phase(Self.ultra) == .failed(.loadFailed))
        #expect(model.speechStatus?.engine(for: .en) == .parakeetV2)
        #expect(model.preferredEngine(pin: nil) == .parakeetV2)
        #expect(model.route(for: Self.ultra, pin: nil) == .routed(engine: .parakeetV2, seconds: 0.071))
    }

    @Test("route-around uses a passed Apple Speech when ultra failed to load")
    func routeAroundAfterLoadFailureUsesAppleSpeech() async {
        let harness = Harness()
        defer { harness.cleanUp() }
        harness.service.update {
            $0.status = SpeechServiceStatus(engines: [.ultra: .failed(description: "load")], appleLanguages: [.en])
        }
        let model = harness.start()
        #expect(await eventually { harness.phase(Self.ultra) == .failed(.loadFailed) })
        #expect(model.preferredEngine(pin: nil) == nil)
        model.useFallback(for: Self.ultra)
        #expect(await eventually { harness.phase(Self.apple) == Self.passed(71, .appleSpeech) })
        #expect(model.preferredEngine(pin: nil) == .appleSpeech)
        #expect(model.route(for: Self.ultra, pin: nil) == .routed(engine: .appleSpeech, seconds: 0.071))
    }

    /// The load outlasted the wait, so the service still reads Ultra as loading.
    @Test("route-around uses a passed v2 when ultra's load timed out") func routeAroundAfterLoadTimeout() async {
        let harness = Harness(readiness: [Self.ultra: Self.installed, Self.v2: Self.installed])
        defer { harness.cleanUp() }
        harness.service.update { $0.status.engines[.ultra] = .loading }
        let model = harness.start()
        #expect(await eventually { harness.phase(Self.v2)?.isPassed == true && harness.clock.sleepers > 0 })
        #expect(model.preferredEngine(pin: nil) == nil)
        harness.clock.advance(by: .seconds(180))
        #expect(await eventually { harness.phase(Self.ultra) == .failed(.loadTimedOut) })
        #expect(model.speechStatus?.engines[.ultra] == .loading)
        #expect(model.preferredEngine(pin: nil) == .parakeetV2)
    }

    /// A later engine's failure never moves dictation off a healthy Parakeet Ultra.
    @Test("a failed v2 does not route around a healthy ultra") func failedV2KeepsUltra() async {
        let harness = Harness(readiness: [Self.ultra: Self.installed, Self.v2: Self.installed])
        defer { harness.cleanUp() }
        harness.service.update {
            $0.transcripts[.parakeetV2] = "nothing like the expected words"
            $0.status.appleLanguages = [.en]
        }
        let model = harness.start()
        #expect(
            await eventually {
                harness.phase(Self.ultra)?.isPassed == true && harness.phase(Self.v2)?.isFailed == true
            })
        model.useFallback(for: Self.v2)
        #expect(await eventually { harness.phase(Self.apple)?.isPassed == true })
        #expect(model.preferredEngine(pin: nil) == nil)
    }

    /// Parakeet TDT v2 and the Apple Speech check speak English only, so another language routes to Apple Speech when
    /// it has that language, and the row says so instead of naming v2.
    @Test("another language routes to Apple Speech when ultra failed", arguments: [true, false])
    func anotherLanguageRoutesToAppleSpeech(loadFailed: Bool) async {
        let harness = Harness(readiness: [Self.ultra: Self.installed, Self.v2: Self.installed])
        defer { harness.cleanUp() }
        harness.service.update {
            if loadFailed {
                $0.status.engines[.ultra] = .failed(description: "load")
            } else {
                $0.transcripts[.ultra] = "nothing like the expected words"
            }
            $0.status.appleLanguages = [.en, .de]
        }
        let model = harness.start()
        #expect(
            await eventually {
                harness.phase(Self.ultra)?.isFailed == true && harness.phase(Self.v2)?.isPassed == true
            })
        #expect(model.preferredEngine(pin: nil) == .parakeetV2)
        harness.language = .de
        #expect(model.preferredEngine(pin: nil) == .appleSpeech)
        #expect(model.preferredEngine(pin: .parakeetV2) == .appleSpeech)
        // A chosen engine is used while it can serve; one that could not load leaves the choice to Automatic.
        #expect(model.preferredEngine(pin: .ultra) == (loadFailed ? .appleSpeech : .ultra))
        #expect(model.route(for: Self.ultra, pin: nil) == .routed(engine: .appleSpeech, seconds: nil))
        // Polish only Parakeet Ultra serves here: no route, and no fallback button that could not help.
        harness.language = .pl
        #expect(model.preferredEngine(pin: nil) == nil)
        #expect(model.route(for: Self.ultra, pin: nil) == .none)
        #expect(model.fallback(for: Self.ultra) == nil)
        // Ultra never served Japanese, so its failure is not why Japanese uses Apple Speech.
        harness.service.update { $0.status.appleLanguages = [.ja] }
        await model.readStatus()
        harness.language = .ja
        #expect(model.preferredEngine(pin: nil) == nil)
    }

    /// A load that outlasted the wait says nothing lasting: another language uses Apple Speech only until Ultra is in.
    @Test("another language returns to ultra once a slow load ends") func anotherLanguageAfterASlowLoad() async {
        let harness = Harness()
        defer { harness.cleanUp() }
        harness.language = .de
        harness.service.update {
            $0.status = SpeechServiceStatus(engines: [.ultra: .loading], appleLanguages: [.de])
        }
        let model = harness.start()
        #expect(await eventually { harness.clock.sleepers > 0 })
        harness.clock.advance(by: .seconds(180))
        #expect(await eventually { harness.phase(Self.ultra) == .failed(.loadTimedOut) })
        #expect(model.preferredEngine(pin: nil) == .appleSpeech)
        harness.service.update { $0.status.engines[.ultra] = .ready }
        await model.readStatus()
        #expect(model.preferredEngine(pin: nil) == nil)
    }

    @Test("pinned engine is honored after a failure") func pinnedEngineHonored() async {
        let harness = await ultraFailedV2Passed()
        defer { harness.cleanUp() }
        #expect(harness.phase(Self.ultra) == .failed(.transcriptMismatch))
        #expect(harness.model.preferredEngine(pin: .ultra) == .ultra)
    }

    @Test func failedRowDoesNotAdvertiseAutomaticWithAnotherPin() async {
        let harness = await ultraFailedV2Passed()
        defer { harness.cleanUp() }
        #expect(harness.model.route(for: Self.ultra, pin: nil) == .routed(engine: .parakeetV2, seconds: 0.071))
        #expect(harness.model.route(for: Self.ultra, pin: .ultra) == .pinned)
        // Apple Speech has no English here, so the choice counts as Automatic; once it has, it serves.
        #expect(
            harness.model.route(for: Self.ultra, pin: .appleSpeech) == .routed(engine: .parakeetV2, seconds: 0.071))
        appReads(harness, [.ultra: .ready, .parakeetV2: .ready], [.en])
        #expect(harness.model.route(for: Self.ultra, pin: .appleSpeech) == .none)
    }

    @Test("fallback offers Apple Speech when v2 failed") func fallbackOffersAppleSpeech() async {
        let harness = Harness(readiness: [Self.ultra: Self.installed, Self.v2: Self.installed])
        defer { harness.cleanUp() }
        harness.service.update {
            $0.transcripts[.ultra] = "nothing like the expected words"
            $0.transcripts[.parakeetV2] = "also nothing like them"
            $0.status.appleLanguages = [.en]
        }
        let model = harness.start()
        #expect(
            await eventually {
                harness.phase(Self.ultra)?.isFailed == true && harness.phase(Self.v2)?.isFailed == true
            })
        #expect(model.fallback(for: Self.ultra) == .appleSpeech)
        #expect(model.preferredEngine(pin: nil) == nil)
        model.useFallback(for: Self.ultra)
        #expect(await eventually { harness.phase(Self.apple) == Self.passed(71, .appleSpeech) })
        #expect(harness.service.read { $0.begins.last?.preferredEngine } == .appleSpeech)
        #expect(model.preferredEngine(pin: nil) == .appleSpeech)
        let stamp = harness.makeStore().records[Self.apple]?.stamp
        #expect(stamp == ModelSelfTestStamp(osBuild: "25B78", appBuild: "", revision: ""))
    }

    // MARK: One status, every reader (D9)

    private static let mismatch = ModelSelfTestRecord.Outcome.failed(.transcriptMismatch)

    /// What the launch, `followLoads` or Settings reads: an answer no check asked for.
    private func appReads(
        _ harness: Harness, _ engines: [SpeechEngineID: SpeechEngineState], _ apple: [DictationLanguage]
    ) {
        harness.service.latest.note(SpeechServiceStatus(engines: engines, appleLanguages: apple))
    }

    /// Every stored result still counts, so this launch runs no check and the checks ask the service nothing.
    @Test("a relaunch with a stored failure and no check to run still routes around it", arguments: [true, false])
    func relaunchRoutesAroundAStoredFailure(german: Bool) async {
        let harness = Harness(readiness: [Self.ultra: Self.installed, Self.v2: Self.installed])
        defer { harness.cleanUp() }
        harness.language = german ? .de : .en
        harness.store([.ultra: Self.mismatch, .parakeetV2: .passed(milliseconds: 90, engine: .parakeetV2)])
        let model = harness.start()
        appReads(harness, [.ultra: .loading, .parakeetV2: .loading], [.en, .de])
        appReads(harness, [.ultra: .ready, .parakeetV2: .ready], [.en, .de])
        await settle()
        let engine: SpeechEngineID = german ? .appleSpeech : .parakeetV2
        #expect(model.speechRoute(pin: nil).engine == engine)
        #expect(model.preferredEngine(pin: nil) == engine)
        #expect(model.route(for: Self.ultra, pin: nil) == .routed(engine: engine, seconds: german ? nil : 0.09))
        #expect(harness.service.read { $0.prepares + $0.statusReads } == 0)
        #expect(harness.begins == 0)
    }

    @Test("a relaunch with only a failed v2 uses the Apple Speech that passed") func relaunchWithOnlyAFailedV2() async {
        let harness = Harness(readiness: [Self.v2: Self.installed])
        defer { harness.cleanUp() }
        harness.store([.parakeetV2: Self.mismatch, .appleSpeech: .passed(milliseconds: 80, engine: .appleSpeech)])
        let model = harness.start()
        // Before the service answers, and after: Parakeet Ultra is not on this Mac, so it is not "the engine in use".
        #expect(model.preferredEngine(pin: nil) == .appleSpeech)
        appReads(harness, [.ultra: .notInstalled, .parakeetV2: .ready], [.en])
        #expect(model.speechRoute(pin: nil).engine == .appleSpeech)
        #expect(model.preferredEngine(pin: nil) == .appleSpeech)
        #expect(harness.begins == 0)
    }

    /// The service keeps an engine it loaded until it quits, so removing a failed v2 must not send Automatic back to
    /// it; once the service no longer has it, the failure has nothing left to steer.
    @Test("removing a failed v2 keeps dictation off it while the service holds it", arguments: [true, false])
    func removalKeepsAHeldFailure(held: Bool) async {
        let harness = Harness(readiness: [Self.v2: Self.installed])
        defer { harness.cleanUp() }
        harness.store([.parakeetV2: Self.mismatch, .appleSpeech: .passed(milliseconds: 80, engine: .appleSpeech)])
        let model = harness.start()
        appReads(harness, [.ultra: .notInstalled, .parakeetV2: held ? .ready : .notInstalled], [.en])
        #expect(model.speechRoute(pin: nil).engine == .appleSpeech)
        harness.installs.readiness[Self.v2] = .missing
        #expect(await eventually { harness.phase(Self.v2) == nil })
        #expect(harness.makeStore().records[Self.v2] == nil)
        #expect(model.speechRoute(pin: nil).engine == .appleSpeech)
        #expect(model.speechChecks[.parakeetV2] == (held ? .failed(.transcriptMismatch) : nil))
        if held { #expect(model.preferredEngine(pin: nil) == .appleSpeech) }
    }

    @Test("the fallback button is back after a relaunch") func relaunchKeepsTheFallbackButton() async {
        let harness = Harness()
        defer { harness.cleanUp() }
        harness.store([.ultra: Self.mismatch])
        let model = harness.start()
        appReads(harness, [.ultra: .ready], [.en])
        #expect(model.fallback(for: Self.ultra) == .appleSpeech)
        #expect(model.route(for: Self.ultra, pin: nil) == .offer(.appleSpeech))
        // Nothing passed yet, so dictation still has an engine: the failed one.
        #expect(model.speechRoute(pin: nil).engine == .ultra)
    }

    @Test("a first dictation before any status follows the stored results, and a later status corrects it")
    func aStatusAfterTheFirstDictation() async {
        let harness = Harness(readiness: [:])
        defer { harness.cleanUp() }
        harness.store([.ultra: Self.mismatch, .parakeetV2: .passed(milliseconds: 90, engine: .parakeetV2)])
        // The launch `refresh()` still runs, so the checks have not started.
        let model = harness.make()
        #expect(model.speechStatus == nil)
        #expect(model.preferredEngine(pin: nil) == .parakeetV2)
        // The service has no working Parakeet TDT v2 after all, and nothing else passed.
        appReads(harness, [.ultra: .ready, .parakeetV2: .failed(description: "load")], [.en])
        #expect(model.speechRoute(pin: nil).engine == .ultra)
        #expect(model.preferredEngine(pin: nil) == nil)
        appReads(harness, [.ultra: .ready, .parakeetV2: .ready], [.en])
        #expect(model.speechRoute(pin: nil).engine == .parakeetV2)
    }

    @Test("a stale failure counts as none until the new check ends") func aStaleFailureDoesNotRoute() async {
        let harness = Harness(readiness: [:])
        defer { harness.cleanUp() }
        harness.store([.ultra: Self.mismatch], osBuild: "25A00")
        harness.store([.parakeetV2: .passed(milliseconds: 90, engine: .parakeetV2)])
        let model = harness.make()
        appReads(harness, [.ultra: .ready, .parakeetV2: .ready], [])
        #expect(model.speechRoute(pin: nil).engine == .ultra)
    }

    /// The checks stopped polling at the timeout, so only the app's own read can say Ultra is in.
    @Test("a status the app reads ends the route around a slow load") func theAppsReadEndsASlowLoad() async {
        let harness = Harness()
        defer { harness.cleanUp() }
        harness.language = .de
        harness.service.update {
            $0.status = SpeechServiceStatus(engines: [.ultra: .loading], appleLanguages: [.de])
        }
        let model = harness.start()
        #expect(await eventually { harness.clock.sleepers > 0 })
        harness.clock.advance(by: .seconds(180))
        #expect(await eventually { harness.phase(Self.ultra) == .failed(.loadTimedOut) })
        #expect(model.preferredEngine(pin: nil) == .appleSpeech)
        appReads(harness, [.ultra: .ready], [.de])
        #expect(model.preferredEngine(pin: nil) == nil)
        #expect(model.speechRoute(pin: nil).engine == .ultra)
    }

    @Test("dictation stays on the passed engine while Check Again runs") func checkAgainKeepsTheRoute() async {
        let harness = await ultraFailedV2Passed()
        defer { harness.cleanUp() }
        harness.quiet.set(true)
        harness.model.checkAgain(Self.ultra)
        await settle()
        #expect(harness.phase(Self.ultra)?.isFailed == false)
        #expect(harness.model.preferredEngine(pin: nil) == .parakeetV2)
    }

    @Test("a chosen engine that could not load is not said to be in use") func aChosenEngineThatCannotServe() async {
        let harness = Harness(readiness: [Self.ultra: Self.installed, Self.v2: Self.installed])
        defer { harness.cleanUp() }
        harness.store([.ultra: .failed(.loadFailed), .parakeetV2: .passed(milliseconds: 90, engine: .parakeetV2)])
        let model = harness.start()
        appReads(harness, [.ultra: .failed(description: "load"), .parakeetV2: .ready], [])
        #expect(model.speechRoute(pin: .ultra).engine == .parakeetV2)
        #expect(model.route(for: Self.ultra, pin: .ultra) == .routed(engine: .parakeetV2, seconds: 0.09))
    }
}
