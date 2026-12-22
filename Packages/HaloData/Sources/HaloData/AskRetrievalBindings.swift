import Foundation
import GRDB

public struct AskBoundRetrievalCitation: Sendable {
    public let source: AskSourceRecord
    let version: String
    let spanOffsets: [Int]
    let chunkID: Int64
}

public enum AskCitedLocation: Equatable, Sendable {
    case note(title: String?, date: Date, text: String, range: Range<Int>)
    case meeting(id: String, segmentID: String)
}

extension LocalStore {
    /// Admits numbered passages from this library session before the prompt leaves the store.
    func registerAskRetrievalInputs(replyID: String, citations: [Int: RetrievalPassage.Citation]) async throws {
        guard !citations.isEmpty else { return }
        guard citations.keys.allSatisfy({ $0 > 0 }) else { throw StoreError.invalidChat }
        try await exclusive {
            let session = self.vaultExportSession
            guard citations.values.allSatisfy({ $0.belongs(to: session) }) else { throw StoreError.conflict }
            try await self.write { db in
                try AskStore.requireMeetingInputs(replyID, db)
                guard
                    try Int.fetchOne(
                        db, sql: "SELECT 1 FROM ask_reply WHERE id=? AND state IN ('waiting','writing')",
                        arguments: [replyID]) == 1
                else { throw StoreError.invalidChat }
                for (number, citation) in citations.sorted(by: { $0.key < $1.key }) {
                    guard let passage = try citation.resolve(in: db) else { throw StoreError.conflict }
                    try AskRetrievalBindings.register(db, replyID: replyID, number: number, passage: passage)
                }
            }
        }
    }

    /// `open_item` reads a whole note or meeting without the index (add-agent-tools D8). Its current indexed chunks
    /// become inputs of the reply, so Delete Now, Redact and Trash reach the reply as they reach a passage found by
    /// search. Call it before the text joins the prompt. False when the item has no current chunk yet: nothing was
    /// recorded, so its text must not be read.
    public func registerAskOpenedItem(replyID: String, kind: String, itemID: String) async throws -> Bool {
        guard kind == "note" || kind == "meeting" else { throw StoreError.invalidChat }
        return try await exclusive {
            try await self.write { db in
                try AskStore.requireMeetingInputs(replyID, db)
                guard
                    try Int.fetchOne(
                        db, sql: "SELECT 1 FROM ask_reply WHERE id=? AND state IN ('waiting','writing')",
                        arguments: [replyID]) == 1
                else { throw StoreError.invalidChat }
                try db.execute(
                    sql: """
                        INSERT OR IGNORE INTO ask_reply_retrieval_input
                        SELECT ?, id FROM retrieval_chunk WHERE kind=? AND source_id=? AND valid_until IS NULL
                        """, arguments: [replyID, kind, itemID])
                let isBound =
                    try Bool.fetchOne(
                        db,
                        sql: """
                            SELECT EXISTS(SELECT 1 FROM retrieval_chunk
                              WHERE kind=? AND source_id=? AND valid_until IS NULL)
                            """, arguments: [kind, itemID]) ?? false
                if isBound, kind == "meeting" {
                    // Its chunks go when a step of this reply moves it to Trash. This record stays, so a later Delete
                    // Now or Redact still finds an answer that read only its title.
                    try db.execute(
                        sql: """
                            INSERT OR IGNORE INTO ask_reply_meeting_input
                            SELECT ?, id, redaction_generation FROM meeting WHERE id=?
                            """, arguments: [replyID, itemID])
                }
                return isBound
            }
        }
    }

    /// Resolve a number only in the reply that owns it, rechecking source eligibility on each open.
    public func askRetrievalCitation(replyID: String, number: Int) async throws -> AskBoundRetrievalCitation? {
        let session = vaultExportSession
        let bound = try await read { db in try AskRetrievalBindings.citation(db, replyID: replyID, number: number) }
        return session == vaultExportSession ? bound : nil
    }

    /// The destination follows this binding while visible. Revocation clears the displayed source.
    public func observeAskCitedLocation(replyID: String, number: Int)
        throws -> AsyncThrowingStream<AskCitedLocation?, Error>
    {
        try observeLibrary { db in try AskRetrievalBindings.location(db, replyID: replyID, number: number) }
    }

