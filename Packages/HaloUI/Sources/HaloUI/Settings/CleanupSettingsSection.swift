import SwiftUI

/// The Dictation pane's Cleanup sections (add-dictation-cleanup D10): the toggles, Style as a radio group with each
/// option's description, the S1-mini profile line, then "Keep my wording in" with one row per installed app. A
/// control with no effect is disabled, not hidden. System controls tinted by graphite; nothing here is gold. The app
/// icons come from `appIcon`, which the App injects, so `HaloUI` reads no workspace.
struct CleanupSettingsSection: View {
    private typealias S = CleanupRowsState

    let state: CleanupRowsState
    let actions: DictationSettingsActions
    let appIcon: @MainActor (String) -> Image

    var body: some View {
        Section {
            Toggle(isOn: binding(state.enabled, actions.setCleanupEnabled)) {
                Text(S.enabledTitle)
                Text(S.enabledFootnote)
            }
            Picker(S.styleTitle, selection: binding(state.style, actions.setCleanupStyle)) {
                ForEach(S.Style.allCases) { style in
                    VStack(alignment: .leading, spacing: HaloTokens.Spacing.xxs) {
                        Text(style.title)
                        // The radio group dims only its titles, so a disabled description fades by itself.
                        Text(style.description)
                            .haloTextStyle(HaloTokens.Typography.callout)
                            .foregroundStyle(HaloTokens.Color.ink2.color)
                            .opacity(state.controlsEnabled ? 1 : 0.5)
                    }
                    .padding(.bottom, HaloTokens.Spacing.xs)
                    .tag(style)
                }
            }
            .pickerStyle(.radioGroup)
            .disabled(!state.controlsEnabled)
            Toggle(isOn: binding(state.lists, actions.setCleanupLists)) {
                dimmed(Text(S.listsTitle), state.listsEnabled)
                Text(S.listsFootnote)
            }
            .disabled(!state.listsEnabled)
            // The reason Format lists is off, directly under it.
            if let line = state.languageLine {
                SettingsLine(text: line)
            }
            Toggle(isOn: binding(state.matchContext, actions.setCleanupMatchContext)) {
                dimmed(Text(S.matchContextTitle), state.controlsEnabled)
                Text(S.matchContextFootnote)
            }
            .disabled(!state.controlsEnabled)
            LabeledContent {
                if state.offersDownload {
                    Button(S.downloadTitle, action: actions.downloadCleanupModel)
                }
            } label: {
                Text(S.profileName)
                Text(state.profileLine)
            }
        } header: {
            Text(S.title)
        }
        .id(S.sectionID)
        Section {
            ForEach(state.apps) { app in
                AppRow(app: app, icon: appIcon(app.iconKey), remove: actions.removeRulesOnlyApp)
            }
            // Push buttons: a borderless button in a grouped form draws in a secondary color that reads as disabled.
            HStack(spacing: HaloTokens.Spacing.sm) {
                Button(S.addAppTitle, action: actions.addRulesOnlyApp)
                Button(S.restoreDefaultsTitle, action: actions.restoreRulesOnlyDefaults)
                    .disabled(!state.isCustomized)
                Spacer(minLength: 0)
            }
        } header: {
            Text(S.appsTitle)
        } footer: {
            SettingsLine(text: S.appsFootnote)
        }
        .id(S.appsSectionID)
    }

    /// A grouped form does not dim a disabled toggle's title, so a control without effect dims it itself (the form
    /// draws the footnote in its own secondary color).
    private func dimmed(_ text: Text, _ enabled: Bool) -> Text {
        enabled ? text : text.foregroundStyle(HaloTokens.Color.ink3.color)
    }
}

/// One app in "Keep my wording in": its icon and name, then "Always" for a terminal or its own remove button.
private struct AppRow: View {
    let app: CleanupRowsState.App
    let icon: Image
    let remove: @MainActor @Sendable (String) -> Void

    var body: some View {
        HStack(spacing: HaloTokens.Spacing.sm) {
            icon
                .resizable()
                .frame(width: 20, height: 20)
                .accessibilityHidden(true)
            Text(app.name)
                .frame(maxWidth: .infinity, alignment: .leading)
            if app.isFixed {
                Text(CleanupRowsState.fixedCaption)
                    .haloTextStyle(HaloTokens.Typography.callout)
                    .foregroundStyle(HaloTokens.Color.ink2.color)
            } else {
                Button {
                    remove(app.id)
                } label: {
                    Image(systemName: "minus.circle")
                }
                .buttonStyle(.borderless)
                .help(app.removeLabel)
                .accessibilityLabel(app.removeLabel)
            }
        }
    }
}
