import Darwin
import Foundation
import HaloCore
import HaloModels
import Metal
import Observation

/// The language model service as the coordinator drives it; `LLMServiceClient` in the app, a fake in tests.
nonisolated protocol LanguageModelService: Sendable {
    var hasLiveConnection: Bool { get async }
    func status() async throws -> LLMServiceStatus
    func activate(_ activation: ActivateRequest) async throws -> SwitchOutcome
    func quickCheck(_ spec: ModelSpec) async throws -> QuickCheckResult
    func speedCheck(_ spec: ModelSpec) async throws -> SpeedMeasurement
    /// Stores the guard; sends it only over a live connection (add-llm-service D9).
    func setGuard(held: Bool) async
}

extension LLMServiceClient: LanguageModelService {}

/// The model store and the app-wide dictation guard as the coordinator sees them; `ResourceCoordinator` is the
/// real one (D9, D12).
protocol LanguageModelInstalls: AnyObject {
    var readiness: [ModelSpec.ID: ModelReadiness] { get }
    var isGuardHeld: Bool { get }
    func register(_ specs: [ModelSpec])
    func guardChanges() -> AsyncStream<Bool>
}

extension ResourceCoordinator: LanguageModelInstalls {}

/// What the coordinator reads about this Mac without launching the service (D5, D10, D12).
nonisolated struct LanguageModelProbes: Sendable {
    /// `hw.memsize`; nil when unreadable.
    var memoryBytes: UInt64?
    /// Metal's `recommendedMaxWorkingSetSize`; nil without a Metal device.
    var workingSetBytes: @Sendable () -> UInt64?
    /// Free plus inactive pages from `host_statistics64`.
    var freeBytes: @Sendable () -> Int64
    var lowPowerMode: @Sendable () -> Bool
    /// `ProcessInfo.thermalState` at serious or critical.
    var thermalSerious: @Sendable () -> Bool
    /// The app's own memory-pressure notices, mask `[.normal, .warning, .critical]`.
    var pressure: @Sendable () -> AsyncStream<LLMPressure>

    static let live = LanguageModelProbes(
        memoryBytes: ProcessInfo.processInfo.physicalMemory,
        workingSetBytes: { MTLCreateSystemDefaultDevice()?.recommendedMaxWorkingSetSize },
        freeBytes: freeAndInactiveBytes,
        lowPowerMode: { ProcessInfo.processInfo.isLowPowerModeEnabled },
        thermalSerious: {
            switch ProcessInfo.processInfo.thermalState {
            case .serious, .critical: true
            default: false
            }
        },
        pressure: pressureNotices)

    private static func freeAndInactiveBytes() -> Int64 {
        var info = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return 0 }
        return (Int64(info.free_count) + Int64(info.inactive_count)) * Int64(getpagesize())
    }

    private static func pressureNotices() -> AsyncStream<LLMPressure> {
        let (stream, continuation) = AsyncStream<LLMPressure>.makeStream()
        let source = PressureSource { continuation.yield($0) }
        continuation.onTermination = { _ in source.cancel() }
        return stream
    }
}

/// A memory-pressure dispatch source; the mask includes `.normal`, so paused checks resume (D10).
private nonisolated final class PressureSource: @unchecked Sendable {
    // Set once in init; a dispatch source is safe to use from any thread.
    private let source: any DispatchSourceMemoryPressure

    init(handler: @escaping @Sendable (LLMPressure) -> Void) {
        let source = DispatchSource.makeMemoryPressureSource(
            eventMask: [.normal, .warning, .critical], queue: .global(qos: .utility))
        source.setEventHandler { [weak source] in
            guard let event = source?.data else { return }
            handler(event.contains(.critical) ? .critical : event.contains(.warning) ? .warning : .normal)
        }
        self.source = source
        source.activate()
    }

    func cancel() { source.cancel() }
}

