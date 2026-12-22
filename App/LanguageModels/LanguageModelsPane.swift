import AppKit
import Foundation
import HaloCore
import HaloModels
import HaloUI

/// Everything Settings › Models shows about language models, as values (add-llm-service D16): the live window reads
/// them from `LanguageModelCoordinator` and `ResourceCoordinator`, fixtures write them by hand. `input` maps them into
/// HaloUI's input, so the pane's words come from one place.
struct LanguageModelFacts {
    var offerEnabled = LanguageModelOffer.isEnabled
    var specs: [ModelSpec] = ModelRegistry.languageModels
    var readiness: [ModelSpec.ID: ModelReadiness] = [:]
    /// Bytes kept in staging, for a stopped download's words and the Storage section.
    var stagedBytes: [ModelSpec.ID: Int64] = [:]
    /// Models whose install directory exists, so a failed verification reads as the installed copy's.
    var installedOnDisk: Set<ModelSpec.ID> = []
    var selectedID: ModelSpec.ID?
    var mainID: ModelSpec.ID?
    var quickChecks: [ModelSpec.ID: QuickCheckResult] = [:]
    var speeds: [ModelSpec.ID: SpeedMeasurement] = [:]
    var status: LLMServiceStatus?
    var runningCheck: LanguageModelCoordinator.Check?
    var queuedSwitch: LanguageModelCoordinator.QueuedSwitch?
    var refusals: [ModelSpec.ID: LLMServiceError] = [:]
    var diskRefusals: [ModelSpec.ID: LanguageModelCoordinator.DiskRefusal] = [:]
    var memoryBytes: UInt64?
    var budgetBytes: Int64?
    /// Free plus inactive memory, for the line below 16 GiB.
    var freeMemoryBytes: Int64 = 0
    var catalog: ModelCatalog?
    var pick: MainModelPick?
    var tierDefaultID: ModelSpec.ID = HardwareModelTiers.qwen4B
    var ownerLoadRate: Double?
    var backgroundLoadRate: Double?
    var chip: ChipProfile = .m1
    var pickChecked = true
    var now = Date()

    /// The live facts. Reads no network and never launches the service.
    @MainActor static func live(
        _ llm: LanguageModelCoordinator, resources: ResourceCoordinator?, chipName: String = MacFacts.chipName()
    ) -> LanguageModelFacts {
        let root = ModelStoreLocation.defaultRoot()
        var facts = LanguageModelFacts()
        facts.specs = llm.specs
        for spec in llm.specs {
            facts.readiness[spec.id] = resources?.readiness[spec.id] ?? .missing
            switch facts.readiness[spec.id] {
            case .failed:
                facts.stagedBytes[spec.id] = resources?.stagedByteCount(spec.id) ?? 0
                let directory = ModelStoreLocation.installDirectory(for: spec, root: root)
                if FileManager.default.fileExists(atPath: directory.path) { facts.installedOnDisk.insert(spec.id) }
            case .missing:
                // A cancelled download keeps its bytes in staging; Storage lists them with Discard.
                facts.stagedBytes[spec.id] = resources?.stagedByteCount(spec.id) ?? 0
            default:
                break
            }
        }
        facts.selectedID = llm.selectedModelID
        facts.mainID = llm.mainModelID
        facts.quickChecks = llm.quickChecks
        facts.speeds = llm.speeds
        facts.status = llm.serviceStatus
        facts.runningCheck = llm.runningCheck
        facts.queuedSwitch = llm.queuedSwitch
        facts.refusals = llm.refusals
        facts.diskRefusals = llm.diskRefusals
        facts.memoryBytes = ProcessInfo.processInfo.physicalMemory
        facts.budgetBytes = llm.budgetBytes
        facts.freeMemoryBytes = llm.freeBytes()
        facts.catalog = llm.catalog
        facts.pick = llm.pick
        facts.tierDefaultID = llm.tierDefaultID
        facts.ownerLoadRate = llm.loadRate(.owner)
        facts.backgroundLoadRate = llm.loadRate(.background)
        facts.chip = LanguageModelCoordinator.chipProfile(chipName)
        facts.pickChecked = llm.pickChecked
        return facts
    }

