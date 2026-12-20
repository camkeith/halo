import GRDB
import HaloCore

/// The stored marks of sent messages (add-agent-memory D4). Written with their message, and they never change.
enum AskInputSpans {
    /// Refuses spans that are empty, out of order, overlapping or past the end of the text.
    static func check(_ spans: [AskInputSpan], text: String) throws {
        var end = 0
        for span in spans {
            guard span.range.lowerBound >= end, !span.range.isEmpty else { throw StoreError.invalidText }
            end = span.range.upperBound
        }
        guard end <= text.utf16.count else { throw StoreError.invalidText }
    }

    /// Before the message's reply row exists: the schema refuses a span after it.
    static func insert(_ db: Database, versionID: String, _ spans: [AskInputSpan]) throws {
        for (ordinal, span) in spans.enumerated() {
            try db.execute(
                sql: """
                    INSERT INTO agent_input_span (
                      version_id, ordinal, start_utf16, end_utf16, origin, taint, source_kind, source_id
                    ) VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                    """,
                arguments: [
                    versionID, ordinal, span.range.lowerBound, span.range.upperBound, span.origin.rawValue,
                    (span.origin == .outside ? TaintLabel.thirdParty : .firstParty).rawValue,
                    span.dictationID == nil ? nil : "dictation", span.dictationID,
                ])
        }
    }

    static func load(_ db: Database, versionID: String) throws -> [AskInputSpan] {
        try Row.fetchAll(
            db, sql: "SELECT * FROM agent_input_span WHERE version_id = ? ORDER BY start_utf16", arguments: [versionID]
        ).map(span)
    }

    static func load(_ db: Database, conversationID: String) throws -> [String: [AskInputSpan]] {
        let rows = try Row.fetchAll(
            db,
            sql: """
                SELECT agent_input_span.* FROM agent_input_span
                JOIN ask_version ON ask_version.id = agent_input_span.version_id
                JOIN ask_turn ON ask_turn.id = ask_version.turn_id
                WHERE ask_turn.conversation_id = ? ORDER BY start_utf16
                """,
            arguments: [conversationID])
        return try Dictionary(grouping: rows) { $0["version_id"] as String }.mapValues { try $0.map(span) }
    }

    private static func span(_ row: Row) throws -> AskInputSpan {
        guard let origin = AskInputSpan.Origin(rawValue: row["origin"]) else { throw StoreError.invalidChat }
        let start: Int = row["start_utf16"]
        let end: Int = row["end_utf16"]
        return AskInputSpan(start..<end, origin, dictationID: row["source_id"])
    }

    /// A branched message keeps its spans and names the first message it was copied from, through any number of
    /// branches, so Forget finds every copy.
    static func copy(_ db: Database, from original: String, to copy: String) throws {
        try db.execute(
            sql: """
                UPDATE ask_version
                SET copied_from = (SELECT COALESCE(copied_from, id) FROM ask_version WHERE id = ?) WHERE id = ?
                """, arguments: [original, copy])
        try db.execute(
            sql: """
                INSERT INTO agent_input_span
                SELECT ?, ordinal, start_utf16, end_utf16, origin, taint, source_kind, source_id, source_revision
                FROM agent_input_span WHERE version_id = ?
                """, arguments: [copy, original])
    }
}
