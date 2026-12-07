import HaloUI
import Testing

@Suite struct PrivacyAndAboutTests {
    @Test func privacyListsOnlyThePermissionsThatExist() throws {
        let state = PrivacySettingsViewState.make(
            PrivacySettingsInput(
                microphoneWords: "Allowed", microphoneStatus: .ready, typingName: "Accessibility",
                typingWords: "Allowed", typingStatus: .ready, inputMonitoringWords: "Not allowed",
                inputMonitoringStatus: .attention,
                hotkeyLine: "Halo can still notice the Fn key through typing permission."))
        #expect(state.permissions.map(\.name) == ["Microphone", "Accessibility", "Input Monitoring"])
        #expect(!state.permissions.contains { $0.name.localizedStandardContains("Meeting") })
        #expect(PrivacySettingsViewState.leavesDetail.contains("huggingface.co"))
        #expect(!PrivacySettingsViewState.leavesDetail.localizedStandardContains("update"))
        #expect(state.hotkeyLine != nil)
    }

    @MainActor @Test func aboutNamesTheFontLicensesAndTheNamingClauseIsAModelRowTheAppSupplies() {
        let software = AboutSettingsViewState.software.map(\.detail).joined(separator: " ")
        #expect(software.contains("SIL Open Font License 1.1"))
        #expect(software.contains("MIT"))
        #expect(software.contains("Apache License 2.0"))
        // The language model service's libraries (add-llm-service review finding).
        let names = Set(AboutSettingsViewState.software.map(\.name))
        #expect(
            names.isSuperset(of: ["mlx-swift-lm", "swift-transformers", "swift-jinja", "swift-collections", "yyjson"]))
        // llama.cpp is statically linked into HaloSpeech.xpc, which carries its MIT notice (smoke check 17).
        #expect(
            AboutSettingsViewState.software.contains { $0.name.hasPrefix("llama.cpp") && $0.detail.hasPrefix("MIT") })
        let state = AboutSettingsViewState(
            version: "0.1.0", build: "1",
            models: [
                AboutSettingsViewState.Credit(
                    id: "s1", name: "S1-mini",
                    detail: "Apache-2.0 with an additional naming term. S1-mini by Superwhisper.")
            ])
        #expect(state.versionLine == "Version 0.1.0 (1)")
        #expect(state.models[0].detail.contains("S1-mini by Superwhisper"))
        #expect(AboutSettingsView.sourceTitle.contains("GitHub"))
    }

    @Test func generalStatesAppearanceAndTheMenuBarWithoutAControlForEither() {
        #expect(GeneralSettingsViewState.appearanceLine.contains("system appearance"))
        #expect(GeneralSettingsViewState.menuBarLine.contains("menu bar"))
        #expect(GeneralSettingsViewState.rerunConfirm.contains("models"))
    }
}
