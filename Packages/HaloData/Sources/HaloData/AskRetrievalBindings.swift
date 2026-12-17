import Foundation
import GRDB

struct AskBoundRetrievalCitation: Sendable {
    let source: AskSourceRecord
    let version: String
    let spanOffsets: [Int]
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

    /// Resolve a number only in the reply that owns it, rechecking source eligibility on each open.
    func askRetrievalCitation(replyID: String, number: Int) async throws -> AskBoundRetrievalCitation? {
        let session = vaultExportSession
        let bound = try await read { db in try AskRetrievalBindings.citation(db, replyID: replyID, number: number) }
        return session == vaultExportSession ? bound : nil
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
                    SELECT s.*, c.revision AS retrieval_version, b.span_offsets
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
        return AskBoundRetrievalCitation(
            source: AskStore.source(row), version: row["retrieval_version"],
            spanOffsets: try JSONDecoder().decode([Int].self, from: Data(offsets.utf8)))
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
