import Foundation
import GRDB
import Testing

@testable import HaloData

/// The rules `v44-agent-memory` enforces by itself (add-agent-memory D1): one accepted and one refused case for each
/// check, index and trigger.
@Suite struct MemorySchemaTests {
    @Test func aFilledLibraryUpgradesOnceAndKeepsItsChats() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let old = LocalStore(root: fixture.root, keys: fixture.keys, migrationTarget: "v43-learned-sources")
        try await old.open()
        try await old.write { db in
            try db.execute(
                sql: """
                    INSERT INTO ask_conversation (id, title, created_at, updated_at) VALUES ('c', 'Harbor', 't', 't');
                    INSERT INTO ask_turn VALUES ('t', 'c', NULL, 't');
                    INSERT INTO ask_version (id, turn_id, ordinal, text, sent_at, look_in, selected)
                      VALUES ('v', 't', 1, 'Who leads Harbor?', 't', '{}', 1);
                    INSERT INTO ask_reply (id, version_id, text, state, started_at)
                      VALUES ('r', 'v', 'Jon', 'done', 't')
                    """)
        }
        await old.close()
        for _ in 0..<2 {
            let store = fixture.store()
            try await store.open()
            #expect(try await store.migrationIdentifiers().last == "v44-agent-memory")
            try await store.withDatabase { db in
                for table in ["memory", "memory_source", "ask_reply_memory", "agent_input_span"] {
                    #expect(try Int.fetchOne(db, sql: "SELECT count(*) FROM \(table)") == 0)
                }
                #expect(try String.fetchOne(db, sql: "SELECT text FROM ask_version WHERE copied_from IS NULL") != nil)
                #expect(try String.fetchOne(db, sql: "SELECT text FROM ask_reply WHERE erased_for IS NULL") == "Jon")
                let broken = try Row.fetchAll(db, sql: "PRAGMA foreign_key_check")
                #expect(broken.isEmpty)
            }
            await store.close()
        }
    }

    @Test func memoryRowsKeepTheirChecks() async throws {
        try await withSchema { db in
            #expect(db.takes(memory("a")))
            #expect(!db.takes(memory("b", kind: "instruction")))
            #expect(!db.takes(memory("b", words: "")))
            #expect(db.takes(memory("b", words: String(repeating: "x", count: 280))))
            #expect(!db.takes(memory("c", words: String(repeating: "x", count: 281))))
            #expect(!db.takes(memory("c", made: "guessed")))
            #expect(!db.takes(memory("c", taint: "unknown")))
            #expect(!db.takes(memory("c", fromPrecision: "week")))
            #expect(!db.takes(memory("c", to: "2026-12-01")), "an end has a precision")
            #expect(!db.takes(memory("c", to: "2026-12-01", toPrecision: "week")))
            #expect(
                !db.takes(memory("c", from: "2026-11-01", fromPrecision: "day", to: "2026-10-01", toPrecision: "month"))
            )
            #expect(
                db.takes(memory("c", from: "2026-11-01", fromPrecision: "month", to: "2026-01-01", toPrecision: "year"))
            )
            #expect(!db.takes(memory("d", kind: "preference", made: "taken")))
            #expect(!db.takes(memory("d", kind: "preference", taint: "mixed")))
            #expect(db.takes(memory("d", kind: "preference", made: "typed")))
        }
    }

    @Test func aVersionIsNeverEditedAndOnlyOneIsOpen() async throws {
        try await withSchema { db in
            #expect(db.takes(memory("a1", of: "a")))
            #expect(!db.takes(memory("a2", of: "a")), "one open version")
            for column in ["words", "memory_id", "recorded_at", "valid_from"] {
                #expect(!db.takes("UPDATE memory SET \(column) = 'x' WHERE id = 'a1'"), "\(column)")
            }
            #expect(!db.takes("UPDATE memory SET erasing = 'later' WHERE id = 'a1'"))
            #expect(db.takes("UPDATE memory SET erasing = 'memory and dictation' WHERE id = 'a1'"))
            #expect(!db.takes("UPDATE memory SET erasing = NULL WHERE id = 'a1'"), "Forget cannot be called off")
            #expect(db.takes("UPDATE memory SET expired_at = 't' WHERE id = 'a1'"))
            #expect(!db.takes("UPDATE memory SET expired_at = NULL WHERE id = 'a1'"))
            #expect(db.takes(memory("a2", of: "a", to: "2026-12-01", toPrecision: "day")))
            #expect(db.takes(memory("a3", of: "a")))
        }
    }

    @Test func aMemoryNeverGainsTrust() async throws {
        try await withSchema { db in
            #expect(db.takes(memory("a1", of: "a")))
            #expect(db.takes("UPDATE memory SET expired_at = 't'"))
            #expect(db.takes(memory("a2", of: "a", made: "taken", taint: "third-party")))
            #expect(db.takes("UPDATE memory SET expired_at = 't' WHERE id = 'a2'"))
            #expect(!db.takes(memory("a3", of: "a")))
            #expect(!db.takes(memory("a3", of: "a", made: "taken", taint: "mixed")))
            #expect(db.takes(memory("a3", of: "a", made: "taken", taint: "third-party")))
        }
    }

    @Test func aSourceIsAtLeastAsTrustedAsItsMemory() async throws {
        try await withSchema { db in
            #expect(db.takes(memory("told")))
            #expect(!db.takes(source("told", 0, "meeting", "m", taint: "mixed")))
            #expect(db.takes(source("told", 0, "dictation", "d")))
            #expect(!db.takes(source("told", 1, "web", "w")))
            #expect(!db.takes(source("told", 1, "note", nil)), "an item has an id")
            #expect(!db.takes(source("told", 1, "kept", "k")), "Keep has none")
            #expect(!db.takes(source("told", -1, "kept", nil)))
            #expect(db.takes(memory("call", made: "taken", taint: "mixed")))
            #expect(db.takes(source("call", 0, "meeting", "m", range: 1..<2, taint: "mixed")))
            #expect(!db.takes("UPDATE memory_source SET taint = 'first-party' WHERE version_id = 'call'"))
            #expect(!db.takes("UPDATE memory_source SET source_id = 'n' WHERE version_id = 'call'"))
            #expect(!db.takes("UPDATE memory_source SET start_utf16 = 0 WHERE version_id = 'call'"))
            #expect(
                db.takes(
                    "UPDATE memory_source SET start_utf16 = NULL, end_utf16 = NULL, revision = NULL"
                        + " WHERE version_id = 'call'"))
            #expect(db.takes(source("call", 1, "kept", nil, taint: "mixed")))
            #expect(db.takes("DELETE FROM memory WHERE id = 'call'"))
            let left = try Int.fetchOne(db, sql: "SELECT count(*) FROM memory_source WHERE version_id = 'call'")
            #expect(left == 0)
        }
    }

    @Test func aPreferenceNeedsTheOwnersOwnMarkedWords() async throws {
        try await withSchema { db in
            for id in ["own", "out", "none", "half"] { try message(db, id) }
            #expect(db.takes(mark("own", 0, 0..<9)))
            #expect(db.takes(mark("own", 1, 9..<20, "dictated")))
            #expect(db.takes(mark("out", 0, 0..<20, "outside", "third-party")))
            #expect(db.takes(mark("half", 0, 0..<9)))
            #expect(db.takes(mark("half", 1, 9..<20, "outside", "third-party")))
            #expect(db.takes(memory("p", kind: "preference")))
            let whole = 0..<20
            #expect(!db.takes(source("p", 0, "ask", "out", range: whole)))
            #expect(!db.takes(source("p", 0, "ask", "none", range: whole)), "unmarked is unknown")
            #expect(!db.takes(source("p", 0, "ask", "half", range: whole)))
            #expect(!db.takes(source("p", 0, "ask", "own", range: 0..<25)), "past the marks")
            #expect(!db.takes(source("p", 0, "ask", "own", range: 5..<5)))
            #expect(!db.takes(source("p", 0, "ask", "own")), "no range")
            #expect(!db.takes(source("p", 0, "ask", "out", range: whole, taint: "third-party")))
            #expect(!db.takes(source("p", 0, "note", "n")))
            #expect(!db.takes(source("p", 0, "kept", nil)))
            #expect(db.takes(source("p", 0, "ask", "own", range: whole)))
            #expect(db.takes(source("p", 1, "ask", "half", range: 0..<9)))
            #expect(db.takes(source("p", 2, "typed", nil)))
            #expect(db.takes(source("p", 3, "dictation", "d")))
        }
    }

    @Test func marksAreWrittenOnceBeforeTheReply() async throws {
        try await withSchema { db in
            for id in ["a", "b"] { try message(db, id) }
            #expect(db.takes(mark("a", 0, 0..<9)))
            #expect(!db.takes(mark("a", 1, 5..<12)), "overlap")
            #expect(!db.takes("INSERT OR REPLACE" + mark("a", 0, 30..<40).dropFirst("INSERT".count)))
            #expect(!db.takes(mark("a", 1, 9..<9)))
            #expect(!db.takes(mark("a", 1, -1..<3)))
            #expect(!db.takes(mark("a", 1, 9..<12, "typed", "third-party")))
            #expect(!db.takes(mark("a", 1, 9..<12, "yanked", "third-party")))
            #expect(!db.takes("UPDATE agent_input_span SET end_utf16 = 8"))
            #expect(!db.takes("DELETE FROM agent_input_span"))
            #expect(!db.takes("UPDATE ask_version SET text = 'x' WHERE id = 'a'"), "a sent message is fixed")
            try db.execute(
                sql: "INSERT INTO ask_reply (id, version_id, state, started_at) VALUES ('r', 'b', 'done', 't')")
            #expect(!db.takes(mark("b", 0, 0..<5)), "none after the reply")
        }
    }

    @Test func aForgottenMessageLeavesTheIndexAndItsMarks() async throws {
        try await withSchema { db in
            try message(db, "a", text: "remember zebra words")
            #expect(db.takes(mark("a", 0, 0..<20)))
            let hits = "SELECT count(*) FROM ask_fts WHERE ask_fts MATCH 'zebra'"
            #expect(try Int.fetchOne(db, sql: hits) == 1)
            #expect(db.takes("UPDATE ask_version SET text = '[forgotten]' WHERE id = 'a'"))
            #expect(db.takes("DELETE FROM agent_input_span WHERE version_id = 'a'"))
            #expect(try Int.fetchOne(db, sql: hits) == 0)
        }
    }

    @Test func aDeletedChatTakesItsMarksAndReplyLinks() async throws {
        try await withSchema { db in
            try message(db, "a")
            #expect(db.takes(mark("a", 0, 0..<20)))
            #expect(db.takes(memory("m")))
            #expect(!db.takes("INSERT INTO ask_reply_memory VALUES ('r', 'm')"), "no such reply")
            try db.execute(
                sql: "INSERT INTO ask_reply (id, version_id, state, started_at) VALUES ('r', 'a', 'done', 't')")
            #expect(!db.takes("INSERT INTO ask_reply_memory VALUES ('r', 'x')"), "no such memory")
            #expect(db.takes("INSERT INTO ask_reply_memory VALUES ('r', 'm')"))
            #expect(!db.takes("UPDATE ask_reply SET erased_for = 'space'"))
            #expect(db.takes("UPDATE ask_reply SET erased_for = 'memory'"))
            #expect(db.takes("DELETE FROM ask_conversation"))
            for table in ["agent_input_span", "ask_reply_memory"] {
                #expect(try Int.fetchOne(db, sql: "SELECT count(*) FROM \(table)") == 0)
            }
            #expect(try Int.fetchOne(db, sql: "SELECT count(*) FROM memory") == 1)
        }
    }
}

