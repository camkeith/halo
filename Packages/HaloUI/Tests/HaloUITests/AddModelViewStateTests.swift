import Foundation
import Testing

@testable import HaloUI

/// The Add a Model sheet in words (add-model-browser D4, D5, D11).
@Suite struct AddModelViewStateTests {
    private typealias S = AddModelViewState
    typealias I = AddModelInput

    private static let us = Locale(identifier: "en_US")

    private func review(
        _ fit: I.Fit, speed: LanguageModelsInput.Speed? = .estimate(4.24), license: String = "apache-2.0"
    )
        -> I.Review
    {
        I.Review(
            repository: "example-labs/Example-9B-4bit", revision: String(repeating: "ab", count: 20), license: license,
            downloadBytes: 4_600_000_000, memoryBytes: 9_800_000_000, fit: fit, speed: speed)
    }

    private func value(_ label: String, _ state: S) -> String? {
        state.review?.facts.first { $0.label == label }?.value
    }

    // MARK: Finding

    @Test func anEmptySheetSaysThatNothingWasSent() throws {
        let state = S.make(I())
        #expect(try #require(state.hint).hasSuffix("Nothing is sent until you choose Search, Show Popular or Review."))
        #expect(state.progress == nil && state.problem == nil && state.results.isEmpty && state.review == nil)
    }

    @Test func aRequestSaysWhereItGoesAndHidesOldResults() {
        let old = I.Results(query: "qwen", rows: [.init(repository: "a/b", downloads: 1)], hasMore: true)
        let searching = S.make(I(activity: .searching, results: old))
        #expect(searching.progress == "Searching huggingface.co")
        #expect(searching.results.isEmpty && !searching.hasMore && searching.resultsTitle == nil)
        #expect(S.make(I(activity: .reviewing("a/b"), results: old)).progress == "Reading a/b")
        // More keeps the rows on screen while the next page loads.
        let more = S.make(I(activity: .loadingMore, results: old))
        #expect(more.progress == nil && more.isLoadingMore && more.results.count == 1)
    }

