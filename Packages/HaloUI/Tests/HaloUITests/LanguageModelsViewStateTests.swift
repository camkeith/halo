import Foundation
import HaloUI
import Testing

@Suite struct LanguageModelsViewStateTests {
    private typealias S = LanguageModelsViewState
    private typealias I = LanguageModelsInput

    private static let gib: Int64 = 1_073_741_824
    /// The dev Mac's budget: min(40,201,000,000, 48 GiB - 8 GiB) - 2 GiB (D5).
    private static let devBudget: Int64 = 40_201_000_000 - 2 * gib

    private func model(
        _ id: String, name: String? = nil, bytes: Int64 = 3_054_400_000, phase: I.Phase = .ready, main: Bool = false,
        resident: Bool = false, quickCheck: I.QuickCheck = .passed, activity: I.Activity = .none,
        speed: I.Speed? = nil, unavailable: String? = nil, loadSeconds: Double? = nil, lab: I.Lab? = nil,
        next: String? = nil
    ) -> I.Model {
        I.Model(
            id: id, name: name ?? id, bytes: bytes, revision: "32f3e8ecf65426fc3306969496342d504bfa13f3",
            hallmark: "on this Mac · SHA-256 5fb9acd0", phase: phase, main: main, resident: resident,
            quickCheck: quickCheck, activity: activity, speed: speed, unavailableReason: unavailable,
            loadSeconds: loadSeconds, lab: lab, nextMainName: next)
    }

    private let small = "Qwen3.5-4B-MLX-4bit"
    private let mid = "Qwen3.5-9B-4bit"
    private let large = "Qwen3.6-35B-A3B-4bit"

    private func three(
        small smallPhase: I.Phase = .missing, mid midPhase: I.Phase = .missing, large largePhase: I.Phase = .missing
    ) -> [I.Model] {
        [
            model(small, phase: smallPhase, quickCheck: .notRun),
            model(mid, bytes: 5_970_000_000, phase: midPhase, quickCheck: .notRun),
            model(large, bytes: 20_420_000_000, phase: largePhase, quickCheck: .notRun),
        ]
    }

    private let labDate = Date(timeIntervalSince1970: 1_796_515_200)  // 6 Dec 2026, 00:00 UTC

    // MARK: Offer off

    @Test func offerOffWithNothingInstalledShowsOnlyTheBudgetLine() {
        let state = S.make(I(offerEnabled: false, memory: .budget(Self.devBudget), models: three(), pickID: large))
        #expect(state.macAddition == "Halo can use 38.1 GB for language models.")
        #expect(!state.showsSection)
        #expect(state.rows.isEmpty)
        #expect(state.pickRow == nil)
        #expect(state.best == nil)
        #expect(!state.showsLeavesMac)
    }

    @Test func offerOffInstalledRowHasOnlyLocalActions() {
        var models = three(large: .ready)
        models[2].main = true
        models[2].quickCheck = .passed
        let state = S.make(I(offerEnabled: false, memory: .budget(Self.devBudget), models: models, pickID: large))
        #expect(state.showsSection)
        #expect(state.rows.map(\.id) == [large])
        #expect(state.rows[0].actions == [.verify, .showInFinder, .remove])
        #expect(state.rows[0].actions.map(\.title) == ["Verify Now", "Show in Finder", "Remove..."])
        #expect(state.rows[0].popover == nil)
        #expect(state.best == nil)
        #expect(!state.showsLeavesMac)
    }

    @Test func devMacTierDefaultOnDisk() {
        var models = three(large: .ready)
        models[2].main = true
        models[2].quickCheck = .passed
        let state = S.make(I(offerEnabled: false, memory: .budget(Self.devBudget), models: models, pickID: large))
        let row = state.rows[0]
        #expect(row.state.words == "Main model · on disk")
        #expect(!row.state.attention)
        #expect(row.size == "20.4 GB")
        #expect(row.hallmark == "on this Mac · SHA-256 5fb9acd0")
        #expect(row.revision == "32f3e8ecf654")
        // Without the catalog's memory figure, no fit words are shown.
        #expect(row.fit == nil)
        #expect(row.detail.isEmpty)
        models[2].memoryBytes = 21_840_000_000
        let fitting = S.make(I(offerEnabled: false, memory: .budget(Self.devBudget), models: models, pickID: large))
        #expect(fitting.rows[0].detail == "Fits this Mac.")
    }

