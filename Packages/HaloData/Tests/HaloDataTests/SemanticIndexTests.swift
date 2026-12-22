import Foundation
import GRDB
import HaloCore
import Synchronization
import Testing

@testable import HaloData

/// Words map to fixed directions, and the words of one concept share theirs. No model runs.
struct FakePassageEmbedder: PassageEmbedder {
    static let concepts = [
        ["roof", "gutter", "shingles", "leak"], ["boiler", "heating", "warm", "furnace"],
        ["contract", "lawyer", "liability", "clause"], ["lettuce", "slugs", "garden", "beer"],
    ]
    var space = EmbeddingSpace(modelID: "fake", revision: "1", dimensions: 64, scheme: 1, floor: 0.3)
    var willEmbed: @Sendable () async throws -> Void = {}

    func embed(_ texts: [String], purpose: EmbeddingPurpose) async throws -> [[Float]] {
        try await willEmbed()
        return texts.map(vector)
    }

    func vector(_ text: String) -> [Float] {
        var sum = [Float](repeating: 0, count: space.dimensions)
        for word in text.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }) {
            let concept = Self.concepts.first { $0.contains(String(word)) }?[0]
            let weight: Float = concept == nil ? 0.1 : 1
            var state = (concept ?? String(word)).utf8.reduce(UInt64(14_695_981_039_346_656_037)) {
                ($0 ^ UInt64($1)) &* 1_099_511_628_211
            }
            for index in sum.indices {
                state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
                sum[index] += weight * (state >> 63 == 0 ? 1 : -1)
            }
        }
        return sum
    }
}

/// Projects and embeds until nothing is left to do.
func indexEverything(_ store: LocalStore, _ embedder: FakePassageEmbedder) async throws {
    while try await store.advanceRetrievalBackfill(mayProceed: { true }) != .idle {}
    try await store.useSemanticSpace(embedder.space)
    let queue = SemanticIndexQueue(store: store, embedder: embedder)
    while try await queue.advance(mayProceed: { true }) != .idle {}
}

private func passages(_ store: LocalStore) async throws -> Int {
    try await store.withDatabase { try Int.fetchOne($0, sql: "SELECT count(*) FROM semantic_passage") ?? 0 }
}

private func meeting(_ store: LocalStore, title: String? = nil, text: String, at date: Date) async throws -> String {
    let id = try await finishedMeeting(store, at: date, title: title, state: .processing)
    try await store.replaceSegments(
        meetingID: id, track: .others, with: [MeetingSegmentDraft(startMs: 0, endMs: 900, text: text)],
        engine: "parakeetUltra", ms: 10)
    try await store.setMeetingState(id: id, .done)
    return id
}

@Suite struct SemanticIndexTests {
    private let embedder = FakePassageEmbedder()
    private let first = Date(timeIntervalSince1970: 1_796_000_000)

    private func search(
        _ store: LocalStore, _ text: String, notes: RetrievalLexicalQuery.Notes = .all, meetings: Bool = true,
        dictations: Bool = true, range: DateInterval? = nil, history: RetrievalLexicalQuery.History = .current,
        perItem: Int = 2
    ) async throws -> [SemanticHit] {
        let query = AskQueryTerms.parse(text, now: first, calendar: .current)
        return try await store.semanticPassages(
            near: embedder.vector(text),
            query: RetrievalLexicalQuery(
                query: AskQuery(terms: query.terms, range: range), notes: notes, meetings: meetings, history: history),
            dictations: dictations, space: embedder.space, limit: 10, perItem: perItem)
    }

    @Test func findsEachKindByMeaningWithTheExactSourceRange() async throws {
        try await withIndexedStore { store, _ in
            let body = "# House\n🚀 intro\n# Outside\nThe gutter is cracked.\n"
            let note = try await store.createNote(title: "House", body: body, at: first)
            let call = try await meeting(store, text: "The lawyer read the clause twice.", at: first)
            let spoken = try await store.insertDictation(
                rawText: "um the boiler is old", cleanedText: "The boiler is old.", bundleID: nil, createdAt: first)
            try await indexEverything(store, embedder)
            let progress = try await store.semanticProgress()
            #expect(progress == SemanticProgress(indexed: 4, total: 4))

            let roof = try #require(try await search(store, "shingles").first)
            #expect(roof.kind == .note && roof.id == note)
            let source = try #require(roof.passage?.askSource(number: 1))
            let lower = try #require(source.spanStart)
            let upper = try #require(source.spanEnd)
            #expect((body as NSString).substring(with: NSRange(location: lower, length: upper - lower)) == roof.text)
            #expect(roof.text.contains("gutter"))
            let citation = try #require(roof.passage?.citation)
            #expect(try await store.revalidateRetrievalCitation(citation)?.text == roof.text)

            #expect(try await search(store, "liability").first?.id == call)
            let heating = try #require(try await search(store, "furnace").first)
            #expect(heating.kind == .dictation && heating.id == spoken && heating.text == "The boiler is old.")
            #expect(heating.range == 0..<18)
            #expect(try await search(store, "umbrella").isEmpty)
        }
    }

