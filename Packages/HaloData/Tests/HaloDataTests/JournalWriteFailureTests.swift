import CryptoKit
import Foundation
import GRDB
import Testing

@testable import HaloData

extension LocalStore {
    /// Closes a journal's file under it, so its next frame write fails as a full disk's does.
    fileprivate func breakJournalFile(_ id: UUID) {
        try? openJournals[Self.key(id)]?.handle.close()
    }

    /// Drops the database under the open journals, so the next commit fails while the journals stay open.
    fileprivate func dropDatabase() {
        pool = nil
    }

    /// Writes the first half of the journal's next frame, as a write cut short by a full disk leaves it.
    fileprivate func writeHalfFrame(_ id: UUID, samples: [Float]) throws {
        guard let journal = openJournals[Self.key(id)] else { return }
        let frame = try AudioFile.frame(
            index: journal.frameIndex, samples: samples, recordingID: journal.recordingUUID,
            noncePrefix: journal.noncePrefix, fileKey: SymmetricKey(data: journal.fileKey))
        try journal.handle.write(contentsOf: frame.prefix(frame.count / 2))
    }

    /// Every later frame write stops halfway and throws what `FileHandle` throws on a full disk: a Cocoa write
    /// error over `ENOSPC`.
    fileprivate func failFrameWritesLikeAFullDisk() {
        journalFrameWriter = { handle, data in
            try handle.write(contentsOf: data.prefix(data.count / 2))
            throw NSError(
                domain: NSCocoaErrorDomain, code: CocoaError.fileWriteUnknown.rawValue,
                userInfo: [NSUnderlyingErrorKey: NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC))])
        }
    }
}

/// A dictation left `recording` with no open journal: its append failed, and the transcription failure's inline
/// recovery could not move the file to `Audio/`. Returns the staged file.
private func makeStaleJournal(_ store: LocalStore, _ fixture: StoreFixture, id: UUID, at date: Date) async throws
    -> URL
{
    try await beginJournal(store, id: id, at: date)
    try await appendInChunks(store, id: id, samples: sineSamples(32_000))
    let recordingID = try #require(try await store.dictation(id: LocalStore.key(id))?.recordingID)
    await store.breakJournalFile(id)
    _ = try? await store.appendJournal(id: id, samples: sineSamples(16_000))
    let blocker = fixture.root.appending(path: "Audio/\(recordingID).haloaudio")
    try Data().write(to: blocker)
    await #expect(throws: StoreError.fileSystem) { try await store.markUntranscribed(id: id) }
    try FileManager.default.removeItem(at: blocker)
    #expect(try await store.dictation(id: LocalStore.key(id))?.state == .recording)
    return fixture.root.appending(path: "Staging/\(recordingID).haloaudio")
}

/// QA RES-2: when the audio journal cannot write (a full disk), the finish gives the audio's space back before the
/// words commit, so the words are still kept; until then the frames written before the failure stay recoverable.
@Suite struct JournalWriteFailureTests {
    @Test func aFailedAppendGivesBackTheAudioSpaceAndKeepsTheWords() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let id = UUID()
        try await beginJournal(store, id: id)
        try await appendInChunks(store, id: id, samples: sineSamples(32_000))
        let recordingID = try #require(try await store.dictation(id: LocalStore.key(id))?.recordingID)
        let staging = fixture.root.appending(path: "Staging/\(recordingID).haloaudio")
        #expect(fileSize(staging) > AudioFile.headerLength)

