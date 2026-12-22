import CryptoKit
import Foundation
import GRDB
import HaloCore

/// One name in one note or meeting that several people or companies share. The owner says who it is.
public struct GraphInboxItem: Identifiable, Equatable, Sendable {
    public let id: String
    /// Where the name first appears in this source. An answer covers this name in the whole note or meeting.
    public let source: GraphEvidenceLocation.Source
    public let sourceTitle: String?
    /// The words as they are written there.
    public let name: String
    /// A few words around it, read from the live source.
    public let context: String
    public let candidates: [GraphOwnerIdentity]
    public let observedAt: Date
    fileprivate let decisions: [String: GraphNameDecision]

    public var nodeKey: String { source.nodeKey ?? "" }

    init(
        source: GraphEvidenceLocation.Source, name: String, candidates: [GraphOwnerIdentity], stamp: String,
        sourceTitle: String? = nil, context: String = "", decisions: [String: GraphNameDecision] = [:]
    ) throws {
        guard let date = StoreTime.retrievalDate(from: stamp) ?? StoreTime.date(from: stamp) else {
            throw StoreError.invalidText
        }
        let place: [String]
        switch source {
        case .note(let id, let version, let range):
            place = [id, version, String(range.lowerBound), String(range.upperBound)]
        case .meeting(let id, let revision, let block, let range):
            place = ["meeting", id, String(revision), block, String(range.lowerBound), String(range.upperBound)]
        case .owner: throw StoreError.invalidText
        }
        self.source = source
        self.sourceTitle = sourceTitle
        self.name = name
        self.context = context
        self.candidates = candidates.sorted { $0.id < $1.id }
        self.decisions = decisions
        observedAt = date
        let bytes = try JSONEncoder().encode(place + self.candidates.flatMap { [$0.id, $0.revision] })
        id = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }

    func enqueue(_ db: Database, stamp: String, taint: TaintLabel) throws {
        guard
            try String.fetchOne(db, sql: "SELECT dedup_key FROM graph_review WHERE dedup_key=?", arguments: [id]) == nil
        else { return }
        let member = LocalStore.newID()
        let lineage = LocalStore.newID()
        switch source {
        case .note(let note, let version, let range):
            try db.execute(
                sql: """
                    INSERT INTO graph_membership(id,kind,source_id,revision,start_utf16,end_utf16,observed_at,taint)
                    VALUES (?,'note',?,?,?,?,?,?)
                    """, arguments: [member, note, version, range.lowerBound, range.upperBound, stamp, taint.rawValue])
        case .meeting(let meeting, let revision, let block, let range):
            try db.execute(
                sql: """
                    INSERT INTO graph_membership(id,kind,source_id,revision,block_id,start_utf16,end_utf16,
                        observed_at,taint) VALUES (?,'meeting',?,?,?,?,?,?,?)
                    """,
                arguments: [
                    member, meeting, String(revision), block, range.lowerBound, range.upperBound, stamp, taint.rawValue,
                ])
        case .owner: throw StoreError.invalidText
        }
        try db.execute(sql: "INSERT INTO graph_lineage VALUES (?,?,0)", arguments: [lineage, member])
        for candidate in candidates {
            try db.execute(
                sql: """
                    INSERT INTO graph_dependency SELECT ?,l.primary_member FROM entity e
                    JOIN graph_lineage l ON e.lineage_id=l.id WHERE e.node_key=?
                    """, arguments: [lineage, candidate.id])
            guard db.changesCount == 1 else { throw StoreError.conflict }
        }
        try db.execute(sql: "INSERT INTO graph_review VALUES (?,'note-name',?)", arguments: [id, lineage])
    }
}

extension LocalStore {
    /// Names waiting for an answer, newest source first, each once per source. Only All time and ranges have an Inbox.
    public func graphInbox(scope: GraphEvidenceScope, time: GraphTimeFilter = .during(nil), limit: Int = 20)
        async throws -> [GraphInboxItem]
    {
        guard case .during = time, scope.ownerIdentities, limit > 0 else { return [] }
        let generation = try await vaultExportGeneration()
        let items = try await read { db in
            try GraphInboxJournal.items(db, scope: scope, time: time, limit: limit)
        }
        guard try await vaultExportGeneration() == generation else { throw StoreError.conflict }
        return items
    }

