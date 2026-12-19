import GRDB

/// Where a part of a sent Ask message came from (add-agent-memory D4). A part without a span is of unknown origin, and
/// counts as not the owner's words. Spans are written with their message and never change.
public struct AskInputSpan: Equatable, Sendable {
    public enum Origin: String, Sendable {
        case typed, dictated, outside
    }

    /// In UTF-16 units of the message.
    public var range: Range<Int>
    public var origin: Origin
    /// For dictated text, the dictation's library id.
    public var dictationID: String?

    public init(_ range: Range<Int>, _ origin: Origin, dictationID: String? = nil) {
        self.range = range
        self.origin = origin
        self.dictationID = dictationID
    }
}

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
        ).map { row in
            guard let origin = AskInputSpan.Origin(rawValue: row["origin"]) else { throw StoreError.invalidChat }
            let start: Int = row["start_utf16"]
            let end: Int = row["end_utf16"]
            return AskInputSpan(start..<end, origin, dictationID: row["source_id"])
        }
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

extension LocalStore {
    /// Where the parts of a sent message came from, for a recall, an edit or a retry of it.
    public func askInputSpans(versionID: String) async throws -> [AskInputSpan] {
        try await exclusive {
            try await self.read { db in try AskInputSpans.load(db, versionID: versionID) }
        }
    }
}
