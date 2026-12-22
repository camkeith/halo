import Foundation
import HaloCore
import HaloData
import HaloPlatform

/// The app's side of the dictionary and snippets (add-personalization D3, D6, D12, D13): builds the glossary and the
/// snippet set from the library at open and after every committed change, off the main actor, and publishes them to
/// dictation; keeps the speech service's boosting model loaded only while a boostable term exists; records hits and
/// snippet uses after a dictation settles; turns pairs seen in the same field into candidates and, at the second
/// sighting, learned words with a notice. Every log line comes from `PersonalizationLogLine` (D18).
actor PersonalizationStore {
    /// What a rebuild hands to dictation; the main actor adds the term words' common-word answers (D5).
    struct Published: Sendable {
        let glossary: Glossary
        let snippets: SnippetSet
    }

    struct Hooks: Sendable {
        /// Hands the rebuilt glossary and snippets to dictation, on the main actor.
        var publish: @MainActor @Sendable (Published) -> Void
        /// `SpeechServiceClient.prepareBoosting(enabled:)`.
        var prepareBoosting: @Sendable (Bool) async -> Void
        /// A promotion of pairs seen in the same field: what to show, and the change set its Undo reverses (D12).
        var learned: @MainActor @Sendable (_ term: String, _ alias: String?, _ changeSetID: String) -> Void
        /// The habits of writing style as the library now has them, and whether a new one is worth a notice: only when
        /// the owner's own edit made it (add-writing-styles-and-languages D8).
        var habits: @MainActor @Sendable (_ habits: StyleHabits, _ announces: Bool) -> Void
        var log: @Sendable (String) -> Void

        init(
            publish: @escaping @MainActor @Sendable (Published) -> Void,
            prepareBoosting: @escaping @Sendable (Bool) async -> Void,
            learned: @escaping @MainActor @Sendable (String, String?, String) -> Void = { _, _, _ in },
            habits: @escaping @MainActor @Sendable (StyleHabits, Bool) -> Void = { _, _ in },
            log: @escaping @Sendable (String) -> Void = { HaloLog.store.notice("\($0, privacy: .public)") }
        ) {
            self.publish = publish
            self.prepareBoosting = prepareBoosting
            self.learned = learned
            self.habits = habits
            self.log = log
        }
    }

    private let backend: LocalStore
    private let hooks: Hooks
    private let clock: @Sendable () -> ContinuousClock.Instant
    /// Entry ids by `TermFold.key(term)` and snippet ids by `SnippetFold.key(trigger)`, from the last rebuild, so a
    /// dictation's replacements find the rows whose use they count.
    private var entryIDs: [String: String] = [:]
    private var snippetIDs: [String: String] = [:]
    /// Whether the last rebuild had a boostable term; nil before the first, so the first rebuild always tells the
    /// service (launch).
    private var boostable: Bool?
    private var boostingModelReady = false
    /// Counts started rebuilds, so one that a newer rebuild overtook drops its result.
    private var rebuildGeneration = 0
    /// The entry and alias counts the last rebuild logged.
    private(set) var lastRebuild: (entries: Int, aliases: Int)?

    init(
        backend: LocalStore, hooks: Hooks,
        clock: @escaping @Sendable () -> ContinuousClock.Instant = { ContinuousClock.now }
    ) {
        self.backend = backend
        self.hooks = hooks
        self.clock = clock
    }

    /// Reads the library and publishes the glossary and snippets; sends `prepareBoosting` when "has a boostable term"
    /// changed (and on the first rebuild). A read that fails keeps what was published. Rebuilds can overlap at their
    /// awaits; one that a newer rebuild has overtaken drops its result, so an older glossary never replaces a newer
    /// one.
    func rebuild() async {
        rebuildGeneration += 1
        let generation = rebuildGeneration
        let started = clock()
        let tables: LocalStore.PersonalizationTables
        do {
            tables = try await backend.personalizationTables()
        } catch {
            hooks.log(PersonalizationLogLine.failed(.rebuild, reason: DictationHistory.reason(error)))
            return
        }
        guard generation == rebuildGeneration else { return }
        let entries = tables.entries
        let glossary = Self.glossary(entries: entries, aliases: tables.aliases, tombstones: tables.tombstones)
        let snippetSet = SnippetSet(tables.snippets.map { Snippet(trigger: $0.trigger, expansion: $0.expansion) })
        entryIDs = Dictionary(entries.map { ($0.key, $0.id) }, uniquingKeysWith: { first, _ in first })
        snippetIDs = Dictionary(tables.snippets.map { ($0.key, $0.id) }, uniquingKeysWith: { first, _ in first })
        await hooks.publish(Published(glossary: glossary, snippets: snippetSet))
        let elapsed = (clock() - started).components
        let milliseconds = Int(elapsed.seconds * 1_000 + elapsed.attoseconds / 1_000_000_000_000_000)
        lastRebuild = (entries.count, tables.aliases.count)
        hooks.log(
            PersonalizationLogLine.rebuild(
                entries: entries.count, aliases: tables.aliases.count, milliseconds: milliseconds))
        guard generation == rebuildGeneration else { return }
        let hasBoostable = !BoostVocabulary.make(glossary: glossary, language: .en).isEmpty
        if hasBoostable != boostable {
            boostable = hasBoostable
            await hooks.prepareBoosting(hasBoostable)
        }
    }

    /// The `ResourceCoordinator` readiness of `parakeetCtc110m` (D6): becoming ready while a boostable term exists
    /// asks the service to load it, so a download from Settings starts boosting without a relaunch.
    func boostingModel(ready: Bool) async {
        let becameReady = ready && !boostingModelReady
        boostingModelReady = ready
        guard becameReady, boostable == true else { return }
        await hooks.prepareBoosting(true)
    }

    /// Counts the dictionary entries and snippets a settled dictation used (D3, D14). Usage is not an edit: no change
    /// set and no rebuild. Screen names have no row.
    func recordUses(_ replacements: [LoggedReplacement], at time: Date = Date()) async {
        var entries: [String] = []
        var snippets: [String] = []
        for replacement in replacements {
            switch replacement.kind {
            case .snippet:
                if let id = snippetIDs[SnippetFold.key(replacement.original)] { snippets.append(id) }
            case .ctc, .exact, .alias, .fuzzy:
                guard replacement.source != .screen, let id = entryIDs[TermFold.key(replacement.replacement)] else {
                    continue
                }
                if !entries.contains(id) { entries.append(id) }
            }
        }
        do {
            if !entries.isEmpty { try await backend.recordUse(entryIDs: entries, at: time) }
            if !snippets.isEmpty { try await backend.recordSnippetUse(ids: snippets) }
        } catch {
            hooks.log(PersonalizationLogLine.failed(.use, reason: DictationHistory.reason(error)))
        }
    }

    /// Pairs found in the same field at the next dictation (D12): each is one sighting of a candidate; a candidate
    /// seen twice becomes a learned word and alias in one change set, which the bar then offers to undo.
    /// `origin` is the dictation whose words were changed: deleting it forgets what only it taught, and one already
    /// deleted teaches nothing.
    func learnedInField(_ pairs: [LearnedPair], from origin: LearnedOrigin, at time: Date = Date()) async {
        do {
            guard let (id, promoted) = try await backend.learnInField(pairs: pairs, from: origin, at: time)
            else { return }
            hooks.log(PersonalizationLogLine.learned(pairs: promoted.count))
            await rebuild()
            // Per-word pairs of one edit read back as that edit ("Eoin Mairéad" for "Owen Marid").
            let term = promoted.map(\.right).joined(separator: " ")
            let alias = promoted.map(\.wrong).joined(separator: " ")
            await hooks.learned(term, alias, id)
        } catch {
            hooks.log(PersonalizationLogLine.failed(.learn, reason: DictationHistory.reason(error)))
        }
    }

    /// Teach Halo's word and alias (D13): one change set, or nil when both were already there.
    func teach(term: String, alias: String?) async throws -> String? {
        let id = try await edit { try await $0.teach(term: term, alias: alias) }
        if id != nil { hooks.log(PersonalizationLogLine.learned(pairs: 1)) }
        return id
    }

    /// What "Teach Halo your words" saves (add-word-calibration D8): one change set, or nil when nothing changed.
    /// `known` is what the dictionary already has of the session's words, kept for good.
    func teachWords(_ words: [LocalStore.TaughtWord], known: [LocalStore.TaughtWord] = []) async throws -> String? {
        let id = try await edit { try await $0.teachWords(words, known: known) }
        if id != nil {
            let spellings = words.flatMap(\.spellings)
            hooks.log(
                PersonalizationLogLine.calibrationSaved(
                    words: words.count, spellings: spellings.count, common: spellings.count { $0.isCommon }))
        }
        return id
    }

    /// The folds of the word's spellings the person removed before (add-word-calibration D6); none when the library
    /// cannot say.
    func removedSpellings(term: String) async -> Set<String> {
        do {
            return try await backend.removedSpellings(term: term)
        } catch {
            hooks.log(PersonalizationLogLine.failed(.learn, reason: DictationHistory.reason(error)))
            return []
        }
    }

    /// Undoes one `teachWords` save and remembers its pairs as undone (add-word-calibration D9).
    func undoTeachWords(_ changeSetID: String, words: [LocalStore.TaughtWord]) async -> Bool {
        do {
            let result = try await backend.undoTeachWords(changeSetID: changeSetID, words: words)
            await rebuild()
            return result.state == .undone
        } catch {
            hooks.log(PersonalizationLogLine.failed(.undo, reason: DictationHistory.reason(error)))
            return false
        }
    }

    /// One "Teach Halo your words" take (add-word-calibration D12): its result code and word count.
    nonisolated func logTake(_ take: PersonalizationLogLine.CalibrationTake, words: Int) {
        hooks.log(PersonalizationLogLine.calibrationTake(take, words: words))
    }

    /// Pairs a correction in Dictations taught Halo (D11): applied at once as one change set, or nil when every pair
    /// was already there or the dictation was deleted meanwhile.
    func learnCorrection(_ pairs: [LearnedPair], from dictationID: String) async throws -> String? {
        let id = try await edit { try await $0.learn(pairs: pairs, via: .correction, from: .dictation(dictationID)) }
        if id != nil { hooks.log(PersonalizationLogLine.learned(pairs: pairs.count)) }
        return id
    }

    // MARK: Writing style (add-writing-styles-and-languages D8, D9)

    /// Stores one dictation's signs and publishes what they add up to. A dictation that was deleted meanwhile teaches
    /// nothing.
    func styleSigns(
        _ signs: [StyleSign], kind: WritingKind, source: WritingSignSource, from origin: LearnedOrigin,
        at time: Date = Date()
    ) async {
        do {
            let added = try await backend.recordWritingSigns(signs, kind: kind, source: source, from: origin, at: time)
            guard added > 0 else { return }
            hooks.log(PersonalizationLogLine.styleSigns(added: added))
            await refreshHabits(announces: true)
        } catch {
            hooks.log(PersonalizationLogLine.failed(.style, reason: DictationHistory.reason(error)))
        }
    }

    /// What a correction of `dictationID` now says about style, in place of what an earlier one said; none when it was
    /// undone or changes no punctuation or capitals.
    func correctionStyle(_ signs: [StyleSign], kind: WritingKind, of dictationID: String) async {
        do {
            try await backend.removeCorrectionSigns(dictationID: dictationID)
        } catch {
            hooks.log(PersonalizationLogLine.failed(.style, reason: DictationHistory.reason(error)))
            return
        }
        if signs.isEmpty {
            await refreshHabits(announces: false)
        } else {
            await styleSigns(signs, kind: kind, source: .correction, from: .dictation(dictationID))
        }
    }

    /// Forgets the signs of a kind, or of one trait: Undo of a habit and Restore Defaults.
    func forgetStyle(_ kind: WritingKind, trait: StyleTrait? = nil) async {
        do {
            try await backend.clearWritingSigns(kind: kind, trait: trait)
            await refreshHabits(announces: false)
        } catch {
            hooks.log(PersonalizationLogLine.failed(.style, reason: DictationHistory.reason(error)))
        }
    }

    /// Reads the habits the stored signs add up to: at library open, after signs change, and after a dictation leaves
    /// or comes back.
    func refreshHabits(announces: Bool) async {
        do {
            let habits = StyleHabits(signs: try await backend.writingSigns())
            await hooks.habits(habits, announces)
        } catch {
            hooks.log(PersonalizationLogLine.failed(.style, reason: DictationHistory.reason(error)))
        }
    }

    /// Follows dictation history: a dictation deleted or put back may have taken or returned the words it taught
    /// (add-small-requests D2). Ends with the stream.
    func follow(_ changes: AsyncStream<DictationHistoryChange>) async {
        for await change in changes {
            switch change {
            case .removed, .deletedAll, .reloaded:
                await rebuild()
                await refreshHabits(announces: false)
            case .changed, .transcribing, .recoveredNotice, .notSaved: break
            }
        }
    }

    /// One journaled edit of the dictionary or snippets (Settings, D16): the write runs, and a committed change set
    /// is published at once. Errors (a duplicate, for one) reach the caller.
    func edit(_ write: @Sendable (LocalStore) async throws -> String?) async throws -> String? {
        do {
            let id = try await write(backend)
            if id != nil { await rebuild() }
            return id
        } catch {
            hooks.log(PersonalizationLogLine.failed(.edit, reason: DictationHistory.reason(error)))
            throw error
        }
    }

    /// What the Dictionary pane lists (D16): every entry, alias and candidate.
    struct DictionaryRows: Sendable {
        var entries: [DictionaryEntryRecord]
        var aliases: [DictionaryAliasRecord]
        var candidates: [LearnCandidateRecord]
    }

    func dictionaryRows() async throws -> DictionaryRows {
        DictionaryRows(
            entries: try await backend.dictionaryEntries(), aliases: try await backend.aliases(entryID: nil),
            candidates: try await backend.learnCandidates())
    }

    /// What the Snippets pane lists (D16).
    func snippetRows() async throws -> [SnippetRecord] {
        try await backend.snippets()
    }

    /// Logs one import's counts (D18).
    func logImport(added: Int, skipped: Int) {
        hooks.log(PersonalizationLogLine.imported(added: added, skipped: skipped))
    }

    /// The journal's Undo of one change set, then a rebuild.
    @discardableResult func undo(_ changeSetID: String) async -> Bool {
        do {
            let result = try await backend.undoChangeSet(changeSetID)
            guard result.state != .tombstone && result.state != .expired else { return false }
            await rebuild()
            return true
        } catch {
            hooks.log(PersonalizationLogLine.failed(.undo, reason: DictationHistory.reason(error)))
            return false
        }
    }

    /// The glossary of the library's rows (D3): each entry with its aliases, and the tombstones.
    static func glossary(
        entries: [DictionaryEntryRecord], aliases: [DictionaryAliasRecord], tombstones: [VocabularyTombstoneRecord]
    ) -> Glossary {
        let byEntry = Dictionary(grouping: aliases, by: \.entryID)
        return Glossary(
            entries: entries.map { entry in
                GlossaryEntry(
                    canonical: entry.term, source: .dictionary, starred: entry.starred, lastUsed: entry.lastUsedAt,
                    aliases: (byEntry[entry.id] ?? []).map {
                        GlossaryAlias(text: $0.text, source: $0.source, learnedVia: $0.learnedVia)
                    })
            },
            tombstones: Set(tombstones.map(\.pair)))
    }
}