    /// Records the owner's answer for this name in this note or meeting only. Nil leaves the name unlinked there.
    public func answerGraphInboxItem(
        _ item: GraphInboxItem, with choice: GraphOwnerIdentity?, scope: GraphEvidenceScope,
        generation: VaultExportGeneration? = nil, at time: Date
    ) async throws -> String {
        try await exclusive {
            let session = self.vaultExportSession
            return try await self.write { db in
                if let generation, try VaultExportGeneration(db, session: session) != generation {
                    throw StoreError.conflict
                }
                guard scope.ownerIdentities, choice.map(item.candidates.contains) != false,
                    try GraphInboxJournal.items(db, scope: scope, key: item.id).first == item
                else { throw StoreError.conflict }
                return try GraphInboxJournal.answer(
                    db, item: item, choice: choice?.id, stamp: StoreTime.retrievalStamp(from: time))
            }
        }
    }
}

enum GraphInboxJournal {
    static let objectKind = "graphInbox"

    static func items(
        _ db: Database, scope: GraphEvidenceScope, time: GraphTimeFilter = .during(nil), limit: Int = 1,
        key: String? = nil
    ) throws -> [GraphInboxItem] {
        let roster = try GraphMentionRoster.load(db) { !Task.isCancelled }
        let answers = try GraphNameAnswers.all(db)
        let rows = try Row.fetchCursor(
            db,
            sql: """
                SELECT r.dedup_key,m.kind,m.observed_at,m.source_id,m.revision,m.block_id,m.start_utf16,m.end_utf16
                FROM graph_review r JOIN graph_lineage l ON l.id=r.lineage_id
                JOIN graph_membership m ON m.id=l.primary_member
                LEFT JOIN note n ON m.kind='note' AND n.id=m.source_id AND n.current_version_id=m.revision
                    AND n.trashed_at IS NULL AND n.is_template=0
                LEFT JOIN meeting g ON m.kind='meeting' AND g.id=m.source_id
                    AND CAST(g.retrieval_revision AS TEXT)=m.revision AND g.state='done' AND g.trashed_at IS NULL
                    AND g.origin='meeting'
                WHERE r.kind='note-name' AND coalesce(n.id,g.id) IS NOT NULL AND (?1 IS NULL OR r.dedup_key=?1)
                ORDER BY m.observed_at DESC,m.source_id,m.block_id,m.start_utf16,r.dedup_key
                """, arguments: [key])
        var result: [GraphInboxItem] = []
        var seen = Set<[String]>()
        var loaded: (place: String, text: String, title: String?)?
        while let row = try rows.next() {
            try Task.checkCancellation()
            let id: String = row["source_id"]
            let revision: String = row["revision"]
            let stamp: String = row["observed_at"]
            let range: Range<Int> = row["start_utf16"]..<row["end_utf16"]
            let isNote = row["kind"] as String == "note"
            guard isNote ? scope.notes.contains(id) : scope.meetings.contains(id),
                let observed = StoreTime.retrievalDate(from: stamp) ?? StoreTime.date(from: stamp),
                time.includes(.point(observed))
            else { continue }
            let source: GraphEvidenceLocation.Source
            let place: String
            if isNote {
                source = .note(id: id, version: revision, range: range)
                place = revision
            } else {
                guard let number = Int(revision), let block: String = row["block_id"] else { continue }
                source = .meeting(id: id, revision: number, block: block, range: range)
                place = block
            }
            if loaded?.place != place {
                guard let text = try text(db, of: source) else { continue }
                let title = try String.fetchOne(
                    db, sql: "SELECT title FROM \(isNote ? "note" : "meeting") WHERE id=?", arguments: [id])
                loaded = (place, text, title)
            }
            guard let loaded, let indices = Range(NSRange(range), in: loaded.text) else { continue }
            let name = String(loaded.text[indices])
            let known = answers[source.nodeKey ?? ""] ?? GraphNameAnswers()
            guard case .tie(let group) = roster.resolve(name, answers: known), group.count <= 20 else { continue }
            let item = try GraphInboxItem(
                source: source, name: name, candidates: group, stamp: stamp, sourceTitle: loaded.title,
                context: excerpt(loaded.text, around: indices), decisions: known.about(name))
            guard item.id == row["dedup_key"] as String,
                seen.insert([item.nodeKey, GraphResolver.nameKey(name)]).inserted
            else { continue }
            result.append(item)
            if result.count == min(20, limit) { break }
        }
        return result
    }

