import Foundation
import HaloCore
import Synchronization
import Testing

@testable import HaloSpeechEngine

@Suite(.timeLimit(.minutes(1))) struct SpeechEngineTests {
    let store: FakeStore
    let ultra = FakeRunner()
    let v2 = FakeRunner()
    let apple = FakeAppleBackend(languages: [.en])
    let keepAlive = CallCounter()
    let clock = ManualClock()

    init() throws {
        store = try FakeStore()
    }

    private func makeLoader(failing: Set<SpeechEngineID> = [], gate: Gate? = nil) -> FakeLoader {
        FakeLoader(runners: [.ultra: ultra, .parakeetV2: v2], failing: failing, gate: gate)
    }

    private func makeEngine(_ loader: FakeLoader, cleanup: FakeCleanupLoader? = nil) -> SpeechEngine {
        if let cleanup {
            return SpeechEngine(
                loader: loader.load, apple: apple, clock: clock.read, root: store.root, specs: store.specs,
                keepAlive: keepAlive.hook, cleanup: CleanupEngine(spec: store.cleanupSpec, loader: cleanup.load))
        }
        return SpeechEngine(
            loader: loader.load, apple: apple, clock: clock.read, root: store.root, specs: store.specs,
            keepAlive: keepAlive.hook)
    }

    private func state(_ engine: SpeechEngine, _ id: SpeechEngineID) async -> SpeechEngineState? {
        await engine.status.engines[id]
    }

    private func failure(_ engine: SpeechEngine, _ id: SpeechEngineID) async -> String? {
        if case .failed(let description) = await state(engine, id) { return description }
        return nil
    }

    private func begin(_ engine: SpeechEngine, _ language: DictationLanguage) async throws -> (
        SpeechEngineID, any TranscriptionSession
    ) {
        try await engine.beginSession(language: language).get()
    }

    @Test func missingModelIsNotInstalledUntilInstalledAndPreparedAgain() async throws {
        defer { store.remove() }
        let loader = makeLoader()
        let engine = makeEngine(loader)
        _ = await engine.prepare()
        await eventually("both models checked") {
            let (ultra, v2) = (await state(engine, .ultra), await state(engine, .parakeetV2))
            return ultra == .notInstalled && v2 == .notInstalled
        }
        #expect(loader.loads.withLock { $0.isEmpty })

        try store.install(.ultra)
        _ = await engine.prepare()
        await eventually("ultra ready") { await state(engine, .ultra) == .ready }
        #expect(loader.loads.withLock { $0.map(\.engine) } == [.ultra])
    }

    @Test func flippedByteFailsNamingTheFileAndLoadsNothing() async throws {
        defer { store.remove() }
        try store.install(.ultra)
        try Data("encodex".utf8).write(to: store.directory(.ultra).appending(path: "Encoder.mlmodelc/model.mil"))
        let loader = makeLoader()
        let engine = makeEngine(loader)
        _ = await engine.prepare()
        await eventually("ultra failed") { await failure(engine, .ultra) != nil }
        #expect(await failure(engine, .ultra)?.contains("Encoder.mlmodelc/model.mil") == true)
        #expect(loader.loads.withLock { $0.isEmpty })
    }

    @Test func unlistedCtcHeadFailsAndLoadsNothing() async throws {
        defer { store.remove() }
        try store.install(.ultra)
        try FileManager.default.createDirectory(
            at: store.directory(.ultra).appending(path: "CtcHead.mlmodelc"), withIntermediateDirectories: true)
        let loader = makeLoader()
        let engine = makeEngine(loader)
        _ = await engine.prepare()
        await eventually("ultra failed") { await failure(engine, .ultra) != nil }
        #expect(await failure(engine, .ultra)?.contains("CtcHead.mlmodelc") == true)
        #expect(loader.loads.withLock { $0.isEmpty })
    }

    @Test func goodInstallLoadsFromItsInstallDirectory() async throws {
        defer { store.remove() }
        try store.install(.ultra)
        let loader = makeLoader()
        let engine = makeEngine(loader)
        _ = await engine.prepare()
        await eventually("ultra ready") { await state(engine, .ultra) == .ready }
        let expected = ModelStoreLocation.installDirectory(for: store.specs[.ultra]!, root: store.root)
        #expect(loader.loads.withLock { $0.map(\.directory) } == [expected])
    }

    @Test func appleServesEnglishWhileUltraLoads() async throws {
        defer { store.remove() }
        try store.install(.ultra)
        let gate = Gate()
        let engine = makeEngine(makeLoader(gate: gate))
        let status = await engine.prepare()
        #expect(status.engines[.ultra] == .loading)
        #expect(status.appleLanguages == [.en])
        #expect(try await begin(engine, .en).0 == .appleSpeech)
        gate.open()
        await eventually("ultra ready") { await state(engine, .ultra) == .ready }
    }

    @Test func v2ServesEnglishWhenUltraFailed() async throws {
        defer { store.remove() }
        try store.install(.ultra)
        try store.install(.parakeetV2)
        let engine = makeEngine(makeLoader(failing: [.ultra]))
        _ = await engine.prepare()
        await eventually("v2 ready") { await state(engine, .parakeetV2) == .ready }
        #expect(await failure(engine, .ultra) != nil)
        #expect(try await begin(engine, .en).0 == .parakeetV2)
    }

    @Test func prepareTwiceLoadsEachModelOnceAndKeepsAliveOnce() async throws {
        defer { store.remove() }
        try store.install(.ultra)
        try store.install(.parakeetV2)
        let gate = Gate()
        let loader = makeLoader(gate: gate)
        let engine = makeEngine(loader)
        _ = await engine.prepare()
        _ = await engine.prepare()
        #expect(keepAlive.count.withLock { $0 } == 0)
        gate.open()
        await eventually("both ready") {
            let (ultra, v2) = (await state(engine, .ultra), await state(engine, .parakeetV2))
            return ultra == .ready && v2 == .ready
        }
        #expect(loader.loads.withLock { $0.map(\.engine) } == [.ultra, .parakeetV2])
        #expect(keepAlive.count.withLock { $0 } == 1)
    }

    @Test func prewarmFollowsTheResidencyWindow() async throws {
        defer { store.remove() }
        try store.install(.ultra)
        let engine = makeEngine(makeLoader())
        _ = await engine.prepare()
        await eventually("ultra ready") { await state(engine, .ultra) == .ready }
        #expect(ultra.calls.withLock { $0.prewarmCount } == 1)

        clock.advance(by: .seconds(1))
        await engine.prewarm(language: .en)
        try await Task.sleep(for: .milliseconds(50))
        #expect(ultra.calls.withLock { $0.prewarmCount } == 1)

        clock.advance(by: .seconds(1))
        await engine.prewarm(language: .en)
        await eventually("prewarm ran") { ultra.calls.withLock { $0.prewarmCount } == 2 }
    }

    @Test func rewarmDuringAHoldFollowsTheWindowAndStopsAfterPromotion() async throws {
        defer { store.remove() }
        try store.install(.ultra)
        let engine = makeEngine(makeLoader())
        _ = await engine.prepare()
        await eventually("ultra ready") { await state(engine, .ultra) == .ready }
        let (id, session) = try await begin(engine, .en)
        #expect(id == .ultra)
        let chunk = [Float](repeating: 0, count: 1_600)

        clock.advance(by: .seconds(1))
        await session.append(chunk)
        try await Task.sleep(for: .milliseconds(50))
        #expect(ultra.calls.withLock { $0.prewarmCount } == 1)

        clock.advance(by: .seconds(1))
        await session.append(chunk)
        await eventually("re-warm ran") { ultra.calls.withLock { $0.prewarmCount } == 2 }

        await session.append([Float](repeating: 0, count: 240_000))
        #expect(ultra.calls.withLock { $0.slidingSessions.count } == 1)
        clock.advance(by: .seconds(12))
        await session.append(chunk)
        try await Task.sleep(for: .milliseconds(50))
        #expect(ultra.calls.withLock { $0.prewarmCount } == 2)
        await session.cancel()
    }

    @Test func rewarmRunsAtUserInitiatedAndNeverOnceTheSessionIsFinishing() async throws {
        defer { store.remove() }
        try store.install(.ultra)
        let engine = makeEngine(makeLoader())
        _ = await engine.prepare()
        await eventually("ultra ready") { await state(engine, .ultra) == .ready }
        let finishing = Mutex(true)
        let (_, session) = try await engine.beginSession(
            language: .en, finishing: { finishing.withLock { $0 } }
        ).get()
        let chunk = [Float](repeating: 0, count: 1_600)

        clock.advance(by: .seconds(2))
        await session.append(chunk)
        try await Task.sleep(for: .milliseconds(50))
        #expect(ultra.calls.withLock { $0.prewarmCount } == 1)

        finishing.withLock { $0 = false }
        await session.append(chunk)
        await eventually("re-warm ran") { ultra.calls.withLock { $0.prewarmCount } == 2 }
        let priority = ultra.calls.withLock { $0.prewarmPriorities.last }
        #expect(priority.map { $0 >= .userInitiated } == true)
        await session.cancel()
    }

    // MARK: Cleanup model load (add-dictation-cleanup D7)

    @Test func cleanupLoadsOnlyAfterTheParakeetLoadsFinish() async throws {
        defer { store.remove() }
        try store.install(.ultra)
        try store.installCleanup()
        let gate = Gate()
        let cleanup = FakeCleanupLoader()
        let engine = makeEngine(makeLoader(gate: gate), cleanup: cleanup)
        let status = await engine.prepare()
        #expect(status.cleanup == .loading)
        try await Task.sleep(for: .milliseconds(50))
        #expect(cleanup.calls.withLock { $0 } == 0)
        #expect(await state(engine, .ultra) == .loading)

        gate.open()
        await eventually("cleanup ready") { await engine.status.cleanup == .ready }
        #expect(await state(engine, .ultra) == .ready)
        #expect(cleanup.calls.withLock { $0 } == 1)
        let control = CleanupControl(style: .standard, lists: false, email: false)
        let reply = await engine.cleanup.generate(
            CleanupModelRequest(text: "send it", control: control, deadlineMilliseconds: 250))
        #expect(reply.text == "SEND IT")
    }

    @Test func failedCleanupLoadIsRetriedByTheNextPrepare() async throws {
        defer { store.remove() }
        try store.installCleanup()
        let cleanup = FakeCleanupLoader(failing: true)
        let engine = makeEngine(makeLoader(), cleanup: cleanup)
        _ = await engine.prepare()
        await eventually("cleanup failed") {
            if case .failed = await engine.status.cleanup { return true }
            return false
        }
        #expect(cleanup.calls.withLock { $0 } == 1)

        cleanup.failing.withLock { $0 = false }
        _ = await engine.prepare()
        await eventually("cleanup ready") { await engine.status.cleanup == .ready }
        #expect(cleanup.calls.withLock { $0 } == 2)
        _ = await engine.prepare()
        try await Task.sleep(for: .milliseconds(50))
        #expect(cleanup.calls.withLock { $0 } == 2)
    }

    @Test func cleanupStatusFollowsTheEngine() async throws {
        defer { store.remove() }
        let cleanup = FakeCleanupLoader()
        let engine = makeEngine(makeLoader(), cleanup: cleanup)
        #expect(await engine.status.cleanup == .notInstalled)
        _ = await engine.prepare()
        await eventually("cleanup checked") { await engine.status.cleanup == .notInstalled }
        #expect(cleanup.calls.withLock { $0 } == 0)
        #expect(await engine.cleanup.state == .notInstalled)

        try store.installCleanup()
        _ = await engine.prepare()
        await eventually("cleanup ready") { await engine.status.cleanup == .ready }
        #expect(await engine.cleanup.state == .ready)
        #expect(keepAlive.count.withLock { $0 } == 1)
    }

    @Test func historySessionFinalRunsAsAHistoryPass() async throws {
        defer { store.remove() }
        try store.install(.ultra)
        let engine = makeEngine(makeLoader())
        _ = await engine.prepare()
        await eventually("ultra ready") { await state(engine, .ultra) == .ready }
        let (_, session) = try await engine.beginSession(language: .en, kind: .history).get()
        await session.append([Float](repeating: 0, count: 1_600))
        // Detached low, like AneSchedulerTests.historyPassRunsAtUtility: awaiting from the suite would escalate it.
        let done = Mutex(false)
        Task.detached(priority: .low) {
            _ = try await session.finish()
            done.withLock { $0 = true }
        }
        await eventually("history final ran") { done.withLock { $0 } }
        #expect(ultra.calls.withLock { $0.transcribePriorities.last } == .utility)
    }

    // MARK: Model self-test (add-model-self-test D2, D5)

    @Test("selfTest session runs on historyPass") func selfTestSessionRunsOnHistoryPass() async throws {
        defer { store.remove() }
        try store.install(.ultra)
        let engine = makeEngine(makeLoader())
        _ = await engine.prepare()
        await eventually("ultra ready") { await state(engine, .ultra) == .ready }
        let (id, session) = try await engine.beginSession(language: .en, kind: .selfTest, preferred: .ultra).get()
        #expect(id == .ultra)
        #expect(await (session as? DictationSession)?.jobKind == .historyPass)

        clock.advance(by: .seconds(2))
        await session.append([Float](repeating: 0, count: 1_600))
        await eventually("re-warm ran") { ultra.calls.withLock { $0.prewarmCount } == 2 }
        #expect(ultra.calls.withLock { $0.prewarmPriorities.last } == .utility)

        // Detached low, like historySessionFinalRunsAsAHistoryPass: awaiting from the suite would escalate it.
        let done = Mutex(false)
        Task.detached(priority: .low) {
            _ = try await session.finish()
            done.withLock { $0 = true }
        }
        await eventually("selfTest final ran") { done.withLock { $0 } }
        #expect(ultra.calls.withLock { $0.transcribePriorities.last } == .utility)
    }

    @Test("status read after a failed load reports failed and starts no load")
    func statusReadAfterAFailedLoadStartsNoLoad() async throws {
        defer { store.remove() }
        try store.install(.ultra)
        let loader = makeLoader(failing: [.ultra])
        let engine = makeEngine(loader)
        _ = await engine.prepare()
        await eventually("ultra failed") { await failure(engine, .ultra) != nil }

        for _ in 0..<3 {
            let status = await engine.currentStatus()
            let failed = if case .failed = status.engines[.ultra] { true } else { false }
            #expect(failed)
            #expect(status.appleLanguages == [.en])
        }
        try await Task.sleep(for: .milliseconds(50))
        #expect(loader.loads.withLock { $0.map(\.engine) } == [.ultra])
        #expect(await failure(engine, .ultra) != nil)
    }

    // MARK: Word boosting (add-personalization D6)

    private func makeBoostedEngine(_ backend: FakeBoostBackend, deadline: @escaping BoostDeadline) -> SpeechEngine {
        SpeechEngine(
            loader: makeLoader().load, apple: apple, clock: clock.read, root: store.root, specs: store.specs,
            keepAlive: keepAlive.hook, boostBackend: backend, boostSpec: store.boostSpec, boostDeadline: deadline)
    }

    @Test func statusReportsTheBoostingModel() async throws {
        defer { store.remove() }
        try store.installBoost()
        let engine = makeBoostedEngine(FakeBoostBackend(), deadline: {})
        #expect(await engine.prepare().boosting == .notInstalled)
        await engine.boosting.request(enabled: true).value
        #expect(await engine.prepare().boosting == .ready)
        await engine.boosting.request(enabled: false).value
        #expect(await engine.status.boosting == .notInstalled)
    }

    @Test func vocabularyNotReadyAfterTheDeadlineIsLoggedAsLate() async throws {
        defer { store.remove() }
        try store.install(.ultra)
        try store.installBoost()
        let build = Gate()
        let model = FakeBoostModel(session: FakeBoostSession(), gate: build)
        let engine = makeBoostedEngine(FakeBoostBackend(makeModel: { model }), deadline: {})
        _ = await engine.prepare()
        await engine.boosting.request(enabled: true).value
        await eventually("ultra ready") { await state(engine, .ultra) == .ready }
        let pending = PendingBoost()
        let (_, session) = try await engine.beginSession(language: .en, boost: pending).get()
        let boosting = engine.boosting
        pending.start { await boosting.makeSession(terms: [BoostTerm(text: "siobhan")]) }
        await session.append([Float](repeating: 0, count: 1_600))
        let result = try await session.finish()
        #expect(result.boost == .skipped(.late))
        // The responder passes that reason to the log builder.
        #expect(SpeechServiceResponder.boostLine(result.boost) == PersonalizationLogLine.boostSkipped(.late))
        build.open()
    }

    @Test func boostLinesUseTheBuildersWithCountsOnly() {
        let replacements = [BoostReplacement(original: "shivon", replacement: "siobhan")]
        #expect(
            SpeechServiceResponder.boostLine(.rescored(replacements: replacements, milliseconds: 21))
                == PersonalizationLogLine.boostResult(replacements: 1, milliseconds: 21))
        #expect(SpeechServiceResponder.boostLine(nil) == nil)
        #expect(SpeechServiceResponder.boostReplacements(.skipped(.late)) == nil)
        #expect(
            SpeechServiceResponder.boostReplacements(.rescored(replacements: replacements, milliseconds: nil))
                == replacements)
        let line = SpeechServiceResponder.boostLine(.rescored(replacements: replacements, milliseconds: 21)) ?? ""
        #expect(!line.contains("siobhan") && !line.contains("shivon"))
    }
}