        await store.breakJournalFile(id)
        await #expect(throws: StoreError.fileSystem) {
            try await store.appendJournal(id: id, samples: sineSamples(16_000))
        }
        // The file stays while the dictation is still open, so a crash before the finish can recover it.
        #expect(FileManager.default.fileExists(atPath: staging.path))

        try await store.finishDictationJournal(id: id, text: textFields("keep these words"))
        let done = try #require(try await store.dictation(id: LocalStore.key(id)))
        #expect(done.state == .done)
        #expect(done.rawText == "keep these words")
        #expect(!done.hasAudio)
        #expect(!FileManager.default.fileExists(atPath: staging.path))

        await store.close()
        try await store.open()
        #expect(await store.lastRecoveryCounts.recovered == 0)
        #expect(try await store.dictation(id: LocalStore.key(id))?.rawText == "keep these words")
    }

    /// A journal is cut off only when its finish never committed. The app hands the words to history before it
    /// inserts, but history commits them later, so the words of a cut-off journal may or may not have reached a text
    /// field. The frames written before the failed append are recovered like any cut-off journal's.
    @Test func aCutOffJournalWhoseAppendFailedRecoversItsEarlierFrames() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let id = UUID()
        let input = sineSamples(32_000)
        try await beginJournal(store, id: id)
        try await appendInChunks(store, id: id, samples: input)
        await store.breakJournalFile(id)
        _ = try? await store.appendJournal(id: id, samples: sineSamples(16_000))

        // The app stops before the words commit.
        await store.close()
        try await store.open()
        #expect(await store.lastRecoveryCounts == DictationRecoveryCounts(recovered: 1, empty: 0))
        let record = try #require(try await store.dictation(id: LocalStore.key(id)))
        #expect(record.state == .untranscribed)
        #expect(record.recovered)
        #expect(record.audioMilliseconds == 2_000)
        let recordingID = try #require(record.recordingID)
        #expect(try await store.readSamples(recordingID: recordingID) == input)
    }

    /// The finish after a failed append unlinks the staged file before the words' commit, so that commit has the
    /// audio's space; it commits no audio. If the commit itself fails, the next open finds no audio and deletes the
    /// cut-off journal.
    @Test func aFinishAfterAFailedAppendUnlinksTheAudioBeforeItsCommit() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let id = UUID()
        try await beginJournal(store, id: id)
        try await appendInChunks(store, id: id, samples: sineSamples(32_000))
        let recordingID = try #require(try await store.dictation(id: LocalStore.key(id))?.recordingID)
        let staging = fixture.root.appending(path: "Staging/\(recordingID).haloaudio")
        await store.breakJournalFile(id)
        _ = try? await store.appendJournal(id: id, samples: sineSamples(16_000))

        // The words' commit fails (the database is dropped under it); the file is already gone.
        await store.dropDatabase()
        await #expect(throws: StoreError.notOpen) {
            try await store.finishDictationJournal(id: id, text: textFields("lost words"))
        }
        #expect(!FileManager.default.fileExists(atPath: staging.path))
        let audio = fixture.root.appending(path: "Audio/\(recordingID).haloaudio")
        #expect(!FileManager.default.fileExists(atPath: audio.path))

        await store.close()
        try await store.open()
        #expect(await store.lastRecoveryCounts == DictationRecoveryCounts(recovered: 0, empty: 1))
        #expect(try await store.dictation(id: LocalStore.key(id)) == nil)
    }
}

/// #176: the other journal failure paths on a full disk. A failed write at the finish frees the audio's space
/// before the words commit; a transcription failure keeps the frames written before a failed write.
@Suite struct JournalFailurePathTests {
    /// The last, partial frame is written by the finish. When that write fails, the staged file is unlinked before
    /// the words' commit, as after a failed append, so the commit has the audio's space.
    @Test func aFailedTailFrameUnlinksTheAudioBeforeTheWordsCommit() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let id = UUID()
        try await beginJournal(store, id: id)
        // Two full frames are sealed; the last 8,000 samples wait for the finish.
        try await appendInChunks(store, id: id, samples: sineSamples(40_000))
        let recordingID = try #require(try await store.dictation(id: LocalStore.key(id))?.recordingID)
        let staging = fixture.root.appending(path: "Staging/\(recordingID).haloaudio")
        await store.breakJournalFile(id)

