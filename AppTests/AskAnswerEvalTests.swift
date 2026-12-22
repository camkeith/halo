import Foundation
import HaloCore
import HaloData
import Testing

@testable import Halo

/// One way to find the passages of an answer: `words` or `hybrid`, with rules that are off by default after a plus, as in
/// `words+fullDates`.
struct AnswerArm: Equatable {
    var name: String
    var byMeaning: Bool
    var trials: RetrievalTrials

    init?(_ name: String) {
        let parts = name.split(separator: "+", omittingEmptySubsequences: false).map(String.init)
        guard ["words", "hybrid"].contains(parts[0]), let trials = RetrievalTrials(names: Array(parts.dropFirst()))
        else { return nil }
        (self.name, byMeaning, self.trials) = (name, parts[0] == "hybrid", trials)
    }

    /// Nil when any name is unknown, so a mistyped rule cannot be measured as if it were on.
    static func list(_ names: String) -> [AnswerArm]? {
        let names = names.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
        let arms = names.compactMap(AnswerArm.init)
        return arms.count == names.count && Set(names).count == names.count ? arms : nil
    }
}

/// What an installed language model answers through Ask's own retrieval, prompt and citation rules, with word search
/// alone and with search by meaning (add-context-retrieval D13). Opt in with `TEST_RUNNER_HALO_ANSWER_EVAL=<directory>`,
/// the directory `RetrievalQualityTests` uses; never in CI. It reads the model store, fills a temporary library and
/// appends to `<directory>/answers-<set>-<model>.jsonl`, skipping what is there, so it can run in short turns. Take the
/// GPU lock first. When an arm searches by meaning, the first run only adds texts to embed; arms of words alone
/// (`HALO_ANSWER_ARMS=words,words+fullDates`) need no search model and score at once. `HALO_ANSWER_QUESTIONS=dates` asks
/// the questions about dates only.
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["HALO_ANSWER_EVAL"] != nil))
struct AskAnswerEvalTests {
    private struct Answer: Codable {
        var id: String
        var stratum: String
        var arm: String
        var reply: String
        var finish: String
        var passages: Int
        /// The place of the passage that holds the answer, from 1.
        var answerRank: Int?
        var cited: [Int]
        var promptTokens: Int
        var firstTokenMilliseconds: Int
        var prefillTokensPerSecond: Double
    }

    private static let environment = ProcessInfo.processInfo.environment

    @Test(.timeLimit(.minutes(60))) func answers() async throws {
        let directory = URL(filePath: Self.environment["HALO_ANSWER_EVAL"]!)
        let heldOut = Self.environment["HALO_RETRIEVAL_HELDOUT"] == "1"
        let set = heldOut ? "heldout" : "dev"
        var questions: [RetrievalCorpus.Question] = try RetrievalCorpus.rows(
            heldOut ? "Evals/retrieval/heldout/questions.jsonl" : "Evals/retrieval/questions.jsonl")
        questions += try RetrievalCorpus.rows("Evals/retrieval/answers/unanswerable-\(set).jsonl")
        let dated: [RetrievalCorpus.Question] = try RetrievalCorpus.rows("Evals/retrieval/answers/dates.jsonl")
        if !heldOut { questions += dated }
        if Self.environment["HALO_ANSWER_QUESTIONS"] == "dates" { questions = dated }
        let arms = try #require(
            AnswerArm.list(Self.environment["HALO_ANSWER_ARMS"] ?? "words,hybrid"), "Unknown arm or rule")
        // A run may end early, and made-up answers matter most.
        questions =
            questions.filter { $0.stratum == "unanswerable" } + questions.filter { $0.stratum != "unanswerable" }
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        try await RetrievalCorpus.fill(fixture.store, heldOut: heldOut)
        try await indexWordsForTests(fixture.store)
        let embedder = try RecordedEmbedder(directory: directory, floor: SemanticSearch.space.floor)
        if arms.contains(where: \.byMeaning) {
            try await indexForTests(fixture.store, embedder)
            for question in questions { _ = try await embedder.embed([question.prompt], purpose: .query) }
            let missing = embedder.unembedded
            guard missing.isEmpty else {
                try JSONEncoder().encode(missing).write(to: directory.appending(path: "texts.json"))
                print("retrieval texts=\(missing.count)")
                return
            }
        }

