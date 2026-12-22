import AppKit
import Foundation
import HaloCore
import HaloModels
import HaloUI
import Observation

/// Whether Settings › Models offers Add a Model... (add-model-browser L2). Off until something in Halo can use an added
/// model; turning it on puts the model search back into the public texts, which `AddedModelsTests` holds to this value.
/// Rows of models that were added stay either way, so there is always a way to remove one.
nonisolated enum AddModelOffer {
    static let isEnabled = false
}

/// The model store as the added models use it; `ResourceCoordinator` is the real one.
protocol AddedModelInstalls: LanguageModelInstalls {
    func enqueue(_ id: ModelSpec.ID) -> ModelStoreFailure?
    func redownload(_ id: ModelSpec.ID) -> Task<Void, Never>?
    func pause(_ id: ModelSpec.ID)
    func cancel(_ id: ModelSpec.ID)
    func verify(_ id: ModelSpec.ID) async
    func remove(_ id: ModelSpec.ID) async
    func stagedByteCount(_ id: ModelSpec.ID) -> Int64
}

extension ResourceCoordinator: AddedModelInstalls {}

/// The language models someone added by name (add-model-browser D2, D7, D8): the list in preferences, their downloads
/// through the app's one queue, and the check that each one runs here.
///
/// They are kept apart from `LanguageModelCoordinator.specs` until the engine and Ask take a model the registry does not
/// know (tasks 1.9, 1.13 to 1.15). So nothing here can become the main model or answer in Ask, and the checks have their
/// own limits: a stranger's model that crashes the service, or that can never fit, must not be tried without end.
@MainActor @Observable final class AddedModels {
    static let modelsKey = "llm.addedModels"
    static let checksKey = "llm.addedModelChecks"
    static let speedsKey = "llm.addedModelSpeeds"
    static let crashesKey = "llm.addedModelCrashes"

    /// How often a check that waits for memory, power or the service looks again.
    static let retryInterval: Duration = .seconds(30)
    /// The service's connection drops a moment after the call that its exit ended.
    static let exitSettle: Duration = .seconds(1)
    /// Crashes of the model service during one model's checks before Halo stops trying (D8).
    static let crashLimit = 2
    static let crashReason = "it stopped Halo's model service twice"

    /// Raise it when the quick check's rules change (D13 will drop its tools stage), so that a model an older rule
    /// failed is checked again.
    static let checkVersion = 1

    /// What a repository someone named already is in Halo.
    enum Listing: Equatable {
        case added(AddedModel)
        case offered(ModelSpec)
    }

    private(set) var models: [AddedModel]
    private(set) var runningCheck: LanguageModelCoordinator.Check?
    private(set) var diskRefusals: [ModelSpec.ID: LanguageModelCoordinator.DiskRefusal] = [:]
    private var checks: [String: QuickCheckResult]
    private var speeds: [String: SpeedMeasurement]
    private var crashes: [String: Int]
    /// Bytes a model's check needed when the service had too little memory for it, by check key.
    private var memoryNeeds: [String: Int64] = [:]
    /// Checks that ended without an answer; Verify Now starts them again.
    private var stopped: Set<String> = []
    /// Checks refused for memory since the last pause. The service and the app may disagree about what is free, so a
    /// refused check always waits for the next pause.
    @ObservationIgnored private var refused: Set<String> = []

    @ObservationIgnored private let client: any LanguageModelService
    @ObservationIgnored private let installs: any AddedModelInstalls
    @ObservationIgnored private let offered: [ModelSpec]
    @ObservationIgnored private let probes: LanguageModelProbes
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let sleep: @Sendable (Duration) async throws -> Void
    /// Halo's own models are being checked, or memory is short.
    @ObservationIgnored private let isBusy: @MainActor () -> Bool
    @ObservationIgnored private let chip: ChipProfile
    @ObservationIgnored private var hasStarted = false
    @ObservationIgnored private var checkTask: Task<Void, Never>?
    @ObservationIgnored private var retryTask: Task<Void, Never>?
    @ObservationIgnored private lazy var workingSetBytes: UInt64? = probes.workingSetBytes()

    /// `offered` are the models Halo names itself, which are never added a second time. Registration happens here, before
    /// anything reads the queue, so an unfinished download comes back paused.
    init(
        client: any LanguageModelService, installs: any AddedModelInstalls, offered: [ModelSpec],
        probes: LanguageModelProbes = .live, defaults: UserDefaults, chipName: String = MacFacts.chipName(),
        isBusy: @escaping @MainActor () -> Bool = { false },
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.client = client
        self.installs = installs
        self.offered = offered
        self.probes = probes
        self.defaults = defaults
        self.isBusy = isBusy
        self.sleep = sleep
        chip = LanguageModelCoordinator.chipProfile(chipName)
        // A later Halo may offer a model someone added. At the same revision both would be one folder, and removing either
        // would delete the other's files, so the row is Halo's own from then on.
        models = (defaults.data(forKey: Self.modelsKey).map(AddedModel.records(from:)) ?? []).filter { model in
            !offered.contains {
                $0.revision == model.spec.revision && $0.repo.lowercased() == model.spec.repo.lowercased()
            }
        }
        checks = Self.load(Self.checksKey, defaults) ?? [:]
        speeds = Self.load(Self.speedsKey, defaults) ?? [:]
        crashes = Self.load(Self.crashesKey, defaults) ?? [:]
        installs.register(models.map(\.spec))
    }

