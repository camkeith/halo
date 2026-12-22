import Foundation
import GRDB

/// The personalization rows the change journal can restore. The raw value is the `change_field.object_kind` and
/// the table name.
enum PersonalizationKind: String, CaseIterable, Sendable {
    case dictionaryEntry = "dictionary_entry"
    case dictionaryAlias = "dictionary_alias"
    case snippet
    case learnCandidate = "learn_candidate"
    case vocabularyTombstone = "vocabulary_tombstone"

    var table: String { rawValue }
}

/// Journaled personalization writes (add-personalization D2, D16): each changed row is one `change_field` row
/// whose `before_value` and `after_value` hold the whole row as JSON. Undo restores what later edits left alone.
struct PersonalizationJournal {
    struct Change: Equatable {
        var kind: PersonalizationKind
        var id: String
        var before: String?
        var after: String?
    }

    private(set) var changes: [Change] = []

    /// Records the row's value before and after `body` changes it. A row that ends as it began is not recorded.
    mutating func track(
        _ db: Database, _ kind: PersonalizationKind, id: String, _ body: () throws -> Void
    ) throws {
        let before = try Self.snapshot(db, kind, id: id)
        try body()
        let after = try Self.snapshot(db, kind, id: id)
        if before != after {
            changes.append(Change(kind: kind, id: id, before: before, after: after))
        }
    }

    /// Records and deletes one row. A missing row records nothing.
    mutating func delete(_ db: Database, _ kind: PersonalizationKind, id: String) throws {
        try track(db, kind, id: id) {
            try db.execute(sql: "DELETE FROM \(kind.table) WHERE id = ?", arguments: [id])
        }
    }

    /// Sets `trashed_at` on one live row. A missing or already trashed row records nothing.
    mutating func trash(_ db: Database, _ kind: PersonalizationKind, id: String, at stamp: String) throws {
        try track(db, kind, id: id) {
            try db.execute(
                sql: "UPDATE \(kind.table) SET trashed_at = ? WHERE id = ? AND trashed_at IS NULL",
                arguments: [stamp, id])
        }
    }

    /// Clears `trashed_at` on one trashed row. A missing or live row records nothing.
    mutating func untrash(_ db: Database, _ kind: PersonalizationKind, id: String) throws {
        try track(db, kind, id: id) {
            try db.execute(
                sql: "UPDATE \(kind.table) SET trashed_at = NULL WHERE id = ? AND trashed_at IS NOT NULL",
                arguments: [id])
        }
    }

    /// Writes one change set with a field row per recorded change. No change throws `invalidJournal`.
    func commit(
        _ db: Database, messageKey: String, author: ChangeAuthor, turnID: String?, createdAt: String
    ) throws -> String {
        guard !changes.isEmpty, ChangeMessage.personalizationKeys.contains(messageKey) else {
            throw StoreError.invalidJournal
        }
        let setID = UUID().uuidString.lowercased()
        let seq = try Int.fetchOne(db, sql: "SELECT COALESCE(MAX(seq), 0) + 1 FROM change_set") ?? 1
        let pin: String? = author == .agent ? try ChangeJournal.pinUntil(createdAt) : nil
        try db.execute(
            sql: """
                INSERT INTO change_set (
                  id, seq, created_at, author, turn_id, message_key, message_refs, undo_state, pin_until
                ) VALUES (?, ?, ?, ?, ?, ?, '[]', 'available', ?)
                """,
            arguments: [setID, seq, createdAt, author.rawValue, turnID, messageKey, pin]
        )
        for change in changes {
            try db.execute(
                sql: """
                    INSERT INTO change_field (
                      id, change_set_id, object_kind, object_id, field_name, before_value, after_value
                    ) VALUES (?, ?, ?, ?, 'row', ?, ?)
                    """,
                arguments: [
                    UUID().uuidString.lowercased(), setID, change.kind.rawValue, change.id, change.before,
                    change.after,
                ]
            )
        }
        return setID
    }

