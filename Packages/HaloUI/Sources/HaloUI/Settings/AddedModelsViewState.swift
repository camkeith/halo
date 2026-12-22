import Foundation

/// The facts the added models' rows in Settings › Models are built from (add-model-browser D7). HaloUI-local values
/// only: the app maps its own into them. `base` is the shape Halo's own rows use, so a download, a failure and a size
/// read the same for both; what differs for an added model is stated here.
public struct AddedModelsInput: Sendable, Equatable {
    /// Why the check that an added model runs here has not ended.
    public enum CheckHold: Sendable, Equatable {
        /// It starts by itself when this much memory is free.
        case memory(neededBytes: Int64, freeBytes: Int64)
        /// It ended without an answer and starts again only when asked.
        case stopped
    }

    public struct Model: Sendable, Equatable, Identifiable {
        public var base: LanguageModelsInput.Model
        /// The repository's publisher.
        public var publisher: String
        /// Its lookup tables stay on disk, so the memory figure is the most it can need (D5).
        public var memoryIsUpperBound: Bool
        public var hold: CheckHold?

        public var id: String { base.id }

        public init(
            base: LanguageModelsInput.Model, publisher: String, memoryIsUpperBound: Bool = false,
            hold: CheckHold? = nil
        ) {
            self.base = base
            self.publisher = publisher
            self.memoryIsUpperBound = memoryIsUpperBound
            self.hold = hold
        }
    }

    /// Add a Model... shows.
    public var offersAdding: Bool
    public var models: [Model]
    public var memory: LanguageModelsInput.Memory
    /// Settings › Privacy › Offline is on, so no model can download now.
    public var modelDownloadsOffline: Bool

    public init(
        offersAdding: Bool, models: [Model] = [], memory: LanguageModelsInput.Memory = .unknown,
        modelDownloadsOffline: Bool = false
    ) {
        self.offersAdding = offersAdding
        self.models = models
        self.memory = memory
        self.modelDownloadsOffline = modelDownloadsOffline
    }

    /// The rows' facts as the shared input, for `LanguageModelsViewState`'s words and announcements.
    var shared: LanguageModelsInput {
        var input = LanguageModelsInput(offerEnabled: true, memory: memory, models: models.map(\.base), pickID: nil)
        input.modelDownloadsOffline = modelDownloadsOffline
        return input
    }
}

/// The added models' rows, under Halo's own in Settings › Models. An added model always has a row, whatever its phase,
/// so a cancelled download can be started again or taken off the list (D7).
public struct AddedModelsViewState: Sendable, Equatable {
    public typealias Row = LanguageModelsViewState.Row

    public var offersAdding: Bool
    public var rows: [Row]
    /// Anything here can download, so the section shows the cartouche.
    public var showsLeavesMac: Bool
    /// The added models on this Mac for the Storage section, installed or kept from a stopped download.
    public var storageItems: [ModelsSettingsViewState.StorageItem]
    public var storedBytes: Int64

    public static let addTitle = "Add a Model…"
    /// Beside Add a Model...: an added model runs on this Mac, and nothing in Halo asks it yet (tasks 1.9, 1.14).
    public static let addLine = "Add another MLX model from Hugging Face. \(notUsedYet)"
    public static let notUsedYet = "Ask, voice commands and meeting summaries can't use added models yet."
    public static let passed = "Passed Halo's quick check"
    public static let notChecked = "Halo hasn't checked yet that it runs"
    public static let checkStopped = "Halo couldn't finish checking it. Verify Now tries again."
    public static let runs = "Runs on this Mac."
    public static let removeNote = "It leaves your list. You can add it again."

    public static func make(_ input: AddedModelsInput) -> AddedModelsViewState {
        let shared = LanguageModelsViewState.make(input.shared)
        let rows = input.models.compactMap { row($0, input: input) }
        return AddedModelsViewState(
            offersAdding: input.offersAdding,
            rows: rows,
            showsLeavesMac: rows.contains { row in
                row.actions.contains { [.download, .resume, .redownload, .pause].contains($0) }
            },
            storageItems: shared.storageItems,
            storedBytes: shared.storedBytes)
    }

    private static func row(_ model: AddedModelsInput.Model, input: AddedModelsInput) -> Row? {
        // Named as selected, the shared words give a row to a model in any phase.
        guard
            var row = LanguageModelsViewState.make(input.shared, selectedID: model.id).rows.first(where: {
                $0.id == model.id
            })
        else { return nil }
        row.actions = actions(row.actions, phase: model.base.phase)
        row.popover = nil
        row.status = (["Added by you from \(model.publisher)"] + words(model, shared: row.status)).joined(
            separator: " · ")
        row.fit =
            model.base.phase == .ready && !model.base.quickCheck.isFailure ? fit(model, memory: input.memory) : nil
        row.confirmRemove = confirmRemove(model.base)
        row.accessibilityLabel = [row.name, row.state.words, row.detail].joined(separator: ", ")
        return row
    }

    /// The shared actions without Use as Main Model, which waits for the engine to take an added model, and with
    /// Remove wherever nothing is running: it is the only way off the list.
    private static func actions(
        _ shared: [LanguageModelsViewState.Action], phase: LanguageModelsInput.Phase
    ) -> [LanguageModelsViewState.Action] {
        var actions = shared.filter { $0 != .useAsMain }
        switch phase {
        case .missing, .needsDisk:
            actions.append(.remove)
        case .downloadFailed:
            // It has left the queue, so there is nothing to cancel.
            actions = actions.filter { $0 != .cancel } + [.remove]
        case .queued, .downloading, .paused, .verifying, .ready, .integrityFailed:
            break
        }
        return actions
    }

