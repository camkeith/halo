import Foundation
import GRDB
import Testing

@testable import HaloData

@Suite struct DictationRecoveryStoreTests {
    private let fullFrame = AudioFile.frameLength(samples: AudioFile.samplesPerFrame)

    /// Begins a journal, appends `samples` and closes the store without finishing. Returns the staging file.
    private func interrupted(_ fixture: StoreFixture, id: UUID, samples: [Float]) async throws -> (URL, String) {
        let store = fixture.store()
        try await store.open()
        try await beginJournal(store, id: id)
        try await appendInChunks(store, id: id, samples: samples)
        let recordingID = try #require(try await store.dictation(id: LocalStore.key(id))?.recordingID)
        await store.close()
        return (fixture.root.appending(path: "Staging/\(recordingID).haloaudio"), recordingID)
    }

    @Test func aTornSeventhFrameRecoversSixSeconds() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let id = UUID()
        let input = sineSamples(118_400)
        let (staging, recordingID) = try await interrupted(fixture, id: id, samples: input)
        #expect(fileSize(staging) == AudioFile.headerLength + 7 * fullFrame)
        try truncateFile(staging, to: AudioFile.headerLength + 6 * fullFrame + 300)

        let store = fixture.store()
        try await store.open()
        #expect(await store.lastRecoveryCounts == DictationRecoveryCounts(recovered: 1, empty: 0))
        #expect(try await store.recoveredDictationIDs() == [LocalStore.key(id)])
        let record = try #require(try await store.dictation(id: LocalStore.key(id)))
        #expect(record.state == .untranscribed)
        #expect(record.recovered)
        #expect(record.hasAudio)
        #expect(!record.audioUnreadable)
        #expect(record.audioMilliseconds == 6_000)
        let audio = fixture.root.appending(path: "Audio/\(recordingID).haloaudio")
        #expect(!FileManager.default.fileExists(atPath: staging.path))
        #expect(fileSize(audio) == AudioFile.headerLength + 6 * fullFrame)
        let frames = try await store.withDatabase { db in
            try Int.fetchOne(db, sql: "SELECT frame_count FROM recording WHERE id = ?", arguments: [recordingID])
        }
        #expect(frames == 6)
        #expect(try await store.readSamples(recordingID: recordingID) == Array(input.prefix(96_000)))

        try await store.setDictationText(id: LocalStore.key(id), fields: textFields("recovered words"))
        let done = try #require(try await store.dictation(id: LocalStore.key(id)))
        #expect(done.state == .done)
        #expect(done.outcome == .recovered)
        #expect(done.cleanedText == "recovered words")
        #expect(try await store.recoveredDictationIDs().isEmpty)
        await store.close()

        let again = fixture.store()
        try await again.open()
        #expect(await again.lastRecoveryCounts == DictationRecoveryCounts(recovered: 0, empty: 0))
        #expect(FileManager.default.fileExists(atPath: audio.path))
        #expect(try await again.readSamples(recordingID: recordingID) == Array(input.prefix(96_000)))
    }

    @Test func aJournalWithNoCompleteFrameIsDeleted() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let id = UUID()
        let (staging, _) = try await interrupted(fixture, id: id, samples: sineSamples(8_000))
        #expect(fileSize(staging) == AudioFile.headerLength)

        let store = fixture.store()
        try await store.open()
        #expect(await store.lastRecoveryCounts == DictationRecoveryCounts(recovered: 0, empty: 1))
        #expect(try await store.dictation(id: LocalStore.key(id)) == nil)
        let recordings = try await store.withDatabase { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM recording") ?? -1
        }
        #expect(recordings == 0)
        #expect(!FileManager.default.fileExists(atPath: staging.path))
    }

    @Test func aCorruptEarlierFrameIsKeptUnreadable() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let id = UUID()
        let (staging, _) = try await interrupted(fixture, id: id, samples: sineSamples(118_400))
        try flipByte(staging, at: AudioFile.headerLength + fullFrame + 12 + 50)
        let before = try Data(contentsOf: staging)

        let store = fixture.store()
        try await store.open()
        #expect(await store.lastRecoveryCounts == DictationRecoveryCounts(recovered: 1, empty: 0))
        let record = try #require(try await store.dictation(id: LocalStore.key(id)))
        #expect(record.state == .untranscribed)
        #expect(record.recovered)
        #expect(record.audioUnreadable)
        #expect(!record.hasAudio)
        #expect(try await store.recoveredDictationIDs().isEmpty)
        #expect(try Data(contentsOf: staging) == before)
    }

    @Test func aFinishedDictationIsNotTouched() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let first = fixture.store()
        try await first.open()
        let id = UUID()
        try await beginJournal(first, id: id)
        try await appendInChunks(first, id: id, samples: sineSamples(20_000))
        try await first.finishDictationJournal(id: id, text: textFields("finished"))
        let before = try #require(try await first.dictation(id: LocalStore.key(id)))
        await first.close()

        let store = fixture.store()
        try await store.open()
        #expect(await store.lastRecoveryCounts == DictationRecoveryCounts(recovered: 0, empty: 0))
        #expect(try await store.dictation(id: LocalStore.key(id)) == before)
        #expect(try await store.recoveredDictationIDs().isEmpty)
    }

    @Test func aFileMovedBeforeTheFinishCommitIsRecovered() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let id = UUID()
        let input = sineSamples(32_000)
        let (staging, recordingID) = try await interrupted(fixture, id: id, samples: input)
        let audio = fixture.root.appending(path: "Audio/\(recordingID).haloaudio")
        try FileManager.default.moveItem(at: staging, to: audio)

        let store = fixture.store()
        try await store.open()
        #expect(await store.lastRecoveryCounts == DictationRecoveryCounts(recovered: 1, empty: 0))
        #expect(try await store.readSamples(recordingID: recordingID) == input)
        #expect(try await store.recoveredDictationIDs() == [LocalStore.key(id)])
    }
}
