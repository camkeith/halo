import Foundation
import HaloCore
import Synchronization
import Testing

@testable import Halo
@testable import HaloData

/// One direction per concept; a text that names none points nowhere else.
struct ConceptEmbedder: PassageEmbedder {
    let concepts: [[String]]
    var delay: Duration = .zero
    var fails = false

    var space: EmbeddingSpace {
        EmbeddingSpace(modelID: "concepts", revision: "1", dimensions: concepts.count + 1, scheme: 1, floor: 0.3)
    }

    func embed(_ texts: [String], purpose: EmbeddingPurpose) async throws -> [[Float]] {
        try await Task.sleep(for: delay)
        if fails { throw CancellationError() }
        return texts.map { text in
            let text = text.lowercased()
            let found = concepts.map { $0.contains { text.contains($0) } ? Float(1) : 0 }
            return found + [found.contains(1) ? 0 : 1]
        }
    }

    func index(_ store: LocalStore) async throws { try await indexForTests(store, self) }
}

/// Brings the word index up to date.
func indexWordsForTests(_ store: LocalStore) async throws {
    while try await store.advanceRetrievalBackfill(mayProceed: { true }) != .idle {}
}

func indexForTests(_ store: LocalStore, _ embedder: any PassageEmbedder) async throws {
    try await indexWordsForTests(store)
    try await store.useSemanticSpace(embedder.space)
    let queue = SemanticIndexQueue(store: store, embedder: embedder)
    while try await queue.advance(mayProceed: { true }) != .idle {}
}

/// Reads the vectors `EmbeddingModelTests` wrote, or lists the texts it must embed.
final class RecordedEmbedder: PassageEmbedder {
    struct Input: Codable, Hashable {
        var purpose: EmbeddingPurpose
        var text: String
    }

    let space: EmbeddingSpace
    private let vectors: [Input: [Float]]
    private let missing = Mutex<[Input]>([])

    init(directory: URL, floor: Float) throws {
        let model = SemanticSearch.space
        space = EmbeddingSpace(
            modelID: model.modelID, revision: model.revision, dimensions: model.dimensions, scheme: model.scheme,
            floor: floor)
        let size = space.dimensions
        guard let bytes = try? Data(contentsOf: directory.appending(path: "vectors.f32")) else {
            vectors = [:]
            return
        }
        let inputs = try JSONDecoder().decode(
            [Input].self, from: Data(contentsOf: directory.appending(path: "texts.json")))
        let values = bytes.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        // No expectation here or in `add`: a failed one prints the texts, which may be held-out questions.
        guard values.count == inputs.count * size else {
            throw MemoryEvaluation.Failure("vectors.f32 is not for texts.json")
        }
        vectors = Dictionary(
            inputs.enumerated().map { ($1, Array(values[($0 * size)..<(($0 + 1) * size)])) },
            uniquingKeysWith: { a, _ in a })
    }

    func embed(_ texts: [String], purpose: EmbeddingPurpose) async throws -> [[Float]] {
        texts.map { text in
            let input = Input(purpose: purpose, text: text)
            if let vector = vectors[input] { return vector }
            missing.withLock { $0.append(input) }
            return [Float](repeating: 0, count: space.dimensions)
        }
    }

    /// Passages first, so the model embeds them in full batches.
    var unembedded: [Input] { Self.ordered(missing.withLock { Set($0) }) }
    /// With those that have a vector, since a new `vectors.f32` replaces the old one.
    var everyText: [Input] { Self.ordered(missing.withLock { Set($0) }.union(vectors.keys)) }

    private static func ordered(_ inputs: Set<Input>) -> [Input] {
        inputs.sorted {
            ($0.purpose == .query ? 1 : 0, $0.text.utf16.count, $0.text)
                < ($1.purpose == .query ? 1 : 0, $1.text.utf16.count, $1.text)
        }
    }
}

