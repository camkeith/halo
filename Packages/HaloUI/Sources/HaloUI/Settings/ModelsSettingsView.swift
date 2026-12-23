import SwiftUI

/// The Settings Models pane: This Mac, the language models (add-llm-service D16), installed speech and cleanup
/// models, the dictation engine choice, fit in words, and storage. Gold appears only on a verified SHA-256 hallmark.
/// Downloads are labelled as leaving this Mac with one cartouche wording.
public struct ModelsSettingsView: View {
    private typealias S = ModelsSettingsViewState

    private let state: ModelsSettingsViewState
    private let actions: ModelsSettingsActions
    private let languageInput: LanguageModelsInput?
    private let languageActions: LanguageModelsActions
    private let selectedLanguageModel: String?
    private let addedModels: AddedModelsPane?
    @State private var removing: S.Row?
    @State private var redownloading: S.Row?
    @State private var removingLanguageModel: LanguageModelsViewState.Row?
    @State private var discarding: S.StorageItem?
    @State private var showsCatalog = false
    @State private var closingSheet: AddModelInput?

    /// The confirmation the pane opens with, by model id; the snapshot fixtures use it.
    public enum Opening: Sendable {
        case remove(String)
        case removeLanguageModel(String)
        case discard(String)
    }

    public init(
        state: ModelsSettingsViewState, actions: ModelsSettingsActions, languageModels: LanguageModelsInput? = nil,
        languageActions: LanguageModelsActions = LanguageModelsActions(), selectedLanguageModel: String? = nil,
        addedModels: AddedModelsPane? = nil, opening: Opening? = nil
    ) {
        self.state = state
        self.actions = actions
        self.languageInput = languageModels
        self.languageActions = languageActions
        self.selectedLanguageModel = selectedLanguageModel
        self.addedModels = addedModels
        switch opening {
        case .remove(let id):
            _removing = State(
                initialValue: (state.speechRows + state.cleanupRows + state.searchRows).first { $0.id == id })
        case .removeLanguageModel(let id):
            _removingLanguageModel = State(
                initialValue: ((language?.rows ?? []) + (added?.rows ?? [])).first { $0.id == id })
        case .discard(let id):
            _discarding = State(initialValue: state.storage(adding: language).items.first { $0.id == id })
        case nil: break
        }
    }

    public var body: some View {
        ScrollViewReader { proxy in
            pane.task(id: selectedLanguageModel) {
                guard let selectedLanguageModel else { return }
                // The grouped form estimates heights on the first scroll, before its rows have been drawn.
                for _ in 0..<2 {
                    do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
                    proxy.scrollTo(selectedLanguageModel, anchor: .top)
                }
            }
            // The row of a model that was just added, or that the sheet said is in the list.
            .task(id: addedModels?.revealed) {
                guard let row = addedModels?.revealed else { return }
                do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
                proxy.scrollTo(row, anchor: .center)
                addedModels?.didReveal()
            }
        }
    }

