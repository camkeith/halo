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

    /// One element after each erasure of a memory's words or of a message that Halo refused to remember: Forget, Remove
    /// This Version, Forget All, and any deletion that takes memories with it. Nothing at the start, and a burst counts as
    /// one. Every view that shows such words, or a chat's title, reads again then.
    public func observeErasedWords() throws -> AsyncThrowingStream<Void, Error> {
        guard let pool, !closingPool else { throw StoreError.notOpen }
        let observations = libraryObservations
        return AsyncThrowingStream(bufferingPolicy: .bufferingNewest(1)) { sink in
            let observation = DatabaseRegionObservation(tracking: MemoryEraser.erasedWords).start(
                in: pool, onError: { sink.finish(throwing: $0) }, onChange: { _ in sink.yield(()) })
            let id = observations.insert(observation) { sink.finish(throwing: StoreError.notOpen) }
            sink.onTermination = { _ in observations.remove(id) }
        }
    }

    /// Once at the start, again after any change that can alter what a memory's page says about other items (what they
    /// say, and whether they are in Trash), and after each erasure. Changes while the reader is busy count as one.
    public func observeMemoryPlaces() throws -> AsyncThrowingStream<UUID, Error> {
        try observeLibrary { db in
            for table in [
                "note", "meeting", "transcript_segment", "meeting_summary_line", "dictation", "ask_version",
                "ask_conversation",
            ] {
                try db.registerAccess(to: Table(table))
            }
            try db.registerAccess(to: MemoryEraser.erasedWords)
            return UUID()
        }
    }

    /// One version, also an earlier one, for an answer that cited it. Nil once it is forgotten.
    public func memory(version id: String) async throws -> MemoryVersion? {
        try await exclusive {
            try await self.read { db in try MemoryStore.versions(db, where: "memory.id = ?", [id]).first }
        }
    }

    /// The current memory that says almost the same as this new one, so the owner can replace it (D3). Nil when there is
    /// none.
    public func closestMemory(to id: String) async throws -> MemoryVersion? {
        try await exclusive {
            try await self.read { db in
                let open = try MemoryStore.versions(db, where: "expired_at IS NULL AND valid_to IS NULL")
                guard let new = open.first(where: { $0.memoryID == id }) else { return nil }
                return open.filter { $0.memoryID != id && $0.kind == new.kind }.compactMap { old in
                    MemoryStore.sharedWords(new.words, old.words).map { ($0, old) }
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
    /// How many main words both sentences have, or nil when they do not say almost the same: at least half of the main
    /// words of the longer one are in both, with the dates or without them. So a date in both speaks for them, a date
    /// that changed or is told in another way does not speak against them, and a date alone is not enough.
    fileprivate static func sharedWords(_ new: String, _ old: String) -> Int? {
        let new = AskQueryTerms.mainTerms(new, calendar: .current)
        let old = AskQueryTerms.mainTerms(old, calendar: .current)
        func shared(_ terms: [AskQuery.Term], _ others: [AskQuery.Term]) -> Int {
            terms.count { term in
                others.contains { term.isPhrase ? $0.text == term.text : $0.text.hasPrefix(term.prefix ?? term.text) }
            }
        }
        let words = shared(new.words, old.words)
        let all = words + shared(new.dates, old.dates)
        let isClose =
            words * 2 >= max(new.words.count, old.words.count)
            || all * 2 >= max(new.words.count + new.dates.count, old.words.count + old.dates.count)
        return words > 0 && isClose ? all : nil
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
