import Foundation
import GRDB
import HaloCore

/// Memory's statements, run inside a caller's transaction (add-agent-memory D1 to D3). Nothing here is logged.
enum MemoryStore {
    /// The values of a version that is about to be written.
    struct Draft {
        var memoryID: String
        var kind: MemoryKind
        var words: String
        var made: MemoryMade
        var taint: TaintLabel
        var from: MemoryDate
        var until: MemoryDate?
        var sources: [SourceDraft]
    }

    struct SourceDraft {
        var kind: MemorySource.Kind
        var id: String?
        var revision: String?
        var blockID: String?
        var range: Range<Int>?
        var taint: TaintLabel
    }

    /// False only in a test library opened before v44.
    static func isReady(_ db: Database) throws -> Bool { try db.tableExists("memory") }

    // MARK: Read

    /// In the order they were written, newest first. The Mac's clock can be set back.
    static func versions(_ db: Database, where clause: String, _ arguments: StatementArguments = []) throws
        -> [MemoryVersion]
    {
        var sources: [String: [MemorySource]] = [:]
        let places = try Row.fetchCursor(
            db,
            sql: """
                SELECT memory_source.*, \(trashed) AS trashed
                FROM memory_source JOIN memory ON memory.id = memory_source.version_id
                WHERE \(clause) ORDER BY version_id, ordinal
                """, arguments: arguments)
        while let row = try places.next() { sources[row["version_id"], default: []].append(try source(row)) }
        var found: [MemoryVersion] = []
        let rows = try Row.fetchCursor(
            db, sql: "SELECT * FROM memory WHERE \(clause) ORDER BY rowid DESC", arguments: arguments)
        while let row = try rows.next() { found.append(try version(row, sources: sources[row["id"]] ?? [])) }
        return found
    }

    /// Whether the item of a `memory_source` row is in Trash. NULL when the library has no such item: it reached the end
    /// of its keeping time, or it is a spoken request that is still in the dictation journal.
    static let trashed = """
        CASE memory_source.kind
          WHEN 'note' THEN (SELECT trashed_at IS NOT NULL FROM note WHERE id = source_id)
          WHEN 'meeting' THEN (SELECT trashed_at IS NOT NULL FROM meeting WHERE id = source_id)
          WHEN 'dictation' THEN (SELECT trashed_at IS NOT NULL FROM dictation WHERE id = source_id)
          WHEN 'ask' THEN (
            SELECT chat.trashed_at IS NOT NULL FROM ask_version
            JOIN ask_turn ON ask_turn.id = ask_version.turn_id
            JOIN ask_conversation AS chat ON chat.id = ask_turn.conversation_id
            WHERE ask_version.id = source_id)
          ELSE 0 END
        """

    /// The version a window showed, while it is the current one.
    static func open(_ db: Database, _ id: String) throws -> MemoryVersion {
        guard let version = try versions(db, where: "memory.id = ?", [id]).first else { throw MemoryError.notFound }
        guard version.isOpen else { throw MemoryError.changed }
        return version
    }

    private static func version(_ row: Row, sources: [MemorySource]) throws -> MemoryVersion {
        let recorded: String = row["recorded_at"]
        let expired: String? = row["expired_at"]
        guard let kind = MemoryKind(rawValue: row["kind"]), let made = MemoryMade(rawValue: row["made"]),
            let taint = TaintLabel(rawValue: row["taint"]), let recordedAt = StoreTime.retrievalDate(from: recorded),
            let from = try date(row, "valid_from", "from")
        else { throw StoreError.invalidJournal }
        return MemoryVersion(
            id: row["id"], memoryID: row["memory_id"], kind: kind, words: row["words"], made: made, taint: taint,
            from: from, until: try date(row, "valid_to", "to"), recordedAt: recordedAt,
            expiredAt: expired.flatMap(StoreTime.retrievalDate(from:)), sources: sources)
    }

    private static func date(_ row: Row, _ day: String, _ prefix: String) throws -> MemoryDate? {
        guard let day: String = row[day] else { return nil }
        guard let precision = MemoryDate.Precision(rawValue: row["\(prefix)_precision"]) else {
            throw StoreError.invalidJournal
        }
        return MemoryDate(day: day, precision: precision, zone: row["\(prefix)_zone"])
    }

