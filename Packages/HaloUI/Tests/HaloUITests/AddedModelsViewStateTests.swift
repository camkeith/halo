import Foundation
import Testing

@testable import HaloUI

/// The rows of the models someone added (add-model-browser D5, D7).
@Suite struct AddedModelsViewStateTests {
    private typealias S = AddedModelsViewState
    typealias I = LanguageModelsInput

    private static let budget: Int64 = 38_053_516_352

    private func model(
        _ name: String = "Example-9B-4bit", phase: I.Phase = .ready, check: I.QuickCheck = .passed,
        activity: I.Activity = .none, speed: I.Speed? = nil, bytes: Int64 = 4_600_000_000,
        memory: Int64? = 9_800_000_000, staged: Int64 = 0, upperBound: Bool = false,
        hold: AddedModelsInput.CheckHold? = nil
    ) -> AddedModelsInput.Model {
        .init(
            base: I.Model(
                id: "example-labs/\(name)@\(String(repeating: "a", count: 40))", name: name, bytes: bytes,
                revision: String(repeating: "a", count: 40), hallmark: "on this Mac · SHA-256 5fb9acd0", phase: phase,
                quickCheck: check, activity: activity, speed: speed, memoryBytes: memory, stagedBytes: staged),
            publisher: "example-labs", memoryIsUpperBound: upperBound, hold: hold)
    }

    private func state(_ models: [AddedModelsInput.Model], offline: Bool = false) -> S {
        S.make(
            AddedModelsInput(
                offersAdding: true, models: models, memory: .budget(Self.budget), modelDownloadsOffline: offline))
    }

    private func row(_ model: AddedModelsInput.Model, offline: Bool = false) throws -> S.Row {
        try #require(state([model], offline: offline).rows.first)
    }

    // MARK: A row in every phase

    @Test func aCancelledDownloadKeepsItsRow() throws {
        let row = try row(model(phase: .missing, check: .notRun))
        #expect(row.state.words == "Not on disk")
        #expect(row.actions == [.download, .remove])
        #expect(row.detail == "Added by you from example-labs")
        #expect(row.revision == "aaaaaaaaaaaa")
        #expect(row.hallmark == nil)
    }

