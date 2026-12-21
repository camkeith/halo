import CryptoKit
import Foundation
import HaloCore
import HaloModels
import HaloPlatform
import HaloUI
import Observation
import Synchronization
import Testing

@testable import Halo

/// What the fake service received, in order. `setGuard` never opens a connection; every other call would.
private enum ServiceCall: Equatable, Sendable {
    case guardState(Bool)
    case status
    case activate(String)
    case quickCheck(String)
    case speedCheck(String)
}

/// The language model service from fixed answers.
private final class FakeLanguageModelService: LanguageModelService {
    struct State {
        var calls: [ServiceCall] = []
        var live = false
        var quickCheck = QuickCheckResult(passed: true, stages: ["B": 1, "B0": 1, "C": 1])
        var outcome: SwitchOutcome = .selected
        /// Models whose quick check finds too little memory.
        var tooLarge: Set<String> = []
        /// Models whose quick check the service holds until the test lets it go.
        var held: Set<String> = []
        /// Models whose quick check the service ends for another model's load.
        var ended: Set<String> = []
    }

    static let refusal = LLMServiceError.notEnoughMemory(neededBytes: 22_000_000_000, freeBytes: 9_000_000_000)

    let state = Mutex(State())

    var calls: [ServiceCall] { state.withLock { $0.calls } }
    /// Calls that would open a connection to the service.
    var connectingCalls: [ServiceCall] {
        calls.filter { if case .guardState = $0 { false } else { true } }
    }

    private func record(_ call: ServiceCall) { state.withLock { $0.calls.append(call) } }

    var hasLiveConnection: Bool { state.withLock { $0.live } }

    func status() async throws -> LLMServiceStatus {
        record(.status)
        return LLMServiceStatus(memoryBytes: 48 * HardwareModelTiers.gibibyte, workingSetBytes: 0, freeBytes: 0)
    }

    func activate(_ activation: ActivateRequest) async throws -> SwitchOutcome {
        record(.activate(activation.spec.id))
        return state.withLock { $0.outcome }
    }

    func quickCheck(_ spec: ModelSpec) async throws -> QuickCheckResult {
        record(.quickCheck(spec.id))
        while state.withLock({ $0.held.contains(spec.id) }) { try await Task.sleep(for: .milliseconds(1)) }
        if state.withLock({ $0.ended.contains(spec.id) }) { throw LLMServiceError.cancelled }
        if state.withLock({ $0.tooLarge.contains(spec.id) }) { throw Self.refusal }
        return state.withLock { $0.quickCheck }
    }

    func speedCheck(_ spec: ModelSpec) async throws -> SpeedMeasurement {
        record(.speedCheck(spec.id))
        return SpeedMeasurement(
            modelID: spec.id, chip: "Apple M4 Max", memoryGB: 48, onCharger: true, lowPower: false, loadSeconds: 2,
            loadBytesPerSecond: 1_500_000_000, prefillTokPerSec: 900, decodeTokPerSec: 100, spreadPercent: 2,
            peakBytes: 4_000_000_000, date: Date(timeIntervalSince1970: 1_800_000_000))
    }

    func setGuard(held: Bool) async { record(.guardState(held)) }
}

/// The store's readiness and the guard stream, driven by the test.
@MainActor @Observable private final class FakeInstalls: LanguageModelInstalls {
    var readiness: [ModelSpec.ID: ModelReadiness] = [:]
    var isGuardHeld = false
    @ObservationIgnored private(set) var registered: [ModelSpec.ID] = []
    @ObservationIgnored let guardStream: AsyncStream<Bool>
    @ObservationIgnored let guardContinuation: AsyncStream<Bool>.Continuation

    init() {
        (guardStream, guardContinuation) = AsyncStream<Bool>.makeStream()
    }

    func register(_ specs: [ModelSpec]) {
        for spec in specs where readiness[spec.id] == nil {
            readiness[spec.id] = .missing
            registered.append(spec.id)
        }
    }

    func guardChanges() -> AsyncStream<Bool> { guardStream }

    func install(_ id: ModelSpec.ID) {
        readiness[id] = .ready(URL(fileURLWithPath: "/tmp/\(id)"))
    }
}

/// `LanguageModelCoordinator` with a fake service, a fake guard stream and fake probes (add-llm-service task 7.1).
@Suite @MainActor struct LanguageModelCoordinatorTests {
    static let model4B = ModelRegistry.qwen35_4B.id
    static let model9B = ModelRegistry.qwen35_9B.id
    static let model36 = ModelRegistry.qwen36_35BA3B.id

    fileprivate let service = FakeLanguageModelService()
    fileprivate let installs = FakeInstalls()
    let clock = TestClock()
    let pressure = AsyncStream<LLMPressure>.makeStream()
    let defaults: UserDefaults

    init() {
        let suite = "LanguageModelCoordinatorTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
    }

    func probes(
        memory: UInt64 = 16 * HardwareModelTiers.gibibyte, free: Int64 = 8_000_000_000, lowPower: Bool = false,
        workingSet: UInt64 = 12_884_901_888
    ) -> LanguageModelProbes {
        let stream = pressure.stream
        return LanguageModelProbes(
            memoryBytes: memory, workingSetBytes: { workingSet }, freeBytes: { free }, lowPowerMode: { lowPower },
            thermalSerious: { false }, pressure: { stream })
    }

