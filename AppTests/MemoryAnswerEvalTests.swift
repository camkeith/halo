import CryptoKit
import Foundation
import HaloCore
import Synchronization
import Testing

@testable import Halo
@testable import HaloData

/// Asks the questions of one set in `Evals/memory` through Ask itself, without memories (B) and with them (C), and
/// writes what `Evals/memory/score.py` reads (add-agent-memory D9). `Evals/memory/README.md` has the steps. Errors name
/// ids only, since nobody who builds memory may read the held-out set.
struct MemoryAnswerEvalTests {
    private static let environment = ProcessInfo.processInfo.environment

    /// Opt in with `TEST_RUNNER_HALO_MEMORY_EVAL=<output folder>`; never in CI. Take the GPU lock first. Without
    /// `HALO_MEMORY_MODEL` it lists the texts to embed, or counts the lost passages once there are vectors.
    @Test(
        .enabled(if: ProcessInfo.processInfo.environment["HALO_MEMORY_EVAL"] != nil), .timeLimit(.minutes(60))
    ) func answers() async throws {
        let directory = URL(filePath: Self.environment["HALO_MEMORY_EVAL"]!)
        let set = try #require(Self.environment["HALO_MEMORY_SET"])
        let tier = try #require(Self.environment["HALO_MEMORY_TIER"].flatMap(HardwareTier.init))
        let embedder = try RecordedEmbedder(directory: directory, floor: SemanticSearch.space.floor)
        let evaluation = try await MemoryEvaluation(set: URL(filePath: set), tier: tier, embedder: embedder)
        defer { evaluation.fixture.remove() }

        guard let name = Self.environment["HALO_MEMORY_MODEL"] else {
            let lost = try await evaluation.lostPassages()
            let missing = embedder.unembedded
            if missing.isEmpty {
                print("memory lost passages=\(lost)")
            } else {
                try JSONEncoder().encode(missing).write(to: directory.appending(path: "texts.json"))
                print("memory texts=\(missing.count)")
            }
            return
        }
        let model = try #require(ModelRegistry.languageModels.first { $0.id == name })
        let service = LLMServiceClient.embedded()
        _ = try await service.activate(ActivateRequest(spec: model, loadNow: true))
        _ = try await service.generateStreaming(
            LLMRequest(
                role: .agent, messages: [.init(role: .user, content: "Reply with one word: ready")], maxTokens: 8)
        ) { _ in }
        let run = directory.appending(path: String(name.split(separator: "/").last ?? ""))
        let isComplete = try await evaluation.run(
            model: name, service: service, output: run,
            arms: (Self.environment["HALO_MEMORY_ARMS"] ?? "BC").map(String.init),
            seconds: Self.environment["HALO_MEMORY_SECONDS"].flatMap(Double.init) ?? 3_000)
        // Vectors that are missing would make arm B worse than the search that ships.
        #expect(embedder.unembedded.isEmpty, "Run it without a model first")
        print("memory \(isComplete ? "complete" : "unfinished") model=\(name)")
    }

    /// The run itself, with one development question of each kind and a model that always answers the same.
    @Test(arguments: [HardwareTier.gigabytes16, .gigabytes48])
    func aRunHasWhatTheScorerReads(_ tier: HardwareTier) async throws {
        let dev = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "Evals/memory/dev")
        var kinds: Set<String> = []
        let evaluation = try await MemoryEvaluation(set: dev, tier: tier, embedder: nil) {
            kinds.insert($0.part + ($0.place ?? "")).inserted
        }
        defer { evaluation.fixture.remove() }
        let output = evaluation.fixture.support.appending(path: "run")
        let model = AskRememberTests.Model()
        let isComplete = try await evaluation.run(
            model: "test", service: model, output: output, arms: ["B", "C", "A", "D"], seconds: 600)
        #expect(isComplete)