    /// True when the set's fields are personalization rows. A set that mixes them with notes is invalid.
    static func isPersonalization(_ db: Database, changeSetID: String) throws -> Bool {
        let kinds = try String.fetchSet(
            db, sql: "SELECT DISTINCT object_kind FROM change_field WHERE change_set_id = ?",
            arguments: [changeSetID])
        let known = Set(PersonalizationKind.allCases.map(\.rawValue))
        let personal = kinds.filter { known.contains($0) }
        if personal.isEmpty { return false }
        guard personal.count == kinds.count else { throw StoreError.invalidJournal }
        return true
    }

    /// Reverts the set as far as later edits allow, like the note journal: an added row is deleted only while it
    /// still holds what the set wrote (usage counts aside) and, for an entry, has no alias the set did not add; an
    /// edited column is written back only while it still holds the set's value; removed rows are inserted again.
    /// Parents are inserted before their aliases. Returns what was kept: the column names, or the table name of a
    /// kept row. The caller marks the set undone.
    static func revert(_ db: Database, changeSetID: String, at stamp: String) throws -> [String] {
        let rows = try Row.fetchAll(
            db,
            sql: """
                SELECT object_kind, object_id, before_value, after_value FROM change_field
                WHERE change_set_id = ? ORDER BY rowid
                """,
            arguments: [changeSetID]
        )
        let changes = try rows.map { row -> Change in
            let raw: String = row["object_kind"]
            guard let kind = PersonalizationKind(rawValue: raw) else { throw StoreError.invalidJournal }
            return Change(kind: kind, id: row["object_id"], before: row["before_value"], after: row["after_value"])
        }
        var kept: [String] = []
        var returned: [(kind: PersonalizationKind, id: String)] = []
        func keep(_ name: String) {
            if !kept.contains(name) { kept.append(name) }
        }
        let added = changes.filter { $0.before == nil && $0.after != nil }
        let edited = changes.filter { $0.before != nil && $0.after != nil }
        let removed = changes.filter { $0.before != nil && $0.after == nil }
        // Aliases go before their entries, so an entry left with aliases is one a later edit gave them.
        for change in added.sorted(by: { rank($0.kind) > rank($1.kind) }) {
            guard let after = change.after, let current = try currentValues(db, change.kind, id: change.id) else {
                continue
            }
            let wrote = try decode(after)
            let unchanged = current.keys.allSatisfy { column in
                if usageColumns(change.kind).contains(column) { return true }
                // Rows written before `trashed_at` existed omit it. Null and a missing key are the same live row.
                if column == "trashed_at" {
                    return (current[column] ?? .null) == (wrote[column] ?? .null)
                }
                return current[column] == wrote[column]
            }
            var hasOtherAliases = false
            if change.kind == .dictionaryEntry {
                hasOtherAliases =
                    try Bool.fetchOne(
                        db,
                        sql: """
                            SELECT EXISTS (
                              SELECT 1 FROM dictionary_alias WHERE entry_id = ? AND trashed_at IS NULL
                            )
                            """,
                        arguments: [change.id]) ?? false
            }
            guard unchanged, !hasOtherAliases else {
                keep(change.kind.table)
                continue
            }
            // Nothing can bring this row back: an undone set writes nothing, so there is no Redo, and an edit of a missing
            // row is skipped. Its copies go now, because a row the owner added names no dictation to erase them with.
            try PersonalizationTrash.erase(db, change.kind, id: change.id)
        }
        for change in edited.reversed() {
            guard let before = change.before, let after = change.after else { continue }
            let old = try decode(before)
            let wrote = try decode(after)
            let columns = old.keys.sorted().filter { $0 != "id" && old[$0] != wrote[$0] }
            guard let current = try currentValues(db, change.kind, id: change.id) else {
                keep(change.kind.table)
                continue
            }
            var restore: [String] = []
            for column in columns {
                if current[column] == wrote[column] { restore.append(column) } else { keep(column) }
            }
            if restore.contains("trashed_at"), (old["trashed_at"] ?? .null) == .null,
                try liveKeyTaken(db, change.kind, values: old, id: change.id)
            {
                // A candidate dictation recorded again while this one was in Trash keeps the higher count.
                if change.kind == .learnCandidate {
                    _ = try mergedIntoExisting(db, change.kind, values: old)
                }
                try confirmLive(db, change.kind, values: old)
                keep("trashed_at")
                restore.removeAll { $0 == "trashed_at" }
            }
            guard !restore.isEmpty else { continue }
            if restore.contains("folded") { try requireFreeKey(db, change.kind, values: old, id: change.id) }
            let assignments = restore.map { "\(quote($0)) = ?" }.joined(separator: ", ")
            var arguments = StatementArguments(restore.map { old[$0]?.databaseValue ?? .null })
            arguments += [change.id]
            try db.execute(
                sql: "UPDATE \(change.kind.table) SET \(assignments) WHERE id = ?", arguments: arguments)
            if restore.contains("trashed_at"), (old["trashed_at"] ?? .null) == .null {
                returned.append((change.kind, change.id))
            }
        }
        for change in removed.sorted(by: { rank($0.kind) < rank($1.kind) }) {
            guard let before = change.before else { continue }
            let values = try decode(before)
            try requireFreeKey(db, change.kind, values: values, id: change.id)
            guard try !mergedIntoExisting(db, change.kind, values: values) else {
                try confirmLive(db, change.kind, values: values)
                continue
            }
            let columns = values.keys.sorted()
            let names = columns.map(quote).joined(separator: ", ")
            let marks = Array(repeating: "?", count: columns.count).joined(separator: ", ")
            try db.execute(
                sql: "INSERT INTO \(change.kind.table) (\(names)) VALUES (\(marks))",
                arguments: StatementArguments(columns.map { values[$0]?.databaseValue ?? .null })
            )
            returned.append((change.kind, change.id))
        }
        try LearnedSources.undoBroughtBack(db, returned, at: stamp)
        return kept
    }

