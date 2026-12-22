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
        // Add a Model asks huggingface.co too, and Offline stops it (add-model-browser D11).
        #expect(PrivacySettingsViewState.leavesDetail.contains("Search, Show Popular or Review in Add a Model"))
        #expect(PrivacySettingsViewState.offlineDetail.contains("model downloads, searches and lookups"))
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

    @MainActor @Test func aboutNamesHaloLicenseAndTheCorrectedAcknowledgements() {
        #expect(AboutSettingsView.copyrightLine == "Copyright 2026 CSK Venture Holdings, Inc.")
        let line = AboutSettingsView.licenseLine
        #expect(line.contains("CSK Venture Holdings, Inc., a Delaware corporation"))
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
        // Sparkle ships only in the Distribution app; About lists it beside its bundled notice.
        #expect(detail("Sparkle") == nil)
        #expect(AboutSettingsViewState.sparkle.detail.hasPrefix("MIT"))
        #expect(!software.map(\.id).contains(AboutSettingsViewState.sparkle.id))
    }

    @Test func generalStatesAppearanceAndTheMenuBarWithoutAControlForEither() {
        #expect(GeneralSettingsViewState.appearanceLine.contains("system appearance"))
        #expect(GeneralSettingsViewState.menuBarLine.contains("menu bar"))
        #expect(GeneralSettingsViewState.rerunConfirm.contains("models"))
    }

    /// The Terms say Settings › About names the components included in the app (update-legal-terms, audit round 6,
    /// finding 4), so About lists every component in LICENSING.md's table that ships, with its license.
    @Test func aboutCreditsEveryShippedComponentWithItsLicense() {
        let rows = Dictionary(uniqueKeysWithValues: AboutSettingsViewState.software.map { ($0.name, $0.detail) })
        let expected = [
            "KeyboardShortcuts": "MIT", "FluidAudio": "Apache License 2.0", "mlx-swift": "MIT",
            "Swift Numerics": "Apache License 2.0", "swift-huggingface": "Apache License 2.0",
            "swift-crypto": "Apache License 2.0", "EventSource": "MIT", "GRDB": "MIT",
            "SQLCipher": "BSD 3-Clause", "llama.cpp and ggml": "MIT",
        ]
        for (name, license) in expected {
            #expect(rows[name]?.hasPrefix(license) == true, "\(name)")
        }
    }

    /// This build does not record in the background, and the pane does not promise how long transcripts are kept
    /// (the Privacy Policy states the planned 90 days; update-legal-terms, audit round 6, finding 5).
    @Test func alwaysOnPaneSaysThisBuildDoesNotRecordInTheBackground() {
        #expect(!AlwaysOnSettingsViewState.footer.localizedStandardContains("transcript"))
        #expect(AlwaysOnSettingsViewState.note.contains("This build does not record in the background."))
        #expect(!AlwaysOnSettingsViewState.note.contains("starts from Halo"))
    }

    /// Settings › Privacy says what personalization keeps and reads (add-personalization D16, D18).
    @Test func privacyStatesWhatPersonalizationKeeps() {
        #expect(
            PrivacySettingsViewState.personalizationLine
                == "Dictionary, snippets and learned spellings are kept in your encrypted library. Names and text "
                + "Halo reads on screen are used for that dictation only; nothing read is kept unless it ends up in "
                + "your dictated text.")
    }

    /// About lists the word-boosting model's CC-BY-4.0 attribution as the App supplies it from the registry.
    @MainActor @Test func aboutCreditsTheBoostingModel() {
        let state = AboutSettingsViewState(
            version: "0.1.0", build: "1",
            models: [
                AboutSettingsViewState.Credit(
                    id: "parakeet-ctc-110m-coreml", name: "Parakeet CTC 110M",
                    detail: "CC-BY-4.0. Parakeet CTC 110M by NVIDIA (nvidia/parakeet-tdt_ctc-110m), Core ML "
                        + "conversion by FluidInference. CC BY 4.0.")
            ])
        #expect(state.models.map(\.name) == ["Parakeet CTC 110M"])
        #expect(state.models[0].detail.hasPrefix("CC-BY-4.0."))
    }
}
