import Foundation
import GRDB
import HaloCore
import Testing

@testable import HaloData

@Suite struct DictationJournalTests {
    private let fullFrame = AudioFile.frameLength(samples: AudioFile.samplesPerFrame)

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
