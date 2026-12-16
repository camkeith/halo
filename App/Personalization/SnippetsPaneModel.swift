import Foundation
import HaloCore
import HaloData
import HaloUI
import Observation

/// The Settings › Snippets pane over the library (add-personalization D14 to D16): maps snippets into
/// `SnippetsSettingsViewState`, gives the edit sheet `SnippetFold.key` (the store's own key, so the sheet's duplicate
/// check and the unique index agree) and a `SnippetExpander` preview, writes each edit as one change set and
/// registers it with the window's undo manager.
@MainActor @Observable final class SnippetsPaneModel {
    struct Environment {
        var store: @MainActor () -> PersonalizationStore?
        /// The import file the user chose, or nil.
        var chooseFile: @MainActor () async -> URL?
        var postOutcome: @MainActor (SettingsPaneOutcome) -> Void = { _ in }
        var postTrashNotice:
            @MainActor (_ key: String, _ title: String, _ undo: @escaping @MainActor () -> Bool) ->
                Void = { _, _, _ in }
        var retireTrashNotice: @MainActor (String) -> Void = { _ in }
        var reloadLibrary: @MainActor () -> Void = {}
        var now: @MainActor () -> Date = { Date() }
    }

    /// What the preview writes for `{clipboard}`: the sheet never reads the clipboard.
    nonisolated static let clipboardPreview = "(your clipboard)"

    @ObservationIgnored private let environment: Environment
    @ObservationIgnored var undoManager: UndoManager?

    private(set) var snippets: [SnippetRecord] = []
    var search = ""
    @ObservationIgnored private var importRequest: UUID?
    private(set) var pendingImport: (summary: ImportSummary, rows: [ImportResult.Row])?
    private(set) var failure: String?
    @ObservationIgnored private(set) var undoWork: Task<Void, Never>?

    init(environment: Environment) {
        self.environment = environment
    }

    var state: SnippetsSettingsViewState {
        SnippetsSettingsViewState(
            rows: snippets.map {
                SnippetsSettingsViewState.Row(
                    id: $0.id, trigger: $0.trigger, expansion: $0.expansion, uses: $0.useCount,
                    searchKeys: [$0.key, SnippetFold.key($0.expansion)])
            },
            search: search, searchKey: SnippetFold.key(search), pendingImport: pendingImport?.summary,
            failure: failure, locked: environment.store() == nil)
    }

    var actions: SnippetsSettingsActions {
        SnippetsSettingsActions(
            setSearch: { [weak self] in self?.search = $0 },
            editor: { [weak self] id in
                self?.editor(id) ?? SnippetEditorState(triggerKey: SnippetFold.key, preview: { $0 })
            },
            save: { [weak self] editor, open in await self?.save(editor, editorIsOpen: open) ?? false },
            remove: { [weak self] ids in Task { await self?.remove(ids) } },
            chooseImport: { [weak self] in self?.chooseImport() },
            confirmImport: { [weak self] id in self?.confirmImport(id) },
            cancelImport: { [weak self] id in self?.cancelImport(id) },
            dismissFailure: { [weak self] in self?.failure = nil })
    }

    /// The sheet for a new snippet, or for the snippet `id`.
    func editor(_ id: String?) -> SnippetEditorState {
        let snippet = id.flatMap { id in snippets.first { $0.id == id } }
        let date = environment.now()
        return SnippetEditorState(
            id: snippet?.id, trigger: snippet?.trigger ?? "", expansion: snippet?.expansion ?? "",
            takenKeys: Set(snippets.filter { $0.id != snippet?.id }.map(\.key)), triggerKey: SnippetFold.key,
            preview: { Self.preview($0, date: date) })
    }

    /// The expansion as it would be typed at `date`, with `{clipboard}` named rather than read.
    nonisolated static func preview(_ expansion: String, date: Date, locale: Locale = .current) -> String {
        SnippetExpander.render(
            expansion, variables: SnippetVariables(date: date, clipboard: clipboardPreview, locale: locale)
        ).text
    }

