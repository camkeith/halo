import Foundation
import GRDB
import HaloCore
import Testing

@testable import HaloData

/// Opt-in budget (`HALO_PERF_TESTS=1`): search by meaning over 50,000 passages. Never set in CI.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["HALO_PERF_TESTS"] == "1"))
struct SemanticPerformanceTests {
    static let count = 50_000
    /// A folder small enough that resolving its scope first is the cheap way.
    static let few = 100
    static let space = EmbeddingSpace(modelID: "perf", revision: "1", dimensions: 512, scheme: 1, floor: 0.05)

    /// The library's share of indexing: finding passages without a vector and committing them, with no model.
    @Test func indexingOverhead() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let count = 5_000
        for index in 0..<count {
            _ = try await store.insertDictation(
                rawText: "Number \(index). " + String(repeating: "The gutter and the brick. ", count: 15),
                cleanedText: nil, bundleID: nil, createdAt: Date(timeIntervalSince1970: Double(index)))
        }
        try await store.useSemanticSpace(Self.space)
        let queue = SemanticIndexQueue(store: store, embedder: InstantEmbedder())
        let started = ContinuousClock.now
        while try await queue.advance(mayProceed: { true }) != .idle {}
        let spent = ContinuousClock.now - started
        let progress = try await store.semanticProgress()
        #expect(progress.indexed == count && progress.total == count)
        print("semantic index passages=\(count) msEach=\(spent / .milliseconds(1) / Double(count))")
        await store.close()
    }

    private struct InstantEmbedder: PassageEmbedder {
        var space: EmbeddingSpace { SemanticPerformanceTests.space }
        func embed(_ texts: [String], purpose: EmbeddingPurpose) async throws -> [[Float]] {
            texts.map { _ in [Float](repeating: 1, count: 512) }
        }
    }

    @Test func fiftyThousandPassages() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let seeding = fixture.store()
        await seeding.setNoteIndexer(FakeNoteIndexer())
        try await seeding.open()
        let note = try await seeding.createNote(title: "Large", body: "seed", at: Date(timeIntervalSince1970: 0))
        let version = try #require(try await seeding.noteVersionID(id: note))
        try await seeding.createFolder(name: "Few", parentID: nil, at: Date(timeIntervalSince1970: 0))
        let folder = try #require(try await seeding.folders().first { $0.name == "Few" }?.id)
        let small = try await seeding.createNote(
            title: "Small", body: "seed", folderID: folder, at: Date(timeIntervalSince1970: 0))
        let smallVersion = try #require(try await seeding.noteVersionID(id: small))
        try await seeding.useSemanticSpace(Self.space)
        _ = try await seeding.walTruncateCounts()
        let before = fileSize(fixture.databaseURL)
        try await seeding.withWrite { db in
            let text = String(repeating: "Words about the gutter and the brick. ", count: 15)
            let chunk = try db.makeStatement(
                sql: """
                    INSERT INTO retrieval_chunk
                      (kind,source_id,revision,generation,ordinal,note_id,body,taint,observed_at,valid_from)
                    VALUES ('note',?1,?2,1,?3,?1,?4,'first-party','1970-01-01T00:00:00.000Z','1970-01-01T00:00:00Z')
                    """)
            for ordinal in 0..<Self.count { try chunk.execute(arguments: [note, version, ordinal, text]) }
            for ordinal in 0..<Self.few { try chunk.execute(arguments: [small, smallVersion, ordinal, text]) }
            try db.execute(
                sql: """
                    INSERT INTO retrieval_span
                      (chunk_id,window_start,source_start,utf16_length,section_ordinal,section_hash,provenance,start_at)
                    SELECT id,0,0,length(body),ordinal,'h','[]','1970-01-01T00:00:00.000Z' FROM retrieval_chunk
                    """)
        }
        _ = try await seeding.walTruncateCounts()
        let words = fileSize(fixture.databaseURL)
        try await seeding.withWrite { db in
            let ids = try Int64.fetchAll(db, sql: "SELECT id FROM retrieval_chunk")
            let passage = try db.makeStatement(
                sql: """
                    INSERT INTO semantic_passage(chunk_id,start_offset,utf16_length,embedding)
                    VALUES (?,0,500,randomblob(512))
                    """)
            for id in ids { try passage.execute(arguments: [id]) }
        }
        _ = try await seeding.walTruncateCounts()
        let vectors = fileSize(fixture.databaseURL)
        await seeding.close()

        let store = fixture.store()
        try await store.open()
        /// The middle and the 95th of `runs` searches with each mode. The modes take turns, so a busy moment on the
        /// Mac slows all of them.
        func measure(
            _ runs: Int, _ name: String, range: DateInterval? = nil, notes: RetrievalLexicalQuery.Notes = .all,
            meetings: Bool = true, modes: [SemanticScopeMode] = [.automatic]
        ) async throws -> [Duration] {
            var spent = [[Duration]](repeating: [], count: modes.count)
            for seed in 1...runs {
                let query = (0..<512).map { Float(sin(Double($0 * (seed + 3)) * 0.77)) }
                var counts: Set<Int> = []
                for (index, mode) in modes.enumerated() {
                    let started = ContinuousClock.now
                    let hits = try await store.semanticPassages(
                        near: query,
                        query: RetrievalLexicalQuery(
                            query: AskQuery(terms: [], range: range), notes: notes, meetings: meetings),
                        dictations: true, space: Self.space, limit: 40, perItem: 40, scopeMode: mode)
                    spent[index].append(ContinuousClock.now - started)
                    counts.insert(hits.count)
                }
                #expect(counts.count == 1 && counts != [0], "\(name)")
            }
            return zip(modes, spent).map { mode, spent in
                let sorted = spent.sorted()
                print(
                    "semantic \(name) \(mode) p50=\(sorted[runs / 2]) p95=\(sorted[(runs * 95 + 99) / 100 - 1])")
                return sorted[runs / 2]
            }
        }
        _ = try await measure(1, "first")
        _ = try await measure(100, "everything")
        let all = DateInterval(start: Date(timeIntervalSince1970: -60), duration: 3_600)
        let modes: [SemanticScopeMode] = [.automatic, .setFirst, .lazyCheck]
        let ranged = try await measure(40, "every date", range: all, modes: modes)
        let narrow = try await measure(40, "one folder", notes: .folders([folder]), meetings: false, modes: modes)
        _ = try await measure(40, "one folder and meetings", notes: .folders([folder]))
        let started = ContinuousClock.now
        _ = try await store.pendingSemanticOwners(limit: 256)
        print(
            """
            semantic passages=\(Self.count + Self.few) pending=\(ContinuousClock.now - started) \
            text bytes=\(words - before) vector bytes=\(vectors - words)
            """)
        // Automatic must take the cheap way for both: a wide date range is not resolved first, a small folder is.
        #expect(ranged[0] < ranged[1])
        #expect(narrow[0] < narrow[2])
        await store.close()
    }
}
