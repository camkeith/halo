import Foundation
import GRDB
import HaloCore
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
            #expect(try await store.migrationIdentifiers().contains("v44-agent-memory"))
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

    /// Chats branched before v44 get the link that a branch writes today, when the words, the times and the order prove
    /// it. Everything else stays apart, and Forget names it.
    @Test func branchesFromBeforeTheUpgradeFindTheirOriginal() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let old = LocalStore(root: fixture.root, keys: fixture.keys, migrationTarget: "v43-learned-sources")
        try await old.open()
        let ask = "Please note that Jon runs the Harbor project"
        try await old.write { db in
            // A question, the request, which was edited once, and one more. Renamed later.
            try chat(db, "first", title: "Plans", at: 0)
            try message(db, "a1", in: "first", after: nil, "Who leads what?", at: 0)
            try message(db, "a2", in: "first", after: "a1", "Please note that Jon runs", at: 1, selected: false)
            try message(db, "a2-edited", in: "first", after: "a1", ask, at: 2, editOf: "a2")
            try message(db, "a3", in: "first", after: "a2-edited", "Thanks", at: 3)
            // A branch through the edited request, which then went on in its own way and edited a copied message.
            try chat(db, "branch", title: "Who leads what?", at: 10)
            try message(db, "b1", in: "branch", after: nil, "Who leads what?", at: 0)
            try message(db, "b2", in: "branch", after: "b1", ask, at: 2)
            try message(db, "b3", in: "branch", after: "b2", "And who leads Pier?", at: 11)
            try message(db, "b2-edited", in: "branch", after: "b1", ask, at: 12, editOf: "b2")
            // A branch of that branch.
            try chat(db, "second", title: "Renamed too", at: 20)
            try message(db, "c1", in: "second", after: nil, "Who leads what?", at: 0)
            try message(db, "c2", in: "second", after: "c1", ask, at: 2)
            try message(db, "c3", in: "second", after: "c2", "And who leads Pier?", at: 11)
            // The same words and no copy: asked at another time, in the same second as another chat, and after another
            // first message.
            try chat(db, "later", title: "Later", at: 30)
            try message(db, "d1", in: "later", after: nil, ask, at: 30)
            try chat(db, "same second", title: "Twin", at: 30)
            try message(db, "e1", in: "same second", after: nil, ask, at: 30)
            try chat(db, "other start", title: "Other", at: 40)
            try message(db, "f1", in: "other start", after: nil, "Hello", at: 0)
            try message(db, "f2", in: "other start", after: "f1", ask, at: 2)
        }
        await old.close()

        let store = fixture.store()
        try await store.open()
        let links = try await store.withDatabase { db in
            Dictionary(
                uniqueKeysWithValues: try Row.fetchAll(
                    db, sql: "SELECT id, copied_from FROM ask_version WHERE copied_from IS NOT NULL"
                ).map { ($0["id"] as String, $0["copied_from"] as String) })
        }
        #expect(links == ["b1": "a1", "b2": "a2-edited", "c1": "a1", "c2": "a2-edited", "c3": "b3"])

        // The card changed the words, so only the message's own text finds the ones that are not linked.
        let words = "Jon leads Harbor"
        let id = try await store.save(
            words, from: .asked(versionID: "c2", range: 0..<ask.utf16.count, edited: typed(words)))
        let question = try await store.memoryForgetQuestion(id: id)
        #expect(Set(question.alsoIn.map(\.id)) == ["d1", "e1", "f2"] && question.alsoIn.allSatisfy { $0.kind == .ask })
        try await store.forget(id)
        for copy in ["a2", "a2-edited", "b2", "b2-edited", "c2"] {
            #expect(try await store.messageText(copy) == "[forgotten]", "\(copy)")
        }
        for other in ["d1", "e1", "f2"] { #expect(try await store.messageText(other) == ask, "\(other)") }
        #expect(try await store.messageText("a3") == "Thanks")
        await store.close()
    }

    /// Two chats that start alike in the same second, and a branch of one of them: a wrong link would erase words from a
    /// chat that has nothing to do with the memory (second look s04).
    @Test func aBranchWithTwoPossibleOriginalsIsNotLinked() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let old = LocalStore(root: fixture.root, keys: fixture.keys, migrationTarget: "v43-learned-sources")
        try await old.open()
        let ask = "Remember that Jon leads Harbor"
        try await old.write { db in
            for (name, next) in [("a", "Thanks"), ("b", "And Pier?")] {
                try chat(db, name, title: name, at: 0)
                try message(db, "\(name)1", in: name, after: nil, ask, at: 0)
                try message(db, "\(name)2", in: name, after: "\(name)1", next, at: 1)
            }
            // A branch of the second, and a branch of that one.
            for (name, time) in [("c", 9), ("d", 20)] {
                try chat(db, name, title: name, at: time)
                try message(db, "\(name)1", in: name, after: nil, ask, at: 0)
                try message(db, "\(name)2", in: name, after: "\(name)1", "And Pier?", at: 1)
            }
        }
        await old.close()
        let store = fixture.store()
        try await store.open()
        let linked = try await store.withDatabase {
            try Int.fetchOne($0, sql: "SELECT count(*) FROM ask_version WHERE copied_from IS NOT NULL")
        }
        #expect(linked == 0)
        let words = "Jon leads Harbor"
        let id = try await store.save(
            words, from: .asked(versionID: "b1", range: 0..<ask.utf16.count, edited: typed(words)))
        #expect(Set(try await store.memoryForgetQuestion(id: id).alsoIn.map(\.id)) == ["a1", "c1", "d1"])
        try await store.forget(id)
        #expect(try await store.messageText("b1") == "[forgotten]")
        for other in ["a1", "c1", "d1"] { #expect(try await store.messageText(other) == ask, "\(other)") }
        await store.close()
    }

    /// What the upgrade finds is what a branch records today.
    @Test func theUpgradeFindsTheLinksThatABranchWrites() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let start = askEpoch.addingTimeInterval(0.987)
        var last = try await store.ask(toRemember: "Jon leads Harbor", at: start).version
        for number in 1...3 {
            let next = AskVersion(
                turnID: UUID().uuidString, ordinal: 1, text: "Again", sentAt: start.addingTimeInterval(Double(number)),
                lookIn: askScope())
            try await store.appendTurn(
                conversationID: try await store.chat(of: last), parentVersionID: last.id, version: next,
                attachments: [])
            let chat = try await store.branchConversation(
                throughVersionID: next.id, at: start.addingTimeInterval(Double(10 * number)))
            last = try #require(try await store.conversation(id: chat)?.selectedPath().last)
        }
        func links() async throws -> [String: String] {
            try await store.withDatabase {
                Dictionary(
                    uniqueKeysWithValues: try Row.fetchAll(
                        $0, sql: "SELECT id, copied_from FROM ask_version WHERE copied_from IS NOT NULL"
                    ).map { ($0["id"], $0["copied_from"]) })
            }
        }
        let written = try await links()
        let sql = try LocalStore.migrationSQL(name: "v44-agent-memory")
        let from = try #require(sql.range(of: "WITH RECURSIVE start"))
        let to = try #require(sql.range(of: ";", range: from.upperBound..<sql.endIndex))
        try await store.write { db in
            try db.execute(sql: "UPDATE ask_version SET copied_from = NULL")
            try db.execute(sql: String(sql[from.lowerBound..<to.upperBound]))
        }
        #expect(try await links() == written)
        #expect(written.count == 2 + 3 + 4)
        await store.close()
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
      '\(fromPrecision)', 'UTC', \(quoted(to)), \(quoted(toPrecision)), \(quoted(to == nil ? nil : "UTC")), 't', NULL, 0)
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