        await store.dropDatabase()
        await #expect(throws: StoreError.notOpen) {
            try await store.finishDictationJournal(id: id, text: textFields("lost words"))
        }
        #expect(!FileManager.default.fileExists(atPath: staging.path))

        await store.close()
        try await store.open()
        #expect(await store.lastRecoveryCounts == DictationRecoveryCounts(recovered: 0, empty: 1))
        #expect(try await store.dictation(id: LocalStore.key(id)) == nil)
    }

    /// A transcription failure after a failed append keeps the frames written before it, cutting the partly written
    /// frame the full disk left, as recovery would. The dictation is untranscribed now, not at the next launch.
    @Test func anUntranscribedDictationKeepsTheFramesBeforeAFailedAppend() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let id = UUID()
        let input = sineSamples(32_000)
        try await beginJournal(store, id: id)
        try await appendInChunks(store, id: id, samples: input)
        let recordingID = try #require(try await store.dictation(id: LocalStore.key(id))?.recordingID)
        try await store.writeHalfFrame(id, samples: sineSamples(16_000))
        await store.breakJournalFile(id)
        _ = try? await store.appendJournal(id: id, samples: sineSamples(16_000))

        try await store.markUntranscribed(id: id)
        let record = try #require(try await store.dictation(id: LocalStore.key(id)))
        #expect(record.state == .untranscribed)
        #expect(!record.recovered)
        #expect(record.audioMilliseconds == 2_000)
        #expect(try await store.readSamples(recordingID: recordingID) == input)
        let staging = fixture.root.appending(path: "Staging/\(recordingID).haloaudio")
        #expect(!FileManager.default.fileExists(atPath: staging.path))

        await store.close()
        try await store.open()
        #expect(await store.lastRecoveryCounts == DictationRecoveryCounts(recovered: 0, empty: 0))
        #expect(try await store.dictation(id: LocalStore.key(id))?.state == .untranscribed)
    }

    /// The same when the failed write is the finish's last, partial frame: the full frames before it are kept.
    @Test func anUntranscribedDictationKeepsTheFramesBeforeAFailedTailFrame() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let id = UUID()
        let input = sineSamples(40_000)
        try await beginJournal(store, id: id)
        try await appendInChunks(store, id: id, samples: input)
        let recordingID = try #require(try await store.dictation(id: LocalStore.key(id))?.recordingID)
        await store.breakJournalFile(id)

        try await store.markUntranscribed(id: id)
        let record = try #require(try await store.dictation(id: LocalStore.key(id)))
        #expect(record.state == .untranscribed)
        #expect(record.audioMilliseconds == 2_000)
        #expect(try await store.readSamples(recordingID: recordingID) == Array(input.prefix(32_000)))
    }

    /// A journal cut off after a full disk left its last frame partly written recovers every frame before it.
    @Test func aCutOffJournalWithAPartlyWrittenLastFrameRecoversItsEarlierFrames() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let id = UUID()
        let input = sineSamples(32_000)
        try await beginJournal(store, id: id)
        try await appendInChunks(store, id: id, samples: input)
        try await store.writeHalfFrame(id, samples: sineSamples(16_000))
        await store.breakJournalFile(id)
        _ = try? await store.appendJournal(id: id, samples: sineSamples(16_000))

        // The app stops before the words commit.
        await store.close()
        try await store.open()
        #expect(await store.lastRecoveryCounts == DictationRecoveryCounts(recovered: 1, empty: 0))
        let record = try #require(try await store.dictation(id: LocalStore.key(id)))
        #expect(record.state == .untranscribed)
        #expect(record.recovered)
        #expect(record.audioMilliseconds == 2_000)
        let recordingID = try #require(record.recordingID)
        #expect(try await store.readSamples(recordingID: recordingID) == input)
    }
}

/// #176 follow-up: a `recording` row whose journal is not open in this process (a failed recovery or finish left it)
/// is stale. Delete All and retention delete it like any other dictation, and never touch the journal recording now.
@Suite struct StaleJournalTests {
    @Test func deleteAllRemovesAStaleJournalAndKeepsTheLiveOne() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let stale = UUID()
        let live = UUID()
        let staging = try await makeStaleJournal(store, fixture, id: stale, at: Date())
        #expect(FileManager.default.fileExists(atPath: staging.path))
        try await beginJournal(store, id: live)
        try await appendInChunks(store, id: live, samples: sineSamples(16_000))

        try await store.deleteAllDictations()
        #expect(try await store.dictation(id: LocalStore.key(stale)) == nil)
        #expect(!FileManager.default.fileExists(atPath: staging.path))

        // The live journal still records and finishes.
        try await appendInChunks(store, id: live, samples: sineSamples(16_000))
        try await store.finishDictationJournal(id: live, text: textFields("still recording"))
        let kept = try #require(try await store.dictation(id: LocalStore.key(live)))
        #expect(kept.state == .done)
        #expect(kept.audioMilliseconds == 2_000)
    }

    @Test func aShorterWindowSweepsAnExpiredStaleJournalButNotTheLiveOne() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let twoDaysAgo = Date().addingTimeInterval(-2 * 86_400)
        let stale = UUID()
        let live = UUID()
        let staging = try await makeStaleJournal(store, fixture, id: stale, at: twoDaysAgo)
        try await beginJournal(store, id: live, at: twoDaysAgo)
        try await appendInChunks(store, id: live, samples: sineSamples(16_000))
        #expect(try await store.dictationCount(createdBefore: Date()) == 1)

        try await store.applyDictationRetention(
            keepSeconds: 86_400, audioSeconds: nil, untilTranscribed: false, at: Date())
        #expect(try await store.dictation(id: LocalStore.key(stale)) == nil)
        #expect(!FileManager.default.fileExists(atPath: staging.path))
        #expect(try await store.dictation(id: LocalStore.key(live))?.state == .recording)
        try await store.finishDictationJournal(id: live, text: textFields("recorded through the sweep"))
        #expect(try await store.dictation(id: LocalStore.key(live))?.state == .done)
    }
}

/// #176 follow-up: the finish's last frame on a real full disk's shape, a partial write that throws `ENOSPC`.
@Suite struct FullDiskTailFrameTests {
    @Test func aFullDiskTailFrameIsDiskFullAndTheWordsAreKept() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let id = UUID()
        try await beginJournal(store, id: id)
        try await appendInChunks(store, id: id, samples: sineSamples(40_000))
        let recordingID = try #require(try await store.dictation(id: LocalStore.key(id))?.recordingID)
        await store.failFrameWritesLikeAFullDisk()

