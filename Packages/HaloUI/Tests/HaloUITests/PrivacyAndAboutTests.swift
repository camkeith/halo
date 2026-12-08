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

    @MainActor @Test func aboutNamesHaloLicenseAndTheCorrectedAcknowledgements() {
        #expect(AboutSettingsView.copyrightLine == "Copyright 2026 CSK Venture Holdings, Inc.")
        let line = AboutSettingsView.licenseLine
        #expect(line.contains("PolyForm Small Business License 1.0.0"))
        #expect(line.contains("fewer than 100"))
        #expect(line.contains("1,000,000 USD (2019)"))
        #expect(line.contains("commercial license"))
        // Personal use comes from the Terms of Service, not from the PolyForm license.
        #expect(line.contains("Terms of Service also allow personal use"))
        #expect(!line.contains("free for personal use"))
        #expect(AboutSettingsView.licenseTitle == "License text on GitHub")
        #expect(AboutSettingsView.licensingTitle == "Free use and commercial licenses on GitHub")

        let software = AboutSettingsViewState.software
        func detail(_ name: String) -> String? { software.first { $0.name == name }?.detail }
        #expect(detail("mlx-swift")?.hasPrefix("MIT") == true)
        #expect(detail("mlx-swift")?.contains("Apache") == false)
        #expect(detail("GRDB")?.hasPrefix("MIT") == true)
        #expect(detail("SQLCipher")?.hasPrefix("BSD 3-Clause") == true)
        #expect(detail("swift-crypto")?.hasPrefix("Apache License 2.0") == true)
        // swift-asn1 is resolved only for swift-crypto's CryptoExtras, which no Halo target links.
        #expect(detail("swift-asn1") == nil)
        #expect(detail("EventSource")?.hasPrefix("MIT") == true)
        #expect(detail("Swift Numerics")?.hasPrefix("Apache License 2.0") == true)
        #expect(Set(software.map(\.id)).count == software.count)
    }

    @Test func generalStatesAppearanceAndTheMenuBarWithoutAControlForEither() {
        #expect(GeneralSettingsViewState.appearanceLine.contains("system appearance"))
        #expect(GeneralSettingsViewState.menuBarLine.contains("menu bar"))
        #expect(GeneralSettingsViewState.rerunConfirm.contains("models"))
    }
}