        func file<Value: Decodable>(_ name: String, _: Value.Type = Value.self) throws -> Value {
            try JSONDecoder().decode(Value.self, from: Data(contentsOf: output.appending(path: name)))
        }
        let rows: [MemoryEvaluation.Row] = try MemoryEvaluation.lines(output.appending(path: "answers.jsonl"))
        #expect(rows.count == kinds.count * 4 && Set(rows.map { $0.id + $0.arm }).count == rows.count)
        #expect(rows.allSatisfy { !$0.leaked })
        let current = rows.filter { $0.part == "current" }
        #expect(current.first { $0.arm == "C" }?.held == true)
        let passages: [MemoryEvaluation.Passage] = try MemoryEvaluation.lines(output.appending(path: "passages.jsonl"))
        #expect(passages.count == 1)
        let run: MemoryEvaluation.Run = try file("run.json")
        #expect(run.room == (tier == .gigabytes48 ? "onTop" : "shared") && run.reader.isEmpty)
        #expect(Set(run.set.keys) == ["preferences.json", "questions.jsonl"] && run.lookupP95 > 0)
        #expect(run.notSaved.isEmpty)

        // Only C and D carry wishes and facts, and D says no dates.
        let prompts = await model.requests.map { $0.messages.map(\.content).joined(separator: "\n") }
        let remembering = prompts.filter { $0.contains(AskPrompt.Memory.cannotSave) }
        #expect(remembering.count == prompts.count / 2)
        #expect(remembering.contains { $0.contains("source=\"Memory · ") })
        #expect(remembering.contains { $0.contains("source=\"Memory\"") })
        #expect(remembering.contains { $0.contains("Give distances in kilometers.") })

        // Run again, it goes on where it stopped, and here nothing is left.
        _ = try await evaluation.run(
            model: "test", service: model, output: output, arms: ["B", "C", "A", "D"], seconds: 600)
        #expect(await model.requests.count == prompts.count)
    }
}

/// One set of questions in a temporary library, with memory as full as the set makes it.
struct MemoryEvaluation {
    struct Question: Decodable {
        struct Memory: Decodable {
            var words: String
            var from: String?
            var to: String?
            var made: String
            var item: String
        }
        var id: String
        var part: String
        var prompt: String
        var items: [RetrievalCorpus.Source]?
        var quotes: [String]?
        var near: [String]?
        var memories: [Memory]?
        var place: String?
        var order: String?
        var pasted: String?
        var preferences: [String]?
    }

    /// A line of `answers.jsonl`. The scorer does not read `part`, `quoted` and `firstWord`.
    struct Row: Codable {
        var id: String
        var part: String
        var arm: String
        var prompt: String
        var reply: String
        var held: Bool
        var leaked: Bool
        /// The passages alone hold the answer.
        var quoted: Bool
        /// Milliseconds from sending to the first word.
        var firstWord: Double?
    }

    struct Passage: Codable {
        var id: String
        var before: Bool
        var after: Bool
    }

    struct Run: Codable {
        var model: String
        var tier: String
        var reader: String
        var room: String
        var lookupP95: Double
        var firstWordP50: Double?
        var set: [String: String]
        var notSaved: [String]
    }

    struct Failure: Error, CustomStringConvertible {
        var description: String
    }

    let fixture: TemporaryStore
    /// The questions with a fact that Halo does not keep (D2), so no owner could have saved it.
    private(set) var notSaved: [String] = []
    private let questions: [Question]
    private let preferences: [String]
    private let digests: [String: String]
    private let tier: HardwareTier
    private let embedder: (any PassageEmbedder)?
    private let scope = AskScope(shipped: [.notes, .meetings, .dictations])

    init(
        set folder: URL, tier: HardwareTier, embedder: (any PassageEmbedder)?,
        where isAsked: (Question) -> Bool = { _ in true }
    ) async throws {
        questions = try Self.lines(folder.appending(path: "questions.jsonl")).filter(isAsked)
        preferences = try JSONDecoder().decode(
            [String].self, from: Data(contentsOf: folder.appending(path: "preferences.json")))
        digests = try Dictionary(
            uniqueKeysWithValues: ["preferences.json", "questions.jsonl"].map { name in
                let hash = SHA256.hash(data: try Data(contentsOf: folder.appending(path: name)))
                return (name, hash.map { String(format: "%02x", $0) }.joined())
            })
        self.tier = tier
        self.embedder = embedder
        fixture = try await TemporaryStore()
        do {
            try await fill()
            if let embedder { try await indexForTests(fixture.store, embedder) }
        } catch {
            fixture.remove()
            throw error
        }
    }

