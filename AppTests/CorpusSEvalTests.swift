import Foundation
import GRDB
import HaloCore
import HaloUI
import Testing

@testable import Halo
@testable import HaloData

/// The synthetic Corpus S (`Evals/brain/S`) in a temporary library, asked through Ask's own retrieval and through the
/// frozen plain hybrid ranking it is measured against (add-context-retrieval, gates G1 and G2).
struct CorpusS {
    /// What `Evals/brain/paired.py` reads, one line per question.
    struct Observation: Codable, Equatable {
        var id: String
        var answer: String
        var ranked: [String]

        private enum CodingKeys: String, CodingKey {
            case id, answer
            case ranked = "ranked_ids"
        }
    }

    struct Question: Decodable {
        var id: String
        var prompt: String
        var stratum: String
        var evidence: [String]
    }

    private struct Source: Decodable {
        struct Version: Decodable {
            var id: String
            var date: String
            var text: String
        }
        var id: String
        var kind: String
        var date: String
        var title: String?
        var text: String?
        var versions: [Version]?
    }

    private struct Item: Hashable {
        var kind: String
        var id: String
    }

    /// One stored passage. Its name is the same in every run, so ties fall the same way.
    private struct Passage {
        var name: String
        var evidence: String
        var kind: String
        var text: String
        var date: Date
    }

    static let calendar = RetrievalCorpus.calendar
    static let now = Date(timeIntervalSince1970: 1_795_435_200)  // Monday 2026-11-23 12:00 UTC, as in the manifest
    static let locale = Locale(identifier: "en_US")
    static let scope = AskScope(shipped: [.notes, .meetings, .dictations])

    let store: LocalStore
    let embedder: any PassageEmbedder
    let questions: [Question]
    private let rule: PlainHybridRanking
    /// The evidence of each item, first the text it holds now.
    private var evidence: [Item: [String]] = [:]
    private var chunks: [Int64: Passage] = [:]
    private var dictations: [String: Passage] = [:]

    init(store: LocalStore, embedder: any PassageEmbedder) async throws {
        self.store = store
        self.embedder = embedder
        questions = try RetrievalCorpus.rows("Evals/brain/S/questions.jsonl")
        rule = try RetrievalCorpus.json("Evals/brain/plain-hybrid-ranking-v1.json")
        var titles: [String: Int] = [:]
        for source in try RetrievalCorpus.rows("Evals/brain/S/sources.jsonl") as [Source] {
            if let versions = source.versions, let first = versions.first {
                let title = source.title ?? source.id
                let id = try await store.createNote(title: title, body: first.text, at: try Self.day(first.date))
                for version in versions.dropFirst() {
                    try await store.commitNote(
                        id: id, title: title, body: version.text, author: .owner, at: try Self.day(version.date))
                }
                evidence[Item(kind: "note", id: id)] = versions.map(\.id).reversed()
            } else {
                let id = try await RetrievalCorpus.add(
                    .init(id: source.id, kind: source.kind, date: source.date, title: source.title, text: source.text),
                    titles: &titles, to: store)
                evidence[Item(kind: source.kind, id: id)] = [source.id]
                if source.kind == "dictation", let text = source.text {
                    dictations[id] = Passage(
                        name: "\(source.id):0000", evidence: source.id, kind: "dictation", text: text,
                        date: try Self.day(source.date))
                }
            }
        }
        try await indexForTests(store, embedder)
        let names = evidence
        chunks = try await store.withDatabase { db in
            try Dictionary(
                uniqueKeysWithValues: Row.fetchAll(
                    db,
                    sql: """
                        SELECT id, kind, source_id, ordinal, body, observed_at FROM retrieval_chunk
                        WHERE valid_until IS NULL
                        """
                ).map { row -> (Int64, Passage) in
                    let kind: String = row["kind"]
                    let ordinal = String(format: "%04d", row["ordinal"] as Int)
                    guard let name = names[Item(kind: kind, id: row["source_id"])]?.first,
                        let date = StoreTime.retrievalDate(from: row["observed_at"])
                    else { throw StoreError.invalidJournal }
                    return (
                        row["id"],
                        Passage(name: "\(name):\(ordinal)", evidence: name, kind: kind, text: row["body"], date: date)
                    )
                })
        }
    }

    private static func day(_ text: String) throws -> Date { try Date(text + "T09:00:00Z", strategy: .iso8601) }

    /// Both variants for each question, in order. `answer` gets the prompt's messages.
    func observe(
        _ questions: [Question], answer: (_ messages: [LLMMessage]) async throws -> String
    ) async throws -> (baseline: [Observation], candidate: [Observation]) {
        var rows: (baseline: [Observation], candidate: [Observation]) = ([], [])
        for question in questions {
            let plain = try await baseline(question)
            rows.baseline.append(
                Observation(
                    id: question.id, answer: try await answer(try prompt(question, plain.passages, note: "")),
                    ranked: plain.ranked))
            let own = try await AskRetriever(store: store, embedder: embedder).retrieve(
                question.prompt, scope: Self.scope, now: Self.now, calendar: Self.calendar, locale: Self.locale)
            let ranked = try own.sources.map { source in
                let versions = try #require(evidence[Item(kind: source.kind, id: source.itemID)])
                return source.earlierVersionDate == nil ? versions[0] : versions[versions.count - 1]
            }
            rows.candidate.append(
                Observation(
                    id: question.id, answer: try await answer(try prompt(question, own.passages, note: own.datesNote)),
                    ranked: Self.once(ranked)))
        }
        return rows
    }