    isolated deinit {
        checkTask?.cancel()
        retryTask?.cancel()
    }

    /// Runs any due check and watches for finished downloads. Call after the store's launch refresh, so a model still
    /// being verified is not taken for missing.
    func start() {
        guard !hasStarted else { return }
        hasStarted = true
        observeReadiness()
        runDueChecks()
    }

    // MARK: The list

    /// The row a repository already has, in any letter case: one repository, one revision (D3).
    func listing(_ repository: String) -> Listing? {
        let name = repository.lowercased()
        if let model = models.first(where: { $0.spec.repo.lowercased() == name }) { return .added(model) }
        return offered.first { $0.repo.lowercased() == name }.map(Listing.offered)
    }

    /// Puts a reviewed model on the list and starts its download. A repository that is listed keeps the row it has.
    @discardableResult func add(_ model: AddedModel) -> ModelSpec.ID {
        switch listing(model.spec.repo) {
        case .added(let known): return known.id
        case .offered(let known): return known.id
        case nil: break
        }
        models.append(model)
        save(models, Self.modelsKey)
        installs.register([model.spec])
        HaloLog.llm.notice("model added id=\(model.id, privacy: .public)")
        download(model.id)
        return model.id
    }

    private func download(_ id: ModelSpec.ID) {
        if case .insufficientSpace(let needed, let free)? = installs.enqueue(id) {
            diskRefusals[id] = .init(neededBytes: needed, freeBytes: free)
        } else {
            diskRefusals[id] = nil
        }
    }

    /// Deletes the files, then the entry and its results. A deletion that failed keeps the row, which says why (D7).
    func remove(_ id: ModelSpec.ID) async {
        diskRefusals[id] = nil
        await installs.remove(id)
        guard installs.readiness[id] == .missing, let model = models.first(where: { $0.id == id }) else { return }
        models.removeAll { $0.id == id }
        save(models, Self.modelsKey)
        let mine = "\(Self.key(model).prefix { $0 != "|" })|"
        checks = checks.filter { !$0.key.hasPrefix(mine) }
        speeds = speeds.filter { !$0.key.hasPrefix(mine) }
        crashes = crashes.filter { !$0.key.hasPrefix(mine) }
        memoryNeeds = memoryNeeds.filter { !$0.key.hasPrefix(mine) }
        stopped = stopped.filter { !$0.hasPrefix(mine) }
        save(checks, Self.checksKey)
        save(speeds, Self.speedsKey)
        save(crashes, Self.crashesKey)
    }

    /// Delete Downloaded Models takes the added models with it.
    func removeAll() async {
        for model in models { await remove(model.id) }
    }

    // MARK: Buttons

    /// What a row's button does. Remove was confirmed by the pane.
    func perform(_ action: LanguageModelsViewState.Action, _ id: ModelSpec.ID) {
        guard let model = models.first(where: { $0.id == id }) else { return }
        switch action {
        case .download, .resume:
            download(id)
        case .redownload:
            diskRefusals[id] = nil
            _ = installs.redownload(id)
        case .pause:
            installs.pause(id)
        case .cancel:
            installs.cancel(id)
        case .verify:
            stopped.remove(Self.key(model))
            Task {
                await installs.verify(id)
                runDueChecks()
            }
        case .showInFinder:
            if let url = LanguageModelActions.finderURL(id, specs: [model.spec], readiness: installs.readiness[id]) {
                NSWorkspace.shared.activateFileViewerSelecting([url])
            }
        case .remove:
            Task { await remove(id) }
        case .discard:
            // The kept bytes only: the row stays, as it does after Cancel.
            Task { await installs.remove(id) }
        case .useAsMain, .cancelSwitch:
            // No row offers these for an added model.
            break
        }
    }

    // MARK: Reading

    var installedSpecs: [ModelSpec] {
        models.map(\.spec).filter { if case .ready = installs.readiness[$0.id] { true } else { false } }
    }

    func quickCheck(_ model: AddedModel) -> QuickCheckResult? { checks[Self.key(model)] }

    var budgetBytes: Int64? {
        guard let memory = probes.memoryBytes, let workingSetBytes else { return nil }
        return LLMBudget.bytes(memoryBytes: memory, workingSetBytes: workingSetBytes)
    }