    /// Columns dictation writes without a change set (D14): a use is not an edit, so it never blocks an Undo.
    private static func usageColumns(_ kind: PersonalizationKind) -> Set<String> {
        switch kind {
        case .dictionaryEntry: ["hit_count", "last_used_at"]
        case .snippet: ["use_count"]
        case .learnCandidate: ["count", "last_seen_at"]
        case .dictionaryAlias, .vocabularyTombstone: []
        }
    }

    private static func currentValues(
        _ db: Database, _ kind: PersonalizationKind, id: String
    ) throws -> [String: StoredValue]? {
        try snapshot(db, kind, id: id).map(decode)
    }

    /// The whole row as sorted-key JSON, or nil when there is no row.
    static func snapshot(_ db: Database, _ kind: PersonalizationKind, id: String) throws -> String? {
        guard let row = try Row.fetchOne(db, sql: "SELECT * FROM \(kind.table) WHERE id = ?", arguments: [id])
        else { return nil }
        var values: [String: StoredValue] = [:]
        for (column, value) in row {
            values[column] = try StoredValue(value)
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let text = String(data: try encoder.encode(values), encoding: .utf8) else {
            throw StoreError.invalidJournal
        }
        return text
    }

    static func decode(_ json: String) throws -> [String: StoredValue] {
        do {
            return try JSONDecoder().decode([String: StoredValue].self, from: Data(json.utf8))
        } catch {
            throw StoreError.invalidJournal
        }
    }

    /// A restored entry or snippet whose key another row now holds would break the unique index. That row's
    /// term (or trigger) is named, so the caller can say which entry is in the way.
    private static func requireFreeKey(
        _ db: Database, _ kind: PersonalizationKind, values: [String: StoredValue], id: String
    ) throws {
        let column: String
        switch kind {
        case .dictionaryEntry: column = "term"
        case .snippet: column = "trigger_phrase"
        default: return
        }
        guard case .text(let folded) = values["folded"] else { return }
        if let existing = try String.fetchOne(
            db,
            sql: "SELECT \(column) FROM \(kind.table) WHERE folded = ? AND id != ? AND trashed_at IS NULL",
            arguments: [folded, id])
        {
            throw StoreError.duplicate(existingTerm: existing)
        }
    }

    /// Undo asked for a word or spelling that is already back, learned again meanwhile: the live one stays for good
    /// (add-small-requests D2).
    private static func confirmLive(
        _ db: Database, _ kind: PersonalizationKind, values: [String: StoredValue]
    ) throws {
        guard case .text(let folded) = values["folded"] else { return }
        let live: String?
        switch kind {
        case .dictionaryEntry:
            live = try String.fetchOne(
                db, sql: "SELECT id FROM dictionary_entry WHERE folded = ? AND trashed_at IS NULL", arguments: [folded])
        case .dictionaryAlias:
            guard case .text(let entry) = values["entry_id"] else { return }
            live = try String.fetchOne(
                db,
                sql: """
                    SELECT dictionary_alias.id FROM dictionary_alias
                    JOIN dictionary_entry ON dictionary_entry.id = entry_id
                    WHERE dictionary_alias.folded = ? AND dictionary_alias.trashed_at IS NULL
                      AND dictionary_entry.trashed_at IS NULL
                      AND dictionary_entry.folded = (SELECT folded FROM dictionary_entry WHERE id = ?)
                    """,
                arguments: [folded, entry])
        case .snippet, .vocabularyTombstone, .learnCandidate: return
        }
        if let live { try LearnedSources.confirm(db, kind, id: live) }
    }

    /// True when putting this row back would collide with a live key, or put a spelling under a trashed word whose key
    /// another word holds. A trashed row does not count.
    private static func liveKeyTaken(
        _ db: Database, _ kind: PersonalizationKind, values: [String: StoredValue], id: String
    ) throws -> Bool {
        func text(_ column: String) -> String? {
            if case .text(let value) = values[column] { value } else { nil }
        }
        switch kind {
        case .dictionaryEntry, .snippet:
            guard let folded = text("folded") else { return false }
            return try Bool.fetchOne(
                db,
                sql: "SELECT EXISTS (SELECT 1 FROM \(kind.table) WHERE folded = ? AND id != ? AND trashed_at IS NULL)",
                arguments: [folded, id]) ?? false
        case .dictionaryAlias:
            guard let entry = text("entry_id"), let folded = text("folded") else { return false }
            return try Bool.fetchOne(
                db,
                sql: """
                    SELECT EXISTS (
                      SELECT 1 FROM dictionary_alias
                      WHERE entry_id = ? AND folded = ? AND id != ? AND trashed_at IS NULL
                    ) OR EXISTS (
                      SELECT 1 FROM dictionary_entry old JOIN dictionary_entry live ON live.folded = old.folded
                      WHERE old.id = ? AND old.trashed_at IS NOT NULL AND live.trashed_at IS NULL
                    )
                    """,
                arguments: [entry, folded, id, entry]) ?? false
        case .vocabularyTombstone:
            guard let span = text("span_folded"), let term = text("term_folded") else { return false }
            return try Bool.fetchOne(
                db,
                sql: """
                    SELECT EXISTS (
                      SELECT 1 FROM vocabulary_tombstone
                      WHERE span_folded = ? AND term_folded = ? AND id != ? AND trashed_at IS NULL
                    )
                    """,
                arguments: [span, term, id]) ?? false
        case .learnCandidate:
            guard let wrong = text("wrong_folded"), let right = text("right_text") else { return false }
            return try Bool.fetchOne(
                db,
                sql: """
                    SELECT EXISTS (
                      SELECT 1 FROM learn_candidate
                      WHERE wrong_folded = ? AND right_text = ? AND id != ? AND trashed_at IS NULL
                    )
                    """,
                arguments: [wrong, right, id]) ?? false
        }
    }

    /// A removed alias, tombstone or candidate whose unique pair was recreated since (dictation records candidates
    /// and tombstones on its own) is not inserted again: the row that exists stands, a candidate keeps the higher
    /// count and stays dismissed if either was, and an alias whose entry is gone is dropped. True when the row is
    /// not to be inserted.
    private static func mergedIntoExisting(
        _ db: Database, _ kind: PersonalizationKind, values: [String: StoredValue]
    ) throws -> Bool {
        func text(_ column: String) -> String? {
            if case .text(let value) = values[column] { value } else { nil }
        }
        func integer(_ column: String) -> Int64 {
            if case .integer(let value) = values[column] { value } else { 0 }
        }
        switch kind {
        case .dictionaryEntry, .snippet:
            return false
        case .dictionaryAlias:
            guard let entry = text("entry_id"), let folded = text("folded") else { return false }
            let entryExists =
                try Bool.fetchOne(
                    db, sql: "SELECT EXISTS (SELECT 1 FROM dictionary_entry WHERE id = ?)", arguments: [entry]) ?? false
            let pairExists =
                try Bool.fetchOne(
                    db,
                    sql: """
                        SELECT EXISTS (
                          SELECT 1 FROM dictionary_alias
                          WHERE entry_id = ? AND folded = ? AND trashed_at IS NULL
                        )
                        """,
                    arguments: [entry, folded]) ?? false
            return !entryExists || pairExists
        case .vocabularyTombstone:
            guard let span = text("span_folded"), let term = text("term_folded") else { return false }
            return try Bool.fetchOne(
                db,
                sql: """
                    SELECT EXISTS (
                      SELECT 1 FROM vocabulary_tombstone
                      WHERE span_folded = ? AND term_folded = ? AND trashed_at IS NULL
                    )
                    """,
                arguments: [span, term]) ?? false
        case .learnCandidate:
            guard let wrong = text("wrong_folded"), let right = text("right_text"),
                try Bool.fetchOne(
                    db,
                    sql: """
                        SELECT EXISTS (
                          SELECT 1 FROM learn_candidate
                          WHERE wrong_folded = ? AND right_text = ? AND trashed_at IS NULL
                        )
                        """,
                    arguments: [wrong, right]) ?? false
            else { return false }
            try db.execute(
                sql: """
                    UPDATE learn_candidate SET count = max(count, ?), dismissed = max(dismissed, ?)
                    WHERE wrong_folded = ? AND right_text = ? AND trashed_at IS NULL
                    """,
                arguments: [integer("count"), integer("dismissed"), wrong, right])
            return true
        }
    }

    private static func rank(_ kind: PersonalizationKind) -> Int {
        kind == .dictionaryEntry ? 0 : 1
    }

    private static func quote(_ column: String) -> String {
        "\"" + column.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }
}

/// One stored column value. Personalization tables hold only text, integers and nulls.
enum StoredValue: Codable, Equatable, Sendable {
    case text(String)
    case integer(Int64)
    case null

