import Foundation

/// The facts the Language models part of Settings › Models is built from (add-llm-service D16). HaloUI-local values
/// only: the app maps `HaloCore` and `HaloModels` values into them, so HaloUI stays dependency-free.
public struct LanguageModelsInput: Sendable, Equatable {
    /// What the This Mac line says about memory for language models (D5).
    public enum Memory: Sendable, Equatable {
        /// 16 GB and up: the static budget in bytes.
        case budget(Int64)
        /// Below 16 GiB: free plus inactive bytes now, against what the smallest model needs.
        case live(freeBytes: Int64, neededBytes: Int64)
        /// No working set or no `hw.memsize`: nothing is said.
        case unknown
    }

    /// Why a download stopped; its verified bytes are kept (D12).
    public enum DownloadFailure: Sendable, Equatable {
        case offline, network, checksum, diskFull
    }

    public enum Phase: Sendable, Equatable {
        case missing
        /// Waiting behind `after` (the download running now), nil when nothing runs.
        case queued(after: String?)
        case downloading(completed: Int64, total: Int64)
        case paused(completed: Int64, total: Int64)
        case verifying
        case ready
        case downloadFailed(DownloadFailure, kept: Int64, total: Int64)
        /// The installed copy failed verification.
        case integrityFailed
        /// Download was refused before any request: the bytes still needed exceed the free disk.
        case needsDisk(needed: Int64, free: Int64)
    }

    public enum QuickCheck: Sendable, Equatable {
        case notRun, passed
        case failed(String)
    }

    /// A background check on this row, with the estimate's seconds when it has a basis (D12, D14).
    public enum Activity: Sendable, Equatable {
        case none
        case quickCheck(seconds: Double?)
        case speedCheck(seconds: Double?)
        case waitsForIdle
    }

    public enum Speed: Sendable, Equatable {
        /// Seconds per answer measured by the speed check on this Mac.
        case here(Double)
        /// Seconds per answer from the estimator.
        case estimate(Double)
    }

    public enum LastExit: Sendable, Equatable {
        case none, memoryPressure, crash
    }

    /// Lab scores from the bundled catalog.
    public struct Lab: Sendable, Equatable {
        public var askPassed: Int
        public var askTotal: Int
        public var notesF1: Double

        public init(askPassed: Int, askTotal: Int, notesF1: Double) {
            self.askPassed = askPassed
            self.askTotal = askTotal
            self.notesF1 = notesF1
        }
    }

    public struct Model: Sendable, Equatable, Identifiable {
        public var id: String
        public var name: String
        public var bytes: Int64
        public var revision: String
        public var hallmark: String
        public var phase: Phase
        /// The main model in use (the assigned one, or the selection rule's fallback).
        public var main: Bool
        public var resident: Bool
        public var quickCheck: QuickCheck
        public var activity: Activity
        public var speed: Speed?
        /// Set on the assigned main model when it is unavailable: "a file didn't match its SHA-256" or "its files
        /// are missing".
        public var unavailableReason: String?
        /// Seconds to load it here, nil before any load was measured (D14).
        public var loadSeconds: Double?
        /// Seconds the quick check takes here, nil without a measured load (D14).
        public var quickCheckSeconds: Double?
        /// The catalog's lab scores, nil without lab results.
        public var lab: Lab?
        /// The main model after removing this one ("Halo uses <next> as the main model."), for the main model only.
        public var nextMainName: String?
        /// Why the service refused the last switch to this model, in words ("it didn't load").
        public var refusal: String?
        /// Memory it needs at the notes context by the refitted fit formula (D5), nil when the catalog does not
        /// describe it.
        public var memoryBytes: Int64?
        /// Bytes a stopped download keeps in staging while the model reads as not downloaded (after Cancel).
        public var stagedBytes: Int64
        /// Ask's tools cannot change the library with it (add-agent-tools D17): its template has no tool dialect, or
        /// it did not pass the bars for changes.
        public var answersOnly: Bool