    /// A web approval may be revoked after prompt packing. Keep all admitted dependencies when retrying locally.
    public func resetAskIndexedQuotes(replyID: String) async throws {
        try await exclusive {
            try await self.write { db in
                try AskStore.requireMeetingInputs(replyID, db)
                try db.execute(
                    sql: """
                        DELETE FROM ask_source WHERE reply_id=? AND number IN (
                          SELECT number FROM ask_retrieval_citation WHERE reply_id=?
                        ) AND EXISTS (SELECT 1 FROM ask_reply WHERE id=? AND state IN ('waiting','writing'))
                        """, arguments: [replyID, replyID, replyID])
                try AskRetrievalBindings.pruneUncited(db, replyID: replyID)
            }
        }
    }
}

enum AskRetrievalBindings {
    static func register(_ db: Database, replyID: String, sources: [AskSourceRecord], session: UUID) throws {
        for source in sources {
            guard let token = source.indexedCitation else { continue }
            guard source.number > 0, token.belongs(to: session), let passage = try token.resolve(in: db),
                passage.sourceID == source.itemID, passage.kind.rawValue == source.kind, passage.text == source.excerpt
            else { throw StoreError.conflict }
            try register(db, replyID: replyID, number: source.number, passage: passage)
        }
    }

    static func register(_ db: Database, replyID: String, number: Int, passage: RetrievalPassage) throws {
        let chunkID = passage.citation.indexedID
        let offsets = String(decoding: try JSONEncoder().encode(passage.anchors.map(\.indexOffset)), as: UTF8.self)
        let folders = try passage.citation.selectedFolders.map {
            String(decoding: try JSONEncoder().encode($0.sorted()), as: UTF8.self)
        }
        var source = passage.askSource(number: number)
        source.indexedCitation = nil
        if let existing = try Row.fetchOne(
            db,
            sql: "SELECT * FROM ask_retrieval_citation WHERE reply_id=? AND number=?", arguments: [replyID, number])
        {
            guard existing["chunk_id"] as Int64 == chunkID, existing["span_offsets"] as String == offsets,
                existing["folder_scope"] as String? == folders,
                try self.citation(db, replyID: replyID, number: number)?.source == source
            else { throw StoreError.conflict }
            return
        }
        try db.execute(
            sql: "INSERT OR IGNORE INTO ask_reply_retrieval_input VALUES (?,?)", arguments: [replyID, chunkID])
        try db.execute(
            sql: "INSERT INTO ask_retrieval_citation VALUES (?,?,?,?,?)",
            arguments: [replyID, number, chunkID, offsets, folders])
        try AskStore.insertSource(db, replyID: replyID, source)
    }

    static func citation(_ db: Database, replyID: String, number: Int) throws -> AskBoundRetrievalCitation? {
        guard
            let row = try Row.fetchOne(
                db,
                sql: """
                    SELECT s.*, c.id AS retrieval_chunk_id, c.revision AS retrieval_version, b.span_offsets,
                        CASE WHEN c.kind='note' AND c.valid_until IS NOT NULL THEN c.valid_from END AS earlier_date
                    FROM ask_retrieval_citation b
                    JOIN ask_source s ON s.reply_id=b.reply_id AND s.number=b.number
                    JOIN retrieval_chunk c ON c.id=b.chunk_id
                    LEFT JOIN note n ON n.id=c.note_id
                    LEFT JOIN note_version v ON v.id=c.revision AND v.note_id=n.id
                    LEFT JOIN meeting m ON m.id=c.meeting_id
                    WHERE b.reply_id=? AND b.number=? AND s.excerpt_removed=0
                      AND s.kind=c.kind AND s.item_id=c.source_id AND (
                        (v.id IS NOT NULL AND n.trashed_at IS NULL AND n.is_template=0 AND (
                            b.folder_scope IS NULL OR n.folder_id IN (
                              WITH RECURSIVE folder_scope(id) AS (
                                SELECT folder.id FROM folder JOIN json_each(b.folder_scope) item ON item.value=folder.id
                                UNION SELECT folder.id FROM folder JOIN folder_scope ON folder.parent_id=folder_scope.id
                              ) SELECT id FROM folder_scope
                            )
                        )) OR
                        (m.id IS NOT NULL AND m.state='done' AND m.trashed_at IS NULL
                         AND c.revision=CAST(m.retrieval_revision AS TEXT) AND c.generation=m.redaction_generation)
                      )
                    """, arguments: [replyID, number])
        else { return nil }
        let offsets: String = row["span_offsets"]
        let earlierDate: String? = row["earlier_date"]
        var source = AskStore.source(row)
        source.earlierVersionDate = earlierDate.flatMap(StoreTime.date(from:))
        return AskBoundRetrievalCitation(
            source: source, version: row["retrieval_version"],
            spanOffsets: try JSONDecoder().decode([Int].self, from: Data(offsets.utf8)),
            chunkID: row["retrieval_chunk_id"])
    }