    func makeCoordinator(
        memory: UInt64 = 16 * HardwareModelTiers.gibibyte, lowPower: Bool = false
    ) -> LanguageModelCoordinator {
        let clock = clock
        return LanguageModelCoordinator(
            client: service, installs: installs, probes: probes(memory: memory, lowPower: lowPower), defaults: defaults,
            sleep: { try await clock.sleep(for: $0) })
    }

    /// Lets queued main-actor tasks run without moving the test clock.
    func settle() async {
        for _ in 0..<20 { await Task.yield() }
        try? await Task.sleep(for: .milliseconds(20))
    }

    @Test func registersTheLanguageModels() {
        _ = makeCoordinator()
        #expect(installs.registered == ModelRegistry.languageModels.map(\.id))
    }

    @Test func guardHeldThenReleasedIsForwarded() async {
        let coordinator = makeCoordinator()
        coordinator.start()
        installs.guardContinuation.yield(true)
        #expect(await eventually { service.calls == [.guardState(true)] })
        installs.guardContinuation.yield(false)
        #expect(await eventually { service.calls == [.guardState(true), .guardState(false)] })
    }

    @Test func keyDownWithNoLiveConnectionMakesNoServiceCall() async {
        let coordinator = makeCoordinator()
        coordinator.start()
        installs.guardContinuation.yield(true)
        #expect(await eventually { service.calls == [.guardState(true)] })
        await settle()
        #expect(service.connectingCalls.isEmpty)
    }

    @Test func settingsWithNoLiveConnectionPollsNothing() async {
        let coordinator = makeCoordinator()
        coordinator.setModelsPaneVisible(true)
        for _ in 0..<3 {
            #expect(await eventually { clock.sleepers == 1 })
            clock.advance(by: LanguageModelCoordinator.statusPollInterval)
        }
        await settle()
        #expect(service.calls.isEmpty)
        // With a live connection the same pane asks for the status.
        service.state.withLock { $0.live = true }
        clock.advance(by: LanguageModelCoordinator.statusPollInterval)
        #expect(await eventually { service.calls.contains(.status) })
        coordinator.setModelsPaneVisible(false)
    }

    @Test func anInstallRunsTheQuickCheckThenTheSpeedCheck() async {
        let coordinator = makeCoordinator()
        coordinator.start()
        installs.install(Self.model4B)
        #expect(await eventually { service.calls == [.quickCheck(Self.model4B), .speedCheck(Self.model4B)] })
        #expect(await eventually { coordinator.runningCheck == nil })
        #expect(coordinator.quickChecks[Self.model4B]?.passed == true)
        #expect(coordinator.speeds[Self.model4B]?.decodeTokPerSec == 100)
        #expect(coordinator.loadRate(.background) == 1_500_000_000)
    }

    @Test func askWaitsForTheSelectedDownloadToPassItsQuickCheck() async throws {
        let coordinator = makeCoordinator()
        installs.readiness[Self.model4B] = .downloading(completedBytes: 1, totalBytes: 2)
        let model = try #require(coordinator.askModel(preferred: nil))
        #expect(model.id == Self.model4B)
        let wait = try #require(model.waitUntilReady)
        let readiness = Task { try await wait() }
        defer { readiness.cancel() }

        installs.install(Self.model9B)
        try #require(await coordinator.useAsMainModel(Self.model9B) == .switched)
        #expect(coordinator.askModel(preferred: nil)?.id == Self.model9B)
        installs.install(Self.model4B)
        #expect(!coordinator.qualifiedAskModels.contains { $0.id == Self.model4B })
        try #require(await coordinator.useAsMainModel(Self.model4B) == .switched)
        #expect(try await readiness.value)

        let selected = coordinator.askModel(preferred: Self.model9B)
        #expect(selected?.id == Self.model9B)
        #expect(selected?.waitUntilReady == nil)
        #expect(coordinator.mainModelID == Self.model4B)
    }

    @Test func waitingAskReplyKeepsTheFileCheckFailure() async throws {
        let coordinator = makeCoordinator()
        let modelID = Self.model4B
        installs.readiness[modelID] = .downloading(completedBytes: 1, totalBytes: 2)
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let service = AskServiceExitTests.FileCheckFailure()
        let runner = AskRunner(store: fixture.store, service: service, tier: .essentials)
        let session = AskSession(store: fixture.store, runner: runner, languageModels: coordinator)
        let question = "What did we decide about the orchard?"
        session.draft = question
        var chat: String?
        await session.sendFirst { chat = $0 }
        let id = try #require(chat)
        installs.readiness[modelID] = .failed(.integrity(.checksumMismatch(path: "model.safetensors")))
        await runner.waitForReply(in: id)
        let version = try #require(try await fixture.store.conversation(id: id)?.selectedPath().first)
        let details = try await fixture.store.replyDetails(conversationID: id)[version.id]
        #expect(version.text == question)
        #expect(version.reply?.state == .failed)
        #expect(version.reply?.modelID == modelID)
        #expect(details?.failure == AskLogLine.FailureReason.modelCheckFailed.rawValue)
        #expect(await service.requests.isEmpty)
    }

