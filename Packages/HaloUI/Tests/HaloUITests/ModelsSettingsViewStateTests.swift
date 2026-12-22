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

    /// add-context-retrieval D8: the search model has its own section, and its line follows the index.
    @Test func theSearchSectionSaysWhatTheModelIsForAndHowFarTheIndexIs() {
        func state(_ phase: ModelsSettingsInput.Phase, _ index: SearchIndexStatus?) -> ModelsSettingsViewState {
            var input = input(models: [
                model(), model(id: "search", name: "Qwen3-Embedding", kind: .search, required: nil, phase: phase),
            ])
            input.searchIndex = index
            return ModelsSettingsViewState.make(input)
        }
        let missing = state(.missing, nil)
        #expect(missing.searchRows.map(\.id) == ["search"] && missing.speechRows.map(\.id) == ["speech"])
        #expect(missing.searchLine == ModelsSettingsViewState.searchMissingLine)
        #expect(state(.ready, nil).searchLine.isEmpty)
        let lines: [(SearchIndexStatus.Pause?, String)] = [
            (nil, "Reading your library on this Mac. 62% done."), (.battery, "Paused on battery. 62% done."),
            (.lowPower, "Paused in Low Power Mode. 62% done."),
            (.meeting, "Paused while a meeting records. 62% done."),
            (.inUse, "Continues when you're not using this Mac. 62% done."),
        ]
        for (pause, line) in lines {
            #expect(state(.ready, SearchIndexStatus(indexed: 1_240, total: 2_000, pause: pause)).searchLine == line)
        }
        #expect(SearchIndexStatus(indexed: 3, total: 3).line == "Search by meaning covers your whole library.")
        #expect(SearchIndexStatus(indexed: 0, total: 0).line == "Search by meaning covers your whole library.")
    }

    @Test func aModelsSizeReadsTheSameInOnboardingAndSettings() {
        let state = ModelsSettingsViewState.make(input(models: [model(bytes: 632_190_000)]))
        #expect(state.speechRows[0].size == ModelDownloadCopy.size(632_190_000))
        #expect(state.storageItems.first?.size == "632.2 MB")
    }

    @Test func aReadyRequiredModelKeepsItsHallmarkAndCannotBeRemoved() {
        let state = ModelsSettingsViewState.make(input(models: [model()]))
        let row = state.speechRows[0]
        #expect(row.hallmark == "on this Mac · SHA-256 315ba01f")
        #expect(row.inUse)
        // A control that can never act is left out; the sentence says why (QA MODELS-5).
        #expect(row.removeTitle == nil)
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
        #expect(state.speechRows[0].checkNote == "Needs 0.6 GB of disk; 0.1 GB free.")
        #expect(!state.downloadEnabled)
        #expect(state.downloadNotice == "Needs 0.6 GB of disk; 0.1 GB free.")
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

    /// The download button stands under the last section with a box to tick, never in a card of its own.
    @Test func theDownloadButtonFollowsTheBoxes() {
        func section(_ models: [ModelsSettingsInput.Model]) -> ModelsSettingsInput.Kind? {
            ModelsSettingsViewState.make(input(models: models)).downloadSection
        }
        let speech = model(phase: .missing)
        let cleanup = model(id: "cleanup", kind: .cleanup, phase: .missing)
        let search = model(id: "search", kind: .search, phase: .missing)
        #expect(section([speech]) == .speech)
        #expect(section([speech, cleanup]) == .cleanup)
        #expect(section([speech, cleanup, search]) == .search)
        #expect(section([model(phase: .ready), search]) == .search)
        #expect(section([model(phase: .ready)]) == nil)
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

    /// QA MODELS-1: with every recommended model installed there is no checklist to recommend, so no line, even
    /// when optional models (the English fallback, word boosting) wait unchecked.
    @Test func theRecommendationNeedsARecommendedRowToStandOver() {
        let ultra = model(id: "parakeet-ultra-coreml", recommended: true)
        let cleanup = model(
            id: "s1-mini-q4km", name: "S1-mini", kind: .cleanup, role: "Cleanup", required: "Halo keeps S1-mini.",
            inUse: false, recommended: true)
        let installed = ModelsSettingsViewState.make(input(models: [ultra, cleanup]))
        #expect(installed.recommendationLine == nil)
        #expect(installed.downloadTitle == nil)

        let fallback = model(
            id: "parakeet-tdt-v2", name: "Parakeet TDT v2", role: "English fallback", required: nil, inUse: false,
            phase: .missing, checked: false)
        let boosting = model(
            id: "parakeet-ctc-110m-coreml", name: ModelsSettingsViewState.boostingName,
            role: ModelsSettingsViewState.boostingRole, bytes: 102_802_455, required: nil, inUse: false,
            phase: .missing, checked: false)
        let optional = ModelsSettingsViewState.make(input(models: [ultra, fallback, cleanup, boosting]))
        #expect(optional.recommendationLine == nil)
        #expect(optional.downloadTitle == "Select a model")

        var unknown = input(models: [ultra, cleanup], memoryKnown: false)
        unknown.models[0].phase = .missing
        #expect(ModelsSettingsViewState.make(unknown).recommendationLine == ModelDownloadCopy.unavailableLine)
    }

    /// QA MODELS-2: a failed or paused download keeps its checkbox and says what happened, with its repair buttons.
    @Test func aFailedOrPausedCheckboxRowSaysWhatHappened() {
        let failed = model(
            id: "parakeet-tdt-v2", name: "Parakeet TDT v2", role: "English fallback", required: nil, inUse: false,
            phase: .failed("The download didn't match its checksum, so Halo discarded it."))
        let row = ModelsSettingsViewState.make(input(models: [failed])).speechRows[0]
        #expect(row.showsCheckbox)
        #expect(row.checkNote == "The download didn't match its checksum, so Halo discarded it.")
        #expect(row.verifyTitle == "Verify Now")
        #expect(row.removeTitle == "Remove")

        let paused = model(
            id: "parakeet-tdt-v2", name: "Parakeet TDT v2", role: "English fallback", required: nil, inUse: false,
            phase: .partial(stagedBytes: 300_000_000))
        let pausedRow = ModelsSettingsViewState.make(input(models: [paused])).speechRows[0]
        #expect(pausedRow.checkNote == "Paused. 300.0 MB of 632.0 MB kept.")
        #expect(pausedRow.removeTitle == ModelsSettingsViewState.discardTitle)
        #expect(pausedRow.verifyTitle == nil)

        // Parakeet Ultra failed its check: the sentence and Verify Now, no Remove, and why it stays.
        let ultra = model(phase: .failed("The download didn't match its checksum, so Halo discarded it."))
        let ultraRow = ModelsSettingsViewState.make(input(models: [ultra])).speechRows[0]
        #expect(ultraRow.checkNote == "The download didn't match its checksum, so Halo discarded it.")
        #expect(ultraRow.verifyTitle == "Verify Now")
        #expect(ultraRow.removeTitle == nil)
        #expect(ultraRow.removeReason == "Halo needs it.")

        let missing = ModelsSettingsViewState.make(input(models: [model(required: nil, phase: .missing)]))
        #expect(missing.speechRows[0].checkNote == nil)
        #expect(missing.downloadEnabled)
        #expect(missing.downloadNotice == nil)
    }

    /// A paused download only needs the rest of its bytes, so it can still fit a nearly full disk.
    @Test func thePausedRemainderDecidesWhetherTheDownloadFits() {
        let paused = model(required: nil, phase: .partial(stagedBytes: 600_000_000))
        let state = ModelsSettingsViewState.make(input(free: 100_000_000, models: [paused]))
        #expect(state.downloadEnabled)
        #expect(state.downloadNotice == nil)
        #expect(state.speechRows[0].checkNote == "Paused. 600.0 MB of 632.0 MB kept.")
        // Parakeet Ultra paused: no Discard, which Settings would refuse for a model Halo needs.
        let required = ModelsSettingsViewState.make(input(models: [model(phase: .partial(stagedBytes: 1))]))
        #expect(required.speechRows[0].removeTitle == nil)
    }

    /// QA MODELS-4: Storage counts the language models, and a stopped download's kept bytes can be discarded.
    @Test func storageCountsLanguageModelsAndOffersDiscard() {
        let speech = ModelsSettingsViewState.make(input(models: [model()]))
        func llm(_ id: String, _ phase: LanguageModelsInput.Phase, staged: Int64 = 0) -> LanguageModelsInput.Model {
            LanguageModelsInput.Model(
                id: id, name: id, bytes: 3_100_000_000, revision: "r", hallmark: "h", phase: phase,
                stagedBytes: staged)
        }
        let language = LanguageModelsViewState.make(
            LanguageModelsInput(
                offerEnabled: false, memory: .unknown,
                models: [
                    llm("Qwen3.5-4B", .ready), llm("Qwen3.5-9B", .missing, staged: 2_900_000_000),
                    llm("Qwen3.6-35B-A3B", .missing),
                ], pickID: nil))
        let storage = speech.storage(adding: language)
        #expect(storage.line == "Models on this Mac: 6.6 GB. 120 GB free.")
        #expect(storage.items.map(\.name) == ["Parakeet Ultra", "Qwen3.5-4B", "Qwen3.5-9B"])
        #expect(storage.items[1].size == "3.1 GB")
        #expect(storage.items[1].discardMessage == nil)
        #expect(storage.items[2].size == "2.9 GB kept")
        #expect(storage.items[2].discardMessage == "Halo deletes the 2.9 GB of Qwen3.5-9B it kept from the download.")
        // After Cancel with the offer off, the Language models section is gone; Storage still shows the kept bytes.
        let cancelled = LanguageModelsViewState.make(
            LanguageModelsInput(
                offerEnabled: false, memory: .unknown, models: [llm("Qwen3.5-9B", .missing, staged: 2_900_000_000)],
                pickID: nil))
        #expect(!cancelled.showsSection)
        #expect(speech.storage(adding: cancelled).items.last?.discardMessage != nil)
        #expect(speech.storage(adding: nil).line == speech.storageLine)
        #expect(speech.storageLine == "Models on this Mac: 0.6 GB. 120 GB free.")
    }
}
