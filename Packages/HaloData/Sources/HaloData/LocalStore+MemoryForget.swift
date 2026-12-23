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
        /// Nil when the item says it now.
        public internal(set) var earlier: Earlier?

        public var isEarlier: Bool { earlier != nil }
    }

    /// What an item said before and still keeps. The rows here are what goes with the choice for their form.
    public struct Earlier: Hashable, Sendable {
        public enum Form: Sendable {
            /// The owner wrote or said it, so it goes only when they choose that.
            case own
            /// A summary line that only Halo wrote and that is in no window, and Halo's own first sentence of a line that
            /// still shows.
            case halo
            /// The main words near each other. It is named, and Forget never removes it.
            case near
        }

        public let form: Form
        public internal(set) var versions: [String] = []
        /// The names that the owner gave some of those versions.
        public internal(set) var names: [String] = []
        /// What the dictation said before it was transcribed again.
        public internal(set) var hasTranscript = false
        /// Journal rows of renames.
        public internal(set) var titles: [String] = []
        /// Journal rows of the names a call's speakers and its call audio were given.
        public internal(set) var speakerNames: [String] = []
        /// The call audio's name says it while the call's speakers hide it, so the owner cannot rename it: Erase
        /// clears it through the journal. It is the meeting's current name, not an old one.
        public internal(set) var hiddenCallLabel = false
        /// The journal rows that hold that hidden name, kept apart from `speakerNames` (old names).
        var callLabelFields: [String] = []
        /// Summary lines that go.
        var lines: [String] = []
        /// Summary lines that stay, without the words Halo wrote first.
        var originals: [String] = []
        /// Journal values of summary lines.
        var edits: [Edit] = []

        struct Edit: Hashable, Sendable {
            let id: String
            let column: String
            let line: String
        }

        /// How many lines of summaries lose something.
        public var lineCount: Int { Set(lines + originals + edits.map(\.line)).count }
        /// Those of them that go as a whole.
        public var removedLineCount: Int { Set(lines).count }
    }

    /// A picture or a file that only earlier versions of notes show.
    public struct Attachment: Hashable, Sendable {
        public let id: String
        public let name: String
        public let isPicture: Bool
    }

    /// A file in a message that asked for it. The same file in another message stays.
    public struct File: Hashable, Sendable {
        public let id: String
        public let name: String
        /// Text from the clipboard, which no file holds.
        public let isPasted: Bool
    }

    /// The messages that asked to remember it, as they are before they go.
    public struct Messages: Equatable, Sendable {
        /// With its edits, its retries and its copies in other chats, a message counts once.
        public let count: Int
        /// An edit said something else.
        public let haveEdits: Bool
        /// The chats whose title says it or was made from one of them, and becomes a date.
        public let retitledChats: Int
        /// The chats that were renamed and lose those old titles.
        public let chatsWithOldTitles: Int
    }

    public typealias Choice = MemoryForgetChoice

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
    public let messages: Messages
    /// One version for each sentence that goes, the newest first.
    public let sentences: [MemoryVersion]
    /// The dictations that spoke the request, which the owner can erase with it.
    public let dictationIDs: [String]
    /// They say nothing but the request.
    public let dictationsAreOnlyRequests: Bool
    /// Those of them that are still being saved. Until that is done, Forget works only when they are kept.
    public let savingDictationIDs: [String]
    public let withDictations: DictationLoss
    /// The owner's other items and messages that hold the same words, or all the main ones near each other. An item is
    /// here again when its earlier text says it too.
    public let alsoIn: [Place]
    /// The pictures and files that go with the earlier versions.
    public let attachments: [Attachment]
    public let files: [File]
    /// The same files are in no other message.
    public let filesAreOnlyHere: Bool
    /// Other memories that say it or come close, each with its current version or else the last one that did. When the
    /// current one only comes close, an earlier one that says it is here too. Each has its own Forget.
    public let similar: [MemoryVersion]
    /// The versions and the messages it was asked about, so Forget never takes words that were not shown.
    let versions: Set<String>
    let requests: Set<String>
    let replies: ForgetReplies

    /// How many answers will be cleared with these choices.
    public func answers(_ choices: Set<Choice>) -> Int { replies.cleared(choices).count }

    /// What is ticked at the start. Halo never offers to delete more of the owner's own work without being asked. It does
    /// not know whether the owner still has a file, so files are never ticked.
    public var startingChoices: Set<Choice> {
        var choices: Set<Choice> = []
        if alsoIn.contains(where: { $0.earlier?.form == .halo }) { choices.insert(.haloEarlier) }
        if !dictationIDs.isEmpty, dictationsAreOnlyRequests, withDictations.memories.isEmpty {
            choices.insert(.dictations)
        }
        return choices
    }
}