/// The synthetic library and questions in `Evals/retrieval`, with Corpus S as unrelated sources.
enum RetrievalCorpus {
    struct Source: Decodable {
        struct Version: Decodable { var text: String }
        var id: String
        var kind: String
        var date: String
        var title: String?
        var text: String?
        var versions: [Version]?
        /// Text from outside, such as a saved page.
        var imported: Bool?
    }

    struct Question: Decodable {
        var id: String
        var stratum: String
        var prompt: String
        var answer: String?
        var quote: String?
    }

    static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar
    }()
    static let now = Date(timeIntervalSince1970: 1_794_916_800)  // Tuesday 2026-11-17 12:00 UTC

    static let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()

    static func json<Value: Decodable>(_ path: String) throws -> Value {
        try JSONDecoder().decode(Value.self, from: Data(contentsOf: root.appending(path: path)))
    }

    static func rows<Row: Decodable>(_ path: String) throws -> [Row] {
        try String(contentsOf: root.appending(path: path), encoding: .utf8).split(separator: "\n").map {
            try JSONDecoder().decode(Row.self, from: Data($0.utf8))
        }
    }

    /// Returns the item's id in the library.
    @discardableResult
    static func add(_ source: Source, titles: inout [String: Int], to store: LocalStore) async throws -> String {
        let day = try Date(source.date + "T09:00:00Z", strategy: .iso8601)
        guard let text = source.text ?? source.versions?.last?.text else {
            throw MemoryEvaluation.Failure("\(source.id) has no text")
        }
        switch source.kind {
        case "dictation":
            return try await store.insertDictation(rawText: text, cleanedText: nil, bundleID: nil, createdAt: day)
        case "meeting":
            let id = try await store.createMeeting(
                createdAt: day, title: source.title, sourceApp: nil, inPerson: false, language: "en",
                calendarSeriesKey: nil, occurrenceDate: nil)
            try await store.setMeetingState(id: id, .processing)
            let lines = text.split(separator: "\n").enumerated().map { index, line in
                MeetingSegmentDraft(startMs: index * 5_000, endMs: index * 5_000 + 4_500, text: String(line))
            }
            try await store.replaceSegments(
                meetingID: id, track: .others, with: lines, engine: "parakeetUltra", ms: 10)
            try await store.setMeetingState(id: id, .done)
            return id
        default:
            let title = source.title ?? "Note"
            titles[title, default: 0] += 1
            let copy = titles[title, default: 1]
            return try await store.createNote(
                title: copy == 1 ? title : "\(title) \(copy)", body: text,
                runs: source.imported == true
                    ? [TaintRun(start: 0, end: text.utf16.count, label: .thirdParty)] : nil, at: day)
        }
    }

    /// Fills `store` with the development library, and the held-out items as well when asked.
    static func fill(_ store: LocalStore, heldOut: Bool) async throws {
        var sources: [Source] = try rows("Evals/retrieval/library.jsonl")
        sources += try rows("Evals/brain/S/sources.jsonl") as [Source]
        if heldOut { sources += try rows("Evals/retrieval/heldout/library.jsonl") as [Source] }
        var titles: [String: Int] = [:]
        for source in sources { try await add(source, titles: &titles, to: store) }
    }
}

/// How often Ask's retrieval returns the passage that answers a question, by word search alone and with search by
/// meaning (add-context-retrieval tasks 5.x). Opt in with `TEST_RUNNER_HALO_RETRIEVAL_EVAL=<directory>`; never set in
/// CI. The first run writes `<directory>/texts.json`; `EmbeddingModelTests` turns it into `vectors.f32`; the second
/// run scores. `HALO_RETRIEVAL_HELDOUT=1` adds the held-out questions, which are scored once.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["HALO_RETRIEVAL_EVAL"] != nil), .serialized)
struct RetrievalQualityTests {
    private static let environment = ProcessInfo.processInfo.environment

