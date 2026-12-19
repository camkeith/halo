import Foundation
import GRDB
import HaloCore
import Testing

@testable import HaloData

/// Opt-in budget (`HALO_PERF_TESTS=1`): search by meaning over 50,000 passages. Never set in CI.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["HALO_PERF_TESTS"] == "1"))
struct SemanticPerformanceTests {
    static let count = 50_000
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
        func search(_ range: DateInterval?, _ seed: Int) async throws -> Duration {
            let query = (0..<512).map { Float(sin(Double($0 * (seed + 3)) * 0.77)) }
            let started = ContinuousClock.now
            let hits = try await store.semanticPassages(
                near: query,
                query: RetrievalLexicalQuery(query: AskQuery(terms: [], range: range), notes: .all, meetings: true),
                dictations: true, space: Self.space, limit: 40, perItem: 40)
            #expect(hits.count == 40)
            return ContinuousClock.now - started
        }
        let cold = try await search(nil, 0)
        var warm: [Duration] = []
        for seed in 1...100 { warm.append(try await search(nil, seed)) }
        var ranged: [Duration] = []
        let all = DateInterval(start: Date(timeIntervalSince1970: -60), duration: 3_600)
        for seed in 1...20 { ranged.append(try await search(all, seed)) }
        warm.sort()
        ranged.sort()
        let started = ContinuousClock.now
        _ = try await store.pendingSemanticOwners(limit: 256)
        let pending = ContinuousClock.now - started
        print(
            """
            semantic passages=\(Self.count) first=\(cold) p50=\(warm[49]) p95=\(warm[94]) \
            ranged p50=\(ranged[9]) p95=\(ranged[18]) pending=\(pending) \
            text bytes=\(words - before) vector bytes=\(vectors - words)
            """)
        #expect(warm[94] < .milliseconds(100))
        await store.close()
    }
}
