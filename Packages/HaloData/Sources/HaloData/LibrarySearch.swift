import Foundation
import GRDB

/// One search hit. A dictation's title is its preview. `excerpt` is nil when the query has no positive text;
/// otherwise matched words sit between `matchStart` and `matchEnd`.
public struct SearchHit: Equatable, Sendable {
    public static let matchStart: Character = "\u{E000}"
    public static let matchEnd: Character = "\u{E001}"

    public let id: String
    public let kind: SearchScope
    public let title: String
    public let createdAt: Date
    public let excerpt: String?
    /// For a chat, the message version whose words matched, so the thread opens there; nil otherwise.
    public let versionID: String?
    public let rank: Double?

    public init(
        id: String, kind: SearchScope, title: String, createdAt: Date, excerpt: String?, versionID: String? = nil,
        rank: Double? = nil
    ) {
        self.id = id
        self.kind = kind
        self.title = title
        self.createdAt = createdAt
        self.excerpt = excerpt
        self.versionID = versionID
        self.rank = rank
    }
}

/// The hits of one kind, at most the limit, and how many matched in all.
public struct SearchGroup: Equatable, Sendable {
    public let kind: SearchScope
    public let hits: [SearchHit]
    public let total: Int

    public init(kind: SearchScope, hits: [SearchHit], total: Int) {
        self.kind = kind
        self.hits = hits
        self.total = total
    }
}

/// Hits grouped by kind (notes, meetings, dictations; kinds with no hit are left out) and the problem sentences.
public struct SearchResults: Equatable, Sendable {
    public static let unreadableProblem = "Search couldn't read that query."
    /// The search was cancelled before it ran its statements. Draw nothing from it.
    public static let cancelled = SearchResults(groups: [], problems: [], isCancelled: true)

    public let groups: [SearchGroup]
    public let problems: [String]
    public let isCancelled: Bool

    public init(groups: [SearchGroup], problems: [String], isCancelled: Bool = false) {
        self.groups = groups
        self.problems = problems
        self.isCancelled = isCancelled
    }

    public var isEmpty: Bool { groups.allSatisfy(\.hits.isEmpty) }
}

/// The only log line search writes: integers, never text from the library (D16).
struct SearchLogLine: Equatable, Sendable {
    let text: String

    init(ms: Int, kinds: Int, hits: Int) {
        text = "search ms=\(ms) kinds=\(kinds) hits=\(hits)"
    }
}

/// The SQL for one kind of a library search (D8, D9).
enum LibrarySearch {
    struct Statement {
        let sql: String
        let arguments: StatementArguments
    }

    private static let spaces = "' ' || char(9) || char(13)"
    static let spacesAndLines = "' ' || char(9) || char(10) || char(13)"

    /// Keep the chosen text verbatim, using the same whitespace set as the preview.
    static func copyTextSQL(_ table: String) -> String {
        """
        CASE WHEN trim(\(table).corrected_text, \(spacesAndLines)) != '' THEN \(table).corrected_text
             WHEN \(table).corrected_text IS NOT NULL THEN ''
             WHEN \(table).ai_edit_undone = 0 AND trim(\(table).cleaned_text, \(spacesAndLines)) != ''
               THEN \(table).cleaned_text
             WHEN trim(\(table).raw_text, \(spacesAndLines)) != '' THEN \(table).raw_text ELSE '' END
        """
    }

    /// The first line of the displayed transcript, trimmed and cut to 120 characters. Dictation when empty.
    static func previewSQL(_ table: String) -> String {
        let lead = "ltrim(\(copyTextSQL(table)), \(spacesAndLines))"
        let line =
            "CASE WHEN instr(\(lead), char(10)) > 0 THEN substr(\(lead), 1, instr(\(lead), char(10)) - 1) "
            + "ELSE \(lead) END"
        return "coalesce(nullif(substr(trim(\(line), \(spaces)), 1, 120), ''), 'Dictation')"
    }

