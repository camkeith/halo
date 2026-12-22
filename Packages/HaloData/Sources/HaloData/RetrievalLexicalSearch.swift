import Foundation
import GRDB
import HaloCore

public struct RetrievalLexicalQuery: Equatable, Sendable {
    public enum Notes: Equatable, Sendable {
        case none
        case all
        case folders(Set<String>)
    }

    public enum History: Equatable, Sendable {
        case current
        case includeEarlier
        case asOf(Date)
    }

    /// What "a rare word" means when words are scored. FTS5 counts over the whole library, so a word that is common
    /// outside the chosen folder counts for little inside it, even when it is rare there.
    public enum Statistics: Equatable, Sendable {
        case library
        /// Counts only what the query may read. Off until it is scored on the question sets (add-context-retrieval O5).
        case scope
    }

    let query: AskQuery
    let notes: Notes
    let meetings: Bool
    var history: History = .current
    var statistics: Statistics = .library
    /// The passage was found by meaning, so its words need not match the question.
    var byMeaning = false

    public init(
        query: AskQuery, notes: Notes, meetings: Bool, history: History = .current, statistics: Statistics = .library
    ) {
        self.query = query
        self.notes = notes
        self.meetings = meetings
        self.history = history
        self.statistics = statistics
    }
}

public struct RetrievalLexicalCursor: Sendable {
    fileprivate let session: UUID
    fileprivate let query: RetrievalLexicalQuery
    fileprivate let score: Double
    fileprivate let observedAt: String
    fileprivate let id: Int64
}

public struct RetrievalPassage: Sendable {
    public struct Citation: Equatable, Sendable {
        fileprivate let session: UUID
        fileprivate let query: RetrievalLexicalQuery
        fileprivate let id: Int64
        fileprivate let sourceID: String
        fileprivate let revision: String
        fileprivate let liveRevision: Int
        fileprivate var excerptRange: Range<Int>? = nil

        var indexedID: Int64 { id }

        var selectedFolders: Set<String>? {
            if case .folders(let folders) = query.notes { return folders }
            return nil
        }

        func belongs(to session: UUID) -> Bool { self.session == session }

        func resolve(in db: Database) throws -> RetrievalPassage? {
            guard let plan = try RetrievalLexicalPlan(query), let row = try plan.rows(in: db, id: id, limit: 1).first,
                row["source_id"] as String == sourceID,
                row["revision"] as String == revision,
                row["live_revision"] as Int == liveRevision
            else { return nil }
            let full = try plan.passage(in: db, row: row, session: session)
            guard let excerptRange else { return full }
            return full?.excerpt(in: excerptRange)
        }
    }

    struct Anchor: Sendable {
        enum Location: Equatable, Sendable {
            case section(ordinal: Int, hash: String, provenance: [TaintRun])
            case block(id: String, track: MeetingTrack, taint: TaintLabel)
        }

        let location: Location
        let time: GraphEvidenceTime
        let indexOffset: Int
        let sourceRange: Range<Int>
        let passageRange: Range<Int>
    }

    let citation: Citation
    public let kind: SearchScope
    public let sourceID: String
    let version: String
    let meetingGeneration: Int?
    public let title: String?
    public let validFrom: Date
    let validUntil: Date?
    public let text: String
    public let taint: TaintLabel
    let titleTaint: TaintLabel
    let anchors: [Anchor]

    /// The label for showing the text under its title. A meeting passage is shown without one.
    public var taintWithTitle: TaintLabel { kind == .note ? TaintRuns.maximum(taint, titleTaint) : taint }

    public var observedAt: Date {
        switch anchors.first?.time {
        case .point(let date): date
        case .interval(let start, _): start
        case nil: validFrom
        }
    }

    public func excerpt(in range: Range<Int>) -> RetrievalPassage? {
        guard citation.excerptRange == nil, !range.isEmpty, range.lowerBound >= 0,
            range.upperBound <= text.utf16.count, let indices = Range(NSRange(range), in: text)
        else { return nil }
        let selected = anchors.compactMap { anchor -> Anchor? in
            let lower = max(range.lowerBound, anchor.passageRange.lowerBound)
            let upper = min(range.upperBound, anchor.passageRange.upperBound)
            guard lower < upper else { return nil }
            let start = anchor.sourceRange.lowerBound + lower - anchor.passageRange.lowerBound
            return Anchor(
                location: anchor.location, time: anchor.time, indexOffset: anchor.indexOffset,
                sourceRange: start..<(start + upper - lower),
                passageRange: (lower - range.lowerBound)..<(upper - range.lowerBound))
        }
        guard !selected.isEmpty else { return nil }
        var token = citation
        token.excerptRange = range
        return RetrievalPassage(
            citation: token, kind: kind, sourceID: sourceID, version: version, meetingGeneration: meetingGeneration,
            title: title, validFrom: validFrom, validUntil: validUntil, text: String(text[indices]), taint: taint,
            titleTaint: titleTaint, anchors: selected)
    }

