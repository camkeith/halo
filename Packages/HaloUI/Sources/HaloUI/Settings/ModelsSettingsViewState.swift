import Foundation

/// What the Settings Models pane shows for the speech and cleanup models. Language models are
/// `LanguageModelsViewState`'s; search and the leaderboard are later changes' rows and are not represented here.
public struct ModelsSettingsViewState: Sendable, Equatable {
    public enum SpeechChoice: String, Sendable, Equatable, CaseIterable, Identifiable {
        case automatic, ultra, parakeetV2, appleSpeech

        public var id: String { rawValue }

        public var title: String {
            switch self {
            case .automatic: "Automatic"
            case .ultra: "Parakeet Ultra"
            case .parakeetV2: "Parakeet TDT v2"
            case .appleSpeech: "Apple Speech"
            }
        }
    }

    public struct Row: Sendable, Equatable, Identifiable {
        public var id: String
        public var name: String
        public var role: String
        public var fit: String
        public var status: String
        public var size: String
        public var revision: String
        /// The full revision, for accessibility. `revision` is the short form on the row.
        public var revisionFull: String
        /// Present only after the file's SHA-256 has been checked.
        public var hallmark: String?
        public var inUse: Bool
        /// Download, Resume or Re-download. Nil while a download or check is running.
        public var downloadTitle: String?
        public var verifyTitle: String?
        public var showInFinder: Bool
        public var removeTitle: String?
        public var removeEnabled: Bool
        public var removeReason: String?
        public var confirmRemove: String
        /// Set when Download replaces a copy already on this Mac.
        public var confirmDownload: String?
        /// A not-yet-downloaded model. The row is a checkbox and has no download button of its own.
        public var showsCheckbox: Bool
        public var checked: Bool
        /// Role and size for a checkbox row.
        public var checkDetail: String
        /// "0.07 s on this Mac" after "Ready" once the model passed its check with a measured time
        /// (add-model-self-test D8).
        public var measured: String?
        /// The help tag of a passed check with a measured time.
        public var help: String?
        /// When the row draws the check track: its own check, or its fallback's while that runs.
        public var checking: Date?
        /// "Check Again" after a failed check; the row then reads the failure sentence in `status`.
        public var checkAgainTitle: String?
        /// The fallback button after a failed speech check, while no fallback check runs. Never on a cleanup row.
        public var fallbackTitle: String?
        /// What a checkbox row adds under its name: a failed or paused download, or a disk that is too full.
        public var checkNote: String?

        public var inUseText: String { "In use" }
    }

    public struct StorageItem: Sendable, Equatable, Identifiable {
        public var id: String
        public var name: String
        public var size: String
        /// Set when the item is a stopped download whose kept bytes Discard deletes; the confirmation's message.
        public var discardMessage: String?
    }

    public static let discardTitle = "Discard"
    public static let discardQuestion = "Discard this download?"

    public var macLine: String
    public var speechChoice: SpeechChoice

    /// The word-boosting model's row (add-personalization D16). It is never part of "Recommended for this Mac.", so
    /// its checkbox row starts unchecked; the Dictionary pane's Download is its main path.
    public static let boostingName = "Word boosting (Parakeet CTC 110M)"
    public static let boostingRole = "Dictionary words"
    public var speechLine: String
    public var appleLine: String
    public var speechRows: [Row]
    public var cleanupRows: [Row]
    /// The model that finds text by meaning (add-context-retrieval D8). Never part of "Recommended for this Mac.".
    public var searchRows: [Row]
    /// How far the library's index is, once that model is ready.
    public var searchLine: String
    /// Bytes the speech and cleanup models keep on this Mac, installed or staged.
    public var storedBytes: Int64
    public var freeBytes: Int64
    public var storageItems: [StorageItem]
    /// "Recommended for this Mac." while the not-yet-downloaded checks match the tier. Nil after a change.
    public var recommendationLine: String?
    /// The one button under the list. Nil when every model is already installed.
    public var downloadTitle: String?
    /// False while Offline, with nothing checked, or when the checked models do not fit the free disk.
    public var downloadEnabled: Bool
    /// Why the button cannot download: Offline, or the disk the checked models need.
    public var downloadNotice: String?

