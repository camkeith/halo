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
        /// Putting it back would bring the words back.
        public let isInTrash: Bool
    }

    /// What erasing the dictations takes as well.
    public struct DictationLoss: Equatable, Sendable {
        /// Every answer that goes, those without the box included.
        public let answers: Int
        /// The facts that came only from these dictations.
        public let memories: [MemoryVersion]
        /// The words and spellings that only these dictations taught Halo.
        public let learnedWords: [String]
    }

    /// Nil is Forget All Memories.
    public let memoryID: String?
    /// The version that Remove This Version erases. Nil is Forget.
    public let version: String?
    public let answers: Int
    /// The dictations that spoke the request, which the owner can erase with it.
    public let dictationIDs: [String]
    /// Those of them that are still being saved. Until that is done, Forget works only when they are kept.
    public let savingDictationIDs: [String]
    public let withDictations: DictationLoss
    /// The owner's other items and messages that hold the same words, or all the main ones near each other.
    public let alsoIn: [Place]
    /// Other memories with the same main words. Each has its own Forget.
    public let similar: [MemoryVersion]
    /// The versions and the messages it was asked about, so Forget never takes words that were not shown.
    let versions: Set<String>
    let requests: Set<String>

    /// It was asked for in a message, which goes with every copy.
    public var erasesMessages: Bool { !requests.isEmpty }
}

/// What Forget erased, reported after its commit and before the cleanup that can still fail.
public struct MemoryForgetReport: Equatable, Sendable {
    /// The dictations that spoke the request. The app drops its copies of them from RAM, also when they are kept.
    public let dictationIDs: [String]
    public let erasesDictations: Bool
    /// The chats with an erased message or answer.
    public let chatIDs: [String]
}

/// Where tests stop a Forget.
enum ForgetStep: CaseIterable, Sendable {
    /// Everything that can refuse has run, and nothing is written yet.
    case prepared
    /// The words are erased, and the log and the audio file are not cleaned yet.
    case committed
}

extension LocalStore {
    /// What Forget, Remove This Version with `version`, or without an id Forget All Memories would do. A dictation that is
    /// still in the dictation journal is moved to the library first, so it is named too.
    public func memoryForgetQuestion(id: String?, version: String? = nil) async throws -> MemoryForgetQuestion {
        try await exclusive {
            try await self.reconcileDictationJournals()
            let journaled = try await self.journaledRequests(of: id, version: version)
            return try await self.read { db in
                let scope = try ForgetScope(db, id: id, version: version, journaled: journaled)
                // Over every memory at once, "Also said in" would name much of the library and help nobody.
                let mentions = MemoryMentions(id == nil ? [] : scope.plan.words)
                let others = try MemoryStore.versions(
                    db, where: "expired_at IS NULL AND valid_to IS NULL AND memory_id != ?", [id])
                return MemoryForgetQuestion(
                    memoryID: id, version: version, answers: scope.plan.answers, dictationIDs: scope.dictations,
                    savingDictationIDs: journaled.sorted(),
                    withDictations: .init(
                        answers: scope.answersWithDictations,
                        memories: try MemoryStore.versions(
                            db, where: "memory.id IN (SELECT value FROM json_each(?))",
                            [try MemoryEraser.list(scope.taken.versions)]), learnedWords: scope.learnedWords),
                    alsoIn: id == nil
                        ? []
                        : try mentions.places(
                            db, requests: scope.plan.requests,
                            except: Set(scope.plan.requests + scope.plan.dictations)),
                    similar: others.filter { mentions.matches($0.words) },
                    versions: Set(scope.plan.versions), requests: Set(scope.plan.requests))
            }
        }
    }