    public func askSource(number: Int) -> AskSourceRecord {
        let range = kind == .note && anchors.count == 1 ? anchors.first?.sourceRange : nil
        return AskSourceRecord(
            number: number, kind: kind.rawValue, itemID: sourceID,
            spanStart: range?.lowerBound, spanEnd: range?.upperBound, excerpt: text, title: title,
            itemDate: StoreTime.date(from: StoreTime.string(from: observedAt)),
            earlierVersionDate: kind == .note && validUntil != nil ? validFrom : nil,
            meetingGeneration: meetingGeneration, indexedCitation: citation)
    }
}

public struct RetrievalLexicalPage: Sendable {
    public let passages: [RetrievalPassage]
    /// The last candidate scanned, even if a partially visible transcript window was dropped.
    public let next: RetrievalLexicalCursor?
}

extension LocalStore {
    /// Sources whose current text can be searched by span time. Ask uses legacy search during backfill.
    public func completeRetrievalSources(kind: SearchScope, ids: [String]) async throws -> Set<String> {
        guard kind == .note || kind == .meeting, !ids.isEmpty else { return [] }
        let ids = String(decoding: try JSONEncoder().encode(ids), as: UTF8.self)
        return try await read { db in
            try String.fetchSet(
                db,
                sql: """
                    SELECT DISTINCT c.source_id FROM json_each(?) AS wanted
                    JOIN retrieval_chunk c ON c.source_id=wanted.value AND c.kind=? AND c.valid_until IS NULL
                    LEFT JOIN note n ON n.id=c.note_id
                    LEFT JOIN meeting m ON m.id=c.meeting_id
                    WHERE (n.current_version_id=c.revision OR CAST(m.retrieval_revision AS TEXT)=c.revision)
                      AND NOT EXISTS (
                        SELECT 1 FROM retrieval_projection p WHERE p.kind=c.kind AND p.source_id=c.source_id
                      )
                    """, arguments: [ids, kind.rawValue])
        }
    }

    /// How many of the owner's items a time holds, for "the newest 12 of 1,140": notes and meetings with a passage from
    /// it, dictations with words, and chats with a message sent in it. Nil while a note or meeting waits for the word
    /// index, because the count would be too low.
    public func evidenceItems(
        in range: DateInterval, query: RetrievalLexicalQuery?, dictations: Bool, chats: Bool,
        excluding conversationID: String?
    ) async throws -> Int? {
        let plan = try query.flatMap { try RetrievalLexicalPlan($0) }
        let bounds = [StoreTime.string(from: range.start), StoreTime.string(from: range.end)]
        return try await read { db in
            var total = 0
            if let plan {
                let isComplete =
                    try Bool.fetchOne(
                        db,
                        sql: """
                            SELECT NOT EXISTS (SELECT 1 FROM retrieval_seed)
                              AND NOT EXISTS (SELECT 1 FROM retrieval_projection)
                            """) ?? false
                guard isComplete else { return nil }
                total += try plan.sourceCount(in: db)
            }
            if dictations {
                total +=
                    try Int.fetchOne(
                        db,
                        sql: """
                            SELECT count(*) FROM dictation
                            WHERE state != 'recording' AND trashed_at IS NULL AND created_at >= ? AND created_at < ?
                              AND \(LibrarySearch.copyTextSQL("dictation")) != ''
                            """, arguments: StatementArguments(bounds)) ?? 0
            }
            if chats {
                total +=
                    try Int.fetchOne(
                        db,
                        sql: """
                            SELECT count(DISTINCT ask_conversation.id) FROM ask_version
                            JOIN ask_turn ON ask_turn.id = ask_version.turn_id
                            JOIN ask_conversation ON ask_conversation.id = ask_turn.conversation_id
                            WHERE ask_conversation.trashed_at IS NULL AND ask_conversation.id IS NOT ?
                              AND ask_version.sent_at >= ? AND ask_version.sent_at < ?
                            """, arguments: [conversationID, bounds[0], bounds[1]]) ?? 0
            }
            return total
        }
    }

