import Foundation
import GRDB
import HaloCore

/// Erases memory versions with every copy of their words that Halo made (add-agent-memory D6). Runs inside the caller's
/// transaction; the caller truncates the log after it.
enum MemoryEraser {
    static let forgotten = "[forgotten]"

    /// What every erasure notes a change to, so one observation hears of all of them (`observeErasedWords`).
    static var erasedWords: Table<Row> { Table("meeting_purge_pending") }

    struct Plan {
        var versions: [String]
        var words: [String]
        /// The messages that asked to remember it: every version of them, in every copied chat.
        var requests: [String] = []
        /// The dictations that spoke those messages.
        var dictations: [String] = []
        /// Every reply to clear.
        fileprivate var replies: [String] = []
        /// The chats that hold a request or a cleared reply.
        var chats: [String] = []
    }

    static func list(_ ids: [String]) throws -> String {
        String(decoding: try JSONEncoder().encode(ids), as: UTF8.self)
    }

    /// A fact can have shaped every answer that read it and every answer after that one. A wish about style cannot, so
    /// only the answers that repeat it go, and those still being written, which can repeat it at their end.
    ///
    /// `message` instead of versions is a sent message that Halo refused to remember, with its copies. An edit or a retry
    /// of it goes too, unless a memory came from it.
    static func plan(_ db: Database, versions: [String], message: String? = nil) throws -> Plan {
        let ids = try list(versions)
        let rows = try Row.fetchAll(
            db, sql: "SELECT kind, words FROM memory WHERE id IN (SELECT value FROM json_each(?))", arguments: [ids])
        var plan = Plan(versions: versions, words: Array(Set(rows.map { $0["words"] as String })))
        plan.requests = try String.fetchAll(
            db,
            sql: """
                WITH RECURSIVE root(id) AS (
                  SELECT COALESCE((SELECT copied_from FROM ask_version WHERE id = source_id), source_id)
                  FROM memory_source WHERE kind = 'ask' AND version_id IN (SELECT value FROM json_each(?1))
                  UNION SELECT COALESCE(copied_from, id) FROM ask_version WHERE id = ?2
                  UNION
                  SELECT COALESCE(sibling.copied_from, sibling.id) FROM root
                  JOIN ask_version ON ask_version.id = root.id OR ask_version.copied_from = root.id
                  JOIN ask_version AS sibling ON sibling.turn_id = ask_version.turn_id
                )
                SELECT id FROM ask_version
                WHERE (id IN (SELECT id FROM root) OR copied_from IN (SELECT id FROM root))
                  AND (?2 IS NULL OR NOT EXISTS (
                    SELECT 1 FROM memory_source WHERE kind = 'ask' AND source_id = ask_version.id))
                """, arguments: [ids, message])
        let requests = try list(plan.requests)
        plan.dictations = try String.fetchAll(
            db,
            sql: """
                SELECT source_id FROM memory_source JOIN memory ON memory.id = version_id
                WHERE memory_source.kind = 'dictation' AND made != 'taken' AND version_id IN (SELECT value FROM json_each(?))
                UNION
                SELECT source_id FROM agent_input_span
                WHERE source_kind = 'dictation' AND version_id IN (SELECT value FROM json_each(?))
                """, arguments: [ids, requests])
        let citing = try quoting(db, plan).map(\.reply)
        var replies = try repeating(db, plan.words).union(citing)
        if message != nil || rows.contains(where: { $0["kind"] == MemoryKind.fact.rawValue }) {
            replies.formUnion(
                try String.fetchAll(
                    db,
                    sql: """
                        WITH RECURSIVE after(id) AS (
                          SELECT ask_reply.version_id FROM ask_reply_memory JOIN ask_reply ON ask_reply.id = reply_id
                          WHERE ask_reply_memory.version_id IN (SELECT value FROM json_each(?))
                          UNION SELECT value FROM json_each(?)
                          UNION SELECT version_id FROM ask_reply WHERE id IN (SELECT value FROM json_each(?))
                          UNION
                          SELECT ask_version.id FROM after JOIN ask_turn ON ask_turn.parent_version_id = after.id
                          JOIN ask_version ON ask_version.turn_id = ask_turn.id
                        )
                        SELECT id FROM ask_reply WHERE version_id IN (SELECT id FROM after)
                        """, arguments: [ids, requests, try list(citing)]))
        }
        replies.formUnion(
            try String.fetchAll(
                db,
                sql: """
                    SELECT id FROM ask_reply JOIN ask_reply_memory ON reply_id = ask_reply.id
                    WHERE state IN ('waiting', 'writing')
                      AND ask_reply_memory.version_id IN (SELECT value FROM json_each(?))
                    """, arguments: [ids]))
        plan.replies = Array(replies)
        let cleared = try list(plan.replies)
        plan.chats = try String.fetchAll(
            db,
            sql: """
                SELECT DISTINCT conversation_id FROM ask_turn JOIN ask_version ON ask_version.turn_id = ask_turn.id
                LEFT JOIN ask_reply ON ask_reply.version_id = ask_version.id
                WHERE ask_version.id IN (SELECT value FROM json_each(?))
                  OR ask_reply.id IN (SELECT value FROM json_each(?))
                """, arguments: [requests, cleared])
        return plan
    }

