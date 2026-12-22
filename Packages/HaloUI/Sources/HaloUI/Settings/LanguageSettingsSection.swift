import SwiftUI

/// The Dictation pane's Language sections (add-dictation D11, add-writing-styles-and-languages D7): the main language,
/// the ones the owner also dictates in, and, once Halo remembers one, the language of each app. The app icons come
/// from `appIcon`, which the App injects, so `HaloUI` reads no workspace.
struct LanguageSettingsSection: View {
    private typealias S = DictationSettingsViewState

    let state: DictationSettingsViewState
    let actions: DictationSettingsActions
    let appIcon: @MainActor (String) -> Image

    var body: some View {
        Section {
            Picker(S.languageTitle, selection: binding(state.language, actions.setLanguage)) {
                options(state.languages)
            }
            if let line = state.languageLine { availability(line, offersDownload: state.showsDownloadModels) }
        } footer: {
            if state.addedLanguages.isEmpty { SettingsLine(text: state.languageFooterText) }
        }
        .id(S.languageSectionID)
        Section {
            ForEach(state.addedLanguages) { language in
                VStack(alignment: .leading, spacing: HaloTokens.Spacing.xs) {
                    HStack(spacing: HaloTokens.Spacing.sm) {
                        Text(language.name).frame(maxWidth: .infinity, alignment: .leading)
                        RemoveRowButton(label: language.removeLabel) { actions.removeLanguage(language.id) }
                    }
                    if let line = language.line {
                        availability(line, offersDownload: state.addedLanguageOfferingDownload == language.id)
                    }
                }
            }
            HStack {
                Menu(S.addLanguageTitle) {
                    let addable = state.addableLanguages
                    ForEach(addable.filter { !$0.beta }) { add($0) }
                    let beta = addable.filter(\.beta)
                    if !beta.isEmpty { Section(S.betaTitle) { ForEach(beta) { add($0) } } }
                }
                .fixedSize()
                .disabled(state.addableLanguages.isEmpty)
                Spacer(minLength: 0)
            }
        } header: {
            Text(S.addedLanguagesTitle)
        } footer: {
            if !state.addedLanguages.isEmpty { SettingsLine(text: state.languageFooterText) }
        }
        if !state.appLanguages.isEmpty { remembered }
    }

    private var remembered: some View {
        Section {
            ForEach(state.appLanguages) { app in
                HStack(spacing: HaloTokens.Spacing.sm) {
                    appIcon(app.iconKey)
                        .resizable()
                        .frame(width: 20, height: 20)
                        .accessibilityHidden(true)
                    Text(app.name).frame(maxWidth: .infinity, alignment: .leading)
                    Picker(app.name, selection: binding(app.language, { actions.setAppLanguage(app.id, $0) })) {
                        options(state.ownLanguages)
                    }
                    .labelsHidden()
                    .fixedSize()
                    RemoveRowButton(label: app.removeLabel) { actions.forgetAppLanguage(app.id) }
                }
            }
        } header: {
            Text(S.appLanguagesTitle)
        } footer: {
            SettingsLine(text: S.appLanguagesFooter)
        }
    }

    /// The picker's rows: the full languages, then the beta ones under their header.
    @ViewBuilder private func options(_ languages: [DictationSettingsViewState.Language]) -> some View {
        ForEach(languages.filter { !$0.beta }) { Text($0.name).tag($0.id) }
        let beta = languages.filter(\.beta)
        if !beta.isEmpty { Section(S.betaTitle) { ForEach(beta) { Text($0.name).tag($0.id) } } }
    }

    private func add(_ language: DictationSettingsViewState.Language) -> some View {
        Button(language.name) { actions.addLanguage(language.id) }
    }

    @ViewBuilder private func availability(_ line: String, offersDownload: Bool) -> some View {
        if offersDownload {
            SettingsActionLine(text: line, title: S.downloadModelsTitle, action: actions.downloadModels)
        } else {
            SettingsLine(text: line)
        }
    }
}

/// A row's remove button, with its name for VoiceOver and the help tag.
struct RemoveRowButton: View {
    let label: String
    let action: @MainActor () -> Void

    var body: some View {
        Button(action: action) { Image(systemName: "minus.circle") }
            .buttonStyle(.borderless)
            .help(label)
            .accessibilityLabel(label)
    }
}