private func withSchema(_ body: @escaping @Sendable (Database) throws -> Void) async throws {
    try await withAskStore { store, _ in try await store.write { db in try body(db) } }
}

extension Database {
    /// Whether a rule of the schema accepts the statement. A refused one leaves nothing behind.
    fileprivate func takes(_ sql: String) -> Bool {
        do {
            try execute(sql: sql)
            return true
        } catch {
            #expect((error as? DatabaseError)?.resultCode == .SQLITE_CONSTRAINT, "\(error)")
            return false
        }
    }
}

private func quoted(_ text: String?) -> String { text.map { "'\($0)'" } ?? "NULL" }

private func memory(
    _ id: String, of memoryID: String? = nil, kind: String = "fact", words: String = "w", made: String = "told",
    taint: String = "first-party", from: String = "2026-11-12", fromPrecision: String = "by", to: String? = nil,
    toPrecision: String? = nil
) -> String {
    """
    INSERT INTO memory VALUES ('\(id)', '\(memoryID ?? id)', '\(kind)', '\(words)', '\(made)', '\(taint)', '\(from)',
      '\(fromPrecision)', 'UTC', \(quoted(to)), \(quoted(toPrecision)), \(quoted(to == nil ? nil : "UTC")), 't', NULL,
      NULL)
    """
}