    public static let speechTitle = "Speech"
    public static let cleanupTitle = "Cleanup"
    public static let searchTitle = "Search"
    public static let searchRole = "Search by meaning"
    public static let searchMissingLine =
        "Finds notes, meetings and dictations that mean the same in other words. Without it, search matches words."
    public static let storageTitle = "Storage"
    /// The one cartouche wording for the whole pane (add-llm-service D12).
    public static let leavesMac = "Downloads leave this Mac: huggingface.co and its download network."
    public static let choiceTitle = "Dictation engine"

    public init(
        macLine: String, speechChoice: SpeechChoice, speechLine: String, appleLine: String, speechRows: [Row],
        cleanupRows: [Row], searchRows: [Row] = [], searchLine: String = "", storedBytes: Int64, freeBytes: Int64,
        storageItems: [StorageItem],
        recommendationLine: String?, downloadTitle: String?, downloadEnabled: Bool, downloadNotice: String? = nil
    ) {
        self.macLine = macLine
        self.speechChoice = speechChoice
        self.speechLine = speechLine
        self.appleLine = appleLine
        self.speechRows = speechRows
        self.cleanupRows = cleanupRows
        self.searchRows = searchRows
        self.searchLine = searchLine
        self.storedBytes = storedBytes
        self.freeBytes = freeBytes
        self.storageItems = storageItems
        self.recommendationLine = recommendationLine
        self.downloadTitle = downloadTitle
        self.downloadEnabled = downloadEnabled
        self.downloadNotice = downloadNotice
    }

    /// The section the download button belongs to: the last one with a box to tick, so it stands right below the boxes.
    public var downloadSection: ModelsSettingsInput.Kind? {
        let sections: [(ModelsSettingsInput.Kind, [Row])] = [
            (.speech, speechRows), (.cleanup, cleanupRows), (.search, searchRows),
        ]
        return sections.last { $0.1.contains(where: \.showsCheckbox) }?.0
    }

    /// The speech and cleanup models' storage line alone.
    public var storageLine: String { storage(adding: nil).line }

    /// The Storage section: every model Halo keeps on this Mac, the language models after the speech and cleanup
    /// models, and one line with their total and the free disk.
    public func storage(adding language: LanguageModelsViewState?) -> (line: String, items: [StorageItem]) {
        let stored = storedBytes + (language?.storedBytes ?? 0)
        let line = "Models on this Mac: \(ByteWords.gigabytes(stored)). \(ByteWords.gigabytes(freeBytes)) free."
        return (line, storageItems + (language?.storageItems ?? []))
    }
}

/// The facts the Models pane is built from. The App fills them from the registry, the store and the speech status.
public struct ModelsSettingsInput: Sendable, Equatable {
    public enum Kind: Sendable, Equatable { case speech, cleanup, search }

    public enum Phase: Sendable, Equatable {
        case missing
        case partial(stagedBytes: Int64)
        case downloading(completed: Int64, total: Int64)
        case verifying
        case ready
        case failed(String)
    }

    /// A ready model's check on this Mac (add-model-self-test D8). `none` before the first check is known.
    public enum Check: Sendable, Equatable {
        case none, queued
        case checking(since: Date)
        /// The measured seconds; nil when the check passed without a time.
        case passed(seconds: Double?)
        /// The D8 sentence, the D9 fallback button's title, and when the fallback's own check began, while it runs.
        case failed(String, fallbackTitle: String?, fallbackChecking: Date?)
    }

    public struct Model: Sendable, Equatable, Identifiable {
        public var id: String
        public var name: String
        public var kind: Kind
        public var role: String
        public var bytes: Int64
        public var revision: String
        public var hallmark: String
        /// When set, Remove stays off and this sentence says why.
        public var requiredReason: String?
        public var inUse: Bool
        public var phase: Phase
        /// The checklist default for this Mac. Ignored once the model is installed.
        public var recommended: Bool
        /// The persisted checklist value. Ignored once the model is installed.
        public var checked: Bool
        /// Read only while `phase` is `.ready`.
        public var check: Check

        public init(
            id: String, name: String, kind: Kind, role: String, bytes: Int64, revision: String, hallmark: String,
            requiredReason: String?, inUse: Bool, phase: Phase, recommended: Bool = false, checked: Bool = true,
            check: Check = .none
        ) {
            self.id = id
            self.name = name
            self.kind = kind
            self.role = role
            self.bytes = bytes
            self.revision = revision
            self.hallmark = hallmark
            self.requiredReason = requiredReason
            self.inUse = inUse
            self.phase = phase
            self.recommended = recommended
            self.checked = checked
            self.check = check
        }
    }