    // MARK: Mapping

    var input: LanguageModelsInput {
        LanguageModelsInput(
            offerEnabled: offerEnabled,
            memory: memory,
            models: specs.map(model),
            pickID: pick?.best ?? tierDefaultID,
            pickChecked: pickChecked,
            ranking: ranking,
            lastExit: lastExit,
            queuedSwitch: queuedSwitch.map {
                LanguageModelsInput.QueuedSwitch(id: $0.modelID, neededBytes: $0.neededBytes, freeBytes: $0.freeBytes)
            })
    }

    private var memory: LanguageModelsInput.Memory {
        guard let memoryBytes else { return .unknown }
        if memoryBytes < 16 * HardwareModelTiers.gibibyte {
            return .live(freeBytes: freeMemoryBytes, neededBytes: EightGigabyteVerdict.neededBytes)
        }
        return budgetBytes.map(LanguageModelsInput.Memory.budget) ?? .unknown
    }

    private var lastExit: LanguageModelsInput.LastExit {
        switch status?.lastExit ?? LLMLastExit.none {
        case .none: .none
        case .memoryPressure: .memoryPressure
        case .crash: .crash
        }
    }

    /// The lab run is the latest result date in the catalog; its words call it stale after 60 days.
    private var ranking: LanguageModelsInput.Ranking? {
        guard let pick, let date = catalog?.entries.flatMap(\.results).map(\.runDate).max() else { return nil }
        return LanguageModelsInput.Ranking(
            best: pick.best, alternatives: pick.alternatives, moreCount: pick.moreCount,
            slowerThanTarget: pick.slowerThanTarget, ties: pick.ties, labRunDate: date,
            stale: now.timeIntervalSince(date) > 60 * 86_400)
    }

    private func model(_ spec: ModelSpec) -> LanguageModelsInput.Model {
        let entry = catalog?.entries.first { $0.spec.id == spec.id }
        let rates = rates(spec, entry: entry)
        let ownerLoad = entry.flatMap {
            SpeedEstimator.loadSeconds(textWeightBytes: $0.geometry.textWeightBytes, measuredRate: ownerLoadRate)
        }
        let backgroundLoad = entry.flatMap {
            SpeedEstimator.loadSeconds(textWeightBytes: $0.geometry.textWeightBytes, measuredRate: backgroundLoadRate)
        }
        let checkSeconds = { (kind: SpeedEstimator.CheckKind) -> Double? in
            rates.flatMap { SpeedEstimator.checkSeconds(kind: kind, loadSeconds: backgroundLoad, rates: $0) }
        }
        let activity: LanguageModelsInput.Activity =
            switch runningCheck {
            case .quick(spec.id)?: .quickCheck(seconds: checkSeconds(.quick))
            case .speed(spec.id)?: .speedCheck(seconds: checkSeconds(.speed))
            default: .none
            }
        return LanguageModelsInput.Model(
            id: spec.id, name: spec.displayName, bytes: spec.totalBytes, revision: spec.revision,
            hallmark: LedgerRow.hallmark(for: spec), phase: phase(spec), main: spec.id == mainID,
            resident: status?.residency.contains { resident in
                guard resident.modelID == spec.id, case .resident = resident.state else { return false }
                return true
            } ?? false,
            quickCheck: quickCheck(spec.id), activity: activity,
            speed: rates.map { $0.source == .here ? .here($0.secondsPerAnswer) : .estimate($0.secondsPerAnswer) },
            unavailableReason: unavailableReason(spec.id), loadSeconds: ownerLoad,
            quickCheckSeconds: rates.flatMap {
                SpeedEstimator.checkSeconds(kind: .quick, loadSeconds: ownerLoad, rates: $0)
            },
            lab: entry.flatMap(lab), nextMainName: spec.id == mainID ? nextMainName(removing: spec.id) : nil,
            refusal: refusals[spec.id].flatMap(Self.refusalWords),
            memoryBytes: entry.map { FitEstimator.resident(geometry: $0.geometry, context: FitEstimator.notesContext) },
            stagedBytes: stagedBytes[spec.id] ?? 0,
            // Every model in the registry teaches Qwen's tool dialect (add-agent-tools, "Decided after the audits").
            answersOnly: AgentOffer.isEnabled && AgentOffer.answersOnly(spec.id, hasDialect: true))
    }

