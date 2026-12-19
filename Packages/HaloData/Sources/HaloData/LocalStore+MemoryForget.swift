import Foundation
import GRDB
import HaloCore

/// Something that is about to leave the library, for the question before it and for the deletion itself.
public enum MemoryRemoval: Equatable, Sendable {
    case notes([String])
    case meetings([String])
    case dictations([String])
    case chats([String])
    /// One passage of a call.
    case redaction(meetingID: String, segmentID: String)
}

/// The facts that came only from items about to be erased, and the answers that would be cleared with them.
public struct MemoryLoss: Equatable, Sendable {
    /// Every version that goes, also those that answer nothing any more.
    public let memories: [MemoryVersion]
    public let answers: Int
}

/// What Forget will do, for its one question (add-agent-memory D6).
public struct MemoryForgetQuestion: Equatable, Sendable {
    public struct Place: Hashable, Sendable {
        /// `note`, `meeting`, `dictation` or `ask`.
        public let kind: MemorySource.Kind
        /// The item's id, or the message version's for `ask`.
        public let id: String
    }

    public let answers: Int
    /// The kept dictations that spoke the request, which the owner can erase with it.
    public let dictationIDs: [String]
    /// The owner's other items and messages that hold the same words, or all the main ones near each other.
    public let alsoIn: [Place]
    /// Other memories with the same main words. Each has its own Forget.
    public let similar: [MemoryVersion]
}

/// Forget reports each commit before the cleanup that can still fail.
public enum MemoryForgetReport: Equatable, Sendable {
    /// Nothing reads the memory any more. The app drops its copies of these from RAM.
    case started(dictationIDs: [String], chatIDs: [String])
    /// The words are erased from both databases. The dictations are empty when the owner kept them.
    case erased(dictationIDs: [String], chatIDs: [String])
}

extension LocalStore {
    /// What Forget, or Remove This Version with `version`, would do. A dictation that is still in the dictation journal
    /// is moved to the library first, so it is named too.
    public func memoryForgetQuestion(id: String, version: String? = nil) async throws -> MemoryForgetQuestion {
        try await exclusive {
            try await self.reconcileDictationJournals()
            return try await self.read { db in
                let plan = try MemoryEraser.plan(db, versions: try Self.forgettable(db, id: id, version: version))
                let dictations = try plan.dictations.filter { id in
                    try Bool.fetchOne(
                        db, sql: "SELECT EXISTS (SELECT 1 FROM dictation WHERE id = ?)", arguments: [id]) == true
                }
                let mentions = MemoryMentions(plan.words)
                let others = try MemoryStore.versions(
                    db, where: "expired_at IS NULL AND valid_to IS NULL AND memory_id != ?", [id])
                return MemoryForgetQuestion(
                    answers: plan.answers, dictationIDs: dictations,
                    alsoIn: try mentions.places(db, except: Set(plan.requests + plan.dictations)),
                    similar: others.filter { mentions.matches($0.words) })
            }
        }
    }

    /// Erases a memory and what Halo made from it, without Undo. `version` erases only the past rows with that version's
    /// words. It runs in steps that the next open repeats when one fails (add-agent-memory D6). Throws `answersChanged`,
    /// with nothing written, when the question showed another number of answers.
    public func forgetMemory(
        id: String, version: String? = nil, eraseDictation: Bool, expectedAnswers: Int,
        onCommit: (@MainActor @Sendable (MemoryForgetReport) -> Void)? = nil
    ) async throws {
        try await exclusive {
            let plan = try await self.write { db in
                let plan = try MemoryEraser.plan(db, versions: try Self.forgettable(db, id: id, version: version))
                guard plan.answers == expectedAnswers else { throw MemoryError.answersChanged(plan.answers) }
                try db.execute(
                    sql: "UPDATE memory SET erasing = ? WHERE id IN (SELECT value FROM json_each(?))",
                    arguments: [
                        eraseDictation ? Self.erasingBoth : "memory", try MemoryEraser.list(plan.versions),
                    ])
                return plan
            }
            await onCommit?(.started(dictationIDs: plan.dictations, chatIDs: plan.chats))
            try self.afterForgetStep?(1)
            try await self.finishForgettingNow(onCommit: onCommit)
        }
    }

