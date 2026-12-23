import Foundation
import HaloCore
import HaloModels
import HaloUI
import Observation
import Synchronization
import Testing

@testable import Halo

/// The model service from fixed answers. An answer that throws `.cancelled` ends the check as the service does when a
/// question needs its memory; `exits` also drops the connection, as a crash or a pressure exit does.
final class FakeCheckService: LanguageModelService {
    struct State {
        var calls: [String] = []
        var live = true
        var lastExit = LLMLastExit.none
        var quick: [Result<QuickCheckResult, LLMServiceError>] = []
        var exits = false
        var statusFails = false
        var speedFails = false
        var held = false
        var speedHeld = false
    }

    let state = Mutex(State())

    var calls: [String] { state.withLock { $0.calls } }
    var quickChecks: Int { calls.filter { $0.hasPrefix("quick") }.count }

    var hasLiveConnection: Bool { state.withLock { $0.live } }

    func status() async throws -> LLMServiceStatus {
        let (fails, exit) = state.withLock {
            $0.calls.append("status")
            return ($0.statusFails, $0.lastExit)
        }
        if fails { throw LLMServiceError.cancelled }
        return LLMServiceStatus(memoryBytes: 0, workingSetBytes: 0, freeBytes: 0, lastExit: exit)
    }

    func activate(_ activation: ActivateRequest) async throws -> SwitchOutcome {
        state.withLock { $0.calls.append("activate") }
        return .refused(.cancelled)
    }

    func quickCheck(_ spec: ModelSpec) async throws -> QuickCheckResult {
        state.withLock {
            $0.calls.append("quick \(spec.name)")
            $0.live = !$0.exits
        }
        while state.withLock({ $0.held }) { try await Task.sleep(for: .milliseconds(1)) }
        let answer = state.withLock { $0.quick.count > 1 ? $0.quick.removeFirst() : $0.quick.first }
        return try (answer ?? .success(QuickCheckResult(passed: true))).get()
    }

    func speedCheck(_ spec: ModelSpec) async throws -> SpeedMeasurement {
        let fails = state.withLock {
            $0.calls.append("speed \(spec.name)")
            return $0.speedFails
        }
        if fails { throw LLMServiceError.toolsUnsupported }
        while state.withLock({ $0.speedHeld }) { try await Task.sleep(for: .milliseconds(1)) }
        return SpeedMeasurement(
            modelID: spec.id, chip: "Apple M4 Max", memoryGB: 48, onCharger: true, lowPower: false, loadSeconds: 2,
            loadBytesPerSecond: 1_500_000_000, prefillTokPerSec: 1_000, decodeTokPerSec: 100, spreadPercent: 2,
            peakBytes: 4_000_000_000, date: Date(timeIntervalSince1970: 1_800_000_000))
    }

    func setGuard(held: Bool) async {}
}

/// The store's readiness, driven by the test. A download stays where the test puts it.
@MainActor @Observable final class FakeModelStore: AddedModelInstalls {
    var readiness: [ModelSpec.ID: ModelReadiness] = [:]
    @ObservationIgnored var isGuardHeld = false
    @ObservationIgnored var refusal: ModelStoreFailure?
    @ObservationIgnored var removalFails = false
    @ObservationIgnored var staged: Int64 = 0
    @ObservationIgnored private(set) var calls: [String] = []
    @ObservationIgnored private(set) var registered: [ModelSpec] = []

    func register(_ specs: [ModelSpec]) {
        for spec in specs where readiness[spec.id] == nil {
            readiness[spec.id] = .missing
            registered.append(spec)
        }
    }

    func guardChanges() -> AsyncStream<Bool> { AsyncStream { $0.finish() } }

    func enqueue(_ id: ModelSpec.ID) -> ModelStoreFailure? {
        calls.append("enqueue")
        if let refusal { return refusal }
        readiness[id] = .queued(position: 0)
        return nil
    }

    func redownload(_ id: ModelSpec.ID) -> Task<Void, Never>? {
        calls.append("redownload")
        return nil
    }