    public func retrievalLexicalPage(
        _ query: RetrievalLexicalQuery, after: RetrievalLexicalCursor? = nil, limit: Int = 16
    ) async throws -> RetrievalLexicalPage {
        let session = vaultExportSession
        if let after, after.session != session || after.query != query { throw StoreError.conflict }
        guard let plan = try RetrievalLexicalPlan(query) else {
            return RetrievalLexicalPage(passages: [], next: nil)
        }
        let limit = min(max(1, limit), 64)
        let page = try await read { db in
            let rows = try plan.rows(in: db, after: after, limit: limit + 1)
            let candidates = rows.prefix(limit)
            let passages = try candidates.compactMap { row in
                try Task.checkCancellation()
                return try plan.passage(in: db, row: row, session: session)
            }
            let next =
                rows.count > limit
                ? candidates.last.map {
                    RetrievalLexicalCursor(
                        session: session, query: query, score: $0["score"], observedAt: $0["observed_at"], id: $0["id"])
                } : nil
            return RetrievalLexicalPage(passages: passages, next: next)
        }
        try Task.checkCancellation()
        guard session == vaultExportSession else { throw StoreError.conflict }
        return page
    }

    /// Recheck the same scope, visibility and span against the live source before showing or using a quote.
    func revalidateRetrievalCitation(_ citation: RetrievalPassage.Citation) async throws -> RetrievalPassage? {
        guard citation.belongs(to: vaultExportSession) else { return nil }
        let result = try await read { db in try citation.resolve(in: db) }
        try Task.checkCancellation()
        return citation.session == vaultExportSession ? result : nil
    }
}

struct RetrievalLexicalPlan: Sendable {
    let query: RetrievalLexicalQuery
    let match: String?
    let times: Times
    let scopeSQL: String
    let folderIDs: String?
    let noteHistorySQL: String
    let asOfSecond: String?

    init?(_ query: RetrievalLexicalQuery) throws {
        let parsed = SearchQuery.askEvidence(query.query)
        guard query.byMeaning || !parsed.matchesNothing, query.query.range.map({ $0.start < $0.end }) != false else {
            return nil
        }
        let match = query.byMeaning ? nil : parsed.plan(for: .note)?.match
        if match == nil && query.query.range == nil && !query.byMeaning {
            guard case .asOf = query.history else { return nil }
        }
        self.query = query
        self.match = match
        times = Times(query)

        var notes = "note_version.id IS NOT NULL AND n.trashed_at IS NULL AND n.is_template = 0"
        switch query.notes {
        case .none:
            notes = "0"
            folderIDs = nil
        case .all:
            folderIDs = nil
        case .folders(let folders):
            folderIDs = String(decoding: try JSONEncoder().encode(folders.sorted()), as: UTF8.self)
            notes += """
                 AND n.folder_id IN (
                    WITH RECURSIVE allowed(id) AS (
                        SELECT folder.id FROM folder JOIN json_each(?) AS picked ON picked.value = folder.id
                        UNION SELECT folder.id FROM folder JOIN allowed ON folder.parent_id = allowed.id
                    ) SELECT id FROM allowed
                )
                """
        }
        var scopes = ["(\(notes))"]
        if query.meetings {
            scopes.append(
                """
                (m.id IS NOT NULL AND m.state = 'done' AND m.trashed_at IS NULL
                 AND c.revision = CAST(m.retrieval_revision AS TEXT) AND c.generation = m.redaction_generation)
                """)
        }
        scopeSQL = "(" + scopes.joined(separator: " OR ") + ")"

        let current = "(c.valid_until IS NULL AND n.current_version_id = c.revision)"
        let retained =
            "(c.valid_until IS NOT NULL AND note_version.kept_from_ask = 0 AND \(NoteHistory.visibleVersionSQL))"
        switch query.history {
        case .current:
            noteHistorySQL = "(c.kind = 'meeting' OR \(current))"
            asOfSecond = nil
        case .includeEarlier:
            noteHistorySQL = "(c.kind = 'meeting' OR \(current) OR \(retained))"
            asOfSecond = nil
        case .asOf(let date):
            noteHistorySQL = """
                (c.kind = 'meeting' OR ((\(current) OR \(retained)) AND c.valid_from <= ?
                    AND (c.valid_until IS NULL OR c.valid_until > ?)))
                """
            asOfSecond = StoreTime.string(from: date)
        }
    }