    func reload() async {
        guard let store = environment.store() else {
            snippets = []
            return
        }
        if let rows = try? await store.snippetRows() { snippets = rows }
    }

    // MARK: Writing

    func save(_ editor: SnippetEditorState, editorIsOpen: @MainActor () -> Bool = { true }) async -> Bool {
        let trigger = editor.trigger.trimmingCharacters(in: .whitespacesAndNewlines)
        if let id = editor.id {
            return await write("edited-snippet", editorIsOpen: editorIsOpen) {
                try await $0.editSnippet(id: id, trigger: trigger, expansion: editor.expansion)
            }
        }
        return await write("added-snippet", editorIsOpen: editorIsOpen) {
            try await $0.addSnippet(trigger: trigger, expansion: editor.expansion)
        }
    }

    func remove(_ ids: [String]) async {
        guard !ids.isEmpty else { return }
        let key = ids.count > 1 ? "trashed-snippets" : "removed-snippet"
        await write(key) { try await $0.removeSnippets(ids: ids) }
    }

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

    func importFile(at url: URL) {
        importRequest = nil
        switch VocabularyImport.readFile(at: url) {
        case .success(let data): importData(data, format: VocabularyImport.Format(fileExtension: url.pathExtension))
        case .failure(let reason):
            pendingImport = nil
            environment.postOutcome(.refused(.snippets, reason))
        }
    }

    func importData(_ data: Data, format: VocabularyImport.Format? = nil) {
        importRequest = nil
        pendingImport = nil
        let result = VocabularyImport.parse(
            data: data, kind: .snippets, existing: Set(snippets.map(\.key)), format: format)
        if let refusal = result.refusal {
            environment.postOutcome(.refused(.snippets, refusal))
            return
        }
        let summary = DictionaryPaneModel.summary(result, kind: .snippets)
        guard summary.canImport else {
            environment.postOutcome(.nothingToImport(summary))
            return
        }
        pendingImport = (summary, result.rows)
    }

    @discardableResult func confirmImport(_ id: UUID) -> Task<Void, Never>? {
        guard let pending = pendingImport, pending.summary.confirmationID == id, pending.summary.canImport
        else { return nil }
        pendingImport = nil
        return Task {
            let skipped =
                pending.summary.duplicates + pending.summary.tooLong + pending.summary.empty
                + pending.summary.typedShortcuts
            let wrote = await write("imported-snippets") { try await $0.importSnippets(pending.rows) }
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

    func undo(_ changeSetID: String, retiring trashNotice: String? = nil) {
        undoWork = Task {
            var undone = false
            if let store = environment.store() {
                undone = await store.undo(changeSetID)
                if !undone { environment.postOutcome(.undoFailed(.snippets)) }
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

    @discardableResult private func write(
        _ messageKey: String, editorIsOpen: @MainActor () -> Bool = { false },
        _ body: @escaping @Sendable (LocalStore) async throws -> String?
    ) async -> Bool {
        guard let store = environment.store() else {
            failure = Self.lockedFailure
            return false
        }
        do {
            if let id = try await store.edit(body) {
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
                environment.postOutcome(.saveFailed(.snippets))
                return false
            }
            switch error {
            case StoreError.duplicate:
                failure = SnippetEditorState.duplicateMessage
            case StoreError.invalidText:
                failure = Self.invalidFailure
            default: failure = Self.writeFailure
            }
            return false
        }
    }

    static let lockedFailure = "Your library isn't open, so Halo can't change your snippets right now."
    static let invalidFailure = "A snippet needs a trigger of up to 60 characters and up to 4,000 characters of text."
    static let writeFailure = "Halo couldn't save that change. Your snippets are as they were."
    static let undoFailure = "Halo couldn't undo that change. Your snippets are as they were."
}