    public var chip: String
    public var memoryBytes: UInt64
    public var freeBytes: Int64
    public var choice: ModelsSettingsViewState.SpeechChoice
    /// True when the pinned engine is the one that will run. Ignored for Automatic.
    public var pinApplied: Bool
    public var languageName: String
    public var languageIsEnglish: Bool
    /// The engine name the routing table chose, or nil when nothing can serve the language.
    public var routedName: String?
    /// With Automatic, the engine the routing table would have used, when English goes around it because it
    /// didn't pass its check (add-model-self-test D9).
    public var routedAroundName: String?
    public var appleLanguageNames: [String]
    public var models: [Model]
    /// False when `hw.memsize` could not be read.
    public var memoryKnown: Bool
    public var modelDownloadsOffline: Bool
    /// The library index's state, shown once the search model is ready.
    public var searchIndex: SearchIndexStatus?

    public init(
        chip: String, memoryBytes: UInt64, freeBytes: Int64, choice: ModelsSettingsViewState.SpeechChoice,
        pinApplied: Bool, languageName: String, languageIsEnglish: Bool, routedName: String?,
        appleLanguageNames: [String], models: [Model], memoryKnown: Bool = true, modelDownloadsOffline: Bool = false,
        routedAroundName: String? = nil, searchIndex: SearchIndexStatus? = nil
    ) {
        self.chip = chip
        self.memoryBytes = memoryBytes
        self.freeBytes = freeBytes
        self.choice = choice
        self.pinApplied = pinApplied
        self.languageName = languageName
        self.languageIsEnglish = languageIsEnglish
        self.routedName = routedName
        self.appleLanguageNames = appleLanguageNames
        self.models = models
        self.memoryKnown = memoryKnown
        self.modelDownloadsOffline = modelDownloadsOffline
        self.routedAroundName = routedAroundName
        self.searchIndex = searchIndex
    }
}

/// How much of the library search by meaning covers, and why it is not adding more now.
public struct SearchIndexStatus: Sendable, Equatable {
    public enum Pause: String, Sendable, Equatable { case battery, lowPower, meeting, inUse }

    public var indexed: Int
    public var total: Int
    public var pause: Pause?

    public init(indexed: Int, total: Int, pause: Pause? = nil) {
        self.indexed = indexed
        self.total = total
        self.pause = pause
    }

    public var line: String {
        guard indexed < total else { return "Search by meaning covers your whole library." }
        let percent = indexed * 100 / total
        let state =
            switch pause {
            case nil: "Reading your library on this Mac."
            case .battery: "Paused on battery."
            case .lowPower: "Paused in Low Power Mode."
            case .meeting: "Paused while a meeting records."
            case .inUse: "Continues when you're not using this Mac."
            }
        return "\(state) \(percent)% done."
    }
}

extension ModelsSettingsViewState {
    public static func make(_ input: ModelsSettingsInput) -> ModelsSettingsViewState {
        let rows = input.models.map { row($0, freeBytes: input.freeBytes) }
        let stored = rows.reduce(Int64(0)) { $0 + storedBytes($1, in: input) }
        let boxes = rows.filter(\.showsCheckbox)
        let chosen = boxes.filter(\.checked)
        let checkedIDs = Set(chosen.map(\.id))
        let recommendedIDs = Set(
            input.models.filter { model in model.recommended && boxes.contains { $0.id == model.id } }.map(\.id))
        // The line speaks for the checklist, so it needs a recommended row to stand over.
        let matches = !recommendedIDs.isEmpty && checkedIDs == recommendedIDs
        let needed = chosen.reduce(Int64(0)) { total, row in
            total + (input.models.first { $0.id == row.id }.map(remainingBytes) ?? 0)
        }
        let fits = needed <= input.freeBytes
        return ModelsSettingsViewState(
            macLine: "\(input.chip) · \(ByteWords.memory(input.memoryBytes)) memory · "
                + "\(ByteWords.gigabytes(input.freeBytes)) free",
            speechChoice: input.choice,
            speechLine: speechLine(input),
            appleLine: appleLine(input.appleLanguageNames),
            speechRows: rows.filter { kind($0.id, in: input) == .speech },
            cleanupRows: rows.filter { kind($0.id, in: input) == .cleanup },
            searchRows: rows.filter { kind($0.id, in: input) == .search },
            searchLine: input.models.contains { $0.kind == .search && $0.phase == .ready }
                ? input.searchIndex?.line ?? "" : searchMissingLine,
            storedBytes: stored,
            freeBytes: input.freeBytes,
            storageItems: input.models.map { item($0) },
            recommendationLine: matches
                ? (input.memoryKnown ? ModelDownloadCopy.recommendationLine : ModelDownloadCopy.unavailableLine) : nil,
            downloadTitle: boxes.isEmpty
                ? nil : ModelDownloadCopy.title(count: chosen.count, bytes: chosenBytes(chosen, in: input)),
            downloadEnabled: !input.modelDownloadsOffline && !chosen.isEmpty && fits,
            downloadNotice: boxes.isEmpty
                ? nil
                : input.modelDownloadsOffline
                    ? ModelDownloadCopy.offlineLine : fits ? nil : needsDisk(needed, free: input.freeBytes)
        )
    }

