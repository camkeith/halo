import Accelerate
import Foundation
import GRDB
import HaloCore

/// A passage close in meaning to a question or to another item.
public struct SemanticHit: Sendable {
    public let kind: SearchScope
    public let id: String
    public let title: String?
    public let date: Date
    public let text: String
    /// UTF-16 offsets of `text` in the dictation's displayed text or in the indexed chunk.
    public let range: Range<Int>
    /// Cosine similarity, 1 for the same direction.
    public let score: Float
    /// Set for notes and meetings: the passage Ask cites and checks again before showing it.
    public let passage: RetrievalPassage?
}

public struct SemanticProgress: Equatable, Sendable {
    public let indexed: Int
    public let total: Int

    public init(indexed: Int, total: Int) {
        self.indexed = indexed
        self.total = total
    }
}

/// A chunk or dictation as it was when its text was read for embedding.
struct SemanticUnit: Sendable {
    enum Owner: Hashable, Sendable {
        case chunk(Int64)
        case dictation(String)
    }

    let owner: Owner
    let title: String?
    let text: String
    let windows: [Range<Int>]

    /// The title gives a section deep in a note its subject. A first section already starts with it.
    var inputs: [String] {
        let heading = title.flatMap { $0.isEmpty || text.hasPrefix("# \($0)") ? nil : $0 + "\n" } ?? ""
        let string = text as NSString
        return windows.map { heading + string.substring(with: NSRange(location: $0.lowerBound, length: $0.count)) }
    }

    static func read(_ db: Database, _ owner: Owner) throws -> SemanticUnit? {
        let row: Row?
        switch owner {
        case .chunk(let id):
            row = try Row.fetchOne(
                db,
                sql: """
                    SELECT c.body AS text, COALESCE(n.title, m.title) AS title FROM retrieval_chunk c
                    LEFT JOIN note n ON n.id = c.note_id LEFT JOIN meeting m ON m.id = c.meeting_id
                    WHERE c.id = ? AND c.valid_until IS NULL
                    """, arguments: [id])
        case .dictation(let id):
            row = try Row.fetchOne(
                db,
                sql: """
                    SELECT \(LibrarySearch.copyTextSQL("dictation")) AS text, NULL AS title FROM dictation
                    WHERE id = ? AND state = 'done' AND trashed_at IS NULL
                    """, arguments: [id])
        }
        guard let row else { return nil }
        let text: String = row["text"]
        return SemanticUnit(owner: owner, title: row["title"], text: text, windows: AskPassages.split(text))
    }
}

/// Vectors are stored as one signed byte per dimension and compared by direction, so no scale is kept.
enum SemanticVector {
    static func encode(_ vector: [Float]) -> Data {
        let peak = vDSP.maximumMagnitude(vector)
        guard peak > 0, peak.isFinite else { return Data(count: vector.count) }
        return Data(vector.map { UInt8(bitPattern: Int8(($0 / peak * 127).rounded())) })
    }

    static func unit(_ vector: [Float]) -> [Float]? {
        let length = vDSP.sumOfSquares(vector).squareRoot()
        guard length > 0, length.isFinite else { return nil }
        return vDSP.divide(vector, length)
    }

    static func decode(_ bytes: UnsafeRawBufferPointer, into values: inout [Float]) {
        guard let base = bytes.bindMemory(to: Int8.self).baseAddress else { return }
        vDSP_vflt8(base, 1, &values, 1, vDSP_Length(values.count))
    }
}

extension LocalStore {
    /// Vectors removed in one transaction, so that a dictation being saved waits for a few thousand rows at most.
    static let semanticDeleteBatch = 2_000

    /// Chooses the model whose vectors this library keeps. Another model's vectors are removed, and nil removes all.
    public func useSemanticSpace(_ space: EmbeddingSpace?) async throws {
        let stored = try await read { db in try String.fetchOne(db, sql: "SELECT identity FROM semantic_space") }
        guard stored != space?.identity else { return }
        // Until the last transaction the library still names the old model, so stopping here loses nothing.
        var removed = Self.semanticDeleteBatch
        while removed == Self.semanticDeleteBatch {
            try Task.checkCancellation()
            removed = try await exclusive {
                try await self.write { db in
                    try db.execute(
                        sql: "DELETE FROM semantic_passage WHERE id IN (SELECT id FROM semantic_passage LIMIT ?)",
                        arguments: [Self.semanticDeleteBatch])
                    return db.changesCount
                }
            }
        }
        try await exclusive {
            try await self.write { db in
                try db.execute(sql: "DELETE FROM semantic_space")
                if let space {
                    try db.execute(
                        sql: "INSERT INTO semantic_space VALUES (1, ?, ?)",
                        arguments: [space.identity, space.dimensions])
                }
            }
        }
    }