    /// Whether this Mac can hold the model, by the rule Halo's own follow (D5).
    func fit(_ model: AddedModel) -> AddedModel.Fit {
        model.review(memoryBytes: probes.memoryBytes ?? 0, budgetBytes: budgetBytes)
    }

    /// What the sheet says about a model it read.
    func review(_ model: AddedModel) -> AddModelInput.Review {
        let fit: AddModelInput.Fit =
            switch fit(model) {
            case .fits: budgetBytes == nil ? .fitsSmallMac : .fits
            case .upperBound: .upperBound
            case .tooLarge(_, let budget): .tooLarge(budgetBytes: budget)
            case .tooLargeForSmallMac: .tooLargeForSmallMac
            }
        var speed: LanguageModelsInput.Speed?
        if !model.isMixtureOfExperts, !model.memoryIsUpperBound {
            let estimate = SpeedEstimator.secondsPerAnswer(
                model: model.id, geometry: model.geometry, architecture: .dense, chip: chip, measured: nil, lab: nil)
            speed = .estimate(estimate.seconds)
        }
        return .init(
            repository: model.spec.repo, revision: model.spec.revision, license: model.spec.license,
            downloadBytes: model.spec.totalBytes, memoryBytes: model.residentBytes, fit: fit, speed: speed)
    }

    /// The rows' facts, through the mapping Halo's own rows use.
    func input(offline: Bool) -> AddedModelsInput {
        let root = ModelStoreLocation.defaultRoot()
        var facts = LanguageModelFacts()
        facts.specs = models.map(\.spec)
        facts.memoryBytes = probes.memoryBytes
        facts.budgetBytes = budgetBytes
        facts.runningCheck = runningCheck
        facts.diskRefusals = diskRefusals
        for model in models {
            let key = Self.key(model)
            facts.readiness[model.id] = installs.readiness[model.id] ?? .missing
            facts.quickChecks[model.id] = checks[key]
            facts.speeds[model.id] = speeds[key]
            switch facts.readiness[model.id] {
            case .failed:
                facts.stagedBytes[model.id] = installs.stagedByteCount(model.id)
                let directory = ModelStoreLocation.installDirectory(for: model.spec, root: root)
                if FileManager.default.fileExists(atPath: directory.path) { facts.installedOnDisk.insert(model.id) }
            case .missing:
                facts.stagedBytes[model.id] = installs.stagedByteCount(model.id)
            default: break
            }
        }
        return Self.input(facts, models: models, holds: holds, offline: offline)
    }

    /// The facts as HaloUI's input; the snapshot fixtures write the facts by hand.
    static func input(
        _ facts: LanguageModelFacts, models: [AddedModel], holds: [ModelSpec.ID: AddedModelsInput.CheckHold] = [:],
        offersAdding: Bool = AddModelOffer.isEnabled, offline: Bool = false
    ) -> AddedModelsInput {
        let shared = facts.input
        let rows = zip(models, shared.models).map { model, base in
            var base = base
            base.memoryBytes = model.residentBytes
            return AddedModelsInput.Model(
                base: base, publisher: model.spec.org, memoryIsUpperBound: model.memoryIsUpperBound,
                hold: holds[model.id])
        }
        return AddedModelsInput(
            offersAdding: offersAdding, models: rows, memory: shared.memory, modelDownloadsOffline: offline)
    }

    private var holds: [ModelSpec.ID: AddedModelsInput.CheckHold] {
        var holds: [ModelSpec.ID: AddedModelsInput.CheckHold] = [:]
        for model in models {
            let key = Self.key(model)
            if stopped.contains(key) {
                holds[model.id] = .stopped
            } else if let needed = memoryNeeds[key] {
                holds[model.id] = .memory(neededBytes: needed, freeBytes: probes.freeBytes())
            }
        }
        return holds
    }

    // MARK: Checks (D8)