    /// What the question says about the messages to erase. One that an earlier Forget erased already counts no more, and a
    /// message counts once with its edits, its retries and its copies.
    static func messages(_ db: Database, of plan: Plan) throws -> MemoryForgetQuestion.Messages {
        var found: [(keys: Set<String>, texts: Set<String>)] = []
        for row in try Row.fetchAll(
            db,
            sql: """
                SELECT turn_id, COALESCE(copied_from, id) AS root, text FROM ask_version
                WHERE text != ? AND id IN (SELECT value FROM json_each(?))
                """, arguments: [forgotten, try list(plan.requests)])
        {
            var one = (keys: Set<String>([row["turn_id"], row["root"]]), texts: Set<String>([row["text"]]))
            for same in found where !same.keys.isDisjoint(with: one.keys) {
                one.keys.formUnion(same.keys)
                one.texts.formUnion(same.texts)
            }
            found.removeAll { !$0.keys.isDisjoint(with: one.keys) }
            found.append(one)
        }
        let titles = try Titles(db, plan)
        return .init(
            count: found.count, haveEdits: found.contains { $0.texts.count > 1 }, retitledChats: titles.made.count,
            chatsWithOldTitles: Set(titles.renames.filter { titles.chats.contains($0.chat) }.map(\.chat)).count)
    }

    /// The replies of this plan that still say something.
    static func answers(_ db: Database, of plan: Plan) throws -> Set<String> {
        try String.fetchSet(
            db,
            sql: """
                SELECT id FROM ask_reply
                WHERE meeting_inputs_erased = 0 AND id IN (SELECT value FROM json_each(?))
                """, arguments: [try list(plan.replies)])
    }

    /// Sets also the bit that Ask's windows watch, and that refuses every later write to a running reply.
    static func clear(_ db: Database, replies: [String]) throws {
        try db.execute(
            sql: """
                UPDATE ask_reply SET text = '', state = 'stopped',
                  erased_for = CASE meeting_inputs_erased WHEN 0 THEN 'memory' ELSE erased_for END,
                  meeting_inputs_erased = 1
                WHERE id IN (SELECT value FROM json_each(?))
                """, arguments: [try list(replies)])
    }

    static func erase(_ db: Database, _ plan: Plan) throws {
        guard !plan.versions.isEmpty || !plan.requests.isEmpty else { return }
        let versions = try list(plan.versions)
        let requests = try list(plan.requests)
        try clear(db, replies: plan.replies)
        try db.execute(
            sql: """
                UPDATE ask_source SET excerpt = NULL, title = NULL, excerpt_removed = 1
                WHERE kind = 'memory' AND item_id IN (SELECT value FROM json_each(?))
                """, arguments: [versions])
        try eraseTitles(db, plan)
        try declineRepeatingSteps(db, plan.words)
        for card in try quoting(db, plan) + repeatingCards(db, plan.words) {
            try db.execute(
                sql: """
                    UPDATE ask_source SET excerpt = NULL, title = NULL, span_start = NULL, span_end = NULL,
                      item_date = NULL, excerpt_removed = 1
                    WHERE reply_id = ? AND number = ?
                    """, arguments: [card.reply, card.number])
        }
        try db.execute(
            sql: "UPDATE ask_version SET text = ? WHERE id IN (SELECT value FROM json_each(?))",
            arguments: [forgotten, requests])
        try db.execute(
            sql: "DELETE FROM agent_input_span WHERE version_id IN (SELECT value FROM json_each(?))",
            arguments: [requests])
        try db.execute(
            sql: """
                UPDATE change_set SET undo_state = 'tombstone' WHERE id IN (
                  SELECT change_set_id FROM change_field, json_each(?1)
                  WHERE object_kind = 'memory' AND value IN (before_version_id, after_version_id))
                """, arguments: [versions])
        try RetrievalEval.forget(db, words: plan.words)
        try db.execute(
            sql: "DELETE FROM memory WHERE id IN (SELECT value FROM json_each(?))", arguments: [versions])
        // The next open truncates the log when this one does not get to it.
        try db.execute(sql: "INSERT OR IGNORE INTO meeting_purge_pending VALUES ('')")
        // SQLite reports no change to this table, so it is said here, also when the row was there already.
        try db.notifyChanges(in: erasedWords)
    }

