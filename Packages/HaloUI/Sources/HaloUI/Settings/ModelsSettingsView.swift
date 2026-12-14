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
    @State private var pending: Pending?
    @State private var removingLanguageModel: LanguageModelsViewState.Row?
    @State private var discarding: S.StorageItem?
    @State private var showsCatalog = false

    public init(
        state: ModelsSettingsViewState, actions: ModelsSettingsActions, languageModels: LanguageModelsInput? = nil,
        languageActions: LanguageModelsActions = LanguageModelsActions()
    ) {
        self.state = state
        self.actions = actions
        self.languageInput = languageModels
        self.languageActions = languageActions
    }

    public var body: some View {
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
                    state: language, actions: languageActions, removing: $removingLanguageModel,
                    showsCatalog: $showsCatalog)
            }
            Section {
                Picker(S.choiceTitle, selection: binding(state.speechChoice, actions.setChoice)) {
                    ForEach(S.SpeechChoice.allCases) { Text($0.title).tag($0) }
                }
                SettingsLine(text: state.speechLine)
                SettingsLine(text: state.appleLine)
                ForEach(state.speechRows) { row in
                    ModelRowView(row: row, actions: actions, pending: $pending)
                }
            } header: {
                Text(S.speechTitle)
            } footer: {
                LeavesMacCartouche(S.leavesMac)
            }
            Section {
                ForEach(state.cleanupRows) { row in
                    ModelRowView(row: row, actions: actions, pending: $pending)
                }
            } header: {
                Text(S.cleanupTitle)
            } footer: {
                LeavesMacCartouche(S.leavesMac)
            }
            if let title = state.downloadTitle {
                Section {
                    if let notice = state.downloadNotice {
                        SettingsLine(text: notice)
                    }
                    Button(title) { actions.downloadSelected() }
                        .buttonStyle(HaloButtonStyle(.secondary, size: .small))
                        .disabled(!state.downloadEnabled)
                }
            }
            Section {
                let storage = state.storage(adding: language)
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
        .confirmationDialog(
            pending?.title ?? "", isPresented: pendingPresented, titleVisibility: .visible
        ) {
            Button(pending?.confirmTitle ?? "", role: pending?.destructive == true ? .destructive : nil) {
                pending?.perform(actions)
                pending = nil
            }
            Button("Cancel", role: .cancel) { pending = nil }
        } message: {
            Text(pending?.message ?? "")
        }
        .confirmationDialog(
            removingLanguageModel?.confirmRemove.title ?? "", isPresented: removingPresented,
            titleVisibility: .visible
        ) {
            Button(removingLanguageModel?.confirmRemove.confirm ?? "", role: .destructive) {
                if let row = removingLanguageModel { languageActions.perform(.remove, row.id) }
                removingLanguageModel = nil
            }
            Button(LanguageModelsViewState.cancelTitle, role: .cancel) { removingLanguageModel = nil }
        } message: {
            Text(removingLanguageModel?.confirmRemove.message ?? "")
        }
        .confirmationDialog(S.discardQuestion, isPresented: discardingPresented, titleVisibility: .visible) {
            Button(S.discardTitle, role: .destructive) {
                // Only a language model's stopped download is discarded here; the speech rows discard their own.
                if let item = discarding { languageActions.perform(.discard, item.id) }
                discarding = nil
            }
            Button(LanguageModelsViewState.cancelTitle, role: .cancel) { discarding = nil }
        } message: {
            Text(discarding?.discardMessage ?? "")
        }
        .sheet(isPresented: $showsCatalog) {
            CatalogListView(
                rows: language?.catalogRows ?? [], labLine: language?.best?.labLine,
                download: { languageActions.perform(.download, $0) }, done: { showsCatalog = false })
        }
        .onChange(of: languageInput) { old, new in
            guard let new else { return }
            LanguageModelsAnnouncer.post(LanguageModelsViewState.announcements(from: old, to: new))
        }
    }

    private var language: LanguageModelsViewState? {
        languageInput.map(LanguageModelsViewState.make)
    }

    private var pendingPresented: Binding<Bool> {
        Binding(get: { pending != nil }, set: { if !$0 { pending = nil } })
    }

    private var discardingPresented: Binding<Bool> {
        Binding(get: { discarding != nil }, set: { if !$0 { discarding = nil } })
    }

    private var removingPresented: Binding<Bool> {
        Binding(get: { removingLanguageModel != nil }, set: { if !$0 { removingLanguageModel = nil } })
    }
}

private struct ModelRowView: View {
    let row: ModelsSettingsViewState.Row
    let actions: ModelsSettingsActions
    @Binding var pending: Pending?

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
            Text(row.revision)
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

    /// "Ready · 0.07 s on this Mac · 0.6 GB" with the time in Martian Mono; a failed check's sentence on its own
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
                    if let message = row.confirmDownload {
                        pending = .redownload(row, message)
                    } else {
                        actions.download(row.id)
                    }
                }
            }
            if row.showInFinder {
                Button("Show in Finder") { actions.showInFinder(row.id) }
            }
            if let title = row.removeTitle {
                Button(title) { pending = .remove(row) }
            }
        }
        .controlSize(.small)
    }
}

private enum Pending: Identifiable {
    case remove(ModelsSettingsViewState.Row)
    case redownload(ModelsSettingsViewState.Row, String)

    var id: String {
        switch self {
        case .remove(let row): "remove-\(row.id)"
        case .redownload(let row, _): "download-\(row.id)"
        }
    }

    var title: String {
        switch self {
        case .remove(let row):
            row.removeTitle == ModelsSettingsViewState.discardTitle
                ? ModelsSettingsViewState.discardQuestion : "Remove this model?"
        case .redownload: "Re-download this model?"
        }
    }

    var confirmTitle: String {
        switch self {
        case .remove(let row): row.removeTitle ?? "Remove"
        case .redownload: "Re-download"
        }
    }

    var message: String {
        switch self {
        case .remove(let row): row.confirmRemove
        case .redownload(_, let message): message
        }
    }

    var destructive: Bool {
        if case .remove = self { return true }
        return false
    }

    @MainActor func perform(_ actions: ModelsSettingsActions) {
        switch self {
        case .remove(let row): actions.remove(row.id)
        case .redownload(let row, _): actions.download(row.id)
        }
    }
}
