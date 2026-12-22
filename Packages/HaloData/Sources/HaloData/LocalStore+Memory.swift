import Foundation
import GRDB
import HaloCore

/// The owner's memories (add-agent-memory). Every write here is an action of the owner: no model and no background work
/// calls it.
extension LocalStore {
    /// Every current memory, newest first. `includingPast` adds the versions that ended, which answer questions about
    /// earlier days; corrected ones are only in `memoryHistory`.
    public func memories(includingPast: Bool = false) async throws -> [MemoryVersion] {
        try await exclusive {
            try await self.read { db in
                try MemoryStore.versions(
                    db, where: includingPast ? "expired_at IS NULL" : "expired_at IS NULL AND valid_to IS NULL")
            }
        }
    }

    /// The wishes about answers, and every version of each memory that matches the question, newest first, with how many of
    /// its main words each matching version holds. A question waits for this, so `MemoryQuestion.matches` gets only the
    /// sentences that can match, once, and only the memories it takes are read. Words with other letters than a to z are
    /// not judged by SQLite.
    public func memories(for question: MemoryQuestion) async throws -> (versions: [MemoryVersion], held: [String: Int])
    {
        let current = question.isAboutPast ? "expired_at IS NULL" : "expired_at IS NULL AND valid_to IS NULL"
        let parts = question.parts
        let contains = parts.map {
            "(" + ($0.map { _ in "instr(said, ?) > 0" } + ["0"]).joined(separator: " OR ") + ")"
        }
        // SQLite refuses an expression with about a thousand parts, as a long pasted text would make it.
        let holds =
            parts.count > 200
            ? "1" : parts.isEmpty ? "0" : "\(contains.joined(separator: " + ")) >= \(min(2, parts.count))"
        return try await exclusive {
            try await self.read { db in
                var held: [String: Int] = [:]
                var ids: Set<String> = []
                let rows = try Row.fetchCursor(
                    db,
                    sql: """
                        SELECT id, memory_id, kind = 'preference' AS is_wish, words FROM (
                          SELECT id, memory_id, kind, words, replace(lower(words), '''', '') AS said
                          FROM memory WHERE \(current) LIMIT -1  -- keeps `said` from being worked out again for each part
                        ) WHERE kind = 'preference' OR octet_length(said) > length(said) OR \(holds)
                        """, arguments: parts.count > 200 ? [] : StatementArguments(parts.flatMap { $0 }))
                while let row = try rows.next() {
                    let count = question.matches(row["words"])
                    if count != nil || row["is_wish"] { ids.insert(row["memory_id"]) }
                    held[row["id"]] = count
                }
                let versions = try MemoryStore.versions(
                    db, where: "\(current) AND memory_id IN (SELECT value FROM json_each(?))",
                    [String(decoding: JSONEncoder().encode(ids), as: UTF8.self)])
                return (versions, held)
            }
        }
    }

    /// Every version of one memory, newest first.
    public func memoryHistory(id: String) async throws -> [MemoryVersion] {
        try await exclusive {
            try await self.read { db in try MemoryStore.versions(db, where: "memory_id = ?", [id]) }
        }
    }

    /// Saves one sentence as it was said. `confirmed` is the owner's Save on a card that showed it; without it only a
    /// fact in the owner's own unchanged words from an Ask message is saved. Without `since` it starts on the date that the
    /// owner's words end with, or else by the day it was said. The store reads whose words they are from
    /// the message's marks or the item (D2, D4).
    @discardableResult
    public func saveMemory(
        _ words: String, kind: MemoryKind, from origin: MemoryOrigin, since: MemoryDate? = nil, confirmed: Bool,
        timeZone: TimeZone = .current, at time: Date
    ) async throws -> MemorySaveResult {
        let words = try MemoryStore.checked(words)
        try MemoryStore.requirePast(since, at: time)
        let stamp = StoreTime.retrievalStamp(from: time)
        return try await exclusive {
            // A fact follows its dictation through the library, so one that cannot leave the journal yet is refused.
            if case .taken(let item, _) = origin, item.kind == .dictation {
                try await self.reconcileDictationJournals(ids: [item.id])
                if try await self.isJournaled(item.id) { throw MemoryError.stillSaving }
            }
            return try await self.write { db in
                let found = try MemoryStore.provenance(db, of: origin, words: words)
                guard confirmed || (kind == .fact && found.made == .told && !MemoryRefusal.needsSave(words)) else {
                    throw MemoryError.needsSave
                }
                guard kind == .fact || found.made != .taken else { throw MemoryError.notOwnWords }
                let key = MemoryStore.key(words)
                let current = try MemoryStore.versions(
                    db, where: "expired_at IS NULL AND valid_to IS NULL AND memory.kind = ?", [kind.rawValue])
                if let same = current.first(where: { MemoryStore.key($0.words) == key }) {
                    if same.made == .taken || found.made != .taken {
                        try MemoryStore.addNew(db, found.sources, to: same, at: stamp)
                    }
                    return .alreadySaved(memoryID: same.memoryID)
                }
                let draft = MemoryStore.Draft(
                    memoryID: Self.newID(), kind: kind, words: words, made: found.made, taint: found.taint,
                    from: since ?? (found.made == .taken ? nil : .said(in: words, now: time, in: timeZone))
                        ?? MemoryDate(time, .by, in: timeZone),
                    sources: found.sources)
                try MemoryStore.requireRoom(db, for: draft)
                let version = try MemoryStore.insert(db, draft, at: stamp)
                return .saved(
                    memoryID: draft.memoryID,
                    changeSetID: try MemoryJournal.record(
                        db, memoryID: draft.memoryID, key: "saved-memory", added: [version],
                        createdAt: StoreTime.string(from: time)))
            }
        }
    }