    private static func source(_ row: Row) throws -> MemorySource {
        let observed: String = row["observed_at"]
        guard let kind = MemorySource.Kind(rawValue: row["kind"]), let taint = TaintLabel(rawValue: row["taint"]),
            let observedAt = StoreTime.retrievalDate(from: observed)
        else { throw StoreError.invalidJournal }
        var range: Range<Int>?
        if let start: Int = row["start_utf16"], let end: Int = row["end_utf16"] { range = start..<end }
        let trashed: Bool? = row["trashed"]
        return MemorySource(
            kind: kind, id: row["source_id"], revision: row["revision"], blockID: row["block_id"], range: range,
            observedAt: observedAt, taint: taint, isInTrash: trashed == true, isMissing: trashed == nil)
    }

    // MARK: Write

    /// Trimmed words, or a refusal. The words are otherwise kept as they were said. Marks alone say nothing, and no search
    /// could find an answer that repeats them. A search also stops at a NUL, so those words could never be forgotten.
    static func checked(_ words: String) throws -> String {
        let words = words.trimmingCharacters(in: .whitespacesAndNewlines)
        guard words.contains(where: { $0.isLetter || $0.isNumber }), !words.contains("\0"),
            words.unicodeScalars.count <= MemoryLimits.characters
        else {
            throw StoreError.invalidText
        }
        if let refusal = MemoryRefusal.check(words) { throw MemoryError.refused(refusal) }
        return words
    }

    /// Halo answers as if every stored day had come, so a later one is refused for now (D3).
    static func requirePast(_ day: MemoryDate?, at time: Date) throws {
        guard let day else { return }
        guard day.ifPlausible != nil else { throw MemoryError.notAYear }
        let today = MemoryDate.day(of: time, in: TimeZone(identifier: day.zone) ?? .current)
        guard day.day <= today else { throw MemoryError.inFuture }
    }

    /// The owner's health is kept only in the owner's own words.
    static func requireOwnHealth(_ words: String, _ made: MemoryMade) throws {
        guard made != .taken || !MemoryRefusal.isOwnHealth(words) else {
            throw MemoryError.refused(.healthOfOthers)
        }
    }

    /// Two sentences with one key say the same: case, spaces, curly quotes and the final mark do not count.
    static func key(_ words: String) -> String {
        let straight = words.replacing("\u{2019}", with: "'").replacing("\u{2018}", with: "'")
            .replacing("\u{201C}", with: "\"").replacing("\u{201D}", with: "\"")
        var key = TitleKey.make(straight)
        while let last = key.last, ".!".contains(last) { key.removeLast() }
        return key
    }

    /// Refuses what would pass a limit. `replacing` is the memory whose open version the new one takes over. A set of
    /// preferences that is already over its limit may still get shorter.
    static func requireRoom(_ db: Database, for draft: Draft, replacing: String? = nil) throws {
        try requireRoom(db, draft.kind, draft.words, replacing: replacing)
    }

    fileprivate static func requireRoom(_ db: Database, _ kind: MemoryKind, _ words: String, replacing: String?) throws
    {
        let current = try Row.fetchAll(
            db,
            sql: """
                SELECT kind, words, memory_id IS ? AS replaced FROM memory
                WHERE expired_at IS NULL AND valid_to IS NULL
                """, arguments: [replacing])
        let others = current.filter { !$0["replaced"] }
        guard others.count < MemoryLimits.open else { throw MemoryError.tooManyMemories }
        // Also for an edit and an Undo, whose first words may have been told again since.
        let key = key(words)
        guard !others.contains(where: { $0["kind"] == kind.rawValue && Self.key($0["words"]) == key }) else {
            throw MemoryError.saidByAnother
        }
        guard kind == .preference else { return }
        func list(_ rows: [Row], adding words: [String] = []) -> String {
            AskPrompt.Memory.list(
                rows.filter { $0["kind"] == MemoryKind.preference.rawValue }.map { $0["words"] as String } + words)
        }
        let next = list(others, adding: [words])
        guard AskPrompt.tokens(next) <= MemoryLimits.preferenceTokens || next.count < list(current).count else {
            throw MemoryError.tooManyPreferences
        }
    }

    @discardableResult
    static func insert(_ db: Database, _ draft: Draft, at stamp: String) throws -> String {
        let id = LocalStore.newID()
        try db.execute(
            sql: """
                INSERT INTO memory (
                  id, memory_id, kind, words, made, taint, valid_from, from_precision, from_zone, valid_to,
                  to_precision, to_zone, recorded_at
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """,
            arguments: [
                id, draft.memoryID, draft.kind.rawValue, draft.words, draft.made.rawValue, draft.taint.rawValue,
                draft.from.day, draft.from.precision.rawValue, draft.from.zone, draft.until?.day,
                draft.until?.precision.rawValue, draft.until?.zone, stamp,
            ])
        for source in draft.sources { try add(db, source, to: id, at: stamp) }
        return id
    }

