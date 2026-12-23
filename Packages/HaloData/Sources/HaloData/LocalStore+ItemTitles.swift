import Foundation
import GRDB
import HaloCore

/// One item that has no title yet, as the titler reads it (add-notes-ai D15). Carries the words to give the model,
/// never a log line: the coordinator logs counts and codes only.
public struct ItemNeedingTitle: Equatable, Sendable, Identifiable {
    public var kind: ItemTitleKind
    public var itemID: String
    public var createdAt: Date
    /// The item's own words, as its row shows them.
    public var source: String

    public var id: String { "\(kind.rawValue)/\(itemID)" }

    public init(kind: ItemTitleKind, itemID: String, createdAt: Date, source: String) {
        self.kind = kind
        self.itemID = itemID
        self.createdAt = createdAt
        self.source = source
    }
}

/// The stored short titles (add-notes-ai D12, D15, D19, D20). A title is display only: `writtenTitle` is returned
/// beside the item's stored title and never in place of it, so Ask, the graph, exports and the vault keep reading the
/// item's own fields.
///
/// Only dictations are titled in this change. Meetings and chats keep their own words until their track ships; their
/// kinds exist in the table so no second migration is needed for them.
extension LocalStore {
    /// Items with no title row yet, newest first, from `since` on. A removed or refused row (a row with no title)
    /// leaves its item out, so a title is never asked for twice.
    public func itemsNeedingTitles(since: Date, limit: Int) async throws -> [ItemNeedingTitle] {
        let shown = LibrarySearch.copyTextSQL("dictation")
        let sql = """
            SELECT id, created_at, created_at_fraction, \(shown) AS source
            FROM dictation
            WHERE state = 'done' AND trashed_at IS NULL AND created_at >= ?
              AND length(trim(\(shown), \(LibrarySearch.spacesAndLines))) > ?
              AND NOT EXISTS (
                SELECT 1 FROM item_title WHERE kind = 'dictation' AND item_id = dictation.id
              )
            ORDER BY created_at DESC, created_at_fraction DESC, id DESC
            LIMIT ?
            """
        return try await exclusive {
            try await self.read { db in
                try Row.fetchAll(
                    db, sql: sql,
                    arguments: [StoreTime.string(from: since), ItemTitler.shortestSource, limit]
                ).map { row in
                    ItemNeedingTitle(
                        kind: .dictation, itemID: row["id"], createdAt: try Self.dictationStartDate(row),
                        source: row["source"])
                }
            }
        }
    }

    /// The words to give the model, or nil when the item is gone, is in Trash or is no longer worth a title.
    public func titleSource(kind: ItemTitleKind, id: String) async throws -> String? {
        try await exclusive {
            try await self.read { db in try Self.titleSource(db, kind: kind, id: id) }
        }
    }

    /// Writes one title, or a refusal as a null title. Nothing is written when the item's words changed under the
    /// request, when the item went to Trash or when a row already stands (a person's Remove, or a second pass).
    /// Returns whether a row was written.
    @discardableResult
    public func saveItemTitle(
        _ title: String?, for item: ItemTitleKind, id: String, source: String, model: String?, at time: Date
    ) async throws -> Bool {
        try await exclusive {
            try await self.write { db in
                guard try Self.titleSource(db, kind: item, id: id) == source else { return false }
                guard
                    try Bool.fetchOne(
                        db, sql: "SELECT EXISTS (SELECT 1 FROM item_title WHERE kind = ? AND item_id = ?)",
                        arguments: [item.rawValue, id]) == false
                else { return false }
                try db.execute(
                    sql: """
                        INSERT INTO item_title (kind, item_id, title, removed, model_id, created_at)
                        VALUES (?, ?, ?, 0, ?, ?)
                        """,
                    arguments: [item.rawValue, id, title, model, StoreTime.string(from: time)])
                return true
            }
        }
    }

