import GRDB

/// Where a learned pair came from (add-small-requests D2).
public enum LearnedOrigin: Sendable, Equatable {
    /// A dictation history keeps, by its library id. Deleting it forgets what only it taught; one already deleted
    /// teaches nothing.
    case dictation(String)
    /// A dictation that ran while history was off. It cannot be deleted later, so what it teaches stays. Callers say
    /// so; a missing row never means this.
    case notKept
}

/// Forgets learned spellings with the dictations they came from (add-small-requests D2). Each newly learned row keeps
/// the ids of its dictations. Confirming a row by hand, or a dictation expiring on its own window, drops them, and the
/// row stays for good. Runs inside the caller's transaction and writes no change set of its own: the dictation's Undo
/// and Put Back bring the rows back with it.
enum LearnedSources {
    private struct Object: Hashable {
        var kind: PersonalizationKind
        var id: String
    }

    /// What a learned row depends on.
    enum Source {
        case dictation(String)
        /// No dictation can take the row away.
        case permanent
    }

    /// The origin's source as of this transaction, or nil when its dictation was deleted or is in Trash: then nothing
    /// is learned. `pending` dictations are still in the journal, without a row here; `expired` ones ended on their
    /// own window in this process.
    static func source(
        _ db: Database, of origin: LearnedOrigin, pending: Bool, expired: Set<String>
    ) throws -> Source? {
        guard case .dictation(let id) = origin else { return .permanent }
        if let kept = try Bool.fetchOne(
            db, sql: "SELECT trashed_at IS NULL FROM dictation WHERE id = ?", arguments: [id])
        {
            return kept ? .dictation(id) : nil
        }
        if pending { return .dictation(id) }
        return expired.contains(id) ? .permanent : nil
    }

    /// Adds a source to a row that was just learned, or to one that still has sources. Any other row is permanent,
    /// and a permanent source makes it so.
    static func record(
        _ db: Database, _ kind: PersonalizationKind, id: String, isNew: Bool, from source: Source
    ) throws {
        switch source {
        case .permanent: try confirm(db, kind, id: id)
        case .dictation(let dictation):
            guard try isReady(db), try isNew || hasSource(db, kind, id: id) else { return }
            try db.execute(
                sql: "INSERT OR IGNORE INTO learned_source (object_kind, object_id, dictation_id) VALUES (?, ?, ?)",
                arguments: [kind.rawValue, id, dictation])
        }
    }

    /// Counts one sighting of a suggestion and returns its count. A dictation is one sighting, and one that was
    /// deleted or is in Trash is none, so a suggestion with sources counts those still kept.
    static func sight(_ db: Database, candidateID id: String, from source: Source, at stamp: String) throws -> Int {
        try countKept(db, candidateID: id)
        let sourced = try hasSource(db, .learnCandidate, id: id)
        try record(db, .learnCandidate, id: id, isNew: false, from: source)
        try db.execute(
            sql: "UPDATE learn_candidate SET count = count + ?, last_seen_at = ? WHERE id = ?",
            arguments: [try sourced && hasSource(db, .learnCandidate, id: id) ? 0 : 1, stamp, id])
        try countKept(db, candidateID: id)
        return try Int.fetchOne(db, sql: "SELECT count FROM learn_candidate WHERE id = ?", arguments: [id]) ?? 0
    }

    /// Sets a suggestion's count to its kept dictations. One without sources keeps the count it has.
    private static func countKept(_ db: Database, candidateID id: String) throws {
        guard try hasSource(db, .learnCandidate, id: id) else { return }
        try db.execute(
            sql: """
                UPDATE learn_candidate SET count = (
                  SELECT count(*) FROM learned_source LEFT JOIN dictation ON dictation.id = learned_source.dictation_id
                  WHERE object_kind = 'learn_candidate' AND object_id = learn_candidate.id
                    AND dictation.trashed_at IS NULL
                ) WHERE id = ?
                """,
            arguments: [id])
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

    /// Undo brought these rows back. The owner asked for the words and spellings, so they stay for good. A suggestion
    /// is only Halo's guess, so it keeps following its dictations.
    static func undoBroughtBack(
        _ db: Database, _ rows: [(kind: PersonalizationKind, id: String)], at stamp: String
    ) throws {
        for row in rows where row.kind != .learnCandidate { try confirm(db, row.kind, id: row.id) }
        let suggestions = rows.filter { $0.kind == .learnCandidate }.map { Object(kind: $0.kind, id: $0.id) }
        try follow(db, suggestions.filter { try hasSource(db, $0.kind, id: $0.id) }, at: stamp)
    }

    /// After dictations entered or left Trash: a row whose dictations are all in Trash goes there too, and a row this
    /// put there comes back when one of them does. When Halo or the owner added the same row meanwhile, that one takes
    /// over its dictations instead.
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
        for object in objects where object.kind == .learnCandidate {
            if try hasLiveDictation(db, object) { try countKept(db, candidateID: object.id) }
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
            try bringBack(db, object, forgottenAt: forgotten)
            try db.execute(
                sql: "UPDATE learned_source SET forgotten_at = NULL WHERE object_kind = ? AND object_id = ?",
                arguments: [object.kind.rawValue, object.id])
        }
    }

