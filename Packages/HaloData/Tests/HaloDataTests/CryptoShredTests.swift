import CryptoKit
import Foundation
import HaloCore
import Testing

@testable import HaloData

@Suite struct CryptoShredTests {
    @Test func deletedWrappedKeyIsGoneFromDecryptedPages() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let secure = try await store.withDatabase { db in
            try Int.fetchOne(db, sql: "PRAGMA secure_delete")
        }
        #expect(secure == 1)
        let dictation = try await store.insertDictation(
            rawText: "shred", cleanedText: nil, bundleID: nil, createdAt: Date())
        let samples = (0..<200).map { Float($0) }
        let recording = try await store.writeRecording(
            subject: .dictation, subjectID: dictation, samples: samples, createdAt: Date())
        let wrapped = try await store.withDatabase { db -> Data? in
            try Data.fetchOne(
                db, sql: "SELECT wrapped_file_key FROM recording WHERE id = ?", arguments: [recording])
        }
        let blob = try #require(wrapped)
        #expect(contains(blob, in: try await decryptedPages(store)))
        let source = fixture.root.appending(path: "Audio/\(recording).haloaudio")
        let copy = fixture.support.appending(path: "copy.haloaudio")
        try FileManager.default.copyItem(at: source, to: copy)
        try await store.deleteRecording(id: recording)
        #expect(try await store.recordingCount(subject: .dictation, subjectID: dictation) == 0)
        #expect(!FileManager.default.fileExists(atPath: source.path))
        #expect(!contains(blob, in: try await decryptedPages(store)))
        let wal = URL(filePath: fixture.databaseURL.path + "-wal")
        let walSize = (try? wal.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        #expect(walSize == 0)
        await #expect(throws: StoreError.self) {
            try await store.readSamples(recordingID: recording)
        }
        #expect(FileManager.default.fileExists(atPath: copy.path))
        let databaseKey = try #require(await fixture.keys.databaseKey())
        let audioKey = try #require(await fixture.keys.audioKey())
        let secret = try #require(await fixture.keys.recoverySecret())
        for key in [databaseKey, audioKey, secret] {
            #expect(throws: (any Error).self) {
                try AudioFile.readSamples(from: copy, fileKey: SymmetricKey(data: key))
            }
        }
        let plain = SpeechAudioFormat.data(from: samples)
        #expect(try Data(contentsOf: copy).range(of: plain) == nil)
    }

    @Test func deletingADictationShredsItsJournalAudio() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let kept = UUID()
        try await beginJournal(store, id: kept)
        try await appendInChunks(store, id: kept, samples: sineSamples(20_000))
        try await store.finishDictationJournal(id: kept, text: textFields("kept words"))
        let gone = UUID()
        try await beginJournal(store, id: gone)
        try await appendInChunks(store, id: gone, samples: sineSamples(24_000))
        try await store.finishDictationJournal(id: gone, text: textFields("marmalade sunrise"))
        let goneID = LocalStore.key(gone)
        let recordingID = try #require(try await store.dictation(id: goneID)?.recordingID)
        let source = fixture.root.appending(path: "Audio/\(recordingID).haloaudio")
        let copy = fixture.support.appending(path: "journal-copy.haloaudio")
        try FileManager.default.copyItem(at: source, to: copy)

        try await store.deleteDictation(id: goneID)
        let counts = try await store.walTruncateCounts()
        #expect(counts.walFrameCount == 0)
        #expect(counts.checkpointedFrameCount == 0)
        #expect(!FileManager.default.fileExists(atPath: source.path))
        #expect(try await store.search(.dictation, query: "marmalade").isEmpty)
        let audioKey = try #require(await fixture.keys.audioKey())
        let wrappedKeys = try await store.withDatabase { db in
            try Data.fetchAll(db, sql: "SELECT wrapped_file_key FROM recording")
        }
        #expect(wrappedKeys.count == 1)
        for wrapped in wrappedKeys {
            let key = try unwrapFileKey(wrapped, audioKey: audioKey)
            #expect(throws: (any Error).self) {
                try AudioFile.readSamples(from: copy, fileKey: key)
            }
        }
    }
}