    /// Every chunk this query may read, whatever its words.
    func eligibleChunks(in db: Database) throws -> Set<Int64> { try Set(chunkIDs(in: db, limit: nil)) }

    /// Every chunk this query may read, or nil when there are more than `limit` of them. A wide scope stops after
    /// `limit` rows instead of resolving them all, so asking costs no more than the answer is worth.
    func eligibleChunks(in db: Database, atMost limit: Int) throws -> Set<Int64>? {
        let ids = try chunkIDs(in: db, limit: limit + 1)
        return ids.count > limit ? nil : Set(ids)
    }

    private func chunkIDs(in db: Database, limit: Int?) throws -> [Int64] {
        let (clauses, values) = scope()
        return try Int64.fetchAll(
            db,
            sql: """
                SELECT c.id FROM retrieval_chunk AS c
                \(Self.sourceJoins)
                WHERE \(clauses.joined(separator: " AND "))
                LIMIT ?
                """, arguments: StatementArguments(values + [limit ?? -1]))
    }

    /// How many notes and meetings have a passage that this query may read, whatever its words.
    func sourceCount(in db: Database) throws -> Int {
        let (clauses, values) = scope()
        return try Int.fetchOne(
            db,
            sql: """
                SELECT count(DISTINCT c.source_id) FROM retrieval_chunk AS c
                \(Self.sourceJoins)
                WHERE \(clauses.joined(separator: " AND "))
                """, arguments: StatementArguments(values)) ?? 0
    }

    private static let sourceJoins = """
        LEFT JOIN note AS n ON n.id = c.note_id
        LEFT JOIN note_version ON note_version.id = c.revision AND note_version.note_id = n.id
        LEFT JOIN meeting AS m ON m.id = c.meeting_id
        """

    private func scope() -> (clauses: [String], values: [(any DatabaseValueConvertible)?]) {
        var clauses = [scopeSQL]
        var values: [(any DatabaseValueConvertible)?] = []
        if let folderIDs { values.append(folderIDs) }
        clauses.append(noteHistorySQL)
        if let asOfSecond { values += [asOfSecond, asOfSecond] }
        if let span = times.condition {
            clauses.append("EXISTS (SELECT 1 FROM retrieval_span AS s WHERE s.chunk_id = c.id AND \(span))")
            values += times.arguments
        }
        return (clauses, values)
    }

    func rows(in db: Database, after: RetrievalLexicalCursor? = nil, id: Int64? = nil, limit: Int) throws -> [Row] {
        var clauses: [String] = []
        var values: [(any DatabaseValueConvertible)?] = []
        var score = match == nil ? "0.0" : "retrieval_fts.rank"
        var ftsJoin = match == nil ? "" : "JOIN retrieval_fts ON retrieval_fts.rowid = c.id"
        // One row by its ID needs no order, so it is never scored by scope.
        if match != nil, query.statistics == .scope, id == nil {
            let scored = try scopedScores(in: db)
            score = "scored.score"
            ftsJoin = "JOIN (\(scored.sql)) AS scored ON scored.id = c.id"
            values += scored.values
        } else if let match {
            clauses.append("retrieval_fts MATCH ?")
            values.append(match)
        }
        let scope = scope()
        clauses += scope.clauses
        values += scope.values
        if let after {
            clauses.append(
                """
                (\(score) > ? OR (\(score) = ? AND
                    (c.observed_at < ? OR (c.observed_at = ? AND c.id > ?))))
                """)
            values += [after.score, after.score, after.observedAt, after.observedAt, after.id]
        }
        if let id {
            clauses.append("c.id = ?")
            values.append(id)
        }
        values.append(limit)
        return try Row.fetchAll(
            db,
            sql: """
                SELECT c.*, COALESCE(n.title, m.title) AS title,
                    COALESCE(n.retrieval_revision, m.retrieval_revision) AS live_revision, \(score) AS score
                FROM retrieval_chunk AS c
                \(ftsJoin)
                \(Self.sourceJoins)
                WHERE \(clauses.joined(separator: " AND "))
                ORDER BY score, c.observed_at DESC, c.id LIMIT ?
                """, arguments: StatementArguments(values))
    }

