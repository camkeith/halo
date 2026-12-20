import HaloCore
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
                Text(S.enabledFootnote).foregroundStyle(HaloTokens.Color.ink2.color)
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
                footnote(S.listsFootnote, state.listsEnabled)
            }
            .disabled(!state.listsEnabled)
            // The reason Format lists is off, directly under it.
            if let line = state.languageLine {
                SettingsLine(text: line)
            }
            if !HaloEdition.isAppStore {
                Toggle(isOn: binding(state.matchContext, actions.setCleanupMatchContext)) {
                    dimmed(Text(S.matchContextTitle), state.controlsEnabled)
                    footnote(S.matchContextFootnote, state.controlsEnabled)
                }
                .disabled(!state.controlsEnabled)
            }
            LabeledContent {
                if state.offersDownload {
                    Button(S.downloadTitle, action: actions.downloadCleanupModel)
                }
            } label: {
                Text(S.profileName)
                Text(state.profileLine).foregroundStyle(HaloTokens.Color.ink2.color)
            }
        } header: {
            Text(S.title)
        }
        .id(S.sectionID)
        Section {
            ForEach(state.apps) { app in
                AppRow(
                    app: app, icon: appIcon(app.iconKey), enabled: state.appsEnabled,
                    remove: actions.removeRulesOnlyApp)
            }
            .disabled(!state.appsEnabled)
            // Push buttons: a borderless button in a grouped form draws in a secondary color that reads as disabled.
            HStack(spacing: HaloTokens.Spacing.sm) {
                Button(S.addAppTitle, action: actions.addRulesOnlyApp)
                    .disabled(!state.appsEnabled)
                Button(S.restoreDefaultsTitle, action: actions.restoreRulesOnlyDefaults)
                    .disabled(!state.restoreDefaultsEnabled)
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

    /// A toggle's second line, never brighter than its title.
    private func footnote(_ text: String, _ enabled: Bool) -> Text {
        Text(text).foregroundStyle((enabled ? HaloTokens.Color.ink2 : HaloTokens.Color.ink3).color)
    }
}

/// One app in "Keep my wording in": its icon and name, then "Always" for a terminal or its own remove button; dimmed
/// while cleanup is off.
private struct AppRow: View {
    let app: CleanupRowsState.App
    let icon: Image
    let enabled: Bool
    let remove: @MainActor @Sendable (String) -> Void

    var body: some View {
        HStack(spacing: HaloTokens.Spacing.sm) {
            icon
                .resizable()
                .frame(width: 20, height: 20)
                .accessibilityHidden(true)
                .opacity(enabled ? 1 : 0.5)
            // Dimmed like the Cleanup toggles' titles while cleanup is off.
            (enabled ? Text(app.name) : Text(app.name).foregroundStyle(HaloTokens.Color.ink3.color))
                .frame(maxWidth: .infinity, alignment: .leading)
            if app.isFixed {
                Text(CleanupRowsState.fixedCaption)
                    .haloTextStyle(HaloTokens.Typography.callout)
                    .foregroundStyle((enabled ? HaloTokens.Color.ink2 : HaloTokens.Color.ink3).color)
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
