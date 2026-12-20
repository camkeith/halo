import Foundation
import HaloCore
import HaloData
import HaloPlatform
import Testing

@testable import Halo

/// What the store's hooks received, on the main actor.
@MainActor final class PersonalizationHookRecord {
    var published: [PersonalizationStore.Published] = []
    var boosting: [Bool] = []
    var learned: [(term: String, alias: String?, id: String)] = []
}

/// Fake spell checker answers for the snapshot: nothing is common.
@MainActor func rareWords() -> SpellCheckerCommonWords {
    SpellCheckerCommonWords(lookup: SpellLookup(languages: { ["en"] }, isCorrect: { _, _ in false }))
}

/// `PersonalizationStore` over a temporary library (add-personalization task 7.2): what it publishes, when it asks
/// the speech service for the boosting model, how pairs seen in the same field are promoted, and the counts it logs.
@Suite(.serialized) @MainActor struct PersonalizationStoreModelTests {
    private func makeStore(_ library: TemporaryStore, record: PersonalizationHookRecord) -> PersonalizationStore {
        PersonalizationStore(
            backend: library.store,
            hooks: PersonalizationStore.Hooks(
                publish: { record.published.append($0) },
                prepareBoosting: { enabled in await MainActor.run { record.boosting.append(enabled) } },
                learned: { term, alias, id in record.learned.append((term, alias, id)) },
                log: { _ in }))
    }

    @Test func snapshotForwardsSettledFieldGroupsWithoutPendingReplacements() {
        let snapshot = PersonalizationSnapshot(commonWords: rareWords(), language: { .en })
        let first = UUID()
        let second = UUID()
        let group = UUID()
        var events: [(UUID, DictationOutcome, UUID?)] = []
        var history = DictationHistorySink.none
        history.settledWithFieldGroup = { events.append(($0, $1, $2)) }
        let sink = snapshot.sink(wrapping: history)

        sink.settledWithFieldGroup(first, .inserted(.verified), group)
        sink.settledWithFieldGroup(second, .cancelled, nil)

        #expect(events.map { $0.0 } == [first, second])
        #expect(events.map { $0.1 } == [.inserted(.verified), .cancelled])
        #expect(events.map { $0.2 } == [group, nil])
    }