    private var pane: some View {
        SettingsPane {
            if let line = state.recommendationLine {
                Section {
                    SettingsLine(text: line)
                }
            }
            Section {
                VStack(alignment: .leading, spacing: HaloTokens.Spacing.xxs) {
                    SettingsLine(text: state.macLine)
                    if let addition = language?.macAddition {
                        SettingsLine(text: addition)
                    }
                }
            }
            if let language {
                LanguageModelsSection(
                    state: language, actions: languageActions, selectedID: selectedLanguageModel,
                    removing: $removingLanguageModel,
                    showsCatalog: $showsCatalog, added: added,
                    addedActions: addedModels?.rowActions ?? LanguageModelsActions(),
                    addModel: { addedModels?.open() })
            }
            Section {
                Picker(S.choiceTitle, selection: binding(state.speechChoice, actions.setChoice)) {
                    ForEach(S.SpeechChoice.allCases) { Text($0.title).tag($0) }
                }
                SettingsLine(text: state.speechLine)
                SettingsLine(text: state.appleLine)
                ForEach(state.speechRows) { row in
                    ModelRowView(row: row, actions: actions, removing: $removing, redownloading: $redownloading)
                }
                if state.downloadSection == .speech { downloadControls }
            } header: {
                Text(S.speechTitle)
            } footer: {
                LeavesMacCartouche(S.leavesMac)
            }
            Section {
                ForEach(state.cleanupRows) { row in
                    ModelRowView(row: row, actions: actions, removing: $removing, redownloading: $redownloading)
                }
                if state.downloadSection == .cleanup { downloadControls }
            } header: {
                Text(S.cleanupTitle)
            } footer: {
                LeavesMacCartouche(S.leavesMac)
            }
            if !state.searchRows.isEmpty {
                Section {
                    if !state.searchLine.isEmpty { SettingsLine(text: state.searchLine) }
                    ForEach(state.searchRows) { row in
                        ModelRowView(row: row, actions: actions, removing: $removing, redownloading: $redownloading)
                    }
                    if state.downloadSection == .search { downloadControls }
                } header: {
                    Text(S.searchTitle)
                } footer: {
                    LeavesMacCartouche(S.leavesMac)
                }
            }
            Section {
                let storage = state.storage(adding: language, and: added)
                SettingsLine(text: storage.line)
                ForEach(storage.items) { item in
                    LabeledContent(item.name) {
                        HStack(spacing: HaloTokens.Spacing.sm) {
                            Text(item.size)
                            if item.discardMessage != nil {
                                Button(S.discardTitle) { discarding = item }
                                    .controlSize(.small)
                            }
                        }
                    }
                }
            } header: {
                Text(S.storageTitle)
            }
        }
        .confirmationDialog("Re-download this model?", isPresented: redownloadPresented, titleVisibility: .visible) {
            Button("Re-download") {
                if let row = redownloading { actions.download(row.id) }
                redownloading = nil
            }
            Button("Cancel", role: .cancel) { redownloading = nil }
        } message: {
            Text(redownloading?.confirmDownload ?? "")
        }
        // Halo's own sheets, not the system dialog: its destructive button measured below 4.5:1 (#119, #177).
        .sheet(item: $removing) { row in
            HaloDestructiveConfirmation(
                title: row.removeTitle == S.discardTitle ? S.discardQuestion : "Remove this model?",
                message: row.confirmRemove, confirmTitle: row.removeTitle ?? "Remove",
                cancel: { removing = nil },
                confirm: {
                    actions.remove(row.id)
                    removing = nil
                })
        }
        .sheet(item: $removingLanguageModel) { row in
            HaloDestructiveConfirmation(
                title: row.confirmRemove.title, message: row.confirmRemove.message,
                confirmTitle: row.confirmRemove.confirm,
                cancel: { removingLanguageModel = nil },
                confirm: {
                    rowActions(row.id).perform(.remove, row.id)
                    removingLanguageModel = nil
                })
        }
        .sheet(item: $discarding) { item in
            HaloDestructiveConfirmation(
                title: S.discardQuestion, message: item.discardMessage, confirmTitle: S.discardTitle,
                cancel: { discarding = nil },
                confirm: {
                    // Only a language model's stopped download is discarded here; the speech rows discard their own.
                    rowActions(item.id).perform(.discard, item.id)
                    discarding = nil
                })
        }
        .sheet(isPresented: $showsCatalog) {
            CatalogListView(
                rows: language?.catalogRows ?? [], labLine: language?.best?.labLine,
                download: { languageActions.perform(.download, $0) }, done: { showsCatalog = false })
        }
        .sheet(isPresented: addModelPresented) {
            if let addedModels, let sheet = addedModels.sheet ?? closingSheet {
                AddModelSheet(state: AddModelViewState.make(sheet), actions: addedModels.sheetActions)
            }
        }
        // The sheet keeps its last page while it slides away.
        .onChange(of: addedModels?.sheet, initial: true) { _, new in
            if let new { closingSheet = new }
        }
        .onChange(of: languageInput) { old, new in
            guard let new else { return }
            LanguageModelsAnnouncer.post(LanguageModelsViewState.announcements(from: old, to: new))
        }
        .onChange(of: addedModels?.input) { old, new in
            LanguageModelsAnnouncer.post(AddedModelsViewState.announcements(from: old, to: new))
        }
    }

    /// Downloads the ticked rows.
    @ViewBuilder private var downloadControls: some View {
        if let title = state.downloadTitle {
            if let notice = state.downloadNotice {
                SettingsLine(text: notice)
            }
            Button(title) { actions.downloadSelected() }
                .buttonStyle(HaloButtonStyle(.secondary, size: .small))
                .disabled(!state.downloadEnabled)
        }
    }

    private var language: LanguageModelsViewState? {
        languageInput.map { LanguageModelsViewState.make($0, selectedID: selectedLanguageModel) }
    }

    private var added: AddedModelsViewState? { addedModels.map { AddedModelsViewState.make($0.input) } }

    private func rowActions(_ id: String) -> LanguageModelsActions {
        addedModels?.actions(for: id, own: languageActions) ?? languageActions
    }

    private var addModelPresented: Binding<Bool> {
        Binding(get: { addedModels?.sheet != nil }, set: { if !$0 { addedModels?.sheetActions.close() } })
    }

    private var redownloadPresented: Binding<Bool> {
        Binding(get: { redownloading != nil }, set: { if !$0 { redownloading = nil } })
    }
}

private struct ModelRowView: View {
    let row: ModelsSettingsViewState.Row
    let actions: ModelsSettingsActions
    @Binding var removing: ModelsSettingsViewState.Row?
    @Binding var redownloading: ModelsSettingsViewState.Row?

