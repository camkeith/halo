import Foundation
import HaloCore
import HaloData
import HaloModels
import HaloPlatform
import HaloUI
import Observation

/// The Settings › Dictionary pane over the library (add-personalization D15, D16): maps entries, aliases and
/// candidates into `DictionarySettingsViewState` with their `TermFold.key` search keys, writes every edit as one
/// change set through `PersonalizationStore.edit`, and registers each committed set with the window's undo manager.
/// Nothing here logs a word: failures log through the store's `PersonalizationLogLine` builders.
@MainActor @Observable final class DictionaryPaneModel {
    struct Environment {
        /// The store once the library is open; nil while it is locked or not open yet.
        var store: @MainActor () -> PersonalizationStore?
        var commonWords: SpellCheckerCommonWords
        var language: @MainActor () -> DictationLanguage
        /// The word-boosting model's state, from the model store and the speech service.
        var boosting: @MainActor () -> DictionarySettingsViewState.Boosting
        var downloadBoosting: @MainActor () -> Void
        /// Stops the boosting model's download.
        var cancelBoosting: @MainActor () -> Void = {}
        /// The import file the user chose (an open panel on the Settings window), or nil.
        var chooseFile: @MainActor () async -> URL?
        var postOutcome: @MainActor (SettingsPaneOutcome) -> Void = { _ in }
        /// Undo toast for a bulk move to Trash. The closure runs the Settings window's Undo.
        var postTrashNotice:
            @MainActor (_ key: String, _ title: String, _ undo: @escaping @MainActor () -> Bool) ->
                Void = { _, _, _ in }
        var retireTrashNotice: @MainActor (String) -> Void = { _ in }
        /// Trash in the main window reads the library again.
        var reloadLibrary: @MainActor () -> Void = {}
        /// Teach Halo Your Words, or Say It with that word (add-word-calibration D2).
        var teachWords: @MainActor (String?) -> Void = { _ in }
        var now: @MainActor () -> Date = { Date() }
    }

    @ObservationIgnored private let environment: Environment
    /// The Settings window's undo manager.
    @ObservationIgnored var undoManager: UndoManager?

    private(set) var records = PersonalizationStore.DictionaryRows(entries: [], aliases: [], candidates: [])
    /// Entry id to the manual alias that is a common word (D5).
    private var commonAliases: [String: String] = [:]
    var filter: DictionarySettingsViewState.Filter = .all
    var search = ""
    /// The entry an Add or edit duplicated.
    private(set) var duplicate: DictionaryEntryRecord?
    @ObservationIgnored private var importRequest: UUID?
    private(set) var pendingImport: (summary: ImportSummary, rows: [ImportResult.Row], known: [ImportResult.Row])?
    private(set) var failure: String?
    /// The last Undo's work, so a test can wait for it.
    @ObservationIgnored private(set) var undoWork: Task<Void, Never>?
    /// Keeping an imported file's words that were all in the dictionary; tests wait on it.
    @ObservationIgnored private(set) var importWork: Task<Void, Never>?

    init(environment: Environment) {
        self.environment = environment
    }

    var state: DictionarySettingsViewState {
        let aliases = Dictionary(grouping: records.aliases, by: \.entryID)
        let rows = records.entries.map { entry in
            Self.row(entry, aliases: aliases[entry.id] ?? [], commonAlias: commonAliases[entry.id])
        }
        let suggestions = records.candidates.filter { !$0.dismissed }.map { candidate in
            DictionarySettingsViewState.Suggestion(
                id: candidate.id, wrong: candidate.wrongText, right: candidate.rightText, count: candidate.count,
                searchKeys: [TermFold.key(candidate.wrongText), TermFold.key(candidate.rightText)])
        }
        return DictionarySettingsViewState(
            rows: rows, suggestions: suggestions, filter: filter, search: search, searchKey: TermFold.key(search),
            boosting: environment.boosting(), boostingBytes: ModelRegistry.parakeetCtc110m.totalBytes,
            duplicate: duplicate.flatMap { entry in rows.first { $0.id == entry.id } },
            pendingImport: pendingImport?.summary, failure: failure,
            now: environment.now(), locked: environment.store() == nil)
    }

