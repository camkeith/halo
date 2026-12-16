import Foundation
import GRDB
import HaloCore
import Testing

@testable import HaloData

@Suite struct DictationJournalTests {
    private let fullFrame = AudioFile.frameLength(samples: AudioFile.samplesPerFrame)

    @Test func fieldGroupSurvivesUpgradeRetryAndAudioExpiry() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let old = LocalStore(root: fixture.root, keys: fixture.keys, migrationTarget: "v5-personalization")
        try await old.open()
        let at = Date()
        let id = UUID()
        let key = LocalStore.key(id)
        try await beginJournal(old, id: id, at: at)
        let samples = sineSamples(16_000)
        try await appendInChunks(old, id: id, samples: samples)
        try await old.finishDictationJournal(id: id, text: textFields("legacy peregrine"))
        await old.close()

        let store = fixture.store()
        try await store.open()
        let header = try Data(contentsOf: fixture.databaseURL).prefix(16)
        #expect(header.count == 16 && header != Data("SQLite format 3\u{0}".utf8))
        let legacy = try #require(try await store.dictationSummary(id: key))
        #expect(legacy.fieldGroupID == nil && legacy.hasAudio)
        #expect(try await store.search(.dictation, query: "peregrine") == [key])
        let recording = try #require(try await store.dictation(id: key)?.recordingID)
        #expect(try await store.readSamples(recordingID: recording) == samples)
        await store.close()
        try await store.open()
        #expect(try await store.dictationSummary(id: key) == legacy)
        #expect(try await store.search(.dictation, query: "peregrine") == [key])
        #expect(try await store.readSamples(recordingID: recording) == samples)

        let groupedID = UUID()
        let groupedKey = LocalStore.key(groupedID)
        try await beginJournal(store, id: groupedID, at: at)
        try await appendInChunks(store, id: groupedID, samples: samples)
        try await store.finishDictationJournal(id: groupedID, text: textFields("grouped kestrel"))
        let group = UUID()
        try await store.setDictationOutcome(id: groupedID, .insertedUnverified, fieldGroupID: group)
        let unverified = try #require(try await store.dictationSummary(id: groupedKey))
        #expect(unverified.outcome == .insertedUnverified && unverified.fieldGroupID == nil)
        try await store.setDictationOutcome(id: groupedID, .inserted, fieldGroupID: group)
        let sibling = try await store.insertDictation(
            rawText: "grouped wren", cleanedText: nil, bundleID: nil, createdAt: at.addingTimeInterval(0.5))
        try await store.setDictationOutcome(id: try #require(UUID(uuidString: sibling)), .inserted, fieldGroupID: group)
        try await store.setCorrectedText(id: groupedKey, text: "corrected falcon")
        #expect(try await store.dictation(id: sibling)?.shownText == "grouped wren")
        try await store.deleteDictation(id: sibling)
        await store.close()
        try await store.open()
        #expect(try await store.dictationSummary(id: sibling) == nil)
        #expect(try await store.dictationSummary(id: groupedKey)?.fieldGroupID == group)
        #expect(try await store.dictation(id: groupedKey)?.shownText == "corrected falcon")
        #expect(try await store.search(.dictation, query: "falcon") == [groupedKey])
        #expect(try await store.search(.dictation, query: "wren").isEmpty)
        #expect(try await store.dictationSummary(id: key) == legacy)
        #expect(try await store.search(.dictation, query: "peregrine") == [key])
        #expect(try await store.readSamples(recordingID: recording) == samples)
        try await store.retryDictation(id: groupedKey, fields: textFields("retry"))
        #expect(try await store.restorePreviousTranscript(id: groupedKey))
        try await store.applyDictationRetention(
            keepSeconds: nil, audioSeconds: 1, untilTranscribed: false, at: at.addingTimeInterval(2))
        await store.close()
        try await store.open()
        let retained = try #require(try await store.dictationSummary(id: groupedKey))
        // Restore puts back everything the retry replaced, the correction included (v6-retry-previous).
        #expect(retained.preview == "corrected falcon")
        #expect(retained.outcome == .inserted && retained.fieldGroupID == group && !retained.hasAudio)
        try await store.deleteDictation(id: groupedKey)
        #expect(try await store.dictationSummary(id: groupedKey) == nil)
        let untouched = try #require(try await store.dictationSummary(id: key))
        #expect(untouched.preview == legacy.preview && untouched.fieldGroupID == nil)
    }