    /// One line with up to about 60 characters on each side, cut between words.
    static func excerpt(_ text: String, around range: Range<String.Index>) -> String {
        var start = text.index(range.lowerBound, offsetBy: -60, limitedBy: text.startIndex) ?? text.startIndex
        var end = text.index(range.upperBound, offsetBy: 60, limitedBy: text.endIndex) ?? text.endIndex
        if start > text.startIndex, let space = text[start..<range.lowerBound].firstIndex(where: \.isWhitespace) {
            start = text.index(after: space)
        }
        if end < text.endIndex, let space = text[range.upperBound..<end].lastIndex(where: \.isWhitespace) {
            end = space
        }
        let words = text[start..<end].split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return (start > text.startIndex ? "…" : "") + words + (end < text.endIndex ? "…" : "")
    }

    static func text(_ db: Database, of source: GraphEvidenceLocation.Source) throws -> String? {
        switch source {
        case .note(let id, let version, _):
            guard try RetrievalNoteProjection.source(db, noteID: id, versionID: version) != nil else { return nil }
            return try SectionManifest.body(db, versionID: version)
        case .meeting(let id, let revision, let block, _):
            guard let row = try GraphMeetingMentionSnapshot.block(db, id: id, afterBlock: block, resume: true),
                row["retrieval_revision"] as Int == revision
            else { return nil }
            return row["text"]
        case .owner: return nil
        }
    }

    fileprivate static func answer(_ db: Database, item: GraphInboxItem, choice: String?, stamp: String) throws
        -> String
    {
        let name = GraphSuggestionJournal.hash(item.name)
        return try record(
            db,
            changes: item.candidates.map { candidate in
                let next: GraphNameDecision =
                    choice == nil ? .unlinked : choice == candidate.id ? .chosen : .notThis
                return Change(
                    source: item.nodeKey, name: name, entity: String(candidate.id.dropFirst("entity:".count)),
                    before: item.decisions[candidate.id]?.rawValue, after: next.rawValue)
            }, message: choice == nil ? "graph.inbox.ignore" : "graph.inbox.confirm", stamp: stamp)
    }

    /// Keeps the owner's answers when one person takes over another's names.
    static func carry(_ db: Database, from old: String, to new: String, stamp: String) throws -> String? {
        let rows = try Row.fetchAll(
            db,
            sql: """
                SELECT c.source_key,c.name_hash,n.decision FROM graph_name_choice c
                LEFT JOIN graph_name_choice n
                  ON n.source_key=c.source_key AND n.name_hash=c.name_hash AND n.entity_id=?2
                WHERE c.entity_id=?1 AND c.decision=1 AND n.decision IS NOT 1
                """, arguments: [old, new])
        guard !rows.isEmpty else { return nil }
        return try record(
            db,
            changes: rows.map {
                Change(
                    source: $0["source_key"], name: $0["name_hash"], entity: new,
                    before: ($0["decision"] as Int?).flatMap { GraphNameDecision(rawValue: $0)?.rawValue },
                    after: GraphNameDecision.chosen.rawValue)
            }, message: "graph.inbox.confirm", stamp: stamp)
    }

    private struct Change {
        let source: String
        /// The hash of the name the answer is about.
        let name: String
        let entity: String
        let before: Int?
        let after: Int?
        var objectID: String { "\(source)|\(name)|\(entity)" }
    }

    private static func record(_ db: Database, changes: [Change], message: String, stamp: String) throws -> String {
        for change in changes {
            if let after = change.after {
                try db.execute(
                    sql: """
                        INSERT INTO graph_name_choice(source_key,name_hash,entity_id,decision) VALUES (?,?,?,?)
                        ON CONFLICT(source_key,name_hash,entity_id) DO UPDATE SET decision=excluded.decision
                        """, arguments: [change.source, change.name, change.entity, after])
            } else {
                // Keep a neutral row: deleting one is how a purge withdraws its history.
                try db.execute(
                    sql: "UPDATE graph_name_choice SET decision=3 WHERE source_key=? AND name_hash=? AND entity_id=?",
                    arguments: [change.source, change.name, change.entity])
            }
        }
        let refs = changes.map { change in
            ["kind": objectKind, "id": change.objectID]
        }
        let encoded = String(decoding: try JSONEncoder().encode(refs), as: UTF8.self)
        let set = try ChangeJournal.insertSet(
            db, refs: encoded, author: .owner, turnID: nil, messageKey: message, createdAt: stamp,
            fields: changes.map {
                ChangeJournal.Field(
                    kind: objectKind, objectID: $0.objectID, name: "decision",
                    beforeValue: $0.before.map(String.init), afterValue: $0.after.map(String.init))
            })
        for source in Set(changes.map(\.source)) { try GraphWorkPriority.raise(db, source: source) }
        return set
    }