    func pause(_ id: ModelSpec.ID) { calls.append("pause") }

    func cancel(_ id: ModelSpec.ID) {
        calls.append("cancel")
        readiness[id] = .missing
    }

    func verify(_ id: ModelSpec.ID) async { calls.append("verify") }

    func remove(_ id: ModelSpec.ID) async {
        calls.append("remove")
        readiness[id] = removalFails ? .failed(.fileSystem(description: "busy")) : .missing
    }

    func stagedByteCount(_ id: ModelSpec.ID) -> Int64 { staged }

    func finish(_ model: AddedModel) { readiness[model.id] = .ready(URL(filePath: "/tmp/\(model.spec.name)")) }
}

enum AddedModelFixture {
    static func make(
        _ repository: String = "example-labs/Example-9B-4bit", weightBytes: Int64 = 4_600_000_000,
        commit: Character = "a", type: String = "qwen3", experts: Int? = nil
    ) throws -> AddedModel {
        let revision = String(repeating: commit, count: 40)
        let spec = ModelSpec(
            id: HubRepository.modelID(repository: repository, revision: revision), repo: repository,
            revision: revision,
            files: [
                ModelFile(path: "config.json", size: 900, sha256: String(repeating: "1", count: 64)),
                ModelFile(path: "model.safetensors", size: weightBytes, sha256: String(repeating: "2", count: 64)),
            ], license: "apache-2.0", attribution: "Published by example-labs on Hugging Face.")
        let mixture = experts.map { #","num_experts":\#($0)"# } ?? ""
        let config =
            #"{"model_type":"\#(type)","num_hidden_layers":36,"num_attention_heads":32,"num_key_value_heads":8,"#
            + #""head_dim":128\#(mixture)}"#
        return try AddedModel(
            spec: spec, config: Data(config.utf8), addedAt: Date(timeIntervalSince1970: 1_800_000_000))
    }
}

/// The models someone added: the list, its rows, removal, and checks that end (add-model-browser D2, D7, D8).
@Suite @MainActor struct AddedModelsTests {
    let service = FakeCheckService()
    let store = FakeModelStore()
    let clock = TestClock()
    let defaults: UserDefaults
    private let machine = Machine()

    /// What the probes read, changed by the test.
    private final class Machine: Sendable {
        let free = Mutex<Int64>(30_000_000_000)
        let lowPower = Mutex(false)
        let hot = Mutex(false)
        let busy = Mutex(false)
    }

    init() {
        let suite = "AddedModelsTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
    }

    private func make(
        gigabytes: UInt64 = 48, workingSet: UInt64 = 40_201_000_000, store: FakeModelStore? = nil,
        offered: [ModelSpec] = ModelRegistry.languageModels,
        isBusy: @escaping @MainActor () -> Bool = { false }
    ) -> AddedModels {
        let clock = clock
        let machine = machine
        return AddedModels(
            client: service, installs: store ?? self.store, offered: offered,
            probes: LanguageModelProbes(
                memoryBytes: gigabytes * HardwareModelTiers.gibibyte, workingSetBytes: { workingSet },
                freeBytes: { machine.free.withLock { $0 } }, lowPowerMode: { machine.lowPower.withLock { $0 } },
                thermalSerious: { machine.hot.withLock { $0 } }, pressure: { AsyncStream { $0.finish() } }),
            defaults: defaults, chipName: "Apple M4 Max", isBusy: isBusy,
            sleep: { try await clock.sleep(for: $0) })
    }

    private func row(_ added: AddedModels, offline: Bool = false) throws -> LanguageModelsViewState.Row {
        try #require(AddedModelsViewState.make(added.input(offline: offline)).rows.first)
    }

    /// Lets work that is due run, and shows that no more follows it.
    private func settle() async { for _ in 0..<40 { try? await Task.sleep(for: .milliseconds(1)) } }

    // MARK: The list

