import Foundation
import HaloCore
import OSLog
import Testing

@testable import Halo
@testable import HaloData

/// The local run on the owner's own questions (Corpus R): refused by machines, counts only outside the library.
@Suite struct RetrievalEvalRunnerTests {
    private let calendar = RetrievalCorpus.calendar
    private let now = RetrievalCorpus.now

    /// A CI job must not even reach the library.
    @Test(
        arguments: ["CI", "GITHUB_ACTIONS", "XCTestConfigurationFilePath"],
        ["-HaloRetrievalEval", "-HaloRetrievalEvalAdd"])
    func aMachineIsRefusedBeforeTheLibraryOpens(variable: String, argument: String) async throws {
        for value in ["true", "1", "false", ""] {
            await #expect(throws: RetrievalEvalRunner.Failure.automated) {
                try await RetrievalEvalRunner.run(
                    arguments: ["Halo", argument, "/tmp/never-written.json"], environment: [variable: value],
                    openStore: {
                        Issue.record("The library was opened")
                        throw StoreError.notOpen
                    },
                    embedder: {
                        Issue.record("The search model was loaded")
                        return nil
                    },
                    input: {
                        Issue.record("Standard input was read")
                        return ""
                    })
            }
        }
    }

    @Test func onlyItsOwnArgumentsStartIt() throws {
        func request(_ arguments: String...) throws -> RetrievalEvalRunner.Request? {
            try RetrievalEvalRunner.request(arguments: ["Halo"] + arguments, environment: ["HOME": "/Users/cameron"])
        }
        #expect(try request() == nil && request("-HaloG0", "/plan.json") == nil)
        #expect(try request("-HaloRetrievalEval", "/out.json") == .score(URL(filePath: "/out.json")))
        #expect(try request("-HaloRetrievalEvalAdd", "YES") == .add)
        for arguments in [["-HaloRetrievalEval"], ["-HaloRetrievalEval", "out.json"], ["-HaloRetrievalEval", ""]] {
            #expect(throws: RetrievalEvalRunner.Failure.relativePath) {
                try RetrievalEvalRunner.request(arguments: arguments, environment: [:])
            }
        }
    }

    /// Everything the owner wrote holds a planted marker. It is in neither the file, the line nor the log, and nothing
    /// else is written beside the file.
    @Test func theFileTheLineAndTheLogHoldCountsOnly() async throws {
        let started = Date.now
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let folder = FileManager.default.temporaryDirectory.appending(path: "halo-retrieval-eval-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let marker = "zqmarker"
        let store = fixture.store
        let day = now.addingTimeInterval(-86_400)
        let note = try await store.createNote(title: "Kitchen \(marker)", body: "The gutter leaks \(marker).", at: day)
        _ = try await store.createNote(title: "Twin", body: "First.", at: day)
        _ = try await store.createNote(title: "Twin 2", body: "The twin note is elsewhere.", at: day)
        _ = try await store.insertDictation(
            rawText: "Call the roofer \(marker) tomorrow.", cleanedText: nil, bundleID: nil, createdAt: day)
        try await indexWordsForTests(store)

        let lines = """
            {"question": "What leaks \(marker)?", "evidence": ["note:Kitchen \(marker)"]}

            {"question": "Whom do I call \(marker)?", "evidence": ["dictation:the roofer \(marker)"]}
            {"question": "What about zeppelins?", "evidence": ["note:\(note)"]}
            {"question": "Which \(marker)?", "evidence": ["note:nothing like this"]}
            {"question": "Which?", "evidence": ["chat:Kitchen", "note:Twin"]}
            {"question": "Which?", "evidence": []}
            not json \(marker)
            """
        func run(_ arguments: String..., embedder: (any PassageEmbedder)? = nil) async throws -> String? {
            try await RetrievalEvalRunner.run(
                arguments: arguments, environment: [:], openStore: { store }, embedder: { embedder }, input: { lines },
                now: now, calendar: calendar)
        }
        let added = try await run("-HaloRetrievalEvalAdd", "YES")
        #expect(added == "retrieval questions added=3 refused lines=5,6,7,8")

        let file = folder.appending(path: "scores.json")
        let line = try await run("-HaloRetrievalEval", file.path)
        #expect(line == "retrieval eval asked=3 waiting=0 words=2 hybrid=none g3=0")
        let text = try String(contentsOf: file, encoding: .utf8)
        let report = try JSONDecoder().decode(RetrievalEvalRunner.Report.self, from: Data(text.utf8))
        #expect(report.words.asked == 3 && report.words.inFirstFive == 2 && report.hybrid == nil && !report.passesG3)
        for secret in [marker, "leaks", "zeppelin", "Kitchen", note, "roofer"] {
            #expect(!text.contains(secret) && line?.contains(secret) == false && added?.contains(secret) == false)
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["scores.json"])
        // The searches of this run are in the log, so an empty one proves nothing.
        let log = try OSLogStore(scope: .currentProcessIdentifier)
        var messages: [String] = []
        for _ in 0..<100 where !messages.contains(where: { $0.contains("hits=") }) {
            try await Task.sleep(for: .milliseconds(50))
            messages = try log.getEntries(
                at: log.position(date: started), matching: NSPredicate(format: "subsystem == %@", HaloLog.subsystem)
            ).compactMap { ($0 as? OSLogEntryLog)?.composedMessage }
        }
        #expect(messages.contains { $0.contains("hits=") })
        #expect(!messages.contains { $0.contains(marker) })
        // The places are kept, but only in the encrypted library.
        let kept = try await store.withDatabase { db in
            try String.fetchAll(
                db, sql: "SELECT variant || ' ' || ifnull(rank, 'none') FROM retrieval_eval_result ORDER BY 1")
        }
        #expect(kept == ["words 1", "words 2", "words none"])
    }

    @Test func meaningIsScoredBesideWordsAndTheGateNeedsIt() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let store = fixture.store
        let day = now.addingTimeInterval(-86_400)
        let said = try await store.insertDictation(
            rawText: "The splitter is old.", cleanedText: nil, bundleID: nil, createdAt: day)
        let embedder = ConceptEmbedder(concepts: [["internet", "splitter"]])
        try await embedder.index(store)
        try await store.addRetrievalQuestion(
            "Why is the internet slow?", evidence: [.init(kind: .dictation, id: said)], at: now)
        let retriever = AskRetriever(store: store, embedder: embedder)
        let report = try await RetrievalEvalRunner.score(retriever, now: now, calendar: calendar)
        #expect(report.words.inFirstFive == 0 && report.hybrid?.inFirstFive == 1 && report.hybrid?.mrr == 1)
        #expect(report.passesG3)
        #expect(RetrievalEvalRunner.logLine(report) == "retrieval eval asked=1 waiting=0 words=0 hybrid=1 g3=1")

        _ = try await store.trashDictations(ids: [said], at: now)
        await #expect(throws: RetrievalEvalRunner.Failure.noQuestions) {
            try await RetrievalEvalRunner.score(retriever, now: now, calendar: calendar)
        }
    }

    @Test func theScoreIsFindAtFiveAndMeanReciprocalRank() {
        let score = RetrievalEvalRunner.Report.Score(places: [1, 2, 5, 6, nil])
        #expect(score.asked == 5 && score.inFirstFive == 3 && score.findAt5 == 0.6)
        #expect(abs(score.mrr - (1 + 0.5 + 0.2 + 1.0 / 6) / 5) < 1e-12)
        #expect(!score.passes)
        #expect(RetrievalEvalRunner.Report.Score(places: Array(repeating: 1, count: 9) + [nil]).passes)
        #expect(!RetrievalEvalRunner.Report.Score(places: Array(repeating: 2, count: 10)).passes)
        #expect(RetrievalEvalRunner.Report.Score(places: []).findAt5 == 0)
    }
}
