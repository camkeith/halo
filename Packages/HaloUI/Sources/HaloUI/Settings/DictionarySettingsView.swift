import SwiftUI

/// The Settings window's Dictionary pane (add-personalization D16): a header (the line, search, the All and Learned
/// filter, Add, Import… and the menu), a sortable `Table` as the pane's only scroll view, and the word-boosting
/// footer. Add opens an inline new row; a click or ↩ edits a row in place; ⌫ removes the selection. The
/// confirmations and the import sheet are attached to the Settings window. Nothing here is gold.
public struct DictionarySettingsView: View {
    private typealias S = DictionarySettingsViewState

    private let state: DictionarySettingsViewState
    private let actions: DictionarySettingsActions

    @State private var selection: Set<String> = []
    /// The new row's fields while it is open.
    @State private var draft: Draft?
    /// The row being edited in place, with its fields.
    @State private var editing: Draft?
    @State private var confirm: Confirm?
    @State private var sortOrder = DictionarySettingsView.defaultSort(.all)
    /// The user chose a column to sort by; until then the state's order shows.
    @State private var userSorted = false
    @FocusState private var focus: Field?

    /// What the pane opens with instead of its plain table; the snapshot fixtures use it.
    public enum Opening: Sendable {
        /// The new row, filled in; a `state.duplicate` shows its message under it.
        case newRow(word: String, aliases: String)
        case clearLearned
        case deleteAll
    }

    public init(state: DictionarySettingsViewState, actions: DictionarySettingsActions, opening: Opening? = nil) {
        self.state = state
        self.actions = actions
        _selection = State(initialValue: state.duplicate.map { [$0.id] } ?? [])
        switch opening {
        case .newRow(let word, let aliases):
            _draft = State(initialValue: Draft(id: Item.draftID, word: word, aliases: aliases))
        case .clearLearned: _confirm = State(initialValue: .clearLearned)
        case .deleteAll: _confirm = State(initialValue: .deleteAll)
        case nil: break
        }
    }