    @Test func aResultStatesItsDownloadsInTheMacsFormat() {
        let results = I.Results(
            query: "example",
            rows: [
                .init(repository: "example-labs/One", downloads: 48_200),
                .init(repository: "example-labs/Two", downloads: 1),
                .init(repository: "example-labs/Three", downloads: 0),
                .init(repository: "example-labs/Four", downloads: 9, isListed: true),
            ])
        let state = S.make(I(results: results, locale: Self.us))
        #expect(state.resultsTitle == "MLX models for “example”")
        #expect(
            state.results.map(\.detail)
                == ["48,200 downloads last month", "1 download last month", "", "In your list"])
        #expect(state.results[0].accessibilityLabel == "example-labs/One, 48,200 downloads last month")
        #expect(state.results[2].accessibilityLabel == "example-labs/Three")
        let german = S.make(I(results: results, locale: Locale(identifier: "de_DE")))
        #expect(german.results[0].detail == "48.200 downloads last month")
    }

    @Test func popularAndEmptyResultsHaveTheirOwnTitle() {
        let popular = I.Results(query: nil, rows: [.init(repository: "a/b", downloads: 1)])
        #expect(S.make(I(results: popular)).resultsTitle == "Most downloaded MLX models")
        #expect(S.make(I(results: .init(query: "zz", rows: []))).resultsTitle == "No MLX models match.")
    }

    /// A page that failed keeps the rows already shown, with the reason above them.
    @Test func aFailedPageKeepsItsRows() {
        let results = I.Results(query: "q", rows: [.init(repository: "a/b", downloads: 1)], hasMore: true)
        let state = S.make(I(problem: .rateLimited, results: results))
        #expect(state.problem == "Hugging Face is limiting requests. Try again later.")
        #expect(state.results.count == 1 && state.hasMore)
    }

    // MARK: Refusals

    @Test(arguments: [
        (I.Problem.notARepository, "Enter a name like publisher/model."),
        (
            .notFound,
            "Halo couldn't find a public model with that name. Check the spelling. It may also be private, renamed or removed."
        ),
        (.needsAccount, "This model needs a Hugging Face account. Halo doesn't sign in."),
        (.notAnMLXModel, "Halo needs an MLX model with safetensors files. Look for an MLX version."),
        (.missingWeights, "This model names weight files that aren't there. Look for another version of it."),
        (.unsupportedType("zebra_2"), "Halo can't run zebra_2 models yet."),
        (.unverifiableFiles, "Halo can't check this model's files, so it won't download it."),
        (.ownCode, "This model needs its own code to run. Halo doesn't run code from a model."),
        (.notForChat, "This model isn't made for chat."),
        (.contextTooSmall, "This model reads too little text at once for Ask."),
        (.unknownMemory, "Halo can't tell how much memory this model needs."),
        (.rateLimited, "Hugging Face is limiting requests. Try again later."),
        (.offline, "Halo is Offline. Turn off Offline in Settings > Privacy to add a model."),
        (.unreachable, "Couldn't reach Hugging Face. Check your connection and try again."),
        (.unreadable, "Halo couldn't read Hugging Face's answer. Try again later."),
        (.alreadyAdded(name: "Example"), "Example is already in your list."),
        (.alreadyOffered(name: "Qwen3.5-9B-4bit"), "Halo already offers Qwen3.5-9B-4bit."),
    ])
    func everyRefusalHasItsSentence(problem: I.Problem, words: String) {
        #expect(S.make(I(problem: problem)).problem == words)
    }

    /// The type is a word the publisher wrote; it is repeated only when it looks like one.
    @Test(arguments: ["", "Run this: rm", "x\u{202E}y", String(repeating: "a", count: 41), "two\nlines"])
    func aStrangeTypeIsNotRepeated(type: String) {
        #expect(S.words(.unsupportedType(type)) == "Halo can't run this kind of model yet.")
    }

    @Test func showItNeedsARowToShow() {
        #expect(S.make(I(problem: .alreadyAdded(name: "x"), canShowListed: true)).showsListed)
        #expect(!S.make(I(problem: .alreadyOffered(name: "x"))).showsListed)
        #expect(!S.make(I(problem: .notFound, canShowListed: true)).showsListed)
    }

    // MARK: The review

    @Test func aReviewSaysWhatTheModelIsBeforeAnyLargeDownload() throws {
        let state = S.make(I(review: review(.fits)))
        let facts = try #require(state.review?.facts)
        #expect(facts.map(\.label) == ["Model", "Revision", "License", "Download", "Memory", "Speed"])
        #expect(
            facts.map(\.value) == [
                "example-labs/Example-9B-4bit", "abababababab", "apache-2.0", "4.6 GB",
                "Needs about 9.8 GB of memory. Fits this Mac.", "4.2 s per answer est.",
            ])
        #expect(facts[1].spoken == String(repeating: "ab", count: 20))
        #expect(state.review?.canDownload == true)
        #expect(
            state.review?.lines == [
                "Halo checks that it runs after the download. It is not one of the models Halo tested.",
                "Ask, voice commands and meeting summaries can't use added models yet.",
            ])
    }

    @Test func aMixtureOfExpertsHasNoSpeedYet() {
        #expect(value("Speed", S.make(I(review: review(.fits, speed: nil)))) == "Measured after the download")
    }

    @Test func noLicenseIsSaid() {
        #expect(value("License", S.make(I(review: review(.fits, license: "")))) == "The publisher states no license.")
    }

    @Test func tooLargeSaysBothFiguresAndOffersNoDownload() {
        let state = S.make(I(review: review(.tooLarge(budgetBytes: 6_442_450_944))))
        #expect(value("Memory", state) == "Needs 9.8 GB of memory; Halo can use 6.4 GB.")
        #expect(state.review?.canDownload == false)
        #expect(state.review?.lines == [])
        #expect(value("Speed", state) == nil)
    }

    @Test func anUpperBoundStillOffersTheDownload() {
        let state = S.make(I(review: review(.upperBound)))
        #expect(value("Memory", state) == "Needs at most 9.8 GB of memory. Halo finds out after the download.")
        #expect(state.review?.canDownload == true)
    }

    @Test func belowSixteenGigabytesThereIsNoBudgetToName() {
        #expect(
            value("Memory", S.make(I(review: review(.fitsSmallMac))))
                == "Needs about 9.8 GB of memory, when enough is free.")
        let large = S.make(I(review: review(.tooLargeForSmallMac)))
        #expect(value("Memory", large) == "Too large for a Mac with this much memory.")
        #expect(large.review?.canDownload == false)
    }

    // MARK: VoiceOver

    @Test func announcesHowARequestEndedAndNothingElse() {
        let idle = S.make(I())
        let searching = S.make(I(activity: .searching))
        let results = S.make(I(results: .init(query: "q", rows: [.init(repository: "a/b", downloads: 1)])))
        let none = S.make(I(results: .init(query: "q", rows: [])))
        let refused = S.make(I(problem: .notFound))
        let ready = S.make(I(review: review(.fits)))
        #expect(S.announcement(from: idle, to: searching) == nil)
        #expect(S.announcement(from: searching, to: results) == "MLX models for “q”, 1")
        #expect(S.announcement(from: searching, to: none) == "No MLX models match.")
        #expect(S.announcement(from: searching, to: refused) == refused.problem)
        // The same refusal again is said again, because the person asked again.
        #expect(S.announcement(from: searching, to: refused) != nil)
        #expect(S.announcement(from: refused, to: refused) == nil)
        #expect(
            S.announcement(from: searching, to: ready)
                == "example-labs/Example-9B-4bit, 4.6 GB, Needs about 9.8 GB of memory. Fits this Mac.")
        #expect(S.announcement(from: ready, to: results) == nil)
    }
}
