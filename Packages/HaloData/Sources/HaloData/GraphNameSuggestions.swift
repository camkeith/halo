import CryptoKit
import Foundation
import GRDB
import HaloCore

/// A name found on this Mac in a note or a finished meeting. It is never linked until the owner adds it.
public struct GraphDetectedName: Equatable, Sendable {
    public let kind: GraphOwnerIdentity.Kind
    public let range: Range<Int>

    public init(kind: GraphOwnerIdentity.Kind, range: Range<Int>) {
        self.kind = kind
        self.range = range
    }
}

/// A name the owner has not added yet, with the places it came from.
public struct GraphNameSuggestion: Identifiable, Equatable, Sendable {
    public struct Source: Identifiable, Equatable, Sendable {
        /// The graph node of the note or meeting.
        public let id: String
        public let kind: GraphNodeSummary.Kind
        public let title: String?
        public let date: Date
    }

    public let id: String
    public let name: String
    /// A few words around it in the newest source.
    public let context: String
    public let kind: GraphOwnerIdentity.Kind
    /// The newest places, at most three.
    public let sources: [Source]
    public let sourceCount: Int
}

extension LocalStore {
    /// Off erases every name found so far and stops looking. On reads the notes and meetings again. The app calls
    /// this at each launch too, so a switch changed while the library was closed still takes effect.
    public func setFindsGraphNames(_ on: Bool) async throws {
        try await exclusive {
            self.findsGraphNames = on
            try await self.write { db in
                if on {
                    guard try Bool.fetchOne(db, sql: "SELECT EXISTS(SELECT 1 FROM graph_name_scan)") == false
                    else { return }
                    for table in ["graph_note_seed", "graph_meeting_seed"] {
                        try db.execute(
                            sql: "INSERT INTO \(table)(id) VALUES (1) ON CONFLICT(id) DO UPDATE SET after_id=''")
                    }
                } else {
                    try db.execute(sql: "DELETE FROM graph_name_candidate")
                    try db.execute(sql: "DELETE FROM graph_name_scan")
                    try db.execute(sql: "DELETE FROM graph_name_dismissal")
                }
            }
        }
    }

    /// Up to `limit` names, the ones in the most notes and meetings first. The words are read from the live sources.
    public func graphNameSuggestions(scope: GraphEvidenceScope, limit: Int = 12) async throws -> [GraphNameSuggestion] {
        guard findsGraphNames, scope.ownerIdentities, limit > 0 else { return [] }
        let generation = try await vaultExportGeneration()
        let result = try await read { db in
            try GraphSuggestionJournal.suggestions(db, scope: scope, limit: min(20, limit))
        }
        guard try await vaultExportGeneration() == generation else { throw StoreError.conflict }
        return result
    }

    /// Adds the person or company. Undo takes it back. A person's lone first name is confirmed as an alias, since a
    /// first name links nothing on its own.
    public func addGraphNameSuggestion(
        _ suggestion: GraphNameSuggestion, as kind: GraphOwnerIdentity.Kind, at time: Date
    ) async throws -> GraphIdentityEdit {
        let stamp = StoreTime.retrievalStamp(from: time)
        return try await exclusive {
            try await self.write { db in
                guard try GraphSuggestionJournal.isOpen(db, suggestion) else { throw StoreError.conflict }
                let name = try GraphIdentityJournal.validatedName(suggestion.name)
                let created = try GraphIdentityJournal.create(db, kind: kind, name: name, stamp: stamp)
                var sets = [created.changeSetID]
                if kind == .person, !GraphResolver.nameKey(name).contains(" ") {
                    sets.append(try GraphAliasJournal.add(db, name, to: created.identity, stamp: stamp))
                }
                let set = try GraphBundleJournal.record(
                    db, sets: sets, subject: created.identity.id, message: "graph.suggestion.add", stamp: stamp)
                for source in try GraphSuggestionJournal.sources(db, hash: suggestion.id) {
                    try GraphWorkPriority.raise(db, source: source)
                }
                return GraphIdentityEdit(identity: created.identity, changeSetID: set)
            }
        }
    }