    @Test func theFirstPassingInstallBecomesTheMainModel() async {
        let coordinator = makeCoordinator()
        coordinator.start()
        #expect(coordinator.selectedModelID == nil)
        installs.install(Self.model4B)
        #expect(await eventually { coordinator.selectedModelID == Self.model4B })
        #expect(coordinator.mainModelID == Self.model4B)
        #expect(defaults.string(forKey: LanguageModelCoordinator.mainModelKey) == Self.model4B)
        // Selecting it launched nothing beyond the two checks.
        #expect(await eventually { service.connectingCalls.count == 2 })
    }

    @Test func anUnrunQuickCheckRunsBeforeActivate() async {
        installs.install(Self.model9B)
        let coordinator = makeCoordinator()
        let result = await coordinator.useAsMainModel(Self.model9B)
        #expect(result == .switched)
        #expect(service.calls == [.quickCheck(Self.model9B), .activate(Self.model9B)])
        #expect(coordinator.selectedModelID == Self.model9B)
    }

    @Test func aVerifiedLocalModelCanBeSelectedWhileOffline() async throws {
        let suite = "halo-local-model-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: "network.offline")
        let settings = ModelEgressSettings(defaults: defaults)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        defer { try? FileManager.default.removeItem(at: root) }
        let data = Data("Fixture weights".utf8)
        let file = ModelFile(
            path: "weights.bin", size: Int64(data.count),
            sha256: SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined())
        let spec = ModelSpec(
            id: "fixture-model", repo: "test/model", revision: String(repeating: "a", count: 40),
            files: [file], license: "test", attribution: "test")
        let directory = ModelStoreLocation.installDirectory(for: spec, root: root)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: directory.appending(path: file.path))

        let source = StartupFileSource()
        let store = ModelStore(root: root, source: source, egress: settings.policy, availableCapacity: { _ in .max })
        let resources = ResourceCoordinator(store: store, models: [spec], defaults: defaults)
        let entry = CatalogEntry(
            base: spec.name, displayName: spec.name, spec: spec, license: spec.license, openSource: true,
            modelType: "fixture",
            geometry: .init(
                textWeightBytes: file.size, decodeBytesPerToken: file.size, kvBytesPerToken: 0, fixedStateBytes: 0,
                maxContext: 16_000), results: [])
        let catalog = ModelCatalog(
            sequence: 1, generatedAt: .distantPast, promptVersion: 1, gateVersion: 1, selectionRule: "fixture",
            entries: [entry])
        let coordinator = LanguageModelCoordinator(
            client: service, installs: resources, catalog: catalog, probes: probes(), defaults: defaults)