/// The app's side of the language models (add-llm-service D9, D12 to D17): registers them with the store, forwards
/// the dictation guard to the service, keeps the main-model selection, quick check results, speed measurements and
/// load rates, runs the quick check and the speed check after an install, and switches the main model. It owns no
/// guard and never launches the service for Settings or for a key-down.
@MainActor @Observable final class LanguageModelCoordinator {
    static let mainModelKey = "llm.mainModel"
    private static let askModelKey = "ask.model"
    static let quickChecksKey = "llm.quickChecks"
    static let speedsKey = "llm.speedMeasurements"
    static let loadRatesKey = "llm.loadRates"
    /// Settings › Models polls `status` this often while visible and the connection is live.
    static let statusPollInterval: Duration = .seconds(2)
    /// Checks wait this long after a `.normal` notice that follows `.warning` or `.critical` (D10).
    static let pressureSettle: Duration = .seconds(10)
    /// A question that memory pressure keeps from its check ends after this, as a checked model's answer does.
    static let questionMemoryWait: Duration = .seconds(30)
    /// A question waits this long for an installed model's check, whatever else holds it. Longer than
    /// `conditionRetry`, so that a check the service ended can run again for the same question.
    static let questionCheckWait: Duration = .seconds(120)
    /// How often a check held by Low Power Mode or thermal state, or a switch queued for memory, looks again.
    static let conditionRetry: Duration = .seconds(30)
    static let queuedSwitchPoll: Duration = .seconds(2)

    /// A check in flight, for the row's progress words.
    enum Check: Equatable {
        case quick(ModelSpec.ID)
        case speed(ModelSpec.ID)
    }

    /// The end of a Use as Main Model... request.
    enum SwitchResult: Equatable {
        case switched
        case queued(neededBytes: Int64, freeBytes: Int64)
        case quickCheckFailed(String)
        case refused(LLMServiceError)
    }

    /// Bytes a refused download still needed and the bytes free when it was refused.
    struct DiskRefusal: Equatable {
        var neededBytes: Int64
        var freeBytes: Int64
    }

    /// A switch the service queued until memory frees up (D6 step 4).
    struct QueuedSwitch: Equatable {
        var modelID: ModelSpec.ID
        var neededBytes: Int64
        var freeBytes: Int64
    }

    /// Language models in registry order, then catalog builds.
    let specs: [ModelSpec]
    let catalog: ModelCatalog?
    /// The assigned main model (`llm.mainModel`), nil until the selection rule picks one (D16, D17).
    private(set) var selectedModelID: ModelSpec.ID?
    private var preferredAskModelID: ModelSpec.ID?
    private(set) var serviceStatus: LLMServiceStatus?
    private(set) var runningCheck: Check?
    private(set) var queuedSwitch: QueuedSwitch?
    /// The last switch the service refused, by model id; cleared by a later switch to that model.
    private(set) var refusals: [ModelSpec.ID: LLMServiceError] = [:]
    /// True from a `.warning` or `.critical` notice until 10 s of `.normal`.
    private(set) var pressureHeld = false
    /// Downloads refused before any request because the disk lacks room (D12), by model id.
    private(set) var diskRefusals: [ModelSpec.ID: DiskRefusal] = [:]
    /// The no-model row's checkbox in Settings › Models (D16); not persisted.
    var pickChecked = true
    private var quickCheckRecords: [String: QuickCheckResult]
    private var speedRecords: [String: SpeedMeasurement]
    private var loadRates: [String: Double]

    @ObservationIgnored private let client: any LanguageModelService
    @ObservationIgnored private let installs: any LanguageModelInstalls
    @ObservationIgnored private let probes: LanguageModelProbes
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let sleep: @Sendable (Duration) async throws -> Void
    @ObservationIgnored private var workingSet: UInt64??
    @ObservationIgnored private var tasks: [Task<Void, Never>] = []
    @ObservationIgnored private var checkTask: Task<Void, Never>?
    @ObservationIgnored private var retryTask: Task<Void, Never>?
    @ObservationIgnored private var settleTask: Task<Void, Never>?
    @ObservationIgnored private var pollTask: Task<Void, Never>?
    @ObservationIgnored private var queuedSwitchTask: Task<Void, Never>?
    /// Checks that ended with an error other than a dropped connection; not retried in this run.
    @ObservationIgnored private var erroredChecks: Set<String> = []
    /// Checks that found too little memory; the others go first, and these run again after `conditionRetry`.
    @ObservationIgnored private var memoryRefusedChecks: Set<String> = []
    /// Why the check that a question waits for could not run, by model id, until the next question waits.
    private var awaitedErrors: [ModelSpec.ID: LLMServiceError] = [:]
    /// How long a question has waited for an installed model's check, at the two limits, by question.
    private var questionWaits: [UUID: Duration] = [:]
    /// Questions waiting for a model's quick check, by model id.
    @ObservationIgnored private var askWaits: [ModelSpec.ID: Int] = [:]