    private func prompt(_ question: Question, _ passages: [AskPrompt.Passage], note: String) throws -> [LLMMessage] {
        let prompt = AskPrompt.build(
            system: AskPrompt.systemText(now: Self.now, locale: Self.locale, timeZone: .gmt) + note, turns: [],
            message: question.prompt, attachments: [], passages: passages, contextTokens: FitEstimator.agentContext)
        guard case .ready(let messages, _, _) = prompt else {
            throw MemoryEvaluation.Failure("The prompt for \(question.id) does not fit")
        }
        return messages
    }

    /// Plain BM25 and vectors over the text as it is now, joined and aged by the frozen rule. It reads no date from the
    /// question, so nothing bounds the search; the words of a date are words like any other.
    private func baseline(_ question: Question) async throws -> (ranked: [String], passages: [AskPrompt.Passage]) {
        let terms = Self.once(
            question.prompt.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
                .filter { !Self.functionWords.contains($0) }
        ).map { AskQuery.Term(text: $0) }
        let query = AskQuery(terms: terms)
        let request = RetrievalLexicalQuery(query: query, notes: .all, meetings: true)
        let limit = rule.lexicalCutoff
        var found = try await store.withDatabase { db -> [(name: Int64, score: Double)] in
            guard let plan = try RetrievalLexicalPlan(request) else { return [] }
            return try plan.rows(in: db, limit: limit).map { ($0["id"], $0["score"]) }
        }.compactMap { row in chunks[row.name].map { (passage: $0, score: row.score) } }
        found += try await store.searchLibrary(
            SearchQuery.askEvidence(query), kinds: [.dictation], calendar: Self.calendar, limit: limit
        ).groups.flatMap(\.hits).compactMap { hit in dictations[hit.id].map { (passage: $0, score: hit.rank ?? 0) } }
        let words = found.sorted { ($0.score, $0.passage.name) < ($1.score, $1.passage.name) }.map(\.passage)

        let vector = try await embedder.embed([question.prompt], purpose: .query)[0]
        // Up to two parts of a passage have a vector each, and the closer one stands for it.
        let close = try await store.semanticPassages(
            near: vector, query: request, dictations: true, space: embedder.space, limit: rule.semanticCutoff * 2,
            perItem: .max)
        var excerpts: [String: String] = [:]
        var meaning: [String] = []
        for hit in close {
            guard let passage = hit.passage.map({ chunks[$0.citation.indexedID] }) ?? dictations[hit.id],
                excerpts[passage.name] == nil
            else { continue }
            excerpts[passage.name] = hit.text
            meaning.append(passage.name)
        }

        let named = Dictionary(
            (Array(chunks.values) + Array(dictations.values)).map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })
        let ranked = rule.ranked(words: words.map(\.name), meaning: meaning, isBounded: false) { name in
            named[name].map { Self.now.timeIntervalSince($0.date) } ?? 0
        }.compactMap { named[$0.id] }
        // The same room as Ask has on this tier, so only the choice of passages differs.
        let time = AskTimeFormat(locale: Self.locale, calendar: Self.calendar)
        var passages: [AskPrompt.Passage] = []
        var tokens = 1_000
        for passage in ranked where passages.count < 12 {
            let matches = AskPassages.matches(in: passage.text, terms: terms)
            let text =
                excerpts[passage.name]
                ?? AskPassages.windows(text: passage.text, matches: matches.isEmpty ? [0..<0] : matches).first?.text
                ?? ""
            let source = "\(passage.kind.capitalized) · \(time.time(passage.date, now: Self.now))"
            let cost = AskPrompt.tokens(source) + AskPrompt.tokens(text)
            guard !text.isEmpty, cost <= tokens else { continue }
            tokens -= cost
            passages.append(.init(source: source, text: text))
        }
        return (Self.once(ranked.map(\.evidence)), passages)
    }

    private static func once(_ names: [String]) -> [String] {
        var seen: Set<String> = []
        return names.filter { seen.insert($0).inserted }
    }

    private static let functionWords: Set<String> = [
        "a", "about", "an", "and", "are", "at", "by", "did", "do", "does", "for", "from", "how", "in", "is", "it",
        "many", "of", "on", "or", "s", "the", "to", "was", "were", "what", "when", "where", "which", "who", "whom",
        "whose", "with",
    ]

    static func write(_ rows: [Observation], to file: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let lines = try rows.map { String(decoding: try encoder.encode($0), as: UTF8.self) + "\n" }
        try Data(lines.joined().utf8).write(to: file)
    }
}