private func source(
    _ version: String, _ ordinal: Int, _ kind: String, _ id: String?, range: Range<Int>? = nil,
    taint: String = "first-party"
) -> String {
    """
    INSERT INTO memory_source VALUES ('\(version)', \(ordinal), '\(kind)', \(quoted(id)), NULL, NULL,
      \(range.map { "\($0.lowerBound)" } ?? "NULL"), \(range.map { "\($0.upperBound)" } ?? "NULL"), 't', '\(taint)')
    """
}

private func mark(
    _ version: String, _ ordinal: Int, _ range: Range<Int>, _ origin: String = "typed", _ taint: String = "first-party"
) -> String {
    """
    INSERT INTO agent_input_span VALUES ('\(version)', \(ordinal), \(range.lowerBound), \(range.upperBound),
      '\(origin)', '\(taint)', NULL, NULL, NULL)
    """
}

private func message(_ db: Database, _ id: String, text: String = "remember these words") throws {
    try db.execute(
        sql: "INSERT OR IGNORE INTO ask_conversation (id, title, created_at, updated_at) VALUES ('c', 'T', 't', 't')")
    try db.execute(sql: "INSERT INTO ask_turn VALUES (?, 'c', NULL, 't')", arguments: ["t-\(id)"])
    try db.execute(
        sql: """
            INSERT INTO ask_version (id, turn_id, ordinal, text, sent_at, look_in, selected)
            VALUES (?, ?, 1, ?, 't', '{}', 1)
            """, arguments: [id, "t-\(id)", text])
}