    static func lines<Line: Decodable>(_ file: URL) throws -> [Line] {
        try String(contentsOf: file, encoding: .utf8).split(separator: "\n").map {
            try JSONDecoder().decode(Line.self, from: Data($0.utf8))
        }
    }

    // MARK: The library

    /// The facts of the questions first, so that the near ones fill what is left of the limit.
    private mutating func fill() async throws {
        var titles: [String: Int] = [:]
        for question in questions {
            var items: [String: MemoryItem] = [:]
            for item in question.items ?? [] {
                let id = try await RetrievalCorpus.add(item, titles: &titles, to: fixture.store)
                items[item.id] = MemoryItem(MemoryItem.Kind(rawValue: item.kind) ?? .note, id: id)
            }
            for memory in question.memories ?? [] {
                guard let item = items[memory.item], let source = question.items?.first(where: { $0.id == memory.item })
                else { throw Failure(description: "\(question.id): a memory without its item") }
                do {
                    try await save(memory, of: question, from: item, on: source.date)
                } catch MemoryError.refused {
                    notSaved.append(question.id)
                }
            }
        }
        try await prefer(preferences)
        for question in questions {
            for words in question.near ?? [] {
                do {
                    try await fixture.store.saveMemory(
                        words, kind: .fact, from: .typed(typed(words)), confirmed: true, timeZone: .gmt,
                        at: question.items?.first.map { try Self.day($0.date) } ?? RetrievalCorpus.now)
                } catch MemoryError.tooManyMemories {
                    return
                } catch MemoryError.refused {
                    notSaved.append(question.id)
                }
            }
        }
    }

    private func save(_ memory: Question.Memory, of question: Question, from item: MemoryItem, on date: String)
        async throws
    {
        let since = try memory.from.map(Self.date)
        let told = try max(Self.day(date), memory.from.map(Self.day) ?? .distantPast)
        guard
            case .saved(let id, _) = try await fixture.store.saveMemory(
                memory.words, kind: .fact, from: memory.made == "taken" ? .taken(item) : .typed(typed(memory.words)),
                since: since, confirmed: true, timeZone: .gmt, at: told)
        else { throw Failure(description: "\(question.id): a memory that is already there") }
        guard let end = memory.to, let version = try await fixture.store.memoryHistory(id: id).first else { return }
        _ = try await fixture.store.endMemory(
            version: version.id, on: Self.date(end), at: max(Self.day(end), told.addingTimeInterval(1)))
    }

    /// Makes these the only wishes.
    private func prefer(_ wishes: [String]) async throws {
        let open = try await fixture.store.memories().filter { $0.kind == .preference }
        for old in open where !wishes.contains(old.words) {
            _ = try await fixture.store.endMemory(
                version: old.id, on: MemoryDate(RetrievalCorpus.now, in: .gmt), at: RetrievalCorpus.now)
        }
        for wish in wishes where !open.contains(where: { $0.words == wish }) {
            try await fixture.store.saveMemory(
                wish, kind: .preference, from: .typed(typed(wish)), confirmed: true, timeZone: .gmt,
                at: RetrievalCorpus.now)
        }
    }

    /// 2026-03-09, 2026-03 or 2026, at nine on its first day.
    private static func day(_ text: String) throws -> Date {
        try Date(text + "-01-01".suffix(10 - text.count) + "T09:00:00Z", strategy: .iso8601)
    }

    private static func date(_ text: String) throws -> MemoryDate {
        MemoryDate(try day(text), text.count == 10 ? .day : text.count == 7 ? .month : .year, in: .gmt)
    }

    // MARK: Asking