    var actions: DictionarySettingsActions {
        DictionarySettingsActions(
            add: { [weak self] word, aliases, open in
                await self?.add(word, aliases: aliases, editorIsOpen: open) ?? false
            },
            edit: { [weak self] id, word, aliases, open in
                await self?.edit(id, word: word, aliases: aliases, editorIsOpen: open) ?? false
            },
            setStarred: { [weak self] id, starred in Task { await self?.setStarred(id, starred) } },
            remove: { [weak self] ids in Task { await self?.remove(ids) } },
            setFilter: { [weak self] in self?.filter = $0 },
            setSearch: { [weak self] in self?.search = $0 },
            clearDuplicate: { [weak self] in self?.duplicate = nil },
            chooseImport: { [weak self] in self?.chooseImport() },
            confirmImport: { [weak self] id in self?.confirmImport(id) },
            cancelImport: { [weak self] id in self?.cancelImport(id) },
            clearLearned: { [weak self] in Task { await self?.clearLearned() } },
            deleteAll: { [weak self] in Task { await self?.deleteAll() } },
            addSuggestion: { [weak self] id in Task { await self?.addSuggestion(id) } },
            dismissSuggestion: { [weak self] id in Task { await self?.dismissSuggestion(id) } },
            downloadBoosting: { [weak self] in self?.environment.downloadBoosting() },
            cancelBoosting: { [weak self] in self?.environment.cancelBoosting() },
            dismissFailure: { [weak self] in self?.failure = nil },
            teachWords: { [weak self] in self?.environment.teachWords(nil) },
            sayIt: { [weak self] id in
                guard let self, let entry = records.entries.first(where: { $0.id == id }) else { return }
                environment.teachWords(entry.term)
            })
    }

    // MARK: Reading

    /// Reads the library again (the window became key, or an edit committed).
    func reload() async {
        guard let store = environment.store() else {
            records = PersonalizationStore.DictionaryRows(entries: [], aliases: [], candidates: [])
            return
        }
        do {
            let rows = try await store.dictionaryRows()
            commonAliases = commonAliases(rows)
            records = rows
        } catch {
            // The store logged the code; the pane keeps what it showed.
        }
    }

    /// The manual aliases whose every word is common, per entry (D5).
    private func commonAliases(_ rows: PersonalizationStore.DictionaryRows) -> [String: String] {
        let manual = rows.aliases.filter { $0.source == .manual }
        let words = manual.map { SnapPass.lookupWords($0.text) }
        var answers = CommonWords()
        let all = Array(words.reduce(into: Set<String>()) { $0.formUnion($1) })
        var start = 0
        while start < all.count {
            let end = min(all.count, start + SpellCheckerCommonWords.lookupLimit)
            answers = answers.merging(
                environment.commonWords.answers(for: all[start..<end], language: environment.language()))
            start = end
        }
        var result: [String: String] = [:]
        for (alias, words) in zip(manual, words) where !words.isEmpty && result[alias.entryID] == nil {
            if words.allSatisfy(answers.isCommon) { result[alias.entryID] = alias.text }
        }
        return result
    }

    static func row(
        _ entry: DictionaryEntryRecord, aliases: [DictionaryAliasRecord], commonAlias: String?
    ) -> DictionarySettingsViewState.Row {
        let learnedAliases = aliases.filter { $0.learnedVia != nil }.sorted { $0.lastSeenAt > $1.lastSeenAt }
        var learned: DictionarySettingsViewState.Learned?
        if let newest = learnedAliases.first {
            learned = .init(date: newest.lastSeenAt, path: newest.learnedVia.map(Self.path))
        } else if entry.source == .learned {
            learned = .init(date: entry.createdAt, path: nil)
        }
        let source: DictionarySettingsViewState.Source =
            switch entry.source {
            case .manual: .manual
            case .learned: .learned
            case .imported: .imported
            }
        return DictionarySettingsViewState.Row(
            id: entry.id, word: entry.term, aliases: aliases.map(\.text), starred: entry.starred, source: source,
            learned: learned, uses: entry.hitCount, addedAt: entry.createdAt,
            searchKeys: [entry.key] + aliases.map(\.key), commonAlias: commonAlias)
    }

    private static func path(_ via: LearnedVia) -> DictionarySettingsViewState.LearnedPath {
        switch via {
        case .correction: .correction
        case .field: .field
        case .teach: .teach
        }
    }

    // MARK: Writing