    /// Confirms the found spelling as another name of someone already in People or Companies.
    public func confirmGraphNameSuggestion(
        _ suggestion: GraphNameSuggestion, means owner: GraphOwnerIdentity, at time: Date
    ) async throws -> String {
        let stamp = StoreTime.retrievalStamp(from: time)
        return try await exclusive {
            try await self.write { db in
                guard try GraphSuggestionJournal.isOpen(db, suggestion) else { throw StoreError.conflict }
                let set = try GraphAliasJournal.add(
                    db, GraphIdentityJournal.validatedName(suggestion.name), to: owner, stamp: stamp)
                for source in try GraphSuggestionJournal.sources(db, hash: suggestion.id) {
                    try GraphWorkPriority.raise(db, source: source)
                }
                return set
            }
        }
    }

    public func dismissGraphNameSuggestion(_ suggestion: GraphNameSuggestion, at time: Date) async throws -> String {
        try await exclusive {
            try await self.write { db in
                guard try GraphSuggestionJournal.isOpen(db, suggestion) else { throw StoreError.conflict }
                return try GraphSuggestionJournal.record(
                    db, hash: suggestion.id, dismissed: true, message: "graph.suggestion.dismiss",
                    stamp: StoreTime.string(from: time))
            }
        }
    }

    /// Changes that can alter the Inbox or the suggestions.
    public func observeGraphReviewChanges() throws -> AsyncThrowingStream<UUID, Error> {
        try observeLibrary { db in
            for table in [
                "graph_review", "graph_name_choice", "graph_name_candidate", "graph_name_dismissal",
                "graph_identity_revision", "graph_alias_revision", "entity", "note", "meeting", "suppression",
                "distinct_pair", "entity_alias",
            ] {
                try db.registerAccess(to: Table<Row>(table))
            }
            return UUID()
        }
    }

    /// Whether notes or meetings still wait to be read for names.
    public func graphNamesPending() async throws -> Bool {
        try await read { db in
            try Bool.fetchOne(
                db,
                sql: """
                    SELECT EXISTS(SELECT 1 FROM graph_work WHERE kind IN ('note','meeting'))
                        OR EXISTS(SELECT 1 FROM graph_note_seed) OR EXISTS(SELECT 1 FROM graph_meeting_seed)
                    """) == true
        }
    }

    func needsGraphNameScan(source: String, revision: String) async throws -> Bool {
        guard findsGraphNames else { return false }
        return try await read { db in
            try String.fetchOne(
                db, sql: "SELECT revision FROM graph_name_scan WHERE source_key=?", arguments: [source]) != revision
        }
    }

    /// Replaces the names found in one note or one meeting block while that exact text is still current.
    func publishGraphNames(
        _ found: [GraphSuggestionJournal.Found], in source: GraphEvidenceLocation.Source, text: String,
        mayProceed: @escaping @Sendable () -> Bool
    ) async throws {
        try Task.checkCancellation()
        try await exclusive {
            guard self.findsGraphNames else { return }
            try await self.write { db in
                guard mayProceed() else { throw CancellationError() }
                guard try GraphInboxJournal.text(db, of: source)?.utf8.elementsEqual(text.utf8) == true
                else { throw StoreError.conflict }
                try GraphSuggestionJournal.replace(db, found, in: source)
            }
        }
    }