    public func semanticProgress() async throws -> SemanticProgress {
        try await read { db in
            let total =
                try Int.fetchOne(
                    db,
                    sql: """
                        SELECT (SELECT count(*) FROM retrieval_chunk WHERE valid_until IS NULL)
                          + (SELECT count(*) FROM dictation WHERE state = 'done' AND trashed_at IS NULL)
                        """) ?? 0
            let indexed =
                try Int.fetchOne(
                    db,
                    sql: """
                        SELECT (SELECT count(DISTINCT chunk_id) FROM semantic_passage)
                          + (SELECT count(DISTINCT p.dictation_id) FROM semantic_passage p
                             JOIN dictation d ON d.id = p.dictation_id WHERE d.trashed_at IS NULL)
                        """) ?? 0
            return SemanticProgress(indexed: min(indexed, total), total: total)
        }
    }

    /// Owners with no vectors yet, newest first.
    func pendingSemanticOwners(limit: Int) async throws -> [SemanticUnit.Owner] {
        try await read { db in
            let chunks = try Int64.fetchAll(
                db,
                sql: """
                    SELECT id FROM retrieval_chunk c WHERE valid_until IS NULL
                      AND NOT EXISTS (SELECT 1 FROM semantic_passage p WHERE p.chunk_id = c.id)
                    ORDER BY id DESC LIMIT ?
                    """, arguments: [limit])
            let dictations = try String.fetchAll(
                db,
                sql: """
                    SELECT id FROM dictation d WHERE state = 'done' AND trashed_at IS NULL
                      AND NOT EXISTS (SELECT 1 FROM semantic_passage p WHERE p.dictation_id = d.id)
                    ORDER BY created_at DESC LIMIT ?
                    """, arguments: [limit - chunks.count])
            return chunks.map { .chunk($0) } + dictations.map { .dictation($0) }
        }
    }

    func readSemanticUnit(_ owner: SemanticUnit.Owner) async throws -> SemanticUnit? {
        try await read { db in try SemanticUnit.read(db, owner) }
    }

    /// Throws `StoreError.conflict` unless this library keeps `space`'s vectors. Nothing can be stored otherwise.
    func requireSemanticSpace(_ space: EmbeddingSpace) async throws {
        try await read { db in try Self.requireSemanticSpace(space, in: db) }
    }

    private static func requireSemanticSpace(_ space: EmbeddingSpace, in db: Database) throws {
        guard try String.fetchOne(db, sql: "SELECT identity FROM semantic_space") == space.identity else {
            throw StoreError.conflict
        }
    }

    /// Stores a unit's vectors only if its source still reads the same. Returns false when it changed meanwhile.
    func publishSemanticUnit(_ unit: SemanticUnit, vectors: [[Float]], space: EmbeddingSpace) async throws -> Bool {
        guard vectors.count == unit.windows.count, vectors.allSatisfy({ $0.count == space.dimensions }) else {
            throw StoreError.invalidJournal
        }
        // A unit with nothing to embed keeps a zero vector, which never matches, so it does not stay pending.
        let rows =
            unit.windows.isEmpty
            ? [(0..<0, Data(count: space.dimensions))]
            : zip(unit.windows, vectors.map(SemanticVector.encode)).map { ($0, $1) }
        return try await exclusive {
            try await self.write { db in
                try Self.requireSemanticSpace(space, in: db)
                guard let current = try SemanticUnit.read(db, unit.owner),
                    current.text == unit.text, current.title == unit.title
                else { return false }
                let statement = try db.cachedStatement(
                    sql: """
                        INSERT OR IGNORE INTO semantic_passage
                          (chunk_id, dictation_id, start_offset, utf16_length, embedding) VALUES (?, ?, ?, ?, ?)
                        """)
                for (range, embedding) in rows {
                    let owner: (chunk: Int64?, dictation: String?) =
                        switch unit.owner {
                        case .chunk(let id): (id, nil)
                        case .dictation(let id): (nil, id)
                        }
                    try statement.execute(arguments: [
                        owner.chunk, owner.dictation, range.lowerBound, range.count, embedding,
                    ])
                }
                return true
            }
        }
    }