    /// Erases a memory and what Halo made from it, without Undo, in one transaction (add-agent-memory D6). When it
    /// throws, nothing is forgotten: `changed` when it would erase anything else than the question showed, and `stillSaving`
    /// when a dictation to erase cannot leave the journal yet.
    ///
    /// False when the log or an audio file could not be cleaned yet. The words are gone from the library either way, and
    /// the next open or retention tries again.
    @discardableResult
    public func forgetMemory(
        _ question: MemoryForgetQuestion, eraseDictation: Bool,
        onCommit: (@MainActor @Sendable (MemoryForgetReport) -> Void)? = nil
    ) async throws -> Bool {
        try await exclusive {
            // Everything that can refuse comes before the one commit.
            if eraseDictation { try await self.reconcileDictationJournals(ids: Set(question.dictationIDs)) }
            let journaled = try await self.journaledRequests(of: question.memoryID, version: question.version)
            if eraseDictation, !journaled.isEmpty { throw MemoryError.stillSaving }
            try self.afterForgetStep?(.prepared)
            let (report, paths) = try await self.write { db in
                let scope = try ForgetScope(
                    db, id: question.memoryID, version: question.version, journaled: journaled)
                guard scope.matches(question, eraseDictation: eraseDictation) else { throw MemoryError.changed }
                try MemoryEraser.erase(db, scope.plan)
                let paths =
                    eraseDictation ? try Self.deleteDictationRows(db, ids: scope.dictations, erasing: true) : []
                let chats = Set(scope.plan.chats + (eraseDictation ? scope.taken.chats : []))
                return (
                    MemoryForgetReport(
                        dictationIDs: scope.dictations, erasesDictations: eraseDictation, chatIDs: chats.sorted()),
                    paths
                )
            }
            await onCommit?(report)
            return await self.cleanUpAfterForget(paths)
        }
    }

    /// Delete on a message that Halo refused to remember (D4): the message, its copies, every answer after them and the
    /// dictations that spoke it, in one transaction like Forget and without Undo. Throws `stillSaving` before it writes.
    @discardableResult
    public func eraseRefusedMessage(
        versionID: String, onCommit: (@MainActor @Sendable (MemoryForgetReport) -> Void)? = nil
    ) async throws -> Bool {
        try await exclusive {
            let spoken = try await self.read { db in
                try MemoryEraser.plan(db, versions: [], message: versionID).dictations
            }
            try await self.reconcileDictationJournals(ids: Set(spoken))
            for id in spoken where try await self.isJournaled(id) { throw MemoryError.stillSaving }
            let (report, paths) = try await self.write { db in
                let plan = try MemoryEraser.plan(db, versions: [], message: versionID)
                guard plan.requests.contains(versionID) else { throw MemoryError.notFound }
                try MemoryEraser.erase(db, plan)
                let kept = try String.fetchAll(
                    db, sql: "SELECT id FROM dictation WHERE id IN (SELECT value FROM json_each(?))",
                    arguments: [try MemoryEraser.list(plan.dictations)])
                let paths = try Self.deleteDictationRows(db, ids: kept, erasing: true)
                return (
                    MemoryForgetReport(
                        dictationIDs: plan.dictations, erasesDictations: true, chatIDs: plan.chats.sorted()), paths
                )
            }
            await onCommit?(report)
            return await self.cleanUpAfterForget(paths)
        }
    }

    /// True when the log and the audio files are clean. The next open or retention does the rest.
    private func cleanUpAfterForget(_ paths: [String]) async -> Bool {
        let isLogClean = await deferringCleanup("memory") {
            try self.afterForgetStep?(.committed)
            try await self.requireFullTruncate()
            try await self.finishMeetingPurgesAfterTruncate()
        }
        // The file goes only after the log, which can still hold its key.
        guard isLogClean else { return false }
        var isClean = true
        for path in paths {
            let isRemoved = await deferringCleanup("audio") { try self.removeRelative(path) }
            isClean = isClean && isRemoved
        }
        return isClean
    }

    /// The spoken requests that cannot leave the dictation journal yet.
    private func journaledRequests(of id: String?, version: String?) async throws -> Set<String> {
        let spoken = try await read { db in
            try MemoryEraser.plan(db, versions: try Self.forgettable(db, id: id, version: version)).dictations
        }
        var journaled: Set<String> = []
        for id in spoken where try await isJournaled(id) { journaled.insert(id) }
        return journaled
    }