/// A fixed direction per word, so texts that share words are close. It stands in for the search model.
struct WordEmbedder: PassageEmbedder {
    var space: EmbeddingSpace {
        EmbeddingSpace(modelID: "words", revision: "1", dimensions: 128, scheme: 1, floor: 0.2)
    }

    func embed(_ texts: [String], purpose: EmbeddingPurpose) async throws -> [[Float]] {
        texts.map { text in
            var vector = [Float](repeating: 0, count: space.dimensions)
            vector[0] = 0.01
            for word in text.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }) {
                // FNV-1a: the same in every run, unlike Swift's own hashing.
                var hash: UInt64 = 14_695_981_039_346_656_037
                for byte in word.utf8 { hash = (hash ^ UInt64(byte)) &* 1_099_511_628_211 }
                vector[Int(hash % UInt64(space.dimensions))] += 1
            }
            return vector
        }
    }
}

/// The producer itself, with no model: each question once for each variant, and only evidence that exists. A sample of
/// every kind of question, because all 151 take minutes in a Debug build.
@Suite struct CorpusSProducerTests {
    @Test(.timeLimit(.minutes(10))) func bothVariantsAnswerWithKnownEvidence() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let corpus = try await CorpusS(store: fixture.store, embedder: WordEmbedder())
        #expect(corpus.questions.count == 151)
        let kinds = Dictionary(grouping: corpus.questions, by: \.stratum)
        #expect(kinds.count == 11)
        let dated = kinds["time-window"]?.prefix(8) ?? []
        let sample = kinds.filter { $0.key != "time-window" }.sorted { $0.key < $1.key }.flatMap { $0.value.prefix(2) }
        let echo = { (messages: [LLMMessage]) in String(messages.last?.content.prefix(80) ?? "") }
        let rows = try await corpus.observe(dated + sample) { messages in echo(messages) }
        let sources = try String(
            contentsOf: RetrievalCorpus.root.appending(path: "Evals/brain/S/sources.jsonl"), encoding: .utf8)
        for variant in [rows.baseline, rows.candidate] {
            #expect(variant.map(\.id) == (dated + sample).map(\.id))
            for row in variant {
                #expect(!row.answer.isEmpty && Set(row.ranked).count == row.ranked.count, "\(row.id)")
                #expect(row.ranked.allSatisfy { sources.contains("\"id\": \"\($0)\"") }, "\(row.id)")
            }
            #expect(variant.contains { !$0.ranked.isEmpty })
        }
        // Ask reads the day in the question and the comparator does not, which is what gate G2 measures.
        func places(_ rows: [CorpusS.Observation]) -> [Int] {
            zip(dated, rows).map { question, row in
                row.ranked.firstIndex { question.evidence.contains($0) }.map { $0 + 1 } ?? .max
            }
        }
        #expect(places(rows.candidate).allSatisfy { $0 <= 5 })
        #expect(places(rows.candidate).count { $0 == 1 } > places(rows.baseline).count { $0 == 1 })
        // The current text only: an earlier version is never evidence for the comparator.
        #expect(!rows.baseline.contains { $0.ranked.contains { $0.hasPrefix("b") && $0.hasSuffix("a") } })

        let again = try await corpus.observe(Array(sample.prefix(4))) { messages in echo(messages) }
        #expect(again.baseline == Array(rows.baseline[dated.count...].prefix(4)))
        #expect(again.candidate == Array(rows.candidate[dated.count...].prefix(4)))
    }
}

/// The run that gates G1 and G2 read, with the installed search model and a language model. Opt in with
/// `TEST_RUNNER_HALO_CORPUS_S=<directory>` and `TEST_RUNNER_HALO_CORPUS_S_MODEL=<model id>`; never set in CI. It writes
/// `baseline.jsonl` and `candidate.jsonl` for `Evals/brain/paired.py`. A model that is missing fails the run, so a
/// score without vectors or answers never exists.
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["HALO_CORPUS_S"] != nil))
struct CorpusSEvalTests {
    @Test(.timeLimit(.minutes(180))) func observations() async throws {
        let environment = ProcessInfo.processInfo.environment
        let directory = URL(filePath: environment["HALO_CORPUS_S"]!)
        let name = try #require(environment["HALO_CORPUS_S_MODEL"], "Name the language model that answers")
        let model = try #require(ModelRegistry.languageModels.first { $0.id == name })
        let service = LLMServiceClient.embedded()
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let corpus = try await CorpusS(
            store: fixture.store, embedder: ServiceEmbedder(client: service, isAvailable: { true }))
        _ = try await service.activate(ActivateRequest(spec: model, loadNow: true))
        let rows = try await corpus.observe(corpus.questions) { messages in
            var request = LLMRequest(role: .agent, messages: messages, maxTokens: AskPrompt.replyTokens)
            request.expectedModelID = model.id
            return try await service.generateStreaming(request) { _ in }.text
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try CorpusS.write(rows.baseline, to: directory.appending(path: "baseline.jsonl"))
        try CorpusS.write(rows.candidate, to: directory.appending(path: "candidate.jsonl"))
        print("corpus s observations=\(rows.candidate.count) model=\(name)")
    }
}