    init(
        client: any LanguageModelService, installs: any LanguageModelInstalls, catalog: ModelCatalog? = nil,
        probes: LanguageModelProbes = .live, defaults: UserDefaults,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        var specs = ModelRegistry.languageModels
        for entry in catalog?.entries ?? [] where !specs.contains(where: { $0.id == entry.spec.id }) {
            specs.append(entry.spec)
        }
        self.specs = specs
        self.catalog = catalog
        self.client = client
        self.installs = installs
        self.probes = probes
        self.defaults = defaults
        self.sleep = sleep
        selectedModelID = defaults.string(forKey: Self.mainModelKey)
        preferredAskModelID = defaults.string(forKey: Self.askModelKey)
        quickCheckRecords = Self.load(Self.quickChecksKey, defaults) ?? [:]
        speedRecords = Self.load(Self.speedsKey, defaults) ?? [:]
        loadRates = Self.load(Self.loadRatesKey, defaults) ?? [:]
        installs.register(specs)
    }

    /// The bundled catalog, `ModelCatalog.json` in the app's resources (D15), decoded once at launch. A missing or
    /// undecodable file returns nil, so the Best block stays absent, and logs a code.
    nonisolated static func bundledCatalog(in bundle: Bundle = .main) -> ModelCatalog? {
        guard let url = bundle.url(forResource: "ModelCatalog", withExtension: "json") else {
            HaloLog.llm.notice("llm catalog unavailable reason=missing")
            return nil
        }
        do {
            return try ModelCatalog.decode(Data(contentsOf: url))
        } catch {
            HaloLog.llm.notice("llm catalog unavailable reason=undecodable")
            return nil
        }
    }

    isolated deinit {
        for task in tasks { task.cancel() }
        checkTask?.cancel()
        retryTask?.cancel()
        settleTask?.cancel()
        pollTask?.cancel()
        queuedSwitchTask?.cancel()
    }

    /// Starts forwarding the guard, watching pressure and installs, and runs any due check. Call after the store's
    /// launch refresh, so a model still being verified is not taken for missing.
    func start() {
        let client = client
        let changes = installs.guardChanges()
        let heldNow = installs.isGuardHeld
        tasks.append(
            Task {
                if heldNow { await client.setGuard(held: true) }
                for await held in changes { await client.setGuard(held: held) }
            })
        let notices = probes.pressure()
        tasks.append(
            Task { [weak self] in
                for await level in notices { self?.pressureChanged(level) }
            })
        observeReadiness()
        runDueChecks()
    }

    // MARK: Reading

    /// The tier default for this Mac (D10).
    var tierDefaultID: ModelSpec.ID {
        HardwareModelTiers.recommend(memoryBytes: probes.memoryBytes ?? 0).assistantModelID
    }

    /// Installed, ready language models in `specs` order.
    var installedIDs: [ModelSpec.ID] {
        specs.compactMap { spec in
            if case .ready = installs.readiness[spec.id] { return spec.id }
            return nil
        }
    }

    /// This engine's quick check results by model id.
    var quickChecks: [ModelSpec.ID: QuickCheckResult] {
        var results: [ModelSpec.ID: QuickCheckResult] = [:]
        for spec in specs {
            if let result = quickCheckRecords[Self.checkKey(spec)] { results[spec.id] = result }
        }
        return results
    }

    /// This engine's latest speed measurement for each model id, any power class.
    var speeds: [ModelSpec.ID: SpeedMeasurement] {
        var latest: [ModelSpec.ID: SpeedMeasurement] = [:]
        for measurement in speedRecords.values where measurement.engine == .current {
            if let known = latest[measurement.modelID], known.date >= measurement.date { continue }
            latest[measurement.modelID] = measurement
        }
        return latest
    }

    /// Halo's pick from the bundled catalog, nil without lab results (D15).
    var pick: MainModelPick? {
        guard let catalog, let memory = probes.memoryBytes else { return nil }
        let chip = Self.chipProfile(Self.chipName)
        return CatalogRanking.mainModel(
            catalog: catalog, memoryBytes: memory, budgetBytes: budgetBytes, chip: chip, quickChecks: quickChecks,
            speeds: speeds)
    }

    /// The main model in use: the assigned one when installed and ready, else the selection rule's fallback (D16).
    var mainModelID: ModelSpec.ID? {
        MainModelSelection.resolve(
            selected: selectedModelID, installed: installedIDs, quickChecks: quickChecks, tierDefault: tierDefaultID,
            pick: pick)
    }

