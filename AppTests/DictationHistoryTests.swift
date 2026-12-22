import Foundation
import HaloCore
import HaloData
import HaloPlatform
import OSLog
import Synchronization
import Testing

@testable import Halo

/// Dictation history over a temporary library (add-dictation-history D1, D3, D12, R2, R3). The sink is driven the
/// way `DictationController` drives it; no microphone, speech service or real store root.
@MainActor @Suite(.serialized) struct DictationHistoryTests {
    /// Forwards to a real store, except the operations a test makes fail or wait.
    final class StoreDouble: DictationHistoryStore {
        let store: LocalStore
        let failAppend: Bool
        let failFinish: StoreError?
        let failOutcome: Bool
        let gate: Gate?
        let afterMarkUntranscribed: @Sendable (UUID) async throws -> Void
        let calls = Mutex<[String]>([])
        let timeZones = Mutex<[TimeZone]>([])
        let texts = Mutex<[DictationTextFields]>([])

        init(
            _ store: LocalStore, failAppend: Bool = false, failFinish: StoreError? = nil, failOutcome: Bool = false,
            gate: Gate? = nil,
            afterMarkUntranscribed: @escaping @Sendable (UUID) async throws -> Void = { _ in }
        ) {
            self.store = store
            self.failAppend = failAppend
            self.failFinish = failFinish
            self.failOutcome = failOutcome
            self.gate = gate
            self.afterMarkUntranscribed = afterMarkUntranscribed
        }

        private func enter(_ name: String) async {
            await gate?.wait()
            calls.withLock { $0.append(name) }
        }

        func beginDictationJournal(
            id: UUID, createdAt: Date, language: String?, mode: String?, appName: String?, bundleID: String?,
            expiresAt: Date?, audioExpiresAt: Date?, timeZone: TimeZone
        ) async throws {
            await enter("begin")
            timeZones.withLock { $0.append(timeZone) }
            try await store.beginDictationJournal(
                id: id, createdAt: createdAt, language: language, mode: mode, appName: appName, bundleID: bundleID,
                expiresAt: expiresAt, audioExpiresAt: audioExpiresAt, timeZone: timeZone)
        }

        func appendJournal(id: UUID, samples: [Float]) async throws {
            await enter("append")
            if failAppend { throw StoreError.fileSystem }
            try await store.appendJournal(id: id, samples: samples)
        }

        func finishDictationJournal(id: UUID, text: DictationTextFields, discardAudio: Bool) async throws {
            await enter("finish")
            texts.withLock { $0.append(text) }
            if let failFinish { throw failFinish }
            try await store.finishDictationJournal(id: id, text: text, discardAudio: discardAudio)
        }

        func markUntranscribed(id: UUID) async throws {
            await enter("untranscribed")
            try await store.markUntranscribed(id: id)
            try await afterMarkUntranscribed(id)
        }

        func historyDictation(id: String, verifyingRetryAudio: Bool) async throws -> DictationRecord? {
            await enter("historyRead")
            return try await store.historyDictation(id: id, verifyingRetryAudio: verifyingRetryAudio)
        }

        func historyPublication(id: String) async -> (@Sendable () async throws -> Bool)? {
            guard let job = await store.historyPublication(id: id) else { return nil }
            return { [self] in
                await enter("publication")
                return try await job()
            }
        }

        func discardDictation(id: UUID) async throws {
            await enter("discard")
            try await store.discardDictation(id: id)
        }

        func setDictationOutcome(id: UUID, _ outcome: DictationOutcomeCode, fieldGroupID: UUID?) async throws {
            await enter("outcome")
            if failOutcome { throw StoreError.fileSystem }
            try await store.setDictationOutcome(id: id, outcome, fieldGroupID: fieldGroupID)
        }
    }

    /// Holds every caller until opened.
    actor Gate {
        private var isOpen = false
        private var waiters: [CheckedContinuation<Void, Never>] = []

        func wait() async {
            if isOpen { return }
            await withCheckedContinuation { waiters.append($0) }
        }

        func open() {
            isOpen = true
            for waiter in waiters { waiter.resume() }
            waiters = []
        }
    }

    private static func start(_ id: UUID) -> DictationHistoryStart {
        DictationHistoryStart(
            id: id, startedAt: Date(), mode: .pushToTalk, language: .en, appName: "Notes",
            bundleID: "com.apple.Notes")
    }