    /// The files in the messages that this erases, by name.
    static func files(_ db: Database, of plan: Plan) throws -> [MemoryForgetQuestion.File] {
        try Row.fetchAll(
            db,
            sql: """
                SELECT blob_hash, min(name) AS name, kind = 'pasted' AS is_pasted
                FROM ask_version_attachment JOIN ask_blob ON ask_blob.hash = blob_hash
                WHERE version_id IN (SELECT value FROM json_each(?)) GROUP BY blob_hash ORDER BY name, blob_hash
                """, arguments: [try list(plan.requests)]
        ).map { .init(id: $0["blob_hash"], name: $0["name"], isPasted: $0["is_pasted"]) }
    }

    /// True when those files are in no other message, so nothing else shows them.
    static func filesAreOnly(_ db: Database, in plan: Plan) throws -> Bool {
        let requests = try list(plan.requests)
        return try Bool.fetchOne(
            db,
            sql: """
                SELECT NOT EXISTS (
                  SELECT 1 FROM ask_version_attachment WHERE version_id NOT IN (SELECT value FROM json_each(?1))
                    AND blob_hash IN (SELECT blob_hash FROM ask_version_attachment
                      WHERE version_id IN (SELECT value FROM json_each(?1))))
                """, arguments: [requests]) == true
    }

    /// Takes those files out of their messages. Returns the paths to unlink after the log is truncated.
    static func deleteFiles(_ db: Database, of plan: Plan) throws -> [String] {
        try db.execute(
            sql: "DELETE FROM ask_version_attachment WHERE version_id IN (SELECT value FROM json_each(?))",
            arguments: [try list(plan.requests)])
        return try AskStore.deleteUnusedFiles(db)
    }

    /// Replies anywhere that say the words. All of them are read: the search index keeps "Straße" apart from "STRASSE",
    /// takes a sentence without spaces for one word, and does not hold a running reply yet.
    private static func repeating(_ db: Database, _ words: [String]) throws -> Set<String> {
        let phrases = MemoryPhrases(words)
        var found: Set<String> = []
        let replies = try Row.fetchCursor(db, sql: "SELECT id, text FROM ask_reply WHERE text != ''")
        while let reply = try replies.next() {
            if phrases.isSaid(in: reply["text"]) { found.insert(reply["id"]) }
        }
        return found
    }

    /// A waiting or running card whose frozen call says the words is a copy of them: its call is cleared and the card
    /// declined, as when its reply is erased. Every string in the call is read, so JSON escapes do not hide them.
    private static func declineRepeatingSteps(_ db: Database, _ words: [String]) throws {
        let phrases = MemoryPhrases(words)
        var found: [String] = []
        for step in try Row.fetchAll(db, sql: "SELECT id, arguments FROM ask_step WHERE arguments IS NOT NULL") {
            let arguments: String = step["arguments"]
            var texts = [arguments]
            if let value = try? JSONSerialization.jsonObject(with: Data(arguments.utf8), options: [.fragmentsAllowed]) {
                texts += strings(in: value)
                // A wish split over two fields ("Answer in" and "Spanish words") is said by the fields read in order.
                texts.append(inOrder(values(in: value), of: arguments).joined(separator: "\n"))
            }
            if texts.contains(where: { phrases.isSaid(in: $0) }) { found.append(step["id"]) }
        }
        guard !found.isEmpty else { return }
        try db.execute(
            sql: """
                UPDATE ask_step SET arguments = NULL,
                  state = CASE WHEN state IN ('proposed', 'running') THEN 'declined' ELSE state END
                WHERE id IN (SELECT value FROM json_each(?))
                """, arguments: [try list(found)])
    }