    init(_ value: DatabaseValue) throws {
        switch value.storage {
        case .null: self = .null
        case .int64(let number): self = .integer(number)
        case .string(let text): self = .text(text)
        case .double, .blob: throw StoreError.invalidJournal
        }
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let number = try? container.decode(Int64.self) {
            self = .integer(number)
        } else {
            self = .text(try container.decode(String.self))
        }
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .text(let text): try container.encode(text)
        case .integer(let number): try container.encode(number)
        case .null: try container.encodeNil()
        }
    }

    var databaseValue: DatabaseValue {
        switch self {
        case .text(let text): text.databaseValue
        case .integer(let number): number.databaseValue
        case .null: .null
        }
    }
}

/// Erases dictionary and snippet rows that are already in Trash, and the copies of those rows the change
/// journal kept. Not undoable: the trash change set edits `trashed_at`, so a missing row stays missing.
enum PersonalizationTrash {
    private static let tables = [
        "dictionary_alias", "dictionary_entry", "snippet", "learn_candidate", "vocabulary_tombstone",
    ]

    /// Deletes every trashed personalization row, or only those trashed at or before `cutoff`. Returns how many
    /// rows the deletes reported. Alias rows of a deleted word are included, because the word's foreign key
    /// would remove them without visiting their journal rows.
    static func purgeAll(_ db: Database, cutoff: String?) throws -> Int {
        var doomed: [String: [String]] = [:]
        for table in tables {
            let ids: [String]
            if let cutoff {
                ids = try String.fetchAll(
                    db,
                    sql: "SELECT id FROM \(table) WHERE trashed_at IS NOT NULL AND trashed_at <= ?",
                    arguments: [cutoff])
            } else {
                ids = try String.fetchAll(db, sql: "SELECT id FROM \(table) WHERE trashed_at IS NOT NULL")
            }
            doomed[table] = ids
        }
        let entryIDs = doomed["dictionary_entry"] ?? []
        if !entryIDs.isEmpty {
            var aliases = Set(doomed["dictionary_alias"] ?? [])
            for slice in slices(entryIDs, size: 400) {
                let marks = Array(repeating: "?", count: slice.count).joined(separator: ", ")
                let more = try String.fetchAll(
                    db,
                    sql: "SELECT id FROM dictionary_alias WHERE entry_id IN (\(marks))",
                    arguments: StatementArguments(slice))
                aliases.formUnion(more)
            }
            doomed["dictionary_alias"] = aliases.sorted()
        }
        for table in tables {
            try scrubJournal(db, kind: table, ids: doomed[table] ?? [])
        }
        var count = 0
        for table in tables {
            let ids = doomed[table] ?? []
            guard !ids.isEmpty else { continue }
            for slice in slices(ids, size: 400) {
                let marks = Array(repeating: "?", count: slice.count).joined(separator: ", ")
                try db.execute(
                    sql: "DELETE FROM \(table) WHERE id IN (\(marks))",
                    arguments: StatementArguments(slice))
                count += db.changesCount
            }
        }
        return count
    }