    func finishGraphNameScan(
        source: String, revision: String, mayProceed: @escaping @Sendable () -> Bool
    ) async throws {
        try Task.checkCancellation()
        try await exclusive {
            guard self.findsGraphNames else { return }
            try await self.write { db in
                guard mayProceed() else { throw CancellationError() }
                try db.execute(
                    sql: """
                        INSERT INTO graph_name_scan(source_key,revision) SELECT ?1,?2
                        WHERE EXISTS (SELECT 1 FROM note WHERE ?1 GLOB 'note:*' AND id=substr(?1,6)
                                      AND current_version_id=?2 AND trashed_at IS NULL AND is_template=0)
                           OR EXISTS (SELECT 1 FROM meeting WHERE ?1 GLOB 'meeting:*' AND id=substr(?1,9)
                                      AND CAST(retrieval_revision AS TEXT)=?2 AND trashed_at IS NULL)
                        ON CONFLICT(source_key) DO UPDATE SET revision=excluded.revision
                        """, arguments: [source, revision])
                guard db.changesCount == 1 else { return }
                // Read to the end without these: a name that is gone needs no dismissal here.
                try db.execute(
                    sql: """
                        DELETE FROM graph_name_dismissal_source WHERE source_key=?1
                          AND name_hash NOT IN (SELECT name_hash FROM graph_name_candidate WHERE source_key=?1)
                        """, arguments: [source])
            }
        }
    }
}

enum GraphSuggestionJournal {
    static let objectKind = "graphNameSuggestion"
    private static let blockLimit = 64

    struct Found: Sendable {
        let hash: String
        let kind: GraphOwnerIdentity.Kind
        let isFullName: Bool
        let range: Range<Int>
        var occurrences: Int
    }

    static func hash(_ name: String) -> String {
        SHA256.hash(data: Data(GraphResolver.nameKey(name).utf8)).map { String(format: "%02x", $0) }.joined()
    }

    static func group(_ names: [GraphDetectedName], in text: String) -> [Found] {
        var order: [String] = []
        var groups: [String: Found] = [:]
        let count = text.utf16.count
        for name in names {
            guard name.range.lowerBound >= 0, name.range.upperBound <= count, !name.range.isEmpty,
                let indices = Range(NSRange(name.range), in: text),
                case let spelling = String(text[indices]), spelling.count <= 80,
                (try? GraphIdentityJournal.validatedName(spelling)) == spelling
            else { continue }
            let id = hash(spelling)
            if groups[id] == nil {
                guard order.count < blockLimit else { continue }
                order.append(id)
                groups[id] = Found(
                    hash: id, kind: name.kind, isFullName: GraphResolver.nameKey(spelling).contains(" "),
                    range: name.range, occurrences: 1)
            } else {
                groups[id]?.occurrences += 1
            }
        }
        return order.compactMap { groups[$0] }
    }

    static func replace(_ db: Database, _ found: [Found], in source: GraphEvidenceLocation.Source) throws {
        let revision: String
        let block: String
        switch source {
        case .note(_, let version, _): (revision, block) = (version, "")
        case .meeting(_, let number, let id, _): (revision, block) = (String(number), id)
        case .owner, .calendar: throw StoreError.invalidText
        }
        guard let key = source.nodeKey else { throw StoreError.invalidText }
        for name in found {
            try db.execute(
                sql: """
                    INSERT INTO graph_name_candidate(source_key,block_id,name_hash,revision,kind,full_name,occurrences,
                        start_utf16,end_utf16) VALUES (?,?,?,?,?,?,?,?,?)
                    ON CONFLICT(source_key,block_id,name_hash) DO UPDATE SET revision=excluded.revision,
                        kind=excluded.kind,occurrences=excluded.occurrences,
                        start_utf16=excluded.start_utf16,end_utf16=excluded.end_utf16
                    """,
                arguments: [
                    key, block, name.hash, revision, name.kind.rawValue, name.isFullName, name.occurrences,
                    name.range.lowerBound, name.range.upperBound,
                ])
        }
        let kept = String(decoding: try JSONEncoder().encode(found.map(\.hash)), as: UTF8.self)
        try db.execute(
            sql: """
                DELETE FROM graph_name_candidate WHERE source_key=? AND block_id=?
                  AND name_hash NOT IN (SELECT value FROM json_each(?))
                """, arguments: [key, block, kept])
    }

    static func sources(_ db: Database, hash: String) throws -> [String] {
        try String.fetchAll(
            db, sql: "SELECT DISTINCT source_key FROM graph_name_candidate WHERE name_hash=? LIMIT 64",
            arguments: [hash])
    }