        try #require(settings.isOffline)
        await resources.verify(spec.id)
        try #require(resources.readiness[spec.id] == .ready(directory))
        #expect(await coordinator.useAsMainModel(spec.id) == .switched)
        #expect(coordinator.selectedModelID == spec.id)
        #expect(defaults.string(forKey: LanguageModelCoordinator.mainModelKey) == spec.id)
        #expect(service.calls == [.quickCheck(spec.id), .activate(spec.id)])
        #expect(settings.isOffline)
        #expect(source.repos.isEmpty)
    }

    @Test func aFailedQuickCheckNeverActivates() async {
        installs.install(Self.model4B)
        installs.install(Self.model9B)
        defaults.set(Self.model4B, forKey: LanguageModelCoordinator.mainModelKey)
        service.state.withLock { $0.quickCheck = QuickCheckResult(passed: false, failure: "it leaked <think>") }
        let coordinator = makeCoordinator()
        let result = await coordinator.useAsMainModel(Self.model9B)
        #expect(result == .quickCheckFailed("it leaked <think>"))
        #expect(service.calls == [.quickCheck(Self.model9B)])
        #expect(coordinator.selectedModelID == Self.model4B)
        // A second attempt reads the recorded failure and asks the service nothing.
        #expect(await coordinator.useAsMainModel(Self.model9B) == .quickCheckFailed("it leaked <think>"))
        #expect(service.calls == [.quickCheck(Self.model9B)])
    }

    @Test func aRefusedSwitchKeepsThePreviousSelection() async {
        installs.install(Self.model4B)
        installs.install(Self.model9B)
        defaults.set(Self.model4B, forKey: LanguageModelCoordinator.mainModelKey)
        service.state.withLock { $0.outcome = .refused(.integrity("model.safetensors")) }
        let coordinator = makeCoordinator()
        let result = await coordinator.useAsMainModel(Self.model9B)
        #expect(result == .refused(.integrity("model.safetensors")))
        #expect(coordinator.selectedModelID == Self.model4B)
        #expect(coordinator.refusals[Self.model9B] == .integrity("model.safetensors"))
        #expect(defaults.string(forKey: LanguageModelCoordinator.mainModelKey) == Self.model4B)
    }

    @Test func aQueuedSwitchWaitsForMemoryAndKeepsTheSelection() async {
        installs.install(Self.model4B)
        installs.install(Self.model9B)
        defaults.set(Self.model4B, forKey: LanguageModelCoordinator.mainModelKey)
        service.state.withLock { $0.outcome = .queued(neededBytes: 10_200_000_000, freeBytes: 6_100_000_000) }
        let coordinator = makeCoordinator()
        let result = await coordinator.useAsMainModel(Self.model9B)
        #expect(result == .queued(neededBytes: 10_200_000_000, freeBytes: 6_100_000_000))
        #expect(coordinator.queuedSwitch?.modelID == Self.model9B)
        #expect(coordinator.selectedModelID == Self.model4B)
        coordinator.cancelQueuedSwitch()
        #expect(coordinator.queuedSwitch == nil)
    }

    @Test func aQueuedSwitchRetriesOnceTheServiceWouldAdmitIt() async {
        installs.install(Self.model4B)
        installs.install(Self.model9B)
        defaults.set(Self.model4B, forKey: LanguageModelCoordinator.mainModelKey)
        // The service counts the resident model the switch unloads: 4.5 GB free after it, 6 GB needed, and the
        // 1 GiB margin on a 16 GB Mac, so it admits once 2.57 GB more is free here.
        service.state.withLock { $0.outcome = .queued(neededBytes: 6_000_000_000, freeBytes: 4_500_000_000) }
        let free = Mutex<Int64>(1_500_000_000)
        var probes = probes()
        probes.freeBytes = { free.withLock { $0 } }
        let clock = clock
        let coordinator = LanguageModelCoordinator(
            client: service, installs: installs, probes: probes, defaults: defaults,
            sleep: { try await clock.sleep(for: $0) })
        let activations = { self.service.calls.filter { $0 == .activate(Self.model9B) }.count }
        _ = await coordinator.useAsMainModel(Self.model9B)
        #expect(activations() == 1)

        free.withLock { $0 = 4_000_000_000 }
        #expect(await eventually { clock.sleepers == 1 })
        clock.advance(by: LanguageModelCoordinator.queuedSwitchPoll)
        await settle()
        #expect(activations() == 1)

        // Raw free memory (4.6 GB) is still below the 6 GB the model needs, but the service would admit it.
        service.state.withLock { $0.outcome = .ready(loadMilliseconds: 900, beside: false) }
        free.withLock { $0 = 4_600_000_000 }
        #expect(await eventually { clock.sleepers == 1 })
        clock.advance(by: LanguageModelCoordinator.queuedSwitchPoll)
        #expect(await eventually { coordinator.selectedModelID == Self.model9B })
        #expect(activations() == 2)
        #expect(coordinator.queuedSwitch == nil)
    }

    @Test func pressureDelaysADueCheckUntilTenSecondsOfNormal() async {
        let coordinator = makeCoordinator()
        coordinator.start()
        pressure.continuation.yield(.warning)
        #expect(await eventually { coordinator.pressureHeld })
        installs.install(Self.model4B)
        pressure.continuation.yield(.normal)
        #expect(await eventually { clock.sleepers == 1 })
        clock.advance(by: .seconds(9))
        await settle()
        #expect(service.connectingCalls.isEmpty)
        clock.advance(by: .seconds(1))
        #expect(await eventually { service.calls.first == .quickCheck(Self.model4B) })
        #expect(!coordinator.pressureHeld)
    }

    @Test func persistedRecordsComeBack() async {
        installs.install(Self.model4B)
        let first = makeCoordinator()
        first.start()
        #expect(await eventually { service.calls.count == 2 && first.runningCheck == nil })
        let second = makeCoordinator()
        #expect(second.quickChecks[Self.model4B]?.passed == true)
        #expect(second.speeds[Self.model4B] != nil)
        #expect(second.selectedModelID == Self.model4B)
    }

    /// The settings of a Mac that ran the earlier engine: three models, Qwen3.6 in use, every check passed.
    private func settingsOfTheEarlierEngine() throws {
        for id in [Self.model4B, Self.model9B, Self.model36] { installs.install(id) }
        defaults.set(Self.model36, forKey: LanguageModelCoordinator.mainModelKey)
        let passed = QuickCheckResult(passed: true, stages: ["B": 1, "B0": 1, "C": 1])
        let records = Dictionary(
            uniqueKeysWithValues: ModelRegistry.languageModels.map {
                ("\($0.id)@\($0.revision)|0.31.4+3.31.4+1.4.0+3.2.1", passed)
            })
        defaults.set(try JSONEncoder().encode(records), forKey: LanguageModelCoordinator.quickChecksKey)
    }

    @Test func anEngineUpdateKeepsTheChosenModelAndChecksItFirst() async throws {
        try settingsOfTheEarlierEngine()
        let coordinator = makeCoordinator(memory: 48 * HardwareModelTiers.gibibyte)
        #expect(coordinator.quickChecks.isEmpty)
        #expect(coordinator.mainModelID == Self.model36)
        // Ask waits for the chosen model's check; another installed model does not answer in its place.
        let waiting = try #require(coordinator.askModel())
        #expect(waiting.id == Self.model36)
        #expect(waiting.waitUntilReady != nil)
        coordinator.start()
        #expect(await eventually { service.calls.count == 6 && coordinator.runningCheck == nil })
        #expect(service.calls.first == .quickCheck(Self.model36))
        #expect(coordinator.askModel()?.id == Self.model36)
        #expect(coordinator.askModel()?.waitUntilReady == nil)
        // The recommendation is new, the choice and the files are not.
        #expect(coordinator.tierDefaultID == ModelRegistry.qwen4_35BA3B.id)
        #expect(coordinator.mainModelID == Self.model36)
        #expect(defaults.string(forKey: LanguageModelCoordinator.mainModelKey) == Self.model36)
        #expect(coordinator.installedIDs.count == 3)
        #expect(!service.calls.contains { if case .activate = $0 { true } else { false } })
        // Downloading the new model changes nothing until the owner chooses it.
        installs.install(ModelRegistry.qwen4_35BA3B.id)
        #expect(await eventually { coordinator.quickChecks[ModelRegistry.qwen4_35BA3B.id]?.passed == true })
        #expect(coordinator.mainModelID == Self.model36)
        #expect(coordinator.askModel()?.id == Self.model36)
        #expect(await coordinator.useAsMainModel(ModelRegistry.qwen4_35BA3B.id) == .switched)
        #expect(coordinator.askModel()?.id == ModelRegistry.qwen4_35BA3B.id)
    }

    /// Settings › Models after the update on that Mac: Qwen3.6 stays in use, and the new model is the recommendation
    /// with its full download size.
    @Test func settingsRecommendTheNewModelAfterAnEngineUpdate() throws {
        try settingsOfTheEarlierEngine()
        let catalog = try #require(LanguageModelCoordinator.bundledCatalog())
        let coordinator = LanguageModelCoordinator(
            client: service, installs: installs, catalog: catalog,
            probes: probes(memory: 48 * HardwareModelTiers.gibibyte, workingSet: 40_200_896_512), defaults: defaults)
        var facts = LanguageModelFacts()
        facts.readiness = installs.readiness
        facts.selectedID = coordinator.selectedModelID
        facts.mainID = coordinator.mainModelID
        facts.memoryBytes = 48 * HardwareModelTiers.gibibyte
        facts.budgetBytes = coordinator.budgetBytes
        facts.catalog = catalog
        // `coordinator.pick` counts with the chip of the Mac that runs the test, and a slow one gets a smaller model.
        facts.pick = CatalogRanking.mainModel(
            catalog: catalog, memoryBytes: 48 * HardwareModelTiers.gibibyte, budgetBytes: coordinator.budgetBytes,
            chip: LanguageModelCoordinator.chipProfile("Apple M4 Max"), quickChecks: coordinator.quickChecks,
            speeds: coordinator.speeds)
        facts.tierDefaultID = coordinator.tierDefaultID
        let state = LanguageModelsViewState.make(facts.input)
        let current = try #require(state.rows.first { $0.id == Self.model36 })
        #expect(current.state.words == "Main model · on disk")
        #expect(state.rows.map(\.id) == [Self.model4B, Self.model9B, Self.model36])
        let best = try #require(state.best?.rows.first)
        #expect(best.id == ModelRegistry.qwen4_35BA3B.id)
        #expect(best.canDownload)
        #expect(best.evidence.hasPrefix("31.3 GB"))
        #expect(ModelRegistry.qwen4_35BA3B.totalBytes == 31_275_327_258)
    }

    @Test func aWaitingQuestionRunsItsCheckInLowPowerMode() async throws {
        try settingsOfTheEarlierEngine()
        let coordinator = makeCoordinator(memory: 48 * HardwareModelTiers.gibibyte, lowPower: true)
        coordinator.start()
        await settle()
        #expect(service.connectingCalls.isEmpty)
        let wait = try #require(coordinator.askModel()?.waitUntilReady)
        #expect(try await wait())
        await settle()
        // Only the check the question needs; the others still wait for power.
        #expect(service.connectingCalls == [.quickCheck(Self.model36)])
    }

    /// After an engine update the chosen model needs a check that this Mac has no memory for: the question hears it,
    /// the other models get their checks, the choice stays, and the check runs again by itself, never in a loop.
    @Test func aCheckWithoutMemoryEndsTheQuestionAndRunsAgainByItself() async throws {
        try settingsOfTheEarlierEngine()
        service.state.withLock { $0.tooLarge = [Self.model36] }
        let coordinator = makeCoordinator(memory: 48 * HardwareModelTiers.gibibyte)
        let wait = try #require(coordinator.askModel()?.waitUntilReady)
        await #expect(throws: FakeLanguageModelService.refusal) { _ = try await wait() }
        let first: [ServiceCall] = [
            .quickCheck(Self.model36), .quickCheck(Self.model4B), .speedCheck(Self.model4B), .quickCheck(Self.model9B),
            .speedCheck(Self.model9B),
        ]
        #expect(await eventually { coordinator.runningCheck == nil && service.calls.count >= first.count })
        #expect(service.calls == first)
        #expect(Set(coordinator.qualifiedAskModels.map(\.id)) == [Self.model4B, Self.model9B])
        // Another model being ready changes nothing the owner chose.
        #expect(coordinator.mainModelID == Self.model36 && coordinator.askModel()?.id == Self.model36)
        #expect(defaults.string(forKey: LanguageModelCoordinator.mainModelKey) == Self.model36)

        for attempt in 1...2 {
            #expect(await eventually { clock.sleepers == 1 })
            clock.advance(by: LanguageModelCoordinator.conditionRetry - .seconds(1))
            // Download progress and other readiness changes do not ask sooner.
            installs.readiness[ModelRegistry.qwen4_35BA3B.id] = .queued(position: 1)
            await settle()
            installs.readiness[ModelRegistry.qwen4_35BA3B.id] = .missing
            await settle()
            #expect(service.calls.count == first.count + attempt - 1)
            if attempt == 2 { service.state.withLock { $0.tooLarge = [] } }
            clock.advance(by: .seconds(1))
            #expect(await eventually { service.calls.count >= first.count + attempt })
            #expect(service.calls[first.count + attempt - 1] == .quickCheck(Self.model36))
        }
        #expect(await eventually { coordinator.quickChecks[Self.model36]?.passed == true })
        #expect(coordinator.askModel()?.waitUntilReady == nil)
    }

    /// A question that gave up for lack of memory must not leave the summary without its check until the next launch.
    @Test func aSummaryIsWrittenOnceTheRefusedCheckFindsMemory() async throws {
        installs.install(Self.model9B)
        service.state.withLock { $0.tooLarge = [Self.model9B] }
        let coordinator = makeCoordinator(memory: 48 * HardwareModelTiers.gibibyte)
        coordinator.start()
        let temporary = try await TemporaryStore()
        let writer = FakeSummaryService([.reply(MeetingSummarizerTests.reply)])
        let summarizer = MeetingSummarizer(
            .init(
                store: temporary.store, service: writer, model: { coordinator.summaryModel }, isRecording: { false },
                settings: MeetingSettings(defaults: defaults)))
        let id = try await temporary.store.finishedMeeting(at: Date(), turns: MeetingSummarizerTests.turns)
        await summarizer.transcriptWritten(id)
        let wait = try #require(coordinator.askModel()?.waitUntilReady)
        await #expect(throws: FakeLanguageModelService.refusal) { _ = try await wait() }
        #expect(await eventually { summarizer.activities[id] == .waitingForModel })
        #expect(writer.requests.isEmpty)

        service.state.withLock { $0.tooLarge = [] }
        #expect(await eventually { clock.sleepers == 1 && coordinator.runningCheck == nil })
        clock.advance(by: LanguageModelCoordinator.conditionRetry)
        #expect(await eventually { coordinator.summaryModel == .ready(ModelRegistry.qwen35_9B) })
        await summarizer.settle()
        #expect(try await temporary.store.meetingSummary(meetingID: id) != nil)
    }

    /// Moves the clock on in steps of 10 s or less, so that the timers see every step.
    private func pass(_ duration: Duration) async {
        var left = duration
        while left > .zero {
            let step = min(left, .seconds(10))
            await settle()
            clock.advance(by: step)
            left -= step
        }
        await settle()
    }

    /// Runs `wait` as a question does: it must end with `error` after `duration`, not a second sooner.
    private func expectTheQuestionEnds<E: Error & Equatable>(
        after duration: Duration, with error: E,
        _ wait: @escaping @Sendable () async throws -> Bool
    ) async {
        let ended = Mutex(false)
        let question = Task {
            defer { ended.withLock { $0 = true } }
            return try await wait()
        }
        await pass(duration - .seconds(1))
        #expect(!ended.withLock { $0 })
        clock.advance(by: .seconds(1))
        #expect(await eventually { ended.withLock { $0 } })
        question.cancel()
        await #expect(throws: error) { try await question.value }
    }

    @Test func aSlowCheckAnswersTheSameQuestion() async throws {
        service.state.withLock { $0.held = [Self.model36] }
        let coordinator = makeCoordinator(memory: 48 * HardwareModelTiers.gibibyte)
        coordinator.start()
        installs.install(Self.model36)
        let wait = try #require(coordinator.askModel()?.waitUntilReady)
        let question = Task { try await wait() }
        await pass(.seconds(60))
        service.state.withLock { $0.held = [] }
        #expect(try await question.value)
        #expect(service.calls.filter { $0 == .quickCheck(Self.model36) }.count == 1)
    }

    /// The check's own load can bring the warning. It goes on, and so does its question.
    @Test func aWarningDuringTheCheckDoesNotEndItsQuestion() async throws {
        service.state.withLock { $0.held = [Self.model36] }
        let coordinator = makeCoordinator(memory: 48 * HardwareModelTiers.gibibyte)
        coordinator.start()
        installs.install(Self.model36)
        let wait = try #require(coordinator.askModel()?.waitUntilReady)
        let question = Task { try await wait() }
        await pass(.seconds(20))
        #expect(service.calls == [.quickCheck(Self.model36)])
        pressure.continuation.yield(.warning)
        #expect(await eventually { coordinator.pressureHeld })
        await pass(.seconds(40))
        service.state.withLock { $0.held = [] }
        #expect(try await question.value)
        #expect(coordinator.pressureHeld)
    }

    /// The service ends the check under the warning, and no retry starts before the warning is over: the question ends
    /// then, not at its 2 minutes.
    @Test func aCheckThatEndsUnderAWarningEndsItsQuestion() async throws {
        service.state.withLock { $0.held = [Self.model36] }
        let coordinator = makeCoordinator(memory: 48 * HardwareModelTiers.gibibyte)
        coordinator.start()
        installs.install(Self.model36)
        let wait = try #require(coordinator.askModel()?.waitUntilReady)
        let ended = Mutex(false)
        let question = Task {
            defer { ended.withLock { $0 = true } }
            return try await wait()
        }
        await pass(.seconds(20))
        pressure.continuation.yield(.warning)
        #expect(await eventually { coordinator.pressureHeld })
        await pass(.seconds(20))
        #expect(!ended.withLock { $0 })
        service.state.withLock {
            $0.ended = [Self.model36]
            $0.held = []
        }
        #expect(await eventually { ended.withLock { $0 } })
        question.cancel()
        await #expect(throws: LLMServiceError.notEnoughMemory(neededBytes: 0, freeBytes: 0)) {
            try await question.value
        }
    }

    /// Memory pressure that begins after the 30 s, behind another model's check, ends the question at once.
    @Test func aLateMemoryWarningEndsTheQuestion() async throws {
        service.state.withLock { $0.held = [Self.model4B] }
        let coordinator = makeCoordinator(memory: 48 * HardwareModelTiers.gibibyte)
        coordinator.start()
        installs.install(Self.model4B)
        #expect(await eventually { service.calls == [.quickCheck(Self.model4B)] })
        installs.install(Self.model36)
        let wait = try #require(coordinator.askModel(preferred: Self.model36)?.waitUntilReady)
        let question = Task { try await wait() }
        await pass(.seconds(50))
        pressure.continuation.yield(.warning)
        await #expect(throws: LLMServiceError.notEnoughMemory(neededBytes: 0, freeBytes: 0)) {
            try await question.value
        }
        service.state.withLock { $0.held = [] }
    }

    /// Under a memory warning no check starts. The question hears it, and the checks run once the warning is over.
    @Test func aQuestionUnderAMemoryWarningEnds() async throws {
        let coordinator = makeCoordinator(memory: 48 * HardwareModelTiers.gibibyte)
        coordinator.start()
        pressure.continuation.yield(.warning)
        #expect(await eventually { coordinator.pressureHeld })
        installs.install(Self.model36)
        let wait = try #require(coordinator.askModel()?.waitUntilReady)
        await expectTheQuestionEnds(
            after: LanguageModelCoordinator.questionMemoryWait,
            with: LLMServiceError.notEnoughMemory(neededBytes: 0, freeBytes: 0), wait)
        #expect(service.calls.isEmpty)

        pressure.continuation.yield(.normal)
        #expect(await eventually { clock.sleepers == 1 })
        clock.advance(by: LanguageModelCoordinator.pressureSettle)
        #expect(await eventually { coordinator.mainModelID == Self.model36 })
        // A checked model answers during a warning too: nothing to wait for.
        pressure.continuation.yield(.warning)
        #expect(await eventually { coordinator.pressureHeld })
        #expect(coordinator.askModel()?.waitUntilReady == nil)
    }

    /// A check that never ends, its own or another model's ahead of it: the question ends without blaming the
    /// memory, and the check goes on.
    @Test(arguments: [ModelRegistry.qwen36_35BA3B.id, ModelRegistry.qwen35_4B.id]) func aQuestionBehindAHeldCheckEnds(
        held: String
    ) async throws {
        service.state.withLock { $0.held = [held] }
        let coordinator = makeCoordinator(memory: 48 * HardwareModelTiers.gibibyte)
        coordinator.start()
        installs.install(held)
        #expect(await eventually { service.calls == [.quickCheck(held)] })
        installs.install(Self.model36)
        let wait = try #require(coordinator.askModel(preferred: Self.model36)?.waitUntilReady)
        await expectTheQuestionEnds(
            after: LanguageModelCoordinator.questionCheckWait, with: AskRunner.Model.StillChecking(), wait)
        #expect(service.calls == [.quickCheck(held)])

        service.state.withLock { $0.held = [] }
        #expect(await eventually { coordinator.quickChecks[Self.model36]?.passed == true })
    }

    /// The service ends the check for another model's load. It runs again after its pause, inside the question's wait.
    @Test func aQuestionOutlastsACheckThatTheServiceEnded() async throws {
        service.state.withLock { $0.ended = [Self.model36] }
        let coordinator = makeCoordinator(memory: 48 * HardwareModelTiers.gibibyte)
        coordinator.start()
        installs.install(Self.model36)
        let wait = try #require(coordinator.askModel()?.waitUntilReady)
        let question = Task { try await wait() }
        await pass(LanguageModelCoordinator.conditionRetry - .seconds(1))
        #expect(service.calls == [.quickCheck(Self.model36)])
        #expect(coordinator.quickChecks[Self.model36] == nil)
        service.state.withLock { $0.ended = [] }
        await pass(.seconds(1))
        #expect(try await question.value)
    }

    /// Only the wait for the check is limited, not the download before it.
    @Test func aQuestionWaitsForADownloadAsLongAsItTakes() async throws {
        let coordinator = makeCoordinator(memory: 48 * HardwareModelTiers.gibibyte)
        coordinator.start()
        installs.readiness[Self.model36] = .downloading(completedBytes: 1, totalBytes: 2)
        let wait = try #require(coordinator.askModel()?.waitUntilReady)
        let question = Task { try await wait() }
        await settle()
        clock.advance(by: LanguageModelCoordinator.questionCheckWait * 10)
        await settle()
        installs.install(Self.model36)
        #expect(try await question.value)
        #expect(await eventually { clock.sleepers == 0 })
    }

    /// Only the main model writes summaries, and only when it passed the test for them (add-meeting-notes D35).
    @Test(arguments: ModelRegistry.languageModels) func onlyAModelThatPassedWritesSummaries(spec: ModelSpec) async {
        let passed = [ModelRegistry.qwen4_35BA3B.id, Self.model9B].contains(spec.id)
        let coordinator = makeCoordinator(memory: 48 * HardwareModelTiers.gibibyte)
        #expect(coordinator.summaryModel == .missing)
        installs.readiness[spec.id] = .downloading(completedBytes: 1, totalBytes: 2)
        #expect(coordinator.summaryModel == (passed ? .preparing : .unsuitable(spec)))
        installs.install(spec.id)
        coordinator.start()
        #expect(await eventually { coordinator.mainModelID == spec.id })
        #expect(coordinator.summaryModel == (passed ? .ready(spec) : .unsuitable(spec)))
    }

    /// A person reads every result, so the verdict on summaries does not count (add-voice-commands, build note 21).
    @Test func commandsUseTheMainModelOnceItPassedItsCheck() async throws {
        let coordinator = makeCoordinator(memory: 16 * HardwareModelTiers.gibibyte)
        #expect(coordinator.commandModel == .missing)
        #expect(coordinator.commandModelID == nil)
        #expect(try await coordinator.prepareCommandModel() == false)
        installs.readiness[Self.model4B] = .downloading(completedBytes: 1, totalBytes: 2)
        #expect(coordinator.commandModel == .preparing)
        #expect(coordinator.commandModelID == Self.model4B)
        installs.install(Self.model4B)
        #expect(coordinator.commandModel == .preparing)
        #expect(try await coordinator.prepareCommandModel())
        #expect(coordinator.commandModel == .ready(ModelRegistry.qwen35_4B))
        #expect(coordinator.commandModelID == Self.model4B)
        #expect(coordinator.summaryModel == .unsuitable(ModelRegistry.qwen35_4B))
    }

    /// No second model steps in for the main one.
    @Test func changingTheMainModelChangesWhetherSummariesAreWritten() async {
        let coordinator = makeCoordinator(memory: 48 * HardwareModelTiers.gibibyte)
        installs.install(Self.model4B)
        installs.install(Self.model9B)
        coordinator.start()
        #expect(await eventually { coordinator.quickChecks.count == 2 && coordinator.runningCheck == nil })
        _ = await coordinator.useAsMainModel(Self.model4B)
        #expect(coordinator.summaryModel == .unsuitable(ModelRegistry.qwen35_4B))
        _ = await coordinator.useAsMainModel(Self.model9B)
        #expect(coordinator.summaryModel == .ready(ModelRegistry.qwen35_9B))
    }

    /// The models the page names are those Settings offers on this Mac.
    @Test(arguments: [
        (8, 5, []), (16, 12, []), (24, 17, [ModelRegistry.qwen35_9B.id]), (32, 22, [ModelRegistry.qwen35_9B.id]),
        // A 35B build that fits the budget of a 32 GB Mac is not offered there.
        (32, 32, [ModelRegistry.qwen35_9B.id]),
        (48, 37, [ModelRegistry.qwen35_9B.id, ModelRegistry.qwen4_35BA3B.id]),
    ]) func thePageNamesModelsThatFit(memory: UInt64, workingSet: UInt64, ids: [String]) throws {
        func coordinator(_ catalog: ModelCatalog?) -> LanguageModelCoordinator {
            LanguageModelCoordinator(
                client: service, installs: installs, catalog: catalog,
                probes: probes(
                    memory: memory * HardwareModelTiers.gibibyte, workingSet: workingSet * HardwareModelTiers.gibibyte),
                defaults: defaults)
        }
        let catalog = try #require(LanguageModelCoordinator.bundledCatalog())
        #expect(coordinator(catalog).summaryChoices?.map(\.id) == ids)
        // Without the catalog the fit is unknown, and Halo does not claim that the Mac is too small.
        #expect(coordinator(nil).summaryChoices?.map(\.id) == (memory == 8 ? [] : nil))
    }

    @Test func theBudgetNeverAsksTheService() {
        let coordinator = makeCoordinator(memory: 48 * HardwareModelTiers.gibibyte)
        #expect(
            coordinator.budgetBytes
                == LLMBudget.bytes(
                    memoryBytes: 48 * HardwareModelTiers.gibibyte, workingSetBytes: 12_884_901_888))
        #expect(coordinator.tierDefaultID == ModelRegistry.qwen4_35BA3B.id)
        #expect(service.calls.isEmpty)
    }

    @Test func anUnlistedChipUsesItsBaseChip() {
        #expect(LanguageModelCoordinator.chipProfile("Apple M4 Max") == .m4Max)
        #expect(LanguageModelCoordinator.chipProfile("Apple M4 Pro") == .m4)
        #expect(LanguageModelCoordinator.chipProfile("Apple M9") == .m1)
    }

    /// QA MODELS-6: Show in Finder on an installed copy that failed its check reveals its folder, still on disk.
    @Test func showInFinderRevealsAnInstallThatFailedItsCheck() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "halo-finder-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let spec = ModelRegistry.qwen35_4B
        let directory = ModelStoreLocation.installDirectory(for: spec, root: root)
        let failed = ModelReadiness.failed(.integrity(.sizeMismatch(path: "model.safetensors", expected: 2, actual: 1)))
        #expect(LanguageModelActions.finderURL(spec.id, specs: [spec], readiness: failed, root: root) == nil)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        #expect(LanguageModelActions.finderURL(spec.id, specs: [spec], readiness: failed, root: root) == directory)
        let ready = URL(filePath: "/models/ready")
        #expect(LanguageModelActions.finderURL(spec.id, specs: [], readiness: .ready(ready), root: root) == ready)
    }
}