        let name = try #require(Self.environment["HALO_ANSWER_MODEL"])
        let model = try #require(ModelRegistry.languageModels.first { $0.id == name })
        let output = directory.appending(path: "answers-\(set)-\(name.split(separator: "/").last ?? "").jsonl")
        var done =
            try (try? String(contentsOf: output, encoding: .utf8))?.split(separator: "\n").map {
                try JSONDecoder().decode(Answer.self, from: Data($0.utf8))
            } ?? []
        let seconds = Self.environment["HALO_ANSWER_SECONDS"].flatMap(Double.init) ?? 300
        let deadline = ContinuousClock.now + .seconds(seconds)

        let service = LLMServiceClient.embedded()
        _ = try await service.activate(ActivateRequest(spec: model, loadNow: true))
        _ = try await service.generateStreaming(
            LLMRequest(
                role: .agent, messages: [.init(role: .user, content: "Reply with one word: ready")], maxTokens: 8)
        ) { _ in }
        let scope = AskScope(shipped: [.notes, .meetings, .dictations])
        let locale = Locale(identifier: "en_US")
        // The arms take turns going first, so neither always runs on the warmer or busier Mac.
        for (index, question) in questions.enumerated() {
            for arm in index.isMultiple(of: 2) ? arms : arms.reversed()
            where !done.contains(where: { $0.id == question.id && $0.arm == arm.name }) {
                guard ContinuousClock.now < deadline else { return }
                let retriever = AskRetriever(
                    store: fixture.store, embedder: arm.byMeaning ? embedder : nil, trials: arm.trials)
                let result = try await retriever.retrieve(
                    question.prompt, scope: scope, now: RetrievalCorpus.now, calendar: RetrievalCorpus.calendar,
                    locale: locale)
                let prompt = AskPrompt.build(
                    system: AskPrompt.systemText(now: RetrievalCorpus.now, locale: locale, timeZone: .gmt)
                        + result.datesNote, turns: [],
                    message: question.prompt, attachments: [], passages: result.passages,
                    contextTokens: FitEstimator.agentContext)
                guard case .ready(let messages, let numbers, _) = prompt else {
                    Issue.record("The prompt for \(question.id) does not fit")
                    continue
                }
                var request = LLMRequest(role: .agent, messages: messages, maxTokens: AskPrompt.replyTokens)
                request.expectedModelID = model.id
                let reply = try await service.generateStreaming(request) { _ in }
                let answer = Answer(
                    id: question.id, stratum: question.stratum, arm: arm.name, reply: reply.text,
                    finish: reply.finish.rawValue, passages: numbers.count,
                    answerRank: question.quote.flatMap { quote in
                        result.passages.firstIndex { $0.text.contains(quote) }.map { $0 + 1 }
                    }, cited: AskCitations(reply.text, passages: Set(numbers)).cited,
                    promptTokens: reply.stats.promptTokens,
                    firstTokenMilliseconds: reply.stats.timeToFirstTokenMilliseconds,
                    prefillTokensPerSecond: reply.stats.prefillTokensPerSecond)
                done.append(answer)
                let line = try JSONEncoder().encode(answer) + Data("\n".utf8)
                if let file = try? FileHandle(forWritingTo: output) {
                    try file.seekToEnd()
                    try file.write(contentsOf: line)
                    try file.close()
                } else {
                    try line.write(to: output)
                }
            }
        }
        print("answers complete set=\(set) model=\(name) count=\(done.count)")
    }
}