    static func add(_ db: Database, _ source: SourceDraft, to versionID: String, at stamp: String) throws {
        try db.execute(
            sql: """
                INSERT INTO memory_source
                SELECT ?, COALESCE(max(ordinal), -1) + 1, ?, ?, ?, ?, ?, ?, ?, ? FROM memory_source
                WHERE version_id = ?
                """,
            arguments: [
                versionID, source.kind.rawValue, source.id, source.revision, source.blockID, source.range?.lowerBound,
                source.range?.upperBound, stamp, source.taint.rawValue, versionID,
            ])
    }

    /// Gives a version the sources of an earlier one. A message whose chat reached the end of its keeping time has no
    /// marks any more, so its row cannot be written again.
    static func copySources(_ db: Database, from original: String, to copy: String) throws {
        try db.execute(
            sql: """
                INSERT INTO memory_source
                SELECT ?, ordinal, kind, source_id, revision, block_id, start_utf16, end_utf16, observed_at, taint
                FROM memory_source WHERE version_id = ?
                  AND (kind != 'ask' OR taint != 'first-party'
                    OR EXISTS (SELECT 1 FROM agent_input_span WHERE version_id = memory_source.source_id))
                """, arguments: [copy, original])
    }

    static func expire(_ db: Database, _ versionID: String, at stamp: String) throws {
        try db.execute(sql: "UPDATE memory SET expired_at = ? WHERE id = ?", arguments: [stamp, versionID])
    }

    // MARK: Where words come from

    struct Provenance {
        var made: MemoryMade
        var taint: TaintLabel
        var sources: [SourceDraft]
    }

    static func provenance(
        _ db: Database, of origin: MemoryOrigin, words: String
    ) throws -> Provenance {
        switch origin {
        case .asked(let versionID, let range, let edited):
            guard let chat = try AskStore.conversationID(db, versionID: versionID),
                try AskStore.activeConversation(db, id: chat),
                let text = try String.fetchOne(
                    db, sql: "SELECT text FROM ask_version WHERE id = ?", arguments: [versionID]),
                let place = Range(NSRange(range), in: text)
            else { throw StoreError.invalidChat }
            let marks = try AskInputSpans.load(db, versionID: versionID)
            let said = marks.areOwn(in: range)
            var sources = [
                SourceDraft(kind: .ask, id: versionID, range: range, taint: said ? .firstParty : .thirdParty)
            ]
            var own = said
            if let edited {
                let typed = try typedSource(edited, words: words)
                own = said && typed.taint == .firstParty
                sources.append(typed)
            } else if try checked(String(text[place])) != words {
                throw StoreError.invalidText
            }
            // A fact with words from outside has the message as its only evidence, so it goes when that is deleted.
            if own { sources += dictations(marks + (edited ?? [])) } else { sources = [sources[0]] }
            return Provenance(
                made: own ? (edited == nil ? .told : .typed) : .taken, taint: own ? .firstParty : .thirdParty,
                sources: sources)
        case .typed(let spans):
            let typed = try typedSource(spans, words: words)
            let own = typed.taint == .firstParty
            return Provenance(
                made: own ? .typed : .taken, taint: typed.taint, sources: [typed] + dictations(spans))
        case .taken(let item, let edited):
            let (source, texts) = try itemSource(db, item)
            let said =
                try edited.map { try typedSource($0, words: words).taint }
                ?? (texts.contains { plain($0).contains(plain(words)) } ? .firstParty : .thirdParty)
            return Provenance(made: .taken, taint: TaintRuns.maximum(source.taint, said), sources: [source])
        }
    }

    static func typedSource(_ spans: [AskInputSpan], words: String) throws -> SourceDraft {
        try AskInputSpans.check(spans, text: words)
        return SourceDraft(
            kind: .typed, taint: spans.areOwn(in: 0..<words.utf16.count) ? .firstParty : .thirdParty)
    }