    /// The hit statement and the statement that counts every match, for one kind.
    static func statements(
        kind: SearchScope, plan: SearchQuery.Plan, range: DateInterval?, calendar: Calendar, limit: Int
    ) -> (hits: Statement, count: Statement) {
        if kind == .chat { return chatStatements(plan: plan, range: range, calendar: calendar, limit: limit) }
        let table = kind.rawValue
        let fts = "\(table)_fts"
        let title: String
        switch kind {
        case .dictation: title = previewSQL(table)
        case .meeting:
            title = "CASE WHEN meeting.title IS NULL OR trim(meeting.title) = '' THEN 'Meeting' ELSE meeting.title END"
        case .note:
            title =
                "CASE WHEN \(table).title IS NULL OR trim(\(table).title) = '' THEN 'Note' ELSE "
                + "\(table).title END"
        case .chat:
            title = "ask_conversation.title"
        }
        var clauses: [String] = []
        var arguments: [(any DatabaseValueConvertible)?] = []
        if let match = plan.match {
            clauses.append("\(fts) MATCH ?")
            arguments.append(match)
        }
        if kind == .note { clauses.append("note.trashed_at IS NULL") }
        // A dictation still recording has no text yet (add-dictation-history D2).
        if kind == .dictation { clauses.append("dictation.state != 'recording'") }
        for negation in plan.negations {
            clauses.append("\(table).rowid NOT IN (SELECT rowid FROM \(fts) WHERE \(fts) MATCH ?)")
            arguments.append(negation)
        }
        for filter in plan.filters {
            guard let (clause, values) = filterSQL(filter, kind: kind, calendar: calendar) else { continue }
            clauses.append(clause)
            arguments += values
        }
        if let range {
            clauses.append("\(table).created_at >= ? AND \(table).created_at < ?")
            arguments += [StoreTime.string(from: range.start), StoreTime.string(from: range.end)]
        }
        let from =
            plan.match == nil ? "FROM \(table)" : "FROM \(fts) JOIN \(table) ON \(table).rowid = \(fts).rowid"
        let wherePart = clauses.isEmpty ? "" : " WHERE " + clauses.joined(separator: " AND ")
        let excerpt = plan.match == nil ? "NULL" : "snippet(\(fts), -1, char(57344), char(57345), '…', 12)"
        let rank = plan.match == nil ? "NULL" : "bm25(\(fts))"
        let order = (plan.match == nil ? "" : "rank, ") + "\(table).created_at DESC, \(table).id DESC"
        let hits = """
            SELECT \(table).id AS id, \(table).created_at AS created_at, \(title) AS title, \(excerpt) AS excerpt, \
            \(rank) AS rank \
            \(from)\(wherePart) ORDER BY \(order) LIMIT ?
            """
        return (
            Statement(sql: hits, arguments: StatementArguments(arguments + [limit])),
            Statement(sql: "SELECT COUNT(*) \(from)\(wherePart)", arguments: StatementArguments(arguments))
        )
    }

    private static func filterSQL(_ filter: SearchQuery.Filter, kind: SearchScope, calendar: Calendar)
        -> (String, [(any DatabaseValueConvertible)?])?
    {
        let table = kind.rawValue
        let not = filter.negated ? "NOT " : ""
        switch filter.kind {
        case .type:
            return nil
        case .tag(let key):
            guard kind == .note else { return nil }
            let clause = """
                \(not)EXISTS (SELECT 1 FROM note_tag JOIN tag ON tag.id = note_tag.tag_id \
                WHERE note_tag.note_id = note.id \
                AND (tag.path_key = ? OR substr(tag.path_key, 1, length(?) + 1) = ? || '/'))
                """
            return (clause, [key, key, key])
        case .path(let key):
            guard kind == .note else { return nil }
            let clause = """
                \(not)ifnull(note.folder_id IN (WITH RECURSIVE folder_path(id, path) AS (\
                SELECT id, name_key FROM folder WHERE parent_id IS NULL \
                UNION ALL SELECT folder.id, folder_path.path || '/' || folder.name_key \
                FROM folder JOIN folder_path ON folder.parent_id = folder_path.id) \
                SELECT id FROM folder_path WHERE path = ? OR substr(path, 1, length(?) + 1) = ? || '/'), 0)
                """
            return (clause, [key, key, key])
        case .after(let day):
            let start = StoreTime.string(from: day.start(in: calendar))
            return ("\(table).created_at \(filter.negated ? "<" : ">=") ?", [start])
        case .before(let day):
            let start = StoreTime.string(from: day.start(in: calendar))
            return ("\(table).created_at \(filter.negated ? ">=" : "<") ?", [start])
        case .audio:
            guard kind != .note else { return nil }
            let clause = """
                \(not)EXISTS (SELECT 1 FROM recording WHERE recording.subject_kind = '\(table)' \
                AND recording.subject_id = \(table).id)
                """
            return (clause, [])
        }
    }