    @Test func addingRegistersSavesAndDownloads() throws {
        let added = make()
        let model = try AddedModelFixture.make()
        #expect(added.add(model) == model.id)
        #expect(added.models == [model])
        #expect(store.registered == [model.spec])
        #expect(store.calls == ["enqueue"])
        #expect(try row(added).status == "Added by you from example-labs · Queued.")
    }

    /// The list is read and registered in the initializer, before anything else asks the store about its queue.
    @Test func aRelaunchKeepsTheModelsAndTheirResults() async throws {
        let added = make()
        let model = try AddedModelFixture.make()
        added.add(model)
        store.finish(model)
        added.start()
        #expect(await eventually { service.calls == ["quick Example-9B-4bit", "speed Example-9B-4bit"] })
        #expect(await eventually { (try? row(added).detail.contains("s per answer here")) == true })

        let next = FakeModelStore()
        next.readiness[model.id] = .ready(URL(filePath: "/tmp/x"))
        let relaunched = make(store: next)
        #expect(relaunched.models == [model])
        relaunched.start()
        await settle()
        #expect(service.calls.count == 2, "a model that passed is not checked again")
        #expect(try row(relaunched).detail.contains("Passed Halo's quick check"))
        let empty = FakeModelStore()
        _ = make(store: empty)
        #expect(empty.registered == [model.spec])
    }

    @Test func oneRepositoryHasOneRow() throws {
        let added = make()
        let model = try AddedModelFixture.make()
        added.add(model)
        // Another revision, in other letters.
        let newer = try AddedModelFixture.make("Example-Labs/example-9b-4BIT", commit: "b")
        #expect(added.add(newer) == model.id)
        #expect(added.models == [model])
        #expect(added.listing("EXAMPLE-labs/Example-9B-4bit") == .added(model))
        let halo = ModelRegistry.qwen35_9B
        #expect(added.listing(halo.repo.uppercased()) == .offered(halo))
        let copy = try AddedModelFixture.make(halo.repo)
        #expect(added.add(copy) == halo.id)
        #expect(added.models == [model])
        #expect(store.calls == ["enqueue"])
    }

    /// A later Halo that offers an added model at the same revision would share its folder, so one row is left: Halo's.
    @Test func aModelHaloNowOffersLeavesTheList() throws {
        let model = try AddedModelFixture.make()
        let other = try AddedModelFixture.make("example-labs/Other-4bit")
        let before = make()
        before.add(model)
        before.add(other)
        #expect(make(offered: [model.spec]).models == [other])
        #expect(make(offered: [model.spec]).listing(model.spec.repo) == .offered(model.spec))
        // Another revision is another folder, so that row stays and can be removed.
        let newer = try AddedModelFixture.make(commit: "b").spec
        #expect(make(offered: [newer]).models == [model, other])
    }

    @Test func aFullDiskIsSaidOnTheRow() throws {
        store.refusal = .insufficientSpace(requiredBytes: 4_600_000_000, availableBytes: 1_200_000_000)
        let added = make()
        added.add(try AddedModelFixture.make())
        let row = try row(added)
        #expect(row.status?.hasSuffix("Needs 4.6 GB of disk; 1.2 GB free.") == true)
        #expect(row.actions == [.download, .remove])
        store.refusal = nil
        added.perform(.download, added.models[0].id)
        #expect(added.diskRefusals.isEmpty)
    }

    @Test func offlineLeavesTheRowWithRemove() throws {
        store.refusal = .offline
        let added = make()
        added.add(try AddedModelFixture.make())
        #expect(added.models.count == 1)
        #expect(try row(added, offline: true).actions == [.remove])
    }

    @Test func buttonsReachTheStore() async throws {
        let added = make()
        let model = try AddedModelFixture.make()
        added.add(model)
        for action in [LanguageModelsViewState.Action.pause, .cancel, .resume, .redownload, .verify] {
            added.perform(action, model.id)
        }
        #expect(await eventually { store.calls.last == "verify" })
        #expect(store.calls == ["enqueue", "pause", "cancel", "enqueue", "redownload", "verify"])
        added.perform(.pause, "someone/else")
        added.perform(.useAsMain, model.id)
        await settle()
        #expect(store.calls.count == 6 && !service.calls.contains("activate"))
    }