    @Test func framesLandAsEachSecondFills() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let id = UUID()
        try await beginJournal(store, id: id)
        let input = sineSamples(56_000)
        try await appendInChunks(store, id: id, samples: input)
        let open = try #require(try await store.dictation(id: LocalStore.key(id)))
        #expect(open.state == .recording)
        let recordingID = try #require(open.recordingID)
        let staging = fixture.root.appending(path: "Staging/\(recordingID).haloaudio")
        #expect(fileSize(staging) == AudioFile.headerLength + 3 * fullFrame)

        try await store.finishDictationJournal(id: id, text: textFields("send the report today"))
        #expect(!FileManager.default.fileExists(atPath: staging.path))
        let audio = fixture.root.appending(path: "Audio/\(recordingID).haloaudio")
        #expect(fileSize(audio) == AudioFile.headerLength + 3 * fullFrame + AudioFile.frameLength(samples: 8_000))
        #expect(try await store.readSamples(recordingID: recordingID) == input)
        let frames = try await store.withDatabase { db in
            try Int.fetchOne(db, sql: "SELECT frame_count FROM recording WHERE id = ?", arguments: [recordingID])
        }
        #expect(frames == 4)
        let done = try #require(try await store.dictation(id: LocalStore.key(id)))
        #expect(done.state == .done)
        #expect(done.rawText == "send the report today")
        #expect(done.cleanedText == "send the report today")
        #expect(done.engine == "parakeetUltra")
        #expect(done.appName == "Notes")
        #expect(done.audioMilliseconds == 3_500)
        #expect(done.hasAudio)
        #expect(!done.audioUnreadable)
        try await store.setDictationOutcome(id: id, .inserted)
        #expect(try await store.dictation(id: LocalStore.key(id))?.outcome == .inserted)
    }

    @Test func journalWorksUnderRootDerivedFromDatabaseURL() async throws {
        let physicalTemp = try #require(realpath(FileManager.default.temporaryDirectory.path, nil))
        let destination = URL(fileURLWithPath: String(cString: physicalTemp), isDirectory: true)
            .appending(path: "halo-journal-\(UUID())", directoryHint: .isDirectory)
        free(physicalTemp)
        defer { try? FileManager.default.removeItem(at: destination) }
        let root = destination.appending(path: "HaloData.noindex/halo.db").deletingLastPathComponent()
        let store = LocalStore(root: root, keys: MemoryKeyStore())
        try await store.open()

        for relative in [
            "", "/Staging/clip.haloaudio", "Staging/../clip.haloaudio", "Staging/./clip.haloaudio",
            "Staging//clip.haloaudio", "Staging\\clip.haloaudio",
        ] {
            await #expect(throws: StoreError.invalidPath) { try await store.fileURL(relative) }
        }

        let id = UUID()
        let samples = sineSamples(AudioFile.samplesPerFrame)
        try await beginJournal(store, id: id)
        try await store.appendJournal(id: id, samples: samples)
        try await store.finishDictationJournal(id: id, text: textFields("journal at the admitted root"))
        let dictation = try #require(try await store.dictation(id: LocalStore.key(id)))
        let recording = try #require(dictation.recordingID)
        #expect(try await store.readSamples(recordingID: recording) == samples)
        await store.close()
    }

    @Test func discardLeavesNothing() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let id = UUID()
        try await beginJournal(store, id: id)
        try await appendInChunks(store, id: id, samples: sineSamples(20_000))
        try await store.discardDictation(id: id)
        let counts = try await store.withDatabase { db in
            [
                try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM dictation") ?? -1,
                try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM recording") ?? -1,
            ]
        }
        #expect(counts == [0, 0])
        #expect(regularFiles(under: fixture.root.appending(path: "Staging")).isEmpty)
        #expect(regularFiles(under: fixture.root.appending(path: "Audio")).isEmpty)
        await #expect(throws: StoreError.invalidJournal) {
            try await store.appendJournal(id: id, samples: [0.1])
        }
    }

    @Test func untranscribedKeepsTheAudio() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let id = UUID()
        try await beginJournal(store, id: id)
        let input = sineSamples(24_000)
        try await appendInChunks(store, id: id, samples: input)
        try await store.markUntranscribed(id: id)
        let record = try #require(try await store.dictation(id: LocalStore.key(id)))
        #expect(record.state == .untranscribed)
        #expect(!record.recovered)
        #expect(record.audioMilliseconds == 1_500)
        #expect(try await store.readSamples(recordingID: try #require(record.recordingID)) == input)

        let silent = UUID()
        try await beginJournal(store, id: silent)
        try await store.markUntranscribed(id: silent)
        #expect(try await store.dictation(id: LocalStore.key(silent)) == nil)
    }

    @Test func aJournalWithNoAudioKeepsTheText() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let id = UUID()
        try await beginJournal(store, id: id)
        try await store.finishDictationJournal(id: id, text: textFields("no audio"))
        let record = try #require(try await store.dictation(id: LocalStore.key(id)))
        #expect(record.state == .done)
        #expect(record.recordingID == nil)
        #expect(!record.hasAudio)
        #expect(regularFiles(under: fixture.root.appending(path: "Staging")).isEmpty)
    }

    @Test func fullfsyncIsOnAfterOpen() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let values = try await store.withDatabase { db in
            [
                try Int.fetchOne(db, sql: "PRAGMA fullfsync") ?? -1,
                try Int.fetchOne(db, sql: "PRAGMA checkpoint_fullfsync") ?? -1,
            ]
        }
        #expect(values == [1, 1])
        let writer = try await store.withWrite { db in
            [
                try Int.fetchOne(db, sql: "PRAGMA fullfsync") ?? -1,
                try Int.fetchOne(db, sql: "PRAGMA checkpoint_fullfsync") ?? -1,
            ]
        }
        #expect(writer == [1, 1])
    }

    @Test func beginAndFinishCommitWithSynchronousFull() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        await store.recordSynchronousLevels()
        let id = UUID()
        try await beginJournal(store, id: id)
        try await appendInChunks(store, id: id, samples: sineSamples(4_000))
        try await store.finishDictationJournal(id: id, text: textFields("durable"))
        #expect(await store.synchronousLevels == [2, 1, 2, 1])
    }

    @Test func noPlaintextAudioReachesDisk() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let input = sineSamples(16_000)
        let plain = SpeechAudioFormat.data(from: input)
        let needles = [0, 1_000, 30_000, 63_936].map { plain.subdata(in: $0..<($0 + 64)) }
        func leaked() -> Bool {
            regularFiles(under: fixture.support).contains { url in
                guard let data = try? Data(contentsOf: url) else { return false }
                return needles.contains { data.range(of: $0) != nil }
            }
        }
        let id = UUID()
        try await beginJournal(store, id: id)
        #expect(!leaked())
        try await appendInChunks(store, id: id, samples: input)
        #expect(!leaked())
        try await store.finishDictationJournal(id: id, text: textFields("tone"))
        #expect(!leaked())
        let recordingID = try #require(try await store.dictation(id: LocalStore.key(id))?.recordingID)
        #expect(try await store.readSamples(recordingID: recordingID) == input)
    }
}