    /// Measured here wins; else the catalog's lab figure or geometry; nil for a model the catalog does not know.
    private func rates(_ spec: ModelSpec, entry: CatalogEntry?) -> SpeedEstimate? {
        let measured = speeds[spec.id]
        if let measured {
            return SpeedEstimate(
                prefillTokPerSec: measured.prefillTokPerSec, decodeTokPerSec: measured.decodeTokPerSec, source: .here)
        }
        guard let entry else { return nil }
        let lab = entry.results.compactMap(\.speed).first
        return SpeedEstimator.rates(
            model: spec.id, geometry: entry.geometry, architecture: entry.architecture, chip: chip, measured: nil,
            lab: lab)
    }

    private func phase(_ spec: ModelSpec) -> LanguageModelsInput.Phase {
        let size = spec.totalBytes
        let kept = stagedBytes[spec.id] ?? 0
        switch readiness[spec.id] ?? .missing {
        case .missing:
            if let refusal = diskRefusals[spec.id] {
                return .needsDisk(needed: refusal.neededBytes, free: refusal.freeBytes)
            }
            return .missing
        case .queued(let position):
            return .queued(after: ahead(of: position))
        case .downloading(let completed, let total):
            return .downloading(completed: completed, total: total)
        case .paused(let completed, let total):
            return .paused(completed: completed, total: total)
        case .verifying:
            return .verifying
        case .ready:
            return .ready
        case .failed(.offline):
            return .downloadFailed(.offline, kept: kept, total: size)
        case .failed(.download):
            return .downloadFailed(.network, kept: kept, total: size)
        case .failed(.integrity):
            if installedOnDisk.contains(spec.id) { return .integrityFailed }
            return .downloadFailed(.checksum, kept: kept, total: size)
        case .failed(.insufficientSpace(let required, let available)):
            return .needsDisk(needed: required, free: available)
        case .failed(.fileSystem):
            return .downloadFailed(.diskFull, kept: kept, total: size)
        }
    }

    /// The download a queued one waits behind: the one queued just ahead, or the running one at position 0.
    private func ahead(of position: Int) -> String? {
        let target = specs.first { spec in
            switch readiness[spec.id] {
            case .queued(let other)?: other == position - 1
            case .downloading?, .verifying?: position == 0
            default: false
            }
        }
        return target?.displayName
    }

    private func quickCheck(_ id: ModelSpec.ID) -> LanguageModelsInput.QuickCheck {
        guard let result = quickChecks[id] else { return .notRun }
        return result.passed ? .passed : .failed(result.failure ?? "it gave an unexpected answer")
    }

    /// The assigned main model's reason when it is not the one in use (D16).
    private func unavailableReason(_ id: ModelSpec.ID) -> String? {
        guard id == selectedID, id != mainID else { return nil }
        switch readiness[id] ?? .missing {
        case .failed(.integrity): return "a file didn't match its SHA-256"
        case .missing: return "its files are missing"
        default: return nil
        }
    }

    private func nextMainName(removing id: ModelSpec.ID) -> String? {
        let installed = specs.compactMap { spec -> ModelSpec.ID? in
            guard spec.id != id, case .ready = readiness[spec.id] else { return nil }
            return spec.id
        }
        let next = MainModelSelection.resolve(
            selected: nil, installed: installed, quickChecks: quickChecks, tierDefault: tierDefaultID, pick: pick)
        return next.flatMap { next in specs.first { $0.id == next }?.displayName }
    }