    var qualifiedAskModels: [ModelSpec] {
        let installed = Set(installedIDs)
        let checks = quickChecks
        return ModelRegistry.languageModels.filter { installed.contains($0.id) && checks[$0.id]?.passed == true }
    }

    var hasNoAskModelFiles: Bool {
        ModelRegistry.languageModels.allSatisfy { spec in
            switch installs.readiness[spec.id] {
            case .missing, .none: true
            default: false
            }
        }
    }

    /// The model the owner chose for Ask in Settings, even when it can no longer answer; nil is Automatic.
    var askModelOverride: ModelSpec? {
        ModelRegistry.languageModels.first { $0.id == preferredAskModelID }
    }

    /// Saves Ask's model; nil returns to Automatic (the main model, else the first that qualifies).
    func chooseAskModel(_ id: ModelSpec.ID?) -> ModelSpec? {
        guard let id else {
            preferredAskModelID = nil
            defaults.removeObject(forKey: Self.askModelKey)
            let automatic = askModel()?.id
            return ModelRegistry.languageModels.first { $0.id == automatic }
        }
        guard let model = qualifiedAskModels.first(where: { $0.id == id }) else { return nil }
        preferredAskModelID = id
        defaults.set(id, forKey: Self.askModelKey)
        return model
    }

    func askModel(preferred: ModelSpec.ID? = nil) -> AskRunner.Model? {
        let qualified = qualifiedAskModels.map(\.id)
        let candidates = [preferred, preferredAskModelID, mainModelID].compactMap { $0 }
        // An engine update makes every installed model due for its check again. Ask then waits for the chosen model
        // instead of answering with another one that was checked sooner.
        let unchecked = Set(installedIDs).subtracting(quickChecks.keys)
        let chosen = candidates.first { qualified.contains($0) || unchecked.contains($0) }
        if let id = chosen ?? qualified.first, qualified.contains(id) {
            return .init(id: id, contextTokens: FitEstimator.agentContext)
        }
        let pending = ModelRegistry.languageModels.map(\.id).filter { askReadiness($0) == .pending }
        guard let target = chosen ?? pending.first(where: { $0 == tierDefaultID }) ?? pending.first else { return nil }
        return .init(id: target, contextTokens: FitEstimator.agentContext) { [weak self] in
            guard let self else { return false }
            return try await self.waitForAskModel(target)
        }
    }

    /// What the test of meeting summaries on unseen meetings said of each model (add-meeting-notes D35). Only a model
    /// that passed writes summaries; one that is not listed has not been judged.
    static let summaryVerdicts: [ModelSpec.ID: Bool] = [
        ModelRegistry.qwen4_35BA3B.id: true, ModelRegistry.qwen35_9B.id: true,
        ModelRegistry.qwen4_35BA3B3bit.id: false, ModelRegistry.qwen35_4B.id: false,
    ]

    /// The model summaries use: the main model once it is ready, if it may write them (add-meeting-notes).
    var summaryModel: MeetingSummaryModel {
        func passed(_ id: ModelSpec.ID) -> Bool { Self.summaryVerdicts[id] == true }
        if let id = mainModelID, let spec = specs.first(where: { $0.id == id }) {
            return passed(id) ? .ready(spec) : .unsuitable(spec)
        }
        let pending = ModelRegistry.languageModels.filter { askReadiness($0.id) == .pending }
        let next = pending.first { $0.id == selectedModelID } ?? pending.first { passed($0.id) } ?? pending.first
        guard let next else { return .missing }
        return passed(next.id) ? .preparing : .unsuitable(next)
    }

    /// The model voice commands use: the main model once it passed its check (add-voice-commands D4). The verdict on
    /// summaries does not count here, because the person reads every result before it changes anything.
    var commandModel: MeetingSummaryModel {
        if let id = mainModelID, quickChecks[id]?.passed == true, let spec = specs.first(where: { $0.id == id }) {
            return .ready(spec)
        }
        return pendingMainModelID == nil ? .missing : .preparing
    }

    /// The model `commandModel` names or waits for: the main model once ready, else the one on its way; nil when none
    /// is. Write commands run only on some models (`CommandJob.writesAvailable(modelID:)`).
    var commandModelID: ModelSpec.ID? {
        if case .ready(let spec) = commandModel { return spec.id }
        return pendingMainModelID
    }

