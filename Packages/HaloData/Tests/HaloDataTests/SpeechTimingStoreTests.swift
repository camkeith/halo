import Foundation
import GRDB
import HaloCore
import Testing

@testable import HaloData

/// add-speech-timing: speech time and word count follow their transcript; the time zone offset is frozen at begin.
@Suite struct SpeechTimingStoreTests {
    private struct Timing: Equatable {
        var speech: Int?
        var words: Int?
        var previousSpeech: Int?
        var previousWords: Int?
        var offset: Int?
    }

    @Test func finishStoresSpeechTimeAndWords() async throws {
        try await withStore { store in
            let id = try await finished(store, timed("send the draft", speech: 3400, words: 12))
            #expect(try await timing(store, id) == Timing(speech: 3400, words: 12, offset: currentOffset()))
            let record = try #require(try await store.dictation(id: id))
            #expect(record.speechMilliseconds == 3400)
            #expect(record.wordCount == 12)
        }
    }

    @Test func finishWithoutSpeechTimeStoresNull() async throws {
        try await withStore { store in
            let id = try await finished(store, timed("send the draft", speech: nil, words: 3))
            let stored = try await timing(store, id)
            #expect(stored.speech == nil)
            #expect(stored.words == 3)
        }
    }

    @Test func aRecoveredRowStoresBothWithItsText() async throws {
        try await withStore { store in
            let session = UUID()
            let id = LocalStore.key(session)
            try await beginJournal(store, id: session)
            try await appendInChunks(store, id: session, samples: sineSamples(16_000))
            try await store.markUntranscribed(id: session)
            #expect(try await timing(store, id).speech == nil)
            let stored = try await store.setDictationText(
                id: id, fields: timed("recovered words", speech: 2100, words: 2), audioExpiresAt: nil)
            #expect(stored)
            let after = try await timing(store, id)
            #expect(after.speech == 2100)
            #expect(after.words == 2)
        }
    }

