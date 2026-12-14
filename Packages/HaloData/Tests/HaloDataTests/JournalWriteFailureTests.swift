import Foundation
import GRDB
import Testing

@testable import HaloData

extension LocalStore {
    /// Closes a journal's file under it, so its next frame write fails as a full disk's does.
    fileprivate func breakJournalFile(_ id: UUID) {
        try? openJournals[Self.key(id)]?.handle.close()
    }
}

/// QA RES-2: when the audio journal cannot write (a full disk), its audio gives its space back at once, the words are
/// still kept when the dictation finishes, and the next open recovers nothing in their place.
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
        // The audio is gone, so its space is free for the words' commit.
        #expect(!FileManager.default.fileExists(atPath: staging.path))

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

    /// When even the words cannot be committed, the cut-off journal holds no audio, so the next open deletes it
    /// instead of transcribing a shortened "recovered" dictation in place of words that were already inserted.
    @Test func aJournalWhoseWordsWereNotSavedIsNotRecoveredFromPartialAudio() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let id = UUID()
        try await beginJournal(store, id: id)
        try await appendInChunks(store, id: id, samples: sineSamples(32_000))
        await store.breakJournalFile(id)
        _ = try? await store.appendJournal(id: id, samples: sineSamples(16_000))

        // The app quits before the words commit.
        await store.close()
        try await store.open()
        let counts = await store.lastRecoveryCounts
        #expect(counts.recovered == 0)
        #expect(counts.empty == 1)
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
    }
}