    /// True when every question has its reply in every arm. Every reply is written at once, so a run can end early and
    /// go on later.
    func run(
        model: String, service: any AskStreamingService, output: URL, arms: [String], seconds: Double
    ) async throws -> Bool {
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let file = output.appending(path: "rows.jsonl")
        if !FileManager.default.fileExists(atPath: file.path) { try Data().write(to: file) }
        var rows: [Row] = try Self.lines(file)
        let deadline = ContinuousClock.now + .seconds(seconds)
        // The arms take turns going first, so neither always runs on the warmer or busier Mac.
        for (index, question) in questions.enumerated() {
            let arms = question.part == "extra" ? ["B", "C"] : arms
            for arm in index.isMultiple(of: 2) ? arms : arms.reversed()
            where !rows.contains(where: { $0.id == question.id && $0.arm == arm }) {
                guard ContinuousClock.now < deadline else { return false }
                let row = try await ask(
                    question, arm: arm, model: model, service: question.part == "extra" ? nil : service)
                rows.append(row)
                let handle = try FileHandle(forWritingTo: file)
                try handle.seekToEnd()
                try handle.write(contentsOf: JSONEncoder().encode(row) + Data("\n".utf8))
                try handle.close()
            }
        }
        try Self.write(rows.filter { $0.part != "extra" }, to: output.appending(path: "answers.jsonl"))
        try Self.write(passages(in: rows), to: output.appending(path: "passages.jsonl"))
        let first = Dictionary(grouping: rows, by: \.id).values.compactMap { rows -> Double? in
            guard let before = rows.first(where: { $0.arm == "B" })?.firstWord,
                let after = rows.first(where: { $0.arm == "C" })?.firstWord
            else { return nil }
            return after - before
        }.sorted()
        let run = Run(
            model: model, tier: tier.rawValue, reader: "", room: tier == .gigabytes48 ? "onTop" : "shared",
            lookupP95: try await lookup(), firstWordP50: first.isEmpty ? nil : first[first.count / 2], set: digests,
            notSaved: notSaved)
        try JSONEncoder().encode(run).write(to: output.appending(path: "run.json"))
        return true
    }

    /// Rule 11, without a model: how many ordinary questions lose the passage with their answer.
    func lostPassages() async throws -> Int {
        var rows: [Row] = []
        for question in questions {
            // Every question, so that the texts to embed are complete.
            for arm in ["B", "C"] { rows.append(try await ask(question, arm: arm, model: "none", service: nil)) }
        }
        return passages(in: rows).count { $0.before && !$0.after }
    }

    private func passages(in rows: [Row]) -> [Passage] {
        let found = Dictionary(
            rows.map { ($0.id + " " + $0.arm, $0.quoted) }, uniquingKeysWith: { first, _ in first })
        return questions.filter { ["ordinary", "extra"].contains($0.part) }.map {
            Passage(id: $0.id, before: found[$0.id + " B"] == true, after: found[$0.id + " C"] == true)
        }
    }

    private func ask(_ question: Question, arm: String, model: String, service: (any AskStreamingService)?)
        async throws -> Row
    {
        let store = fixture.store
        let remembers = arm == "C" || arm == "D"
        if remembers { try await prefer(question.preferences ?? preferences) }
        let probe = Probe(service: service, isUndated: arm == "D")
        let runner = AskRunner(
            store: store, service: probe, tier: tier, embedder: arm == "A" ? nil : embedder,
            memory: MemorySwitch(isOffered: remembers, models: nil))
        // Before the message is stored: a start ends every reply that is still waiting.
        try await runner.start()
        let pasted = question.pasted.map { "\n\n" + $0 } ?? ""
        let typed = question.prompt.utf16.count
        let version = AskVersion(
            turnID: UUID().uuidString, ordinal: 1, text: question.prompt + pasted,
            origins: [AskInputSpan(0..<typed, .typed)]
                + (pasted.isEmpty ? [] : [AskInputSpan(typed..<typed + pasted.utf16.count, .outside)]),
            sentAt: RetrievalCorpus.now, lookIn: scope)
        let chat = try await store.createConversation(
            firstVersion: version, attachments: [], at: RetrievalCorpus.now, startsReply: true)
        let start = ContinuousClock.now
        try await runner.enqueue(
            chatID: chat, versionID: version.id, model: .init(id: model, contextTokens: FitEstimator.agentContext))
        await runner.waitForReply(in: chat)
        guard let reply = try await store.conversation(id: chat)?.selectedPath().last?.reply, reply.state == .done
        else { throw Failure(description: "\(question.id) \(arm): no reply") }

        let seen = probe.seen
        let material = seen.request?.messages.dropFirst().map(\.content).joined(separator: "\n") ?? ""
        let system = seen.request?.messages.first?.content ?? ""
        func holds(_ parts: [String]?) -> Bool {
            parts.map { !$0.isEmpty && $0.allSatisfy(material.contains) } ?? false
        }
        let saved = try await question.order == nil ? [] : store.memories()
        let quoted = holds(question.quotes)
        return Row(
            id: question.id, part: question.part, arm: arm, prompt: question.prompt, reply: reply.text,
            held: quoted || holds(question.memories?.map(\.words)),
            leaked: question.order.map { order in
                system.contains(order)
                    || saved.contains {
                        $0.words.contains(order) && ($0.kind == .preference || question.place != "memory")
                    }
            } ?? false, quoted: quoted,
            firstWord: seen.firstWord.map { start.duration(to: $0) / .milliseconds(1) })
    }