    /// The bytes a download of `model` still has to fetch.
    private static func remainingBytes(_ model: ModelsSettingsInput.Model) -> Int64 {
        if case .partial(let staged) = model.phase { return max(model.bytes - staged, 0) }
        return model.bytes
    }

    private static func needsDisk(_ bytes: Int64, free: Int64) -> String {
        "Needs \(ByteWords.gigabytes(bytes)) of disk; \(ByteWords.gigabytes(free)) free."
    }

    private static func chosenBytes(_ rows: [Row], in input: ModelsSettingsInput) -> Int64 {
        rows.reduce(0) { total, row in
            total + (input.models.first { $0.id == row.id }?.bytes ?? 0)
        }
    }

    /// Decimal gigabytes for totals and disk figures (1 GB = 1,000,000,000 bytes), and marketed memory. One model's
    /// size is `ModelDownloadCopy.size`, as onboarding shows it.
    public enum ByteWords {
        public static func gigabytes(_ bytes: Int64) -> String {
            let value = Double(bytes) / 1_000_000_000
            if abs(value) >= 10 { return String(format: "%.0f GB", value) }
            return String(format: "%.1f GB", value)
        }

        /// About This Mac's memory figure: physical bytes rounded to the nearest gibibyte, labelled GB.
        public static func memory(_ bytes: UInt64) -> String {
            let gibibytes = Double(bytes) / 1_073_741_824
            return "\(Int(gibibytes.rounded())) GB"
        }
    }

    private static func speechLine(_ input: ModelsSettingsInput) -> String {
        let language = input.languageName
        guard let routed = input.routedName else {
            if input.choice == .automatic {
                return "Nothing on this Mac can transcribe \(language) yet."
            }
            return "\(input.choice.title) isn't available for \(language), and nothing else can transcribe it yet."
        }
        if input.choice == .automatic {
            if let around = input.routedAroundName {
                return "Automatic. \(language) uses \(routed) because \(around) didn't pass its check."
            }
            return "Automatic. \(language) uses \(routed)."
        }
        if input.choice == .parakeetV2, !input.languageIsEnglish {
            return "Parakeet TDT v2 covers English only. \(language) uses \(routed)."
        }
        if input.pinApplied {
            return "\(routed) is in use for \(language)."
        }
        return "\(input.choice.title) isn't available for \(language). \(language) uses \(routed)."
    }

    private static func appleLine(_ names: [String]) -> String {
        guard !names.isEmpty else { return "Apple Speech has no language installed on this Mac." }
        return "Apple Speech on this Mac: \(names.joined(separator: ", "))."
    }