    @Test func budgetIsDecimalWithOneDecimalPlace() {
        #expect(S.gigabytes(Self.devBudget) == "38.1 GB")
        #expect(S.gigabytes(12_000_000_000) == "12.0 GB")
        #expect(S.gigabytes(5_970_000_000) == "6.0 GB")
    }

    // MARK: 8 GB and 16 GB

    @Test func eightGigabytesShowsTheLiveSentenceAndNoBest() {
        let ranking = I.Ranking(
            best: small, alternatives: [], moreCount: 0, slowerThanTarget: false,
            labRunDate: labDate, stale: false)
        var models = three(small: .ready)
        models[0].main = true
        let state = S.make(
            I(
                offerEnabled: true, memory: .live(freeBytes: 3_000_000_000, neededBytes: 4_800_000_000),
                models: models, pickID: small, ranking: ranking))
        #expect(state.macAddition?.hasSuffix("Close other apps to free about 1.8 GB.") == true)
        #expect(!(state.macAddition ?? "").contains("can use"))
        #expect(state.best == nil)
        let runs = S.make(
            I(
                offerEnabled: true, memory: .live(freeBytes: 6_000_000_000, neededBytes: 4_800_000_000),
                models: models, pickID: small))
        #expect(runs.macAddition == "A language model can run now.")
    }

    @Test func eightGigabytesWithTheOfferOffAndNoModelSaysNothing() {
        let state = S.make(
            I(
                offerEnabled: false, memory: .live(freeBytes: 3_000_000_000, neededBytes: 4_800_000_000),
                models: three(), pickID: small))
        #expect(state.macAddition == nil)
        #expect(!state.showsSection)
    }

    @Test func noModelYetOnSixteenGigabytes() {
        let state = S.make(I(offerEnabled: true, memory: .budget(9_000_000_000), models: three(), pickID: small))
        #expect(state.showsSection)
        #expect(state.rows.isEmpty)
        let pick = state.pickRow
        #expect(pick != nil)
        #expect(pick?.name == small)
        #expect(pick?.checked == true)
        // Worded on its own, so the speech rows' "Recommended for this Mac." is not repeated (review finding).
        #expect(pick?.recommendation == "Recommended language model for this Mac.")
        #expect(pick?.downloadTitle == "Download Qwen3.5-4B-MLX-4bit · 3.1 GB")
        #expect(pick?.downloadEnabled == true)
        #expect(state.best == nil)
        #expect(state.showsLeavesMac)
        let unchecked = S.make(
            I(offerEnabled: true, memory: .budget(9_000_000_000), models: three(), pickID: small, pickChecked: false))
        #expect(unchecked.pickRow?.recommendation == nil)
        #expect(unchecked.pickRow?.downloadEnabled == false)
    }

    @Test func onePickNamesTheRankingsBestAndHidesTheBlock() {
        let ranking = I.Ranking(
            best: mid, alternatives: [small], moreCount: 0, slowerThanTarget: false,
            labRunDate: labDate, stale: false)
        let state = S.make(
            I(offerEnabled: true, memory: .budget(9_000_000_000), models: three(), pickID: mid, ranking: ranking))
        #expect(state.pickRow?.name == mid)
        #expect(state.pickRow?.downloadTitle == "Download Qwen3.5-9B-4bit · 6.0 GB")
        #expect(state.best == nil)
    }

