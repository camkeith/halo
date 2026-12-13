import Foundation
import HaloUI
import Testing

@Suite struct ModelsSettingsViewStateTests {
    private func model(
        id: String = "speech", name: String = "Parakeet Ultra", kind: ModelsSettingsInput.Kind = .speech,
        role: String = "Dictation", bytes: Int64 = 632_000_000, required: String? = "Halo needs it.",
        inUse: Bool = true, phase: ModelsSettingsInput.Phase = .ready, recommended: Bool = false,
        checked: Bool = true, check: ModelsSettingsInput.Check = .none
    ) -> ModelsSettingsInput.Model {
        ModelsSettingsInput.Model(
            id: id, name: name, kind: kind, role: role, bytes: bytes,
            revision: "95eaa59a39d4394f047a4dc5cce480388a60d1b6", hallmark: "on this Mac · SHA-256 315ba01f",
            requiredReason: required, inUse: inUse, phase: phase, recommended: recommended, checked: checked,
            check: check)
    }

    private func input(
        free: Int64 = 120_000_000_000, choice: ModelsSettingsViewState.SpeechChoice = .automatic,
        pinApplied: Bool = false, english: Bool = true, routed: String? = "Parakeet Ultra",
        models: [ModelsSettingsInput.Model], memoryKnown: Bool = true, routedAround: String? = nil
    ) -> ModelsSettingsInput {
        ModelsSettingsInput(
            chip: "Apple M4 Max", memoryBytes: 51_539_607_552, freeBytes: free, choice: choice,
            pinApplied: pinApplied, languageName: english ? "English" : "German", languageIsEnglish: english,
            routedName: routed, appleLanguageNames: ["English", "German"], models: models,
            memoryKnown: memoryKnown, routedAroundName: routedAround)
    }

    @Test func memoryIsMarketedAndModelSizesAreDecimal() {
        #expect(ModelsSettingsViewState.ByteWords.memory(51_539_607_552) == "48 GB")
        #expect(ModelsSettingsViewState.ByteWords.gigabytes(632_000_000) == "0.6 GB")
        #expect(ModelsSettingsViewState.ByteWords.gigabytes(12_400_000_000) == "12 GB")
    }

    @Test func aReadyRequiredModelKeepsItsHallmarkAndCannotBeRemoved() {
        let state = ModelsSettingsViewState.make(input(models: [model()]))
        let row = state.speechRows[0]
        #expect(row.hallmark == "on this Mac · SHA-256 315ba01f")
        #expect(row.inUse)
        #expect(row.removeTitle == "Remove")
        #expect(!row.removeEnabled)
        #expect(row.removeReason == "Halo needs it.")
        #expect(row.downloadTitle == "Re-download")
        #expect(row.confirmDownload?.contains("huggingface.co") == true)
        #expect(row.fit == "Fits this Mac. It runs on this Mac's processors.")
        #expect(state.macLine == "Apple M4 Max · 48 GB memory · 120 GB free")
        #expect(state.speechLine == "Automatic. English uses Parakeet Ultra.")
    }

    @Test func cleanupNamesTheStepThatHasNotShipped() {
        let cleanup = model(
            id: "cleanup", name: "S1-mini", kind: .cleanup, role: "Cleanup", required: "Halo keeps S1-mini.")
        let state = ModelsSettingsViewState.make(input(models: [cleanup]))
        #expect(state.cleanupRows[0].fit == "Fits this Mac. Cleans up English dictation.")
        #expect(state.speechRows.isEmpty)
    }

    @Test func aMissingModelNeedsDiskSpaceInWords() {
        let missing = model(required: nil, inUse: false, phase: .missing)
        let state = ModelsSettingsViewState.make(input(free: 100_000_000, models: [missing]))
        #expect(state.speechRows[0].fit.contains("Needs"))
        #expect(state.speechRows[0].showsCheckbox)
        #expect(state.speechRows[0].downloadTitle == nil)
        #expect(state.speechRows[0].hallmark == nil)
        #expect(state.speechRows[0].confirmDownload == nil)
        #expect(state.downloadTitle == "Download 1 model (632.0 MB)")
    }

