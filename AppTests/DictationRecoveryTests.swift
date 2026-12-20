import AppKit
import HaloCore
import HaloData
import HaloPlatform
import Synchronization
import Testing

@testable import Halo

/// Launch recovery (add-dictation-history D4) over a temporary library with interrupted journals, a scripted speech
/// service and a test clock.
@MainActor @Suite(.serialized) struct DictationRecoveryTests {
    /// Whether the fake speech service reports a ready engine.
    final class Readiness: Sendable {
        let ready = Mutex(false)
    }

    let clock = TestClock()
    let readiness = Readiness()

    /// Journals `count` dictations of 1.5 s, one second apart, and closes the store without finishing them, as a
    /// crash would; the reopened store has recovered them. Returns the ids oldest first.
    func interrupted(_ fixture: TemporaryStore, count: Int) async throws -> (LocalStore, [String]) {
        let base = Date().addingTimeInterval(-60)
        var ids: [String] = []
        for index in 0..<count {
            let id = UUID()
            try await fixture.store.beginDictationJournal(
                id: id, createdAt: base.addingTimeInterval(Double(index)), language: "en", mode: "handsFree",
                appName: nil, bundleID: nil, expiresAt: nil, audioExpiresAt: nil)
            try await fixture.store.appendJournal(id: id, samples: historySamples(24_000, offset: index))
            ids.append(id.uuidString.lowercased())
        }
        await fixture.store.close()
        return (try await fixture.reopened(), ids)
    }

    func makeRecovery(
        _ store: LocalStore, speech: ScriptedSpeech, history: DictationHistory, glossary: AppGlossary? = nil,
        cleanup: DictationRetryCleanup? = nil
    ) -> DictationRecovery {
        let readiness = readiness
        let retry = DictationRetry(
            speech: speech.transcriber,
            status: {
                SpeechServiceStatus(
                    engines: [.ultra: readiness.ready.withLock { $0 } ? .ready : .loading], appleLanguages: [])
            })
        return DictationRecovery(
            store: store, retry: retry, history: history, settings: temporaryHistorySettings(), clock: clock,
            cleanup: cleanup, vocabulary: { RetryVocabulary(glossary: glossary ?? .empty) })
    }