    // MARK: Removing

    @Test func removingForgetsTheModelAndItsResults() async throws {
        let added = make()
        let model = try AddedModelFixture.make()
        added.add(model)
        service.state.withLock { $0.quick = [.success(QuickCheckResult(passed: false, failure: "it didn't load"))] }
        store.finish(model)
        added.start()
        #expect(await eventually { added.quickCheck(model)?.passed == false })
        await added.remove(model.id)
        #expect(added.models.isEmpty)
        #expect(make().models.isEmpty)
        // Added again, it is downloaded and checked again.
        added.add(model)
        #expect(added.quickCheck(model) == nil)
        store.finish(model)
        #expect(await eventually { service.quickChecks == 2 })
    }

    /// The files are still there, so the row stays and says so.
    @Test func aFailedDeletionKeepsTheRow() async throws {
        let added = make()
        let model = try AddedModelFixture.make()
        added.add(model)
        store.removalFails = true
        await added.remove(model.id)
        #expect(added.models == [model])
        #expect(make().models == [model])
        store.removalFails = false
        await added.removeAll()
        #expect(added.models.isEmpty)
    }

    /// Discard takes the kept bytes of a stopped download, not the model off the list.
    @Test func discardKeepsTheRow() async throws {
        let added = make()
        let model = try AddedModelFixture.make()
        added.add(model)
        added.perform(.discard, model.id)
        #expect(await eventually { store.calls.last == "remove" })
        await settle()
        #expect(added.models == [model])
    }

    @Test func aResultForARemovedModelIsDropped() async throws {
        let added = make()
        let model = try AddedModelFixture.make()
        added.add(model)
        service.state.withLock { $0.held = true }
        store.finish(model)
        added.start()
        #expect(await eventually { added.runningCheck == .quick(model.id) })
        await added.remove(model.id)
        service.state.withLock { $0.held = false }
        #expect(await eventually { added.runningCheck == nil })
        added.add(model)
        #expect(added.quickCheck(model) == nil)
    }

    @Test func aSpeedForARemovedModelIsDropped() async throws {
        let added = make()
        let model = try AddedModelFixture.make()
        added.add(model)
        service.state.withLock { $0.speedHeld = true }
        store.finish(model)
        added.start()
        #expect(await eventually { added.runningCheck == .speed(model.id) })
        await added.remove(model.id)
        service.state.withLock { $0.speedHeld = false }
        #expect(await eventually { added.runningCheck == nil })
        // Added again, its speed is measured again.
        added.add(model)
        store.finish(model)
        #expect(await eventually { service.calls.filter { $0.hasPrefix("speed") }.count == 2 })
    }

    // MARK: Checks that must end

    /// Two crashes end it, also across a relaunch; the row says so and nothing starts again.
    @Test func aModelThatCrashesTheServiceIsTriedTwice() async throws {
        let model = try AddedModelFixture.make()
        service.state.withLock {
            $0.quick = [.failure(.cancelled)]
            $0.exits = true
        }
        var first: AddedModels? = make()
        first?.add(model)
        store.finish(model)
        first?.start()
        #expect(await eventually { clock.sleepers == 1 })
        clock.advance(by: AddedModels.exitSettle)
        #expect(await eventually { service.calls == ["quick Example-9B-4bit", "status"] && clock.sleepers == 1 })
        #expect(first?.quickCheck(model) == nil)
        first = nil
        #expect(await eventually { clock.sleepers == 0 })

        let second = make()
        second.start()
        #expect(await eventually { service.quickChecks == 2 && clock.sleepers == 1 })
        clock.advance(by: AddedModels.exitSettle)
        #expect(await eventually { second.quickCheck(model)?.passed == false })
        #expect(
            try row(second).status
                == "Added by you from example-labs · Didn't pass Halo's quick check: it stopped Halo's model service twice."
        )
        await settle()
        #expect(clock.sleepers == 0 && service.quickChecks == 2, "nothing tries it again")
        #expect(make().quickCheck(model)?.failure == AddedModels.crashReason)
    }