    @Test func offlineLeavesOnlyRemove() throws {
        #expect(try row(model(phase: .missing, check: .notRun), offline: true).actions == [.remove])
        #expect(
            try row(model(phase: .needsDisk(needed: 2, free: 1), check: .notRun), offline: true).actions == [.remove])
        #expect(try row(model(), offline: true).actions == [.verify, .showInFinder, .remove])
    }

    @Test(arguments: [
        (I.Phase.queued(after: "Other"), [LanguageModelsViewState.Action.pause, .cancel]),
        (.downloading(completed: 1, total: 2), [.pause, .cancel]),
        (.paused(completed: 1, total: 2), [.resume, .cancel]),
        (.downloadFailed(.network, kept: 1, total: 2), [.resume, .remove]),
        (.needsDisk(needed: 2, free: 1), [.download, .remove]),
        (.verifying, []),
        (.integrityFailed, [.verify, .redownload, .showInFinder, .remove]),
        (.ready, [.verify, .showInFinder, .remove]),
    ])
    func everyPhaseHasItsActions(phase: I.Phase, actions: [LanguageModelsViewState.Action]) throws {
        #expect(try row(model(phase: phase)).actions == actions)
    }

    /// Nothing in Halo can ask an added model yet, so no row offers to make one the main model.
    @Test func useAsMainModelIsNotOffered() throws {
        let row = try row(model())
        #expect(!row.actions.contains(.useAsMain))
        #expect(row.popover == nil)
    }

    // MARK: Words

    @Test func aStoppedDownloadSaysWhatWasKept() throws {
        let paused = try row(model(phase: .paused(completed: 1_300_000_000, total: 4_600_000_000), check: .notRun))
        #expect(paused.detail == "Added by you from example-labs · Paused. 1.3 GB of 4.6 GB kept.")
        let failed = try row(
            model(phase: .downloadFailed(.network, kept: 1_300_000_000, total: 4_600_000_000), check: .notRun))
        #expect(
            failed.detail == "Added by you from example-labs · Couldn't reach Hugging Face. 1.3 GB of 4.6 GB kept.")
    }

    @Test func aPassedCheckSaysOnlyThatItRuns() throws {
        #expect(
            try row(model()).detail == "Added by you from example-labs · Passed Halo's quick check · Fits this Mac.")
        #expect(
            try row(model(speed: .here(4.2))).detail
                == "Added by you from example-labs · Passed Halo's quick check · 4.2 s per answer here · Fits this Mac."
        )
    }

    @Test func aFailedCheckSaysWhy() throws {
        let row = try row(model(check: .failed("it stopped Halo's model service twice")))
        #expect(
            row.detail
                == "Added by you from example-labs · Didn't pass Halo's quick check: it stopped Halo's model service twice."
        )
        #expect(row.state.attention)
        #expect(row.fit == nil)
    }

    @Test func aCheckThatHasNotEndedSaysWhatItWaitsFor() throws {
        let start = "Added by you from example-labs · "
        #expect(
            try row(model(check: .notRun, activity: .quickCheck(seconds: nil))).status
                == start + "Checking that it runs here")
        #expect(try row(model(check: .notRun)).status == start + "Halo hasn't checked yet that it runs")
        #expect(
            try row(model(check: .notRun, hold: .memory(neededBytes: 6_400_000_000, freeBytes: 3_900_000_000))).status
                == start + "Halo checks it when memory frees up: needs 6.4 GB, 3.9 GB free")
        #expect(
            try row(model(check: .notRun, hold: .stopped)).status
                == start + "Halo couldn't finish checking it. Verify Now tries again.")
    }

    /// Lookup tables stay on disk, so a figure over the budget is not a verdict until the check ran (D5).
    @Test func anUpperBoundDefersToTheCheck() throws {
        let over: Int64 = 41_000_000_000
        #expect(
            try row(model(check: .notRun, memory: over, upperBound: true)).fit == "Needs at most 41.0 GB of memory.")
        #expect(try row(model(memory: over, upperBound: true)).fit == "Runs on this Mac.")
        // A dense model brought from a larger Mac says both figures.
        #expect(try row(model(memory: over)).fit == "Needs 41.0 GB of memory; Halo can use 38.1 GB.")
    }

    @Test func voiceOverReadsTheWholeRow() throws {
        #expect(
            try row(model()).accessibilityLabel
                == "Example-9B-4bit, On disk, Added by you from example-labs · Passed Halo's quick check · Fits this Mac."
        )
    }

    // MARK: Removing

    @Test func removeSaysWhatGoesAndHowToGetItBack() throws {
        let installed = try row(model()).confirmRemove
        #expect(installed.title == "Remove Example-9B-4bit?")
        #expect(
            installed.message
                == "Halo deletes its 4.6 GB from this Mac. It leaves your list. You can add it again.")
        #expect(installed.confirm == "Remove")
        let nothingHere = try row(model(phase: .missing, check: .notRun)).confirmRemove
        #expect(nothingHere.message == "It leaves your list. You can add it again.")
        let kept = try row(model(phase: .missing, check: .notRun, staged: 1_300_000_000)).confirmRemove
        #expect(kept.message.hasPrefix("Halo deletes its 1.3 GB from this Mac."))
    }

    // MARK: The pane

    @Test func onlyADownloadShowsTheCartouche() {
        #expect(!state([model()]).showsLeavesMac)
        #expect(state([model(phase: .missing, check: .notRun)]).showsLeavesMac)
        #expect(!state([model(phase: .missing, check: .notRun)], offline: true).showsLeavesMac)
    }

    @Test func storageCountsAddedModels() {
        let pane = state([
            model(), model("Paused-4bit", phase: .paused(completed: 1_300_000_000, total: 4_600_000_000)),
            model("Gone-4bit", phase: .missing),
        ])
        #expect(pane.storageItems.map(\.name) == ["Example-9B-4bit", "Paused-4bit"])
        #expect(pane.storedBytes == 5_900_000_000)
        #expect(pane.storageItems.map { $0.discardMessage != nil } == [false, true])
        let models = ModelsSettingsViewState(
            macLine: "", speechChoice: .automatic, speechLine: "", appleLine: "", speechRows: [], cleanupRows: [],
            storedBytes: 0, freeBytes: 100_000_000_000, storageItems: [], recommendationLine: nil, downloadTitle: nil,
            downloadEnabled: false)
        #expect(models.storage(adding: nil, and: pane).items == pane.storageItems)
        #expect(models.storage(adding: nil, and: pane).line.contains("5.9 GB"))
        #expect(models.storage(adding: nil, and: nil).line == models.storage(adding: nil).line)
    }

    /// Halo's recommended download row still shows while only added models are listed (D7).
    @Test func anAddedModelDoesNotHideTheRecommendedOne() {
        let halo = LanguageModelsInput(
            offerEnabled: true, memory: .budget(Self.budget),
            models: [
                I.Model(
                    id: "halo", name: "Halo's", bytes: 1, revision: "", hallmark: "", phase: .missing)
            ], pickID: "halo")
        #expect(LanguageModelsViewState.make(halo).pickRow?.id == "halo")
        #expect(!state([model()]).rows.isEmpty)
    }

    /// With the offer off, a model that was added keeps its row and its Remove.
    @Test func aRowOutlivesTheOffer() {
        let off = AddedModelsViewState.make(.init(offersAdding: false, models: [model()]))
        #expect(!off.offersAdding)
        #expect(off.rows.map { $0.actions.contains(.remove) } == [true])
    }

    /// The pane's Remove and Discard sheets are shared with Halo's own rows, so the id decides whose action runs.
    @Test @MainActor func removeAndDiscardReachTheOwnerOfTheRow() {
        @MainActor final class Calls { var seen: [String] = [] }
        let calls = Calls()
        let added = model()
        let pane = AddedModelsPane(
            input: AddedModelsInput(offersAdding: true, models: [added]),
            rowActions: LanguageModelsActions(perform: { calls.seen.append("added \($0) \($1 == added.id)") }))
        let own = LanguageModelsActions(perform: { calls.seen.append("own \($0) \($1)") })
        pane.actions(for: added.id, own: own).perform(.remove, added.id)
        pane.actions(for: added.id, own: own).perform(.discard, added.id)
        pane.actions(for: "halo", own: own).perform(.remove, "halo")
        #expect(calls.seen == ["added remove true", "added discard true", "own remove halo"])
    }

    @Test func announcesTheStagesHalosOwnRowsDo() {
        func input(_ model: AddedModelsInput.Model) -> AddedModelsInput { .init(offersAdding: true, models: [model]) }
        let downloading = input(model(phase: .downloading(completed: 1, total: 2), check: .notRun))
        let further = input(model(phase: .downloading(completed: 2, total: 2), check: .notRun))
        let installed = input(model(check: .notRun))
        #expect(S.announcements(from: nil, to: downloading).isEmpty)
        #expect(S.announcements(from: downloading, to: further).isEmpty)
        #expect(S.announcements(from: further, to: installed) == ["Example-9B-4bit installed"])
        #expect(
            S.announcements(from: installed, to: input(model())) == ["Example-9B-4bit passed Halo's quick check"])
    }
}
