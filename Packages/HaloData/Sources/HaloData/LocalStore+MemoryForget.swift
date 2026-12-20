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
        /// The rows to remove when superseded text says it: earlier versions of a note, old titles, what a retry replaced in
        /// a dictation, or earlier summaries of a call. Nil when the item says it now.
        let earlier: [String]?

        public var isEarlier: Bool { earlier != nil }
    }

    /// A file in a message that asked for it. The same file in another message stays.
    public struct File: Hashable, Sendable {
        public let id: String
        public let name: String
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
    /// The owner's other items and messages that hold the same words, or all the main ones near each other. An item is
    /// here twice when its earlier text says it too. The owner can have all the earlier text removed with Forget.
    public let alsoIn: [Place]
    public let files: [File]
    /// Other memories that say it, each with its current version or else the last one that did. Each has its own Forget.
    public let similar: [MemoryVersion]
    /// The versions and the messages it was asked about, so Forget never takes words that were not shown.
    let versions: Set<String>
    let requests: Set<String>
    let replies: ForgetReplies

    /// How many answers will be cleared with these choices.
    public func answers(eraseDictation: Bool, removeEarlier: Bool) -> Int {
        replies.cleared(eraseDictation, removeEarlier).count
    }

    /// It was asked for in a message, which goes with every copy.
    public var erasesMessages: Bool { !requests.isEmpty }
}

/// The answers that still say something, and which part of a Forget clears them.
struct ForgetReplies: Equatable {
    let always: Set<String>
    let withDictations: Set<String>
    /// Those that read an earlier version of a note.
    let withEarlier: Set<String>

    func cleared(_ eraseDictation: Bool, _ removeEarlier: Bool) -> Set<String> {
        always.union(eraseDictation ? withDictations : []).union(removeEarlier ? withEarlier : [])
    }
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
                var named: Set<String> = []
                let others = try MemoryStore.versions(db, where: "memory_id != ?", [id])
                    .filter { mentions.matches($0.words) }
                let similar = (others.filter(\.isOpen) + others.filter { !$0.isOpen })
                    .filter { named.insert($0.memoryID).inserted }
                return MemoryForgetQuestion(
                    memoryID: id, version: version, answers: scope.replies.always.count, dictationIDs: scope.dictations,
                    savingDictationIDs: journaled.sorted(),
                    withDictations: .init(
                        answers: scope.replies.cleared(true, false).count,
                        memories: try MemoryStore.versions(
                            db, where: "memory.id IN (SELECT value FROM json_each(?))",
                            [try MemoryEraser.list(scope.taken.versions)]), learnedWords: scope.learnedWords),
                    alsoIn: id == nil ? [] : try mentions.places(db, beside: scope.plan) + scope.earlier,
                    files: scope.files, similar: similar,
                    versions: Set(scope.plan.versions), requests: Set(scope.plan.requests),
                    replies: scope.replies)
            }
        }
    }

    /// The items and messages that say a memory now, for its page, which reads them again after each change. Forget's
    /// question also reads attached files and what the items said before.
    public func memoryPlaces(id: String) async throws -> [MemoryForgetQuestion.Place] {
        try await exclusive {
            try await self.read { db in
                let plan = try MemoryEraser.plan(db, versions: try Self.forgettable(db, id: id, version: nil))
                return try MemoryMentions(plan.words).places(db, beside: plan, readsFiles: false)
            }
        }
    }

    /// Erases a memory and what Halo made from it, without Undo, in one transaction (add-agent-memory D6). When it
    /// throws, nothing is forgotten: `changed` when it would erase anything else than the question showed, and `stillSaving`
    /// when a dictation to erase cannot leave the journal yet. `removeEarlier` takes the earlier text that the question
    /// named, and `deleteFiles` the files of the erased messages.
    ///
    /// False when the log or an audio file could not be cleaned yet. The words are gone from the library either way, and
    /// the next open or retention tries again.
    @discardableResult
    public func forgetMemory(
        _ question: MemoryForgetQuestion, eraseDictation: Bool, removeEarlier: Bool = true, deleteFiles: Bool = true,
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
                guard
                    scope.matches(
                        question, eraseDictation: eraseDictation, removeEarlier: removeEarlier, deleteFiles: deleteFiles
                    )
                else { throw MemoryError.changed }
                try MemoryEraser.erase(db, scope.plan)
                if removeEarlier { try MemoryEraser.clear(db, replies: Array(scope.replies.withEarlier)) }
                var paths =
                    eraseDictation ? try Self.deleteDictationRows(db, ids: scope.dictations, erasing: true) : []
                if removeEarlier { try MemoryEarlierText.remove(db, scope.earlier) }
                if deleteFiles { paths += try MemoryEraser.deleteFiles(db, of: scope.plan) }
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

    /// Delete on a message that Halo refused to remember (D4): the message, its copies and files, every answer after them
    /// and the dictations that spoke it, in one transaction like Forget and without Undo. Throws `stillSaving` before it writes.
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
                let paths =
                    try Self.deleteDictationRows(db, ids: kept, erasing: true) + MemoryEraser.deleteFiles(db, of: plan)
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
        // A file goes only after the log, which can still hold its key.
        guard isLogClean else { return false }
        var isClean = true
        for path in paths {
            let isRemoved = await deferringCleanup("file") { try self.removeRelative(path) }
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
                    answers: try MemoryEraser.answers(db, of: MemoryEraser.plan(db, versions: lost)).count)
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
    let replies: ForgetReplies
    let learnedWords: [String]
    let files: [MemoryForgetQuestion.File]
    /// The text that items outside this Forget said before.
    let earlier: [MemoryForgetQuestion.Place]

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
        learnedWords = try LearnedSources.wordsTaught(db, onlyBy: dictations)
        files = try MemoryEraser.files(db, of: plan)
        earlier = id == nil ? [] : try MemoryEarlierText.places(db, MemoryMentions(plan.words), beside: plan)
        replies = ForgetReplies(
            always: try MemoryEraser.answers(db, of: plan), withDictations: try MemoryEraser.answers(db, of: taken),
            withEarlier: try MemoryEarlierText.answers(db, reading: earlier))
    }

    /// True when Forget with these choices erases what the question showed, and nothing else.
    func matches(
        _ question: MemoryForgetQuestion, eraseDictation: Bool, removeEarlier: Bool, deleteFiles: Bool
    ) -> Bool {
        guard Set(plan.versions) == question.versions, Set(plan.requests) == question.requests,
            Set(dictations) == Set(question.dictationIDs),
            replies.cleared(eraseDictation, removeEarlier) == question.replies.cleared(eraseDictation, removeEarlier),
            !removeEarlier || Set(earlier) == Set(question.alsoIn.filter(\.isEarlier)),
            !deleteFiles || files == question.files
        else { return false }
        guard eraseDictation else { return true }
        let shown = question.withDictations
        return learnedWords == shown.learnedWords && Set(taken.versions) == Set(shown.memories.map(\.id))
    }
}