    var body: some View {
        if row.showsCheckbox {
            checkBody
        } else {
            installedBody
        }
    }

    /// A not-yet-downloaded model: the checkbox, then what stopped its download and the buttons that repair it.
    private var checkBody: some View {
        VStack(alignment: .leading, spacing: HaloTokens.Spacing.xs) {
            ModelCheckRow(name: row.name, detail: row.checkDetail, checked: row.checked) {
                actions.toggle(row.id)
            }
            if let note = row.checkNote {
                SettingsLine(text: note)
            }
            if row.verifyTitle != nil || row.removeTitle != nil {
                buttons
            }
            if let reason = row.removeReason, row.checkNote != nil {
                SettingsLine(text: reason)
            }
        }
    }

    private var installedBody: some View {
        VStack(alignment: .leading, spacing: HaloTokens.Spacing.xs) {
            HStack(alignment: .firstTextBaseline) {
                Text(row.name)
                    .haloTextStyle(HaloTokens.Typography.body)
                    .foregroundStyle(HaloTokens.Color.ink.color)
                Spacer(minLength: HaloTokens.Spacing.sm)
                if row.inUse {
                    Text(row.inUseText)
                        .haloTextStyle(HaloTokens.Typography.callout)
                        .foregroundStyle(HaloTokens.Color.ink.color)
                }
            }
            SettingsLine(text: "\(row.role) · \(row.fit)")
            statusLine
            if let since = row.checking {
                CheckTimeline(since: since) { elapsed in
                    VStack(alignment: .leading, spacing: HaloTokens.Spacing.xxs) {
                        if ModelCheckCopy.showsTrack(elapsed: elapsed) {
                            CheckTrack()
                        }
                        if ModelCheckCopy.showsTimer(elapsed: elapsed) {
                            Text(LedgerRow.duration(elapsed))
                                .haloTextStyle(HaloTokens.Typography.monoMeta)
                                .foregroundStyle(HaloTokens.Color.ink2.color)
                                .monospacedDigit()
                                .accessibilityHidden(true)
                        }
                    }
                }
            }
            Text("Revision \(row.revision)")
                .haloTextStyle(HaloTokens.Typography.monoMeta)
                .foregroundStyle(HaloTokens.Color.ink2.color)
                .accessibilityLabel("Revision \(row.revisionFull)")
            if let hallmark = row.hallmark {
                HallmarkView(text: hallmark)
            }
            // A failed check's buttons get their own line, so the row's four store buttons keep their full titles.
            if row.checkAgainTitle != nil || row.fallbackTitle != nil {
                HStack(spacing: HaloTokens.Spacing.sm) {
                    if let title = row.checkAgainTitle {
                        Button(title) { actions.checkAgain(row.id) }
                    }
                    if let title = row.fallbackTitle {
                        Button(title) { actions.useFallback(row.id) }
                            .help(ModelCheckCopy.fallbackHelp(title) ?? "")
                    }
                }
                .controlSize(.small)
            }
            buttons
            if let reason = row.removeReason {
                SettingsLine(text: reason)
            }
        }
        .padding(.vertical, HaloTokens.Spacing.xxs)
    }

    /// "Ready · 0.07 s on this Mac · 632.2 MB" with the time in Martian Mono; a failed check's sentence on its own
    /// (add-model-self-test D8), with a trailing measured time in Martian Mono.
    private var statusLine: some View {
        let mono = HaloFonts.font(HaloTokens.Typography.monoMeta)
        let text: Text
        if row.checkAgainTitle != nil {
            let (words, figure) = ModelCheckCopy.splitFigure(row.status)
            text = figure.map { Text("\(words)\(Text(ModelCheckCopy.figureTail($0)).font(mono))") } ?? Text(words)
        } else if let measured = row.measured {
            text = Text("\(row.status) · \(Text(measured).font(mono)) · \(row.size)")
        } else {
            text = Text("\(row.status) · \(row.size)")
        }
        return
            text
            .haloTextStyle(HaloTokens.Typography.callout)
            .foregroundStyle(HaloTokens.Color.ink2.color)
            .fixedSize(horizontal: false, vertical: true)
            .help(row.help ?? "")
    }

    private var buttons: some View {
        HStack(spacing: HaloTokens.Spacing.sm) {
            if let title = row.verifyTitle {
                Button(title) { actions.verify(row.id) }
            }
            if let title = row.downloadTitle {
                Button(title) {
                    if row.confirmDownload != nil {
                        redownloading = row
                    } else {
                        actions.download(row.id)
                    }
                }
            }
            if row.showInFinder {
                Button("Show in Finder") { actions.showInFinder(row.id) }
            }
            if let title = row.removeTitle {
                Button(title) { removing = row }
            }
        }
        .controlSize(.small)
    }
}