    /// Deletes one trashed row. A word's spellings go with it. A live or missing row deletes nothing.
    static func purgeOne(_ db: Database, id: String, kind: TrashKind) throws -> Bool {
        let table: PersonalizationKind
        switch kind {
        case .word: table = .dictionaryEntry
        case .spelling: table = .dictionaryAlias
        case .suggestion: table = .learnCandidate
        case .snippet: table = .snippet
        case .note, .meeting, .heard, .chat, .dictation: return false
        }
        guard
            try String.fetchOne(
                db, sql: "SELECT id FROM \(table.table) WHERE id = ? AND trashed_at IS NOT NULL", arguments: [id])
                != nil
        else { return false }
        return try erase(db, table, id: id)
    }

    /// Deletes one row, live or not, and clears its journal copies. A word's spellings go with it.
    @discardableResult
    static func erase(_ db: Database, _ kind: PersonalizationKind, id: String) throws -> Bool {
        if kind == .dictionaryEntry {
            let aliases = try String.fetchAll(
                db, sql: "SELECT id FROM dictionary_alias WHERE entry_id = ?", arguments: [id])
            try scrubJournal(db, kind: "dictionary_alias", ids: aliases)
        }
        try scrubJournal(db, kind: kind.table, ids: [id])
        try db.execute(sql: "DELETE FROM \(kind.table) WHERE id = ?", arguments: [id])
        return db.changesCount > 0
    }

    private static func slices(_ ids: [String], size: Int) -> [[String]] {
        var result: [[String]] = []
        var start = 0
        while start < ids.count {
            let end = min(start + size, ids.count)
            result.append(Array(ids[start..<end]))
            start = end
        }
        return result
    }

    /// Clears the row JSON the journal stored for these ids. The change set remains, without the words.
    private static func scrubJournal(_ db: Database, kind: String, ids: [String]) throws {
        for slice in slices(ids, size: 400) {
            let marks = Array(repeating: "?", count: slice.count).joined(separator: ", ")
            try db.execute(
                sql: """
                    UPDATE change_field SET before_value = NULL, after_value = NULL
                    WHERE object_kind = ? AND object_id IN (\(marks))
                    """,
                arguments: StatementArguments([kind] + slice))
        }
    }
}