    @Test func defaultChecksNameTheRecommendationAndAnUncheckedModelDropsOut() {
        let speech = model(
            id: "parakeet-ultra-coreml", name: "Parakeet Ultra", bytes: 632_162_964, required: nil, inUse: false,
            phase: .missing, recommended: true, checked: true)
        let cleanup = model(
            id: "s1-mini-q4km", name: "S1-mini", kind: .cleanup, role: "Cleanup", bytes: 484_232_348, required: nil,
            inUse: false, phase: .missing, recommended: true, checked: true)
        let matched = ModelsSettingsViewState.make(input(models: [speech, cleanup], memoryKnown: true))
        #expect(matched.recommendationLine == "Recommended for this Mac.")
        #expect(matched.downloadTitle == "Download 2 models (1.1 GB)")
        #expect(matched.downloadEnabled)
        #expect(matched.speechRows[0].showsCheckbox)
        #expect(matched.speechRows[0].checked)
        #expect(matched.speechRows[0].downloadTitle == nil)
        #expect(matched.cleanupRows[0].checkDetail == "Cleanup · 484.2 MB")

        let cleared = model(
            id: "s1-mini-q4km", name: "S1-mini", kind: .cleanup, role: "Cleanup", bytes: 484_232_348, required: nil,
            inUse: false, phase: .missing, recommended: true, checked: false)
        let changed = ModelsSettingsViewState.make(input(models: [speech, cleared], memoryKnown: true))
        #expect(changed.recommendationLine == nil)
        #expect(changed.downloadTitle == "Download 1 model (632.2 MB)")
        #expect(!changed.cleanupRows[0].checked)

        let empty = ModelsSettingsViewState.make(
            input(models: [
                model(
                    id: "parakeet-ultra-coreml", bytes: 632_162_964, required: nil, inUse: false, phase: .missing,
                    recommended: true, checked: false)
            ]))
        #expect(empty.downloadTitle == "Select a model")
        #expect(!empty.downloadEnabled)
        #expect(empty.recommendationLine == nil)
    }

    @Test func offlineChecklistKeepsTheSelectionAndExplainsDownloadAvailability() {
        var facts = input(models: [
            model(phase: .missing), model(id: "cleanup", kind: .cleanup, phase: .missing),
        ])
        facts.modelDownloadsOffline = true
        let offline = ModelsSettingsViewState.make(facts)
        #expect(offline.speechRows[0].checked)
        #expect(offline.cleanupRows[0].checked)
        #expect(!offline.downloadEnabled)
        #expect(offline.downloadNotice == ModelDownloadCopy.offlineLine)

        facts.models[0].checked = false
        facts.models[1].checked = false
        let cleared = ModelsSettingsViewState.make(facts)
        #expect(cleared.downloadTitle == "Select a model")
        #expect(!cleared.downloadEnabled)
        #expect(cleared.downloadNotice == ModelDownloadCopy.offlineLine)

        facts.models[1].checked = true
        facts.modelDownloadsOffline = false
        let online = ModelsSettingsViewState.make(facts)
        #expect(!online.speechRows[0].checked)
        #expect(online.cleanupRows[0].checked)
        #expect(online.downloadEnabled)
        #expect(online.downloadNotice == nil)
    }

    @Test func offlineNoticeAppearsOnlyWhenThereIsAChecklist() {
        var facts = input(models: [model(phase: .ready)])
        facts.modelDownloadsOffline = true
        let installed = ModelsSettingsViewState.make(facts)
        #expect(installed.downloadTitle == nil)
        #expect(installed.downloadNotice == nil)
        #expect(!installed.downloadEnabled)
    }

    @Test func v2PinOnGermanSaysEnglishOnly() {
        let state = ModelsSettingsViewState.make(
            input(choice: .parakeetV2, english: false, routed: "Parakeet Ultra", models: []))
        #expect(state.speechLine == "Parakeet TDT v2 covers English only. German uses Parakeet Ultra.")
    }

    @Test func anAppliedPinNamesTheEngineInUse() {
        let state = ModelsSettingsViewState.make(
            input(choice: .ultra, pinApplied: true, routed: "Parakeet Ultra", models: []))
        #expect(state.speechLine == "Parakeet Ultra is in use for English.")
    }

