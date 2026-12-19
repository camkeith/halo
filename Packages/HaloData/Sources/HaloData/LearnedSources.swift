import GRDB

/// Forgets learned spellings with the dictations they came from (add-small-requests D2). Each newly learned row keeps
/// the ids of its dictations. Confirming a row by hand, or a dictation expiring on its own window, drops them, and the
/// row stays for good. Runs inside the caller's transaction and writes no change set of its own: the dictation's Undo
/// and Put Back bring the rows back with it.
enum LearnedSources {
    private struct Object: Hashable {
        var kind: PersonalizationKind
        var id: String
    }

    /// Adds a source to a row that was just learned, or to one that still has sources. Any other row is permanent.
    /// A dictation that history did not keep cannot be deleted later, so it is not a source.
    static func record(
        _ db: Database, _ kind: PersonalizationKind, id: String, isNew: Bool, dictationID: String?
    ) throws {
        guard let dictationID, try isReady(db), try isNew || hasSource(db, kind, id: id) else { return }
        try db.execute(
            sql: """
                INSERT OR IGNORE INTO learned_source (object_kind, object_id, dictation_id)
                SELECT ?, ?, id FROM dictation WHERE id = ? AND trashed_at IS NULL
                """,
            arguments: [kind.rawValue, id, dictationID])
    }

    /// A promoted suggestion's dictations, which its word and spelling take over.
    static func dictations(_ db: Database, _ kind: PersonalizationKind, id: String) throws -> [String] {
        guard try isReady(db) else { return [] }
        return try String.fetchAll(
            db, sql: "SELECT dictation_id FROM learned_source WHERE object_kind = ? AND object_id = ?",
            arguments: [kind.rawValue, id])
    }

    /// The owner added, edited, starred, taught or put back this row: it no longer depends on any dictation.
    static func confirm(_ db: Database, _ kind: PersonalizationKind, id: String) throws {
        guard try isReady(db) else { return }
        try db.execute(
            sql: "DELETE FROM learned_source WHERE object_kind = ? AND object_id = ?", arguments: [kind.rawValue, id])
    }

    /// After dictations entered or left Trash: a row whose dictations are all in Trash goes there too, and a row this
    /// put there comes back when one of them does, unless its key was taken meanwhile.
    static func follow(_ db: Database, dictationIDs: [String], at stamp: String) throws {
        try follow(db, objects(db, dictationIDs: dictationIDs), at: stamp)
    }

    private static func follow(_ db: Database, _ objects: [Object], at stamp: String) throws {
        // Spellings before words, so a word whose other spellings stay is kept.
        for object in objects.reversed() {
            guard try !hasLiveDictation(db, object), try hasNoSpelling(db, object) else { continue }
            try db.execute(
                sql: "UPDATE \(object.kind.table) SET trashed_at = ? WHERE id = ? AND trashed_at IS NULL",
                arguments: [stamp, object.id])
            guard db.changesCount > 0 else { continue }
            try db.execute(
                sql: "UPDATE learned_source SET forgotten_at = ? WHERE object_kind = ? AND object_id = ?",
                arguments: [stamp, object.kind.rawValue, object.id])
        }
        for object in objects {
            guard try hasLiveDictation(db, object),
                let forgotten = try String.fetchOne(
                    db,
                    sql: """
                        SELECT forgotten_at FROM learned_source
                        WHERE object_kind = ? AND object_id = ? AND forgotten_at IS NOT NULL LIMIT 1
                        """,
                    arguments: [object.kind.rawValue, object.id])
            else { continue }
            // A key taken meanwhile leaves the row in Trash, where the owner can still see it.
            let word =
                object.kind == .dictionaryAlias
                ? " AND entry_id IN (SELECT id FROM dictionary_entry WHERE trashed_at IS NULL)" : ""
            try db.execute(
                sql:
                    "UPDATE OR IGNORE \(object.kind.table) SET trashed_at = NULL WHERE id = ? AND trashed_at = ?\(word)",
                arguments: [object.id, forgotten])
            try db.execute(
                sql: "UPDATE learned_source SET forgotten_at = NULL WHERE object_kind = ? AND object_id = ?",
                arguments: [object.kind.rawValue, object.id])
        }
    }

    /// Before dictation rows are deleted. One the owner deleted (`erasing`, or already in Trash) takes the rows only it
    /// taught, erased with their journal copies. One that reached its own window confirms them instead.
    static func willDelete(_ db: Database, dictationIDs: [String], erasing: Bool, at stamp: String) throws {
        var erased: [String] = []
        for id in dictationIDs {
            let trashed = try Bool.fetchOne(
                db, sql: "SELECT trashed_at IS NOT NULL FROM dictation WHERE id = ?", arguments: [id])
            if erasing || trashed == true {
                erased.append(id)
            } else {
                for object in try objects(db, dictationIDs: [id]) { try confirm(db, object.kind, id: object.id) }
            }
        }
        let touched = try objects(db, dictationIDs: erased)
        guard !touched.isEmpty else { return }
        for id in erased {
            try db.execute(sql: "DELETE FROM learned_source WHERE dictation_id = ?", arguments: [id])
        }
        var left: [Object] = []
        for object in touched.reversed() {
            if try hasSource(db, object.kind, id: object.id) {
                left.append(object)
            } else if try hasNoSpelling(db, object) {
                try PersonalizationTrash.erase(db, object.kind, id: object.id)
            }
        }
        try follow(db, left.reversed(), at: stamp)
    }

    /// False only in a test library opened before v43.
    private static func isReady(_ db: Database) throws -> Bool { try db.tableExists("learned_source") }

    /// The words, then the spellings, then the suggestions these dictations taught.
    private static func objects(_ db: Database, dictationIDs: [String]) throws -> [Object] {
        guard !dictationIDs.isEmpty, try isReady(db) else { return [] }
        var found: Set<Object> = []
        for id in dictationIDs {
            for row in try Row.fetchAll(
                db, sql: "SELECT object_kind, object_id FROM learned_source WHERE dictation_id = ?", arguments: [id])
            {
                guard let kind = PersonalizationKind(rawValue: row["object_kind"]) else { continue }
                found.insert(Object(kind: kind, id: row["object_id"]))
            }
        }
        let order: [PersonalizationKind] = [.dictionaryEntry, .dictionaryAlias, .learnCandidate]
        return order.flatMap { kind in found.filter { $0.kind == kind }.sorted { $0.id < $1.id } }
    }

    private static func hasSource(_ db: Database, _ kind: PersonalizationKind, id: String) throws -> Bool {
        try !dictations(db, kind, id: id).isEmpty
    }

    private static func hasLiveDictation(_ db: Database, _ object: Object) throws -> Bool {
        try Bool.fetchOne(
            db,
            sql: """
                SELECT EXISTS (
                  SELECT 1 FROM learned_source JOIN dictation ON dictation.id = learned_source.dictation_id
                  WHERE object_kind = ? AND object_id = ? AND dictation.trashed_at IS NULL
                )
                """,
            arguments: [object.kind.rawValue, object.id]) ?? false
    }

    /// A word with a spelling that stays is not forgotten.
    private static func hasNoSpelling(_ db: Database, _ object: Object) throws -> Bool {
        guard object.kind == .dictionaryEntry else { return true }
        return try Bool.fetchOne(
            db,
            sql: "SELECT NOT EXISTS (SELECT 1 FROM dictionary_alias WHERE entry_id = ? AND trashed_at IS NULL)",
            arguments: [object.id]) ?? true
    }
}
