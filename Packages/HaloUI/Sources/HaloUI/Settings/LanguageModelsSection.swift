import SwiftUI

/// The Language models section and the Best for this Mac block of Settings › Models (add-llm-service D16), inside the
/// pane's grouped form. Rows use the Speech rows' anatomy and inline buttons: no radio, no overflow menu, no details
/// popover. State is a glyph plus ink; progress is graphite; gold appears only in a verified hallmark.
struct LanguageModelsSection: View {
    private typealias S = LanguageModelsViewState

    let state: LanguageModelsViewState
    let actions: LanguageModelsActions
    let selectedID: String?
    @Binding var removing: LanguageModelsViewState.Row?
    @Binding var showsCatalog: Bool
    /// The models someone added and Add a Model... (add-model-browser D7); nil without them.
    var added: AddedModelsViewState? = nil
    var addedActions = LanguageModelsActions()
    var addModel: @MainActor () -> Void = {}

    /// Add a Model... keeps the section on screen before any language model is.
    private var showsSection: Bool {
        state.showsSection || added.map { $0.offersAdding || !$0.rows.isEmpty } == true
    }

    var body: some View {
        if showsSection {
            Section {
                if let pick = state.pickRow {
                    PickRowView(pick: pick, actions: actions)
                }
                ForEach(state.rows) { row in
                    LanguageModelRowView(
                        row: row, actions: actions, selected: row.id == selectedID, removing: $removing
                    )
                    .id(row.id)
                }
                if let added {
                    ForEach(added.rows) { row in
                        LanguageModelRowView(row: row, actions: addedActions, selected: false, removing: $removing)
                            .id(row.id)
                    }
                    if added.offersAdding {
                        SettingsActionLine(
                            text: AddedModelsViewState.addLine, title: AddedModelsViewState.addTitle, action: addModel)
                    }
                }
            } header: {
                VStack(alignment: .leading, spacing: HaloTokens.Spacing.xxs) {
                    Text(S.sectionTitle)
                    Text(S.caption)
                        .haloTextStyle(HaloTokens.Typography.callout)
                        .foregroundStyle(HaloTokens.Color.ink2.color)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } footer: {
                if let downloadNotice = state.downloadNotice {
                    SettingsLine(text: downloadNotice)
                } else if state.showsLeavesMac || added?.showsLeavesMac == true {
                    LeavesMacCartouche(ModelsSettingsViewState.leavesMac)
                }
            }
        }
        if let best = state.best {
            Section {
                if let lead = best.lead {
                    BestLeadView(
                        lead: lead, popover: best.useAsMainID.flatMap { id in state.rows.first { $0.id == id } },
                        actions: actions)
                }
                ForEach(best.rows) { row in
                    BestRowView(row: row) { actions.perform(.download, $0) }
                }
                if let more = best.moreLine {
                    SettingsActionLine(text: more, title: S.seeAll) { showsCatalog = true }
                }
                SettingsLine(text: best.labLine)
            } header: {
                Text(S.bestTitle)
            } footer: {
                LeavesMacCartouche(ModelsSettingsViewState.leavesMac)
            }
        }
    }
}

/// One language model row: Martian Mono name and the fixed state column, then status, size and fit, the revision and
/// the verified hallmark, then the inline buttons.
private struct LanguageModelRowView: View {
    let row: LanguageModelsViewState.Row
    let actions: LanguageModelsActions
    let selected: Bool
    @Binding var removing: LanguageModelsViewState.Row?
    @State private var switching = false

    var body: some View {
        VStack(alignment: .leading, spacing: HaloTokens.Spacing.xs) {
            if selected {
                SettingsLine(text: LanguageModelsViewState.pickRecommendation)
            }
            HStack(alignment: .firstTextBaseline, spacing: HaloTokens.Spacing.sm) {
                Text(row.name)
                    .haloTextStyle(HaloTokens.Typography.monoCode)
                    .foregroundStyle(HaloTokens.Color.ink.color)
                    .lineLimit(1)
                    .layoutPriority(1)
                Spacer(minLength: HaloTokens.Spacing.sm)
                StateColumn(state: row.state)
            }
            if let progress = row.progress {
                ProgressView(value: progress)
                    .progressViewStyle(.linear)
                    .controlSize(.small)
                    .tint(HaloTokens.Color.graphite.color)
                    .accessibilityHidden(true)
            }
            if !row.detail.isEmpty {
                SettingsLine(text: row.detail)
            }
            HStack(alignment: .center, spacing: HaloTokens.Spacing.sm) {
                Text(row.size)
                    .haloTextStyle(HaloTokens.Typography.callout)
                    .foregroundStyle(HaloTokens.Color.ink2.color)
                Text("Revision \(row.revision)")
                    .haloTextStyle(HaloTokens.Typography.monoMeta)
                    .foregroundStyle(HaloTokens.Color.ink2.color)
                    .accessibilityLabel("Revision \(row.revisionFull)")
                if let hallmark = row.hallmark {
                    HallmarkView(text: hallmark)
                }
            }
            if !row.actions.isEmpty {
                HStack(spacing: HaloTokens.Spacing.sm) {
                    ForEach(row.actions, id: \.self) { action in
                        button(action)
                    }
                }
                .controlSize(.small)
            }
        }
        .padding(.vertical, HaloTokens.Spacing.xxs)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityActions {
            ForEach(row.actions, id: \.self) { action in
                Button(action.title) { perform(action) }
            }
        }
    }