    @Test func scopeTimeAndHistoryLimitWhatIsRead() async throws {
        try await withIndexedStore { store, _ in
            let later = first.addingTimeInterval(10 * 86_400)
            let early = try await store.insertDictation(
                rawText: "The boiler hissed.", cleanedText: nil, bundleID: nil, createdAt: first)
            let late = try await store.insertDictation(
                rawText: "The furnace rattled.", cleanedText: nil, bundleID: nil, createdAt: later)
            let filed = try await store.createNote(title: "Filed", body: "The furnace needs a part.", at: first)
            let loose = try await store.createNote(title: "Loose", body: "The boiler was serviced.", at: later)
            try await store.createFolder(name: "Home", parentID: nil, at: first)
            let folder = try #require(try await store.folders().first?.id)
            _ = try await store.fileNotes(ids: [filed], folderID: folder, at: first)
            try await indexEverything(store, embedder)

            #expect(Set(try await search(store, "warm").map(\.id)) == [early, late, filed, loose])
            #expect(try await search(store, "warm", notes: .folders([folder]), dictations: false).map(\.id) == [filed])
            #expect(Set(try await search(store, "warm", notes: .none).map(\.id)) == [early, late])
            let day = DateInterval(start: later.addingTimeInterval(-3_600), duration: 7_200)
            #expect(Set(try await search(store, "warm", range: day).map(\.id)) == [late, loose])
            let between = first.addingTimeInterval(86_400)
            #expect(
                try await search(store, "warm", dictations: false, history: .asOf(between)).map(\.id) == [filed])
        }
    }

    @Test func changedSourcesLoseTheirVectorsAndAreIndexedAgain() async throws {
        try await withIndexedStore { store, _ in
            let later = first.addingTimeInterval(86_400)
            let note = try await store.createNote(title: "Plan", body: "The roof is old.", at: first)
            let spoken = try await store.insertDictation(
                rawText: "The boiler is old.", cleanedText: "The slugs are back.", bundleID: nil, createdAt: first)
            let call = try await meeting(store, title: "Call", text: "The lawyer called.", at: first)
            try await indexEverything(store, embedder)
            #expect(try await passages(store) == 3)

            try await store.commitNote(id: note, title: "Plan", body: "The lettuce grew.", author: .owner, at: later)
            #expect(try await passages(store) == 2)
            try await store.setAIEditUndone(id: spoken, true)
            #expect(try await passages(store) == 1)
            _ = try await store.renameMeeting(id: call, title: "Other", at: later)
            #expect(try await passages(store) == 0)
            try await indexEverything(store, embedder)
            #expect(try await search(store, "shingles").isEmpty)
            #expect(try await search(store, "garden").map(\.id) == [note])
            #expect(try await search(store, "furnace").map(\.id) == [spoken])

            // Trash hides an item at once and restoring it needs no new vectors.
            _ = try await store.trashDictations(ids: [spoken], at: later)
            _ = try await store.trashNote(id: note, at: later)
            #expect(try await search(store, "furnace").isEmpty)
            #expect(try await search(store, "garden").isEmpty)
            _ = try await store.restoreDictations(ids: [spoken], at: later)
            #expect(try await search(store, "furnace").map(\.id) == [spoken])
        }
    }

    @Test func aSourceEditedWhileItIsEmbeddedIsNotStoredUnderTheOldText() async throws {
        try await withIndexedStore { store, _ in
            let spoken = try await store.insertDictation(
                rawText: "The boiler is old.", cleanedText: nil, bundleID: nil, createdAt: first)
            try await store.useSemanticSpace(embedder.space)
            var racing = embedder
            racing.willEmbed = { try await store.setCorrectedText(id: spoken, text: "The roof is old.") }
            let queue = SemanticIndexQueue(store: store, embedder: racing)
            #expect(try await queue.advance(mayProceed: { true }) == .projected)
            #expect(try await passages(store) == 0)
            try await indexEverything(store, embedder)
            #expect(try await search(store, "shingles").map(\.id) == [spoken])
            #expect(try await search(store, "furnace").isEmpty)
        }
    }

    @Test func pausingKeepsTheWorkAndAnotherModelStartsAgain() async throws {
        try await withIndexedStore { store, _ in
            for index in 0..<40 {
                _ = try await store.insertDictation(
                    rawText: "Boiler \(index)", cleanedText: nil, bundleID: nil,
                    createdAt: first.addingTimeInterval(Double(index)))
            }
            _ = try await store.insertDictation(rawText: " ", cleanedText: nil, bundleID: nil, createdAt: first)
            try await store.useSemanticSpace(embedder.space)
            let queue = SemanticIndexQueue(store: store, embedder: embedder)
            #expect(try await queue.advance(mayProceed: { false }) == .parked)
            #expect(try await queue.advance(mayProceed: { true }) == .projected)
            #expect(try await passages(store) == 16)

            // A dictation begins during the next step: nothing is stored, and the step runs again later.
            let allowed = Mutex(true)
            var busy = embedder
            busy.willEmbed = { allowed.withLock { $0 = false } }
            let interrupted = SemanticIndexQueue(store: store, embedder: busy)
            await #expect(throws: CancellationError.self) {
                try await interrupted.advance(mayProceed: { allowed.withLock { $0 } })
            }
            #expect(try await passages(store) == 16)
            try await indexEverything(store, embedder)
            #expect(try await store.semanticProgress() == SemanticProgress(indexed: 41, total: 41))

            let other = EmbeddingSpace(modelID: "fake", revision: "2", dimensions: 64, scheme: 1, floor: 0.3)
            try await store.useSemanticSpace(other)
            #expect(try await passages(store) == 0)
            #expect(try await search(store, "furnace").isEmpty)
            try await store.useSemanticSpace(nil)
            #expect(try await store.semanticProgress().indexed == 0)
        }
    }

    /// A library that does not keep this model's vectors can store nothing, so nothing may be embedded for it.
    @Test func aMissingOrOtherSpaceIsAnErrorAndCostsNoModelRun() async throws {
        try await withIndexedStore { store, _ in
            _ = try await store.insertDictation(
                rawText: "The boiler is old.", cleanedText: nil, bundleID: nil, createdAt: first)
            let calls = Mutex(0)
            var counted = embedder
            counted.willEmbed = { calls.withLock { $0 += 1 } }
            let queue = SemanticIndexQueue(store: store, embedder: counted)
            await #expect(throws: StoreError.conflict) { try await queue.advance(mayProceed: { true }) }
            let other = EmbeddingSpace(modelID: "fake", revision: "2", dimensions: 64, scheme: 1, floor: 0.3)
            try await store.useSemanticSpace(other)
            await #expect(throws: StoreError.conflict) { try await queue.advance(mayProceed: { true }) }
            #expect(calls.withLock { $0 } == 0)

            // The space changes while the text is being embedded.
            try await store.useSemanticSpace(embedder.space)
            counted.willEmbed = { try await store.useSemanticSpace(other) }
            let racing = SemanticIndexQueue(store: store, embedder: counted)
            await #expect(throws: StoreError.conflict) { try await racing.advance(mayProceed: { true }) }
            #expect(try await passages(store) == 0)

            try await store.useSemanticSpace(embedder.space)
            #expect(try await queue.advance(mayProceed: { true }) == .projected)
            #expect(try await passages(store) == 1)
        }
    }

    @Test func removingALargeIndexLeavesNothing() async throws {
        try await withIndexedStore { store, _ in
            let note = try await store.createNote(title: "Big", body: "The gutter", at: first)
            let version = try #require(try await store.noteVersionID(id: note))
            try await store.useSemanticSpace(embedder.space)
            let rows = LocalStore.semanticDeleteBatch * 2 + 1
            try await store.withWrite { db in
                for ordinal in 1...rows {
                    try db.execute(
                        sql: """
                            INSERT INTO retrieval_chunk (kind, source_id, revision, generation, ordinal, note_id, body,
                              taint, observed_at, valid_from)
                            VALUES ('note', ?, ?, 1, ?, ?, 'x', 'first-party', '2020', '2020')
                            """, arguments: [note, version, ordinal, note])
                    try db.execute(
                        sql: """
                            INSERT INTO semantic_passage (chunk_id, start_offset, utf16_length, embedding)
                            VALUES (?, 0, 1, randomblob(64))
                            """, arguments: [db.lastInsertedRowID])
                }
            }
            try await store.useSemanticSpace(nil)
            #expect(try await passages(store) == 0)
            #expect(
                try await store.withDatabase { try Int.fetchOne($0, sql: "SELECT count(*) FROM semantic_space") } == 0)
        }
    }

    @Test func neighborsComeFromStoredVectorsAndLeaveTheItemOut() async throws {
        try await withIndexedStore { store, _ in
            let note = try await store.createNote(title: "Roof", body: "The gutter has a leak.", at: first)
            let near = try await store.createNote(title: "Quote", body: "New shingles for the roof.", at: first)
            _ = try await store.createNote(title: "Soup", body: "Lime and pumpkin.", at: first)
            let spoken = try await store.insertDictation(
                rawText: "Another leak.", cleanedText: nil, bundleID: nil, createdAt: first)
            try await indexEverything(store, embedder)
            let related = try await store.semanticNeighbors(
                of: .note, id: note, notes: true, meetings: true, dictations: true, floor: 0.3, limit: 5)
            #expect(Set(related.map(\.id)) == [near, spoken])
            let notes = try await store.semanticNeighbors(
                of: .note, id: note, notes: true, meetings: false, dictations: false, floor: 0.3, limit: 5)
            #expect(notes.map(\.id) == [near])
            #expect(
                try await store.semanticNeighbors(
                    of: .dictation, id: spoken, notes: true, meetings: true, dictations: true, floor: 0.3,
                    limit: 1
                ).count == 1)
        }
    }

    /// The scan may resolve the scope first or check each candidate as it clears the floor. Both must return the
    /// same passages in the same order, whatever the scope (design D10, the 20 ms budget).
    @Test func resolvingTheScopeFirstOrLazilyGivesTheSameOrder() async throws {
        try await withIndexedStore { store, _ in
            func folder(_ name: String, under parent: String?) async throws -> String {
                try await store.createFolder(name: name, parentID: parent, at: first)
                return try #require(try await store.folders().first { $0.name == name }?.id)
            }
            let inside = try await folder("House", under: nil)
            let nested = try await folder("Roof", under: inside)
            let outside = try await folder("Garden", under: nil)
            let later = first.addingTimeInterval(86_400 * 3)
            for (index, word) in ["gutter", "shingles", "leak", "roof"].enumerated() {
                _ = try await store.createNote(
                    title: "In \(word)", body: "The \(word) is cracked and the gutter leaks.", folderID: nested,
                    at: first.addingTimeInterval(Double(index)))
            }
            var elsewhere: Set<String> = []
            for word in ["gutter", "shingles"] {
                elsewhere.insert(
                    try await store.createNote(
                        title: "Out \(word)", body: "A \(word) in the garden with slugs.", folderID: outside,
                        at: later))
            }
            _ = try await store.createNote(title: "Loose", body: "The gutter again.", at: later)
            _ = try await meeting(store, text: "The gutter and the shingles were discussed.", at: later)
            _ = try await store.insertDictation(
                rawText: "the gutter leaks", cleanedText: nil, bundleID: nil, createdAt: later)
            let edited = try await store.createNote(
                title: "Edited", body: "The old gutter.", folderID: inside, at: first)
            let record = try #require(try await store.noteRecord(id: edited))
            _ = try await store.saveNote(
                id: edited, base: NoteBase(versionID: record.versionID, title: record.title),
                body: "The new gutter.", runs: nil, at: later)
            try await indexEverything(store, embedder)

            let day = DateInterval(start: first.addingTimeInterval(-3_600), duration: 7_200)
            let scopes: [(String, RetrievalLexicalQuery)] = [
                ("everything", RetrievalLexicalQuery(query: AskQuery(terms: []), notes: .all, meetings: true)),
                (
                    "one folder",
                    RetrievalLexicalQuery(
                        query: AskQuery(terms: []), notes: .folders([inside]), meetings: false)
                ),
                (
                    "a day",
                    RetrievalLexicalQuery(query: AskQuery(terms: [], range: day), notes: .all, meetings: true)
                ),
                (
                    "a folder and a day",
                    RetrievalLexicalQuery(
                        query: AskQuery(terms: [], range: day), notes: .folders([nested]), meetings: true)
                ),
                (
                    "earlier versions",
                    RetrievalLexicalQuery(
                        query: AskQuery(terms: []), notes: .all, meetings: true, history: .includeEarlier)
                ),
                (
                    "as of",
                    RetrievalLexicalQuery(
                        query: AskQuery(terms: []), notes: .all, meetings: true,
                        history: .asOf(first.addingTimeInterval(60)))
                ),
                (
                    "meetings only",
                    RetrievalLexicalQuery(query: AskQuery(terms: []), notes: .none, meetings: true)
                ),
            ]
            for (name, query) in scopes {
                func run(_ mode: SemanticScopeMode) async throws -> [String] {
                    try await store.semanticPassages(
                        near: embedder.vector("the gutter leaks"), query: query, dictations: true,
                        space: embedder.space, limit: 10, perItem: 2, scopeMode: mode
                    ).map { "\($0.kind.rawValue):\($0.id):\($0.range.lowerBound):\($0.score)" }
                }
                let setFirst = try await run(.setFirst)
                #expect(try await run(.lazyCheck) == setFirst, "\(name)")
                #expect(try await run(.automatic) == setFirst, "\(name)")
                #expect(!setFirst.isEmpty, "\(name)")
                // The folder scopes must drop the stronger matches in the other folder, whichever way they ran.
                if query.notes != .all {
                    #expect(!setFirst.contains { line in elsewhere.contains { line.contains($0) } }, "\(name)")
                }
            }
        }
    }

    /// Closer passages outside the folder can outnumber the lazy scan's patience. It then resolves the scope and must
    /// still return what is inside, in the same order.
    @Test func manyCloserPassagesOutsideTheScopeDoNotHideTheOnesInside() async throws {
        try await withIndexedStore { store, _ in
            try await store.createFolder(name: "House", parentID: nil, at: first)
            let folder = try #require(try await store.folders().first { $0.name == "House" }?.id)
            for index in 0..<(SemanticRequest.lazyMisses + 20) {
                _ = try await store.createNote(
                    title: "Out \(index)", body: "The gutter leaks.", at: first.addingTimeInterval(Double(index)))
            }
            for index in 0..<3 {
                _ = try await store.createNote(
                    title: "In \(index)", body: "The gutter leaks above the \(["door", "roof", "wall"][index]).",
                    folderID: folder, at: first)
            }
            try await indexEverything(store, embedder)
            func run(_ mode: SemanticScopeMode) async throws -> [String] {
                try await store.semanticPassages(
                    near: embedder.vector("The gutter leaks."),
                    query: RetrievalLexicalQuery(
                        query: AskQuery(terms: []), notes: .folders([folder]), meetings: false),
                    dictations: false, space: embedder.space, limit: 10, perItem: 2, scopeMode: mode
                ).map { "\($0.id):\($0.score)" }
            }
            let inside = try await run(.setFirst)
            #expect(inside.count == 3)
            #expect(try await run(.lazyCheck) == inside)
            #expect(try await run(.automatic) == inside)
        }
    }

    /// Asking for the eligible set stops at its limit, so a wide scope never pays for the whole set.
    @Test func theEligibleSetStopsAtItsLimit() async throws {
        try await withIndexedStore { store, _ in
            for index in 0..<6 {
                _ = try await store.createNote(
                    title: "Note \(index)", body: "The gutter is cracked.", at: first.addingTimeInterval(Double(index))
                )
            }
            try await indexEverything(store, embedder)
            let query = RetrievalLexicalQuery(
                query: AskQuery(terms: [], range: DateInterval(start: first.addingTimeInterval(-60), duration: 3_600)),
                notes: .all, meetings: true)
            try await store.withDatabase { db in
                let plan = try #require(try RetrievalLexicalPlan(query))
                #expect(try plan.eligibleChunks(in: db).count == 6)
                #expect(try plan.eligibleChunks(in: db, atMost: 2) == nil)
                #expect(try plan.eligibleChunks(in: db, atMost: 6)?.count == 6)
                #expect(try plan.eligibleChunks(in: db, atMost: 100)?.count == 6)
            }
        }
    }

    @Test func vectorsKeepDirectionInOneBytePerDimension() throws {
        let vector = (0..<512).map { Float(sin(Double($0) * 1.7)) * 0.03 }
        let data = SemanticVector.encode(vector)
        #expect(data.count == 512)
        var back = [Float](repeating: 0, count: 512)
        data.withUnsafeBytes { SemanticVector.decode($0, into: &back) }
        let a = try #require(SemanticVector.unit(vector))
        let b = try #require(SemanticVector.unit(back))
        #expect(zip(a, b).map(*).reduce(0, +) > 0.9999)
        #expect(SemanticVector.encode([0, 0]) == Data(count: 2))
        #expect(SemanticVector.unit([0, 0]) == nil)
    }
}