    @Test func addingAWordPublishesAGlossaryContainingIt() async throws {
        let library = try await TemporaryStore()
        defer { library.remove() }
        let record = PersonalizationHookRecord()
        let store = makeStore(library, record: record)
        await store.rebuild()
        #expect(record.published.last?.glossary.isEmpty == true)

        let id = try await store.edit { try await $0.addWord(term: "Szaphir", aliases: ["Safeer"]) }
        #expect(id != nil)
        let glossary = try #require(record.published.last?.glossary)
        #expect(glossary.entries.map(\.canonical) == ["Szaphir"])
        #expect(glossary.entries.first?.aliases.map(\.text) == ["Safeer"])

        // The main-actor snapshot keeps it, with the term words' common-word answers (D5).
        let snapshot = PersonalizationSnapshot(commonWords: rareWords(), language: { .en })
        snapshot.publish(try #require(record.published.last))
        #expect(snapshot.glossary.glossary.entries.map(\.canonical) == ["Szaphir"])
        #expect(!snapshot.glossary.termWords.isCommon("szaphir"))
    }

    @Test func deletingTheLastWordUnloadsBoosting() async throws {
        let library = try await TemporaryStore()
        defer { library.remove() }
        let record = PersonalizationHookRecord()
        let store = makeStore(library, record: record)
        await store.rebuild()
        #expect(record.boosting == [false])

        let entry = try await library.store.addWord(term: "pgvector")
        _ = entry
        await store.rebuild()
        #expect(record.boosting == [false, true])
        // A second word changes nothing for the service.
        _ = try await store.edit { try await $0.addWord(term: "Szaphir") }
        #expect(record.boosting == [false, true])

        let ids = try await library.store.dictionaryEntries().map(\.id)
        _ = try await store.edit { try await $0.removeWords(ids: ids) }
        #expect(record.boosting == [false, true, false])
    }

    @Test func modelBecomingReadyAsksForBoostingOnce() async throws {
        let library = try await TemporaryStore()
        defer { library.remove() }
        _ = try await library.store.addWord(term: "pgvector")
        let record = PersonalizationHookRecord()
        let store = makeStore(library, record: record)
        await store.boostingModel(ready: false)
        await store.rebuild()
        #expect(record.boosting == [true])

        await store.boostingModel(ready: true)
        await store.boostingModel(ready: true)
        #expect(record.boosting == [true, true])

        // Without a boostable term, the model becoming ready asks for nothing.
        let empty = try await TemporaryStore()
        defer { empty.remove() }
        let quiet = PersonalizationHookRecord()
        let other = makeStore(empty, record: quiet)
        await other.rebuild()
        await other.boostingModel(ready: true)
        #expect(quiet.boosting == [false])
    }

    /// add-small-requests D2: deleting the dictation in Dictations reaches the published glossary.
    @Test func deletingTheDictationThatTaughtAWordRepublishesWithoutIt() async throws {
        let library = try await TemporaryStore()
        defer { library.remove() }
        let record = PersonalizationHookRecord()
        let store = makeStore(library, record: record)
        let id = UUID()
        try await library.store.beginDictationJournal(
            id: id, createdAt: Date(), language: "en", mode: nil, appName: nil, bundleID: nil, expiresAt: nil,
            audioExpiresAt: nil)
        try await library.store.finishDictationJournal(
            id: id,
            text: DictationTextFields(
                rawText: "ask Safeer", engine: "parakeetUltra", language: "en", audioMilliseconds: nil,
                decodeMilliseconds: nil))
        let key = DictationHistory.key(id)
        _ = try await store.learnCorrection([LearnedPair(wrong: "Safeer", right: "Szaphir")], from: key)
        #expect(record.published.last?.glossary.entries.map(\.canonical) == ["Szaphir"])
        let (changes, continuation) = AsyncStream.makeStream(of: DictationHistoryChange.self)
        let moved = try #require(try await library.store.trashDictations(ids: [key], at: Date()))
        continuation.yield(.removed(id: key))
        _ = try await library.store.undoChangeSet(id: moved.changeSetID, at: Date())
        _ = try await library.store.trashDictations(ids: [key], at: Date())
        continuation.finish()
        await store.follow(changes)
        #expect(record.published.last?.glossary.entries.isEmpty == true)
    }

    /// add-small-requests D2: the snapshot says whether history kept the dictation, so only a kept one can be
    /// missing because the owner deleted it.
    @Test(arguments: [DictationKeep.off, .thirtyDays], [false, true])
    func aLateFieldReadFollowsTheDictation(_ keep: DictationKeep, _ deleted: Bool) async throws {
        let library = try await TemporaryStore()
        defer { library.remove() }
        let record = PersonalizationHookRecord()
        let settings = temporaryHistorySettings()
        settings.keep = keep
        let history = DictationHistory(settings: settings, pausePlayback: {})
        await history.attach(library.store)
        let snapshot = PersonalizationSnapshot(commonWords: rareWords(), language: { .en })
        snapshot.history = history
        snapshot.store = makeStore(library, record: record)
        let sink = snapshot.sink(wrapping: history.sink)
        func dictate() -> UUID {
            let id = UUID()
            sink.began(
                DictationHistoryStart(
                    id: id, startedAt: Date(), mode: .pushToTalk, language: .en, appName: nil, bundleID: nil))
            sink.audio(id, [Float](repeating: 0.1, count: 16_000))
            sink.transcribed(
                id,
                DictationHistoryText(
                    transcript: Transcript(
                        text: "ask Safeer", engine: .ultra, language: .en, mode: .batch,
                        audioMilliseconds: 1_000,
                        decodeMilliseconds: 10)))
            sink.settledWithFieldGroup(id, .inserted(.verified), nil)
            return id
        }
        let pairs = [LearnedPair(wrong: "Safeer", right: "Szaphir")]
        for _ in 0..<2 {
            let id = dictate()
            if deleted {
                await history.flush()
                try await library.store.deleteDictation(id: DictationHistory.key(id))
            }
            await snapshot.learned(pairs, from: id)?.value
        }
        let kept = keep == .off || !deleted
        #expect(try await library.store.dictionaryEntries().map(\.term) == (kept ? ["Szaphir"] : []))
        #expect(try await library.store.learnCandidates().isEmpty)
        _ = try await library.store.deleteAllDictations()
        #expect(try await library.store.dictionaryEntries().map(\.term) == (keep == .off ? ["Szaphir"] : []))
    }

    @Test func aCandidateSeenTwiceIsLearnedWithOneNotice() async throws {
        let library = try await TemporaryStore()
        defer { library.remove() }
        let record = PersonalizationHookRecord()
        let store = makeStore(library, record: record)
        await store.rebuild()
        let pairs = [LearnedPair(wrong: "Owen", right: "Eoin"), LearnedPair(wrong: "Marid", right: "Mairéad")]

        await store.learnedInField(pairs, from: .notKept)
        #expect(record.learned.isEmpty)
        #expect(try await library.store.dictionaryEntries().isEmpty)
        #expect(try await library.store.learnCandidates().count == 2)

        await store.learnedInField(pairs, from: .notKept)
        #expect(record.learned.count == 1)
        #expect(record.learned.first?.term == "Eoin Mairéad")
        #expect(record.learned.first?.alias == "Owen Marid")
        let entries = try await library.store.dictionaryEntries()
        #expect(Set(entries.map(\.term)) == ["Eoin", "Mairéad"])
        #expect(entries.allSatisfy { $0.source == .learned })
        let aliases = try await library.store.aliases()
        #expect(Set(aliases.map(\.text)) == ["Owen", "Marid"])
        #expect(aliases.allSatisfy { $0.learnedVia == .field })
        #expect(record.published.last?.glossary.entries.count == 2)

        // The notice's Undo reverses the change set and publishes again.
        let id = try #require(record.learned.first?.id)
        #expect(await store.undo(id))
        #expect(try await library.store.dictionaryEntries().isEmpty)
        #expect(record.published.last?.glossary.isEmpty == true)
    }

    @Test func rebuildCountsMatchTheStore() async throws {
        let library = try await TemporaryStore()
        defer { library.remove() }
        _ = try await library.store.addWord(term: "Szaphir", aliases: ["Safeer", "Saphyre"])
        _ = try await library.store.addWord(term: "pgvector", aliases: ["PG vector"])
        _ = try await library.store.addWord(term: "tRPC")
        let record = PersonalizationHookRecord()
        let store = makeStore(library, record: record)
        await store.rebuild()
        let counts = try #require(await store.lastRebuild)
        #expect(counts.entries == (try await library.store.dictionaryEntries().count))
        #expect(counts.aliases == (try await library.store.aliases().count))
        #expect(counts.entries == 3)
        #expect(counts.aliases == 3)
    }

    @Test func settledDictationsCountTheirUses() async throws {
        let library = try await TemporaryStore()
        defer { library.remove() }
        _ = try await library.store.addWord(term: "Szaphir")
        _ = try await library.store.addSnippet(trigger: "my address", expansion: "1 Main Street")
        let record = PersonalizationHookRecord()
        let store = makeStore(library, record: record)
        await store.rebuild()
        await store.recordUses([
            LoggedReplacement(
                original: "Safeer", replacement: "Szaphir", kind: .fuzzy, source: .dictionary, occurrence: 0),
            LoggedReplacement(
                original: "Oluwasean", replacement: "Oluwaseun", kind: .fuzzy, source: .screen, occurrence: 0),
            LoggedReplacement(
                original: "my address", replacement: "1 Main Street", kind: .snippet, source: .snippet, occurrence: 0),
        ])
        let entry = try #require(try await library.store.dictionaryEntries().first)
        #expect(entry.hitCount == 1)
        #expect(entry.lastUsedAt != nil)
        #expect(try await library.store.snippets().first?.useCount == 1)
    }
}