    /// Runs the check a command waits for at once, as `askModel` does for a question. False when no model is on its way.
    func prepareCommandModel() async throws -> Bool {
        guard let id = pendingMainModelID else { return false }
        return try await waitForAskModel(id)
    }

    private var pendingMainModelID: ModelSpec.ID? {
        let pending = ModelRegistry.languageModels.map(\.id).filter { askReadiness($0) == .pending }
        return pending.first { $0 == selectedModelID } ?? pending.first { $0 == tierDefaultID } ?? pending.first
    }

    /// The models that may write summaries and that Halo offers on this Mac; nil when their fit is unknown.
    var summaryChoices: [ModelSpec]? {
        guard let memory = probes.memoryBytes else { return nil }
        // Such a Mac has no budget, and no model that passed was made for it.
        if HardwareModelTiers.recommend(memoryBytes: memory).tier == .essentials { return [] }
        guard let catalog, let budgetBytes else { return nil }
        return catalog.entries.filter {
            Self.summaryVerdicts[$0.spec.id] == true
                && CatalogRanking.isOffered($0, memoryBytes: memory, budgetBytes: budgetBytes)
        }.map(\.spec)
    }

    private enum AskReadiness: Sendable { case pending, ready, checkFailed, unavailable }

    private func askReadiness(_ id: ModelSpec.ID) -> AskReadiness {
        switch installs.readiness[id] {
        case .downloading, .queued: return .pending
        case .ready:
            guard let check = quickChecks[id] else { return .pending }
            return check.passed ? .ready : .checkFailed
        case .failed(.integrity): return .checkFailed
        default: return .unavailable
        }
    }

    private func waitForAskModel(_ id: ModelSpec.ID) async throws -> Bool {
        askWaits[id, default: 0] += 1
        defer { askWaits[id, default: 1] -= 1 }
        if let spec = specs.first(where: { $0.id == id }) {
            erroredChecks.remove("quick|\(Self.checkKey(spec))")
            memoryRefusedChecks.remove("quick|\(Self.checkKey(spec))")
        }
        awaitedErrors[id] = nil
        let question = UUID()
        var timer: Task<Void, Never>?
        defer {
            timer?.cancel()
            questionWaits[question] = nil
        }
        runDueChecks()
        for await (readiness, error, waited, pressure) in Observations({
            (
                self.askReadiness(id), self.awaitedErrors[id], self.questionWaits[question],
                self.pressureHeld && self.runningCheck != .quick(id)
            )
        }) {
            try Task.checkCancellation()
            if let error { throw error }
            switch readiness {
            case .pending:
                // The memory is named only when it is the known cause: pressure keeps the check from being sent, or
                // (above) the check was refused for it. A check already sent goes on under pressure.
                if waited != nil, pressure { throw LLMServiceError.notEnoughMemory(neededBytes: 0, freeBytes: 0) }
                if waited == Self.questionCheckWait { throw AskRunner.Model.StillChecking() }
                // A download may take as long as it needs; the time counts from the installed model.
                guard timer == nil, case .ready = installs.readiness[id] else { continue }
                timer = questionTimer(question)
            case .ready: return true
            case .unavailable: return false
            case .checkFailed: throw LLMServiceError.quickCheckFailed("modelCheckFailed")
            }
        }
        return false
    }

    private func questionTimer(_ question: UUID) -> Task<Void, Never> {
        let sleep = sleep
        return Task { [weak self] in
            do {
                try await sleep(Self.questionMemoryWait)
                self?.questionWaits[question] = Self.questionMemoryWait
                try await sleep(Self.questionCheckWait - Self.questionMemoryWait)
                self?.questionWaits[question] = Self.questionCheckWait
            } catch {}
        }
    }

    /// The LLM budget for the This Mac line; nil below 16 GiB or without a working set (D5). Never asks the service.
    var budgetBytes: Int64? {
        guard let memory = probes.memoryBytes, let workingSet = workingSetBytes() else { return nil }
        return LLMBudget.bytes(memoryBytes: memory, workingSetBytes: workingSet)
    }

    func freeBytes() -> Int64 { probes.freeBytes() }

    /// Bytes per second of the last measured load of that class on this Mac, nil before one (D14).
    func loadRate(_ initiator: LoadInitiator) -> Double? { loadRates[initiator.rawValue] }