    @Test func thePaneDoesNotOfferSearchOrALeaderboard() {
        let state = ModelsSettingsViewState.make(input(models: [model()]))
        let text = state.speechLine + state.appleLine + state.storageLine + state.speechRows[0].fit
        #expect(!text.localizedStandardContains("search"))
        #expect(!text.localizedStandardContains("leaderboard"))
        #expect(!text.localizedStandardContains("Get Models"))
        #expect(
            ModelsSettingsViewState.leavesMac == "Downloads leave this Mac: huggingface.co and its download network.")
    }

    /// The word-boosting row (add-personalization D16): labelled for what it does, an unchecked checkbox row while
    /// it is not downloaded, outside the recommendation; once installed, size, revision and hallmark like the others.
    @Test func theBoostingRowStartsUncheckedOutsideTheRecommendation() {
        let ultra = model(id: "parakeet-ultra-coreml", required: nil, inUse: false, phase: .missing, recommended: true)
        let boosting = model(
            id: "parakeet-ctc-110m-coreml", name: ModelsSettingsViewState.boostingName,
            role: ModelsSettingsViewState.boostingRole, bytes: 102_802_455, required: nil, inUse: false,
            phase: .missing, recommended: false, checked: false)
        let state = ModelsSettingsViewState.make(input(models: [ultra, boosting]))
        let row = state.speechRows[1]
        #expect(row.name == "Word boosting (Parakeet CTC 110M)")
        #expect(row.showsCheckbox)
        #expect(!row.checked)
        #expect(row.checkDetail == "Dictionary words · 102.8 MB")
        #expect(row.removeEnabled)
        #expect(state.recommendationLine == "Recommended for this Mac.")
        #expect(state.downloadTitle == "Download 1 model (632.0 MB)")

        var installed = boosting
        installed.phase = .ready
        let ready = ModelsSettingsViewState.make(input(models: [installed])).speechRows[0]
        #expect(!ready.showsCheckbox)
        #expect(ready.hallmark == "on this Mac · SHA-256 315ba01f")
        #expect(ready.revision == "95eaa59a39d4")
    }

    // MARK: Checks (add-model-self-test D8, D9)

    private static let since = Date(timeIntervalSinceReferenceDate: 800_000_000)

    @Test func eachCheckStateFillsItsRowFields() {
        func speech(_ check: ModelsSettingsInput.Check) -> ModelsSettingsViewState.Row {
            ModelsSettingsViewState.make(input(models: [model(check: check)])).speechRows[0]
        }
        let none = speech(.none)
        #expect(none.status == "Ready")
        #expect(
            none.measured == nil && none.checking == nil && none.checkAgainTitle == nil && none.fallbackTitle == nil)

        let queued = speech(.queued)
        #expect(queued.status == "Waiting to check on this Mac")
        #expect(queued.checking == nil)

        let checking = speech(.checking(since: Self.since))
        #expect(checking.status == "Checking on this Mac")
        #expect(checking.checking == Self.since)
        #expect(checking.checkAgainTitle == nil)

        let passed = speech(.passed(seconds: 0.07))
        #expect(passed.status == "Ready")
        #expect(passed.measured == "0.07 s on this Mac")
        #expect(
            passed.help
                == "Checked on this Mac with a built-in sentence; nothing was recorded. 0.07 seconds from end of "
                + "speech to text.")
        #expect(passed.hallmark == "on this Mac · SHA-256 315ba01f")

        let untimed = speech(.passed(seconds: nil))
        #expect(untimed.status == "Ready")
        #expect(untimed.measured == nil && untimed.help == nil)
    }

    @Test func aFailedSpeechCheckOffersCheckAgainAndTheFallback() {
        func speech(_ check: ModelsSettingsInput.Check) -> ModelsSettingsViewState.Row {
            ModelsSettingsViewState.make(input(models: [model(check: check)])).speechRows[0]
        }
        let offered = speech(
            .failed(
                "Parakeet Ultra didn't pass its check on this Mac.", fallbackTitle: "Use Apple Speech",
                fallbackChecking: nil))
        #expect(offered.status == "Parakeet Ultra didn't pass its check on this Mac.")
        #expect(offered.checkAgainTitle == "Check Again")
        #expect(offered.fallbackTitle == "Use Apple Speech")
        #expect(ModelCheckCopy.fallbackHelp("Use Apple Speech") == "Apple Speech also runs on this Mac.")
        #expect(offered.checking == nil)

        let none = speech(
            .failed("Parakeet Ultra couldn't start on this Mac.", fallbackTitle: nil, fallbackChecking: nil))
        #expect(none.checkAgainTitle == "Check Again")
        #expect(none.fallbackTitle == nil)

        let fallbackChecking = speech(
            .failed(
                "Parakeet Ultra couldn't start on this Mac. Checking Parakeet TDT v2 instead.",
                fallbackTitle: "Use Parakeet TDT v2", fallbackChecking: Self.since))
        #expect(fallbackChecking.fallbackTitle == nil)
        #expect(fallbackChecking.checking == Self.since)
        #expect(
            fallbackChecking.status == "Parakeet Ultra couldn't start on this Mac. Checking Parakeet TDT v2 instead.")
    }

    @Test func cleanupRowsNeverCarryAFallback() {
        let cleanup = model(
            id: "cleanup", name: "S1-mini", kind: .cleanup, role: "Cleanup", required: nil,
            check: .failed(
                "S1-mini didn't pass its check. Dictation uses Halo's rules until it does.",
                fallbackTitle: "Use Apple Speech", fallbackChecking: nil))
        let row = ModelsSettingsViewState.make(input(models: [cleanup])).cleanupRows[0]
        #expect(row.fallbackTitle == nil)
        #expect(row.checkAgainTitle == "Check Again")
        let passed = model(
            id: "cleanup", name: "S1-mini", kind: .cleanup, role: "Cleanup", required: nil,
            check: .passed(seconds: 0.19))
        let help = ModelsSettingsViewState.make(input(models: [passed])).cleanupRows[0].help
        #expect(
            help
                == "Checked on this Mac with a built-in sentence; nothing was recorded. 0.19 seconds for the cleanup "
                + "model to answer.")
    }

    @Test func aCheckIsReadOnlyForAReadyModel() {
        let row = ModelsSettingsViewState.make(
            input(models: [model(phase: .verifying, check: .passed(seconds: 0.07))])
        ).speechRows[0]
        #expect(row.status == "Checking the SHA-256")
        #expect(row.measured == nil && row.checkAgainTitle == nil)
    }

    @Test func theEngineLineNamesTheRouteAround() {
        let state = ModelsSettingsViewState.make(
            input(routed: "Parakeet TDT v2", models: [model()], routedAround: "Parakeet Ultra"))
        #expect(
            state.speechLine == "Automatic. English uses Parakeet TDT v2 because Parakeet Ultra didn't pass its check.")
    }
}
