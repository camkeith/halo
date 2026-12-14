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

    /// A journal is cut off only when its finish never committed, and the app finishes before it inserts, so the
    /// words of a cut-off journal may never have reached a text field. The frames written before the failed append
    /// are recovered like any cut-off journal's.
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