    func add(_ word: String, aliases: [String], editorIsOpen: @MainActor () -> Bool = { true }) async -> Bool {
        duplicate = nil
        return await write("added-word", editorIsOpen: editorIsOpen) {
            try await $0.addWord(term: word, aliases: aliases)
        }
    }

    func edit(_ id: String, word: String, aliases: [String], editorIsOpen: @MainActor () -> Bool = { true }) async
        -> Bool
    {
        duplicate = nil
        return await write("edited-word", editorIsOpen: editorIsOpen) {
            try await $0.editWord(id: id, term: word, aliases: aliases)
        }
    }

    func setStarred(_ id: String, _ starred: Bool) async {
        await write("starred-word") { try await $0.setStarred(id: id, starred: starred) }
    }

    func remove(_ ids: [String]) async {
        guard !ids.isEmpty else { return }
        await write("removed-word") { try await $0.removeWords(ids: ids) }
    }

    func clearLearned() async {
        await write("cleared-learned-words") { try await $0.clearLearned() }
    }

    func deleteAll() async {
        await write("deleted-all-words") { try await $0.deleteAllWords() }
    }

    func addSuggestion(_ id: String) async {
        await write("learned-words") { try await $0.addCandidateAsWord(id: id) }
    }

    /// Dismiss is not an edit (D12): the candidate stays, marked, so it is never counted again.
    func dismissSuggestion(_ id: String) async {
        await write(nil) { store in
            try await store.dismissCandidate(id: id)
            return nil
        }
    }

    // MARK: Import

    @discardableResult func chooseImport() -> Task<Void, Never> {
        let request = UUID()
        importRequest = request
        return Task {
            guard importRequest == request else { return }
            let url = await environment.chooseFile()
            guard importRequest == request else { return }
            importRequest = nil
            if let url { importFile(at: url) }
        }
    }

    /// Reads a chosen file, refusing one over the size limit before reading it (D15).
    func importFile(at url: URL) {
        importRequest = nil
        switch VocabularyImport.readFile(at: url) {
        case .success(let data): importData(data, format: VocabularyImport.Format(fileExtension: url.pathExtension))
        case .failure(let reason):
            pendingImport = nil
            environment.postOutcome(.refused(.words, reason))
        }
    }

    func importData(_ data: Data, format: VocabularyImport.Format? = nil) {
        importRequest = nil
        pendingImport = nil
        // Spellings the library already has are duplicates too, so they are not offered as new.
        let terms = Dictionary(records.entries.map { ($0.id, $0.term) }, uniquingKeysWith: { first, _ in first })
        let spellings = records.aliases.compactMap { alias in
            terms[alias.entryID].map { VocabularyImport.aliasKey(wrong: alias.text, right: $0) }
        }
        let result = VocabularyImport.parse(
            data: data, kind: .dictionary, existing: Set(records.entries.map(\.key) + spellings), format: format)
        if let refusal = result.refusal {
            environment.postOutcome(.refused(.words, refusal))
            return
        }
        let summary = Self.summary(result, kind: .words)
        guard summary.canImport else {
            environment.postOutcome(.nothingToImport(summary))
            // The owner asked for words Halo may only have learned, so a deleted dictation no longer takes them.
            if !result.known.isEmpty {
                importWork = Task { await write(nil) { try await $0.importWords([], known: result.known) } }
            }
            return
        }
        pendingImport = (summary, result.rows, result.known)
    }

    @discardableResult func confirmImport(_ id: UUID) -> Task<Void, Never>? {
        guard let pending = pendingImport, pending.summary.confirmationID == id, pending.summary.canImport
        else { return nil }
        pendingImport = nil
        return Task {
            let skipped = pending.summary.duplicates + pending.summary.tooLong + pending.summary.empty
            let wrote = await write("imported-words") {
                try await $0.importWords(pending.rows, known: pending.known)
            }
            if wrote { await environment.store()?.logImport(added: pending.rows.count, skipped: skipped) }
        }
    }

    func cancelImport(_ id: UUID) {
        guard pendingImport?.summary.confirmationID == id else { return }
        pendingImport = nil
    }

    func discardImport() {
        importRequest = nil
        pendingImport = nil
    }