    private static func row(_ model: ModelsSettingsInput.Model, freeBytes: Int64) -> Row {
        let ready = model.phase == .ready
        let running = isRunning(model.phase)
        let checkbox = showsCheckbox(model.phase)
        let downloadTitle = checkbox ? nil : downloadTitle(model.phase)
        // A model Halo cannot do without has no Remove or Discard button at all, only the sentence that says why.
        let removeTitle: String? =
            switch model.phase {
            case _ where model.requiredReason != nil: nil
            case .partial: discardTitle
            case .ready, .failed: "Remove"
            case .missing, .downloading, .verifying: nil
            }
        return Row(
            id: model.id,
            name: model.name,
            role: model.role,
            fit: fit(model, freeBytes: freeBytes),
            status: status(model),
            size: ModelDownloadCopy.size(model.bytes),
            revision: String(model.revision.prefix(12)),
            revisionFull: model.revision,
            hallmark: ready ? model.hallmark : nil,
            inUse: model.inUse && ready,
            downloadTitle: running ? nil : downloadTitle,
            verifyTitle: ready || isFailed(model.phase) ? "Verify Now" : nil,
            showInFinder: ready,
            removeTitle: removeTitle,
            removeEnabled: model.requiredReason == nil,
            removeReason: model.requiredReason,
            confirmRemove: confirmRemove(model),
            confirmDownload: downloadTitle == "Re-download" ? confirmDownload(model) : nil,
            showsCheckbox: showsCheckbox(model.phase),
            checked: model.checked,
            checkDetail: "\(model.role) · \(ModelDownloadCopy.size(model.bytes))",
            measured: ready ? passedSeconds(model.check).map { "\(ModelCheckCopy.seconds($0)) on this Mac" } : nil,
            help: ready
                ? passedSeconds(model.check).map {
                    ModelCheckCopy.passedHelp(seconds: $0, cleanup: model.kind == .cleanup)
                } : nil,
            checking: ready ? checking(model.check) : nil,
            checkAgainTitle: ready && isCheckFailed(model.check) ? ModelCheckCopy.checkAgainTitle : nil,
            fallbackTitle: ready && model.kind == .speech ? fallbackTitle(model.check) : nil,
            checkNote: checkbox ? checkNote(model, freeBytes: freeBytes) : nil
        )
    }

    private static func passedSeconds(_ check: ModelsSettingsInput.Check) -> Double? {
        guard case .passed(let seconds?) = check else { return nil }
        return seconds
    }

    private static func checking(_ check: ModelsSettingsInput.Check) -> Date? {
        switch check {
        case .checking(let since): since
        case .failed(_, _, let fallback?): fallback
        default: nil
        }
    }

    private static func isCheckFailed(_ check: ModelsSettingsInput.Check) -> Bool {
        if case .failed = check { return true }
        return false
    }

    private static func fallbackTitle(_ check: ModelsSettingsInput.Check) -> String? {
        guard case .failed(_, let title?, nil) = check else { return nil }
        return title
    }

    /// A paused or failed download states what happened, and a model the disk cannot hold says how much it needs.
    private static func checkNote(_ model: ModelsSettingsInput.Model, freeBytes: Int64) -> String? {
        let lines = [
            model.phase == .missing ? nil : status(model),
            diskShortfall(model, freeBytes: freeBytes),
        ].compactMap { $0 }
        return lines.isEmpty ? nil : lines.joined(separator: " ")
    }

    private static func fit(_ model: ModelsSettingsInput.Model, freeBytes: Int64) -> String {
        if let shortfall = diskShortfall(model, freeBytes: freeBytes) { return shortfall }
        switch model.kind {
        case .speech: return "Fits this Mac. It runs on this Mac's processors."
        case .cleanup: return "Fits this Mac. Cleans up English dictation."
        case .search: return "Fits this Mac. Reads your library when the Mac is plugged in and idle."
        }
    }

    private static func diskShortfall(_ model: ModelsSettingsInput.Model, freeBytes: Int64) -> String? {
        switch model.phase {
        case .missing where freeBytes < model.bytes:
            return needsDisk(model.bytes, free: freeBytes)
        case .partial(let staged) where freeBytes < model.bytes - staged:
            let rest = model.bytes - staged
            return "Needs \(ByteWords.gigabytes(rest)) more disk; \(ByteWords.gigabytes(freeBytes)) free."
        default:
            return nil
        }
    }

    private static func status(_ model: ModelsSettingsInput.Model) -> String {
        switch model.phase {
        case .missing: "Not downloaded"
        case .partial(let staged):
            "Paused. \(ModelDownloadCopy.size(staged)) of \(ModelDownloadCopy.size(model.bytes)) kept."
        case .downloading(let completed, let total):
            "Downloading \(ModelDownloadCopy.size(completed)) of \(ModelDownloadCopy.size(total))"
        case .verifying: "Checking the SHA-256"
        case .ready:
            switch model.check {
            case .none, .passed: "Ready"
            case .queued: ModelCheckCopy.waiting
            case .checking: ModelCheckCopy.checking
            case .failed(let sentence, _, _): sentence
            }
        case .failed(let text): text
        }
    }