    fileprivate static func location(_ db: Database, replyID: String, number: Int) throws -> AskCitedLocation? {
        guard let bound = try citation(db, replyID: replyID, number: number) else { return nil }
        switch bound.source.kind {
        case "note":
            guard let lower = bound.source.spanStart, let upper = bound.source.spanEnd, lower >= 0, lower < upper,
                let stamp = try String.fetchOne(
                    db, sql: "SELECT created_at FROM note_version WHERE id=? AND note_id=?",
                    arguments: [bound.version, bound.source.itemID]),
                let date = StoreTime.date(from: stamp)
            else { return nil }
            let text = try SectionManifest.body(db, versionID: bound.version)
            let range = lower..<upper
            guard upper <= text.utf16.count, let indices = Range(NSRange(range), in: text),
                String(text[indices]) == bound.source.excerpt
            else { return nil }
            return .note(title: bound.source.title, date: date, text: text, range: range)
        case "meeting":
            guard let offset = bound.spanOffsets.first,
                let segment = try String.fetchOne(
                    db,
                    sql: """
                        SELECT segment.id FROM retrieval_span span
                        JOIN transcript_block_part part ON part.block_id=span.block_id AND part.ordinal=0
                        JOIN transcript_segment segment ON segment.id=part.segment_id
                        WHERE span.chunk_id=? AND span.window_start=? AND segment.meeting_id=? AND segment.pass='final'
                        """, arguments: [bound.chunkID, offset, bound.source.itemID])
            else { return nil }
            return .meeting(id: bound.source.itemID, segmentID: segment)
        default: return nil
        }
    }

    static func checkedSources(_ db: Database, replyID: String, sources: [AskSourceRecord]) throws -> [AskSourceRecord]
    {
        let bound = try Int.fetchSet(
            db, sql: "SELECT number FROM ask_retrieval_citation WHERE reply_id=?", arguments: [replyID])
        return try sources.map { proposed in
            guard bound.contains(proposed.number) else {
                guard proposed.indexedCitation == nil else { throw StoreError.conflict }
                return try AskStore.checkedSource(db, proposed)
            }
            guard let verified = try citation(db, replyID: replyID, number: proposed.number)?.source,
                verified.itemID == proposed.itemID, verified.kind == proposed.kind
            else { throw StoreError.conflict }
            return verified
        }
    }

    static func pruneUncited(_ db: Database, replyID: String) throws {
        try db.execute(
            sql: """
                DELETE FROM ask_retrieval_citation WHERE reply_id=? AND number NOT IN (
                  SELECT number FROM ask_source WHERE reply_id=?
                )
                """, arguments: [replyID, replyID])
    }

    static func copyInputs(_ db: Database, from original: String, to copy: String) throws {
        try db.execute(
            sql: """
                INSERT OR IGNORE INTO ask_reply_retrieval_input
                SELECT ?,chunk_id FROM ask_reply_retrieval_input WHERE reply_id=?
                """, arguments: [copy, original])
    }

    static func copyCitations(_ db: Database, from original: String, to copy: String) throws {
        try db.execute(
            sql: """
                INSERT INTO ask_retrieval_citation
                SELECT ?,number,chunk_id,span_offsets,folder_scope FROM ask_retrieval_citation WHERE reply_id=?
                """, arguments: [copy, original])
    }
}