    /// Whether an open memory says exactly these words, as `saveMemory` compares them.
    public func holdsMemory(of words: String) async throws -> Bool {
        let key = MemoryStore.key(words)
        return try await exclusive {
            try await self.read { db in
                try MemoryStore.versions(db, where: "expired_at IS NULL AND valid_to IS NULL", [])
                    .contains { MemoryStore.key($0.words) == key }
            }
        }
    }

    /// The sent messages that memories came from, with their copies, and the dictations that spoke them. One counts while
    /// any version of its memory does: after "It was wrong", its words must not answer again beside the corrected ones.
    public func memoryMessages() async throws -> MemoryMessages {
        try await exclusive {
            try await self.read { db in
                let rows = try Row.fetchAll(
                    db,
                    sql: """
                        WITH used AS (
                          SELECT memory_source.kind, source_id, made, words FROM memory_source
                          JOIN memory ON memory.id = version_id
                          WHERE memory_id IN (SELECT memory_id FROM memory WHERE expired_at IS NULL)
                        ), asked AS (
                          SELECT COALESCE(copied_from, ask_version.id) AS root FROM used
                          JOIN ask_version ON ask_version.id = source_id WHERE kind = 'ask'
                        )
                        SELECT id, text, NULL AS words FROM ask_version
                        WHERE id IN (SELECT root FROM asked) OR copied_from IN (SELECT root FROM asked)
                        UNION
                        SELECT dictation.id, \(LibrarySearch.copyTextSQL("dictation")), used.words FROM dictation
                        JOIN used ON used.kind = 'dictation' AND source_id = dictation.id AND made != 'taken'
                        """)
                return rows.reduce(into: MemoryMessages()) { messages, row in
                    let text: String = row["text"]
                    messages.texts[row["id"]] = text
                    if let words: String = row["words"], MemoryStore.key(text) == MemoryStore.key(words) {
                        messages.spokenWords.insert(row["id"])
                    }
                }
            }
        }
    }

    /// Those of these dictations that Dictations still holds, also one that is not moved out of its journal yet.
    public func heldDictations(_ ids: [String]) async throws -> [String] {
        try await exclusive {
            try await self.reconcileDictationJournals(ids: Set(ids))
            let kept = try await self.read { db in
                try String.fetchSet(
                    db, sql: "SELECT id FROM dictation WHERE id IN (SELECT value FROM json_each(?))",
                    arguments: [try MemoryEraser.list(ids)])
            }
            var held: [String] = []
            for id in ids {
                if kept.contains(id) {
                    held.append(id)
                } else if try await self.isJournaled(id) {
                    held.append(id)
                }
            }
            return held
        }
    }

    /// It changed: the old words end on `day`, and the new ones start there. Nil is "I don't know when". `version` is the
    /// one the window showed, here and in every edit below: one that is no longer current throws `changed`, with nothing
    /// written. Returns the change set. `marks` says where the new words came from, and a part from outside makes them a fact from outside.
    @discardableResult
    public func changeMemory(
        version: String, to words: String, kind: MemoryKind? = nil, marks: [AskInputSpan], on day: MemoryDate?,
        timeZone: TimeZone = .current, at time: Date
    ) async throws -> String {
        try MemoryStore.requirePast(day, at: time)
        let end = day ?? MemoryDate(time, .by, in: timeZone)
        return try await revise(version, key: "changed-memory", at: time) { db, old, stamp in
            let next = try MemoryStore.edited(
                old, words: try MemoryStore.checked(words), kind: kind, marks: marks, from: end)
            try MemoryStore.requireRoom(db, for: next, replacing: old.memoryID)
            try MemoryStore.expire(db, old.id, at: stamp)
            let closed = try MemoryStore.close(db, old, on: end, at: stamp)
            let added = try MemoryStore.insert(db, next, at: stamp)
            if old.made == .taken { try MemoryStore.copySources(db, from: old.id, to: added) }
            return [closed, added]
        }
    }