    private func workingSetBytes() -> UInt64? {
        if let workingSet { return workingSet }
        let value = probes.workingSetBytes()
        workingSet = .some(value)
        return value
    }

    // MARK: Settings › Models

    /// Polls `status` every 2 s while the pane is visible, only while the client already has a live connection.
    func setModelsPaneVisible(_ visible: Bool) {
        pollTask?.cancel()
        pollTask = nil
        guard visible else { return }
        let client = client
        let sleep = sleep
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                if await client.hasLiveConnection, let status = try? await client.status() {
                    self?.serviceStatus = status
                }
                do { try await sleep(Self.statusPollInterval) } catch { return }
            }
        }
    }

    /// Use as Main Model...: the quick check first when it has not run on this engine, never `activate` after a
    /// failed one, then the service's switch transaction (D6, D13, D16). A refusal keeps the previous selection.
    @discardableResult func useAsMainModel(_ id: ModelSpec.ID) async -> SwitchResult {
        guard let spec = specs.first(where: { $0.id == id }) else { return .refused(.malformedSpec) }
        if queuedSwitch?.modelID != id { cancelQueuedSwitch() }
        if quickCheckRecords[Self.checkKey(spec)] == nil {
            do {
                try await runQuickCheck(spec)
            } catch {
                return refuse(id, error as? LLMServiceError ?? .cancelled)
            }
        }
        if let result = quickCheckRecords[Self.checkKey(spec)], !result.passed {
            return .quickCheckFailed(result.failure ?? "")
        }
        let outcome: SwitchOutcome
        do {
            outcome = try await client.activate(ActivateRequest(spec: spec, slot: .main, initiator: .owner))
        } catch {
            return refuse(id, error as? LLMServiceError ?? .cancelled)
        }
        switch outcome {
        case .ready(let milliseconds, _):
            recordOwnerLoad(spec, milliseconds: milliseconds)
            select(id)
            return .switched
        case .selected:
            select(id)
            return .switched
        case .queued(let needed, let free):
            queuedSwitch = QueuedSwitch(modelID: id, neededBytes: needed, freeBytes: free)
            watchQueuedSwitch()
            return .queued(neededBytes: needed, freeBytes: free)
        case .refused(let error):
            return refuse(id, error)
        }
    }

    /// Records the result of a Download or Resume: a refusal for lack of disk, or nil when it was queued.
    func downloadRequested(_ id: ModelSpec.ID, refusal: DiskRefusal?) {
        diskRefusals[id] = refusal
    }

    /// Remove... on a language model: an assigned main model that is removed is no longer assigned, so the selection
    /// rule picks the next one without a click (D16).
    func removing(_ id: ModelSpec.ID) {
        diskRefusals[id] = nil
        guard selectedModelID == id else { return }
        if queuedSwitch?.modelID == id { cancelQueuedSwitch() }
        selectedModelID = nil
        defaults.removeObject(forKey: Self.mainModelKey)
    }

    /// Cancel on a queued switch's row.
    func cancelQueuedSwitch() {
        queuedSwitchTask?.cancel()
        queuedSwitchTask = nil
        queuedSwitch = nil
    }

    private func select(_ id: ModelSpec.ID) {
        refusals[id] = nil
        if queuedSwitch?.modelID == id { cancelQueuedSwitch() }
        selectedModelID = id
        defaults.set(id, forKey: Self.mainModelKey)
        HaloLog.llm.notice("llm main model=\(id, privacy: .public)")
    }

    private func refuse(_ id: ModelSpec.ID, _ error: LLMServiceError) -> SwitchResult {
        if queuedSwitch?.modelID == id { cancelQueuedSwitch() }
        refusals[id] = error
        HaloLog.llm.notice("llm switch refused model=\(id, privacy: .public)")
        return .refused(error)
    }

    /// Retries the queued switch once the service's own admission would pass, read locally with no XPC call: the
    /// free bytes it reported (which count the main model the switch unloads) plus what has freed here since,
    /// against the needed bytes plus the margin.
    private func watchQueuedSwitch() {
        queuedSwitchTask?.cancel()
        let sleep = sleep
        let freeAtQueue = probes.freeBytes()
        let memoryBytes = probes.memoryBytes ?? 0
        queuedSwitchTask = Task { [weak self] in
            while !Task.isCancelled {
                do { try await sleep(Self.queuedSwitchPoll) } catch { return }
                guard let self, let queued = queuedSwitch else { return }
                let free = queued.freeBytes + probes.freeBytes() - freeAtQueue
                if Admission.admits(freeBytes: free, peakBytes: queued.neededBytes, memoryBytes: memoryBytes) {
                    queuedSwitchTask = nil
                    await useAsMainModel(queued.modelID)
                    return
                }
            }
        }
    }

    // MARK: Selection

    /// Assigns the selection rule's pick when nothing is assigned yet, so the first model that passes its quick
    /// check becomes the main model without a click (D16). An assigned model that is unavailable stays assigned
    /// while `mainModelID` falls back.
    private func applySelection() {
        guard selectedModelID == nil, let pick = mainModelID else { return }
        select(pick)
    }

    // MARK: Checks after an install (D12, D13, D14)

    private func observeReadiness() {
        withObservationTracking {
            _ = installs.readiness
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.observeReadiness()
                self.applySelection()
                self.runDueChecks()
            }
        }
    }

    /// The next check due: a ready model without a quick check on this engine, then one that passed without a
    /// speed measurement on this engine. The model a question waits for comes first, then the chosen ones.
    private func nextCheck() -> (ModelSpec, Check)? {
        let first =
            specs.filter { isAwaited($0.id) } + specs.filter { $0.id == preferredAskModelID }
            + specs.filter { $0.id == selectedModelID }
        for spec in first + specs {
            guard case .ready = installs.readiness[spec.id] else { continue }
            let key = Self.checkKey(spec)
            guard let result = quickCheckRecords[key] else {
                if isSkipped("quick|\(key)") { continue }
                return (spec, .quick(spec.id))
            }
            if result.passed, speeds[spec.id] == nil, !isSkipped("speed|\(key)") {
                return (spec, .speed(spec.id))
            }
        }
        return nil
    }

    private func isSkipped(_ check: String) -> Bool {
        erroredChecks.contains(check) || memoryRefusedChecks.contains(check)
    }

    private func isAwaited(_ id: ModelSpec.ID) -> Bool { askWaits[id, default: 0] > 0 }

    /// Checks wait during pressure (until 10 s of `.normal`), in Low Power Mode and at thermal serious. A quick check
    /// that a question waits for waits only for pressure, as the question itself would.
    private func conditionsAllow(_ check: Check) -> Bool {
        if pressureHeld { return false }
        if case .quick(let id) = check, isAwaited(id) { return true }
        return !probes.lowPowerMode() && !probes.thermalSerious()
    }

    private func runDueChecks() {
        guard checkTask == nil, let next = nextCheck() else { return }
        guard !pressureHeld else { return }
        guard conditionsAllow(next.1) else {
            retryLater()
            return
        }
        checkTask = Task { [weak self] in
            await self?.drainChecks()
        }
    }

    private func drainChecks() async {
        defer {
            checkTask = nil
            runningCheck = nil
        }
        while let next = nextCheck(), conditionsAllow(next.1) {
            let (spec, check) = next
            runningCheck = check
            do {
                switch check {
                case .quick: try await runQuickCheck(spec)
                case .speed: try await runSpeedCheck(spec)
                }
            } catch LLMServiceError.cancelled {
                // The service exited (for example under critical pressure) or an interactive request needed the
                // check's memory; look again later.
                retryLater()
                return
            } catch {
                let kind = if case .quick = check { "quick" } else { "speed" }
                let key = "\(kind)|\(Self.checkKey(spec))"
                // The question ends with the reason instead of waiting on.
                if isAwaited(spec.id) { awaitedErrors[spec.id] = error as? LLMServiceError ?? .cancelled }
                if case LLMServiceError.notEnoughMemory = error {
                    // Not the model's fault: the other models get their checks, and this one runs again by itself
                    // after a full pause, so a summary that waits for it is written once there is memory.
                    memoryRefusedChecks.insert(key)
                    retryTask?.cancel()
                    retryTask = nil
                    retryLater()
                } else {
                    erroredChecks.insert(key)
                }
                HaloLog.llm.notice("llm check failed model=\(spec.id, privacy: .public) kind=\(kind, privacy: .public)")
            }
            if Task.isCancelled { return }
        }
        if nextCheck() != nil, !pressureHeld { retryLater() }
    }

    private func retryLater() {
        guard retryTask == nil else { return }
        let sleep = sleep
        retryTask = Task { [weak self] in
            try? await sleep(Self.conditionRetry)
            guard let self, !Task.isCancelled else { return }
            retryTask = nil
            memoryRefusedChecks = []
            runDueChecks()
        }
    }

    /// Runs and records the quick check. A load that fails is a failed check; a dropped connection throws.
    private func runQuickCheck(_ spec: ModelSpec) async throws {
        let result: QuickCheckResult
        do {
            result = try await client.quickCheck(spec)
        } catch let error as LLMServiceError {
            guard let reason = Self.quickCheckReason(error) else { throw error }
            result = QuickCheckResult(passed: false, failure: reason)
        }
        quickCheckRecords[Self.checkKey(spec)] = result
        save(quickCheckRecords, Self.quickChecksKey)
        applySelection()
    }

    private func runSpeedCheck(_ spec: ModelSpec) async throws {
        let measurement = try await client.speedCheck(spec)
        speedRecords["\(spec.id)|\(Self.engineKey)|\(Self.powerClass(measurement))"] = measurement
        save(speedRecords, Self.speedsKey)
        if measurement.loadBytesPerSecond > 0 {
            loadRates[LoadInitiator.background.rawValue] = measurement.loadBytesPerSecond
            save(loadRates, Self.loadRatesKey)
        }
    }

    /// An owner load's rate over the text weights the loader reads, when the catalog knows them (D14).
    private func recordOwnerLoad(_ spec: ModelSpec, milliseconds: Int) {
        guard milliseconds > 0,
            let bytes = catalog?.entries.first(where: { $0.spec.id == spec.id })?.geometry.textWeightBytes
        else { return }
        loadRates[LoadInitiator.owner.rawValue] = Double(bytes) / (Double(milliseconds) / 1_000)
        save(loadRates, Self.loadRatesKey)
    }

    /// The failure words for a load the quick check could not make (stage B0, D7, D13); nil for errors that are
    /// not the model's fault.
    static func quickCheckReason(_ error: LLMServiceError) -> String? {
        switch error {
        case .quickCheckFailed(let reason): reason
        case .needsConversion: "needs an MLX conversion"
        case .unsupportedArchitecture(let type): "Halo's engine doesn't run \(type) models"
        case .loadFailed: "it didn't load"
        case .integrity: "its file check failed"
        case .unsupportedRole, .malformedSpec, .notEnoughMemory, .cancelled, .toolsUnsupported: nil
        }
    }

    // MARK: Pressure (D10)

    private func pressureChanged(_ level: LLMPressure) {
        switch level {
        case .warning, .critical:
            pressureHeld = true
            settleTask?.cancel()
            settleTask = nil
        case .normal:
            guard pressureHeld, settleTask == nil else { return }
            let sleep = sleep
            settleTask = Task { [weak self] in
                do { try await sleep(Self.pressureSettle) } catch { return }
                guard let self, !Task.isCancelled else { return }
                settleTask = nil
                pressureHeld = false
                runDueChecks()
            }
        }
    }

    // MARK: Persistence (D17)

    /// Quick check results are kept per model id, revision and engine version.
    static func checkKey(_ spec: ModelSpec) -> String {
        "\(spec.id)@\(spec.revision)|\(engineKey)"
    }

    private static var engineKey: String {
        let engine = EngineVersion.current
        return "\(engine.mlxSwift)+\(engine.mlxSwiftLM)+\(engine.swiftTransformers)+\(engine.swiftJinja)"
    }

    private static func powerClass(_ measurement: SpeedMeasurement) -> String {
        measurement.lowPower ? "lowPower" : measurement.onCharger ? "charger" : "battery"
    }

    /// The table's profile for this chip; an unlisted Pro, Max or Ultra uses its base chip's figures, which is
    /// conservative, and an unknown chip the slowest listed one.
    static func chipProfile(_ name: String) -> ChipProfile {
        if let exact = ChipProfile.named(name) { return exact }
        let family = name.split(separator: " ").prefix(2).joined(separator: " ")
        return ChipProfile.named(family) ?? .m1
    }

    private static let chipName = MacFacts.chipName()

    private static func load<Value: Decodable>(_ key: String, _ defaults: UserDefaults) -> Value? {
        guard let data = defaults.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(Value.self, from: data)
    }

    private func save<Value: Encodable>(_ value: Value, _ key: String) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        defaults.set(data, forKey: key)
    }
}