    /// The versions that Forget erases: all of them, or every past row with the words of one.
    fileprivate static func forgettable(_ db: Database, id: String?, version: String?) throws -> [String] {
        let rows = try MemoryStore.versions(db, where: "memory_id = COALESCE(?, memory_id)", [id])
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

    /// The same for Delete on a message that Halo refused to remember, which takes the dictations that spoke it.
    public func memoryLoss(fromRefusedMessage versionID: String) async throws -> MemoryLoss {
        let spoken = try await exclusive {
            try await self.read { db in try MemoryEraser.plan(db, versions: [], message: versionID).dictations }
        }
        return try await memoryLoss(from: [.dictations(spoken)])
    }

    /// The same for every dictation or every chat, those in Trash included.
    public func memoryLoss(fromAll kind: MemorySource.Kind) async throws -> MemoryLoss {
        let table = kind == .dictation ? "dictation" : "ask_conversation"
        let ids = try await exclusive {
            try await self.read { db in try String.fetchAll(db, sql: "SELECT id FROM \(table)") }
        }
        return try await memoryLoss(from: [kind == .dictation ? .dictations(ids) : .chats(ids)])
    }

    /// Undo of Keep, while another source still holds each fact.
    public func unkeepMemories(ids: [String]) async throws {
        try await exclusive {
            try await self.write { db in
                for version in try MemoryStore.versions(
                    db, where: "memory_id IN (SELECT value FROM json_each(?))", [try MemoryEraser.list(ids)])
                where version.sources.contains(where: { $0.kind == .kept }) {
                    guard version.sources.contains(where: { $0.kind != .kept && !$0.isMissing }) else {
                        throw MemoryError.changed
                    }
                    try db.execute(
                        sql: "DELETE FROM memory_source WHERE version_id = ? AND kind = 'kept'", arguments: [version.id]
                    )
                }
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

/// Everything one Forget reaches, read for the question and again in the transaction that erases it.
private struct ForgetScope {
    let plan: MemoryEraser.Plan
    /// The spoken requests that still exist.
    let dictations: [String]
    /// The facts that came only from those dictations. Erasing the dictations erases them.
    let taken: MemoryEraser.Plan
    let answersWithDictations: Int
    let learnedWords: [String]

    init(_ db: Database, id: String?, version: String?, journaled: Set<String>) throws {
        plan = try MemoryEraser.plan(db, versions: try LocalStore.forgettable(db, id: id, version: version))
        dictations = try plan.dictations.filter { id in
            try journaled.contains(id)
                || Bool.fetchOne(
                    db, sql: "SELECT EXISTS (SELECT 1 FROM dictation WHERE id = ?)", arguments: [id]) == true
        }
        let own = Set(plan.versions)
        taken = try MemoryEraser.plan(
            db, versions: try MemorySources.lost(db, to: [.dictations(dictations)]).filter { !own.contains($0) })
        answersWithDictations = try MemoryEraser.answers(db, of: [plan, taken])
        learnedWords = try LearnedSources.wordsTaught(db, onlyBy: dictations)
    }

    func matches(_ question: MemoryForgetQuestion, eraseDictation: Bool) -> Bool {
        guard Set(plan.versions) == question.versions, Set(plan.requests) == question.requests,
            plan.answers == question.answers, Set(dictations) == Set(question.dictationIDs)
        else { return false }
        guard eraseDictation else { return true }
        let shown = question.withDictations
        return answersWithDictations == shown.answers && learnedWords == shown.learnedWords
            && Set(taken.versions) == Set(shown.memories.map(\.id))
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

    /// `requests` are the messages that asked for it. One with the same text that is not known to be a copy of them, from
    /// a chat branched before v44, is the owner's to decide about. So is a chat that only says it in its title, named by
    /// its first message.
    func places(
        _ db: Database, requests: [String], except known: Set<String>
    ) throws -> [MemoryForgetQuestion.Place] {
        let indexes: [(kind: MemorySource.Kind, fts: String, column: String, text: String, sql: String)] = [
            (
                .note, "note_fts", "", "note.title || ' ' || note.body",
                """
                SELECT note.id, note.trashed_at IS NOT NULL AS trashed FROM note
                JOIN note_fts ON note_fts.rowid = note.rowid WHERE
                """
            ),
            (
                .dictation, "dictation_fts", "",
                "COALESCE(dictation.corrected_text, dictation.cleaned_text, dictation.raw_text)",
                """
                SELECT dictation.id, dictation.trashed_at IS NOT NULL AS trashed FROM dictation
                JOIN dictation_fts ON dictation_fts.rowid = dictation.rowid WHERE
                """
            ),
            (
                .meeting, "transcript_fts", "", "transcript_segment.text",
                """
                SELECT meeting.id, meeting.trashed_at IS NOT NULL AS trashed FROM transcript_segment
                JOIN transcript_fts ON transcript_fts.rowid = transcript_segment.rowid
                JOIN meeting ON meeting.id = meeting_id WHERE
                """
            ),
            (
                .ask, "ask_fts", "your_words : ", "ask_version.text",
                """
                SELECT ask_version.id, ask_conversation.trashed_at IS NOT NULL AS trashed FROM ask_version
                JOIN ask_fts ON ask_fts.rowid = ask_version.rowid
                JOIN ask_turn ON ask_turn.id = turn_id JOIN ask_conversation ON ask_conversation.id = conversation_id
                WHERE
                """
            ),
        ]
        var found: [MemoryForgetQuestion.Place] = []
        func add(_ rows: [Row], _ kind: MemorySource.Kind) {
            for row in rows {
                let place = MemoryForgetQuestion.Place(kind: kind, id: row["id"], isInTrash: row["trashed"])
                if !known.contains(place.id), !found.contains(place) { found.append(place) }
            }
        }
        for index in indexes {
            for (words, terms) in zip(words, terms) {
                var query = MemoryEraser.phrase(words)
                if !terms.isEmpty {
                    let near = terms.map { term in
                        term.prefix.map { "\(MemoryEraser.phrase($0)) *" } ?? MemoryEraser.phrase(term.text)
                    }
                    query += " OR NEAR(\(near.joined(separator: " ")), 60)"
                }
                add(
                    try Row.fetchAll(
                        db, sql: "\(index.sql) \(index.fts) MATCH ?", arguments: ["\(index.column)(\(query))"]),
                    index.kind)
                if MemoryEraser.isUnspaced(words) {
                    add(
                        try Row.fetchAll(
                            db, sql: "\(index.sql) instr(\(index.text), ?) > 0", arguments: [words]), index.kind)
                }
            }
        }
        // A call's summary says it in its own lines, which no word index holds.
        let summarized = try Row.fetchAll(
            db,
            sql: """
                SELECT coalesce(heading || ' ', '') || text AS said, meeting.id, meeting.trashed_at IS NOT NULL AS trashed
                FROM meeting_summary_line JOIN meeting_summary ON meeting_summary.id = summary_id
                JOIN meeting ON meeting.id = meeting_id
                """
        ).filter { matches($0["said"]) }
        add(summarized, .meeting)
        let same = try Row.fetchAll(
            db,
            sql: """
                SELECT ask_version.id, ask_conversation.trashed_at IS NOT NULL AS trashed FROM ask_version
                JOIN ask_turn ON ask_turn.id = turn_id JOIN ask_conversation ON ask_conversation.id = conversation_id
                WHERE text != ? AND text IN (
                  SELECT text FROM ask_version WHERE id IN (SELECT value FROM json_each(?)))
                """, arguments: [MemoryEraser.forgotten, try MemoryEraser.list(requests)])
        let titled = try Row.fetchAll(
            db,
            sql: """
                SELECT title, ask_version.id, trashed_at IS NOT NULL AS trashed FROM ask_conversation
                JOIN ask_version ON ask_version.rowid = (
                  SELECT min(message.rowid) FROM ask_turn JOIN ask_version AS message ON message.turn_id = ask_turn.id
                  WHERE conversation_id = ask_conversation.id)
                WHERE ask_conversation.id NOT IN (
                  SELECT conversation_id FROM ask_turn JOIN ask_version ON ask_version.turn_id = ask_turn.id
                  WHERE ask_version.id IN (SELECT value FROM json_each(?)))
                """, arguments: [try MemoryEraser.list(requests)]
        ).filter { matches($0["title"]) }
        add(same + titled, .ask)
        return found
    }
}