    /// The string values of a call, without its keys.
    private static func values(in value: Any) -> [String] {
        switch value {
        case let text as String: [text]
        case let array as [Any]: array.flatMap(values(in:))
        case let object as [String: Any]: object.values.flatMap(values(in:))
        default: []
        }
    }

    /// `texts` in the order they are written in `raw`; one written with escapes, which `raw` does not hold as is,
    /// goes last.
    private static func inOrder(_ texts: [String], of raw: String) -> [String] {
        texts.enumerated().sorted { left, right in
            let a = raw.range(of: left.element)?.lowerBound ?? raw.endIndex
            let b = raw.range(of: right.element)?.lowerBound ?? raw.endIndex
            return a == b ? left.offset < right.offset : a < b
        }.map(\.element)
    }

    private static func strings(in value: Any) -> [String] {
        switch value {
        case let text as String: [text]
        case let array as [Any]: array.flatMap(strings(in:))
        case let object as [String: Any]: object.keys.map { $0 } + object.values.flatMap(strings(in:))
        default: []
        }
    }

    /// The source cards that say the words, whatever item they quote. The item can say something else by now, so a card
    /// can be the last place in the library that holds them.
    private static func repeatingCards(_ db: Database, _ words: [String]) throws -> [(reply: String, number: Int)] {
        let phrases = MemoryPhrases(words)
        // Every text of an item is read once, however many cards quote it.
        var texts: [String: ItemTexts] = [:]
        var found: [(reply: String, number: Int)] = []
        for card in try Row.fetchAll(
            db,
            sql: """
                SELECT reply_id, number, kind, item_id, excerpt, title FROM ask_source
                WHERE excerpt IS NOT NULL OR title IS NOT NULL
                """)
        {
            let (excerpt, title): (String?, String?) = (card["excerpt"], card["title"])
            var isGone =
                phrases.isSaid(in: excerpt) || phrases.isSaid(in: title)
                || title?.contains("…") == true && phrases.isCutOff(in: title, telling: true)
            if !isGone, let excerpt, phrases.isCutOff(in: excerpt) {
                let (kind, item): (String, String) = (card["kind"], card["item_id"])
                let key = kind + "\u{0}" + item
                let known = try texts[key] ?? ItemTexts(db, kind: kind, item: item)
                texts[key] = known
                isGone = isCut(excerpt, in: known, phrases)
            }
            if isGone { found.append((card["reply_id"], card["number"])) }
        }
        return found
    }

    /// What a card's item said, now and in its earlier texts.
    private enum ItemTexts {
        /// A memory's card is always its whole sentence.
        case whole
        /// Halo keeps no text of it, so nobody knows whether a card was cut.
        case unknown
        case texts([String])

        init(_ db: Database, kind: String, item: String) throws {
            let sql: String
            switch kind {
            case "memory":
                self = .whole
                return
            case "note":
                self = .texts(
                    try String.fetchAll(db, sql: "SELECT id FROM note_version WHERE note_id = ?", arguments: [item])
                        .map { try SectionManifest.body(db, versionID: $0) })
                return
            case "dictation":
                sql = """
                    SELECT raw_text, cleaned_text, corrected_text, previous_text, previous_cleaned_text,
                      previous_corrected_text FROM dictation WHERE id = ?
                    """
            case "chat":
                sql = """
                    SELECT ask_version.text, ask_reply.text FROM ask_turn JOIN ask_version ON ask_version.turn_id = ask_turn.id
                    LEFT JOIN ask_reply ON ask_reply.version_id = ask_version.id WHERE conversation_id = ?
                    """
            default:
                self = .unknown
                return
            }
            self = .texts(
                try Row.fetchAll(db, sql: sql, arguments: [item]).flatMap {
                    $0.databaseValues.compactMap { String.fromDatabaseValue($0) }
                })
        }
    }