    /// BM25 with each word's weight counted inside the scope. FTS5's score of an OR is the sum of its words' scores, and
    /// each is that word's weight times a part that depends on the passage alone. So one query per word, with the
    /// library's weight replaced by the scope's, gives the scoped score. The average passage length stays the
    /// library's: FTS5 keeps no other, and passages are cut to about the same size.
    private func scopedScores(in db: Database) throws -> (sql: String, values: [(any DatabaseValueConvertible)?]) {
        let (clauses, scopeValues) = scope()
        let all = try Int.fetchOne(db, sql: "SELECT count(*) FROM retrieval_fts_docsize") ?? 0
        let eligible = try chunkIDs(in: db, limit: nil).count
        var parts: [String] = []
        var values: [(any DatabaseValueConvertible)?] = []
        for word in SearchQuery.askWords(query.query) {
            let found =
                try Int.fetchOne(
                    db, sql: "SELECT count(*) FROM retrieval_fts WHERE retrieval_fts MATCH ?", arguments: [word]) ?? 0
            let inside =
                try Int.fetchOne(
                    db,
                    sql: """
                        SELECT count(*) FROM retrieval_fts JOIN retrieval_chunk AS c ON c.id = retrieval_fts.rowid
                        \(Self.sourceJoins)
                        WHERE retrieval_fts MATCH ? AND \(clauses.joined(separator: " AND "))
                        """, arguments: StatementArguments([word] + scopeValues)) ?? 0
            parts.append("SELECT rowid AS id, rank * ? AS score FROM retrieval_fts WHERE retrieval_fts MATCH ?")
            let weight = Self.scopeWeight(eligible, holding: inside) / Self.libraryWeight(all, holding: found)
            values += [weight, word]
        }
        return ("SELECT id, sum(score) AS score FROM (\(parts.joined(separator: " UNION ALL "))) GROUP BY id", values)
    }

    /// The weight FTS5's bm25() gives a word that `found` of `all` passages hold.
    static func libraryWeight(_ all: Int, holding found: Int) -> Double {
        let weight = log((Double(all - found) + 0.5) / (Double(found) + 0.5))
        return weight > 0 ? weight : 1e-6
    }

    /// The same idea, but always above zero: in a folder of a few notes most words are in half of them, and FTS5's form
    /// would count none of those.
    static func scopeWeight(_ all: Int, holding found: Int) -> Double {
        log(1 + (Double(all - found) + 0.5) / (Double(found) + 0.5))
    }