    private var accessibilityLabel: String {
        guard selected else { return row.accessibilityLabel }
        return "\(row.accessibilityLabel), \(LanguageModelsViewState.pickRecommendation)"
    }

    @ViewBuilder private func button(_ action: LanguageModelsViewState.Action) -> some View {
        if action == .useAsMain, let popover = row.popover {
            Button(action.title) { switching = true }
                .buttonStyle(.bordered)
                .popover(isPresented: $switching, arrowEdge: .bottom) {
                    SwitchConfirmView(
                        popover: popover, cancel: { switching = false },
                        confirm: {
                            switching = false
                            actions.switchTo(row.id)
                        })
                }
        } else {
            Button(action.title) { perform(action) }
        }
    }

    private func perform(_ action: LanguageModelsViewState.Action) {
        switch action {
        case .remove: removing = row
        case .useAsMain: switching = true
        default: actions.perform(action, row.id)
        }
    }
}

/// The fixed state column: a glyph in ink-2 (the warning glyph for a problem) and the words in ink.
private struct StateColumn: View {
    let state: LanguageModelsViewState.StateWords

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: HaloTokens.Spacing.xs) {
            Image(systemName: state.symbol)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle((state.attention ? HaloTokens.Color.warning : HaloTokens.Color.ink2).color)
                .frame(width: 14)
                .accessibilityHidden(true)
            Text(state.words)
                .haloTextStyle(HaloTokens.Typography.callout)
                .foregroundStyle(HaloTokens.Color.ink.color)
                .multilineTextAlignment(.trailing)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// The no-model row: Halo's pick as a checkbox row, the recommendation and the button that names the download.
private struct PickRowView: View {
    let pick: LanguageModelsViewState.PickRow
    let actions: LanguageModelsActions

    var body: some View {
        if let line = pick.recommendation {
            SettingsLine(text: line)
        }
        ModelCheckRow(name: pick.name, detail: pick.detail, checked: pick.checked) { actions.togglePick() }
        Button(pick.downloadTitle) { actions.downloadPick() }
            .buttonStyle(HaloButtonStyle(.secondary, size: .small))
            .disabled(!pick.downloadEnabled)
    }
}

/// The Best block's lead sentence, with Use as Main Model... when Best is on disk but not the main model.
private struct BestLeadView: View {
    let lead: String
    let popover: LanguageModelsViewState.Row?
    let actions: LanguageModelsActions
    @State private var switching = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: HaloTokens.Spacing.md) {
            Text(lead)
                .haloTextStyle(HaloTokens.Typography.body)
                .foregroundStyle(HaloTokens.Color.ink.color)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let row = popover, let content = row.popover {
                Button(LanguageModelsViewState.Action.useAsMain.title) { switching = true }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .popover(isPresented: $switching, arrowEdge: .bottom) {
                        SwitchConfirmView(
                            popover: content, cancel: { switching = false },
                            confirm: {
                                switching = false
                                actions.switchTo(row.id)
                            })
                    }
            }
        }
    }
}

/// A Best or catalog row: name, evidence words, and one trailing column with the install state or Download.
struct BestRowView: View {
    let row: LanguageModelsViewState.BestRow
    let download: @MainActor (String) -> Void

    var body: some View {
        HStack(alignment: .center, spacing: HaloTokens.Spacing.md) {
            VStack(alignment: .leading, spacing: HaloTokens.Spacing.xxs) {
                Text(row.name)
                    .haloTextStyle(HaloTokens.Typography.monoCode)
                    .foregroundStyle(HaloTokens.Color.ink.color)
                    .lineLimit(1)
                Text(row.evidence)
                    .haloTextStyle(HaloTokens.Typography.callout)
                    .foregroundStyle(HaloTokens.Color.ink2.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Group {
                if let state = row.installState {
                    Text(state)
                        .haloTextStyle(HaloTokens.Typography.callout)
                        .foregroundStyle(HaloTokens.Color.ink.color)
                } else if row.canDownload {
                    Button(LanguageModelsViewState.Action.download.title) { download(row.id) }
                }
            }
            .frame(minWidth: 96, alignment: .trailing)
        }
        .frame(minHeight: HaloTokens.Layout.compactRow)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(row.accessibilityLabel)
        .accessibilityActions {
            if row.canDownload {
                Button(LanguageModelsViewState.Action.download.title) { download(row.id) }
            }
        }
    }
}

/// Posts a VoiceOver announcement for each stage change (D16); never a percentage.
enum LanguageModelsAnnouncer {
    @MainActor static func post(_ texts: [String]) {
        for text in texts {
            NSAccessibility.post(
                element: NSApplication.shared, notification: .announcementRequested,
                userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
        }
    }
}