    /// A push-to-talk session as the controller reports it: 1.5 s of audio in 100 ms chunks, then its words.
    private static func session(
        _ sink: DictationHistorySink, id: UUID, words: String, outcome: DictationOutcome, samples: [Float]
    ) {
        sink.willCapture()
        sink.began(start(id))
        for start in stride(from: 0, to: samples.count, by: 1_600) {
            sink.audio(id, Array(samples[start..<min(start + 1_600, samples.count)]))
        }
        sink.transcribed(id, DictationHistoryText(transcript: historyTranscript(words)))
        sink.settled(id, outcome)
    }

    private static func key(_ id: UUID) -> String { id.uuidString.lowercased() }

    #if DEBUG
        @Test(.timeLimit(.minutes(1))) func independentChangeFollowsSearchablePublication() async throws {
            let fixture = try await TemporaryStore()
            defer { fixture.remove() }
            try await fixture.store.enableIndependentJournalForTesting()
            let history = DictationHistory(settings: temporaryHistorySettings(), pausePlayback: {})
            await history.attach(fixture.store)
            let changes = await history.changes()
            let id = UUID()
            let samples = historySamples(16_000)
            Self.session(history.sink, id: id, words: "peregrine", outcome: .inserted(.verified), samples: samples)
            #expect(await history.hasCommittedTranscript(session: id))
            var events = changes.makeAsyncIterator()
            #expect(await events.next() == .changed(id: Self.key(id)))
            #expect(try await Self.searchHits(fixture.store, "peregrine") == 1)
            let recording = try #require(try await fixture.store.dictation(id: Self.key(id))?.recordingID)
            #expect(try await fixture.store.readSamples(recordingID: recording) == samples)
            let retry = UUID()
            history.sink.began(Self.start(retry))
            history.sink.audio(retry, samples)
            history.sink.untranscribed(retry)
            #expect(await history.hasRetryAudio(session: retry))
            #expect(await events.next() == .changed(id: Self.key(retry)))
            await history.post(.reloaded)
            #expect(await events.next() == .reloaded)
        }