    /// What the messages of one chat left in Memory. A copied message shares its original's memory, and only the message
    /// that made a memory can undo it.
    static func saved(_ db: Database, conversationID: String) throws -> [String: AskSavedMemory] {
        let rows = try Row.fetchAll(
            db,
            sql: """
                SELECT asked.id AS asked, made.memory_id, made.kind, made.replace_answered, (
                    SELECT change_set.id FROM change_field JOIN change_set ON change_set.id = change_set_id
                    WHERE after_version_id = made.id AND message_key = 'saved-memory' AND undo_state = 'available'
                      AND asked.id = source_id AND memory_source.ordinal = 0 AND made.expired_at IS NULL
                      AND NOT EXISTS (SELECT 1 FROM ask_reply_memory WHERE ask_reply_memory.version_id = made.id)
                  ) AS undo
                FROM ask_turn JOIN ask_version AS asked ON asked.turn_id = ask_turn.id
                JOIN ask_version AS root
                  ON root.id = COALESCE(asked.copied_from, asked.id)
                  OR root.copied_from = COALESCE(asked.copied_from, asked.id)
                JOIN memory_source ON memory_source.kind = 'ask' AND source_id = root.id
                JOIN memory AS made ON made.id = memory_source.version_id
                WHERE conversation_id = ?
                  AND EXISTS (SELECT 1 FROM memory WHERE memory_id = made.memory_id AND expired_at IS NULL)
                ORDER BY undo IS NULL, made.recorded_at DESC
                """, arguments: [conversationID])
        return Dictionary(
            rows.compactMap { row in
                MemoryKind(rawValue: row["kind"]).map {
                    (
                        row["asked"],
                        AskSavedMemory(
                            memoryID: row["memory_id"], kind: $0, undo: row["undo"],
                            hasAnsweredReplace: row["replace_answered"])
                    )
                }
            }, uniquingKeysWith: { first, _ in first })
    }

    /// The dictations that spoke a request, so Forget can offer to erase them.
    static func dictations(_ spans: [AskInputSpan]) -> [SourceDraft] {
        var ids: [String] = []
        for case let id? in spans.map(\.dictationID) where !ids.contains(id) { ids.append(id) }
        return ids.map { SourceDraft(kind: .dictation, id: $0, taint: .firstParty) }
    }

    /// Letters and numbers only, so words chosen in a reading view are found in their Markdown.
    static func plain(_ text: String) -> String {
        text.replacing(/\]\([^)\s]*\)/, with: " ").replacing(/\[\[[^\]|]*\|/, with: " ").lowercased()
            .split { !$0.isLetter && !$0.isNumber }.joined(separator: " ")
    }

    /// The item as a source, and the texts that its words must be in. Its trust label is the item's own. An imported
    /// note counts as text from outside, also when the owner marked the import as own writing (D2).
    private static func itemSource(_ db: Database, _ item: MemoryItem) throws -> (source: SourceDraft, texts: [String])
    {
        var texts: [String] = []
        var source = SourceDraft(
            kind: .dictation, id: item.id, blockID: item.blockID, range: item.range, taint: .firstParty)
        switch item.kind {
        case .dictation:
            guard
                let dictation = try Row.fetchOne(
                    db,
                    sql: """
                        SELECT raw_text, cleaned_text, corrected_text FROM dictation
                        WHERE id = ? AND trashed_at IS NULL
                        """, arguments: [item.id])
            else { throw StoreError.conflict }
            texts = [dictation[0] as String?, dictation[1], dictation[2]].compactMap { $0 }
        case .note:
            guard
                let note = try Row.fetchOne(
                    db, sql: "SELECT body, current_version_id FROM note WHERE id = ? AND trashed_at IS NULL",
                    arguments: [item.id])
            else { throw StoreError.conflict }
            source.kind = .note
            source.revision = note["current_version_id"]
            if let revision = item.revision, revision != source.revision { source.range = nil }
            let imported =
                try Bool.fetchOne(
                    db, sql: "SELECT EXISTS (SELECT 1 FROM source_item WHERE note_id = ?)", arguments: [item.id])
                == true
            let body: String = note["body"]
            texts = [source.range.map { Range(NSRange($0), in: body).map { String(body[$0]) } ?? "" } ?? body]
            let count = body.utf16.count
            let runs = try TaintRuns.load(db, versionID: source.revision)
            source.taint =
                imported
                ? .thirdParty
                : TaintRuns.maximum(
                    try TaintRuns.title(db, noteID: item.id),
                    try TaintRuns.maximum(in: source.range ?? 0..<count, count: count, runs: runs))
        case .meeting:
            guard
                let meeting = try Row.fetchOne(
                    db,
                    sql: """
                        SELECT redaction_generation,
                          in_person = 1 OR calendar_series_key IS NOT NULL OR occurrence_date IS NOT NULL
                          OR EXISTS (SELECT 1 FROM transcript_segment
                            WHERE meeting_id = meeting.id AND taint != 'first-party') AS mixed
                        FROM meeting WHERE id = ? AND trashed_at IS NULL
                        """, arguments: [item.id])
            else { throw StoreError.conflict }
            source.kind = .meeting
            source.revision = String(meeting["redaction_generation"] as Int)
            source.taint = meeting["mixed"] ? .mixed : .firstParty
            // A line of the transcript joins what one side said in a row.
            let segments = try LocalStore.storedMeetingSegments(db, id: item.id)
            texts = Dictionary(grouping: segments, by: \.track).values.map { $0.map(\.text).joined(separator: " ") }
        }
        return (source, texts)
    }
}