    static func summary(_ result: ImportResult, kind: ImportSummary.Kind) -> ImportSummary {
        ImportSummary(
            kind: kind, adding: kind == .words ? result.newWords : result.rows.count, spellings: result.spellings,
            duplicates: result.skipped[.duplicate] ?? 0, tooLong: result.skipped[.tooLong] ?? 0,
            empty: result.skipped[.empty] ?? 0, typedShortcuts: result.skipped[.typedShortcut] ?? 0,
            overLimit: result.overLimit)
    }

    // MARK: Undo

    /// The journal's Undo of one change set (Edit › Undo in the Settings window).
    func undo(_ changeSetID: String, retiring trashNotice: String? = nil) {
        undoWork = Task {
            var undone = false
            if let store = environment.store() {
                undone = await store.undo(changeSetID)
                if !undone { environment.postOutcome(.undoFailed(.words)) }
            } else {
                failure = Self.lockedFailure
            }
            if undone, let trashNotice {
                environment.retireTrashNotice(trashNotice)
                environment.reloadLibrary()
            }
            await reload()
        }
    }

    /// Runs one write; a committed change set is registered for Undo under `messageKey` and the rows are read again.
    /// A duplicate selects the existing entry; any other failure is said in words.
    @discardableResult private func write(
        _ messageKey: String?, editorIsOpen: @MainActor () -> Bool = { false },
        _ body: @escaping @Sendable (LocalStore) async throws -> String?
    ) async -> Bool {
        guard let store = environment.store() else {
            failure = Self.lockedFailure
            return false
        }
        do {
            let id = try await store.edit(body)
            if let id, let messageKey {
                let notice = SettingsPaneOutcome.trashNotice(for: messageKey)
                PaneUndo.register(undoManager, messageKey: messageKey) { [weak self] in
                    self?.undo(id, retiring: notice?.key)
                }
                if let notice {
                    environment.postTrashNotice(notice.key, notice.title) { [weak self] in
                        guard let self, let manager = self.undoManager, manager.canUndo,
                            manager.undoActionName == (ChangeMessage.undoName(forKey: messageKey) ?? "")
                        else { return false }
                        manager.undo()
                        return true
                    }
                    environment.reloadLibrary()
                }
            }
            await reload()
            return true
        } catch {
            guard editorIsOpen() else {
                environment.postOutcome(.saveFailed(.words))
                return false
            }
            switch error {
            case StoreError.duplicate(let existing):
                let key = TermFold.key(existing)
                duplicate = records.entries.first { $0.key == key }
                if duplicate == nil {
                    await reload()
                    guard editorIsOpen() else {
                        environment.postOutcome(.saveFailed(.words))
                        return false
                    }
                    duplicate = records.entries.first { $0.key == key }
                }
            case StoreError.invalidText:
                failure = Self.tooLongFailure
            default: failure = Self.writeFailure
            }
            return false
        }
    }

    static let lockedFailure = "Your library isn't open, so Halo can't change your dictionary right now."
    static let tooLongFailure = "A word needs a letter or digit and can be up to 60 characters."
    static let writeFailure = "Halo couldn't save that change. Your dictionary is as it was."
    static let undoFailure = "Halo couldn't undo that change. Your dictionary is as it was."

    // MARK: Boosting

    /// The footer's reason for a failed download.
    static func downloadFailure(_ failure: ModelStoreFailure) -> DictionarySettingsViewState.DownloadFailure {
        switch failure {
        case .offline: .offline
        case .download: .network
        case .insufficientSpace: .space
        case .fileSystem: .fileSystem
        case .integrity: .integrity
        }
    }

    /// The footer's state from the model store's readiness and the speech service's boosting state.
    static func boosting(
        readiness: ModelReadiness?, service: SpeechEngineState?
    ) -> DictionarySettingsViewState.Boosting {
        switch readiness {
        case .downloading(let completed, let total):
            let percent = total > 0 ? Int(Double(completed) / Double(total) * 100) : 0
            return .downloading(percent: min(max(percent, 0), 99))
        case .queued:
            return .downloading(percent: 0)
        case .verifying:
            return .checking
        case .failed(let failure):
            return .downloadFailed(Self.downloadFailure(failure))
        // A paused download keeps its bytes; Download resumes it (add-llm-service D12).
        case .missing, .paused, nil:
            return .missing
        case .ready:
            switch service {
            case .ready: return .ready
            case .failed: return .serviceFailed
            case .loading, .notInstalled, nil: return .starting
            }
        }
    }
}