        public init(
            id: String, name: String, bytes: Int64, revision: String, hallmark: String, phase: Phase,
            main: Bool = false, resident: Bool = false, quickCheck: QuickCheck = .notRun, activity: Activity = .none,
            speed: Speed? = nil, unavailableReason: String? = nil, loadSeconds: Double? = nil,
            quickCheckSeconds: Double? = nil, lab: Lab? = nil, nextMainName: String? = nil, refusal: String? = nil,
            memoryBytes: Int64? = nil, stagedBytes: Int64 = 0, answersOnly: Bool = false
        ) {
            self.id = id
            self.name = name
            self.bytes = bytes
            self.revision = revision
            self.hallmark = hallmark
            self.phase = phase
            self.main = main
            self.resident = resident
            self.quickCheck = quickCheck
            self.activity = activity
            self.speed = speed
            self.unavailableReason = unavailableReason
            self.loadSeconds = loadSeconds
            self.quickCheckSeconds = quickCheckSeconds
            self.lab = lab
            self.nextMainName = nextMainName
            self.refusal = refusal
            self.memoryBytes = memoryBytes
            self.stagedBytes = stagedBytes
            self.answersOnly = answersOnly
        }
    }

    /// The catalog ranking's result for the Main model job (D15).
    public struct Ranking: Sendable, Equatable {
        public var best: String
        public var alternatives: [String]
        public var moreCount: Int
        public var slowerThanTarget: Bool
        public var ties: [String]
        public var labRunDate: Date
        /// The lab run is more than 60 days old.
        public var stale: Bool

        public init(
            best: String, alternatives: [String], moreCount: Int, slowerThanTarget: Bool, ties: [String] = [],
            labRunDate: Date, stale: Bool
        ) {
            self.best = best
            self.alternatives = alternatives
            self.moreCount = moreCount
            self.slowerThanTarget = slowerThanTarget
            self.ties = ties
            self.labRunDate = labRunDate
            self.stale = stale
        }
    }

    public struct QueuedSwitch: Sendable, Equatable {
        public var id: String
        public var neededBytes: Int64
        public var freeBytes: Int64

        public init(id: String, neededBytes: Int64, freeBytes: Int64) {
            self.id = id
            self.neededBytes = neededBytes
            self.freeBytes = freeBytes
        }
    }

    /// `LanguageModelOffer.isEnabled`: Download, Best for this Mac and Use as Main Model.
    public var offerEnabled: Bool
    /// Settings › Privacy › Offline is on, so no model can download now; the section says so instead.
    public var modelDownloadsOffline = false
    public var memory: Memory
    /// Every language model: the registry's, then catalog builds.
    public var models: [Model]
    /// Halo's one pick for this Mac: the ranking's Best when the catalog has lab results, else the tier default.
    public var pickID: String?
    /// The no-model row's checkbox.
    public var pickChecked: Bool
    public var ranking: Ranking?
    public var lastExit: LastExit
    public var queuedSwitch: QueuedSwitch?
    /// The locale the lab run date is written in: the Mac's, so tests pin it.
    public var locale: Locale

    public init(
        offerEnabled: Bool, memory: Memory, models: [Model], pickID: String?,
        pickChecked: Bool = true, ranking: Ranking? = nil, lastExit: LastExit = .none,
        queuedSwitch: QueuedSwitch? = nil, locale: Locale = .autoupdatingCurrent
    ) {
        self.offerEnabled = offerEnabled
        self.memory = memory
        self.models = models
        self.pickID = pickID
        self.pickChecked = pickChecked
        self.ranking = ranking
        self.lastExit = lastExit
        self.queuedSwitch = queuedSwitch
        self.locale = locale
    }
}

/// What the Language models part of Settings › Models shows (add-llm-service D12, D16). Every sentence is here, so
/// tests assert exact words. Sizes are decimal GB with one decimal place. No state is gold: only the verified
/// hallmark, which `HallmarkView` draws.
public struct LanguageModelsViewState: Sendable, Equatable {
    /// A button in a row's inline slots, in order.
    public enum Action: String, Sendable, Equatable, CaseIterable {
        case download, resume, redownload, pause, cancel, verify, showInFinder, remove, useAsMain, cancelSwitch
        /// Deletes a stopped download's kept bytes; offered by the Storage row, never by the model's own row.
        case discard

        public var title: String {
            switch self {
            case .download: "Download"
            case .resume: "Resume"
            case .redownload: "Re-download"
            case .pause: "Pause"
            case .cancel, .cancelSwitch: "Cancel"
            case .verify: "Verify Now"
            case .showInFinder: "Show in Finder"
            case .remove: "Remove..."
            case .discard: "Discard"
            case .useAsMain: "Use as Main Model..."
            }
        }
    }