    private static let erasingBoth = "memory and dictation"

    /// Steps 2 to 4 for every memory whose Forget was confirmed, after that or at the next open.
    func finishForgettingNow(onCommit: (@MainActor @Sendable (MemoryForgetReport) -> Void)? = nil) async throws {
        let started = try await read { db -> [String: [String]] in
            guard try MemoryStore.isReady(db) else { return [:] }
            let rows = try Row.fetchAll(db, sql: "SELECT id, memory_id, erasing FROM memory WHERE erasing IS NOT NULL")
            return Dictionary(grouping: rows) { "\($0["memory_id"] as String) \($0["erasing"] as String)" }
                .mapValues { $0.map { $0["id"] } }
        }
        guard !started.isEmpty else { return }
        for (key, versions) in started {
            let erasesDictations = key.hasSuffix(Self.erasingBoth)
            if erasesDictations {
                let spoken = try await read { db in try MemoryEraser.plan(db, versions: versions).dictations }
                try await reconcileDictationJournals(ids: Set(spoken))
                for id in spoken where try await isJournaled(id) { throw StoreError.conflict }
            }
            try afterForgetStep?(2)
            let (dictations, chats) = try await write { db in
                let plan = try MemoryEraser.plan(db, versions: versions)
                try MemoryEraser.erase(db, plan)
                guard erasesDictations else { return ([String](), plan.chats) }
                for path in try Self.deleteDictationRows(db, ids: plan.dictations, erasing: true) {
                    let id = URL(filePath: path).deletingPathExtension().lastPathComponent
                    try MeetingJournal.enqueueAudioPurge(db, id: id, path: path)
                }
                return (plan.dictations, plan.chats)
            }
            await onCommit?(.erased(dictationIDs: dictations, chatIDs: chats))
            try afterForgetStep?(3)
        }
        try await requireFullTruncate()
        try await finishMeetingPurgesAfterTruncate()
        try afterForgetStep?(4)
    }

    /// The versions that Forget erases: all of them, or every past row with the words of one.
    private static func forgettable(_ db: Database, id: String, version: String?) throws -> [String] {
        let rows = try MemoryStore.versions(db, where: "memory_id = ?", [id])
        guard !rows.isEmpty else { throw MemoryError.notFound }
        guard let version else { return rows.map(\.id) }
        guard let words = rows.first(where: { $0.id == version })?.words else { throw MemoryError.notFound }
        let same = rows.filter { MemoryStore.key($0.words) == MemoryStore.key(words) }
        guard !same.contains(where: \.isOpen) else { throw MemoryError.notFound }
        return same.map(\.id)
    }

    /// The facts that would go with these items, because nothing else is left to show where they came from.
    public func memoryLoss(from removals: [MemoryRemoval]) async throws -> MemoryLoss {
        try await exclusive {
            try await self.read { db in
                let lost = try MemorySources.lost(db, to: removals)
                return MemoryLoss(
                    memories: try MemoryStore.versions(
                        db, where: "memory.id IN (SELECT value FROM json_each(?))", [try MemoryEraser.list(lost)]),
                    answers: try MemoryEraser.plan(db, versions: lost).answers)
            }
        }
    }