/// Change sets of memories. They hold version ids and never words (D1).
enum MemoryJournal {
    static let objectKind = "memory"

    static func record(
        _ db: Database, memoryID: String, key: String, expired: [String] = [], added: [String], createdAt: String
    ) throws -> String {
        try ChangeJournal.insertSet(
            db, refs: "[{\"kind\":\"\(objectKind)\",\"id\":\"\(memoryID)\"}]", author: .owner, turnID: nil,
            messageKey: key, createdAt: createdAt,
            fields: expired.map {
                ChangeJournal.Field(kind: objectKind, objectID: memoryID, name: "version", beforeVersionID: $0)
            }
                + added.map {
                    ChangeJournal.Field(kind: objectKind, objectID: memoryID, name: "version", afterVersionID: $0)
                })
    }

    /// Puts back what one change replaced, as if it had not happened. When a later change or an answer already built on
    /// it, nothing is written: the set stays `available`, with `version` kept. Throws like an edit at a limit.
    static func undo(_ db: Database, changeSetID: String) throws -> UndoResult {
        func ids(_ column: String) throws -> [String] {
            try String.fetchAll(
                db,
                sql: "SELECT \(column) FROM change_field WHERE change_set_id = ? AND \(column) IS NOT NULL",
                arguments: [changeSetID])
        }
        let added = try ids("after_version_id")
        for id in added {
            let free = try Bool.fetchOne(
                db,
                sql: """
                    SELECT expired_at IS NULL
                      AND NOT EXISTS (SELECT 1 FROM ask_reply_memory WHERE version_id = memory.id)
                    FROM memory WHERE id = ?
                    """, arguments: [id])
            guard free == true else {
                return UndoResult(
                    changeSetID: changeSetID, state: .available, keptFields: ["version"], recordedChangeSetID: nil)
            }
        }
        for id in added { try db.execute(sql: "DELETE FROM memory WHERE id = ?", arguments: [id]) }
        for id in try ids("before_version_id") {
            if let old = try MemoryStore.versions(db, where: "memory.id = ?", [id]).first {
                try MemoryStore.requireRoom(db, old.kind, old.words, replacing: old.memoryID)
            }
            try reopen(db, id)
        }
        try db.execute(sql: "UPDATE change_set SET undo_state = 'undone' WHERE id = ?", arguments: [changeSetID])
        return UndoResult(changeSetID: changeSetID, state: .undone, keptFields: [], recordedChangeSetID: nil)
    }

    /// The schema never clears `expired_at`, so the row is written again with its id, its sources and its answers.
    private static func reopen(_ db: Database, _ id: String) throws {
        let columns = """
            memory_id, kind, words, made, taint, valid_from, from_precision, from_zone, valid_to, to_precision,
            to_zone, recorded_at, replace_answered
            """
        let copy = LocalStore.newID()
        let replies = try String.fetchAll(
            db, sql: "SELECT reply_id FROM ask_reply_memory WHERE version_id = ?", arguments: [id])
        // Through a copy that stays expired, because one memory has one open row and sources need a version.
        try db.execute(
            sql:
                "INSERT INTO memory (id, \(columns), expired_at) SELECT ?, \(columns), expired_at FROM memory WHERE id = ?",
            arguments: [copy, id])
        try MemoryStore.copySources(db, from: id, to: copy)
        try db.execute(sql: "DELETE FROM memory WHERE id = ?", arguments: [id])
        try db.execute(
            sql: "INSERT INTO memory (id, \(columns)) SELECT ?, \(columns) FROM memory WHERE id = ?",
            arguments: [id, copy])
        try MemoryStore.copySources(db, from: copy, to: id)
        try db.execute(sql: "DELETE FROM memory WHERE id = ?", arguments: [copy])
        for reply in replies {
            try db.execute(sql: "INSERT INTO ask_reply_memory VALUES (?, ?)", arguments: [reply, id])
        }
    }
}
