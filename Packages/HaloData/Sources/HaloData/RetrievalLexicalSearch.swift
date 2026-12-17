import Foundation
import GRDB
import HaloCore

struct RetrievalLexicalQuery: Equatable, Sendable {
    enum Notes: Equatable, Sendable {
        case none
        case all
        case folders(Set<String>)
    }

    enum History: Equatable, Sendable {
        case current
        case includeEarlier
        case asOf(Date)
    }

    let query: AskQuery
    let notes: Notes
    let meetings: Bool
    var history: History = .current
}

struct RetrievalLexicalCursor: Sendable {
    fileprivate let session: UUID
    fileprivate let query: RetrievalLexicalQuery
    fileprivate let score: Double
    fileprivate let observedAt: String
    fileprivate let id: Int64
}

struct RetrievalPassage: Sendable {
    struct Citation: Equatable, Sendable {
        fileprivate let session: UUID
        fileprivate let query: RetrievalLexicalQuery
        fileprivate let id: Int64
        fileprivate let sourceID: String
        fileprivate let revision: String
        fileprivate let liveRevision: Int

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
            return try plan.passage(in: db, row: row, session: session)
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
    let kind: SearchScope
    let sourceID: String
    let version: String
    let meetingGeneration: Int?
    let title: String?
    let validFrom: Date
    let validUntil: Date?
    let text: String
    let taint: TaintLabel
    let anchors: [Anchor]
}

struct RetrievalLexicalPage: Sendable {
    let passages: [RetrievalPassage]
    /// The last candidate scanned, even if a partially visible transcript window was dropped.
    let next: RetrievalLexicalCursor?
}

extension LocalStore {
    func retrievalLexicalPage(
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

private struct RetrievalLexicalPlan: Sendable {
    let query: RetrievalLexicalQuery
    let match: String?
    let times: Times
    let scopeSQL: String
    let folderIDs: String?
    let noteHistorySQL: String
    let asOfSecond: String?

    init?(_ query: RetrievalLexicalQuery) throws {
        let parsed = SearchQuery.askEvidence(query.query)
        guard !parsed.matchesNothing, query.query.range.map({ $0.start < $0.end }) != false else { return nil }
        let match = parsed.plan(for: .note)?.match
        if match == nil && query.query.range == nil {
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
        let retained = "(c.valid_until IS NOT NULL AND \(NoteHistory.visibleVersionSQL))"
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

    func rows(in db: Database, after: RetrievalLexicalCursor? = nil, id: Int64? = nil, limit: Int) throws -> [Row] {
        var clauses: [String] = []
        var values: [(any DatabaseValueConvertible)?] = []
        let score = match == nil ? "0.0" : "retrieval_fts.rank"
        let ftsJoin = match == nil ? "" : "JOIN retrieval_fts ON retrieval_fts.rowid = c.id"
        if let match {
            clauses.append("retrieval_fts MATCH ?")
            values.append(match)
        }
        clauses.append(scopeSQL)
        if let folderIDs { values.append(folderIDs) }
        clauses.append(noteHistorySQL)
        if let asOfSecond { values += [asOfSecond, asOfSecond] }
        if let span = times.condition {
            clauses.append("EXISTS (SELECT 1 FROM retrieval_span AS s WHERE s.chunk_id = c.id AND \(span))")
            values += times.arguments
        }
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
                LEFT JOIN note AS n ON n.id = c.note_id
                LEFT JOIN note_version ON note_version.id = c.revision AND note_version.note_id = n.id
                LEFT JOIN meeting AS m ON m.id = c.meeting_id
                WHERE \(clauses.joined(separator: " AND "))
                ORDER BY score, c.observed_at DESC, c.id LIMIT ?
                """, arguments: StatementArguments(values))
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
            text: text, taint: taint, anchors: anchors)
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
