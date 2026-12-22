import Foundation
import GRDB
import HaloCore
import Testing

@testable import HaloData

/// The owner's own questions for scoring retrieval stay in the encrypted library and go with what they ask about
/// (add-context-retrieval O2).
@Suite struct RetrievalEvalTests {
    typealias Evidence = RetrievalEvalQuestion.Evidence

    private func withStore(_ body: (LocalStore, StoreFixture) async throws -> Void) async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        await store.setNoteIndexer(FakeNoteIndexer())
        try await store.open()
        try await body(store, fixture)
        await store.close()
    }

    @Test func questionsAndPlacesSurviveAReopen() async throws {
        try await withStore { store, fixture in
            let note = try await store.createNote(title: "Roof", body: "3,650 for the shingles.", at: askEpoch)
            let said = try await store.insertDictation(
                rawText: "The roof is due in May.", cleanedText: nil, bundleID: nil, createdAt: askEpoch)
            let evidence: Set = [Evidence(kind: .note, id: note), Evidence(kind: .dictation, id: said)]
            let first = try await store.addRetrievalQuestion(
                "  What does the roof cost?\n", evidence: evidence, at: askEpoch)
            let second = try await store.addRetrievalQuestion(
                "When is it due?", evidence: [Evidence(kind: .dictation, id: said)], at: askEpoch.addingTimeInterval(1))
            await store.close()

            let next = fixture.store()
            try await next.open()
            let questions = try await next.retrievalQuestions()
            #expect(questions.waiting == 0)
            #expect(
                questions.ready == [
                    RetrievalEvalQuestion(id: first, prompt: "What does the roof cost?", evidence: evidence),
                    RetrievalEvalQuestion(
                        id: second, prompt: "When is it due?", evidence: [Evidence(kind: .dictation, id: said)]),
                ])
            try await next.saveRetrievalResults(
                run: "one", variant: .hybrid, ranks: [first: 2, second: nil, "erased": 1], at: askEpoch)
            try await next.saveRetrievalResults(run: "one", variant: .words, ranks: [first: nil], at: askEpoch)
            #expect(try await next.retrievalResults(run: "one", variant: .hybrid) == [first: 2, second: nil])
            #expect(try await next.retrievalResults(run: "one", variant: .words) == [first: nil])
            #expect(try await next.retrievalResults(run: "two", variant: .words).isEmpty)
            await #expect(throws: (any Error).self) {
                try await next.saveRetrievalResults(run: "one", variant: .words, ranks: [first: 0], at: askEpoch)
            }
            await next.close()
            try await store.open()
        }
    }

    @Test func aQuestionNeedsWordsAndEvidenceThatIsThere() async throws {
        try await withStore { store, _ in
            let note = try await store.createNote(title: "Roof", body: "Shingles.", at: askEpoch)
            let gone = try await store.createNote(title: "Gone", body: "Shingles.", at: askEpoch)
            try await store.trashNote(id: gone, at: askEpoch)
            let live = Evidence(kind: .note, id: note)
            for (prompt, evidence) in [
                (" \n", [live]), ("What?", []), ("What?", [live, Evidence(kind: .note, id: gone)]),
                ("What?", [Evidence(kind: .note, id: "none")]), ("What?", [Evidence(kind: .meeting, id: note)]),
                ("What?", [Evidence(kind: .chat, id: note)]),
            ] as [(String, Set<Evidence>)] {
                await #expect(throws: StoreError.invalidQuery) {
                    try await store.addRetrievalQuestion(prompt, evidence: evidence, at: askEpoch)
                }
            }
            #expect(try await store.retrievalQuestions().ready.isEmpty)
            #expect(try await store.retrievalQuestions().waiting == 0)
        }
    }

    @Test func evidenceInTrashHoldsItsQuestionBack() async throws {
        try await withStore { store, _ in
            let note = try await store.createNote(title: "Roof", body: "Shingles.", at: askEpoch)
            try await store.addRetrievalQuestion("What?", evidence: [Evidence(kind: .note, id: note)], at: askEpoch)
            let trashed = try await store.trashNote(id: note, at: askEpoch)
            var questions = try await store.retrievalQuestions()
            #expect(questions.ready.isEmpty && questions.waiting == 1)
            _ = try await store.undoChangeSet(id: trashed, at: askEpoch)
            questions = try await store.retrievalQuestions()
            #expect(questions.ready.count == 1 && questions.waiting == 0)
        }
    }

    enum Erasing: CaseIterable, Sendable {
        case deleteNote, expireNote, removeHistory, forgetImport, deleteMeeting, redact, deleteDictation, forgetMemory
    }

    /// Whatever erases what a question asks about erases the question and its places, from every column and page.
    @Test(arguments: Erasing.allCases) func aQuestionGoesWithWhatItAsksAbout(erasing: Erasing) async throws {
        try await withStore { store, _ in
            let token = purgeToken()
            let source: Evidence
            var memory: String?
            switch erasing {
            case .deleteNote, .expireNote, .removeHistory, .forgetMemory:
                source = Evidence(
                    kind: .note, id: try await store.createNote(title: "Plan", body: "Shingles.", at: askEpoch))
                if erasing == .forgetMemory { memory = try await store.tell("My dentist is \(token)") }
            case .forgetImport:
                try await store.beginVaultImport(sourceID: "batch", at: askEpoch)
                try await store.importVaultNote(
                    VaultImportNote(
                        sourceID: "batch", entryID: "doc", noteID: "doc", title: "Plan", body: "Shingles.", folders: [],
                        clipping: false, occurrences: []), at: askEpoch)
                source = Evidence(kind: .note, id: "doc")
            case .deleteMeeting, .redact:
                source = Evidence(kind: .meeting, id: try await store.call("Shingles."))
            case .deleteDictation:
                source = Evidence(
                    kind: .dictation,
                    id: try await store.insertDictation(
                        rawText: "Shingles.", cleanedText: nil, bundleID: nil, createdAt: askEpoch))
            }
            let other = try await store.createNote(title: "Other", body: "Gutter.", at: askEpoch)
            let kept = try await store.addRetrievalQuestion(
                "What about the gutter?", evidence: [Evidence(kind: .note, id: other)], at: askEpoch)
            // A second piece of evidence that stays does not save a question about something erased.
            let asked = try await store.addRetrievalQuestion(
                "Who is my dentist \(token)?", evidence: [source, Evidence(kind: .note, id: other)], at: askEpoch)
            try await store.saveRetrievalResults(
                run: "one", variant: .words, ranks: [kept: 1, asked: 3], at: askEpoch)
            #expect(try await textHit(store, token: token) != nil)

            switch erasing {
            case .deleteNote: try await store.deleteNoteNow(id: source.id)
            case .expireNote:
                try await store.trashNote(id: source.id, at: askEpoch)
                try await store.runRetention(at: askEpoch.addingTimeInterval(31 * 86_400))
            case .removeHistory: try await store.removeNoteHistory(id: source.id)
            case .forgetImport:
                let preview = try #require(try await store.vaultForgetPreview(sourceID: "batch"))
                _ = try await store.forgetVaultSource(confirming: preview)
            case .deleteMeeting: try await store.deleteMeetingNow(id: source.id)
            case .redact:
                let segment = try #require(
                    try await store.withDatabase {
                        try String.fetchOne(
                            $0, sql: "SELECT id FROM transcript_segment WHERE meeting_id = ?", arguments: [source.id])
                    })
                try await store.redactMeetingSegment(meetingID: source.id, segmentID: segment)
            case .deleteDictation: try await store.deleteDictation(id: source.id)
            case .forgetMemory: try await store.forget(try #require(memory))
            }
            #expect(try await store.retrievalQuestions().ready.map(\.id) == [kept])
            #expect(try await store.retrievalResults(run: "one", variant: .words) == [kept: 1])
            #expect(try await tokensRemain(store, [token]) == false)
        }
    }

    /// The scan that proves an erase walks these tables, and nothing in them is a copy of a source.
    @Test func theTablesHoldNoWordsOfASource() async throws {
        try await withStore { store, _ in
            let tables = Set(try await applicationTables(store))
            #expect(
                tables.isSuperset(of: [
                    "retrieval_eval_question", "retrieval_eval_evidence", "retrieval_eval_result",
                ]))
            let columns = try await store.withDatabase { db in
                try ["retrieval_eval_question", "retrieval_eval_evidence", "retrieval_eval_result"].map { table in
                    try String.fetchAll(db, sql: "SELECT name FROM pragma_table_info(?)", arguments: [table])
                }
            }
            #expect(
                columns == [
                    ["id", "prompt", "created_at"], ["question_id", "note_id", "meeting_id", "dictation_id"],
                    ["run_id", "question_id", "variant", "rank", "ran_at"],
                ])
        }
    }
}