    func passage(in db: Database, row: Row, session: UUID) throws -> RetrievalPassage? {
        let id: Int64 = row["id"]
        let sourceID: String = row["source_id"]
        let revision: String = row["revision"]
        let rawBody: String = row["body"]
        let body = rawBody as NSString
        guard let kind = SearchScope(rawValue: row["kind"]),
            let taint = TaintLabel(rawValue: row["taint"]),
            let validFrom = StoreTime.date(from: row["valid_from"])
        else { throw StoreError.invalidJournal }
        let storedEnd: String? = row["valid_until"]
        let validUntil = storedEnd.flatMap(StoreTime.date)
        if storedEnd != nil && validUntil == nil { throw StoreError.invalidJournal }
        let rows = try Row.fetchAll(
            db, sql: "SELECT * FROM retrieval_span WHERE chunk_id = ? ORDER BY window_start", arguments: [id])
        var text = ""
        var anchors: [RetrievalPassage.Anchor] = []
        var retainedRanges: [Range<Int>] = []
        var outputEnd = 0
        var previousEnd = 0
        for span in rows {
            let start: String = span["start_at"]
            let end: String? = span["end_at"]
            guard times.includes(start: start, end: end) else { continue }
            let length: Int = span["utf16_length"]
            let startInBody: Int = span["window_start"]
            let startInSource: Int = span["source_start"]
            guard length > 0, startInBody >= previousEnd, length <= body.length - startInBody,
                startInSource >= 0, startInSource <= Int.max - length,
                let startDate = StoreTime.retrievalDate(from: start)
            else { throw StoreError.invalidJournal }
            let time: GraphEvidenceTime
            if let end {
                guard let endDate = StoreTime.retrievalDate(from: end), startDate < endDate else {
                    throw StoreError.invalidJournal
                }
                time = .interval(start: startDate, end: endDate)
            } else {
                time = .point(startDate)
            }
            let endInBody = startInBody + length
            let connected = !anchors.isEmpty && startInBody == previousEnd + 1
            if connected, let previousRange = retainedRanges.popLast() {
                retainedRanges.append(previousRange.lowerBound..<endInBody)
            } else {
                retainedRanges.append(startInBody..<endInBody)
            }
            if !anchors.isEmpty {
                let separator = connected ? " " : " … "
                text += separator
                outputEnd += separator.utf16.count
            }
            text += body.substring(with: NSRange(location: startInBody, length: length))
            anchors.append(
                .init(
                    location: try Self.location(span), time: time, indexOffset: startInBody,
                    sourceRange: startInSource..<(startInSource + length),
                    passageRange: outputEnd..<(outputEnd + length)))
            outputEnd += length
            previousEnd = endInBody
        }
        guard !anchors.isEmpty else { return nil }
        // One vector covers every turn of a window, so a partly visible window cannot be judged by meaning.
        if query.byMeaning, anchors.count < rows.count { return nil }
        // A matching turn outside the requested window cannot justify returning the visible turns.
        if anchors.count < rows.count, match != nil {
            let matches = AskPassages.matches(in: rawBody, terms: query.query.terms)
            guard
                matches.contains(where: { match in
                    retainedRanges.contains { $0.lowerBound <= match.lowerBound && match.upperBound <= $0.upperBound }
                })
            else { return nil }
        }
        return RetrievalPassage(
            citation: .init(
                session: session, query: query, id: id, sourceID: sourceID, revision: revision,
                liveRevision: row["live_revision"]),
            kind: kind, sourceID: sourceID, version: revision,
            meetingGeneration: kind == .meeting ? (row["generation"] as Int) : nil, title: row["title"],
            validFrom: validFrom, validUntil: validUntil,
            text: text, taint: taint,
            titleTaint: kind == .note ? try TaintRuns.title(db, noteID: sourceID) : .firstParty, anchors: anchors)
    }

    private static func location(_ span: Row) throws -> RetrievalPassage.Anchor.Location {
        let bytes: Data = span["provenance"]
        guard let provenance = String(data: bytes, encoding: .utf8) else { throw StoreError.invalidJournal }
        if let ordinal: Int = span["section_ordinal"], let hash: String = span["section_hash"] {
            return .section(ordinal: ordinal, hash: hash, provenance: try TaintRuns.decode(provenance))
        }
        guard let id: String = span["block_id"], let track = MeetingTrack(rawValue: span["track"]),
            let taint = TaintLabel(rawValue: provenance)
        else { throw StoreError.invalidJournal }
        return .block(id: id, track: track, taint: taint)
    }

    struct Times: Sendable {
        let startCeiling: String?
        let startFloor: String?
        let endCeiling: String?
        let asOfFloor: String?

        init(_ query: RetrievalLexicalQuery) {
            startCeiling = query.query.range.map { StoreTime.retrievalStamp(from: $0.start, rounding: .up) }
            startFloor = query.query.range.map { StoreTime.retrievalStamp(from: $0.start, rounding: .down) }
            endCeiling = query.query.range.map { StoreTime.retrievalStamp(from: $0.end, rounding: .up) }
            asOfFloor =
                if case .asOf(let date) = query.history {
                    StoreTime.retrievalStamp(from: date, rounding: .down)
                } else { nil }
        }

        var condition: String? {
            let predicates = [
                startCeiling == nil
                    ? nil
                    : """
                    s.start_at < ? AND ((s.end_at IS NULL AND s.start_at >= ?) OR s.end_at > ?)
                    """,
                asOfFloor == nil ? nil : "COALESCE(s.end_at, s.start_at) <= ?",
            ].compactMap { $0 }
            return predicates.isEmpty ? nil : predicates.joined(separator: " AND ")
        }

        var arguments: [String] {
            [endCeiling, startCeiling, startFloor, asOfFloor].compactMap { $0 }
        }

        func includes(start: String, end: String?) -> Bool {
            if let endCeiling, let startCeiling, let startFloor {
                guard start < endCeiling, end.map({ $0 > startFloor }) ?? (start >= startCeiling) else { return false }
            }
            return asOfFloor.map { (end ?? start) <= $0 } ?? true
        }
    }
}