    /// add-personalization D23: the first transcription of a recovered dictation applies the current dictionary.
    @Test func recoveryAppliesTheDictionary() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let (store, ids) = try await interrupted(fixture, count: 1)
        let speech = ScriptedSpeech([.success("send it to Safeer")])
        let history = DictationHistory(settings: temporaryHistorySettings(), pausePlayback: {})
        let glossary = Glossary(entries: [
            GlossaryEntry(
                canonical: "Szaphir", source: .dictionary, starred: false, lastUsed: nil,
                aliases: [GlossaryAlias(text: "Safeer", source: .manual)])
        ])
        let recovery = makeRecovery(
            store, speech: speech, history: history, glossary: AppGlossary(glossary: glossary, termWords: CommonWords())
        )
        readiness.ready.withLock { $0 = true }
        await recovery.run()
        let record = try #require(try await store.dictation(id: ids[0]))
        #expect(record.rawText == "send it to Szaphir")
        #expect(record.shownText == "send it to Szaphir")
        #expect(record.replacements.map(\.original) == ["Safeer"])
    }

    /// A recovered dictation stores its transcript's speech time and spoken word count (add-speech-timing D7).
    @Test func aRecoveredDictationStoresItsSpeechTimeAndWordCount() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let (store, ids) = try await interrupted(fixture, count: 1)
        let speech = ScriptedSpeech([.success("book the room for Friday")], speechMilliseconds: 1_320)
        let history = DictationHistory(settings: temporaryHistorySettings(), pausePlayback: {})
        let recovery = makeRecovery(store, speech: speech, history: history)
        readiness.ready.withLock { $0 = true }
        await recovery.run()
        let record = try #require(try await store.dictation(id: ids[0]))
        #expect(record.rawText == "book the room for Friday")
        #expect(record.wordCount == 5)
        #expect(record.speechMilliseconds == 1_320)
    }

    /// The changes posted so far, read up to a sentinel posted now.
    func drained(_ changes: AsyncStream<DictationHistoryChange>, _ history: DictationHistory) async
        -> [DictationHistoryChange]
    {
        await history.post(.reloaded)
        var seen: [DictationHistoryChange] = []
        for await change in changes {
            if change == .reloaded { break }
            seen.append(change)
        }
        return seen
    }

    @Test func recoveryToastAndMenuOpenTheSameSuccessfullyRecoveredItem() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let (firstLaunch, ids) = try await interrupted(fixture, count: 2)
        // The journals were recovered on the previous launch and still await transcription.
        await firstLaunch.close()
        let store = try await fixture.reopened()
        #expect(await store.lastRecoveryCounts.recovered == 0)
        readiness.ready.withLock { $0 = true }
        let speech = ScriptedSpeech([.success("first words"), .failure(.engineFailed(description: ""))])
        let history = DictationHistory(settings: temporaryHistorySettings(), pausePlayback: {})
        let changes = await history.changes()
        let recovery = makeRecovery(store, speech: speech, history: history)

        await recovery.run()

        #expect(recovery.hasUnseenRecovered)
        #expect(recovery.newestRecoveredID == ids[0])
        #expect(try await store.dictation(id: ids[1])?.state == .untranscribed)
        #expect(await drained(changes, history).contains(.recoveredNotice(count: 1, newestID: ids[0])))
    }

    @Test(arguments: [false, true])
    func showingDictationsKeepsRecoverySeenAfterTranscription(beforeAttachment: Bool) async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let (store, ids) = try await interrupted(fixture, count: 1)
        let history = DictationHistory(settings: temporaryHistorySettings(), pausePlayback: {})
        let changes = await history.changes()
        let recovery = makeRecovery(store, speech: ScriptedSpeech([.success("words")]), history: history)
        let delegate = AppDelegate(networkDefaults: LibraryTestStore.defaults())
        if beforeAttachment {
            delegate.libraryModel.state.select(.section(.dictations))
            delegate.libraryModel.state.select(.section(.home))
        }
        delegate.attachDictationRecovery(recovery)

        let run = Task { await recovery.run() }
        defer { run.cancel() }
        try #require(await eventually { clock.sleepers == 1 })
        #expect(recovery.hasUnseenRecovered == !beforeAttachment)
        if !beforeAttachment { delegate.libraryModel.showDictations(selecting: nil) }
        #expect(!recovery.hasUnseenRecovered)

        readiness.ready.withLock { $0 = true }
        clock.advance(by: DictationRecovery.firstWait)
        await run.value

        #expect(!recovery.hasUnseenRecovered)
        #expect(recovery.newestRecoveredID == ids[0])
        #expect(
            await drained(changes, history) == [
                .transcribing(id: ids[0]), .changed(id: ids[0]), .recoveredNotice(count: 1, newestID: ids[0]),
            ])
    }

    @Test func recoveredItemsAreTranscribedInOrderOnceTheEngineIsReady() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let (store, ids) = try await interrupted(fixture, count: 2)
        let speech = ScriptedSpeech([.success(" first words "), .success("second words")])
        let history = DictationHistory(settings: temporaryHistorySettings(), pausePlayback: {})
        let changes = await history.changes()
        let recovery = makeRecovery(store, speech: speech, history: history)
        let pasteboard = NSPasteboard.general.changeCount

        let run = Task { await recovery.run() }
        // Waiting for the engine: nothing is sent before it is ready.
        #expect(await eventually { clock.sleepers == 1 })
        #expect(recovery.hasUnseenRecovered)
        #expect(speech.begins == 0)
        #expect(try await store.dictation(id: ids[0])?.state == .untranscribed)
        readiness.ready.withLock { $0 = true }
        clock.advance(by: DictationRecovery.firstWait)
        await run.value

        #expect(speech.begins == 2)
        let first = try #require(try await store.dictation(id: ids[0]))
        let second = try #require(try await store.dictation(id: ids[1]))
        #expect(first.rawText == "first words")
        #expect(second.rawText == "second words")
        for record in [first, second] {
            #expect(record.state == .done)
            #expect(record.outcome == .recovered)
            #expect(record.recovered)
            #expect(record.cleanedText == record.rawText)
        }
        #expect(speech.state.withLock { $0.samples } == [historySamples(16_000), historySamples(16_000, offset: 1)])
        #expect(try await store.recoveredDictationIDs().isEmpty)
        // Each pass is announced, so Dictations shows the Writing motion and offers no Transcribe meanwhile.
        #expect(
            await drained(changes, history) == [
                .transcribing(id: ids[0]), .changed(id: ids[0]), .transcribing(id: ids[1]), .changed(id: ids[1]),
                .recoveredNotice(count: 2, newestID: ids[1]),
            ])
        // Recovery stores text only: it never writes the pasteboard (the inserter and Copy do), and it has no
        // controller, so `LastTranscript` cannot change.
        #expect(NSPasteboard.general.changeCount == pasteboard)
        #expect(recovery.hasUnseenRecovered)
        recovery.markSeen()
        #expect(!recovery.hasUnseenRecovered)
    }

    /// A recovered dictation is cleaned as dictation cleans it (add-dictation-cleanup D11).
    @Test func aRecoveredDictationIsCleaned() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let (store, ids) = try await interrupted(fixture, count: 1)
        readiness.ready.withLock { $0 = true }
        let history = DictationHistory(settings: temporaryHistorySettings(), pausePlayback: {})
        let recovery = makeRecovery(
            store, speech: ScriptedSpeech([.success("um first words")]), history: history,
            cleanup: rulesRetryCleanup())
        await recovery.run()
        let record = try #require(try await store.dictation(id: ids[0]))
        #expect(record.rawText == "um first words")
        #expect(record.cleanedText == "first words")
        #expect(record.cleanupModel == "rules")
    }

    @Test func aFailureLeavesTheItemUntranscribed() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let (store, ids) = try await interrupted(fixture, count: 2)
        let speech = ScriptedSpeech([.failure(.engineFailed(description: "")), .success("second words")])
        let history = DictationHistory(settings: temporaryHistorySettings(), pausePlayback: {})
        let changes = await history.changes()
        readiness.ready.withLock { $0 = true }
        let recovery = makeRecovery(store, speech: speech, history: history)
        await recovery.run()

        let first = try #require(try await store.dictation(id: ids[0]))
        #expect(first.state == .untranscribed)
        #expect(first.rawText.isEmpty)
        #expect(first.hasAudio)
        #expect(try await store.dictation(id: ids[1])?.state == .done)
        #expect(try await store.recoveredDictationIDs() == [ids[0]])
        #expect(
            await drained(changes, history) == [
                .transcribing(id: ids[0]), .changed(id: ids[0]), .transcribing(id: ids[1]), .changed(id: ids[1]),
                .recoveredNotice(count: 1, newestID: ids[1]),
            ])
    }

    @Test func anItemTranscribedMeanwhileIsLeftAlone() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let (store, ids) = try await interrupted(fixture, count: 1)
        // The user's Transcribe stored text first.
        #expect(
            try await store.setDictationText(
                id: ids[0],
                fields: DictationTextFields(
                    rawText: "user words", engine: "parakeetUltra", language: "en", audioMilliseconds: nil,
                    decodeMilliseconds: 10),
                audioExpiresAt: nil))
        let speech = ScriptedSpeech([.success("late words")])
        readiness.ready.withLock { $0 = true }
        await makeRecovery(
            store, speech: speech, history: DictationHistory(settings: temporaryHistorySettings(), pausePlayback: {})
        ).run()
        #expect(speech.begins == 0)
        #expect(try await store.dictation(id: ids[0])?.rawText == "user words")
    }

    @Test func aLanguageWithNoEngineComingDoesNotHoldTheBatch() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let (store, ids) = try await interrupted(fixture, count: 1)
        let speech = ScriptedSpeech([])
        let retry = DictationRetry(
            speech: speech.transcriber,
            status: { SpeechServiceStatus(engines: [.ultra: .notInstalled], appleLanguages: []) })
        let recovery = DictationRecovery(
            store: store, retry: retry,
            history: DictationHistory(settings: temporaryHistorySettings(), pausePlayback: {}),
            settings: temporaryHistorySettings(), clock: clock)
        await recovery.run()
        #expect(speech.begins == 0)
        #expect(clock.sleepers == 0)
        #expect(try await store.dictation(id: ids[0])?.state == .untranscribed)
    }

    /// Parakeet Ultra failed its check and loads first; Parakeet TDT v2, which passed, is still loading. Recovery waits
    /// for v2 instead of storing the words of the engine Halo knows is wrong (add-model-self-test D9).
    @Test func recoveryWaitsForTheEngineAroundAFailedCheck() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let (store, ids) = try await interrupted(fixture, count: 1)
        let speech = ScriptedSpeech([.success("the right words")])
        let readiness = readiness
        let retry = DictationRetry(
            speech: speech.transcriber, checks: [.ultra: .failed(.transcriptMismatch), .parakeetV2: .passed],
            status: {
                SpeechServiceStatus(
                    engines: [.ultra: .ready, .parakeetV2: readiness.ready.withLock { $0 } ? .ready : .loading],
                    appleLanguages: [])
            })
        let recovery = DictationRecovery(
            store: store, retry: retry,
            history: DictationHistory(settings: temporaryHistorySettings(), pausePlayback: {}),
            settings: temporaryHistorySettings(), clock: clock)
        let run = Task { await recovery.run() }
        #expect(await eventually { clock.sleepers == 1 || speech.begins > 0 })
        #expect(speech.begins == 0)
        readiness.ready.withLock { $0 = true }
        clock.advance(by: DictationRecovery.firstWait)
        await run.value
        let record = try #require(try await store.dictation(id: ids[0]))
        #expect(record.rawText == "the right words")
        #expect(record.engine == SpeechEngineID.parakeetV2.rawValue)
    }

    @Test func nothingRecoveredPostsNoNotice() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let speech = ScriptedSpeech([])
        let history = DictationHistory(settings: temporaryHistorySettings(), pausePlayback: {})
        let changes = await history.changes()
        readiness.ready.withLock { $0 = true }
        let recovery = makeRecovery(fixture.store, speech: speech, history: history)
        await recovery.run()
        #expect(speech.begins == 0)
        #expect(!recovery.hasUnseenRecovered)
        #expect(await drained(changes, history).isEmpty)
    }

    @Test func oneNoticePerLaunch() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let (store, _) = try await interrupted(fixture, count: 1)
        let history = DictationHistory(settings: temporaryHistorySettings(), pausePlayback: {})
        let changes = await history.changes()
        readiness.ready.withLock { $0 = true }
        await makeRecovery(store, speech: ScriptedSpeech([.success("words")]), history: history).run()
        // A second pass in the same launch has nothing left to transcribe and posts nothing.
        await makeRecovery(store, speech: ScriptedSpeech([.success("words")]), history: history).run()
        let notices = await drained(changes, history).filter {
            if case .recoveredNotice = $0 { true } else { false }
        }
        #expect(notices.count == 1)
        // The App's gate shows the bar or island notice once, even if another notice event arrived.
        var gate = OnceGate()
        let shown = (notices + notices).filter { _ in gate.take() }
        #expect(shown.count == 1)
        #expect(shown.first.map { if case .recoveredNotice(1, _) = $0 { true } else { false } } == true)
    }
}