    public var body: some View {
        SettingsTablePane {
            header
        } content: {
            switch draft == nil ? state.content : .table {
            case .locked:
                SettingsTableEmptyState(title: S.lockedTitle, sentence: S.lockedSentence)
            case .empty:
                SettingsTableEmptyState(
                    title: S.emptyTitle, sentence: S.emptySentence, actionTitle: S.addTitle,
                    footnote: S.emptyFootnote, action: startDraft)
            case .noMatches:
                SettingsTableEmptyState(
                    title: state.noMatchesTitle, sentence: S.noMatchesSentence, actionTitle: S.clearSearchTitle,
                    action: { actions.setSearch("") })
            case .learnedEmpty:
                SettingsTableEmptyState(
                    title: S.learnedEmptyTitle, sentence: S.learnedEmptySentence, footnote: S.learnedEmptyFootnote)
            case .suggestionsWaiting:
                SettingsTableEmptyState(
                    title: state.suggestionsWaitingTitle, sentence: S.suggestionsWaitingSentence,
                    actionTitle: S.showSuggestionsTitle, footnote: S.emptyFootnote,
                    action: { actions.setFilter(.learned) })
            case .table:
                table
            }
        } footer: {
            footer
        }
        .confirmationDialog(
            confirm?.title ?? "", isPresented: confirming, titleVisibility: .visible, presenting: confirm
        ) { confirm in
            Button(confirm.title, role: .destructive) {
                switch confirm {
                case .clearLearned: actions.clearLearned()
                case .deleteAll: actions.deleteAll()
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: { confirm in
            Text(confirm.message)
        }
        .alert(
            state.pendingImport?.title ?? "", isPresented: importing, presenting: state.pendingImport
        ) { summary in
            if summary.canImport {
                Button(ImportSummary.importTitle) { actions.confirmImport(summary.confirmationID) }
                Button("Cancel", role: .cancel) { actions.cancelImport(summary.confirmationID) }
            } else {
                Button("OK", role: .cancel) { actions.cancelImport(summary.confirmationID) }
            }
        } message: { summary in
            Text(summary.message)
        }
        .alert(ImportSummary.refusedTitle, isPresented: refused, presenting: state.importRefusal) { refusal in
            Button("OK", role: .cancel) { actions.dismissImportRefusal(refusal.id) }
        } message: { refusal in
            Text(refusal.message)
        }
        .alert(state.failure ?? "", isPresented: failed) {
            Button("OK", role: .cancel) { actions.dismissFailure() }
        }
        .onChange(of: state.duplicate) { _, duplicate in
            if let duplicate { selection = [duplicate.id] }
        }
        .onChange(of: state.filter) { _, filter in
            sortOrder = Self.defaultSort(filter)
            userSorted = false
        }
    }

    // MARK: Header

    private var header: some View {
        VStack(alignment: .leading, spacing: HaloTokens.Spacing.md) {
            Text(S.headerLine)
                .haloTextStyle(HaloTokens.Typography.callout)
                .foregroundStyle(HaloTokens.Color.ink2.color)
            HStack(spacing: HaloTokens.Spacing.sm) {
                TextField(S.searchPrompt, text: binding(state.search, actions.setSearch), prompt: Text(S.searchPrompt))
                    .textFieldStyle(.roundedBorder)
                    .labelsHidden()
                    .frame(maxWidth: 220)
                    .focused($focus, equals: .search)
                Picker(S.Filter.all.title, selection: binding(state.filter, actions.setFilter)) {
                    ForEach(S.Filter.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                Spacer(minLength: HaloTokens.Spacing.sm)
                ControlGroup {
                    Button(action: startDraft) {
                        Image(systemName: "plus")
                    }
                    .help(S.addTitle)
                    .accessibilityLabel(S.addTitle)
                    Button {
                        actions.remove(entryIDs(selection))
                    } label: {
                        Image(systemName: "minus")
                    }
                    .disabled(entryIDs(selection).isEmpty || editing != nil || draft != nil)
                    .help(S.removeSelectedTitle)
                    .accessibilityLabel(S.removeSelectedTitle)
                }
                .fixedSize()
                Button(S.importTitle) { actions.chooseImport() }
                Menu {
                    Button(S.clearLearnedTitle) { confirm = .clearLearned }
                        .disabled(!state.rows.contains { $0.learned != nil } && state.suggestions.isEmpty)
                    Button(S.deleteAllTitle, role: .destructive) { confirm = .deleteAll }
                        .disabled(state.rows.isEmpty && state.suggestions.isEmpty)
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help(S.moreTitle)
                .accessibilityLabel(S.moreTitle)
            }
            .disabled(state.locked)
        }
    }

    // MARK: Table

    private var table: some View {
        Table(of: Item.self, selection: $selection, sortOrder: $sortOrder) {
            TableColumn(Text(Image(systemName: "star")), value: \.starredOrder) { item in
                starCell(item)
            }
            .width(24)
            TableColumn(S.wordTitle, value: \.word) { item in
                wordCell(item)
                    .settingsRowAction(editAction(for: item))
            }
            .width(min: 120, ideal: 170)
            TableColumn(S.soundsLikeTitle, value: \.soundsLike) { item in
                soundsLikeCell(item)
            }
            .width(min: 120, ideal: 170)
            TableColumn(S.addedTitle, value: \.addedOrder) { item in
                addedCell(item)
            }
            // Wide enough for "Yesterday, from the same field" in Learned.
            .width(min: 110, ideal: 200)
            TableColumn(S.usedTitle, value: \.uses) { item in
                usedCell(item)
            }
            .width(52)
        } rows: {
            if let draft { TableRow(Item(draft: draft)) }
            if state.visibleSuggestions.isEmpty {
                ForEach(entryItems) { TableRow($0) }
            } else {
                // The Learned filter: the fixes Halo has seen once, then the learned words, each under its header.
                Section {
                    ForEach(state.visibleSuggestions.map(Item.init(suggestion:))) { TableRow($0) }
                } header: {
                    Text(state.suggestionsHeader)
                }
                // With no learned word yet, the suggestions stand alone instead of above an empty header.
                if !entryItems.isEmpty {
                    Section {
                        ForEach(entryItems) { TableRow($0) }
                    } header: {
                        Text(S.learnedSectionTitle)
                    }
                }
            }
        }
        .tableStyle(.inset(alternatesRowBackgrounds: false))
        // The inset style keeps 16 pt at each side; the margin brings the rows to the panes' 24 pt.
        .safeAreaPadding(.horizontal, SettingsTablePane<EmptyView, EmptyView, EmptyView>.tableMargin)
        .contextMenu(forSelectionType: String.self) { ids in
            let entries = entryIDs(ids)
            if entries.count == 1, let row = state.rows.first(where: { $0.id == entries[0] }) {
                Button(S.editTitle) { startEditing(row) }
                    .disabled(editing != nil || draft != nil)
                Button(row.starred ? "Unstar" : "Star") { actions.setStarred(row.id, !row.starred) }
            }
            if !entries.isEmpty {
                Button(S.removeTitle, role: .destructive) { actions.remove(entries) }
            }
        } primaryAction: { ids in
            let entries = entryIDs(ids)
            if entries.count == 1, let row = state.rows.first(where: { $0.id == entries[0] }) { startEditing(row) }
        }
        .onDeleteCommand {
            let entries = entryIDs(selection)
            if !entries.isEmpty, editing == nil, draft == nil { actions.remove(entries) }
        }
        .onChange(of: sortOrder) { userSorted = true }
    }

    private var entryItems: [Item] {
        let editingID = editing?.id ?? draft?.id
        let entries = state.visibleRows.map { Item(row: $0, editingID: editingID) }
        return userSorted ? entries.sorted(using: sortOrder) : entries
    }

    @ViewBuilder private func starCell(_ item: Item) -> some View {
        if case .entry(let row) = item.kind {
            Button {
                actions.setStarred(row.id, !row.starred)
            } label: {
                Image(systemName: row.starred ? "star.fill" : "star")
                    .foregroundStyle((row.starred ? HaloTokens.Color.ink : HaloTokens.Color.ink3).color)
            }
            .buttonStyle(.borderless)
            .help(S.starHint)
            .accessibilityLabel(row.starred ? "Unstar \(row.word)" : "Star \(row.word)")
            .accessibilityHint(S.starHint)
        }
    }

    @ViewBuilder private func wordCell(_ item: Item) -> some View {
        switch item.kind {
        case .draft:
            VStack(alignment: .leading, spacing: HaloTokens.Spacing.xs) {
                TextField(S.wordTitle, text: draftField(\.word), prompt: Text(S.wordPlaceholder))
                    .textFieldStyle(.roundedBorder)
                    .labelsHidden()
                    .focused($focus, equals: .draftWord)
                    .onSubmit(commitDraft)
                if let message = state.duplicateMessage {
                    note(message)
                }
            }
            .onExitCommand(perform: cancelDraft)
        case .suggestion(let suggestion):
            Text(suggestion.pair)
                .haloTextStyle(HaloTokens.Typography.body)
                .foregroundStyle(HaloTokens.Color.ink.color)
                .accessibilityLabel(suggestion.title)
        case .entry(let row):
            if item.editingID == row.id {
                VStack(alignment: .leading, spacing: HaloTokens.Spacing.xs) {
                    TextField(S.wordTitle, text: editField(\.word))
                        .textFieldStyle(.roundedBorder)
                        .labelsHidden()
                        .focused($focus, equals: .editWord)
                        .onSubmit(commitEdit)
                    if let message = state.duplicateMessage {
                        note(message)
                    }
                }
                .onExitCommand(perform: cancelEdit)
            } else {
                Text(row.word)
                    .haloTextStyle(HaloTokens.Typography.body)
                    .foregroundStyle(HaloTokens.Color.ink.color)
                    .accessibilityLabel(state.accessibilityLabel(row))
            }
        }
    }

    @ViewBuilder private func soundsLikeCell(_ item: Item) -> some View {
        switch item.kind {
        case .draft:
            TextField(S.soundsLikeTitle, text: draftField(\.aliases), prompt: Text(S.soundsLikePlaceholder))
                .textFieldStyle(.roundedBorder)
                .labelsHidden()
                .focused($focus, equals: .draftAliases)
                .onSubmit(commitDraft)
                .onExitCommand(perform: cancelDraft)
        case .suggestion(let suggestion):
            Text(suggestion.seen)
                .haloTextStyle(HaloTokens.Typography.callout)
                .foregroundStyle(HaloTokens.Color.ink2.color)
                .accessibilityHidden(true)
        case .entry(let row):
            if item.editingID == row.id {
                TextField(S.soundsLikeTitle, text: editField(\.aliases), prompt: Text(S.soundsLikePlaceholder))
                    .textFieldStyle(.roundedBorder)
                    .labelsHidden()
                    .focused($focus, equals: .editAliases)
                    .onSubmit(commitEdit)
                    .onExitCommand(perform: cancelEdit)
            } else {
                VStack(alignment: .leading, spacing: HaloTokens.Spacing.xs) {
                    Text(row.soundsLike)
                        .haloTextStyle(HaloTokens.Typography.body)
                        .foregroundStyle(HaloTokens.Color.ink.color)
                    if let line = row.commonAliasNote {
                        note(line)
                    }
                }
            }
        }
    }

    @ViewBuilder private func addedCell(_ item: Item) -> some View {
        switch item.kind {
        case .draft:
            commitButtons(commit: commitDraft, cancel: cancelDraft)
        case .suggestion(let suggestion):
            HStack(spacing: HaloTokens.Spacing.xs) {
                Button(S.suggestionAddTitle) { actions.addSuggestion(suggestion.id) }
                    .accessibilityLabel(S.addSuggestionLabel(suggestion))
                Button(S.dismissTitle) { actions.dismissSuggestion(suggestion.id) }
                    .accessibilityLabel(S.dismissSuggestionLabel(suggestion))
            }
            .buttonStyle(HaloButtonStyle(.secondary, size: .small))
        case .entry(let row):
            if item.editingID == row.id {
                commitButtons(commit: commitEdit, cancel: cancelEdit)
            } else {
                Text(state.addedText(row))
                    .haloTextStyle(HaloTokens.Typography.callout)
                    .foregroundStyle(HaloTokens.Color.ink2.color)
            }
        }
    }

    /// The new or edited row's Save and Cancel, beside Return and Escape.
    private func commitButtons(commit: @escaping @MainActor () -> Void, cancel: @escaping @MainActor () -> Void)
        -> some View
    {
        HStack(spacing: HaloTokens.Spacing.xs) {
            Button(action: commit) { Image(systemName: "checkmark") }
                .help(S.saveTitle)
                .accessibilityLabel(S.saveTitle)
            Button(action: cancel) { Image(systemName: "xmark") }
                .help(S.cancelTitle)
                .accessibilityLabel(S.cancelTitle)
        }
        .buttonStyle(.borderless)
        .foregroundStyle(HaloTokens.Color.ink2.color)
    }

    @ViewBuilder private func usedCell(_ item: Item) -> some View {
        if case .entry(let row) = item.kind {
            Text(state.usesText(row))
                .haloTextStyle(HaloTokens.Typography.monoMeta)
                .foregroundStyle(HaloTokens.Color.ink2.color)
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
    }

    /// A note under a cell's text. The table measures a row before its column's width is known, so the note keeps
    /// room for two lines and wraps in the column instead of truncating.
    private func note(_ text: String) -> some View {
        Text(text)
            .haloTextStyle(HaloTokens.Typography.caption)
            .foregroundStyle(HaloTokens.Color.ink2.color)
            .lineLimit(2, reservesSpace: true)
            .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: Footer

    @ViewBuilder private var footer: some View {
        if state.showsFooter {
            HStack(alignment: .firstTextBaseline, spacing: HaloTokens.Spacing.sm) {
                StatusGlyph(state.boostingStatus)
                    .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4 }
                Text(S.boostingTitle)
                    .haloTextStyle(HaloTokens.Typography.label)
                    .foregroundStyle(HaloTokens.Color.ink.color)
                Text(state.boostingLine)
                    .haloTextStyle(HaloTokens.Typography.callout)
                    .foregroundStyle(HaloTokens.Color.ink2.color)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: state.boostingProgress == nil ? .infinity : nil, alignment: .leading)
                if let progress = state.boostingProgress, let percent = state.boostingPercentText {
                    ProgressView(value: progress)
                        .progressViewStyle(.linear)
                        .tint(HaloTokens.Color.ink2.color)
                        .frame(maxWidth: .infinity)
                        .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4 }
                        .accessibilityLabel(S.boostingTitle)
                        .accessibilityValue(percent)
                    Text(percent)
                        .haloTextStyle(HaloTokens.Typography.monoMeta)
                        .foregroundStyle(HaloTokens.Color.ink2.color)
                        .monospacedDigit()
                }
                if let action = state.boostingAction {
                    Button(action.title) {
                        if action == .cancel { actions.cancelBoosting() } else { actions.downloadBoosting() }
                    }
                }
            }
            .accessibilityElement(children: .combine)
            .padding(.vertical, HaloTokens.Spacing.md)
        }
    }

    // MARK: Editing

    private func startDraft() {
        actions.clearDuplicate()
        editing = nil
        draft = Draft(id: Item.draftID)
        selection = []
        Task { @MainActor in focus = .draftWord }
    }

    private func commitDraft() {
        guard let draft else { return }
        let word = draft.word.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !word.isEmpty else {
            cancelDraft()
            return
        }
        Task { @MainActor in
            if await actions.add(word, draft.aliasList) { self.draft = nil }
        }
    }

    private func cancelDraft() {
        draft = nil
        actions.clearDuplicate()
    }

    private func editAction(for item: Item) -> (@MainActor () -> Void)? {
        guard case .entry(let row) = item.kind, item.editingID == nil else { return nil }
        return { startEditing(row) }
    }

    private func startEditing(_ row: S.Row) {
        guard editing == nil, draft == nil else { return }
        actions.clearDuplicate()
        draft = nil
        editing = Draft(id: row.id, word: row.word, aliases: row.soundsLike)
        Task { @MainActor in focus = .editWord }
    }

    private func commitEdit() {
        guard let editing else { return }
        let word = editing.word.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !word.isEmpty else {
            cancelEdit()
            return
        }
        Task { @MainActor in
            if await actions.edit(editing.id, word, editing.aliasList) { self.editing = nil }
        }
    }

    private func cancelEdit() {
        editing = nil
        actions.clearDuplicate()
    }

    private func draftField(_ path: WritableKeyPath<Draft, String>) -> Binding<String> {
        Binding(
            get: { draft?[keyPath: path] ?? "" },
            set: { draft?[keyPath: path] = $0 })
    }

    private func editField(_ path: WritableKeyPath<Draft, String>) -> Binding<String> {
        Binding(
            get: { editing?[keyPath: path] ?? "" },
            set: { editing?[keyPath: path] = $0 })
    }

    private func entryIDs(_ ids: Set<String>) -> [String] {
        state.rows.map(\.id).filter { ids.contains($0) }
    }

    private var confirming: Binding<Bool> {
        Binding(get: { confirm != nil }, set: { if !$0 { confirm = nil } })
    }

    private var importing: Binding<Bool> {
        let id = state.pendingImport?.confirmationID
        let cancel = actions.cancelImport
        return Binding(
            get: { id != nil },
            set: { presented in
                if !presented, let id { Task { @MainActor in cancel(id) } }
            })
    }

    private var refused: Binding<Bool> {
        let id = state.importRefusal?.id
        let dismiss = actions.dismissImportRefusal
        return Binding(
            get: { id != nil },
            set: { presented in
                if !presented, let id { Task { @MainActor in dismiss(id) } }
            })
    }

    private var failed: Binding<Bool> {
        let dismiss = actions.dismissFailure
        return Binding(
            get: { state.failure != nil },
            set: { presented in
                if !presented { Task { @MainActor in dismiss() } }
            })
    }

    private static func defaultSort(_ filter: S.Filter) -> [KeyPathComparator<Item>] {
        switch filter {
        case .all: [KeyPathComparator(\Item.uses, order: .reverse)]
        case .learned: [KeyPathComparator(\Item.addedOrder, order: .reverse)]
        }
    }

    // MARK: Types

    private enum Field: Hashable {
        case search, draftWord, draftAliases, editWord, editAliases
    }

    private enum Confirm: Identifiable {
        case clearLearned, deleteAll

        var id: Self { self }

        var title: String {
            switch self {
            case .clearLearned: S.clearLearnedConfirmTitle
            case .deleteAll: S.deleteAllConfirmTitle
            }
        }

        var message: String {
            switch self {
            case .clearLearned: S.clearLearnedConfirm
            case .deleteAll: S.deleteAllConfirm
            }
        }
    }

    /// The fields of the new row, or of the row being edited.
    struct Draft: Equatable {
        var id: String
        var word = ""
        /// The sounds-like spellings as typed, separated by commas.
        var aliases = ""

        var aliasList: [String] {
            aliases.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter {
                !$0.isEmpty
            }
        }
    }

    /// One table row: the new row, a suggestion or an entry, with the values its columns sort by.
    struct Item: Identifiable {
        static let draftID = "draft"

        enum Kind {
            case draft
            case suggestion(DictionarySettingsViewState.Suggestion)
            case entry(DictionarySettingsViewState.Row)
        }

        let id: String
        // Table cells refresh when their item changes, including when another entry opens an editor.
        let editingID: String?
        let kind: Kind
        let word: String
        let soundsLike: String
        let starredOrder: Int
        let addedOrder: Date
        let uses: Int

        init(draft: Draft) {
            editingID = nil
            id = Self.draftID
            kind = .draft
            word = draft.word
            soundsLike = draft.aliases
            starredOrder = 0
            addedOrder = .distantFuture
            uses = 0
        }

        init(suggestion: DictionarySettingsViewState.Suggestion) {
            editingID = nil
            id = "suggestion-\(suggestion.id)"
            kind = .suggestion(suggestion)
            word = suggestion.right
            soundsLike = suggestion.wrong
            starredOrder = 0
            addedOrder = .distantFuture
            uses = 0
        }

        init(row: DictionarySettingsViewState.Row, editingID: String?) {
            self.editingID = editingID
            id = row.id
            kind = .entry(row)
            word = row.word
            soundsLike = row.soundsLike
            starredOrder = row.starred ? 1 : 0
            addedOrder = row.learned?.date ?? row.addedAt
            uses = row.uses
        }
    }
}