    /// Memory pressure, a question that needed the memory, and a service that does not answer are not the model's fault.
    @Test(arguments: ["pressure", "question", "silent"]) func otherEndsAreNotCounted(cause: String) async throws {
        let model = try AddedModelFixture.make()
        service.state.withLock {
            $0.quick = [.failure(.cancelled)]
            $0.exits = cause != "question"
            $0.lastExit = cause == "pressure" ? .memoryPressure : .none
            $0.statusFails = cause == "silent"
        }
        let added = make()
        added.add(model)
        store.finish(model)
        added.start()
        for attempt in 1...4 {
            #expect(await eventually { service.quickChecks == attempt && clock.sleepers == 1 })
            clock.advance(by: AddedModels.exitSettle)
            // The pause before the next try.
            #expect(await eventually { clock.sleepers == 1 && added.runningCheck == nil })
            clock.advance(by: AddedModels.retryInterval)
        }
        #expect(added.quickCheck(model) == nil)
    }

    /// The service counts the files on disk; more than the graphics processor can hold will never load.
    @Test func aModelThatCanNeverFitFailsWithBothFigures() async throws {
        let model = try AddedModelFixture.make()
        service.state.withLock {
            $0.quick = [.failure(.notEnoughMemory(neededBytes: 41_000_000_000, freeBytes: 30_000_000_000))]
        }
        let added = make()
        added.add(model)
        store.finish(model)
        added.start()
        #expect(await eventually { added.quickCheck(model) != nil })
        #expect(
            added.quickCheck(model)?.failure == "it needs 41.0 GB of memory and this Mac can give it 40.2 GB")
        await settle()
        #expect(service.quickChecks == 1)
    }

    /// Too little memory now: another model's check goes on, and this one starts when there is enough.
    @Test func aCheckWaitsForMemoryWithoutHoldingUpAnother() async throws {
        let large = try AddedModelFixture.make("example-labs/Large-4bit", weightBytes: 20_000_000_000)
        let small = try AddedModelFixture.make("example-labs/Small-4bit")
        service.state.withLock {
            $0.quick = [
                .failure(.notEnoughMemory(neededBytes: 21_000_000_000, freeBytes: 9_000_000_000)),
                .success(QuickCheckResult(passed: true)),
            ]
        }
        machine.free.withLock { $0 = 9_000_000_000 }
        let added = make()
        added.add(large)
        added.add(small)
        store.finish(large)
        store.finish(small)
        added.start()
        #expect(await eventually { added.quickCheck(small)?.passed == true && clock.sleepers == 1 })
        #expect(
            try row(added).status
                == "Added by you from example-labs · Halo checks it when memory frees up: needs 21.0 GB, 9.0 GB free")
        clock.advance(by: AddedModels.retryInterval)
        #expect(await eventually { clock.sleepers == 1 })
        #expect(service.calls.filter { $0 == "quick Large-4bit" }.count == 1, "it is not asked again without memory")
        machine.free.withLock { $0 = 30_000_000_000 }
        clock.advance(by: AddedModels.retryInterval)
        #expect(await eventually { added.quickCheck(large)?.passed == true })
    }

    /// The service refuses although the app reads enough free memory: once in each pause, never in a loop.
    @Test func aRefusedCheckWaitsForThePauseWhateverTheAppReads() async throws {
        let model = try AddedModelFixture.make()
        service.state.withLock {
            $0.quick = [.failure(.notEnoughMemory(neededBytes: 5_000_000_000, freeBytes: 4_000_000_000))]
        }
        let added = make()
        added.add(model)
        store.finish(model)
        added.start()
        for attempt in 1...3 {
            #expect(await eventually { service.quickChecks == attempt && clock.sleepers == 1 })
            await settle()
            #expect(service.quickChecks == attempt)
            clock.advance(by: AddedModels.retryInterval)
        }
    }

    @Test func aCheckWaitsForHalosOwnChecksAndForPower() async throws {
        let model = try AddedModelFixture.make()
        machine.busy.withLock { $0 = true }
        let added = make(isBusy: { machine.busy.withLock { $0 } })
        added.add(model)
        store.finish(model)
        added.start()
        #expect(await eventually { clock.sleepers == 1 })
        machine.busy.withLock { $0 = false }
        machine.lowPower.withLock { $0 = true }
        clock.advance(by: AddedModels.retryInterval)
        #expect(await eventually { clock.sleepers == 1 })
        #expect(service.calls.isEmpty)
        #expect(try row(added).status == "Added by you from example-labs · Halo hasn't checked yet that it runs")
        machine.lowPower.withLock { $0 = false }
        machine.hot.withLock { $0 = true }
        clock.advance(by: AddedModels.retryInterval)
        #expect(await eventually { clock.sleepers == 1 })
        #expect(service.calls.isEmpty)
        machine.hot.withLock { $0 = false }
        clock.advance(by: AddedModels.retryInterval)
        #expect(await eventually { service.quickChecks == 1 })
    }

    /// An answer that is neither the model's fault nor a reason to try again stops there, until Verify Now.
    @Test func verifyNowStartsAStoppedCheckAgain() async throws {
        let model = try AddedModelFixture.make()
        service.state.withLock {
            $0.quick = [.failure(.toolsUnsupported), .success(QuickCheckResult(passed: true))]
        }
        let added = make()
        added.add(model)
        store.finish(model)
        added.start()
        #expect(await eventually { (try? row(added).status?.contains("Verify Now tries again.")) == true })
        await settle()
        #expect(service.quickChecks == 1)
        added.perform(.verify, model.id)
        #expect(await eventually { added.quickCheck(model)?.passed == true })
    }

    @Test func nothingIsCheckedBeforeTheStoreHasLooked() async throws {
        let added = make()
        let model = try AddedModelFixture.make()
        added.add(model)
        store.finish(model)
        await settle()
        #expect(service.calls.isEmpty)
    }

    // MARK: The offer (L2)

    /// The public texts describe this build, so they name the model search exactly while Halo offers it.
    @Test func theTextsNameTheSearchOnlyWhileItIsOffered() throws {
        let offered = AddModelOffer.isEnabled
        #expect(make().input(offline: false).offersAdding == offered)
        let privacy = try #require(LegalBundle.markdown("privacy"))
        let terms = try #require(LegalBundle.markdown("terms"))
        #expect(privacy.contains("Add a Model") == offered)
        #expect(terms.contains("A model browser is not in this build.") != offered)
        #expect(PrivacySettingsViewState.leavesDetail.contains("Add a Model") == offered)
    }

    // MARK: The review's facts

    @Test func reviewsAgainstThisMac() throws {
        let model = try AddedModelFixture.make()
        let fitting = make().review(model)
        #expect(fitting.fit == .fits)
        #expect(fitting.memoryBytes == model.residentBytes)
        #expect(fitting.downloadBytes == model.spec.totalBytes)
        #expect(fitting.speed != nil, "a dense model has an estimate")
        let budget = make(gigabytes: 16, workingSet: 12_884_901_888)
        #expect(budget.review(model).fit == .tooLarge(budgetBytes: try #require(budget.budgetBytes)))
        #expect(make(gigabytes: 8, workingSet: 6_000_000_000).review(model).fit == .tooLargeForSmallMac)
        let small = try AddedModelFixture.make(weightBytes: 700_000_000)
        #expect(make(gigabytes: 8, workingSet: 6_000_000_000).review(small).fit == .fitsSmallMac)
        #expect(make().review(try AddedModelFixture.make(experts: 64)).speed == nil)
        let tables = try AddedModelFixture.make(weightBytes: 60_000_000_000, type: "qwen4_moe", experts: 256)
        #expect(make().review(tables).fit == .upperBound)
    }
}
