import HaloCore
import SwiftUI

/// The Settings window's Dictation pane (add-dictation design.md D11, D14, add-notch-island Show Halo in): Status first and only when something
/// needs the user, then Shortcuts, Language, Cleanup and Microphone, in one grouped form that owns its scroll view and paints
/// `ground` under the toolbar. System controls tinted by graphite. The meter is an input level in ink, never gold:
/// gold means Halo is listening. The recorders come from `recorder`, which the App injects, so `HaloUI` has no
/// package dependency.
public struct DictationSettingsView: View {
    private typealias S = DictationSettingsViewState

    private let state: DictationSettingsViewState
    private let actions: DictationSettingsActions
    private let recorder: @MainActor (DictationSettingsViewState.Shortcut) -> AnyView
    private let appIcon: @MainActor (String) -> Image
    private let scrollTarget: String?
    /// The kind of writing whose sheet is open.
    @State private var editingStyle: WritingKind?

    /// `appIcon` draws a "Keep my wording in" row's icon from its `iconKey`. `scrollTarget` names a section id
    /// (`CleanupRowsState.sectionID`) whose top the pane scrolls to once its rows are measured. `openingStyle` opens
    /// one kind's Writing style sheet as the pane appears, for the learning notice's Show
    /// (add-writing-styles-and-languages D8).
    public init(
        state: DictationSettingsViewState, actions: DictationSettingsActions,
        recorder: @escaping @MainActor (DictationSettingsViewState.Shortcut) -> AnyView,
        appIcon: @escaping @MainActor (String) -> Image, scrollTarget: String? = nil,
        openingStyle: WritingKind? = nil
    ) {
        self.state = state
        self.actions = actions
        self.recorder = recorder
        self.appIcon = appIcon
        self.scrollTarget = scrollTarget
        _editingStyle = State(initialValue: openingStyle)
    }

    public var body: some View {
        ScrollViewReader { proxy in
            SettingsPane {
                if !state.statusRows.isEmpty {
                    Section(S.statusTitle) {
                        ForEach(state.statusRows) { row in StatusRowView(row: row, perform: actions.status) }
                    }
                }
                shortcuts
                LanguageSettingsSection(state: state, actions: actions, appIcon: appIcon)
                CleanupSettingsSection(state: state.cleanup, actions: actions, appIcon: appIcon)
                WritingStyleSection(state: state.writingStyle) { editingStyle = $0 }
                noField
                microphone
                learning
                notch
            }
            .sheet(item: $editingStyle) { kind in
                if let row = state.writingStyle.row(kind) {
                    WritingStyleSheet(row: row, actions: actions, appIcon: appIcon) { editingStyle = nil }
                }
            }
            .task {
                guard let scrollTarget else { return }
                // A grouped form estimates the heights of rows it has not drawn, so the second pass lands exactly.
                for _ in 0..<2 {
                    try? await Task.sleep(for: .milliseconds(300))
                    proxy.scrollTo(scrollTarget, anchor: .top)
                }
            }
        }
    }

    /// Where words go when no text field has focus, besides the clipboard (add-notes-editor D17).
    private var noField: some View {
        Section(S.noFieldTitle) {
            Toggle(isOn: binding(state.alsoAddToToday, actions.setAlsoAddToToday)) {
                Text(S.alsoAddToTodayTitle)
                Text(S.alsoAddToTodayLine).foregroundStyle(HaloTokens.Color.ink2.color)
            }
        }
        .id(S.noFieldSectionID)
    }

    private var learning: some View {
        Section(S.learningTitle) {
            Toggle(isOn: binding(state.learn, actions.setLearn)) {
                Text(S.learnTitle)
                Text(S.learnFootnote).foregroundStyle(HaloTokens.Color.ink2.color)
            }
            if !HaloEdition.isAppStore {
                Toggle(isOn: binding(state.screenNames, actions.setScreenNames)) {
                    Text(S.screenNamesTitle)
                    Text(S.screenNamesFootnote).foregroundStyle(HaloTokens.Color.ink2.color)
                }
            }
        }
    }