/// Finds what else says a memory: the same words, or all of its main words near each other. Reworded text can be missed.
struct MemoryMentions {
    private let words: [String]
    private let phrases: MemoryPhrases
    /// One main word alone says too little, so a memory with only one has none here.
    private let terms: [[(text: String, prefix: String?)]]
    /// As the search index counts them.
    private static let near = 60

    init(_ words: [String]) {
        self.words = words
        phrases = MemoryPhrases(words)
        terms = words.map { words in
            let terms = AskQueryTerms.parse(words, now: Date(), calendar: .current).terms
            return terms.count > 1 ? terms.map { ($0.text, $0.prefix) } : []
        }
    }

    func matches(_ text: String?) -> Bool {
        guard let text else { return false }
        let tokens = MemoryPhrases.tokens(text)
        return phrases.isSaid(in: tokens) || terms.contains { Self.areNear($0, in: tokens) }
    }

    private static func areNear(_ terms: [(text: String, prefix: String?)], in tokens: [String]) -> Bool {
        guard !terms.isEmpty else { return false }
        var last = [Int?](repeating: nil, count: terms.count)
        for (place, token) in tokens.enumerated() {
            var isTerm = false
            for (index, term) in terms.enumerated()
            where token == term.text || term.prefix.map(token.hasPrefix) == true {
                last[index] = place
                isTerm = true
            }
            if isTerm, last.allSatisfy({ $0.map { place - $0 <= near + terms.count } == true }) { return true }
        }
        return false
    }