// MARK: A library from before v44

private func stamp(_ second: Int) -> String { StoreTime.string(from: askEpoch.addingTimeInterval(Double(second))) }

private func chat(_ db: Database, _ id: String, title: String, at second: Int) throws {
    try db.execute(
        sql: "INSERT INTO ask_conversation (id, title, created_at, updated_at) VALUES (?, ?, ?, ?)",
        arguments: [id, title, stamp(second), stamp(second)])
}

/// A message as the app stored it. `editOf` puts it in that message's turn, in its place.
private func message(
    _ db: Database, _ id: String, in chat: String, after parent: String?, _ text: String, at second: Int,
    selected: Bool = true, editOf first: String? = nil
) throws {
    let turn = "turn \(first ?? id)"
    if first == nil {
        try db.execute(
            sql: "INSERT INTO ask_turn (id, conversation_id, parent_version_id, created_at) VALUES (?, ?, ?, ?)",
            arguments: [turn, chat, parent, stamp(second)])
    } else {
        try db.execute(sql: "UPDATE ask_version SET selected = 0 WHERE turn_id = ?", arguments: [turn])
    }
    let scope = String(decoding: try JSONEncoder().encode(askScope()), as: UTF8.self)
    try db.execute(
        sql: """
            INSERT INTO ask_version (id, turn_id, ordinal, text, sent_at, look_in, selected)
            SELECT ?, ?, count(*) + 1, ?, ?, ?, ? FROM ask_version WHERE turn_id = ?
            """, arguments: [id, turn, text, stamp(second), scope, selected, turn])
}