    /// The Notch rows (improve-notch-island D20). Each footer sits under its own row, so it reads with its control.
    private var notch: some View {
        Section(state.notchSectionTitle) {
            if state.showsShowHaloIn {
                Picker(selection: binding(state.showHaloIn, actions.setShowHaloIn)) {
                    ForEach(DictationSettingsViewState.HaloIn.allCases) { Text($0.title).tag($0) }
                } label: {
                    Text(S.showHaloInTitle)
                    Text(S.showHaloInFootnote)
                }
            }
            LabeledContent {
                recorder(.hideWhilePresenting)
            } label: {
                Text(S.presentingTitle)
                Text(state.presentingFootnote).foregroundStyle(HaloTokens.Color.ink2.color)
            }
            if state.showsNotchToggles {
                Picker(selection: binding(state.openNotch, actions.setOpenNotch)) {
                    ForEach(S.OpenNotch.allCases) { Text($0.title).tag($0) }
                } label: {
                    Text(S.openNotchTitle)
                    Text(state.openNotchFootnote)
                }
                Toggle(S.trackpadFeedbackTitle, isOn: binding(state.trackpadFeedback, actions.setTrackpadFeedback))
                Toggle(S.showLatencyTitle, isOn: binding(state.showLatency, actions.setShowLatency))
                Toggle(S.showLastDictationTitle, isOn: binding(state.showLastDictation, actions.setShowLastDictation))
                Toggle(
                    isOn: binding(
                        state.showRecentDictations && state.showRecentEnabled, actions.setShowRecentDictations)
                ) {
                    Text(S.showRecentTitle)
                    if !state.showRecentEnabled { Text(S.showRecentOffLine) }
                }
                .disabled(!state.showRecentEnabled)
            }
        }
    }

    private var shortcuts: some View {
        Section(S.shortcutsTitle) {
            Picker(S.keyTitle, selection: binding(state.key, actions.setKey)) {
                ForEach(S.Key.allCases) { Text($0.pickerTitle).tag($0) }
            }
            Picker(state.keyBehaviorTitle, selection: binding(state.keyBehavior, actions.setKeyBehavior)) {
                ForEach(S.KeyBehavior.allCases) { Text($0.title).tag($0) }
            }
            if state.showsControlOption {
                Toggle(isOn: binding(state.controlOption, actions.setControlOption)) {
                    Text(S.controlOptionTitle)
                    Text(S.controlOptionFootnote).foregroundStyle(HaloTokens.Color.ink2.color)
                }
            }
            if state.showsKeySpace { Toggle(S.keySpaceTitle, isOn: binding(state.keySpace, actions.setKeySpace)) }
            Toggle(isOn: binding(state.commands, actions.setCommands)) {
                Text(S.commandsTitle)
                Text(state.commandsFootnote).foregroundStyle(HaloTokens.Color.ink2.color)
            }
            .id(S.commandsRowID)
            if state.commands, state.commandsNeedModel {
                SettingsActionLine(
                    text: S.commandsNeedModelLine, title: S.openModelsTitle, action: actions.openModels)
            }
            if let globe = state.globeLine {
                SettingsActionLine(
                    text: globe, title: S.openKeyboardSettingsTitle, action: actions.openKeyboardSettings)
            }
            ForEach(S.Shortcut.allCases) { shortcut in
                LabeledContent {
                    recorder(shortcut)
                } label: {
                    Text(shortcut.title)
                    if let footnote = shortcut.footnote {
                        Text(footnote).foregroundStyle(HaloTokens.Color.ink2.color)
                    }
                }
            }
            LabeledContent(S.cancelTitle, value: S.cancelValue)
            // A push button: a borderless button in a grouped form draws in a secondary color that reads as disabled.
            HStack {
                Button(S.showAllShortcutsTitle, action: actions.showAllShortcuts)
                Spacer(minLength: 0)
            }
        }
    }

    private var microphone: some View {
        Section {
            MicrophonePicker(choice: state.microphoneChoice, select: actions.setMicrophone)
            if let line = state.microphoneLine {
                SettingsLine(text: line)
            }
            if state.showsMeter {
                LevelMeterView(level: state.level, listening: state.meterListens)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        } footer: {
            SettingsLine(text: S.microphoneFooter)
        }
    }
}

/// One Status row: the glyph, the sentence and its one action.
private struct StatusRowView: View {
    let row: DictationSettingsViewState.StatusRow
    let perform: @MainActor @Sendable (DictationSettingsViewState.StatusAction) -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: HaloTokens.Spacing.sm) {
            StatusGlyph(row.status).alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4 }
            Text(row.text).haloTextStyle(HaloTokens.Typography.body).foregroundStyle(HaloTokens.Color.ink.color)
                .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
            if let action = row.action { Button(action.title) { perform(action) } }
        }
    }
}

/// A binding over a value state and its setter: the App writes the setting, and the next state carries it.
@MainActor func binding<Value>(_ value: Value, _ set: @escaping @MainActor @Sendable (Value) -> Void) -> Binding<Value>
{ Binding(get: { value }, set: { set($0) }) }