    private func lab(_ entry: CatalogEntry) -> LanguageModelsInput.Lab? {
        let current = entry.results.filter { $0.harness == .swiftGate && $0.engine == .current }
        guard let ask = current.first(where: { $0.job == .ask }), let notes = current.first(where: { $0.job == .notes })
        else { return nil }
        return LanguageModelsInput.Lab(
            askPassed: ask.deviceProbe.passed, askTotal: ask.deviceProbe.total, notesF1: notes.deviceProbe.f1 ?? 0)
    }

    /// A refused switch in words; nil for a failed quick check, which the row states on its own.
    static func refusalWords(_ error: LLMServiceError) -> String? {
        switch error {
        case .notEnoughMemory(let needed, let free):
            "needs \(LanguageModelsViewState.gigabytes(needed)) of memory, "
                + "\(LanguageModelsViewState.gigabytes(free)) free"
        case .integrity: "a file didn't match its SHA-256"
        case .cancelled: "Halo's model service stopped"
        case .quickCheckFailed: nil
        case .needsConversion, .unsupportedArchitecture, .loadFailed, .unsupportedRole, .malformedSpec,
            .toolsUnsupported:
            LanguageModelCoordinator.quickCheckReason(error) ?? "Halo can't load it"
        }
    }
}

/// What the Language models rows' buttons do (D12, D16): downloads go through `ResourceCoordinator`'s queue, which
/// refuses a download the disk has no room for; switches go through `LanguageModelCoordinator`.
enum LanguageModelActions {
    @MainActor static func make(
        _ llm: LanguageModelCoordinator?, resources: ResourceCoordinator?
    ) -> LanguageModelsActions {
        LanguageModelsActions(
            perform: { action, id in perform(action, id, llm: llm, resources: resources) },
            switchTo: { id in Task { await llm?.useAsMainModel(id) } },
            togglePick: { llm?.pickChecked.toggle() },
            downloadPick: {
                guard let llm else { return }
                perform(.download, llm.pick?.best ?? llm.tierDefaultID, llm: llm, resources: resources)
            })
    }

    @MainActor static func perform(
        _ action: LanguageModelsViewState.Action, _ id: ModelSpec.ID, llm: LanguageModelCoordinator?,
        resources: ResourceCoordinator?
    ) {
        switch action {
        case .download, .resume:
            let failure = resources?.enqueue(id)
            if case .insufficientSpace(let needed, let free)? = failure {
                llm?.downloadRequested(id, refusal: .init(neededBytes: needed, freeBytes: free))
            } else {
                llm?.downloadRequested(id, refusal: nil)
            }
        case .redownload:
            llm?.downloadRequested(id, refusal: nil)
            _ = resources?.redownload(id)
        case .pause:
            resources?.pause(id)
        case .cancel:
            resources?.cancel(id)
        case .verify:
            Task { await resources?.verify(id) }
        case .showInFinder:
            if let url = finderURL(id, specs: llm?.specs ?? [], readiness: resources?.readiness[id]) {
                NSWorkspace.shared.activateFileViewerSelecting([url])
            }
        case .remove:
            llm?.removing(id)
            Task { await resources?.remove(id) }
        case .discard:
            Task { await resources?.remove(id) }
        case .useAsMain:
            Task { await llm?.useAsMainModel(id) }
        case .cancelSwitch:
            llm?.cancelQueuedSwitch()
        }
    }

    /// The folder Show in Finder reveals: the ready install, or the installed copy that failed its check, whose
    /// folder is still on disk (the same root `LanguageModelFacts.live` reads).
    static func finderURL(
        _ id: ModelSpec.ID, specs: [ModelSpec], readiness: ModelReadiness?,
        root: URL = ModelStoreLocation.defaultRoot()
    ) -> URL? {
        if case .ready(let url) = readiness { return url }
        guard let spec = specs.first(where: { $0.id == id }) else { return nil }
        let directory = ModelStoreLocation.installDirectory(for: spec, root: root)
        return FileManager.default.fileExists(atPath: directory.path) ? directory : nil
    }
}