    /// The fixed state column: a glyph and words. `attention` draws the warning glyph.
    public struct StateWords: Sendable, Equatable {
        public var words: String
        public var symbol: String
        public var attention: Bool
    }

    /// The Use as Main Model... popover (D16).
    public struct SwitchPopover: Sendable, Equatable {
        public var title: String
        public var cost: String
        public var switchEnabled: Bool
    }

    public struct RemoveConfirmation: Sendable, Equatable {
        public var title: String
        public var message: String
        public var confirm: String
    }

    public struct Row: Sendable, Equatable, Identifiable {
        public var id: String
        public var name: String
        public var state: StateWords
        /// The one status sentence, most limiting fact first; nil when nothing needs saying.
        public var status: String?
        public var size: String
        /// The fit words, on a ready row whose status is only its speed (or nothing).
        public var fit: String?
        public var revision: String
        public var revisionFull: String
        /// Present only once its SHA-256 has been checked.
        public var hallmark: String?
        /// Graphite progress while downloading.
        public var progress: Double?
        public var actions: [Action]
        public var popover: SwitchPopover?
        public var confirmRemove: RemoveConfirmation
        public var accessibilityLabel: String

        /// The row's second line: the status sentence, or on a ready row with nothing limiting, its speed and fit.
        public var detail: String {
            ([status, fit].compactMap { $0 }).joined(separator: " · ")
        }
    }

    /// The no-model row: one checkbox for Halo's pick, as the speech rows use.
    public struct PickRow: Sendable, Equatable {
        public var id: String
        public var name: String
        public var detail: String
        public var checked: Bool
        public var recommendation: String?
        public var downloadTitle: String
        public var downloadEnabled: Bool
    }

    public struct BestRow: Sendable, Equatable, Identifiable {
        public var id: String
        public var name: String
        /// Size, lab scores and speed: "3.1 GB · Ask 9/11 lab · notes 0.83 lab · 4.2 s per answer est."
        public var evidence: String
        /// "Main model", "On disk" or a phase word; nil when the trailing column is Download.
        public var installState: String?
        public var canDownload: Bool
        public var accessibilityLabel: String
    }

    public struct BestBlock: Sendable, Equatable {
        /// "Halo is using the best tested model for this Mac." or "<model> is the best main model ...".
        public var lead: String?
        /// Set with the second lead: Best's id, for its Use as Main Model... popover.
        public var useAsMainID: String?
        public var rows: [BestRow]
        /// "2 more fit this Mac", with See All beside it; nil when none.
        public var moreLine: String?
        public var labLine: String
    }

    public var macAddition: String?
    public var showsSection: Bool
    public var rows: [Row]
    public var pickRow: PickRow?
    /// Why nothing can download now (Offline), in place of the footer cartouche.
    public var downloadNotice: String?
    /// The section's footer cartouche, when anything in it can download.
    public var showsLeavesMac: Bool
    public var best: BestBlock?
    /// Every catalog entry for the See All sheet, with the same evidence and Download.
    public var catalogRows: [BestRow]
    /// The language models on this Mac for the Storage section, installed or kept from a stopped download.
    public var storageItems: [ModelsSettingsViewState.StorageItem]
    /// The bytes those items hold.
    public var storedBytes: Int64

    public static let sectionTitle = "Language models"
    public static let caption = "Language models run on this Mac. Ask uses them to answer from your library."
    public static let bestTitle = "Best for this Mac"
    public static let seeAll = "See All"
    public static let catalogTitle = "Language models Halo has tested"
    public static let catalogDone = "Done"
    public static let fits = "Fits this Mac."
    public static let usingBest = "Halo is using the best tested model for this Mac."
    public static let slowerThanTarget = "slower than Halo's target"
    public static let tied = "Can't tell apart on Halo's tests"
    public static let waitsForIdle = "Waits to check until the main model is idle."
    public static let checkingSHA = "Checking the SHA-256"
    public static let downloadStarted = "Download started"
    public static let downloadPaused = "Download paused"
    public static let switchTitle = "Switch"
    public static let cancelTitle = "Cancel"
    public static let loadsWhenNeeded = "Halo loads it when a feature needs it."
    public static let noLanguageModel = "Halo will have no language model."
    /// The no-model row's line; the speech rows above use "Recommended for this Mac." (review finding).
    public static let pickRecommendation = "Recommended language model for this Mac."