    @Test func retryMovesTimingToPreviousAndRestoreSwapsBack() async throws {
        try await withStore { store in
            let id = try await finished(store, timed("first words", speech: 3400, words: 12))
            try await store.retryDictation(id: id, fields: timed("second words", speech: 3500, words: 13))
            let offset = currentOffset()
            #expect(
                try await timing(store, id)
                    == Timing(speech: 3500, words: 13, previousSpeech: 3400, previousWords: 12, offset: offset))
            #expect(try await store.restorePreviousTranscript(id: id))
            #expect(
                try await timing(store, id)
                    == Timing(speech: 3400, words: 12, previousSpeech: 3500, previousWords: 13, offset: offset))
            #expect(try await store.restorePreviousTranscript(id: id))
            #expect(
                try await timing(store, id)
                    == Timing(speech: 3500, words: 13, previousSpeech: 3400, previousWords: 12, offset: offset))
        }
    }

    @Test func aRetryWithoutSpeechTimeStoresNull() async throws {
        try await withStore { store in
            let id = try await finished(store, timed("first words", speech: 3400, words: 12))
            try await store.retryDictation(
                id: id, fields: timed("second words", speech: nil, words: 2, engine: "appleSpeech"))
            let stored = try await timing(store, id)
            #expect(stored.speech == nil)
            #expect(stored.words == 2)
            #expect(stored.previousSpeech == 3400)
            #expect(stored.previousWords == 12)
        }
    }

    @Test func correctionsAndUndoLeaveTimingUnchanged() async throws {
        try await withStore { store in
            let log = [
                StoredReplacement(
                    original: "Safeer", replacement: "Szaphir", occurrence: 0, kind: .alias, source: .dictionary)
            ]
            var fields = timed("Hello Szaphir", speech: 1800, words: 2)
            fields.cleanedText = "Hello, Szaphir."
            fields.replacements = log
            let id = try await finished(store, fields)
            let before = try await timing(store, id)
            try await store.setCorrectedText(id: id, text: "Hello Cameron Murphy")
            #expect(try await timing(store, id) == before)
            try await store.setAIEditUndone(id: id, true)
            #expect(try await timing(store, id) == before)
            try await store.setCorrectedText(id: id, text: nil)
            #expect(try await store.undoReplacement(dictationID: id, ordinal: 0) != nil)
            #expect(try await timing(store, id) == before)
            #expect(before.speech == 1800 && before.words == 2)
        }
    }

    @Test(arguments: [
        ("2026-12-07T15:00:00Z", "America/New_York", -300),
        ("2026-12-07T15:00:00Z", "Asia/Kolkata", 330),
        ("2026-07-07T15:00:00Z", "America/New_York", -240),
    ])
    func beginStoresTheOffsetAtCreation(stamp: String, zone: String, expected: Int) async throws {
        try await withStore { store in
            let createdAt = try #require(ISO8601DateFormatter().date(from: stamp))
            let timeZone = try #require(TimeZone(identifier: zone))
            let session = UUID()
            let id = LocalStore.key(session)
            try await store.beginDictationJournal(
                id: session, createdAt: createdAt, language: "en", mode: "pushToTalk", appName: "Notes",
                bundleID: "com.apple.Notes", expiresAt: nil, audioExpiresAt: nil, timeZone: timeZone)
            #expect(try await timing(store, id).offset == expected)
            try await appendInChunks(store, id: session, samples: sineSamples(16_000))
            try await store.finishDictationJournal(id: session, text: timed("first", speech: 900, words: 1))
            #expect(try await timing(store, id).offset == expected)
            try await store.retryDictation(id: id, fields: timed("second", speech: 950, words: 1))
            #expect(try await timing(store, id).offset == expected)
            #expect(try await store.restorePreviousTranscript(id: id))
            #expect(try await timing(store, id).offset == expected)
            #expect(try await store.dictation(id: id)?.timeZoneOffsetMinutes == expected)
        }
    }

    @Test func directInsertStoresTheOffsetAtCreation() async throws {
        try await withStore { store in
            let createdAt = try #require(ISO8601DateFormatter().date(from: "2026-07-07T15:00:00Z"))
            let expected = TimeZone.current.secondsFromGMT(for: createdAt) / 60
            let id = try await store.insertDictation(
                rawText: "direct insert", cleanedText: nil, bundleID: nil, createdAt: createdAt)
            let record = try #require(try await store.dictation(id: id))
            #expect(record.timeZoneOffsetMinutes == expected)
        }
    }

    // MARK: Helpers

    private func withStore(_ body: (LocalStore) async throws -> Void) async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        try await body(store)
        await store.close()
    }

    private func timed(_ raw: String, speech: Int?, words: Int?, engine: String = "parakeetUltra")
        -> DictationTextFields
    {
        var fields = textFields(raw, engine: engine)
        fields.speechMilliseconds = speech
        fields.wordCount = words
        return fields
    }

    private func finished(_ store: LocalStore, _ fields: DictationTextFields) async throws -> String {
        let session = UUID()
        try await beginJournal(store, id: session)
        try await appendInChunks(store, id: session, samples: sineSamples(16_000))
        try await store.finishDictationJournal(id: session, text: fields)
        return LocalStore.key(session)
    }

    private func currentOffset() -> Int {
        TimeZone.current.secondsFromGMT(for: Date()) / 60
    }

    private func timing(_ store: LocalStore, _ id: String) async throws -> Timing {
        try await store.withDatabase { db in
            let row = try Row.fetchOne(
                db,
                sql: """
                    SELECT speech_ms, word_count, previous_speech_ms, previous_word_count, tz_offset_min
                    FROM dictation WHERE id = ?
                    """,
                arguments: [id])
            return Timing(
                speech: row?["speech_ms"], words: row?["word_count"], previousSpeech: row?["previous_speech_ms"],
                previousWords: row?["previous_word_count"], offset: row?["tz_offset_min"])
        }
    }
}