    /// True when an excerpt starts or ends inside the words. The item still shows it when it, or an earlier text of it,
    /// holds the excerpt. Otherwise nobody knows whether it was cut, and it must tell the fact.
    private static func isCut(_ excerpt: String, in item: ItemTexts, _ phrases: MemoryPhrases) -> Bool {
        var isFound = false
        switch item {
        case .whole: return false
        case .unknown: break
        case .texts(let texts):
            for text in texts {
                guard let isCut = isCut(excerpt, of: text, phrases) else { continue }
                if isCut { return true }
                isFound = true
            }
        }
        return !isFound && phrases.isCutOff(in: excerpt, telling: true)
    }

    /// Nil when the text does not hold the excerpt. The words around it are compared as `isSaid` compares them, word by
    /// word, so a wrapped line or "Dr." does not end the sentence that the card was cut from.
    private static func isCut(_ excerpt: String, of text: String, _ phrases: MemoryPhrases) -> Bool? {
        let text = text as NSString
        var found = text.range(of: excerpt, options: .literal)
        guard found.location != NSNotFound else { return nil }
        while found.location != NSNotFound {
            if phrases.isSaid(across: found, of: text) { return true }
            let next = NSMaxRange(found)
            found = text.range(
                of: excerpt, options: .literal, range: NSRange(location: next, length: text.length - next))
        }
        return false
    }

    /// The source cards that quote a request message, in any chat, and those of a dictation that spoke one.
    private static func quoting(_ db: Database, _ plan: Plan) throws -> [(reply: String, number: Int)] {
        let spoken = try Row.fetchAll(
            db,
            sql: """
                SELECT reply_id, number FROM ask_source
                WHERE kind = 'dictation' AND item_id IN (SELECT value FROM json_each(?))
                """, arguments: [try list(plan.dictations)]
        ).map { (reply: $0["reply_id"] as String, number: $0["number"] as Int) }
        let ids = try list(plan.requests)
        let messages = try String.fetchAll(
            db, sql: "SELECT text FROM ask_version WHERE id IN (SELECT value FROM json_each(?))", arguments: [ids]
        ).map(MemoryStore.key)
        guard !messages.isEmpty else { return spoken }
        return try spoken
            + Row.fetchAll(
                db,
                sql: """
                    SELECT reply_id, number, excerpt FROM ask_source
                    WHERE kind = 'chat' AND excerpt IS NOT NULL AND item_id IN (
                      SELECT conversation_id FROM ask_turn JOIN ask_version ON ask_version.turn_id = ask_turn.id
                      WHERE ask_version.id IN (SELECT value FROM json_each(?)))
                    """, arguments: [ids]
            ).filter { row in
                // A cut excerpt has an ellipsis at either end.
                let parts = (row["excerpt"] as String).split(separator: "…").map { MemoryStore.key(String($0)) }
                return parts.contains { part in
                    !part.isEmpty && messages.contains { $0.contains(part) || part.contains($0) }
                }
            }.map { ($0["reply_id"], $0["number"]) }
    }

    /// In the chats that hold a request, a title that was made from it or says the words becomes the chat's date, and the
    /// titles that Rename kept go. Any other chat is the owner's and keeps its title, also one with the same words: the
    /// question names it. A card, and what Rename kept of a chat that is gone, are only Halo's copies.
    private struct Titles {
        let chats: Set<String>
        /// The chats whose title goes, with the date that takes its place.
        var made: [(chat: String, date: String)] = []
        /// What Rename kept and Forget clears.
        var renames: [(id: String, set: String, chat: String)] = []