    /// It was wrong: the new words take over the old dates, and the old ones stay in the history as corrected.
    @discardableResult
    public func correctMemory(
        version: String, to words: String, kind: MemoryKind? = nil, marks: [AskInputSpan], at time: Date
    ) async throws -> String {
        try await revise(version, key: "corrected-memory", at: time) { db, old, stamp in
            let next = try MemoryStore.edited(
                old, words: try MemoryStore.checked(words), kind: kind, marks: marks, from: old.from)
            try MemoryStore.requireRoom(db, for: next, replacing: old.memoryID)
            try MemoryStore.expire(db, old.id, at: stamp)
            let added = try MemoryStore.insert(db, next, at: stamp)
            if old.made == .taken { try MemoryStore.copySources(db, from: old.id, to: added) }
            return [added]
        }
    }

    /// Fact or How Halo answers, with the same words, dates and sources.
    @discardableResult
    public func setMemoryKind(version: String, _ kind: MemoryKind, at time: Date) async throws -> String {
        try await revise(version, key: "switched-memory", at: time) { db, old, stamp in
            guard kind == .fact || old.made != .taken else { throw MemoryError.notOwnWords }
            let next = MemoryStore.Draft(
                memoryID: old.memoryID, kind: kind, words: old.words, made: old.made, taint: old.taint, from: old.from,
                sources: [])
            try MemoryStore.requireRoom(db, for: next, replacing: old.memoryID)
            try MemoryStore.expire(db, old.id, at: stamp)
            let added = try MemoryStore.insert(db, next, at: stamp)
            try MemoryStore.copySources(db, from: old.id, to: added)
            return [added]
        }
    }

    /// No longer true from `day` on. The words still answer questions about earlier days.
    @discardableResult
    public func endMemory(version: String, on day: MemoryDate, at time: Date) async throws -> String {
        try MemoryStore.requirePast(day, at: time)
        return try await revise(version, key: "ended-memory", at: time) { db, old, stamp in
            try MemoryStore.expire(db, old.id, at: stamp)
            return [try MemoryStore.close(db, old, on: day, at: stamp)]
        }
    }

    /// Runs one change of an open version, which `change` expires, and journals the versions it added.
    private func revise(
        _ version: String, key: String, at time: Date,
        _ change: @escaping @Sendable (Database, MemoryVersion, String) throws -> [String]
    ) async throws -> String {
        let stamp = StoreTime.retrievalStamp(from: time)
        return try await exclusive {
            try await self.write { db in
                let old = try MemoryStore.open(db, version)
                let added = try change(db, old, stamp)
                return try MemoryJournal.record(
                    db, memoryID: old.memoryID, key: key, expired: [old.id], added: added,
                    createdAt: StoreTime.string(from: time))
            }
        }
    }
}

extension MemoryStore {
    /// The next version after an edit, with the lowest trust of the old words and everything put into them. A taken fact
    /// stays taken and gets no source of its own here: the caller copies the old ones, so it still goes with its item.
    fileprivate static func edited(
        _ old: MemoryVersion, words: String, kind: MemoryKind?, marks: [AskInputSpan], from: MemoryDate
    ) throws -> Draft {
        let typed = try typedSource(marks, words: words)
        let own = old.made != .taken && typed.taint == .firstParty
        let kind = kind ?? old.kind
        guard kind == .fact || own else { throw MemoryError.notOwnWords }
        return Draft(
            memoryID: old.memoryID, kind: kind, words: words, made: own ? .typed : .taken,
            taint: TaintRuns.maximum(old.taint, typed.taint), from: from,
            sources: old.made == .taken ? [] : [typed] + dictations(marks))
    }

    /// Writes the old words again with an end. An unknown start moves back to an earlier end (D3).
    fileprivate static func close(_ db: Database, _ old: MemoryVersion, on end: MemoryDate, at stamp: String) throws
        -> String
    {
        var from = old.from
        if end.unit(of: end.day) < end.unit(of: from.day) {
            guard from.precision == .by else { throw MemoryError.endsBeforeStart }
            from = MemoryDate(day: end.day, precision: .by, zone: end.zone)
        }
        let id = try insert(
            db,
            Draft(
                memoryID: old.memoryID, kind: old.kind, words: old.words, made: old.made, taint: old.taint, from: from,
                until: end, sources: []), at: stamp)
        try copySources(db, from: old.id, to: id)
        return id
    }

    /// Adds the sources a version does not have yet and may have: one less trusted than its memory is left out.
    fileprivate static func addNew(
        _ db: Database, _ sources: [SourceDraft], to version: MemoryVersion, at stamp: String
    ) throws {
        for source in sources
        where source.id != nil && TaintRuns.maximum(source.taint, version.taint) == version.taint
            && !version.sources.contains(where: { $0.kind == source.kind && $0.id == source.id })
        {
            try add(db, source, to: version.id, at: stamp)
        }
    }
}