    /// Review finding: the See All sheet offers no Download and no speed for a model that cannot load here, says
    /// why, and lists the models that fit first.
    @Test func catalogOnSixteenGigabytesSaysWhatDoesNotFit() {
        let budget: Int64 = 6_400_000_000
        var models = three(small: .ready)
        models[0].main = true
        models[0].memoryBytes = 4_890_000_000
        models[1].memoryBytes = 8_260_000_000
        models[2].memoryBytes = 21_840_000_000
        for index in models.indices { models[index].speed = .estimate(19) }
        let ranking = I.Ranking(
            best: small, alternatives: [], moreCount: 0, slowerThanTarget: false, labRunDate: labDate, stale: false)
        let state = S.make(
            I(offerEnabled: true, memory: .budget(budget), models: models, pickID: small, ranking: ranking))
        #expect(state.catalogRows.map(\.id) == [small, mid, large])
        let tooLarge = state.catalogRows[2]
        #expect(!tooLarge.canDownload)
        #expect(tooLarge.evidence == "20.4 GB · Needs 21.8 GB of memory; Halo can use 6.4 GB.")
        #expect(!tooLarge.evidence.contains("per answer"))
        #expect(!state.catalogRows[1].canDownload)
        #expect(state.catalogRows[0].evidence == "3.1 GB · 19 s per answer est.")
        #expect(state.rows[0].detail == "19 s per answer est. · Fits this Mac.")
    }

    @Test func catalogListsFittingEntriesFirstInRankingOrder() {
        var models = three()
        models[0].memoryBytes = 30_000_000_000
        models[1].memoryBytes = 8_260_000_000
        models[2].memoryBytes = 21_840_000_000
        let ranking = I.Ranking(
            best: large, alternatives: [mid], moreCount: 0, slowerThanTarget: false, labRunDate: labDate, stale: false)
        let state = S.make(
            I(offerEnabled: true, memory: .budget(25_000_000_000), models: models, pickID: large, ranking: ranking))
        #expect(state.catalogRows.map(\.id) == [large, mid, small])
        #expect(state.catalogRows.map(\.canDownload) == [true, true, false])
    }