    public static func make(_ input: LanguageModelsInput, selectedID: String? = nil) -> LanguageModelsViewState {
        let byID = Dictionary(input.models.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        // An explicit Ask deep link can reveal its one target without opening the general offer gate.
        let listed = input.models.filter { $0.id == selectedID || $0.phase != .missing || $0.unavailableReason != nil }
        let rows = listed.map { model in
            var input = input
            if model.id == selectedID {
                switch model.phase {
                case .missing, .needsDisk: input.offerEnabled = true
                default: break
                }
            }
            return row(model, input: input)
        }
        let pickRow = input.offerEnabled && listed.isEmpty ? input.pickID.flatMap { byID[$0] }.map(pick(input)) : nil
        let showsSection = !rows.isEmpty || pickRow != nil
        let downloads =
            !input.modelDownloadsOffline
            && (pickRow != nil || rows.contains { $0.actions.contains(where: Self.downloadActions.contains) })
        return LanguageModelsViewState(
            macAddition: macAddition(input.memory, offered: input.offerEnabled || !listed.isEmpty),
            showsSection: showsSection,
            rows: rows,
            pickRow: pickRow,
            downloadNotice: input.modelDownloadsOffline ? ModelDownloadCopy.offlineLine : nil,
            showsLeavesMac: downloads,
            best: pickRow == nil ? best(input, byID: byID) : nil,
            catalogRows: catalogOrder(input).map { bestRow($0, input: input) },
            storageItems: input.models.compactMap { storage($0)?.item },
            storedBytes: input.models.reduce(0) { $0 + (storage($1)?.bytes ?? 0) }
        )
    }

    // MARK: Storage

    /// A model's bytes on this Mac and its Storage row; nil when it holds none. Kept bytes of a download that is
    /// not running can be discarded there (D12: Cancel keeps staged bytes, Discard is the Storage row's).
    private static func storage(
        _ model: LanguageModelsInput.Model
    ) -> (bytes: Int64, item: ModelsSettingsViewState.StorageItem)? {
        let kept: Int64
        switch model.phase {
        case .ready, .verifying, .integrityFailed:
            return (model.bytes, .init(id: model.id, name: model.name, size: gigabytes(model.bytes)))
        case .downloading(let completed, _):
            guard completed > 0 else { return nil }
            return (completed, .init(id: model.id, name: model.name, size: "\(gigabytes(completed)) downloading"))
        case .paused(let completed, _): kept = completed
        case .downloadFailed(_, let staged, _): kept = staged
        case .missing, .needsDisk, .queued: kept = model.stagedBytes
        }
        guard kept > 0 else { return nil }
        let message = "Halo deletes the \(gigabytes(kept)) of \(model.name) it kept from the download."
        return (
            kept,
            .init(id: model.id, name: model.name, size: "\(gigabytes(kept)) kept", discardMessage: message)
        )
    }

    private static let downloadActions: Set<Action> = [.download, .resume, .redownload, .pause]

    // MARK: This Mac

    /// The live sentence below 16 GiB asks the owner to close apps, so it shows only when a language model is
    /// offered or on this Mac.
    private static func macAddition(_ memory: LanguageModelsInput.Memory, offered: Bool) -> String? {
        switch memory {
        case .budget(let bytes):
            return "Halo can use \(gigabytes(bytes)) for language models."
        case .live(let free, let needed):
            guard offered else { return nil }
            let missing = needed - free
            guard missing > 0 else { return "A language model can run now." }
            let tenths = (missing + 99_999_999) / 100_000_000
            return "Language models need more free memory. Close other apps to free about \(tenths / 10)."
                + "\(tenths % 10) GB."
        case .unknown:
            return nil
        }
    }

    // MARK: Rows

    private static func row(_ model: LanguageModelsInput.Model, input: LanguageModelsInput) -> Row {
        let actions = actions(model, input: input).filter {
            !input.modelDownloadsOffline || $0 != .download && $0 != .resume && $0 != .redownload
        }
        let state = stateWords(model, input: input)
        let status = status(model, input: input)
        let ready = model.phase == .ready
        let onlySpeed = status == nil || status == model.speed.map(speedWords)
        let fit = ready && onlySpeed ? fit(model, input: input)?.words : nil
        let progress: Double? =
            if case .downloading(let completed, let total) = model.phase, total > 0 {
                Double(completed) / Double(total)
            } else { nil }
        return Row(
            id: model.id,
            name: model.name,
            state: state,
            status: status,
            size: gigabytes(model.bytes),
            fit: fit,
            revision: String(model.revision.prefix(12)),
            revisionFull: model.revision,
            hallmark: ready ? model.hallmark : nil,
            progress: progress,
            actions: actions,
            popover: actions.contains(.useAsMain) ? popover(model, input: input) : nil,
            confirmRemove: confirmRemove(model),
            accessibilityLabel: ([model.name, state.words, status].compactMap { $0 }).joined(separator: ", ")
        )
    }

    private static func stateWords(
        _ model: LanguageModelsInput.Model, input: LanguageModelsInput
    ) -> StateWords {
        switch model.phase {
        case .ready:
            if model.main, model.resident {
                return StateWords(words: "Main model · in memory", symbol: "memorychip", attention: false)
            }
            if model.main, input.lastExit == .memoryPressure {
                return StateWords(
                    words: "On disk · unloaded to free memory · loads when needed", symbol: "internaldrive",
                    attention: false)
            }
            if model.main {
                return StateWords(words: "Main model · on disk", symbol: "internaldrive", attention: false)
            }
            if case .failed = model.quickCheck {
                return StateWords(words: "On disk", symbol: "exclamationmark.triangle.fill", attention: true)
            }
            return StateWords(words: "On disk", symbol: "internaldrive", attention: false)
        case .queued:
            return StateWords(words: "Queued", symbol: "clock", attention: false)
        case .downloading:
            return StateWords(words: "Downloading", symbol: "arrow.down.circle", attention: false)
        case .paused:
            return StateWords(words: "Paused", symbol: "pause.circle", attention: false)
        case .verifying:
            return StateWords(words: "Checking", symbol: "checkmark.shield", attention: false)
        case .integrityFailed:
            return StateWords(words: "On disk", symbol: "exclamationmark.triangle.fill", attention: true)
        case .downloadFailed, .needsDisk:
            return StateWords(words: "Not on disk", symbol: "exclamationmark.triangle.fill", attention: true)
        case .missing:
            return StateWords(
                words: "Not on disk", symbol: "exclamationmark.triangle.fill", attention: model.unavailableReason != nil
            )
        }
    }

    /// Most limiting first (D16): integrity and download facts, the quick check, an unavailable assigned model, a
    /// queued switch, a restarted service, progress words, then the speed.
    private static func status(_ model: LanguageModelsInput.Model, input: LanguageModelsInput) -> String? {
        if let unavailable = model.unavailableReason {
            let fallback = input.models.first { $0.main && $0.id != model.id }?.name
            let uses =
                fallback.map { "Halo uses \($0) until you fix it." } ?? "Halo has no language model until you fix it."
            return "Assigned model unavailable: \(unavailable). \(uses)"
        }
        switch model.phase {
        case .missing: return nil
        case .queued(let after):
            return after.map { "Queued. Starts after \($0)." } ?? "Queued."
        case .downloading(let completed, let total):
            return "Downloading \(gigabytes(completed)) of \(gigabytes(total))"
        case .paused(let completed, let total):
            return "Paused. \(gigabytes(completed)) of \(gigabytes(total)) kept."
        case .verifying:
            return checkingSHA
        case .downloadFailed(let failure, let kept, let total):
            return failureSentence(failure, kept: kept, total: total)
        case .needsDisk(let needed, let free):
            return needsDisk(needed: needed, free: free)
        case .integrityFailed:
            return "A file didn't match its SHA-256. Re-download replaces it."
        case .ready:
            break
        }
        if case .failed(let reason) = model.quickCheck {
            return quickCheckFailed(reason)
        }
        if let refusal = model.refusal {
            return "Couldn't switch to it: \(refusal)."
        }
        if let queued = input.queuedSwitch, queued.id == model.id {
            return "Switches when memory frees up: needs \(gigabytes(queued.neededBytes)), "
                + "\(gigabytes(queued.freeBytes)) free"
        }
        if model.main, !model.resident, input.lastExit == .crash {
            return "Halo's model service restarted; it loads \(model.name) again when needed."
        }
        switch model.activity {
        case .quickCheck(let seconds): return "Checking that it runs here" + about(seconds)
        case .speedCheck(let seconds): return "Measuring speed here" + about(seconds)
        case .waitsForIdle: return waitsForIdle
        case .none: break
        }
        let speed = model.speed.map(speedWords)
        guard model.answersOnly else { return speed }
        return [speed, answersOnly].compactMap { $0 }.joined(separator: " · ")
    }

    /// The installed model's line when Ask cannot change the library with it.
    public static let answersOnly = "Answers only"

    private static func actions(_ model: LanguageModelsInput.Model, input: LanguageModelsInput) -> [Action] {
        if model.unavailableReason != nil {
            switch model.phase {
            case .missing: return [.redownload]
            // Its files are on disk: the owner can open them or free the space, as for any integrity failure.
            case .integrityFailed: return [.verify, .redownload, .showInFinder, .remove]
            default: return [.verify, .redownload]
            }
        }
        switch model.phase {
        case .missing:
            return input.offerEnabled ? [.download] : []
        case .queued, .downloading:
            return [.pause, .cancel]
        case .paused, .downloadFailed:
            return [.resume, .cancel]
        case .verifying:
            return []
        case .needsDisk:
            return input.offerEnabled ? [.download] : []
        case .integrityFailed:
            return [.verify, .redownload, .showInFinder, .remove]
        case .ready:
            var actions: [Action] = [.verify, .showInFinder, .remove]
            if input.queuedSwitch?.id == model.id {
                actions.append(.cancelSwitch)
            } else if input.offerEnabled, !model.main, model.quickCheck.isFailure == false {
                actions.append(.useAsMain)
            }
            return actions
        }
    }

    private static func popover(_ model: LanguageModelsInput.Model, input: LanguageModelsInput) -> SwitchPopover {
        let title = "Use \(model.name) as the main model?"
        if case .failed(let reason) = model.quickCheck {
            return SwitchPopover(title: title, cost: quickCheckFailed(reason), switchEnabled: false)
        }
        if model.quickCheck == .notRun {
            return SwitchPopover(
                title: title,
                cost: "Halo checks it first, then switches" + about(model.quickCheckSeconds, estimate: false) + ".",
                switchEnabled: true)
        }
        guard let current = input.models.first(where: { $0.main && $0.resident }) else {
            return SwitchPopover(title: title, cost: loadsWhenNeeded, switchEnabled: true)
        }
        let cost =
            "Halo unloads \(current.name) and loads \(model.name)" + about(model.loadSeconds, estimate: true) + "."
        return SwitchPopover(title: title, cost: cost, switchEnabled: true)
    }

    private static func confirmRemove(_ model: LanguageModelsInput.Model) -> RemoveConfirmation {
        var message = "Halo deletes its \(gigabytes(model.bytes)) from this Mac."
        if model.main {
            message += model.nextMainName.map { " Halo uses \($0) as the main model." } ?? " \(noLanguageModel)"
        }
        return RemoveConfirmation(title: "Remove \(model.name)?", message: message, confirm: "Remove")
    }

    // MARK: No model yet

    private static func pick(_ input: LanguageModelsInput) -> (LanguageModelsInput.Model) -> PickRow {
        { model in
            PickRow(
                id: model.id, name: model.name, detail: "Main model · \(gigabytes(model.bytes))",
                checked: input.pickChecked,
                recommendation: input.pickChecked ? pickRecommendation : nil,
                downloadTitle: input.pickChecked
                    ? "Download \(model.name) · \(gigabytes(model.bytes))" : "Select a model",
                downloadEnabled: input.pickChecked && !input.modelDownloadsOffline)
        }
    }

    // MARK: Best for this Mac

    private static func best(
        _ input: LanguageModelsInput, byID: [String: LanguageModelsInput.Model]
    ) -> BestBlock? {
        guard input.offerEnabled, let ranking = input.ranking, case .budget = input.memory,
            let bestModel = byID[ranking.best]
        else { return nil }
        let alternatives = ranking.alternatives.compactMap { byID[$0] }
        let lead: String?
        let useAsMainID: String?
        var listed: [LanguageModelsInput.Model]
        if bestModel.main {
            lead = usingBest
            useAsMainID = nil
            listed = alternatives
        } else if bestModel.phase == .ready {
            lead = "\(bestModel.name) is the best main model for this Mac on Halo's tests."
            useAsMainID = bestModel.quickCheck.isFailure ? nil : bestModel.id
            listed = [bestModel] + alternatives
        } else {
            lead = nil
            useAsMainID = nil
            listed = [bestModel] + alternatives
        }
        let date = labDate(ranking.labRunDate, locale: input.locale)
        return BestBlock(
            lead: lead,
            useAsMainID: useAsMainID,
            rows: listed.map { bestRow($0, input: input) },
            moreLine: ranking.moreCount > 1
                ? "\(ranking.moreCount) more fit this Mac" : ranking.moreCount == 1 ? "1 more fits this Mac" : nil,
            labLine: ranking.stale ? "Lab results from \(date)." : "Tested in Halo's lab · lab run \(date)"
        )
    }

    private static func bestRow(_ model: LanguageModelsInput.Model, input: LanguageModelsInput) -> BestRow {
        var parts = [gigabytes(model.bytes)]
        if let lab = model.lab {
            parts.append("Ask \(lab.askPassed)/\(lab.askTotal) lab")
            parts.append(String(format: "notes %.2f lab", lab.notesF1))
        }
        // A model that does not fit gets no speed and no Download, only why (DESIGN.md "incompatible").
        let fit = fit(model, input: input)
        if let fit, !fit.fits {
            parts.append(fit.words)
        } else if let speed = model.speed {
            parts.append(speedWords(speed))
        }
        if let ranking = input.ranking {
            if ranking.best == model.id, ranking.slowerThanTarget { parts.append(slowerThanTarget) }
            if ranking.ties.contains(model.id) { parts.append(tied) }
        }
        let state: String? =
            switch model.phase {
            case .ready: model.main ? "Main model" : "On disk"
            case .queued: "Queued"
            case .downloading: "Downloading"
            case .paused: "Paused"
            case .verifying: "Checking"
            case .integrityFailed: "On disk"
            case .missing, .downloadFailed, .needsDisk: nil
            }
        let evidence = parts.joined(separator: " · ")
        return BestRow(
            id: model.id, name: model.name, evidence: evidence, installState: state,
            canDownload: state == nil && input.offerEnabled && !input.modelDownloadsOffline && fit?.fits != false,
            accessibilityLabel: ([model.name, evidence, state].compactMap { $0 }).joined(separator: ", "))
    }

    /// "Fits this Mac." or "Needs N GB of memory; Halo can use M GB."; nil without a budget (below 16 GiB) or the
    /// model's memory figure.
    private static func fit(
        _ model: LanguageModelsInput.Model, input: LanguageModelsInput
    ) -> (fits: Bool, words: String)? {
        guard case .budget(let budget) = input.memory, let needed = model.memoryBytes else { return nil }
        if needed <= budget { return (true, fits) }
        return (false, "Needs \(gigabytes(needed)) of memory; Halo can use \(gigabytes(budget)).")
    }

    /// The See All sheet: entries that fit first, in ranking order, then the rest in registry order.
    private static func catalogOrder(_ input: LanguageModelsInput) -> [LanguageModelsInput.Model] {
        let ranked = input.ranking.map { [$0.best] + $0.alternatives } ?? []
        let keyed = input.models.enumerated().map { index, model in
            (model, fit(model, input: input)?.fits != false, ranked.firstIndex(of: model.id) ?? ranked.count, index)
        }
        return keyed.sorted { a, b in
            if a.1 != b.1 { return a.1 }
            if a.2 != b.2 { return a.2 < b.2 }
            return a.3 < b.3
        }.map(\.0)
    }

    /// The lab run's day in the Mac's locale, abbreviated: "Dec 6, 2026" in en_US, "6 Dec 2026" in en_GB. The run
    /// is dated in UTC, so the day never shifts with the Mac's time zone.
    static func labDate(_ date: Date, locale: Locale) -> String {
        var style = Date.FormatStyle(date: .abbreviated, time: .omitted)
        style.locale = locale
        style.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        return date.formatted(style)
    }

    // MARK: Announcements (D16)

    /// What VoiceOver announces when the input changes: stage changes only, never a percentage. Nil `old` (the
    /// first render) announces nothing.
    public static func announcements(from old: LanguageModelsInput?, to new: LanguageModelsInput) -> [String] {
        guard let old else { return [] }
        let before = Dictionary(old.models.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var spoken: [String] = []
        for model in new.models {
            guard let previous = before[model.id] else { continue }
            switch (previous.phase, model.phase) {
            case (.downloading, .downloading), (.paused, .paused), (.ready, .ready), (.downloadFailed, .downloadFailed):
                break
            case (_, .downloading):
                spoken.append(downloadStarted)
            case (_, .paused):
                spoken.append(downloadPaused)
            case (.missing, .ready):
                break
            case (_, .ready):
                spoken.append("\(model.name) installed")
            case (_, .downloadFailed(let failure, _, _)):
                spoken.append("\(model.name) download failed: \(failureReason(failure))")
            default:
                break
            }
            if previous.quickCheck == .notRun {
                switch model.quickCheck {
                case .passed: spoken.append("\(model.name) passed Halo's quick check")
                case .failed(let reason): spoken.append(quickCheckFailed(reason))
                case .notRun: break
                }
            }
        }
        return spoken
    }

    // MARK: Words

    public static func gigabytes(_ bytes: Int64) -> String {
        String(format: "%.1f GB", Double(bytes) / 1_000_000_000)
    }

    public static func needsDisk(needed: Int64, free: Int64) -> String {
        "Needs \(gigabytes(needed)) of disk; \(gigabytes(free)) free."
    }

    public static func quickCheckFailed(_ reason: String) -> String {
        "Didn't pass Halo's quick check: \(reason)."
    }

    static func failureReason(_ failure: LanguageModelsInput.DownloadFailure) -> String {
        switch failure {
        case .offline: ModelDownloadCopy.offlineLine
        case .network: "Couldn't reach Hugging Face."
        case .checksum: "A file didn't match its SHA-256. Resume downloads it again."
        case .diskFull: "The disk filled up."
        }
    }

    public static func failureSentence(
        _ failure: LanguageModelsInput.DownloadFailure, kept: Int64, total: Int64
    ) -> String {
        "\(failureReason(failure)) \(gigabytes(kept)) of \(gigabytes(total)) kept."
    }

    static func speedWords(_ speed: LanguageModelsInput.Speed) -> String {
        switch speed {
        case .here(let seconds): "\(secondsText(seconds)) s per answer here"
        case .estimate(let seconds): "\(secondsText(seconds)) s per answer est."
        }
    }

    private static func secondsText(_ seconds: Double) -> String {
        seconds < 10 ? String(format: "%.1f", seconds) : String(format: "%.0f", seconds)
    }

    /// " · about N s" for progress words, ", about N s est." for the popover; empty without a basis (D14).
    private static func about(_ seconds: Double?, estimate: Bool? = nil) -> String {
        guard let seconds else { return "" }
        let whole = max(Int(seconds.rounded()), 1)
        switch estimate {
        case nil: return " · about \(whole) s"
        case true?: return ", about \(whole) s est"
        case false?: return ", about \(whole) s"
        }
    }
}

extension LanguageModelsInput.QuickCheck {
    var isFailure: Bool {
        if case .failed = self { return true }
        return false
    }
}

/// The Language models rows' actions, by model id. Defaults do nothing, for fixtures.
public struct LanguageModelsActions: Sendable {
    public var perform: @MainActor @Sendable (LanguageModelsViewState.Action, String) -> Void
    /// Switch in the popover.
    public var switchTo: @MainActor @Sendable (String) -> Void
    public var togglePick: @MainActor @Sendable () -> Void
    public var downloadPick: @MainActor @Sendable () -> Void

    public init(
        perform: @escaping @MainActor @Sendable (LanguageModelsViewState.Action, String) -> Void = { _, _ in },
        switchTo: @escaping @MainActor @Sendable (String) -> Void = { _ in },
        togglePick: @escaping @MainActor @Sendable () -> Void = {},
        downloadPick: @escaping @MainActor @Sendable () -> Void = {}
    ) {
        self.perform = perform
        self.switchTo = switchTo
        self.togglePick = togglePick
        self.downloadPick = downloadPick
    }
}