    /// The passages closest to `vector` that this query may read, best first, at most `perItem` from one item.
    /// Only current text has vectors; earlier versions of a note are found by word search alone.
    public func semanticPassages(
        near vector: [Float], query: RetrievalLexicalQuery, dictations: Bool, space: EmbeddingSpace,
        limit: Int, perItem: Int = 2
    ) async throws -> [SemanticHit] {
        try await semanticPassages(
            near: vector, query: query, dictations: dictations, space: space, limit: limit, perItem: perItem,
            scopeMode: .automatic)
    }

    /// `scopeMode` only chooses how the scan skips work; every mode returns the same passages in the same order.
    func semanticPassages(
        near vector: [Float], query: RetrievalLexicalQuery, dictations: Bool, space: EmbeddingSpace,
        limit: Int, perItem: Int, scopeMode: SemanticScopeMode
    ) async throws -> [SemanticHit] {
        guard vector.count == space.dimensions, let unit = SemanticVector.unit(vector) else { return [] }
        var query = query
        query.byMeaning = true
        let session = vaultExportSession
        let request = SemanticRequest(
            query: query, dictations: dictations, floor: space.floor, session: session, scopeMode: scopeMode)
        let hits = try await read { db -> [SemanticHit] in
            guard try String.fetchOne(db, sql: "SELECT identity FROM semantic_space") == space.identity else {
                return []
            }
            return try request.hits(in: db, near: unit, limit: limit, perItem: perItem)
        }
        try Task.checkCancellation()
        return session == vaultExportSession ? hits : []
    }

    /// Items close in meaning to a stored item. Uses stored vectors only, so no model runs.
    public func semanticNeighbors(
        of kind: SearchScope, id: String, notes: Bool, meetings: Bool, dictations: Bool, floor: Float, limit: Int
    ) async throws -> [SemanticHit] {
        let session = vaultExportSession
        var query = RetrievalLexicalQuery(query: AskQuery(terms: []), notes: notes ? .all : .none, meetings: meetings)
        query.byMeaning = true
        let request = SemanticRequest(query: query, dictations: dictations, floor: floor, session: session)
        let hits = try await read { db -> [SemanticHit] in
            guard let dimensions = try Int.fetchOne(db, sql: "SELECT dimensions FROM semantic_space") else { return [] }
            let own = try Row.fetchAll(
                db,
                sql: kind == .dictation
                    ? "SELECT embedding, chunk_id FROM semantic_passage WHERE dictation_id = ?"
                    : """
                    SELECT embedding, chunk_id FROM semantic_passage WHERE chunk_id IN (
                      SELECT id FROM retrieval_chunk WHERE kind = '\(kind.rawValue)' AND source_id = ?)
                    """, arguments: [id])
            var sum = [Float](repeating: 0, count: dimensions)
            var values = sum
            for blob in own.map({ $0["embedding"] as Data }) where blob.count == dimensions {
                blob.withUnsafeBytes { SemanticVector.decode($0, into: &values) }
                if let direction = SemanticVector.unit(values) { sum = vDSP.add(sum, direction) }
            }
            guard let mean = SemanticVector.unit(sum) else { return [] }
            let owners: Set<SemanticUnit.Owner> =
                kind == .dictation ? [.dictation(id)] : Set(own.map { .chunk($0["chunk_id"]) })
            return try request.hits(in: db, near: mean, limit: limit, perItem: 1, excluding: owners)
        }
        try Task.checkCancellation()
        return session == vaultExportSession ? hits : []
    }
}

/// How the scan narrows a search to the query's scope. Both ways return the same passages in the same order:
/// `hydrate` reads every candidate through the plan anyway, so the resolved set only saves work.
enum SemanticScopeMode: Sendable {
    /// A probe decides: resolve a narrow scope first, scan a wide one lazily.
    case automatic
    /// Resolve the whole eligible set before scanning, so vectors outside it are never read.
    case setFirst
    /// Score first and check eligibility only for the candidates that clear the floor.
    case lazyCheck
}

struct SemanticRequest: Sendable {
    private struct Candidate {
        let score: Float
        let id: Int64
        let owner: SemanticUnit.Owner
        let range: Range<Int>
    }

    private struct Item: Hashable {
        let kind: SearchScope
        let id: String
    }