    /// Chats (add-ask D14): one hit per conversation, its best-ranked matching version, the conversation's last
    /// activity as the date. `after:`, `before:` and the range read that date. A negation leaves out every chat with a
    /// message or reply that matches it. Trashed chats are left out.
    static func chatStatements(
        plan: SearchQuery.Plan, range: DateInterval?, calendar: Calendar, limit: Int
    ) -> (hits: Statement, count: Statement) {
        var clauses = ["ask_conversation.trashed_at IS NULL"]
        var arguments: [(any DatabaseValueConvertible)?] = []
        for negation in plan.negations {
            clauses.append(
                """
                ask_conversation.id NOT IN (SELECT ask_turn.conversation_id FROM ask_fts \
                JOIN ask_version ON ask_version.rowid = ask_fts.rowid \
                JOIN ask_turn ON ask_turn.id = ask_version.turn_id WHERE ask_fts MATCH ?)
                """)
            arguments.append(negation)
        }
        for filter in plan.filters {
            switch filter.kind {
            case .after(let day):
                clauses.append("ask_conversation.updated_at \(filter.negated ? "<" : ">=") ?")
                arguments.append(StoreTime.string(from: day.start(in: calendar)))
            case .before(let day):
                clauses.append("ask_conversation.updated_at \(filter.negated ? ">=" : "<") ?")
                arguments.append(StoreTime.string(from: day.start(in: calendar)))
            case .type, .tag, .path, .audio:
                continue
            }
        }
        if let range {
            clauses.append("ask_conversation.updated_at >= ? AND ask_conversation.updated_at < ?")
            arguments += [StoreTime.string(from: range.start), StoreTime.string(from: range.end)]
        }
        let wherePart = " WHERE " + clauses.joined(separator: " AND ")
        guard let match = plan.match else {
            let hits = """
                SELECT id, updated_at AS created_at, title, NULL AS excerpt, NULL AS version_id \
                FROM ask_conversation\(wherePart) ORDER BY updated_at DESC, id DESC LIMIT ?
                """
            return (
                Statement(sql: hits, arguments: StatementArguments(arguments + [limit])),
                Statement(
                    sql: "SELECT COUNT(*) FROM ask_conversation\(wherePart)",
                    arguments: StatementArguments(arguments))
            )
        }
        // MATERIALIZED keeps bm25() and snippet() inside the full-text query: a flattened subquery cannot call them.
        let with = """
            WITH matched AS MATERIALIZED (SELECT rowid, bm25(ask_fts) AS score, \
            snippet(ask_fts, -1, char(57344), char(57345), '…', 12) AS excerpt \
            FROM ask_fts WHERE ask_fts MATCH ?)
            """
        let from = """
            FROM matched \
            JOIN ask_version ON ask_version.rowid = matched.rowid \
            JOIN ask_turn ON ask_turn.id = ask_version.turn_id \
            JOIN ask_conversation ON ask_conversation.id = ask_turn.conversation_id\(wherePart)
            """
        // SQLite takes the bare columns of a MIN() aggregate from the row that holds the minimum.
        let hits = """
            \(with) SELECT ask_conversation.id AS id, ask_conversation.updated_at AS created_at, \
            ask_conversation.title AS title, matched.excerpt AS excerpt, ask_version.id AS version_id, \
            MIN(matched.score) AS rank \(from) GROUP BY ask_conversation.id \
            ORDER BY rank, ask_conversation.updated_at DESC, ask_conversation.id DESC LIMIT ?
            """
        return (
            Statement(sql: hits, arguments: StatementArguments([match] + arguments + [limit])),
            Statement(
                sql: "\(with) SELECT COUNT(DISTINCT ask_conversation.id) \(from)",
                arguments: StatementArguments([match] + arguments))
        )
    }

    /// Reads one statement's hits.
    static func hits(_ db: Database, _ statement: Statement, kind: SearchScope) throws -> [SearchHit] {
        try Row.fetchAll(db, sql: statement.sql, arguments: statement.arguments).map { row in
            let stamp: String = row["created_at"]
            guard let createdAt = StoreTime.date(from: stamp) else { throw StoreError.fileSystem }
            let versionID: String? = kind == .chat ? row["version_id"] : nil
            return SearchHit(
                id: row["id"], kind: kind, title: row["title"], createdAt: createdAt, excerpt: row["excerpt"],
                versionID: versionID, rank: row.hasColumn("rank") ? row["rank"] : nil)
        }
    }

    /// True for an FTS5 query-syntax error, the only error search maps to a problem.
    static func isQuerySyntaxError(_ error: any Error) -> Bool {
        guard let error = error as? DatabaseError, error.resultCode == .SQLITE_ERROR else { return false }
        return error.message?.hasPrefix("fts5:") == true
    }
}