    /// Remove Halo's Title. Returns the title it took away, for Undo, or nil when there was none to remove. The row
    /// stays with `removed = 1`, so Halo writes no second title for this item.
    public func removeItemTitle(kind: ItemTitleKind, id: String) async throws -> String? {
        try await exclusive {
            try await self.write { db in
                guard
                    let title = try String.fetchOne(
                        db, sql: "SELECT title FROM item_title WHERE kind = ? AND item_id = ? AND removed = 0",
                        arguments: [kind.rawValue, id])
                else { return nil }
                try db.execute(
                    sql: "UPDATE item_title SET title = NULL, removed = 1 WHERE kind = ? AND item_id = ?",
                    arguments: [kind.rawValue, id])
                return title
            }
        }
    }

    /// Undo of a removal. The title comes back only while the item still holds the words it was written from; after a
    /// redaction, a retry or a correction the row only stops a new title. Returns whether the title came back.
    @discardableResult
    public func restoreItemTitle(_ title: String, for kind: ItemTitleKind, id: String, source: String) async throws
        -> Bool
    {
        try await exclusive {
            try await self.write { db in
                guard
                    try Bool.fetchOne(
                        db, sql: "SELECT EXISTS (SELECT 1 FROM item_title WHERE kind = ? AND item_id = ?)",
                        arguments: [kind.rawValue, id]) == true
                else { return false }
                guard try Self.titleSource(db, kind: kind, id: id) == source else {
                    try db.execute(
                        sql: "UPDATE item_title SET title = NULL, removed = 0 WHERE kind = ? AND item_id = ?",
                        arguments: [kind.rawValue, id])
                    return false
                }
                try db.execute(
                    sql: "UPDATE item_title SET title = ?, removed = 0 WHERE kind = ? AND item_id = ?",
                    arguments: [title, kind.rawValue, id])
                return true
            }
        }
    }

    /// Write short titles was turned off (D19): every title Halo wrote goes, so lists show the items' own words at
    /// once. A removed row stays, so turning the setting on again writes no title for an item whose title a person
    /// took away.
    @discardableResult
    public func deleteWrittenTitles() async throws -> Int {
        try await exclusive {
            try await self.write { db in
                try db.execute(sql: "DELETE FROM item_title WHERE removed = 0")
                return db.changesCount
            }
        }
    }

    /// The titles of these items, for the rows that show them. Items without one are absent.
    public func writtenTitles(kind: ItemTitleKind, ids: [String]) async throws -> [String: String] {
        guard !ids.isEmpty else { return [:] }
        return try await exclusive {
            try await self.read { db in
                var titles: [String: String] = [:]
                for chunk in stride(from: 0, to: ids.count, by: 400).map({
                    Array(ids[$0..<min($0 + 400, ids.count)])
                }) {
                    let holes = Array(repeating: "?", count: chunk.count).joined(separator: ",")
                    let rows = try Row.fetchAll(
                        db,
                        sql: """
                            SELECT item_id, title FROM item_title
                            WHERE kind = ? AND removed = 0 AND title IS NOT NULL AND item_id IN (\(holes))
                            """,
                        arguments: StatementArguments([kind.rawValue] + chunk))
                    for row in rows { titles[row["item_id"]] = row["title"] }
                }
                return titles
            }
        }
    }

    /// Tests and Undo: the stored row as it stands.
    public func itemTitleRecord(kind: ItemTitleKind, id: String) async throws -> ItemTitleRecord? {
        try await exclusive {
            try await self.read { db in
                guard
                    let row = try Row.fetchOne(
                        db, sql: "SELECT * FROM item_title WHERE kind = ? AND item_id = ?",
                        arguments: [kind.rawValue, id])
                else { return nil }
                let removed: Int = row["removed"]
                let created: String = row["created_at"]
                return ItemTitleRecord(
                    kind: kind, itemID: row["item_id"], title: row["title"], removed: removed == 1,
                    modelID: row["model_id"], createdAt: StoreTime.date(from: created) ?? .distantPast)
            }
        }
    }

    /// The words of one item, as its row shows them; nil when it is gone, in Trash or not transcribed. Only a
    /// dictation has a source today.
    private static func titleSource(_ db: Database, kind: ItemTitleKind, id: String) throws -> String? {
        guard kind == .dictation else { return nil }
        let shown = LibrarySearch.copyTextSQL("dictation")
        return try String.fetchOne(
            db,
            sql: """
                SELECT \(shown) FROM dictation
                WHERE id = ? AND state = 'done' AND trashed_at IS NULL
                """,
            arguments: [id])
    }
}