    /// Keep: these taken facts stay for good when their items are deleted, with their trust label.
    public func keepMemories(ids: [String], at time: Date) async throws {
        let stamp = StoreTime.retrievalStamp(from: time)
        try await exclusive {
            try await self.write { db in
                for version in try MemoryStore.versions(
                    db, where: "made = 'taken' AND memory_id IN (SELECT value FROM json_each(?))",
                    [try MemoryEraser.list(ids)])
                where !version.sources.contains(where: { $0.kind == .kept }) {
                    try MemoryStore.add(
                        db, MemoryStore.SourceDraft(kind: .kept, taint: version.taint), to: version.id, at: stamp)
                }
            }
        }
    }
}

/// Finds what else says a memory: the same words, or all of its main words near each other. Reworded text can be missed.
private struct MemoryMentions {
    private let words: [String]
    private let terms: [[AskQuery.Term]]

    init(_ words: [String]) {
        self.words = words
        // One main word alone says too little.
        terms = words.map { words in
            let terms = AskQueryTerms.parse(words, now: Date(), calendar: .current).terms
            return terms.count > 1 ? terms : []
        }
    }

    func matches(_ other: String) -> Bool {
        let key = MemoryStore.key(other)
        let tokens = key.split { !$0.isLetter && !$0.isNumber }
        return words.contains { key.contains(MemoryStore.key($0)) }
            || terms.contains { terms in
                !terms.isEmpty
                    && terms.allSatisfy { term in
                        tokens.contains { $0 == term.text || term.prefix.map($0.hasPrefix) == true }
                    }
            }
    }

    func places(_ db: Database, except known: Set<String>) throws -> [MemoryForgetQuestion.Place] {
        let indexes: [(kind: MemorySource.Kind, fts: String, column: String, text: String, sql: String)] = [
            (
                .note, "note_fts", "", "note.title || ' ' || note.body",
                """
                SELECT note.id FROM note JOIN note_fts ON note_fts.rowid = note.rowid
                WHERE note.trashed_at IS NULL AND
                """
            ),
            (
                .dictation, "dictation_fts", "",
                "COALESCE(dictation.corrected_text, dictation.cleaned_text, dictation.raw_text)",
                """
                SELECT dictation.id FROM dictation JOIN dictation_fts ON dictation_fts.rowid = dictation.rowid
                WHERE dictation.trashed_at IS NULL AND
                """
            ),
            (
                .meeting, "transcript_fts", "", "transcript_segment.text",
                """
                SELECT meeting_id FROM transcript_segment
                JOIN transcript_fts ON transcript_fts.rowid = transcript_segment.rowid
                JOIN meeting ON meeting.id = meeting_id WHERE meeting.trashed_at IS NULL AND
                """
            ),
            (
                .ask, "ask_fts", "your_words : ", "ask_version.text",
                """
                SELECT ask_version.id FROM ask_version JOIN ask_fts ON ask_fts.rowid = ask_version.rowid
                JOIN ask_turn ON ask_turn.id = turn_id JOIN ask_conversation ON ask_conversation.id = conversation_id
                WHERE ask_conversation.trashed_at IS NULL AND
                """
            ),
        ]
        var found: [MemoryForgetQuestion.Place] = []
        for index in indexes {
            for (words, terms) in zip(words, terms) {
                var query = MemoryEraser.phrase(words)
                if !terms.isEmpty {
                    let near = terms.map { term in
                        term.prefix.map { "\(MemoryEraser.phrase($0)) *" } ?? MemoryEraser.phrase(term.text)
                    }
                    query += " OR NEAR(\(near.joined(separator: " ")), 60)"
                }
                var ids = try String.fetchAll(
                    db, sql: "\(index.sql) \(index.fts) MATCH ?",
                    arguments: ["\(index.column)(\(query))"])
                if MemoryEraser.isUnspaced(words) {
                    ids += try String.fetchAll(
                        db, sql: "\(index.sql) instr(\(index.text), ?) > 0", arguments: [words])
                }
                for id in ids where !known.contains(id) {
                    let place = MemoryForgetQuestion.Place(kind: index.kind, id: id)
                    if !found.contains(place) { found.append(place) }
                }
            }
        }
        return found
    }
}