        init(_ db: Database, _ plan: Plan) throws {
            let requests = try Row.fetchAll(
                db,
                sql: """
                    SELECT text, conversation_id FROM ask_version JOIN ask_turn ON ask_turn.id = ask_version.turn_id
                    WHERE ask_version.id IN (SELECT value FROM json_each(?))
                    """, arguments: [try list(plan.requests)])
            let made = Set(requests.map { AskThread.title(from: $0["text"]) })
            chats = Set(requests.map { $0["conversation_id"] as String })
            let phrases = MemoryPhrases(plan.words)
            var others: Set<String> = []
            for chat in try Row.fetchAll(db, sql: "SELECT id, title, created_at FROM ask_conversation") {
                let id: String = chat["id"]
                guard chats.contains(id) else {
                    others.insert(id)
                    continue
                }
                guard made.contains(chat["title"]) || phrases.isSaid(in: chat["title"]) else { continue }
                let date = StoreTime.date(from: chat["created_at"]) ?? .distantPast
                let title = date.formatted(date: .long, time: .omitted)
                if title != chat["title"] { self.made.append((id, title)) }
            }
            for field in try Row.fetchAll(
                db,
                sql: """
                    SELECT id, change_set_id, object_id, before_value, after_value FROM change_field
                    WHERE object_kind = 'ask_conversation' AND field_name = 'title'
                    """)
            {
                let chat: String = field["object_id"]
                let values = [field["before_value"] as String?, field["after_value"] as String?].compactMap { $0 }
                guard !values.isEmpty,
                    chats.contains(chat) || !others.contains(chat) && values.contains(where: phrases.isSaid(in:))
                else { continue }
                renames.append((field["id"], field["change_set_id"], chat))
            }
        }
    }

    private static func eraseTitles(_ db: Database, _ plan: Plan) throws {
        let titles = try Titles(db, plan)
        let phrases = MemoryPhrases(plan.words)
        for chat in titles.made {
            try db.execute(
                sql: "UPDATE ask_conversation SET title = ? WHERE id = ?", arguments: [chat.date, chat.chat])
        }
        // A card keeps the title its chat had when it was cited.
        for card in try Row.fetchAll(
            db, sql: "SELECT reply_id, number, item_id, title FROM ask_source WHERE kind = 'chat' AND title IS NOT NULL"
        )
        where titles.chats.contains(card["item_id"]) || phrases.isSaid(in: card["title"]) {
            try db.execute(
                sql: """
                    UPDATE ask_source SET title = (SELECT title FROM ask_conversation WHERE id = item_id)
                    WHERE reply_id = ? AND number = ?
                    """, arguments: [card["reply_id"] as String, card["number"] as Int])
        }
        for rename in titles.renames {
            try db.execute(
                sql: "UPDATE change_field SET before_value = NULL, after_value = NULL WHERE id = ?",
                arguments: [rename.id])
            try db.execute(
                sql: "UPDATE change_set SET undo_state = 'tombstone' WHERE id = ?",
                arguments: [rename.set])
        }
    }
}

/// What a memory's sources decide when items leave the library (D6). A taken fact goes with its last one.
enum MemorySources {
    /// A condition on `memory_source`.
    private static func matching(_ removal: MemoryRemoval) throws -> (sql: String, arguments: StatementArguments) {
        let item = "source_id IN (SELECT value FROM json_each(?))"
        switch removal {
        case .notes(let ids): return ("(kind = 'note' AND \(item))", [try MemoryEraser.list(ids)])
        case .meetings(let ids): return ("(kind = 'meeting' AND \(item))", [try MemoryEraser.list(ids)])
        case .dictations(let ids): return ("(kind = 'dictation' AND \(item))", [try MemoryEraser.list(ids)])
        case .chats(let ids):
            let chats = try MemoryEraser.list(ids)
            return ("(\(inChats) AND (\(otherCopy)) IS NULL)", [chats, chats])
        case .redaction(let meeting, let segment):
            // A passage whose place is not known may be the erased one.
            return (
                """
                (kind = 'meeting' AND source_id = ? AND NOT EXISTS (
                  SELECT 1 FROM transcript_block, transcript_segment
                  WHERE transcript_block.id = block_id AND transcript_segment.id = ?
                    AND NOT EXISTS (
                      SELECT 1 FROM transcript_block_part JOIN transcript_segment AS part ON part.id = segment_id
                      WHERE transcript_block_part.block_id = transcript_block.id
                        AND part.start_ms < max(transcript_segment.end_ms, transcript_segment.start_ms + 1)
                        AND max(part.end_ms, part.start_ms + 1) > transcript_segment.start_ms)
                    AND (transcript_block.start_ms >= max(transcript_segment.end_ms, transcript_segment.start_ms + 1)
                      OR max(transcript_block.end_ms, transcript_block.start_ms + 1) <= transcript_segment.start_ms)
                ))
                """, [meeting, segment]
            )
        }
    }