    static func undo(_ db: Database, set: String, stamp: String) throws -> UndoResult {
        let fields = try Row.fetchAll(
            db,
            sql: """
                SELECT object_id,before_value,after_value FROM change_field
                WHERE change_set_id=? AND object_kind=? AND field_name='decision'
                """, arguments: [set, objectKind])
        guard !fields.isEmpty else { throw StoreError.invalidJournal }
        var intact = true
        let changes = try fields.map { field -> Change in
            let parts = (field["object_id"] as String).split(separator: "|").map(String.init)
            guard parts.count == 3 else { throw StoreError.invalidJournal }
            let before = (field["before_value"] as String?).flatMap(Int.init)
            let after = (field["after_value"] as String?).flatMap(Int.init)
            let current = try Int.fetchOne(
                db,
                sql: """
                    SELECT decision FROM graph_name_choice
                    WHERE source_key=? AND name_hash=? AND entity_id=? AND decision<3
                    """, arguments: [parts[0], parts[1], parts[2]])
            if current != after { intact = false }
            return Change(source: parts[0], name: parts[1], entity: parts[2], before: after, after: before)
        }
        let inverse = intact ? try record(db, changes: changes, message: "graph.inbox.undo", stamp: stamp) : nil
        try db.execute(sql: "UPDATE change_set SET undo_state='undone' WHERE id=?", arguments: [set])
        return UndoResult(
            changeSetID: set, state: .undone, keptFields: intact ? [] : ["decision"], recordedChangeSetID: inverse)
    }
}

enum GraphWorkPriority {
    /// Puts one current note or finished meeting at the front of the background queue, from its start.
    static func raise(_ db: Database, source: String) throws {
        let parts = source.split(separator: ":", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { throw StoreError.invalidJournal }
        let eligible =
            parts[0] == "note"
            ? "SELECT 'note',id,current_version_id,0,1 FROM note WHERE id=?1 AND trashed_at IS NULL AND is_template=0 "
                + "AND current_version_id IS NOT NULL"
            : "SELECT 'meeting',id,CAST(retrieval_revision AS TEXT),0,1 FROM meeting WHERE id=?1 AND state='done' "
                + "AND trashed_at IS NULL AND started_at IS NOT NULL \(try LocalStore.meetingsOnly(db))"
        try db.execute(
            sql: """
                INSERT INTO graph_work(kind,source_id,revision,generation,priority) \(eligible)
                ON CONFLICT(kind,source_id) DO UPDATE SET
                  revision=excluded.revision,generation=graph_work.generation+1,cursor=0,block_id='',priority=1
                """, arguments: [parts[1]])
    }

    /// The sources whose text already holds one of these spellings, so a new name links while its page is open.
    static func raise(_ db: Database, matching spellings: [String]) throws {
        for spelling in spellings {
            let words = GraphResolver.nameKey(spelling).split { !$0.isLetter && !$0.isNumber }
            guard !words.isEmpty else { continue }
            let phrase = "\"\(words.joined(separator: " "))\""
            let notes = try String.fetchAll(
                db,
                sql: """
                    SELECT n.id FROM note_fts JOIN note n ON n.rowid=note_fts.rowid
                    WHERE note_fts MATCH ? ORDER BY n.rowid DESC LIMIT 64
                    """, arguments: ["body : \(phrase)"])
            let meetings = try String.fetchAll(
                db,
                sql: """
                    SELECT DISTINCT s.meeting_id FROM transcript_fts JOIN transcript_segment s ON s.rowid=transcript_fts.rowid
                    JOIN meeting m ON m.id=s.meeting_id \(try LocalStore.meetingsOnly(db, alias: "m."))
                    WHERE transcript_fts MATCH ? ORDER BY s.rowid DESC LIMIT 32
                    """, arguments: [phrase])
            for id in notes { try raise(db, source: NoteGraph.noteKey(id)) }
            for id in meetings { try raise(db, source: "meeting:\(id)") }
        }
    }
}