    private func observeReadiness() {
        withObservationTracking {
            _ = installs.readiness
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.observeReadiness()
                self.runDueChecks()
            }
        }
    }

    /// The next installed model without a quick check on this engine, then one that passed without a speed. A model that
    /// waits for memory is passed over until there is enough, so it never holds up another one.
    private func nextCheck() -> (AddedModel, LanguageModelCoordinator.Check)? {
        for model in models {
            guard case .ready = installs.readiness[model.id] else { continue }
            let key = Self.key(model)
            guard !stopped.contains(key), !refused.contains(key), hasMemory(key) else { continue }
            guard let result = checks[key] else { return (model, .quick(model.id)) }
            if result.passed, speeds[key] == nil { return (model, .speed(model.id)) }
        }
        return nil
    }

    private func hasMemory(_ key: String) -> Bool {
        guard let needed = memoryNeeds[key] else { return true }
        return Admission.admits(
            freeBytes: probes.freeBytes(), peakBytes: needed, memoryBytes: probes.memoryBytes ?? 0)
    }

    private var conditionsAllow: Bool { !isBusy() && !probes.lowPowerMode() && !probes.thermalSerious() }

    private func runDueChecks() {
        guard hasStarted, checkTask == nil else { return }
        guard nextCheck() != nil else {
            if !memoryNeeds.isEmpty { retryLater() }
            return
        }
        guard conditionsAllow else {
            retryLater()
            return
        }
        checkTask = Task { [weak self] in
            await self?.drainChecks()
        }
    }

    private func drainChecks() async {
        var goesOn = true
        while goesOn, !Task.isCancelled, conditionsAllow, let (model, check) = nextCheck() {
            runningCheck = check
            goesOn = await run(check, of: model)
            runningCheck = nil
        }
        checkTask = nil
        guard !Task.isCancelled else { return }
        if nextCheck() != nil || !memoryNeeds.isEmpty { retryLater() }
    }

    private func retryLater() {
        guard retryTask == nil else { return }
        let sleep = sleep
        retryTask = Task { [weak self] in
            do { try await sleep(Self.retryInterval) } catch { return }
            guard let self else { return }
            retryTask = nil
            refused = []
            runDueChecks()
        }
    }

    /// Runs one check and records it. False when the next one should wait: the service ended this one.
    private func run(_ check: LanguageModelCoordinator.Check, of model: AddedModel) async -> Bool {
        let key = Self.key(model)
        do {
            if case .speed = check {
                let measured = try await client.speedCheck(model.spec)
                guard isListed(model) else { return true }
                speeds[key] = measured
                save(speeds, Self.speedsKey)
            } else {
                record(try await client.quickCheck(model.spec), for: model)
            }
            memoryNeeds[key] = nil
            return true
        } catch LLMServiceError.cancelled {
            await countCrash(of: model)
            return false
        } catch LLMServiceError.notEnoughMemory(let needed, _) {
            guard isListed(model) else { return true }
            if let workingSetBytes, let memory = probes.memoryBytes,
                AddedModel.neverFits(neededBytes: needed, memoryBytes: memory, workingSetBytes: workingSetBytes)
            {
                let figures = [needed, Int64(clamping: workingSetBytes)].map(LanguageModelsViewState.gigabytes)
                record(
                    .init(
                        passed: false,
                        failure: "it needs \(figures[0]) of memory and this Mac can give it \(figures[1])"),
                    for: model)
            } else {
                memoryNeeds[key] = needed
                refused.insert(key)
            }
            return true
        } catch {
            if case .quick = check, let error = error as? LLMServiceError,
                let reason = LanguageModelCoordinator.quickCheckReason(error)
            {
                record(.init(passed: false, failure: reason), for: model)
            } else if isListed(model) {
                stopped.insert(key)
                HaloLog.llm.notice("llm check failed model=\(model.id, privacy: .public) kind=added")
            }
            return true
        }
    }

    /// The model may have been removed while its check ran.
    private func isListed(_ model: AddedModel) -> Bool { models.contains { $0.id == model.id } }

    private func record(_ result: QuickCheckResult, for model: AddedModel) {
        guard isListed(model) else { return }
        checks[Self.key(model)] = result
        save(checks, Self.checksKey)
    }

    /// A check the service ended: because a question needed its memory, because macOS did, or because the model crashed
    /// the service. Only the last one counts. The service says why it last exited only when that was for memory, so a
    /// connection that is gone and any other answer is a crash. When the service does not answer, nothing is counted.
    private func countCrash(of model: AddedModel) async {
        do { try await sleep(Self.exitSettle) } catch { return }
        guard await !client.hasLiveConnection, let status = try? await client.status(),
            status.lastExit != .memoryPressure, isListed(model)
        else { return }
        let key = Self.key(model)
        crashes[key, default: 0] += 1
        save(crashes, Self.crashesKey)
        HaloLog.llm.notice("llm check crashed model=\(model.id, privacy: .public) count=\(self.crashes[key] ?? 0)")
        guard crashes[key, default: 0] >= Self.crashLimit else { return }
        record(.init(passed: false, failure: Self.crashReason), for: model)
    }

    /// Results are kept per model, revision, engine and rules, so none outlives what it was measured with.
    private static func key(_ model: AddedModel) -> String {
        "\(LanguageModelCoordinator.checkKey(model.spec))|\(checkVersion)"
    }

    // MARK: Persistence

    private static func load<Value: Decodable>(_ key: String, _ defaults: UserDefaults) -> Value? {
        guard let data = defaults.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(Value.self, from: data)
    }

    private func save<Value: Encodable>(_ value: Value, _ key: String) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        defaults.set(data, forKey: key)
    }
}
