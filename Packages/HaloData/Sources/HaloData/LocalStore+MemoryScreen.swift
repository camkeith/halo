import Foundation
import GRDB
import HaloCore

/// What the Memory section lists (add-agent-memory D7).
public struct MemoryList: Equatable, Sendable {
    /// Every current version and every one that ended, newest first. Corrected ones are only in `memoryHistory`.
    public let versions: [MemoryVersion]
    /// The versions taken from a note that has changed since and no longer holds their words.
    public let changedNotes: Set<String>

    public init(versions: [MemoryVersion], changedNotes: Set<String> = []) {
        self.versions = versions
        self.changedNotes = changedNotes
    }
}

/// The chat of a message, to name it and open it.
public struct MemoryChat: Equatable, Sendable {
    public let id: String
    public let title: String
}

extension LocalStore {
    /// The memories, again after every change to them or to an item that one came from.
    public func observeMemories() throws -> AsyncThrowingStream<MemoryList, Error> {
        try observeLibrary { db in
            let versions = try MemoryStore.versions(db, where: "expired_at IS NULL")
            return MemoryList(versions: versions, changedNotes: try MemoryStore.changedNotes(db, versions))
        }
    }

    /// Once at the start, and again after any change that can alter what a memory's page says about other items: what they
    /// say, and whether they are in Trash. Changes while the reader is busy count as one.
    public func observeMemoryPlaces() throws -> AsyncThrowingStream<UUID, Error> {
        try observeLibrary { db in
            for table in ["note", "meeting", "transcript_segment", "dictation", "ask_version", "ask_conversation"] {
                try db.registerAccess(to: Table(table))
            }
            return UUID()
        }
    }

    /// One version, also an earlier one, for an answer that cited it. Nil once it is forgotten.
    public func memory(version id: String) async throws -> MemoryVersion? {
        try await exclusive {
            try await self.read { db in try MemoryStore.versions(db, where: "memory.id = ?", [id]).first }
        }
    }

    /// The current memory that says almost the same as this new one, so the owner can replace it (D3): of the main words
    /// of the longer sentence, at least half are in both. Nil when there is none.
    public func closestMemory(to id: String) async throws -> MemoryVersion? {
        try await exclusive {
            try await self.read { db in
                let open = try MemoryStore.versions(db, where: "expired_at IS NULL AND valid_to IS NULL")
                guard let new = open.first(where: { $0.memoryID == id }) else { return nil }
                let terms = MemoryStore.mainWords(new.words)
                return open.filter { $0.memoryID != id && $0.kind == new.kind }.compactMap { old in
                    let others = MemoryStore.mainWords(old.words)
                    let shared = terms.filter { term in others.contains { $0.text.hasPrefix(term.prefix ?? term.text) }
                    }
                    .count
                    return shared > 0 && shared * 2 >= max(terms.count, others.count) ? (shared, old) : nil
                }.max { $0.0 < $1.0 }?.1
            }
        }
    }

    /// The owner chose Replace or Keep Both for this new memory, so no window asks again.
    public func answerReplace(id: String) async throws {
        try await exclusive {
            try await self.write { db in
                try db.execute(
                    sql: "UPDATE memory SET replace_answered = 1 WHERE memory_id = ? AND expired_at IS NULL",
                    arguments: [id])
            }
        }
    }

    /// The chats that hold these messages, by message.
    public func memoryChats(of messages: [String]) async throws -> [String: MemoryChat] {
        try await exclusive {
            try await self.read { db in
                let rows = try Row.fetchAll(
                    db,
                    sql: """
                        SELECT ask_version.id AS message, ask_conversation.id, title FROM ask_version
                        JOIN ask_turn ON ask_turn.id = turn_id
                        JOIN ask_conversation ON ask_conversation.id = conversation_id
                        WHERE ask_version.id IN (SELECT value FROM json_each(?))
                        """, arguments: [try MemoryEraser.list(messages)])
                return Dictionary(
                    uniqueKeysWithValues: rows.map { ($0["message"], MemoryChat(id: $0["id"], title: $0["title"])) })
            }
        }
    }
}

extension MemoryStore {
    fileprivate static func mainWords(_ words: String) -> [AskQuery.Term] {
        AskQueryTerms.parse(words, now: Date(), calendar: .current).terms
    }

    /// A note with the revision that the memory was taken from is not read: most notes never change.
    static func changedNotes(
        _ db: Database, _ versions: [MemoryVersion], plain: (String) -> String = MemoryStore.plain
    ) throws -> Set<String> {
        var texts: [String: String] = [:]
        var changed: Set<String> = []
        for version in versions where version.made == .taken {
            for source in version.sources where source.kind == .note && !source.isMissing {
                guard let id = source.id else { continue }
                guard
                    let body = try String.fetchOne(
                        db, sql: "SELECT body FROM note WHERE id = ? AND current_version_id IS NOT ?",
                        arguments: [id, source.revision])
                else { continue }
                let text = texts[id] ?? plain(body)
                texts[id] = text
                if !text.contains(Self.plain(version.words)) { changed.insert(version.id) }
            }
        }
        return changed
    }
}