        @Test(.timeLimit(.minutes(1)), arguments: [false, true])
        func earlyTranscriptCheckWaitsForSettlementAndPrecedesPublication(failOutcome: Bool) async throws {
            let fixture = try await TemporaryStore()
            defer { fixture.remove() }
            try await fixture.store.enableIndependentJournalForTesting()
            let store = StoreDouble(fixture.store, failOutcome: failOutcome)
            let history = DictationHistory(settings: temporaryHistorySettings(), pausePlayback: {})
            await history.attach(store)
            var events = await history.changes().makeAsyncIterator()
            let id = UUID()
            let sink = history.sink
            sink.began(Self.start(id))
            sink.audio(id, historySamples(16_000))
            sink.transcribed(id, DictationHistoryText(transcript: historyTranscript("verified before publication")))
            var proof = history.requestCommittedTranscript(session: id, requiringOutcome: true).makeAsyncIterator()
            var retained = history.requestCommittedTranscript(session: id).makeAsyncIterator()
            await history.flush()
            #expect(store.calls.withLock { $0 } == ["begin", "append", "finish"])

            sink.settled(id, .inserted(.verified))
            #expect(await proof.next() == !failOutcome)
            #expect(await retained.next() == true)
            guard !failOutcome else {
                let row = try #require(
                    try await fixture.store.historyDictation(id: Self.key(id), verifyingRetryAudio: false))
                #expect(row.state == .done && row.outcome == nil)
                return
            }
            #expect(await events.next() == .changed(id: Self.key(id)))
            #expect(
                store.calls.withLock { $0 } == ["begin", "append", "finish", "outcome", "historyRead", "publication"])
            #expect(try await fixture.store.dictation(id: Self.key(id))?.outcome == .inserted)
        }

        @Test(.timeLimit(.minutes(1))) func independentFailureKeepsOneDayOfRecoveryWithHistoryOff() async throws {
            let fixture = try await TemporaryStore()
            defer { fixture.remove() }
            try await fixture.store.enableIndependentJournalForTesting()
            let settings = temporaryHistorySettings()
            settings.keep = .off
            let history = DictationHistory(settings: settings, pausePlayback: {})
            await history.attach(fixture.store)
            var events = await history.changes().makeAsyncIterator()
            let failed = UUID()
            let key = Self.key(failed)
            let start = Self.start(failed)
            let samples = historySamples(16_000)
            history.sink.began(start)
            history.sink.audio(failed, samples)
            history.sink.untranscribed(failed)
            #expect(await events.next() == .changed(id: key))
            let record = try #require(try await fixture.store.dictation(id: key))
            #expect(record.state == .untranscribed)
            let recording = try #require(record.recordingID)
            try await fixture.store.runRetention(at: start.startedAt.addingTimeInterval(86_398))
            #expect(try await fixture.store.readSamples(recordingID: recording) == samples)
            try await fixture.store.runRetention(at: start.startedAt.addingTimeInterval(86_401))
            #expect(try await fixture.store.dictation(id: key) == nil)
            #expect(fixture.audioFiles().isEmpty)
        }

        @Test(arguments: [true, false])
        func independentDiscardLeavesNoSession(secure: Bool) async throws {
            let fixture = try await TemporaryStore()
            defer { fixture.remove() }
            try await fixture.store.enableIndependentJournalForTesting()
            let settings = temporaryHistorySettings()
            if !secure { settings.keep = .off }
            let history = DictationHistory(settings: settings, pausePlayback: {})
            await history.attach(fixture.store)
            let id = UUID()
            Self.session(
                history.sink, id: id, words: "discarded",
                outcome: secure ? .failed(.notInserted(.secureField, appName: nil)) : .inserted(.verified),
                samples: historySamples(16_000))
            #expect(!(await history.hasCommittedTranscript(session: id)))
            try await fixture.store.prepareVaultDictationExport()
            #expect(try await fixture.store.dictationSummaries(before: nil, limit: 10).isEmpty)
            #expect(fixture.audioFiles().isEmpty)
        }
    #endif

    @Test func replacementStoreDoesNotReceiveOldSessionChange() async throws {
        let old = try await TemporaryStore()
        defer { old.remove() }
        let replacement = try await TemporaryStore()
        defer { replacement.remove() }
        let history = DictationHistory(settings: temporaryHistorySettings(), pausePlayback: {})
        let next = replacement.store
        let double = StoreDouble(old.store, afterMarkUntranscribed: { _ in await history.attach(next) })
        await history.attach(double)
        var changes = await history.changes().makeAsyncIterator()
        let id = UUID()
        history.sink.began(Self.start(id))
        history.sink.audio(id, historySamples(16_000))
        history.sink.untranscribed(id)
        await history.flush()
        await history.post(.reloaded)
        #expect(await changes.next() == .reloaded)
        #expect(try await old.store.dictation(id: Self.key(id))?.state == .untranscribed)
    }

    @Test func verifiedSettlementPersistsTheFieldGroup() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let history = DictationHistory(settings: temporaryHistorySettings(), pausePlayback: {})
        await history.attach(fixture.store)
        let id = UUID()
        let group = UUID()
        let sink = history.sink
        sink.began(Self.start(id))
        sink.audio(id, historySamples(16_000))
        sink.transcribed(id, DictationHistoryText(transcript: historyTranscript("grouped words")))
        sink.settledWithFieldGroup(id, .inserted(.verified), group)
        await history.flush()
        let row = try #require(try await fixture.store.dictationSummary(id: Self.key(id)))
        #expect(row.fieldGroupID == group && row.outcome == .inserted)
    }

    @Test func aSessionBecomesOneDoneDictation() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let history = DictationHistory(settings: temporaryHistorySettings(), pausePlayback: {})
        await history.attach(fixture.store)
        let id = UUID()
        let samples = historySamples(24_000)
        Self.session(
            history.sink, id: id, words: "send the report today",
            outcome: .failed(.copiedInstead(.noTextField, appName: "Notes")), samples: samples)
        await history.flush()

        let summaries = try await fixture.store.dictationSummaries(before: nil, limit: 10)
        #expect(summaries.map(\.id) == [Self.key(id)])
        let record = try #require(try await fixture.store.dictation(id: Self.key(id)))
        #expect(record.state == .done)
        #expect(record.rawText == "send the report today")
        #expect(record.cleanedText == record.rawText)
        #expect(record.cleanupModel == nil)
        #expect(record.outcome == .copied)
        #expect(record.engine == "ultra")
        #expect(record.language == "en")
        #expect(record.mode == "pushToTalk")
        #expect(record.appName == "Notes")
        #expect(record.bundleID == "com.apple.Notes")
        #expect(record.decodeMilliseconds == 210)
        let recordingID = try #require(record.recordingID)
        #expect(try await fixture.store.readSamples(recordingID: recordingID) == samples)
    }

    /// add-personalization D10, D23: the replacement log and the snapped raw text are stored with the words.
    @Test func replacementsAndTheSnappedRawTextAreStored() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let history = DictationHistory(settings: temporaryHistorySettings(), pausePlayback: {})
        await history.attach(fixture.store)
        let id = UUID()
        let sink = history.sink
        sink.willCapture()
        sink.began(Self.start(id))
        sink.audio(id, historySamples(16_000))
        let replacements = [
            LoggedReplacement(
                original: "Safeer", replacement: "Szaphir", kind: .fuzzy, source: .dictionary, occurrence: 0),
            LoggedReplacement(
                original: "PG vector", replacement: "pgvector", kind: .exact, source: .dictionary, occurrence: 0),
        ]
        sink.transcribed(
            id,
            DictationHistoryText(
                transcript: historyTranscript("Send Szaphir the pgvector notes."),
                rawText: "send Szaphir the pgvector notes", replacements: replacements))
        sink.settled(id, .inserted(.verified))
        await history.flush()

        let record = try #require(try await fixture.store.dictation(id: Self.key(id)))
        #expect(record.rawText == "send Szaphir the pgvector notes")
        #expect(record.cleanedText == "Send Szaphir the pgvector notes.")
        #expect(record.replacements.map(\.original) == ["Safeer", "PG vector"])
        #expect(record.replacements.map(\.replacement) == ["Szaphir", "pgvector"])
        #expect(record.replacements.map(\.kind) == [.fuzzy, .exact])
        #expect(record.replacements.allSatisfy { $0.source == .dictionary && !$0.undone && $0.occurrence == 0 })
    }

    /// Runs one kept session through a store double and returns the double with the fields the store was handed.
    private static func timedSession(_ text: DictationHistoryText) async throws -> (
        fixture: TemporaryStore, double: StoreDouble, id: UUID
    ) {
        let fixture = try await TemporaryStore()
        let double = StoreDouble(fixture.store)
        let history = DictationHistory(settings: temporaryHistorySettings(), pausePlayback: {})
        await history.attach(double)
        let id = UUID()
        let sink = history.sink
        sink.began(Self.start(id))
        sink.audio(id, historySamples(16_000))
        sink.transcribed(id, text)
        sink.settled(id, .inserted(.verified))
        await history.flush()
        return (fixture, double, id)
    }

    /// add-speech-timing D5, D7: the transcript's speech time and its spoken word count reach the store.
    @Test func speechTimeAndWordCountReachTheStore() async throws {
        var transcript = historyTranscript("Send the draft to Cameron by Friday, okay?")
        transcript.speechMilliseconds = 3_400
        let (fixture, double, id) = try await Self.timedSession(DictationHistoryText(transcript: transcript))
        defer { fixture.remove() }
        let fields = try #require(double.texts.withLock { $0 }.first)
        #expect(fields.wordCount == 8)
        #expect(fields.speechMilliseconds == 3_400)
        let record = try #require(try await fixture.store.dictation(id: Self.key(id)))
        #expect(record.wordCount == 8)
        #expect(record.speechMilliseconds == 3_400)
    }

    /// The Apple engine reports no speech time; the words are still counted.
    @Test func anAppleTranscriptHasNoSpeechTimeButAWordCount() async throws {
        let transcript = historyTranscript("send the report today", engine: .appleSpeech)
        let (fixture, double, _) = try await Self.timedSession(DictationHistoryText(transcript: transcript))
        defer { fixture.remove() }
        let fields = try #require(double.texts.withLock { $0 }.first)
        #expect(fields.speechMilliseconds == nil)
        #expect(fields.wordCount == 4)
    }

    /// The count is of what Halo heard: a 2-word snippet trigger that expands to 20 words counts 2 (D5).
    @Test func aSnippetExpansionCountsTheSpokenTrigger() async throws {
        let expansion =
            "Ship it to the north office, attention of the front desk, and ask them to sign for it on arrival"
        let text = DictationHistoryText(transcript: historyTranscript("my address"), rawText: expansion)
        let (fixture, double, _) = try await Self.timedSession(text)
        defer { fixture.remove() }
        let fields = try #require(double.texts.withLock { $0 }.first)
        #expect(fields.rawText == expansion)
        #expect(fields.wordCount == 2)
    }

    /// The journal begins in the Mac's current time zone (add-speech-timing D7).
    @Test func theJournalBeginsInTheCurrentTimeZone() async throws {
        let (fixture, double, id) = try await Self.timedSession(
            DictationHistoryText(transcript: historyTranscript("words")))
        defer { fixture.remove() }
        #expect(double.timeZones.withLock { $0 } == [TimeZone.current])
        let record = try #require(try await fixture.store.dictation(id: Self.key(id)))
        let created = record.createdAt
        #expect(record.timeZoneOffsetMinutes == TimeZone.current.secondsFromGMT(for: created) / 60)
    }

    @Test func everyOutcomeMapsToItsStoredCode() async throws {
        let table: [(DictationOutcome, DictationOutcomeCode)] = [
            (.inserted(.verified), .inserted),
            (.inserted(.unverified), .insertedUnverified),
            (.failed(.copiedInstead(.noTextField, appName: nil)), .copied),
            (.failed(.copiedInstead(.couldNotType, appName: "Notes")), .copied),
            (.failed(.notInserted(.focusChanged, appName: nil)), .held),
            (.cancelled, .cancelled),
            (.discarded, .cancelled),
            (.failed(.transcriptionFailed), .failed),
            (.failed(.noSpeechEngine), .failed),
            (.failed(.microphoneUnavailable), .failed),
            (.failed(.nothingHeard), .failed),
        ]
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let history = DictationHistory(settings: temporaryHistorySettings(), pausePlayback: {})
        await history.attach(fixture.store)
        var ids: [UUID] = []
        for (outcome, _) in table {
            let id = UUID()
            ids.append(id)
            Self.session(history.sink, id: id, words: "words", outcome: outcome, samples: historySamples(1_600))
        }
        await history.flush()
        for ((outcome, code), id) in zip(table, ids) {
            #expect(DictationHistory.outcomeCode(outcome) == code)
            #expect(try await fixture.store.dictation(id: Self.key(id))?.outcome == code)
        }
        // A secure-field outcome still maps to held, but its session is never stored (fix-secure-field-history D3).
        let secure = DictationOutcome.failed(.notInserted(.secureField, appName: nil))
        #expect(DictationHistory.outcomeCode(secure) == .held)
        let secureID = UUID()
        Self.session(history.sink, id: secureID, words: "words", outcome: secure, samples: historySamples(1_600))
        await history.flush()
        #expect(try await fixture.store.dictation(id: Self.key(secureID)) == nil)
    }

    private static let searchCalendar = Calendar(identifier: .gregorian)

    private static func searchHits(_ store: LocalStore, _ word: String) async throws -> Int {
        let query = SearchQuery.parse(word, visibleKinds: [.dictation])
        let results = try await store.searchLibrary(query, kinds: [.dictation], calendar: searchCalendar)
        return results.groups.reduce(0) { $0 + $1.hits.count }
    }

    /// The D3 backstop: a session that reached `transcribed` and then settled at a password field is shredded, rows,
    /// audio and search entry alike (fix-secure-field-history).
    @Test func aTranscribedSecureFieldSessionIsShredded() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let history = DictationHistory(settings: temporaryHistorySettings(), pausePlayback: {})
        await history.attach(fixture.store)
        let changes = await history.changes()
        let marker = "zirconquill\(UInt32.random(in: 100_000...999_999))"
        let control = "basaltwren\(UInt32.random(in: 100_000...999_999))"
        let kept = UUID()
        Self.session(
            history.sink, id: kept, words: "send \(control) today", outcome: .inserted(.verified),
            samples: historySamples(1_600))
        let id = UUID()
        let sink = history.sink
        sink.began(Self.start(id))
        for chunk in 0..<20 { sink.audio(id, historySamples(1_600, offset: chunk)) }
        sink.transcribed(id, DictationHistoryText(transcript: historyTranscript("hunter \(marker)")))
        await history.flush()
        // Before it settles, the words are stored, searchable and backed by audio.
        let recordingID = try #require(try await fixture.store.dictation(id: Self.key(id))?.recordingID)
        #expect(fixture.audioFiles().contains { $0.contains(recordingID) })
        #expect(try await Self.searchHits(fixture.store, marker) == 1)

        sink.settled(id, .failed(.notInserted(.secureField, appName: nil)))
        await history.flush()
        await history.post(.reloaded)

        #expect(try await fixture.store.dictation(id: Self.key(id)) == nil)
        #expect(try await fixture.store.recordingCount(subject: .dictation, subjectID: Self.key(id)) == 0)
        #expect(!fixture.audioFiles().contains { $0.contains(recordingID) })
        // The search entry is gone; the kept dictation's word is still found, so the search itself works.
        #expect(try await Self.searchHits(fixture.store, control) == 1)
        #expect(try await Self.searchHits(fixture.store, marker) == 0)
        var seen: [DictationHistoryChange] = []
        for await change in changes {
            if change == .reloaded { break }
            seen.append(change)
        }
        #expect(seen == [.changed(id: Self.key(kept)), .removed(id: Self.key(id))])
    }

    /// The controller's order for a password field found at release (fix-secure-field-history D1, D6): `began`,
    /// sealed audio frames, then `discarded` with no `transcribed`.
    @Test func aSecureFieldAtReleaseLeavesNoRowOrFrame() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let history = DictationHistory(settings: temporaryHistorySettings(), pausePlayback: {})
        await history.attach(fixture.store)
        let id = UUID()
        let sink = history.sink
        sink.willCapture()
        sink.began(Self.start(id))
        for chunk in 0..<25 { sink.audio(id, historySamples(1_600, offset: chunk)) }
        await history.flush()
        // Two sealed frames are on disk before the refusal.
        #expect(try await fixture.store.dictation(id: Self.key(id))?.state == .recording)
        #expect(!fixture.audioFiles().isEmpty)

        sink.discarded(id)
        await history.flush()
        #expect(try await fixture.store.dictation(id: Self.key(id)) == nil)
        #expect(try await fixture.store.recordingCount(subject: .dictation, subjectID: Self.key(id)) == 0)
        #expect(try await fixture.store.dictationSummaries(before: nil, limit: 10).isEmpty)
        #expect(fixture.audioFiles().isEmpty)
    }

    /// The controller's order for a password field found at key-down (fix-secure-field-history D6): `began`, less than
    /// a second of audio, `discarded`.
    @Test func aSecureFieldAtKeyDownLeavesNothing() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let history = DictationHistory(settings: temporaryHistorySettings(), pausePlayback: {})
        await history.attach(fixture.store)
        let id = UUID()
        let sink = history.sink
        sink.willCapture()
        sink.began(Self.start(id))
        for chunk in 0..<3 { sink.audio(id, historySamples(1_600, offset: chunk)) }
        await history.flush()
        #expect(try await fixture.store.dictation(id: Self.key(id))?.state == .recording)

        sink.discarded(id)
        await history.flush()
        #expect(try await fixture.store.dictation(id: Self.key(id)) == nil)
        #expect(try await fixture.store.recordingCount(subject: .dictation, subjectID: Self.key(id)) == 0)
        #expect(try await fixture.store.dictationSummaries(before: nil, limit: 10).isEmpty)
        #expect(fixture.audioFiles().isEmpty)
    }

    @Test func dontKeepJournalsThenLeavesNothing() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let settings = temporaryHistorySettings()
        settings.keep = .off
        let history = DictationHistory(settings: settings, pausePlayback: {})
        await history.attach(fixture.store)
        #expect(!history.isKeeping)
        let id = UUID()
        let sink = history.sink
        sink.began(Self.start(id))
        for chunk in 0..<15 { sink.audio(id, historySamples(1_600, offset: chunk)) }
        await history.flush()
        // The journal protects the words while recording, even under Don't keep.
        #expect(try await fixture.store.dictation(id: Self.key(id))?.state == .recording)
        #expect(!fixture.audioFiles().isEmpty)

        sink.transcribed(id, DictationHistoryText(transcript: historyTranscript("send the report today")))
        sink.settled(id, .inserted(.verified))
        await history.flush()
        #expect(try await fixture.store.dictation(id: Self.key(id)) == nil)
        #expect(try await fixture.store.dictationSummaries(before: nil, limit: 10).isEmpty)
        #expect(fixture.audioFiles().isEmpty)
    }

    @Test func untilTranscribedDeletesTheAudioOfAFinishedDictation() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let settings = temporaryHistorySettings()
        settings.audio = .untilTranscribed
        let history = DictationHistory(settings: settings, pausePlayback: {})
        await history.attach(fixture.store)
        let id = UUID()
        Self.session(
            history.sink, id: id, words: "keep the words", outcome: .inserted(.verified),
            samples: historySamples(24_000))
        await history.flush()
        let record = try #require(try await fixture.store.dictation(id: Self.key(id)))
        #expect(record.rawText == "keep the words")
        #expect(!record.hasAudio)
        #expect(fixture.audioFiles().isEmpty)
    }

    @Test func aFailedAppendStillKeepsTheWordsWithoutAudio() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let double = StoreDouble(fixture.store, failAppend: true)
        let history = DictationHistory(settings: temporaryHistorySettings(), pausePlayback: {})
        await history.attach(double)
        let id = UUID()
        Self.session(
            history.sink, id: id, words: "still kept", outcome: .inserted(.verified), samples: historySamples(24_000))
        await history.flush()
        let record = try #require(try await fixture.store.dictation(id: Self.key(id)))
        #expect(record.state == .done)
        #expect(record.rawText == "still kept")
        #expect(!record.hasAudio)
        // After the first failure the session takes no more audio.
        #expect(double.calls.withLock { $0 } == ["begin", "append", "finish", "outcome"])
    }

    @Test func withNoStoreEveryEventIsDropped() async throws {
        let history = DictationHistory(settings: temporaryHistorySettings(), pausePlayback: {})
        #expect(!history.isKeeping)
        let id = UUID()
        Self.session(
            history.sink, id: id, words: "dropped", outcome: .inserted(.verified), samples: historySamples(3_200))
        history.sink.untranscribed(UUID())
        history.sink.discarded(UUID())
        await history.flush()
        #expect(!history.isKeeping)

        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        await history.attach(fixture.store)
        #expect(history.isKeeping)
        // A session that began without a store stays dropped after the store arrives.
        history.sink.transcribed(id, DictationHistoryText(transcript: historyTranscript("late")))
        history.sink.settled(id, .inserted(.verified))
        await history.flush()
        #expect(try await fixture.store.dictation(id: Self.key(id)) == nil)
        await history.attach(nil)
        #expect(!history.isKeeping)
    }

    @Test func theSinkNeverWaitsForTheStore() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let gate = Gate()
        let double = StoreDouble(fixture.store, gate: gate)
        let history = DictationHistory(settings: temporaryHistorySettings(), pausePlayback: {})
        await history.attach(double)
        let id = UUID()
        // Every closure returns while the store is held at the gate.
        Self.session(
            history.sink, id: id, words: "in order", outcome: .inserted(.unverified), samples: historySamples(3_200))
        #expect(double.calls.withLock { $0 }.isEmpty)

        await gate.open()
        await history.flush()
        #expect(double.calls.withLock { $0 } == ["begin", "append", "append", "finish", "outcome"])
        let record = try #require(try await fixture.store.dictation(id: Self.key(id)))
        #expect(record.rawText == "in order")
        #expect(record.outcome == .insertedUnverified)
    }

    @Test func willCapturePausesPlaybackBeforeReturning() {
        let output = TranscriptPlayerTests.FakeOutput()
        let player = TranscriptPlayer(output: output, clock: TestClock(), defaults: temporaryDefaults())
        player.load(id: "a", kind: .dictation, audio: DecryptedAudio(copying: historySamples(16_000)))
        player.play()
        #expect(player.isPlaying)
        let history = DictationHistory(
            settings: temporaryHistorySettings(), pausePlayback: { [weak player] in player?.pause() })
        history.sink.willCapture()
        #expect(!player.isPlaying)
        #expect(player.loadedID == "a")
    }

    @Test func changesAreReportedByID() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let history = DictationHistory(settings: temporaryHistorySettings(), pausePlayback: {})
        await history.attach(fixture.store)
        let changes = await history.changes()
        let kept = UUID()
        let dropped = UUID()
        Self.session(
            history.sink, id: kept, words: "kept", outcome: .inserted(.verified), samples: historySamples(1_600))
        history.sink.began(Self.start(dropped))
        history.sink.discarded(dropped)
        await history.flush()
        await history.post(.reloaded)
        var seen: [DictationHistoryChange] = []
        for await change in changes {
            if change == .reloaded { break }
            seen.append(change)
        }
        // One change per kept session, when it settles.
        #expect(seen == [.changed(id: Self.key(kept)), .removed(id: Self.key(dropped))])
    }

    /// QA RES-2: when the words cannot be written, the app hears it, so the bar can say the dictation was not saved,
    /// and whether the store said the disk is full.
    @Test(arguments: [StoreError.fileSystem, .diskFull])
    func aFailedFinishIsReportedAsNotSaved(_ failure: StoreError) async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let history = DictationHistory(settings: temporaryHistorySettings(), pausePlayback: {})
        await history.attach(StoreDouble(fixture.store, failFinish: failure))
        let changes = await history.changes()
        let id = UUID()
        Self.session(
            history.sink, id: id, words: "not kept", outcome: .failed(.copiedInstead(.noTextField, appName: nil)),
            samples: historySamples(1_600))
        await history.flush()
        await history.post(.reloaded)
        var seen: [DictationHistoryChange] = []
        for await change in changes {
            if change == .reloaded { break }
            seen.append(change)
        }
        #expect(seen.first == .notSaved(id: Self.key(id), diskFull: failure == .diskFull))
    }

    /// QA RES-2: a full disk is logged as `diskFull`: the store throws `StoreError.diskFull` for a journal file
    /// write that failed with `ENOSPC` (HaloData's `DiskFullErrorTests`).
    @Test func aFullDiskIsLoggedAsDiskFull() {
        #expect(DictationHistory.reason(StoreError.diskFull) == "diskFull")
        #expect(DictationHistory.reason(StoreError.fileSystem) == "fileSystem")
        #expect(DictationHistory.reason(CocoaError(.fileReadNoPermission)) == "other")
    }

    /// D12: a marker word carried through every history path never reaches the unified log, and every history and
    /// retention line has one of the code-only forms.
    @Test func noTextReachesTheLog() async throws {
        let marker = "zirconquill\(UInt32.random(in: 100_000...999_999))"
        let started = Date().addingTimeInterval(-1)
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let history = DictationHistory(settings: temporaryHistorySettings(), pausePlayback: {})
        await history.attach(fixture.store)
        let id = UUID()
        Self.session(
            history.sink, id: id, words: "send \(marker) today", outcome: .inserted(.verified),
            samples: historySamples(24_000))
        // A password-field session with the marker (fix-secure-field-history D9).
        let secureID = UUID()
        Self.session(
            history.sink, id: secureID, words: "hunter \(marker)",
            outcome: .failed(.notInserted(.secureField, appName: nil)), samples: historySamples(24_000))
        await history.flush()
        #expect(try await fixture.store.dictation(id: Self.key(secureID)) == nil)
        try await fixture.store.applyDictationRetention(
            keepSeconds: 30 * 86_400, audioSeconds: nil, untilTranscribed: false, at: Date())
        let speech = ScriptedSpeech([.success("again \(marker)")])
        let retry = DictationRetry(
            speech: speech.transcriber,
            status: { SpeechServiceStatus(engines: [.ultra: .ready], appleLanguages: [.en]) })
        let record = try #require(try await fixture.store.dictation(id: Self.key(id)))
        let samples = try await fixture.store.readSamples(recordingID: try #require(record.recordingID))
        let result = await retry.transcribe(samples: samples, language: .en, engine: .appleSpeech)
        guard case .success(let transcript) = result else {
            Issue.record("the fake retry failed")
            return
        }
        try await fixture.store.retryDictation(
            id: Self.key(id),
            fields: DictationTextFields(
                rawText: transcript.text, engine: transcript.engine.rawValue, language: "en", audioMilliseconds: nil,
                decodeMilliseconds: transcript.decodeMilliseconds))
        try await fixture.store.deleteDictation(id: Self.key(id))

        let forms = [
            #"^history journal open$"#,
            #"^history journal finish frames=\d+$"#,
            #"^history journal failed reason=\w+$"#,
            #"^history discard reason=\w+$"#,
            #"^history unavailable reason=\w+$"#,
            #"^history recovered count=\d+ empty=\d+$"#,
            #"^history recovery failed reason=\w+$"#,
            #"^history (list|search|delete|edit|restore|retry) failed reason=\w+$"#,
            #"^history retry engine=\w+ ok=(1|0 reason=\w+)$"#,
            #"^historyPass ms=\d+\.\d engine=\w+$"#,
            #"^history playback (start|stop|failed reason=\w+)$"#,
            #"^retention dictations=\d+ audio=\d+$"#,
            #"^retention failed reason=\w+$"#,
        ].map { try! Regex($0) }

        let log = try OSLogStore(scope: .currentProcessIdentifier)
        var messages: [String] = []
        // The unified log can trail the process by a moment; wait until this test's own lines are readable.
        _ = await eventually {
            messages =
                ((try? log.getEntries(
                    at: log.position(date: started),
                    matching: NSPredicate(format: "subsystem == %@", HaloLog.subsystem))) ?? AnySequence([]))
                .compactMap { ($0 as? OSLogEntryLog)?.composedMessage }
            return messages.contains("history journal open") && messages.contains { $0.hasPrefix("history retry") }
                && messages.contains("history discard reason=secureField")
        }
        #expect(messages.contains("history journal open"))
        #expect(messages.contains { $0.hasPrefix("history journal finish frames=") })
        #expect(messages.contains { $0.hasPrefix("retention dictations=") })
        #expect(messages.contains("history retry engine=appleSpeech ok=1"))
        #expect(messages.contains("history discard reason=secureField"))
        #expect(!messages.contains { $0.contains(marker) })
        for message in messages where message.hasPrefix("history") || message.hasPrefix("retention") {
            #expect(forms.contains { message.wholeMatch(of: $0) != nil }, "unexpected form: \(message)")
        }
    }
}