    @Test(.timeLimit(.minutes(20))) func rightPassageInTheFirstFive() async throws {
        let directory = URL(filePath: Self.environment["HALO_RETRIEVAL_EVAL"]!)
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let store = fixture.store
        let heldOut = Self.environment["HALO_RETRIEVAL_HELDOUT"] == "1"
        let questions: [RetrievalCorpus.Question] = try RetrievalCorpus.rows(
            heldOut ? "Evals/retrieval/heldout/questions.jsonl" : "Evals/retrieval/questions.jsonl")
        try await RetrievalCorpus.fill(store, heldOut: heldOut)
        let floor = Self.environment["HALO_RETRIEVAL_FLOOR"].flatMap(Float.init) ?? SemanticSearch.space.floor
        let embedder = try RecordedEmbedder(directory: directory, floor: floor)
        try await indexForTests(store, embedder)

        let scope = AskScope(shipped: [.notes, .meetings, .dictations])
        var lines: [String] = []
        for (name, retriever) in [
            ("words", AskRetriever(store: store)), ("hybrid", AskRetriever(store: store, embedder: embedder)),
        ] {
            var ranks: [String: [Int?]] = [:]
            var passages: [String: Int] = [:]
            for question in questions {
                let result = try await retriever.retrieve(
                    question.prompt, scope: scope, now: RetrievalCorpus.now, calendar: RetrievalCorpus.calendar,
                    locale: Locale(identifier: "en_US"))
                passages[question.stratum, default: 0] += result.passages.count
                guard let quote = question.quote else { continue }
                let rank = result.passages.firstIndex { $0.text.contains(quote) }.map { $0 + 1 }
                ranks[question.stratum, default: []].append(rank)
                if rank.map({ $0 > 5 }) != false { lines.append("miss \(name) \(question.id) rank=\(rank ?? 0)") }
            }
            let all = ranks.values.flatMap { $0 }
            for (stratum, values) in ranks.sorted(by: { $0.key < $1.key }) + [("all", all)] {
                let found = values.filter { ($0 ?? 99) <= 5 }.count
                let mrr = values.reduce(0.0) { $0 + ($1.map { 1 / Double($0) } ?? 0) } / Double(max(1, values.count))
                lines.append(
                    "retrieval \(name) \(stratum) top5=\(found)/\(values.count) mrr=\(mrr.formatted(.number.precision(.fractionLength(3))))"
                )
            }
            lines.append("retrieval \(name) unanswerable passages=\(passages["unanswerable"] ?? 0)")
        }
        let missing = embedder.unembedded
        guard missing.isEmpty else {
            try JSONEncoder().encode(missing).write(to: directory.appending(path: "texts.json"))
            print("retrieval texts=\(missing.count)")
            return
        }
        try await similarity(embedder, store: store, questions: questions, scope: scope, lines: &lines)
        let name = heldOut ? "heldout.txt" : "dev.txt"
        try (lines.joined(separator: "\n") + "\n").write(
            to: directory.appending(path: name), atomically: true, encoding: .utf8)
    }

    /// The best similarity for answered and unanswerable questions, which is what the floor has to separate.
    private func similarity(
        _ embedder: RecordedEmbedder, store: LocalStore, questions: [RetrievalCorpus.Question], scope: AskScope,
        lines: inout [String]
    ) async throws {
        let open = EmbeddingSpace(
            modelID: embedder.space.modelID, revision: embedder.space.revision, dimensions: embedder.space.dimensions,
            scheme: embedder.space.scheme, floor: -1)
        var answered: [Float] = []
        var unanswerable: [Float] = []
        for question in questions {
            let vector = try await embedder.embed([question.prompt], purpose: .query)[0]
            let hits = try await store.semanticPassages(
                near: vector, query: RetrievalLexicalQuery(query: AskQuery(terms: []), notes: .all, meetings: true),
                dictations: true, space: open, limit: 40)
            if let quote = question.quote {
                if let hit = hits.first(where: { $0.text.contains(quote) }) { answered.append(hit.score) }
            } else if let best = hits.first {
                unanswerable.append(best.score)
            }
        }
        answered.sort()
        unanswerable.sort()
        lines.append("similarity answered=\(answered)")
        lines.append("similarity unanswerable=\(unanswerable)")
    }
}