/// The answers that still say something, and which part of a Forget clears them.
struct ForgetReplies: Equatable {
    let always: Set<String>
    let withDictations: Set<String>
    /// Those that read an earlier version of a note.
    let withEarlier: Set<String>

    func cleared(_ choices: Set<MemoryForgetQuestion.Choice>) -> Set<String> {
        always.union(choices.contains(.dictations) ? withDictations : [])
            .union(choices.contains(.ownEarlier) ? withEarlier : [])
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
                let others = try MemoryStore.versions(db, where: "memory_id != ?", [id])
                    .filter { mentions.matches($0.words) }
                let (open, past) = (others.filter(\.isOpen), others.filter { !$0.isOpen })
                var named = Set(open.filter { mentions.isSaid(in: $0.words) }.map(\.memoryID))
                let exact = past.filter { mentions.isSaid(in: $0.words) && named.insert($0.memoryID).inserted }
                named.formUnion(open.map(\.memoryID))
                let similar = open + exact + past.filter { named.insert($0.memoryID).inserted }
                var said: Set<String> = []
                let sentences = try MemoryStore.versions(
                    db, where: "memory.id IN (SELECT value FROM json_each(?))",
                    [try MemoryEraser.list(scope.plan.versions)]
                ).filter { said.insert($0.words).inserted }
                return MemoryForgetQuestion(
                    memoryID: id, version: version, answers: scope.replies.always.count, messages: scope.messages,
                    sentences: sentences, dictationIDs: scope.dictations,
                    dictationsAreOnlyRequests: scope.dictationsAreOnlyRequests,
                    savingDictationIDs: journaled.sorted(),
                    withDictations: .init(
                        answers: scope.replies.cleared([.dictations]).count,
                        memories: try MemoryStore.versions(
                            db, where: "memory.id IN (SELECT value FROM json_each(?))",
                            [try MemoryEraser.list(scope.taken.versions)]), learnedWords: scope.learnedWords),
                    alsoIn: id == nil ? [] : try mentions.places(db, beside: scope.plan) + scope.earlier.places,
                    attachments: scope.attachments, files: scope.files, filesAreOnlyHere: scope.filesAreOnlyHere,
                    similar: similar,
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
    /// when a dictation to erase cannot leave the journal yet. `choices` is what the owner left ticked. Earlier versions of
    /// notes that are not chosen stay, and Ask no longer reads them.
    ///
    /// False when the log or an audio file could not be cleaned yet. The words are gone from the library either way, and
    /// the next open or retention tries again.
    @discardableResult
    public func forgetMemory(
        _ question: MemoryForgetQuestion, choices: Set<MemoryForgetQuestion.Choice>,
        onCommit: (@MainActor @Sendable (MemoryForgetReport) -> Void)? = nil
    ) async throws -> Bool {
        let eraseDictation = choices.contains(.dictations)
        return try await exclusive {
            // Everything that can refuse comes before the one commit.
            if eraseDictation { try await self.reconcileDictationJournals(ids: Set(question.dictationIDs)) }
            let journaled = try await self.journaledRequests(of: question.memoryID, version: question.version)
            if eraseDictation, !journaled.isEmpty { throw MemoryError.stillSaving }
            try self.afterForgetStep?(.prepared)
            let (report, paths) = try await self.write { db in
                let scope = try ForgetScope(
                    db, id: question.memoryID, version: question.version, journaled: journaled)
                guard scope.matches(question, choices) else { throw MemoryError.changed }
                try MemoryEraser.erase(db, scope.plan)
                try MemoryEraser.clear(db, replies: Array(scope.replies.cleared(choices.subtracting([.dictations]))))
                var paths =
                    eraseDictation ? try Self.deleteDictationRows(db, ids: scope.dictations, erasing: true) : []
                if choices.contains(.haloEarlier) { try scope.earlier.remove(db, .halo) }
                if choices.contains(.ownEarlier) {
                    try scope.earlier.remove(db, .own)
                } else {
                    try scope.earlier.keepFromAsk(db)
                }
                if choices.contains(.files) { paths += try MemoryEraser.deleteFiles(db, of: scope.plan) }
                let chats = Set(scope.plan.chats + (eraseDictation ? scope.taken.chats : []))
                return (
                    MemoryForgetReport(
                        dictationIDs: scope.dictations, erasesDictations: eraseDictation, chatIDs: chats.sorted()),
                    paths
                )
            }
            await onCommit?(report)
            return await self.cleanUpAfterForget(
                paths, sweeps: choices.contains(.ownEarlier) && !question.attachments.isEmpty)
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
    private func cleanUpAfterForget(_ paths: [String], sweeps: Bool = false) async -> Bool {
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
        if sweeps {
            let isSwept = await deferringCleanup("file") { try await self.sweepAttachmentFiles() }
            isClean = isClean && isSwept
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
    let messages: MemoryForgetQuestion.Messages
    /// They say nothing but the request.
    let dictationsAreOnlyRequests: Bool
    let learnedWords: [String]
    let files: [MemoryForgetQuestion.File]
    let filesAreOnlyHere: Bool
    /// The text that items outside this Forget said before.
    let earlier: MemoryEarlierText
    let attachments: [MemoryForgetQuestion.Attachment]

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
        messages = try MemoryEraser.messages(db, of: plan)
        dictationsAreOnlyRequests = try Self.areOnlyRequests(db, dictations, words: plan.words)
        learnedWords = try LearnedSources.wordsTaught(db, onlyBy: dictations)
        files = try MemoryEraser.files(db, of: plan)
        filesAreOnlyHere = try MemoryEraser.filesAreOnly(db, in: plan)
        earlier = id == nil ? .init() : try MemoryEarlierText(db, MemoryMentions(plan.words), beside: plan)
        attachments = try earlier.attachments(db)
        replies = ForgetReplies(
            always: try MemoryEraser.answers(db, of: plan).union(earlier.answers(db, running: true)),
            withDictations: try MemoryEraser.answers(db, of: taken), withEarlier: try earlier.answers(db))
    }

    /// The whole dictation is "Remember that …" with words of this memory, in every text that it keeps: cleanup can have
    /// left something out, and a retry keeps what it replaced. One that is still being saved is not read.
    private static func areOnlyRequests(_ db: Database, _ dictations: [String], words: [String]) throws -> Bool {
        let words = Set(words.map(MemoryPhrases.tokens))
        let rows = try Row.fetchAll(
            db,
            sql: """
                SELECT raw_text, cleaned_text, corrected_text, previous_text, previous_cleaned_text,
                  previous_corrected_text FROM dictation
                WHERE id IN (SELECT value FROM json_each(?))
                """, arguments: [try MemoryEraser.list(dictations)])
        return rows.count == dictations.count
            && rows.flatMap({ row in row.databaseValues.compactMap { String.fromDatabaseValue($0) } }).allSatisfy {
                text in
                guard case .exact(let range) = MemoryCommand.read(text) else { return false }
                return words.contains(MemoryPhrases.tokens((text as NSString).substring(with: NSRange(range))))
            }
    }

    /// True when Forget with these choices erases what the question showed, and nothing else.
    func matches(_ question: MemoryForgetQuestion, _ choices: Set<MemoryForgetQuestion.Choice>) -> Bool {
        func isSame(_ form: MemoryForgetQuestion.Earlier.Form) -> Bool {
            Set(earlier.places(form)) == Set(question.alsoIn.filter { $0.earlier?.form == form })
        }
        guard Set(plan.versions) == question.versions, Set(plan.requests) == question.requests,
            messages == question.messages, Set(dictations) == Set(question.dictationIDs),
            replies.cleared(choices) == question.replies.cleared(choices),
            !choices.contains(.ownEarlier) || isSame(.own) && attachments == question.attachments,
            isSame(.halo),
            !choices.contains(.files)
                || files == question.files && filesAreOnlyHere == question.filesAreOnlyHere
        else { return false }
        guard choices.contains(.dictations) else { return true }
        // A dictation that was transcribed again meanwhile can say more than the question told.
        guard dictationsAreOnlyRequests || !question.dictationsAreOnlyRequests else { return false }
        let shown = question.withDictations
        return learnedWords == shown.learnedWords && Set(taken.versions) == Set(shown.memories.map(\.id))
    }
}

/// Finds what else says a memory: the same words, or its main words near each other. Reworded text can be missed.
struct MemoryMentions {
    private typealias Needle = (text: String, prefix: String?)
    /// One word, or the words of a short quoted name in their order.
    private typealias Term = (words: [String], prefix: String?)

    /// Main words that say a memory when a text has all of them near each other.
    private struct Way {
        /// Numbers are not here: "1,200" and "twelve hundred" are the same one.
        let terms: [Term]
        /// The numbers of the memory, with the words beside them. A date has all its names: "tuesday", "tues", "tue".
        let numbers: [(number: String, before: Set<String>, after: Set<String>)]
        /// Beside one word alone, a text must have all the numbers of one of these.
        let needed: [[String]]
        /// The words of the memory that only say when, with all their names and without its numbers.
        let dates: Set<String>
        /// The memory has one main word or none, so its date must tell the fact.
        let needsItsDate: Bool
    }

    private let words: [String]
    private let phrases: MemoryPhrases
    private let ways: [Way]
    /// The months, and then the weekdays, as `MemoryPhrases.tokens` gives them.
    private let dateNames: [[String: Int]]
    private let needles: [Needle]
    private let sets: [Set<Int>]
    /// As the search index counts them.
    private static let near = 60

    init(_ words: [String], calendar: Calendar = .current) {
        self.words = words
        phrases = MemoryPhrases(words)
        let names = AskQueryTerms.dateNames(calendar)
        // Some languages have a full stop in short names: "janv."
        let dateNames = [names.months, names.weekdays].map { names in
            Dictionary(
                names.map { (MemoryPhrases.tokens($0).joined(separator: " "), $1) },
                uniquingKeysWith: { first, _ in first })
        }
        self.dateNames = dateNames
        ways = words.flatMap { Self.ways($0, calendar, dateNames) }
        var needles: [Needle] = []
        let sets: [[Needle]] =
            words.map { MemoryPhrases.tokens($0).map { ($0, nil) } }
            + ways.map { $0.terms.flatMap { term in term.words.map { ($0, term.prefix) } } }
        self.sets = sets.filter { !$0.isEmpty }
            .map { set in
                needles += set
                return Set(needles.count - set.count..<needles.count)
            }
        self.needles = needles
    }

    /// Two main words or more say the memory together, and its date is not needed: a text that says the rest says it.
    /// One main word alone, such as "sober", says too little, and would name half the library. With a date it says enough,
    /// so then it counts beside any one of the memory's date words, because another text can tell the same day with only
    /// a part of it: "on Tuesday", "in March". It also counts beside the memory's year, and beside all its other numbers:
    /// "in 2025", "on the 14th", "on 3/14". A memory with one main word and none of these has no way here, and is found by
    /// its exact words alone.
    private static func ways(_ words: String, _ calendar: Calendar, _ dateNames: [[String: Int]]) -> [Way] {
        let main = AskQueryTerms.mainTerms(words, calendar: calendar)
        // Another text can have "dont" or "OBrien" for the memory's "don't" or "O'Brien".
        let joined = AskQueryTerms.mainTerms(words, calendar: calendar, joinsApostrophes: true)
        // Texts are read without accents, so "café" is looked for as "cafe".
        let dates = main.dates.map { MemoryPhrases.folded($0.text) }.filter { !isNumber($0) }
            .reduce(into: Set()) { $0.formUnion(names(of: $1, dateNames)) }
        let numbers = numbers(in: words, dates: dates, dateNames)
        let named = main.words.count { !isNumber($0.text) }
        let all = numbers.map(\.number)
        // The date alone says nothing without the whole of it.
        let needed = (named == 0 ? [all] : [all.filter(isYear), all.filter { !isYear($0) }]).filter { !$0.isEmpty }
        return (main == joined ? [main] : [main, joined]).flatMap { sets($0, dateNames) }.compactMap { set in
            let terms: [Term] = set.map { term in
                let words = MemoryPhrases.tokens(term.text)
                return (words, words.count == 1 ? term.prefix.map(MemoryPhrases.folded) : nil)
            }
            // No text can have a word of signs alone, and one word without a number would name half the library.
            guard terms.allSatisfy({ !$0.words.isEmpty }), terms.count > 1 || !needed.isEmpty else { return nil }
            return Way(
                terms: terms, numbers: numbers, needed: terms.count == 1 ? needed : [], dates: dates,
                needsItsDate: named < 2)
        }
    }

    /// "Tue", "Tues" and "Tuesday" are one day.
    private static func names(of date: String, _ dateNames: [[String: Int]]) -> Set<String> {
        Set(dateNames.flatMap { names in names.keys.filter { names[$0] == names[date] && names[date] != nil } })
            .union([date])
    }

    private static func sets(
        _ main: (words: [AskQuery.Term], dates: [AskQuery.Term]), _ dateNames: [[String: Int]]
    ) -> [[AskQuery.Term]] {
        let all = main.words + main.dates
        let named = main.words.filter { !isNumber($0.text) }
        let times = main.dates.filter { !isNumber($0.text) }
        if named.count > 1 { return [named] }
        guard let word = named.first else { return all.count > 1 ? [times.isEmpty ? all : times] : [] }
        let others = times.flatMap { time in
            let time = MemoryPhrases.folded(time.text)
            return names(of: time, dateNames).subtracting(AskQueryTerms.wordsLikeWeekdays.union([time])).sorted()
        }
        return (times + others.map { AskQuery.Term(text: $0) }).map { [word, $0] } + [[word]]
    }

    /// The year of "March 14 2025" stands beside "March", as the day does.
    private static func numbers(
        in words: String, dates: Set<String>, _ dateNames: [[String: Int]]
    ) -> [(number: String, before: Set<String>, after: Set<String>)] {
        let tokens = wholeNumbers(MemoryPhrases.tokens(words))
        func names(at place: Int) -> Set<String> {
            guard tokens.indices.contains(place) else { return [] }
            guard dates.contains(tokens[place]) else { return [tokens[place]] }
            // Not those that are also other words: "We sat 2 hours" and "I saw Jan 2 days ago" have no other day.
            return Self.names(of: tokens[place], dateNames)
                .subtracting(AskQueryTerms.wordsLikeWeekdays.union(["jan"])).union([tokens[place]])
        }
        return tokens.indices.filter { isNumber(tokens[$0]) }.map { place in
            let isYear = place > 1 && isNumber(tokens[place - 1]) && dates.contains(tokens[place - 2])
            return (tokens[place], names(at: place - (isYear ? 2 : 1)), names(at: place + 1))
        }
    }

    func matches(_ text: String?) -> Bool {
        guard let text else { return false }
        let tokens = MemoryPhrases.tokens(text)
        return isSaid(in: tokens) || isNear(in: tokens)
    }

    func isSaid(in text: String?) -> Bool { phrases.isSaid(in: text) }
    func isSaid(in tokens: [String]) -> Bool { phrases.isSaid(in: tokens) }
    func isSaid(inNote body: String) -> Bool { phrases.isSaid(inNote: body) }
    func isNear(in text: String?) -> Bool { text.map { isNear(in: MemoryPhrases.tokens($0)) } ?? false }
    func isNear(in tokens: [String]) -> Bool {
        ways.contains { Self.areNear($0.terms, in: tokens) && !isAnother($0, in: tokens) }
    }

    /// The words of the way, in a text that tells another fact with them.
    private func isAnother(_ way: Way, in text: [String]) -> Bool {
        let tokens = Self.wholeNumbers(text)
        return !Self.hasNeededNumbers(way, in: tokens, of: text) || Self.hasAnotherNumber(way, in: tokens, of: text)
            || way.needsItsDate && hasAnotherDate(way, in: tokens)
    }

    private static func hasNeededNumbers(_ way: Way, in tokens: [String], of text: [String]) -> Bool {
        way.needed.isEmpty
            || way.needed.contains { numbers in
                let terms = way.terms + numbers.map { ([$0], nil) }
                return areNear(terms, in: tokens) || areNear(terms, in: text)
            }
    }

    /// "June 2025" is not March 2025, "Tuesday, April 4" is not Tuesday, March 14, and "Friday morning" is not Tuesday
    /// morning: the text never has the memory's month, or its weekday, and has another one right beside each part of the
    /// date that both have. With less than that it stays named, because one text too many is safer than one too few. The
    /// weekday is not compared when the month is the same, nor a month that is told as a number.
    private func hasAnotherDate(_ way: Way, in tokens: [String]) -> Bool {
        let shared = tokens.indices.filter { place in
            way.dates.contains(tokens[place]) || way.numbers.contains { $0.number == tokens[place] }
        }
        guard !shared.isEmpty else { return false }
        func isPartOfDate(_ token: String) -> Bool {
            Self.isNumber(token) || ["of", "the"].contains(token) || dateNames.contains { $0[token] != nil }
        }
        for names in dateNames {
            let own = Set(way.dates.compactMap { names[$0] })
            guard !own.isEmpty else { continue }
            if tokens.contains(where: { names[$0].map(own.contains) == true }) { return false }
            let isAnother = shared.allSatisfy { place in
                // A month after a year starts another sentence, and so can one alone after a day: "… on the 14th. May was …"
                let after = Self.isYear(tokens[place]) ? [] : tokens[(place + 1)...].prefix(while: isPartOfDate)
                return (tokens[..<place].reversed().prefix(while: isPartOfDate) + (after.count > 1 ? after : []))
                    .contains { names[$0] != nil }
            }
            if isAnother { return true }
        }
        return false
    }

    /// Floor 4 is not close to floor 2, but "floor two" is: what is spoken has numbers as words. A word beside the number
    /// must have another number there each time, and the text must not have the number of the memory at all. In a date the
    /// day and the year are two numbers, so "March 2025" is not another day than March 14, and "March 14" not another year
    /// than 2025.
    private static func hasAnotherNumber(_ way: Way, in tokens: [String], of text: [String]) -> Bool {
        way.numbers.contains { number, before, after in
            guard !tokens.contains(number), !text.contains(number) else { return false }
            return [(before, 1), (after, -1)].contains { names, step in
                let places = tokens.indices.filter { names.contains(tokens[$0]) }
                return !places.isEmpty
                    && places.allSatisfy { place in
                        guard way.dates.contains(tokens[place]) else {
                            return tokens.indices.contains(place + step) && isNumber(tokens[place + step])
                        }
                        // "March 8 2025", "8 March 2025"
                        return (tokens[..<place].suffix(1) + tokens[(place + 1)...].prefix(2).prefix(while: isNumber))
                            .contains { isNumber($0) && isYear($0) == isYear(number) }
                    }
            }
        }
    }

    private static func isYear(_ number: String) -> Bool {
        number.count == 4 && (number.hasPrefix("19") || number.hasPrefix("20")) && number.allSatisfy(\.isNumber)
    }
    private static func isNumber(_ token: String) -> Bool { token.contains(where: \.isNumber) }

    /// "15th" is 15, and the two tokens of "1,200" are 1200.
    private static func wholeNumbers(_ tokens: [String]) -> [String] {
        var whole: [String] = []
        var isOpen = false
        for token in tokens {
            // Most words of a long text have no number, and the rest of the loop is slow.
            guard token.first?.isNumber == true else {
                isOpen = false
                whole.append(token)
                continue
            }
            let digits = token.prefix(while: \.isNumber)
            let isDigits = digits.count == token.count
            if isOpen, isDigits, token.count == 3 {
                whole[whole.count - 1] += token
                continue
            }
            isOpen = isDigits && token.count <= 3
            whole.append(["st", "nd", "rd", "th"].contains(token.dropFirst(digits.count)) ? String(digits) : token)
        }
        return whole
    }

    /// The words of the memories that a piece of a text holds, by their place in `sets`. Pieces that hold all of one set
    /// between them can say it together.
    func wanted(in tokens: [String]) -> Set<Int> {
        let tokens = Set(tokens)
        return Set(
            needles.indices.filter { index in
                let needle = needles[index]
                return tokens.contains(needle.text)
                    || needle.prefix.map { prefix in tokens.contains { $0.hasPrefix(prefix) } } == true
            })
    }

    /// The summary lines that a window shows. The text of every other line is earlier text.
    static let shownLineSQL =
        "is_current = 1 AND removed = 0 AND replaced_by IS NULL AND status IS NOT 'dismissed'"

    func canMatch(_ wanted: Set<Int>) -> Bool { sets.contains { $0.isSubset(of: wanted) } }

    private static func areNear(_ terms: [Term], in tokens: [String]) -> Bool {
        guard !terms.isEmpty else { return false }
        var last = [Int?](repeating: nil, count: terms.count)
        for (place, token) in tokens.enumerated() {
            var isTerm = false
            for (index, term) in terms.enumerated()
            where token == term.words[0] && tokens[place...].starts(with: term.words)
                || term.prefix.map(token.hasPrefix) == true
            {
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
            func search(_ query: String) throws -> [Row] {
                try Row.fetchAll(
                    db, sql: "\(index.sql) \(index.text) WHERE \(index.fts) MATCH ?",
                    arguments: ["\(index.column)(\(query))"])
            }
            for words in words { add(try search(Self.quoted(words)), index.kind) }
            for way in ways {
                let near = way.terms.map { term in
                    term.prefix.map { "\(Self.quoted($0)) *" } ?? Self.quoted(term.words.joined(separator: " "))
                }
                var rows = try search("NEAR(\(near.joined(separator: " ")), \(Self.near))")
                if !way.numbers.isEmpty || way.needsItsDate {
                    rows.removeAll { isAnother(way, in: MemoryPhrases.tokens($0["said"])) }
                }
                add(rows, index.kind)
                // NEAR looks at the title or at the body, and a note can say it with both.
                if index.kind == .note {
                    add(try search(near.joined(separator: " AND ")).filter { matches($0["said"]) }, index.kind)
                }
            }
        }
        // A call's title, the names its speakers were given, and the lines of its summary, are in no index.
        try addScanned("SELECT id, trashed_at IS NOT NULL AS trashed, title AS said FROM meeting", .meeting)
        try addScanned(
            """
            SELECT id, trashed_at IS NOT NULL AS trashed, speaker_others AS said FROM meeting
            WHERE speaker_others IS NOT NULL
            """, .meeting)
        try addScanned(
            """
            SELECT meeting.id, meeting.trashed_at IS NOT NULL AS trashed, meeting_speaker.name AS said
            FROM meeting_speaker JOIN meeting ON meeting.id = meeting_speaker.meeting_id
            WHERE meeting_speaker.name IS NOT NULL
            """, .meeting)
        try addScanned(
            """
            SELECT coalesce(heading || ' ', '') || text AS said, meeting.id, meeting.trashed_at IS NOT NULL AS trashed
            FROM meeting_summary_line JOIN meeting_summary ON meeting_summary.id = summary_id
            JOIN meeting ON meeting.id = meeting_id WHERE \(Self.shownLineSQL)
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