    private static func bringBack(_ db: Database, _ object: Object, forgottenAt stamp: String) throws {
        // Any other stamp is the owner's own removal, which stands.
        guard
            let row = try Row.fetchOne(
                db, sql: "SELECT * FROM \(object.kind.table) WHERE id = ? AND trashed_at = ?",
                arguments: [object.id, stamp])
        else { return }
        var entryID: String?
        let live: String?
        switch object.kind {
        case .dictionaryEntry:
            live = try String.fetchOne(
                db, sql: "SELECT id FROM dictionary_entry WHERE folded = ? AND trashed_at IS NULL",
                arguments: [row["folded"] as String])
        case .dictionaryAlias:
            // Its word, or the one added in its place.
            entryID = try String.fetchOne(
                db,
                sql: """
                    SELECT id FROM dictionary_entry WHERE trashed_at IS NULL
                      AND folded = (SELECT folded FROM dictionary_entry WHERE id = ?)
                    """,
                arguments: [row["entry_id"] as String])
            guard let entryID else { return }
            live = try String.fetchOne(
                db, sql: "SELECT id FROM dictionary_alias WHERE entry_id = ? AND folded = ? AND trashed_at IS NULL",
                arguments: [entryID, row["folded"] as String])
        case .learnCandidate:
            live = try String.fetchOne(
                db,
                sql: """
                    SELECT id FROM learn_candidate
                    WHERE wrong_folded = ? AND right_text = ? AND trashed_at IS NULL
                    """,
                arguments: [row["wrong_folded"] as String, row["right_text"] as String])
        case .snippet, .vocabularyTombstone: return
        }
        if let live {
            for dictation in try dictations(db, object.kind, id: object.id) {
                try record(db, object.kind, id: live, isNew: false, from: .dictation(dictation))
            }
            if object.kind == .learnCandidate { try countKept(db, candidateID: live) }
            return
        }
        if let entryID {
            try db.execute(
                sql: "UPDATE dictionary_alias SET entry_id = ? WHERE id = ?", arguments: [entryID, object.id])
        }
        try db.execute(
            sql: "UPDATE \(object.kind.table) SET trashed_at = NULL WHERE id = ?", arguments: [object.id])
    }

    /// Before dictation rows are deleted. One the owner deleted (`erasing`, or already in Trash) takes the rows only it
    /// taught, erased with their journal copies. One that reached its own window confirms them instead.
    static func willDelete(_ db: Database, dictationIDs: [String], erasing: Bool, at stamp: String) throws {
        var erased: [String] = []
        for id in dictationIDs {
            let trashed = try Bool.fetchOne(
                db, sql: "SELECT trashed_at IS NOT NULL FROM dictation WHERE id = ?", arguments: [id])
            try removeWritingSigns(db, dictationID: id, erasing: erasing || trashed == true)
            if erasing || trashed == true {
                erased.append(id)
            } else {
                for object in try objects(db, dictationIDs: [id]) {
                    if object.kind == .learnCandidate { try countKept(db, candidateID: object.id) }
                    try confirm(db, object.kind, id: object.id)
                }
            }
        }
        try MemorySources.willRemove(db, .dictations(erased))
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

    /// The words and spellings that `willDelete` erases with these dictations, for the question before it.
    static func wordsTaught(_ db: Database, onlyBy dictationIDs: [String]) throws -> [String] {
        let gone = try objects(db, dictationIDs: dictationIDs).filter {
            try Set(dictations(db, $0.kind, id: $0.id)).isSubset(of: dictationIDs)
        }
        let spellings = gone.filter { $0.kind == .dictionaryAlias }.map(\.id)
        var words: Set<String> = []
        var entries: Set<String> = []
        // Words come before their spellings. A word with a spelling that stays is not forgotten.
        for object in gone {
            switch object.kind {
            case .dictionaryEntry:
                let left = try String.fetchAll(
                    db, sql: "SELECT id FROM dictionary_alias WHERE entry_id = ? AND trashed_at IS NULL",
                    arguments: [object.id])
                guard left.allSatisfy(spellings.contains) else { continue }
                entries.insert(object.id)
                words.formUnion(
                    try String.fetchAll(
                        db, sql: "SELECT term FROM dictionary_entry WHERE id = ?", arguments: [object.id]))
            case .dictionaryAlias:
                let row = try Row.fetchOne(
                    db, sql: "SELECT entry_id, text FROM dictionary_alias WHERE id = ?", arguments: [object.id])
                if let row, !entries.contains(row["entry_id"]) { words.insert(row["text"]) }
            case .learnCandidate:
                words.formUnion(
                    try String.fetchAll(
                        db, sql: "SELECT right_text FROM learn_candidate WHERE id = ?", arguments: [object.id]))
            case .snippet, .vocabularyTombstone: continue
            }
        }
        return words.sorted()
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

    /// A source without a row here is a dictation still in the journal: it was neither deleted nor expired, which
    /// would have removed the source.
    private static func hasLiveDictation(_ db: Database, _ object: Object) throws -> Bool {
        try Bool.fetchOne(
            db,
            sql: """
                SELECT EXISTS (
                  SELECT 1 FROM learned_source LEFT JOIN dictation ON dictation.id = learned_source.dictation_id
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