    private static func downloadTitle(_ phase: ModelsSettingsInput.Phase) -> String? {
        switch phase {
        case .missing: "Download"
        case .partial: "Resume"
        case .ready, .failed: "Re-download"
        case .downloading, .verifying: nil
        }
    }

    private static func showsCheckbox(_ phase: ModelsSettingsInput.Phase) -> Bool {
        switch phase {
        case .missing, .partial, .failed: true
        case .downloading, .verifying, .ready: false
        }
    }

    private static func isRunning(_ phase: ModelsSettingsInput.Phase) -> Bool {
        switch phase {
        case .downloading, .verifying: true
        case .missing, .partial, .ready, .failed: false
        }
    }

    private static func isFailed(_ phase: ModelsSettingsInput.Phase) -> Bool {
        if case .failed = phase { return true }
        return false
    }

    private static func confirmRemove(_ model: ModelsSettingsInput.Model) -> String {
        if case .partial = model.phase {
            return "Discard the partial download of \(model.name)?"
        }
        return "Remove \(model.name)? \(model.role) will no longer use this copy."
    }

    private static func confirmDownload(_ model: ModelsSettingsInput.Model) -> String {
        "Re-download replaces the copy of \(model.name) on this Mac. The download leaves this Mac: huggingface.co and its download network."
    }

    private static func item(_ model: ModelsSettingsInput.Model) -> StorageItem {
        let size =
            switch model.phase {
            case .ready: ModelDownloadCopy.size(model.bytes)
            case .partial(let staged): "\(ModelDownloadCopy.size(staged)) kept"
            case .downloading(let completed, _): "\(ModelDownloadCopy.size(completed)) downloading"
            case .missing, .verifying, .failed: "Not on disk"
            }
        return StorageItem(id: model.id, name: model.name, size: size)
    }

    private static func storedBytes(_ row: Row, in input: ModelsSettingsInput) -> Int64 {
        guard let model = input.models.first(where: { $0.id == row.id }) else { return 0 }
        switch model.phase {
        case .ready: return model.bytes
        case .partial(let staged): return staged
        case .downloading(let completed, _): return completed
        case .missing, .verifying, .failed: return 0
        }
    }

    private static func kind(_ id: String, in input: ModelsSettingsInput) -> ModelsSettingsInput.Kind? {
        input.models.first { $0.id == id }?.kind
    }
}

/// The Models pane's actions. Defaults do nothing, for fixtures.
public struct ModelsSettingsActions: Sendable {
    public var setChoice: @MainActor @Sendable (ModelsSettingsViewState.SpeechChoice) -> Void
    public var download: @MainActor @Sendable (String) -> Void
    public var verify: @MainActor @Sendable (String) -> Void
    public var showInFinder: @MainActor @Sendable (String) -> Void
    public var remove: @MainActor @Sendable (String) -> Void
    public var toggle: @MainActor @Sendable (String) -> Void
    public var downloadSelected: @MainActor @Sendable () -> Void
    /// Check Again after a failed check (add-model-self-test D8).
    public var checkAgain: @MainActor @Sendable (String) -> Void
    /// The fallback button of the failed speech model with this id (add-model-self-test D9).
    public var useFallback: @MainActor @Sendable (String) -> Void

    public init(
        setChoice: @escaping @MainActor @Sendable (ModelsSettingsViewState.SpeechChoice) -> Void = { _ in },
        download: @escaping @MainActor @Sendable (String) -> Void = { _ in },
        verify: @escaping @MainActor @Sendable (String) -> Void = { _ in },
        showInFinder: @escaping @MainActor @Sendable (String) -> Void = { _ in },
        remove: @escaping @MainActor @Sendable (String) -> Void = { _ in },
        toggle: @escaping @MainActor @Sendable (String) -> Void = { _ in },
        downloadSelected: @escaping @MainActor @Sendable () -> Void = {},
        checkAgain: @escaping @MainActor @Sendable (String) -> Void = { _ in },
        useFallback: @escaping @MainActor @Sendable (String) -> Void = { _ in }
    ) {
        self.setChoice = setChoice
        self.download = download
        self.verify = verify
        self.showInFinder = showInFinder
        self.remove = remove
        self.toggle = toggle
        self.downloadSelected = downloadSelected
        self.checkAgain = checkAgain
        self.useFallback = useFallback
    }
}