    /// Names the owner already handled: every person and company, in Trash or merged too, and every other name, also
    /// one the owner removed. A record or a name taken back with Undo does not count, so it is offered again. The title
    /// of a calendar event is not a name the owner handled, even when it is a person's.
    private static func known(_ db: Database) throws -> Set<String> {
        let takenBack = try GraphIdentityJournal.takenBack(db)
        let rows = try Row.fetchAll(
            db,
            sql: """
                SELECT id AS entity_id,display_name AS name FROM entity WHERE kind<>'event'
                UNION SELECT entity_id,spelling FROM entity_alias
                UNION SELECT r.entity_id,r.spelling FROM graph_alias_revision r JOIN change_set c ON c.id=r.change_id
                WHERE r.active=1 AND c.undo_state<>'undone'
                """)
        return Set(rows.filter { !takenBack.contains($0["entity_id"]) }.map { GraphResolver.nameKey($0["name"]) })
    }

    static func isOpen(_ db: Database, _ suggestion: GraphNameSuggestion) throws -> Bool {
        guard hash(suggestion.name) == suggestion.id,
            try known(db).contains(GraphResolver.nameKey(suggestion.name)) == false
        else { return false }
        return try Bool.fetchOne(
            db,
            sql: """
                SELECT EXISTS(SELECT 1 FROM graph_name_candidate WHERE name_hash=?1)
                  AND NOT EXISTS(SELECT 1 FROM graph_name_dismissal WHERE name_hash=?1 AND dismissed=1)
                """, arguments: [suggestion.id]) == true
    }

    static func suggestions(_ db: Database, scope: GraphEvidenceScope, limit: Int) throws -> [GraphNameSuggestion] {
        let known = try known(db)
        // One-word names need two sightings: a single capitalized word is often not a name.
        let hashes = try String.fetchAll(
            db,
            sql: """
                SELECT name_hash FROM graph_name_candidate
                WHERE name_hash NOT IN (SELECT name_hash FROM graph_name_dismissal WHERE dismissed=1)
                GROUP BY name_hash HAVING max(full_name)=1 OR sum(occurrences)>=2
                ORDER BY count(DISTINCT source_key) DESC,max(full_name) DESC,sum(occurrences) DESC,name_hash LIMIT 200
                """)
        var result: [GraphNameSuggestion] = []
        var texts: [String: String] = [:]
        for hash in hashes {
            try Task.checkCancellation()
            if result.count == limit { break }
            if let suggestion = try suggestion(db, hash: hash, scope: scope, known: known, texts: &texts) {
                result.append(suggestion)
            }
        }
        // A first name beside its own full name is the same suggestion twice.
        let full = result.map { GraphResolver.nameKey($0.name) } + known
        return result.filter { item in
            let key = GraphResolver.nameKey(item.name)
            return key.contains(" ") || !full.contains { $0.hasPrefix(key + " ") }
        }
    }