    /// Above this many eligible chunks, resolving the whole scope costs more than decoding the vectors it would
    /// save, so the scan checks eligibility lazily instead. A narrow folder stays under it.
    static let setFirstLimit = 2_000
    /// After this many notes and meetings fell outside the scope, the lazy scan resolves the scope after all.
    static let lazyMisses = 200

    let query: RetrievalLexicalQuery
    let dictations: Bool
    let floor: Float
    let session: UUID
    var scopeMode = SemanticScopeMode.automatic

    func hits(
        in db: Database, near vector: [Float], limit: Int, perItem: Int, excluding: Set<SemanticUnit.Owner> = []
    ) throws -> [SemanticHit] {
        guard let plan = try RetrievalLexicalPlan(query) else { return [] }
        var allowed = try self.eligible(for: plan, in: db)
        var found: [SemanticHit] = []
        var perItemCount: [Item: Int] = [:]
        var outside = 0
        for candidate in try scan(db, near: vector, eligible: allowed)
        where found.count < limit && !excluding.contains(candidate.owner) {
            try Task.checkCancellation()
            if let allowed, case .chunk(let id) = candidate.owner, !allowed.contains(id) { continue }
            guard let hit = try hydrate(candidate, plan: plan, in: db) else {
                guard allowed == nil, case .chunk = candidate.owner else { continue }
                // Past this many, reading each candidate through the plan costs more than resolving the scope once.
                outside += 1
                if outside == Self.lazyMisses { allowed = try plan.eligibleChunks(in: db) }
                continue
            }
            let item = Item(kind: hit.kind, id: hit.id)
            guard perItemCount[item, default: 0] < perItem else { continue }
            perItemCount[item, default: 0] += 1
            found.append(hit)
        }
        return found
    }

    /// The chunks the scan may keep, or nil to check each candidate as it clears the floor.
    private func eligible(for plan: RetrievalLexicalPlan, in db: Database) throws -> Set<Int64>? {
        switch scopeMode {
        case .lazyCheck:
            return nil
        case .setFirst:
            return try plan.eligibleChunks(in: db)
        case .automatic:
            // With the whole library in scope there is nothing to resolve. A folder, a date range or a history
            // request narrows it, and then resolving the set first pays only while the set is small: a wide date
            // range would otherwise cost a row for every chunk it admits before the first vector is read. Asking
            // stops at the limit, so a wide scope pays for those rows alone.
            let narrow =
                query.notes != .all || !query.meetings || query.query.range != nil || query.history != .current
            guard narrow else { return nil }
            return try plan.eligibleChunks(in: db, atMost: Self.setFirstLimit)
        }
    }

    private func scan(_ db: Database, near vector: [Float], eligible: Set<Int64>?) throws -> [Candidate] {
        var candidates: [Candidate] = []
        var values = [Float](repeating: 0, count: vector.count)
        let columns = "SELECT embedding, chunk_id, dictation_id, start_offset, utf16_length, id FROM semantic_passage"
        var sql = columns
        var arguments: StatementArguments = []
        if let eligible {
            // A resolved scope reads its own vectors by index instead of the whole table.
            sql += " WHERE chunk_id IN (SELECT value FROM json_each(?))"
            arguments = [String(decoding: try JSONEncoder().encode(Array(eligible)), as: UTF8.self)]
            if dictations { sql += " UNION ALL \(columns) WHERE dictation_id IS NOT NULL" }
        } else if !dictations {
            sql += " WHERE chunk_id IS NOT NULL"
        }
        let rows = try Row.fetchCursor(db.cachedStatement(sql: sql), arguments: arguments)
        while let row = try rows.next() {
            try row.withUnsafeData(atIndex: 0) { data in
                data?.withUnsafeBytes { SemanticVector.decode($0, into: &values) }
            }
            let length = vDSP.sumOfSquares(values).squareRoot()
            guard length > 0 else { continue }
            let score = vDSP.dot(vector, values) / length
            guard score >= floor else { continue }
            let chunk: Int64? = row[1]
            let owner: SemanticUnit.Owner = chunk.map { .chunk($0) } ?? .dictation(row[2])
            let start: Int = row[3]
            candidates.append(
                Candidate(score: score, id: row[5], owner: owner, range: start..<(start + (row[4] as Int))))
        }
        // Equal scores keep the order the passages were stored in, whichever way they were read.
        return candidates.sorted { ($0.score, $1.id) > ($1.score, $0.id) }
    }