        try await store.finishDictationJournal(id: id, text: textFields("keep these words"))
        #expect(await store.lastJournalFailure == .diskFull)
        let done = try #require(try await store.dictation(id: LocalStore.key(id)))
        #expect(done.state == .done)
        #expect(done.rawText == "keep these words")
        #expect(!done.hasAudio)
        let staging = fixture.root.appending(path: "Staging/\(recordingID).haloaudio")
        #expect(!FileManager.default.fileExists(atPath: staging.path))
    }

    @Test func anUntranscribedDictationAfterAFullDiskTailKeepsItsFullFrames() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let id = UUID()
        let input = sineSamples(40_000)
        try await beginJournal(store, id: id)
        try await appendInChunks(store, id: id, samples: input)
        let recordingID = try #require(try await store.dictation(id: LocalStore.key(id))?.recordingID)
        await store.failFrameWritesLikeAFullDisk()

        try await store.markUntranscribed(id: id)
        #expect(await store.lastJournalFailure == .diskFull)
        let record = try #require(try await store.dictation(id: LocalStore.key(id)))
        #expect(record.state == .untranscribed)
        #expect(record.audioMilliseconds == 2_000)
        #expect(try await store.readSamples(recordingID: recordingID) == Array(input.prefix(32_000)))
    }

    @Test func aFullDiskAppendThrowsDiskFull() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let id = UUID()
        try await beginJournal(store, id: id)
        await store.failFrameWritesLikeAFullDisk()
        await #expect(throws: StoreError.diskFull) {
            try await store.appendJournal(id: id, samples: sineSamples(16_000))
        }
        #expect(await store.lastJournalFailure == .diskFull)
    }
}

/// QA RES-3: the app words a failed open as a full disk only when the library's volume is nearly full.
@Suite struct StoreSpaceTests {
    @Test func lowSpaceIsUnderTheThreshold() {
        #expect(LocalStore.isLowOnSpace(availableBytes: 0))
        #expect(LocalStore.isLowOnSpace(availableBytes: LocalStore.lowSpaceBytes - 1))
        #expect(!LocalStore.isLowOnSpace(availableBytes: LocalStore.lowSpaceBytes))
        #expect(!LocalStore.isLowOnSpace(availableBytes: nil))
    }

    @Test func freeSpaceIsReadFromTheNearestExistingFolder() {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        // The root does not exist before the first open.
        #expect(!FileManager.default.fileExists(atPath: fixture.root.path))
        #expect((LocalStore.availableBytes(at: fixture.root) ?? -1) >= 0)
    }
}

/// QA RES-2: a full disk is logged as `diskFull`, never `other`.
@Suite struct DiskFullErrorTests {
    @Test func fullDiskErrorsAreRecognized() {
        #expect(StoreError.isDiskFull(DatabaseError(resultCode: .SQLITE_FULL)))
        #expect(StoreError.isDiskFull(CocoaError(.fileWriteOutOfSpace)))
        #expect(StoreError.isDiskFull(POSIXError(.ENOSPC)))
        #expect(StoreError.isDiskFull(NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC))))
        #expect(!StoreError.isDiskFull(DatabaseError(resultCode: .SQLITE_BUSY)))
        #expect(!StoreError.isDiskFull(StoreError.fileSystem))
        #expect(!StoreError.isDiskFull(CocoaError(.fileWriteNoPermission)))
        #expect(StoreError.isDiskFull(StoreError.diskFull))
    }

    /// `FileHandle` reports a failed write as a Cocoa error with the POSIX error underneath (a closed handle's is
    /// `NSFileWriteUnknownError` over `EBADF`); the journal names that error `diskFull` when the errno is `ENOSPC`.
    @Test func aJournalFileWriteOnAFullDiskThrowsDiskFull() {
        func fileHandleError(_ code: POSIXErrorCode) -> NSError {
            NSError(
                domain: NSCocoaErrorDomain, code: CocoaError.fileWriteUnknown.rawValue,
                userInfo: [NSUnderlyingErrorKey: NSError(domain: NSPOSIXErrorDomain, code: Int(code.rawValue))])
        }
        #expect(LocalStore.journalFileFailure(fileHandleError(.ENOSPC)) == .diskFull)
        #expect(LocalStore.journalFileFailure(CocoaError(.fileWriteOutOfSpace)) == .diskFull)
        #expect(LocalStore.journalFileFailure(fileHandleError(.EBADF)) == .fileSystem)
        #expect(StoreError.diskFull.description == "diskFull")
    }
}