    /// Offline (Settings › Privacy) keeps the offer but nothing can download: the section says why (add-ask D30).
    @Test func offlineSaysWhyAndOffersNoDownload() {
        var input = I(offerEnabled: true, memory: .budget(9_000_000_000), models: three(), pickID: small)
        input.modelDownloadsOffline = true
        let state = S.make(input)
        #expect(state.downloadNotice == ModelDownloadCopy.offlineLine)
        #expect(state.pickRow?.downloadEnabled == false)
        #expect(!state.showsLeavesMac)
        #expect(
            S.make(I(offerEnabled: true, memory: .budget(9_000_000_000), models: three(), pickID: small)).downloadNotice
                == nil)
    }

    @Test func theCaptionNamesTheConsumer() {
        #expect(S.caption == "Language models run on this Mac. Ask uses them to answer from your library.")
    }

    /// A model that Ask's tools cannot change the library with says so after its speed (add-agent-tools D17).
    @Test func answersOnlyFollowsTheSpeed() {
        var models = three(small: .ready)
        models[0].main = true
        models[0].answersOnly = true
        let alone = S.make(I(offerEnabled: true, memory: .budget(9_000_000_000), models: models, pickID: small))
        #expect(alone.rows[0].status == "Answers only")
        models[0].speed = .here(12.4)
        let timed = S.make(I(offerEnabled: true, memory: .budget(9_000_000_000), models: models, pickID: small))
        #expect(timed.rows[0].status == "12 s per answer here · Answers only")
        models[0].phase = .verifying
        let checking = S.make(I(offerEnabled: true, memory: .budget(9_000_000_000), models: models, pickID: small))
        #expect(checking.rows[0].status == S.checkingSHA)
    }

    // MARK: Speed

    @Test func speedSaysHereOrEstimateAndNeverTokensPerSecond() {
        var models = three(small: .ready)
        models[0].main = true
        models[0].speed = .estimate(4.24)
        let estimated = S.make(I(offerEnabled: true, memory: .budget(9_000_000_000), models: models, pickID: small))
        #expect(estimated.rows[0].status == "4.2 s per answer est.")
        #expect(estimated.rows[0].detail == "4.2 s per answer est.")
        models[0].speed = .here(12.4)
        let here = S.make(I(offerEnabled: true, memory: .budget(9_000_000_000), models: models, pickID: small))
        #expect(here.rows[0].status == "12 s per answer here")
        #expect(here.rows[0].progress == nil)
        #expect(!(here.rows[0].detail.contains("tok")))
    }

    // MARK: Download phases

    @Test func downloadPhasesReadOnTheRow() {
        let models = three(
            small: .downloading(completed: 1_300_000_000, total: 3_054_400_000),
            mid: .queued(after: small),
            large: .paused(completed: 1_300_000_000, total: 3_054_400_000))
        let state = S.make(I(offerEnabled: true, memory: .budget(Self.devBudget), models: models, pickID: large))
        #expect(
            state.rows.map(\.status) == [
                "Downloading 1.3 GB of 3.1 GB", "Queued. Starts after Qwen3.5-4B-MLX-4bit.",
                "Paused. 1.3 GB of 3.1 GB kept.",
            ])
        #expect(state.rows[0].actions == [.pause, .cancel])
        #expect(state.rows[1].actions == [.pause, .cancel])
        #expect(state.rows[2].actions == [.resume, .cancel])
        #expect(state.rows[0].progress.map { abs($0 - 0.4256) < 0.001 } == true)
        #expect(state.rows.allSatisfy { $0.hallmark == nil })
        #expect(state.showsLeavesMac)
        #expect(state.pickRow == nil)
    }

    @Test func failureSentencesKeepTheirBytesWithResume() {
        let kept: Int64 = 1_300_000_000
        let total: Int64 = 3_054_400_000
        let cases: [(I.DownloadFailure, String)] = [
            (.offline, "Halo is Offline. Turn off Offline in Settings > Privacy to download. 1.3 GB of 3.1 GB kept."),
            (.network, "Couldn't reach Hugging Face. 1.3 GB of 3.1 GB kept."),
            (.checksum, "A file didn't match its SHA-256. Resume downloads it again. 1.3 GB of 3.1 GB kept."),
            (.diskFull, "The disk filled up. 1.3 GB of 3.1 GB kept."),
        ]
        for (failure, sentence) in cases {
            let models = [model(small, phase: .downloadFailed(failure, kept: kept, total: total))]
            let state = S.make(I(offerEnabled: true, memory: .budget(9_000_000_000), models: models, pickID: small))
            #expect(state.rows[0].status == sentence)
            #expect(state.rows[0].actions.first == .resume)
            #expect(state.rows[0].state.attention)
        }
    }

    @Test func notEnoughDiskIsRefusedInWords() {
        let models = [
            model(large, bytes: 20_420_000_000, phase: .needsDisk(needed: 20_420_000_000, free: 12_000_000_000))
        ]
        let state = S.make(I(offerEnabled: true, memory: .budget(Self.devBudget), models: models, pickID: large))
        #expect(state.rows[0].status == "Needs 20.4 GB of disk; 12.0 GB free.")
    }

    @Test func checksAndVerifyingReadAsProgress() {
        var models = three(small: .verifying, mid: .ready, large: .ready)
        models[1].activity = .quickCheck(seconds: 7.6)
        models[2].activity = .speedCheck(seconds: nil)
        let state = S.make(I(offerEnabled: true, memory: .budget(Self.devBudget), models: models, pickID: large))
        #expect(state.rows[0].status == "Checking the SHA-256")
        #expect(state.rows[0].actions.isEmpty)
        #expect(state.rows[1].status == "Checking that it runs here · about 8 s")
        #expect(state.rows[2].status == "Measuring speed here")
        models[2].activity = .waitsForIdle
        let waits = S.make(I(offerEnabled: true, memory: .budget(Self.devBudget), models: models, pickID: large))
        #expect(waits.rows[2].status == "Waits to check until the main model is idle.")
    }

    @Test func afterTheSpeedCheckTheRowHasNoProgressWords() {
        var models = three(small: .ready)
        models[0].main = true
        models[0].speed = .here(3.4)
        let state = S.make(I(offerEnabled: true, memory: .budget(9_000_000_000), models: models, pickID: small))
        let row = state.rows[0]
        #expect(row.state.words == "Main model · on disk")
        #expect(row.status == "3.4 s per answer here")
        for word in ["Downloading", "Checking", "Measuring", "Queued", "Paused"] {
            #expect(!row.detail.contains(word))
        }
    }

    // MARK: Switching and errors

    @Test func queuedSwitchReadsOnTheTargetWithCancel() {
        var models = three(small: .ready, mid: .ready)
        models[0].main = true
        models[0].resident = true
        let state = S.make(
            I(
                offerEnabled: true, memory: .budget(9_000_000_000), models: models, pickID: small,
                queuedSwitch: I.QueuedSwitch(id: mid, neededBytes: 10_200_000_000, freeBytes: 6_100_000_000)))
        #expect(state.rows[1].status == "Switches when memory frees up: needs 10.2 GB, 6.1 GB free")
        #expect(state.rows[1].actions.last == .cancelSwitch)
        #expect(state.rows[0].state.words == "Main model · in memory")
    }

    @Test func quickCheckFailureBlocksUseAsMainModel() {
        var models = three(small: .ready, mid: .ready)
        models[0].main = true
        models[1].quickCheck = .failed("it answered with extra text")
        let state = S.make(I(offerEnabled: true, memory: .budget(9_000_000_000), models: models, pickID: small))
        #expect(state.rows[1].status == "Didn't pass Halo's quick check: it answered with extra text.")
        #expect(state.rows[1].detail == "Didn't pass Halo's quick check: it answered with extra text.")
        #expect(state.rows[1].fit == nil)
        #expect(!state.rows[1].actions.contains(.useAsMain))
        #expect(state.rows[1].state.attention)
    }

    @Test func refusedSwitchKeepsTheMainModelAndSaysWhy() {
        var models = three(small: .ready, mid: .ready)
        models[0].main = true
        models[1].refusal = "it didn't load"
        let state = S.make(I(offerEnabled: true, memory: .budget(9_000_000_000), models: models, pickID: small))
        #expect(state.rows[1].status == "Couldn't switch to it: it didn't load.")
        #expect(state.rows[0].state.words == "Main model · on disk")
    }

    @Test func assignedModelUnavailableNamesTheFallback() {
        var models = three(small: .ready, large: .integrityFailed)
        models[0].main = true
        models[2].unavailableReason = "a file didn't match its SHA-256"
        let state = S.make(I(offerEnabled: true, memory: .budget(Self.devBudget), models: models, pickID: large))
        let row = state.rows.first { $0.id == large }
        #expect(
            row?.status
                == "Assigned model unavailable: a file didn't match its SHA-256. Halo uses Qwen3.5-4B-MLX-4bit until you fix it."
        )
        // Its files are on disk, so it can be opened or removed (review finding).
        #expect(row?.actions == [.verify, .redownload, .showInFinder, .remove])
        var missing = three(small: .ready)
        missing[0].main = true
        missing[2].unavailableReason = "its files are missing"
        let gone = S.make(I(offerEnabled: false, memory: .budget(Self.devBudget), models: missing, pickID: large))
        #expect(gone.rows.map(\.id) == [small, large])
        #expect(gone.rows[1].actions == [.redownload])
    }

    @Test func afterCriticalPressureTheMainModelReadsUnloaded() {
        var models = three(large: .ready)
        models[2].main = true
        let state = S.make(
            I(
                offerEnabled: false, memory: .budget(Self.devBudget), models: models, pickID: large,
                lastExit: .memoryPressure))
        #expect(state.rows[0].state.words == "On disk · unloaded to free memory · loads when needed")
    }

    @Test func restartedServiceIsSaidOnTheMainRow() {
        var models = three(large: .ready)
        models[2].main = true
        models[2].speed = .here(5)
        let state = S.make(
            I(offerEnabled: false, memory: .budget(Self.devBudget), models: models, pickID: large, lastExit: .crash))
        #expect(
            state.rows[0].status == "Halo's model service restarted; it loads Qwen3.6-35B-A3B-4bit again when needed.")
        #expect(state.rows[0].state.words == "Main model · on disk")
    }

    @Test func popoverCostLine() {
        var models = three(small: .ready, mid: .ready)
        models[0].main = true
        models[0].resident = true
        models[1].quickCheck = .passed
        models[1].loadSeconds = nil
        let noRate = S.make(I(offerEnabled: true, memory: .budget(9_000_000_000), models: models, pickID: small))
        let popover = noRate.rows[1].popover
        #expect(popover?.title == "Use Qwen3.5-9B-4bit as the main model?")
        #expect(popover?.cost == "Halo unloads Qwen3.5-4B-MLX-4bit and loads Qwen3.5-9B-4bit.")
        #expect(popover?.cost.contains("about") == false)
        models[1].loadSeconds = 3.6
        let rate = S.make(I(offerEnabled: true, memory: .budget(9_000_000_000), models: models, pickID: small))
        #expect(
            rate.rows[1].popover?.cost == "Halo unloads Qwen3.5-4B-MLX-4bit and loads Qwen3.5-9B-4bit, about 4 s est.")
        models[0].resident = false
        let idle = S.make(I(offerEnabled: true, memory: .budget(9_000_000_000), models: models, pickID: small))
        #expect(idle.rows[1].popover?.cost == "Halo loads it when a feature needs it.")
        models[1].quickCheck = .notRun
        let unchecked = S.make(I(offerEnabled: true, memory: .budget(9_000_000_000), models: models, pickID: small))
        #expect(unchecked.rows[1].popover?.cost == "Halo checks it first, then switches.")
        #expect(unchecked.rows[1].popover?.switchEnabled == true)
    }

    @Test func removeConfirmationNamesTheNextMainModel() {
        var models = three(small: .ready, large: .ready)
        models[2].main = true
        models[2].nextMainName = small
        let state = S.make(I(offerEnabled: true, memory: .budget(Self.devBudget), models: models, pickID: large))
        let remove = state.rows.first { $0.id == large }?.confirmRemove
        #expect(remove?.title == "Remove Qwen3.6-35B-A3B-4bit?")
        #expect(
            remove?.message
                == "Halo deletes its 20.4 GB from this Mac. Halo uses Qwen3.5-4B-MLX-4bit as the main model.")
        models[2].nextMainName = nil
        let last = S.make(I(offerEnabled: true, memory: .budget(Self.devBudget), models: models, pickID: large))
        #expect(
            last.rows.first { $0.id == large }?.confirmRemove.message
                == "Halo deletes its 20.4 GB from this Mac. Halo will have no language model.")
    }

    // MARK: Best for this Mac

    private func ranked(
        _ models: [I.Model], best: String, alternatives: [String], more: Int = 0, stale: Bool = false,
        locale: Locale = Locale(identifier: "en_US")
    ) -> S {
        let ranking = I.Ranking(
            best: best, alternatives: alternatives, moreCount: more, slowerThanTarget: false,
            labRunDate: labDate, stale: stale)
        return S.make(
            I(
                offerEnabled: true, memory: .budget(Self.devBudget), models: models, pickID: best,
                ranking: ranking, locale: locale))
    }

    @Test func bestCollapsesWhenItIsTheMainModel() {
        var models = three(large: .ready)
        models[2].main = true
        let state = ranked(models, best: large, alternatives: [mid, small])
        #expect(state.best?.lead == "Halo is using the best tested model for this Mac.")
        #expect(state.best?.rows.map(\.id) == [mid, small])
        #expect(state.best?.useAsMainID == nil)
    }

    @Test func bestInstalledButNotMain() {
        var models = three(small: .ready, mid: .ready)
        models[0].main = true
        let state = ranked(models, best: mid, alternatives: [small], more: 2)
        #expect(state.best?.lead == "Qwen3.5-9B-4bit is the best main model for this Mac on Halo's tests.")
        #expect(state.best?.useAsMainID == mid)
        #expect(state.best?.rows.map(\.installState) == ["On disk", "Main model"])
        #expect(state.best?.moreLine == "2 more fit this Mac")
    }

    @Test func bestEvidenceIsLabelledLab() {
        var models = three(small: .ready)
        models[0].main = true
        models[1].lab = I.Lab(askPassed: 9, askTotal: 11, notesF1: 0.83)
        models[1].speed = .estimate(2.1)
        let state = ranked(models, best: mid, alternatives: [])
        let row = state.best?.rows.first
        #expect(row?.evidence == "6.0 GB · Ask 9/11 lab · notes 0.83 lab · 2.1 s per answer est.")
        #expect(row?.installState == nil)
        #expect(row?.canDownload == true)
        #expect(state.best?.labLine == "Tested in Halo's lab · lab run Dec 6, 2026")
        #expect(state.best?.moreLine == nil)
        // The lab date follows the Mac's locale, never a fixed pattern.
        let british = ranked(models, best: mid, alternatives: [], locale: Locale(identifier: "en_GB"))
        #expect(british.best?.labLine == "Tested in Halo's lab · lab run 6 Dec 2026")
    }

    @Test func staleLabLineHasNoUpdateInstruction() {
        var models = three(small: .ready)
        models[0].main = true
        let state = ranked(models, best: mid, alternatives: [], stale: true)
        #expect(state.best?.labLine == "Lab results from Dec 6, 2026.")
        let british = ranked(models, best: mid, alternatives: [], stale: true, locale: Locale(identifier: "en_GB"))
        #expect(british.best?.labLine == "Lab results from 6 Dec 2026.")
        #expect(!(state.best?.labLine.lowercased().contains("update") ?? true))
    }

    @Test func catalogRowsListEveryEntryWithDownload() {
        var models = three(small: .ready)
        models[0].main = true
        let state = ranked(models, best: small, alternatives: [])
        #expect(state.catalogRows.map(\.id) == [small, mid, large])
        #expect(state.catalogRows.map(\.canDownload) == [false, true, true])
        #expect(state.catalogRows[0].installState == "Main model")
    }

    // MARK: Announcements

    @Test func announcementsAreStageChangesOnly() {
        func input(_ phase: I.Phase, check: I.QuickCheck = .notRun) -> I {
            I(
                offerEnabled: true, memory: .budget(9_000_000_000),
                models: [model(small, phase: phase, quickCheck: check)],
                pickID: small)
        }
        let queued = input(.queued(after: nil))
        let running = input(.downloading(completed: 100, total: 3_054_400_000))
        let further = input(.downloading(completed: 1_300_000_000, total: 3_054_400_000))
        #expect(S.announcements(from: nil, to: running).isEmpty)
        #expect(S.announcements(from: queued, to: running) == ["Download started"])
        #expect(S.announcements(from: running, to: further).isEmpty)
        #expect(S.announcements(from: further, to: input(.paused(completed: 1, total: 2))) == ["Download paused"])
        #expect(S.announcements(from: input(.verifying), to: input(.ready)) == ["Qwen3.5-4B-MLX-4bit installed"])
        #expect(
            S.announcements(from: further, to: input(.downloadFailed(.network, kept: 1, total: 2)))
                == ["Qwen3.5-4B-MLX-4bit download failed: Couldn't reach Hugging Face."])
        #expect(
            S.announcements(from: input(.ready), to: input(.ready, check: .passed))
                == ["Qwen3.5-4B-MLX-4bit passed Halo's quick check"])
        #expect(
            S.announcements(from: input(.ready), to: input(.ready, check: .failed("it didn't load")))
                == ["Didn't pass Halo's quick check: it didn't load."])
        for spoken in S.announcements(from: queued, to: further) {
            #expect(!spoken.contains("%"))
        }
    }

    // MARK: Gold

    @Test func onlyTheVerifiedHallmarkCarriesGold() {
        // State glyphs are ink or warning; the hallmark is present only on a ready row.
        var models = three(small: .ready, mid: .downloading(completed: 1, total: 2), large: .integrityFailed)
        models[0].main = true
        let state = S.make(I(offerEnabled: true, memory: .budget(Self.devBudget), models: models, pickID: large))
        #expect(state.rows.map { $0.hallmark != nil } == [true, false, false])
        let symbols = Set(state.rows.map(\.state.symbol))
        #expect(!symbols.contains { $0.contains("hourglass") })
    }
}