    /// The status after "Added by you": the shared sentence for a phase, and for an installed model what its check said.
    private static func words(_ model: AddedModelsInput.Model, shared: String?) -> [String] {
        guard model.base.phase == .ready else { return [shared].compactMap { $0 } }
        if model.base.activity != .none { return [shared].compactMap { $0 } }
        switch model.base.quickCheck {
        case .failed: return [shared].compactMap { $0 }
        case .passed: return [passed] + (model.base.speed.map { [LanguageModelsViewState.speedWords($0)] } ?? [])
        case .notRun: break
        }
        switch model.hold {
        case .memory(let needed, let free)?:
            let sizes = [needed, free].map(LanguageModelsViewState.gigabytes)
            return ["Halo checks it when memory frees up: needs \(sizes[0]), \(sizes[1]) free"]
        case .stopped?: return [checkStopped]
        case nil: return [notChecked]
        }
    }

    /// The fit in words (D5). A model whose tables stay on disk has only an upper bound before its check, and its check
    /// has the last word.
    private static func fit(_ model: AddedModelsInput.Model, memory: LanguageModelsInput.Memory) -> String? {
        if model.memoryIsUpperBound, model.base.quickCheck == .passed { return runs }
        return model.base.memoryBytes.flatMap {
            fitWords(neededBytes: $0, isUpperBound: model.memoryIsUpperBound, memory: memory)
        }
    }

    /// "Fits this Mac.", or both figures when it does not; nil without a budget.
    static func fitWords(neededBytes: Int64, isUpperBound: Bool, memory: LanguageModelsInput.Memory) -> String? {
        guard case .budget(let budget) = memory else { return nil }
        if neededBytes <= budget { return LanguageModelsViewState.fits }
        let needed = LanguageModelsViewState.gigabytes(neededBytes)
        if isUpperBound { return "Needs at most \(needed) of memory." }
        return "Needs \(needed) of memory; Halo can use \(LanguageModelsViewState.gigabytes(budget))."
    }

    private static func confirmRemove(
        _ model: LanguageModelsInput.Model
    ) -> LanguageModelsViewState.RemoveConfirmation {
        let kept: Int64 =
            switch model.phase {
            case .ready, .verifying, .integrityFailed: model.bytes
            case .downloading(let completed, _), .paused(let completed, _): completed
            case .downloadFailed(_, let staged, _): staged
            case .missing, .needsDisk, .queued: model.stagedBytes
            }
        let message =
            kept > 0
            ? "Halo deletes its \(LanguageModelsViewState.gigabytes(kept)) from this Mac. \(removeNote)" : removeNote
        return .init(title: "Remove \(model.name)?", message: message, confirm: "Remove")
    }

    /// What VoiceOver announces when the rows change, in the words Halo's own rows use.
    static func announcements(from old: AddedModelsInput?, to new: AddedModelsInput?) -> [String] {
        guard let old, let new else { return [] }
        return LanguageModelsViewState.announcements(from: old.shared, to: new.shared)
    }
}

/// The models someone added as Settings › Models gets them from the app: the rows' facts, the sheet while it is open, and
/// what their buttons do.
public struct AddedModelsPane: Sendable {
    public var input: AddedModelsInput
    public var rowActions: LanguageModelsActions
    /// The Add a Model sheet's facts; nil while it is closed.
    public var sheet: AddModelInput?
    public var sheetActions: AddModelActions
    /// The row the pane scrolls to once.
    public var revealed: String?
    public var open: @MainActor @Sendable () -> Void
    public var didReveal: @MainActor @Sendable () -> Void

    public init(
        input: AddedModelsInput, rowActions: LanguageModelsActions = LanguageModelsActions(),
        sheet: AddModelInput? = nil, sheetActions: AddModelActions = AddModelActions(), revealed: String? = nil,
        open: @escaping @MainActor @Sendable () -> Void = {}, didReveal: @escaping @MainActor @Sendable () -> Void = {}
    ) {
        self.input = input
        self.rowActions = rowActions
        self.sheet = sheet
        self.sheetActions = sheetActions
        self.revealed = revealed
        self.open = open
        self.didReveal = didReveal
    }

    /// The actions of the row with that id: an added model's, or Halo's own. Remove through the wrong ones deletes the
    /// files and leaves the row.
    func actions(for id: String, own: LanguageModelsActions) -> LanguageModelsActions {
        input.models.contains { $0.id == id } ? rowActions : own
    }
}

extension ModelsSettingsViewState {
    /// The Storage section with the added models after Halo's own language models.
    func storage(
        adding language: LanguageModelsViewState?, and added: AddedModelsViewState?
    ) -> (line: String, items: [StorageItem]) {
        guard let added, !added.storageItems.isEmpty else { return storage(adding: language) }
        var all =
            language
            ?? LanguageModelsViewState.make(
                LanguageModelsInput(offerEnabled: false, memory: .unknown, models: [], pickID: nil))
        all.storageItems += added.storageItems
        all.storedBytes += added.storedBytes
        return storage(adding: all)
    }
}