    private static let inChats = """
        kind = 'ask' AND source_id IN (
          SELECT ask_version.id FROM ask_version JOIN ask_turn ON ask_turn.id = ask_version.turn_id
          WHERE conversation_id IN (SELECT value FROM json_each(?)))
        """

    /// The same message in a chat that stays, with the marks that a source in the owner's own words needs.
    private static let otherCopy = """
        SELECT copy.id FROM ask_version AS message
        JOIN ask_version AS copy ON copy.id = COALESCE(message.copied_from, message.id)
          OR copy.copied_from = COALESCE(message.copied_from, message.id)
        JOIN ask_turn ON ask_turn.id = copy.turn_id
        JOIN ask_conversation ON ask_conversation.id = ask_turn.conversation_id
        WHERE message.id = memory_source.source_id
          AND ask_conversation.id NOT IN (SELECT value FROM json_each(?))
          AND (memory_source.taint != 'first-party'
            OR EXISTS (SELECT 1 FROM agent_input_span WHERE version_id = copy.id))
        ORDER BY ask_conversation.trashed_at IS NOT NULL, copy.rowid LIMIT 1
        """

    /// The taken versions that these removals leave without any source. One whose item is gone already proves nothing.
    static func lost(_ db: Database, to removals: [MemoryRemoval]) throws -> [String] {
        let conditions = try removals.map(matching)
        guard !conditions.isEmpty else { return [] }
        let gone = conditions.map(\.sql).joined(separator: " OR ")
        let arguments = conditions.reduce(into: StatementArguments()) { $0 += $1.arguments }
        return try String.fetchAll(
            db,
            sql: """
                SELECT id FROM memory WHERE made = 'taken'
                  AND id IN (SELECT version_id FROM memory_source WHERE \(gone))
                  AND NOT EXISTS (
                    SELECT 1 FROM memory_source
                    WHERE version_id = memory.id AND (\(MemoryStore.trashed)) IS NOT NULL AND NOT (\(gone)))
                """, arguments: arguments + arguments)
    }

    /// Before items are deleted or redacted, in the same transaction. Nothing follows a source that only reached the end
    /// of its keeping time (`expiring`), except that a message is followed to a copy that stays.
    static func willRemove(_ db: Database, _ removal: MemoryRemoval, expiring: Bool = false) throws {
        guard try MemoryStore.isReady(db) else { return }
        if case .chats(let ids) = removal { try followCopies(db, leaving: ids) }
        if expiring { return }
        let lost = try lost(db, to: [removal])
        let gone = try matching(removal)
        try db.execute(sql: "DELETE FROM memory_source WHERE \(gone.sql)", arguments: gone.arguments)
        try MemoryEraser.erase(db, MemoryEraser.plan(db, versions: lost))
    }

    private static func followCopies(_ db: Database, leaving chats: [String]) throws {
        let ids = try MemoryEraser.list(chats)
        for row in try Row.fetchAll(
            db, sql: "SELECT version_id, ordinal, (\(otherCopy)) AS copy FROM memory_source WHERE \(inChats)",
            arguments: [ids, ids])
        {
            guard let copy: String = row["copy"] else { continue }
            let key: StatementArguments = [row["version_id"] as String, row["ordinal"] as Int]
            let source = try Row.fetchOne(
                db, sql: "DELETE FROM memory_source WHERE version_id = ? AND ordinal = ? RETURNING *", arguments: key)
            guard let source else { continue }
            try db.execute(
                sql: "INSERT INTO memory_source VALUES (?, ?, 'ask', ?, ?, ?, ?, ?, ?, ?)",
                arguments: key + [
                    copy, source["revision"] as String?, source["block_id"] as String?, source["start_utf16"] as Int?,
                    source["end_utf16"] as Int?, source["observed_at"] as String, source["taint"] as String,
                ])
        }
    }

    /// After note versions were dropped: the note is still the source, and its exact place is unknown.
    static func dropPlaces(_ db: Database) throws {
        guard try MemoryStore.isReady(db) else { return }
        try db.execute(
            sql: """
                UPDATE memory_source SET revision = NULL, block_id = NULL, start_utf16 = NULL, end_utf16 = NULL
                WHERE kind = 'note' AND revision IS NOT NULL
                  AND NOT EXISTS (SELECT 1 FROM note_version WHERE id = revision)
                """)
    }
}