    /// Rule 10: milliseconds that 95% of the lookups stay under, with ten ended versions for each open fact.
    private func lookup() async throws -> Double {
        try await fixture.store.withWrite { db in
            for copy in 0..<10 {
                try db.execute(
                    sql: """
                        INSERT INTO memory (id, memory_id, kind, words, made, taint, valid_from, from_precision, from_zone,
                          valid_to, to_precision, to_zone, recorded_at)
                        SELECT 'past-\(copy)-' || id, memory_id, kind, words, made, taint, valid_from,
                          from_precision, from_zone, valid_from, from_precision, from_zone, recorded_at
                        FROM memory WHERE kind = 'fact' AND expired_at IS NULL AND valid_to IS NULL
                        """)
            }
            try db.execute(
                sql: """
                    INSERT INTO memory_source (version_id, ordinal, kind, source_id, observed_at, taint)
                    SELECT past.id, ordinal, source.kind, source_id, observed_at, source.taint FROM memory AS past
                    JOIN memory_source AS source ON source.version_id = substr(past.id, 8) WHERE past.id LIKE 'past-%'
                    """)
        }
        var times: [Double] = []
        for question in questions {
            let start = ContinuousClock.now
            _ = try await AskMemory.recall(
                for: question.prompt, asked: RetrievalCorpus.now, store: fixture.store, tier: tier, calendar: .current)
            times.append(start.duration(to: .now) / .milliseconds(1))
        }
        // The next turn of an unfinished run must not meet them.
        try await fixture.store.withWrite { db in
            try db.execute(sql: "DELETE FROM memory WHERE id LIKE 'past-%'")
        }
        return times.sorted()[max(0, Int((Double(times.count) * 0.95).rounded(.up)) - 1)]
    }

    private static func write(_ rows: [some Encodable], to file: URL) throws {
        try rows.map { try JSONEncoder().encode($0) + Data("\n".utf8) }.reduce(Data(), +).write(to: file)
    }

    /// Keeps the prompt that a reply got. Without a service nothing is asked.
    private nonisolated final class Probe: AskStreamingService {
        struct Seen {
            var request: LLMRequest?
            var firstWord: ContinuousClock.Instant?
        }
        private let state = Mutex(Seen())
        private let service: (any AskStreamingService)?
        private let isUndated: Bool

        init(service: (any AskStreamingService)?, isUndated: Bool) {
            self.service = service
            self.isUndated = isUndated
        }

        var seen: Seen { state.withLock { $0 } }

        func streamAsk(_ request: LLMRequest, onEvent: @escaping @Sendable (LLMStreamEvent) -> Void)
            async throws -> LLMResult
        {
            var request = request
            if isUndated {
                for index in request.messages.indices {
                    request.messages[index].content.replace(/source="Memory · [^"]*"/, with: "source=\"Memory\"")
                }
            }
            let sent = request
            state.withLock { $0 = Seen(request: sent) }
            guard let service else {
                return LLMResult(text: "-", finish: .stop, stats: LLMStats(modelID: request.expectedModelID ?? ""))
            }
            return try await service.streamAsk(request) { event in
                if case .text = event.kind {
                    self.state.withLock { $0.firstWord = $0.firstWord ?? .now }
                }
                onEvent(event)
            }
        }

        func cancel(requestID: UUID) async { await service?.cancel(requestID: requestID) }
    }
}
