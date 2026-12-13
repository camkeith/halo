import SwiftUI

/// The Settings window's Snippets pane (add-personalization D16): the same header, table and footer layout as the
/// Dictionary pane. Add, a click or ↩ open the edit sheet attached to the Settings window; ⌫ removes the
/// selection. Nothing here is gold.
public struct SnippetsSettingsView: View {
    private typealias S = SnippetsSettingsViewState

    private let state: SnippetsSettingsViewState
    private let actions: SnippetsSettingsActions

    @State private var selection: Set<String> = []
    @State private var editor: SnippetEditorState?
    @State private var sortOrder = [KeyPathComparator(\SnippetsSettingsViewState.Row.uses, order: .reverse)]
    @State private var userSorted = false

    /// `editor` opens the sheet at once (the snapshot fixtures).
    public init(
        state: SnippetsSettingsViewState, actions: SnippetsSettingsActions, editor: SnippetEditorState? = nil
    ) {
        self.state = state
        self.actions = actions
        _editor = State(initialValue: editor)
    }

    public var body: some View {
        SettingsTablePane {
            header
        } content: {
            switch state.content {
            case .locked:
                SettingsTableEmptyState(title: S.lockedTitle, sentence: S.lockedSentence)
            case .empty:
                SettingsTableEmptyState(
                    title: S.emptyTitle, sentence: S.emptySentence, actionTitle: S.addTitle, action: { open(nil) })
            case .noMatches:
                SettingsTableEmptyState(
                    title: state.noMatchesTitle, sentence: S.noMatchesSentence, actionTitle: S.clearSearchTitle,
                    action: { actions.setSearch("") })
            case .table:
                table
            }
        } footer: {
            SettingsLine(text: S.footnote)
                .padding(.vertical, HaloTokens.Spacing.md)
        }
        .sheet(isPresented: editing) {
            SnippetEditorSheet(
                editor: editorBinding, save: save, cancel: { editor = nil },
                delete: { id in
                    actions.remove([id])
                    editor = nil
                })
        }
        .alert(state.pendingImport?.title ?? "", isPresented: importing, presenting: state.pendingImport) { summary in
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
    }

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
                Spacer(minLength: HaloTokens.Spacing.sm)
                ControlGroup {
                    Button {
                        open(nil)
                    } label: {
                        Image(systemName: "plus")
                    }
                    .help(S.addTitle)
                    .accessibilityLabel(S.addTitle)
                    Button {
                        actions.remove(Array(selection))
                    } label: {
                        Image(systemName: "minus")
                    }
                    .disabled(selection.isEmpty)
                    .help(S.removeSelectedTitle)
                    .accessibilityLabel(S.removeSelectedTitle)
                }
                .fixedSize()
                Button(S.importTitle) { actions.chooseImport() }
            }
            .disabled(state.locked)
        }
    }

    /// One line that ends at a word: the longest cut that fits the column, a tail cut only for one word wider than
    /// it. Hover shows the whole expansion, and VoiceOver reads it.
    private func expansionCell(_ row: S.Row) -> some View {
        let cuts = row.expansionCuts
        return ViewThatFits(in: .horizontal) {
            ForEach(Array(cuts.enumerated()), id: \.offset) { _, cut in
                Text(cut).lineLimit(1)
            }
            Text(cuts.last ?? row.firstLine)
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .haloTextStyle(HaloTokens.Typography.body)
        .foregroundStyle(HaloTokens.Color.ink2.color)
        .frame(maxWidth: .infinity, alignment: .leading)
        .help(row.expansion)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(row.expansion)
    }

    private var table: some View {
        Table(rows, selection: $selection, sortOrder: $sortOrder) {
            TableColumn(S.triggerTitle, value: \.trigger) { row in
                Text(row.trigger)
                    .settingsRowAction { open(row.id) }
                    .haloTextStyle(HaloTokens.Typography.body)
                    .foregroundStyle(HaloTokens.Color.ink.color)
            }
            .width(min: 120, ideal: 180)
            TableColumn(S.expansionTitle, value: \.expansion) { row in
                expansionCell(row)
            }
            .width(min: 200, ideal: 380)
            TableColumn(S.usedTitle, value: \.uses) { row in
                Text("\(row.uses)")
                    .haloTextStyle(HaloTokens.Typography.monoMeta)
                    .foregroundStyle(HaloTokens.Color.ink2.color)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .width(52)
        }
        .tableStyle(.inset(alternatesRowBackgrounds: false))
        // The inset style keeps 16 pt at each side; the margin brings the rows to the panes' 24 pt.
        .safeAreaPadding(.horizontal, SettingsTablePane<EmptyView, EmptyView, EmptyView>.tableMargin)
        .contextMenu(forSelectionType: String.self) { ids in
            if ids.count == 1, let id = ids.first {
                Button(S.editTitle) { open(id) }
            }
            if !ids.isEmpty {
                Button(S.removeTitle, role: .destructive) { actions.remove(Array(ids)) }
            }
        } primaryAction: { ids in
            if ids.count == 1, let id = ids.first { open(id) }
        }
        .onDeleteCommand {
            if !selection.isEmpty { actions.remove(Array(selection)) }
        }
        .onChange(of: sortOrder) { userSorted = true }
    }

    private var rows: [S.Row] {
        userSorted ? state.visibleRows.sorted(using: sortOrder) : state.visibleRows
    }

    private func open(_ id: String?) {
        guard editor == nil else { return }
        editor = actions.editor(id)
    }

    private func save() {
        guard let editor, editor.canSave else { return }
        Task { @MainActor in
            if await actions.save(editor) { self.editor = nil }
        }
    }

    private var editing: Binding<Bool> {
        Binding(get: { editor != nil }, set: { if !$0 { editor = nil } })
    }

    private var editorBinding: Binding<SnippetEditorState> {
        Binding(
            get: { editor ?? SnippetEditorState(triggerKey: { $0 }, preview: { $0 }) },
            set: { editor = $0 })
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
}

/// The Add and Edit sheet: the trigger, the expansion with its count in Martian Mono, Insert Variable, the preview
/// line, Cancel and Save. Save stays disabled while the trigger or the expansion cannot be saved.
struct SnippetEditorSheet: View {
    private typealias E = SnippetEditorState

    @Binding var editor: SnippetEditorState
    let save: @MainActor () -> Void
    let cancel: @MainActor () -> Void
    /// Removes the edited snippet (Edit only).
    var delete: @MainActor (String) -> Void = { _ in }
    @State private var selection: TextSelection?
    @FocusState private var triggerFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: HaloTokens.Spacing.md) {
            Text(editor.title)
                .haloTextStyle(HaloTokens.Typography.headline)
                .foregroundStyle(HaloTokens.Color.ink.color)
            VStack(alignment: .leading, spacing: HaloTokens.Spacing.xs) {
                Text(E.triggerTitle)
                    .haloTextStyle(HaloTokens.Typography.label)
                    .foregroundStyle(HaloTokens.Color.ink.color)
                TextField(E.triggerTitle, text: $editor.trigger, prompt: Text(E.triggerPrompt))
                    .textFieldStyle(.roundedBorder)
                    .labelsHidden()
                    .focused($triggerFocused)
                if let message = editor.triggerMessage {
                    HStack(alignment: .firstTextBaseline, spacing: HaloTokens.Spacing.xs) {
                        StatusGlyph(.attention)
                        SettingsLine(text: message)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            VStack(alignment: .leading, spacing: HaloTokens.Spacing.xs) {
                HStack(alignment: .firstTextBaseline) {
                    Text(E.expansionTitle)
                        .haloTextStyle(HaloTokens.Typography.label)
                        .foregroundStyle(HaloTokens.Color.ink.color)
                    Spacer()
                    Menu(E.insertVariableTitle) {
                        ForEach(E.Variable.allCases) { variable in
                            Button(variable.title) { insert(variable.token) }
                        }
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                }
                TextEditor(text: $editor.expansion, selection: $selection)
                    .haloTextStyle(HaloTokens.Typography.body)
                    .scrollContentBackground(.hidden)
                    .padding(HaloTokens.Spacing.xs)
                    .background(
                        RoundedRectangle(cornerRadius: HaloTokens.Radius.md).fill(HaloTokens.Color.surface.color)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: HaloTokens.Radius.md)
                            .strokeBorder(HaloTokens.Color.rule.color, lineWidth: 1)
                    )
                    .frame(height: 140)
                    .accessibilityLabel(E.expansionTitle)
                HStack(alignment: .firstTextBaseline) {
                    if let overflow = editor.overflowMessage {
                        HStack(alignment: .firstTextBaseline, spacing: HaloTokens.Spacing.xs) {
                            StatusGlyph(.attention)
                            SettingsLine(text: overflow)
                        }
                    } else if let preview = editor.previewLine {
                        SettingsLine(text: preview)
                            .lineLimit(2)
                    }
                    Spacer(minLength: HaloTokens.Spacing.sm)
                    Text(editor.countText)
                        .haloTextStyle(HaloTokens.Typography.monoMeta)
                        .foregroundStyle(
                            (editor.expansionTooLong ? HaloTokens.Color.warning : HaloTokens.Color.ink3).color
                        )
                        .accessibilityLabel("\(editor.expansion.count) of \(E.maximumExpansion) characters")
                }
            }
            HStack {
                if let id = editor.id {
                    Button(E.deleteTitle, role: .destructive) { delete(id) }
                }
                Spacer()
                Button(E.cancelTitle, role: .cancel, action: cancel)
                    .keyboardShortcut(.cancelAction)
                Button(E.saveTitle, action: save)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!editor.canSave)
            }
            .padding(.top, HaloTokens.Spacing.xs)
        }
        .padding(HaloTokens.Spacing.xl2)
        .frame(width: 480)
        .background(HaloTokens.Color.ground.color)
        .onAppear { triggerFocused = editor.id == nil }
    }

    /// Inserts a variable at the cursor, or at the end when the editor has no selection.
    private func insert(_ token: String) {
        var text = editor.expansion
        if case .selection(let range) = selection?.indices, range.lowerBound >= text.startIndex,
            range.upperBound <= text.endIndex
        {
            text.replaceSubrange(range, with: token)
        } else {
            text += token
        }
        editor.expansion = text
        selection = nil
    }
}