    /// Reads the passage from its live source, or nil when the source is in Trash or outside the query's scope.
    private func hydrate(_ candidate: Candidate, plan: RetrievalLexicalPlan, in db: Database) throws -> SemanticHit? {
        switch candidate.owner {
        case .chunk(let id):
            guard let row = try plan.rows(in: db, id: id, limit: 1).first,
                let full = try plan.passage(in: db, row: row, session: session),
                let passage = full.excerpt(in: candidate.range)
            else { return nil }
            return SemanticHit(
                kind: passage.kind, id: passage.sourceID, title: passage.title, date: passage.observedAt,
                text: passage.text, range: candidate.range, score: candidate.score, passage: passage)
        case .dictation(let id):
            var sql = """
                SELECT created_at, \(LibrarySearch.copyTextSQL("dictation")) AS text FROM dictation
                WHERE id = ? AND state = 'done' AND trashed_at IS NULL
                """
            var arguments: StatementArguments = [id]
            if let range = query.query.range {
                sql += " AND created_at >= ? AND created_at < ?"
                arguments += [StoreTime.string(from: range.start), StoreTime.string(from: range.end)]
            }
            guard let row = try Row.fetchOne(db, sql: sql, arguments: arguments),
                let date = StoreTime.date(from: row["created_at"]),
                let indices = Range(NSRange(candidate.range), in: row["text"] as String)
            else { return nil }
            return SemanticHit(
                kind: .dictation, id: id, title: nil, date: date, text: String((row["text"] as String)[indices]),
                range: candidate.range, score: candidate.score, passage: nil)
        }
    }
}

/// Embeds pending sources one small batch at a time. `RetrievalBackfillRunner` decides when a step may run.
actor SemanticIndexQueue {
    static let batch = 16
    private let store: LocalStore
    private let embedder: any PassageEmbedder
    private var pending: [SemanticUnit.Owner] = []

    init(store: LocalStore, embedder: any PassageEmbedder) {
        self.store = store
        self.embedder = embedder
    }

    func advance(mayProceed: @Sendable () -> Bool) async throws -> RetrievalBackfillStep {
        guard mayProceed() else { return .parked }
        if pending.isEmpty { pending = try await store.pendingSemanticOwners(limit: 256).reversed() }
        guard !pending.isEmpty else { return .idle }
        try await store.requireSemanticSpace(embedder.space)
        var units: [SemanticUnit] = []
        var taken: [SemanticUnit.Owner] = []
        var count = 0
        while count < Self.batch, let owner = pending.popLast() {
            taken.append(owner)
            guard let unit = try await store.readSemanticUnit(owner) else { continue }
            units.append(unit)
            count += max(1, unit.windows.count)
        }
        do {
            let inputs = units.flatMap(\.inputs)
            var vectors: [[Float]] = []
            for start in stride(from: 0, to: inputs.count, by: Self.batch) {
                guard mayProceed() else { throw CancellationError() }
                let slice = Array(inputs[start..<min(start + Self.batch, inputs.count)])
                vectors += try await embedder.embed(slice, purpose: .passage)
            }
            guard vectors.count == inputs.count else { throw StoreError.invalidJournal }
            var rest = vectors[...]
            for unit in units {
                guard mayProceed() else { throw CancellationError() }
                let own = Array(rest.prefix(unit.windows.count))
                rest = rest.dropFirst(unit.windows.count)
                _ = try await store.publishSemanticUnit(unit, vectors: own, space: embedder.space)
            }
        } catch {
            // Nothing is lost: a unit that was stored is skipped the next time the list is read.
            pending.append(contentsOf: taken.reversed())
            throw error
        }
        return .projected
    }
}

extension RetrievalBackfillRunner {
    /// Keeps the vectors current for one model.
    public convenience init(
        store: LocalStore, embedder: any PassageEmbedder, mayRun: @escaping @MainActor () -> Bool,
        shouldPause: @escaping @Sendable () -> Bool, onError: @escaping @MainActor (any Error) -> Void
    ) {
        let queue = SemanticIndexQueue(store: store, embedder: embedder)
        self.init(
            mayRun: mayRun, shouldPause: shouldPause, advance: { try await queue.advance(mayProceed: $0) },
            sleep: { try await Task.sleep(for: $0) }, onError: onError)
    }
}