    private static func suggestion(
        _ db: Database, hash: String, scope: GraphEvidenceScope, known: Set<String>, texts: inout [String: String]
    ) throws -> GraphNameSuggestion? {
        let rows = try Row.fetchAll(
            db,
            sql: """
                SELECT c.*,n.title AS note_title,n.created_at,g.title AS meeting_title,g.started_at
                FROM graph_name_candidate c
                LEFT JOIN note n ON c.source_key='note:'||n.id AND n.current_version_id=c.revision
                    AND n.trashed_at IS NULL AND n.is_template=0
                LEFT JOIN meeting g ON c.source_key='meeting:'||g.id AND CAST(g.retrieval_revision AS TEXT)=c.revision
                    AND g.state='done' AND g.trashed_at IS NULL
                WHERE c.name_hash=? AND coalesce(n.id,g.id) IS NOT NULL
                ORDER BY coalesce(g.started_at,n.created_at) DESC,c.source_key,c.block_id LIMIT 400
                """, arguments: [hash])
        var name: String?
        var context = ""
        var kinds: [String: Int] = [:]
        var occurrences = 0
        var sources: [GraphNameSuggestion.Source] = []
        var seen = Set<String>()
        for row in rows {
            let key: String = row["source_key"]
            let isNote = key.hasPrefix("note:")
            let id = String(key.dropFirst(isNote ? "note:".count : "meeting:".count))
            guard isNote ? scope.notes.contains(id) : scope.meetings.contains(id),
                let date = ((isNote ? row["created_at"] : row["started_at"]) as String?)
                    .flatMap(GraphEvidenceReader.graphDate)
            else { continue }
            if name == nil {
                let range: Range<Int> = row["start_utf16"]..<row["end_utf16"]
                let revision: String = row["revision"]
                let block: String = row["block_id"]
                let place = isNote ? revision : block
                if texts[place] == nil {
                    texts[place] = try GraphInboxJournal.text(
                        db,
                        of: isNote
                            ? .note(id: id, version: revision, range: range)
                            : .meeting(id: id, revision: Int(revision) ?? -1, block: block, range: range))
                }
                guard let text = texts[place], let indices = Range(NSRange(range), in: text),
                    case let spelling = String(text[indices]), self.hash(spelling) == hash
                else { continue }
                if known.contains(GraphResolver.nameKey(spelling)) { return nil }
                name = spelling
                context = GraphInboxJournal.excerpt(text, around: indices)
            }
            occurrences += row["occurrences"] as Int
            kinds[row["kind"], default: 0] += row["occurrences"] as Int
            if seen.insert(key).inserted, sources.count < 3 {
                sources.append(
                    .init(
                        id: key, kind: isNote ? .note : .meeting,
                        title: isNote ? row["note_title"] : row["meeting_title"], date: date))
            }
        }
        guard let name, GraphResolver.nameKey(name).contains(" ") || occurrences >= 2 else { return nil }
        let company = kinds[GraphOwnerIdentity.Kind.company.rawValue, default: 0]
        return GraphNameSuggestion(
            id: hash, name: name, context: context, kind: company > kinds["person", default: 0] ? .company : .person,
            sources: sources, sourceCount: seen.count)
    }

    static func record(_ db: Database, hash: String, dismissed: Bool, message: String, stamp: String) throws -> String {
        try db.execute(
            sql: """
                INSERT INTO graph_name_dismissal(name_hash,dismissed) VALUES (?,?)
                ON CONFLICT(name_hash) DO UPDATE SET dismissed=excluded.dismissed
                """, arguments: [hash, dismissed])
        return try ChangeJournal.insertSet(
            db, refs: "[{\"kind\":\"\(objectKind)\",\"id\":\"\(hash)\"}]", author: .owner, turnID: nil,
            messageKey: message, createdAt: stamp,
            fields: [
                ChangeJournal.Field(
                    kind: objectKind, objectID: hash, name: "dismissed", beforeValue: dismissed ? "0" : "1",
                    afterValue: dismissed ? "1" : "0")
            ])
    }

    static func undo(_ db: Database, set: String, stamp: String) throws -> UndoResult {
        guard
            let row = try Row.fetchOne(
                db, sql: "SELECT object_id,after_value FROM change_field WHERE change_set_id=? AND object_kind=?",
                arguments: [set, objectKind]),
            let after: String = row["after_value"]
        else { throw StoreError.invalidJournal }
        let hash: String = row["object_id"]
        let current = try Bool.fetchOne(
            db, sql: "SELECT dismissed FROM graph_name_dismissal WHERE name_hash=?", arguments: [hash])
        let inverse =
            current == (after == "1")
            ? try record(db, hash: hash, dismissed: after != "1", message: "graph.suggestion.undo", stamp: stamp) : nil
        try db.execute(sql: "UPDATE change_set SET undo_state='undone' WHERE id=?", arguments: [set])
        return UndoResult(
            changeSetID: set, state: .undone, keptFields: inverse == nil ? ["dismissed"] : [],
            recordedChangeSetID: inverse)
    }
}
