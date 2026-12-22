import Foundation
import HaloCore
import Testing

@testable import Halo

/// Word search alone on the question sets in `Evals/retrieval`, in every run: no model, no recorded vectors and no
/// network (add-context-retrieval, design D10). A change to dates, words or ranking that costs an answer fails here.
@Suite struct RetrievalWordScoreTests {
    private struct Score: Equatable {
        /// Right passages among the first five, by kind of question.
        var found: [String: Int] = [:]
        var asked: [String: Int] = [:]
        var total: Int { found.values.reduce(0, +) }
    }

    private static func score(heldOut: Bool) async throws -> Score {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        try await RetrievalCorpus.fill(fixture.store, heldOut: heldOut)
        try await indexWordsForTests(fixture.store)
        let retriever = AskRetriever(store: fixture.store)
        let questions: [RetrievalCorpus.Question] = try RetrievalCorpus.rows(
            heldOut ? "Evals/retrieval/heldout/questions.jsonl" : "Evals/retrieval/questions.jsonl")
        var score = Score()
        for question in questions {
            guard let quote = question.quote else { continue }
            let result = try await retriever.retrieve(
                question.prompt, scope: AskScope(shipped: [.notes, .meetings, .dictations]), now: RetrievalCorpus.now,
                calendar: RetrievalCorpus.calendar, locale: Locale(identifier: "en_US"))
            score.asked[question.stratum, default: 0] += 1
            if result.passages.prefix(5).contains(where: { $0.text.contains(quote) }) {
                score.found[question.stratum, default: 0] += 1
            }
        }
        return score
    }

    /// The set that rules may be tuned on, so its score is held exactly. A change that moves it writes the new number
    /// here and in design D10 in the same commit.
    @Test(.timeLimit(.minutes(5))) func theDevelopmentSetKeepsItsScore() async throws {
        let score = try await Self.score(heldOut: false)
        #expect(score.asked.values.reduce(0, +) == 75)
        #expect(score.total == 22)
    }

    /// Held-out questions must not become a tuning signal. This is a floor on their sum, with no kind of question and
    /// no question named, so a red run says only that word search got worse on questions nobody may tune for.
    @Test(.timeLimit(.minutes(5))) func theHeldOutSetNeverGetsWorse() async throws {
        let score = try await Self.score(heldOut: true)
        #expect(score.asked.values.reduce(0, +) == 35)
        #expect(score.total >= 14)
    }
}