    /// What says it now, outside of what this Forget erases. A message with the same text as the request that is not known
    /// to be a copy of it, from a chat branched before v44, is the owner's to decide about. So is a chat that only says
    /// it in its title, named by its first message.
    func places(
        _ db: Database, beside plan: MemoryEraser.Plan, readsFiles: Bool = true
    ) throws -> [MemoryForgetQuestion.Place] {
        let indexes: [(kind: MemorySource.Kind, fts: String, column: String, sql: String, text: String)] = [
            (
                .note, "note_fts", "",
                """
                SELECT note.id, note.trashed_at IS NOT NULL AS trashed, COALESCE(note.title || ' ', '') || note.body AS said
                FROM note
                """, "JOIN note_fts ON note_fts.rowid = note.rowid"
            ),
            (
                .dictation, "dictation_fts", "",
                """
                SELECT dictation.id, dictation.trashed_at IS NOT NULL AS trashed,
                  dictation.raw_text || ' . ' || COALESCE(dictation.cleaned_text, '') || ' . '
                  || COALESCE(dictation.corrected_text, '') AS said FROM dictation
                """, "JOIN dictation_fts ON dictation_fts.rowid = dictation.rowid"
            ),
            (
                .meeting, "transcript_fts", "",
                """
                SELECT meeting.id, meeting.trashed_at IS NOT NULL AS trashed, transcript_segment.text AS said
                FROM transcript_segment JOIN meeting ON meeting.id = meeting_id
                """, "JOIN transcript_fts ON transcript_fts.rowid = transcript_segment.rowid"
            ),
            (
                .ask, "ask_fts", "your_words : ",
                """
                SELECT ask_version.id, ask_conversation.trashed_at IS NOT NULL AS trashed, ask_version.text AS said
                FROM ask_version JOIN ask_turn ON ask_turn.id = turn_id
                JOIN ask_conversation ON ask_conversation.id = conversation_id
                """, "JOIN ask_fts ON ask_fts.rowid = ask_version.rowid"
            ),
        ]
        let known = Set(plan.requests + plan.dictations)
        var found: [MemoryForgetQuestion.Place] = []
        func add(_ rows: [Row], _ kind: MemorySource.Kind) {
            for row in rows {
                let place = MemoryForgetQuestion.Place(
                    kind: kind, id: row["id"], isInTrash: row["trashed"], earlier: nil)
                if !known.contains(place.id), !found.contains(place) { found.append(place) }
            }
        }
        func addScanned(_ sql: String, _ kind: MemorySource.Kind) throws {
            var rows: [Row] = []
            let all = try Row.fetchCursor(db, sql: sql)
            while let row = try all.next() {
                if matches(row["said"]) { rows.append(row.copy()) }
            }
            add(rows, kind)
        }
        // The index splits other scripts in its own way, so there every item is read.
        let isPlain = words.allSatisfy { $0.utf8.allSatisfy { $0 < 0x80 } }
        for index in indexes {
            guard isPlain else {
                try addScanned(index.sql, index.kind)
                continue
            }
            for (words, terms) in zip(words, terms) {
                var query = Self.quoted(words)
                if !terms.isEmpty {
                    let near = terms.map { term in term.prefix.map { "\(Self.quoted($0)) *" } ?? Self.quoted(term.text)
                    }
                    query += " OR NEAR(\(near.joined(separator: " ")), \(Self.near))"
                }
                add(
                    try Row.fetchAll(
                        db, sql: "\(index.sql) \(index.text) WHERE \(index.fts) MATCH ?",
                        arguments: ["\(index.column)(\(query))"]), index.kind)
            }
        }
        // A call's title, and the lines of its summary, are in no index.
        try addScanned("SELECT id, trashed_at IS NOT NULL AS trashed, title AS said FROM meeting", .meeting)
        try addScanned(
            """
            SELECT coalesce(heading || ' ', '') || text AS said, meeting.id, meeting.trashed_at IS NOT NULL AS trashed
            FROM meeting_summary_line JOIN meeting_summary ON meeting_summary.id = summary_id
            JOIN meeting ON meeting.id = meeting_id WHERE is_current = 1
            """, .meeting)
        if readsFiles {
            // Nor are the names and the text of attached files.
            try addScanned(
                """
                SELECT ask_version_attachment.name || ' . ' || COALESCE(extracted_text, '') AS said, ask_version.id,
                  ask_conversation.trashed_at IS NOT NULL AS trashed
                FROM ask_version_attachment JOIN ask_blob ON ask_blob.hash = blob_hash
                JOIN ask_version ON ask_version.id = version_id JOIN ask_turn ON ask_turn.id = turn_id
                JOIN ask_conversation ON ask_conversation.id = conversation_id
                """, .ask)
        }
        let requests = try MemoryEraser.list(plan.requests)
        let same = try Row.fetchAll(
            db,
            sql: """
                SELECT ask_version.id, ask_conversation.trashed_at IS NOT NULL AS trashed FROM ask_version
                JOIN ask_turn ON ask_turn.id = turn_id JOIN ask_conversation ON ask_conversation.id = conversation_id
                WHERE text != ? AND text IN (
                  SELECT text FROM ask_version WHERE id IN (SELECT value FROM json_each(?)))
                """, arguments: [MemoryEraser.forgotten, requests])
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
                """, arguments: [requests]
        ).filter { matches($0["title"]) }
        add(same + titled, .ask)
        return found
    }

    private static func quoted(_ words: String) -> String { "\"\(words.replacing("\"", with: " "))\"" }
}

/// Text that an item said before and that Halo still keeps: Ask can read a note's earlier versions, and a replaced
/// transcript, summary or title can be put back.
enum MemoryEarlierText {
    static func places(
        _ db: Database, _ mentions: MemoryMentions, beside plan: MemoryEraser.Plan
    ) throws -> [MemoryForgetQuestion.Place] {
        var rows: [String: [String]] = [:]
        var order: [(kind: MemorySource.Kind, id: String, isInTrash: Bool)] = []
        func add(_ kind: MemorySource.Kind, _ row: Row, _ earlier: String) {
            let id: String = row["item"]
            if rows[id] == nil { order.append((kind, id, row["trashed"])) }
            rows[id, default: []].append(earlier)
        }
        // Versions share their unchanged pieces, so each piece is read once.
        var pieces: [String: (isSaid: Bool, isCut: Bool)] = [:]
        let versions = try Row.fetchAll(
            db,
            sql: """
                SELECT note_version.id, note.id AS item, note.trashed_at IS NOT NULL AS trashed FROM note_version
                JOIN note ON note.id = note_id WHERE note_version.id IS NOT current_version_id
                ORDER BY note_version.created_at, note_version.id
                """)
        for version in versions {
            let id: String = version["id"]
            var isSaid = false
            var isCut = false
            for hash in try String.fetchAll(
                db.cachedStatement(sql: "SELECT section_hash FROM note_version_section WHERE version_id = ?"),
                arguments: [id])
            {
                if pieces[hash] == nil {
                    let text = try SectionManifest.pieceText(db, hash: hash)
                    pieces[hash] = (mentions.matches(text), text.last?.isNewline != true)
                }
                isSaid = isSaid || pieces[hash]?.isSaid == true
                isCut = isCut || pieces[hash]?.isCut == true
            }
            // A long section is cut anywhere, also inside the sentence.
            if try isSaid || isCut && mentions.matches(SectionManifest.body(db, versionID: id)) {
                add(.note, version, id)
            }
        }
        // Undo of a rename brings the old title back. A chat is named by its first message, and one that holds the request
        // loses its old titles with it.
        for field in try Row.fetchAll(
            db,
            sql: """
                SELECT change_field.id, object_kind, owner.item, trashed_at IS NOT NULL AS trashed, title, before_value,
                  after_value
                FROM change_field JOIN (
                  SELECT 'note' AS kind, id, id AS item, title, trashed_at FROM note
                  UNION ALL SELECT 'meeting', id, id, title, trashed_at FROM meeting
                  UNION ALL SELECT 'ask_conversation', ask_conversation.id, ask_version.id, title, trashed_at
                  FROM ask_conversation JOIN ask_version ON ask_version.rowid = (
                    SELECT min(message.rowid) FROM ask_turn JOIN ask_version AS message ON message.turn_id = ask_turn.id
                    WHERE conversation_id = ask_conversation.id)
                  WHERE ask_conversation.id NOT IN (
                    SELECT conversation_id FROM ask_turn JOIN ask_version ON ask_version.turn_id = ask_turn.id
                    WHERE ask_version.id IN (SELECT value FROM json_each(?)))
                ) AS owner ON owner.kind = object_kind AND owner.id = object_id
                WHERE field_name = 'title'
                """, arguments: [try MemoryEraser.list(plan.requests)])
        {
            let now: String? = field["title"]
            let values: [String?] = [field["before_value"], field["after_value"]]
            guard values.contains(where: { $0 != now && mentions.matches($0) }) else { continue }
            let owner: String = field["object_kind"]
            add(MemorySource.Kind(rawValue: owner) ?? .ask, field, field["id"])
        }
        for dictation in try Row.fetchAll(
            db,
            sql: """
                SELECT id AS item, trashed_at IS NOT NULL AS trashed, previous_text, previous_cleaned_text,
                  previous_corrected_text FROM dictation
                WHERE previous_text IS NOT NULL AND id NOT IN (SELECT value FROM json_each(?))
                """, arguments: [try MemoryEraser.list(plan.dictations)])
        {
            let texts: [String?] = [
                dictation["previous_text"], dictation["previous_cleaned_text"], dictation["previous_corrected_text"],
            ]
            if texts.contains(where: mentions.matches) { add(.dictation, dictation, dictation["item"]) }
        }
        for line in try Row.fetchAll(
            db,
            sql: """
                SELECT meeting_summary.id, meeting.id AS item, meeting.trashed_at IS NOT NULL AS trashed,
                  coalesce(heading || ' ', '') || text || ' . ' || machine_text AS said
                FROM meeting_summary_line JOIN meeting_summary ON meeting_summary.id = summary_id
                JOIN meeting ON meeting.id = meeting_id WHERE is_current = 0
                """)
        where mentions.matches(line["said"]) && rows[line["item"]]?.contains(line["id"]) != true {
            add(.meeting, line, line["id"])
        }
        return order.map { .init(kind: $0.kind, id: $0.id, isInTrash: $0.isInTrash, earlier: rows[$0.id]?.sorted()) }
    }

    /// The answers that read one of these versions of a note, and those being written from such a note, which stop when it
    /// changes.
    static func answers(_ db: Database, reading places: [MemoryForgetQuestion.Place]) throws -> Set<String> {
        try String.fetchSet(
            db,
            sql: """
                SELECT ask_reply.id FROM retrieval_chunk
                JOIN ask_reply_retrieval_input ON chunk_id = retrieval_chunk.id
                JOIN ask_reply ON ask_reply.id = reply_id
                WHERE meeting_inputs_erased = 0 AND kind = 'note' AND (revision IN (SELECT value FROM json_each(?))
                  OR state IN ('waiting', 'writing') AND note_id IN (SELECT value FROM json_each(?)))
                """,
            arguments: [
                try MemoryEraser.list(places.flatMap { $0.earlier ?? [] }),
                try MemoryEraser.list(places.filter { $0.kind == .note }.map(\.id)),
            ])
    }

    /// What each item says now stays. An Undo that would need the removed text is gone.
    static func remove(_ db: Database, _ places: [MemoryForgetQuestion.Place]) throws {
        let ids = places.flatMap { $0.earlier ?? [] }
        guard !ids.isEmpty else { return }
        let rows: StatementArguments = [try MemoryEraser.list(ids)]
        let listed = "SELECT value FROM json_each(?)"
        try GraphLifecycle.removeNoteVersions(db, matching: listed, arguments: rows)
        let versions = try String.fetchAll(
            db, sql: "DELETE FROM note_version WHERE id IN (\(listed)) RETURNING id", arguments: rows)
        // The index drops them at its next run. Their words go now.
        try db.execute(
            sql: "DELETE FROM retrieval_chunk WHERE kind = 'note' AND revision IN (\(listed))", arguments: rows)
        try ChangeJournal.tombstoneRemovedVersions(db, versionIDs: versions)
        for place in places where place.kind == .note { try NoteGraph.dropStaleEvidence(db, noteID: place.id) }
        try MemorySources.dropPlaces(db)
        try db.execute(
            sql: """
                UPDATE change_set SET undo_state = 'tombstone' WHERE id IN (
                  SELECT change_set_id FROM change_field
                  WHERE field_name = 'title' AND id IN (\(listed)))
                """, arguments: rows)
        try db.execute(
            sql: """
                UPDATE change_field SET before_value = NULL, after_value = NULL
                WHERE field_name = 'title' AND id IN (\(listed))
                """, arguments: rows)
        try db.execute(
            sql: "DELETE FROM dictation_previous_replacement WHERE dictation_id IN (\(listed))", arguments: rows)
        try db.execute(
            sql: """
                UPDATE dictation SET previous_text = NULL, previous_cleaned_text = NULL, previous_corrected_text = NULL,
                  previous_engine = NULL, previous_decode_ms = NULL, previous_cleanup_model = NULL,
                  previous_cleanup_ms = NULL, previous_ai_edit_undone = 0, previous_speech_ms = NULL,
                  previous_word_count = NULL
                WHERE id IN (\(listed))
                """, arguments: rows)
        try db.execute(
            sql: "DELETE FROM meeting_summary WHERE is_current = 0 AND id IN (\(listed))", arguments: rows)
    }
}
