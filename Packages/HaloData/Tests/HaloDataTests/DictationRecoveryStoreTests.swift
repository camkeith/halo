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

    /// Opening an open store (the library's Try Again racing the launch open) does nothing: a dictation still
    /// recording is not recovered under its journal.
    @Test func openingAnOpenStoreRecoversNothing() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let id = UUID()
        let store = fixture.store()
        try await store.open()
        try await beginJournal(store, id: id)
        try await store.open()
        #expect(await store.lastRecoveryCounts == DictationRecoveryCounts(recovered: 0, empty: 0))
        #expect(try await store.dictation(id: LocalStore.key(id))?.state == .recording)
        await store.close()
    }

    /// A failure after the pool opened leaves the store closed, so Try Again runs every open step again instead of
    /// reporting a half-opened store as open.
    @Test func aFailedOpenRunsInFullOnRetry() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        await store.close()
        // A non-empty directory that cannot be emptied makes the open-time Exports cleanup throw after the pool opened.
        let locked = fixture.root.appending(path: "Exports.tmp/locked", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: locked.appending(path: "file"))
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: locked.path)
        await #expect(throws: (any Error).self) { try await store.open() }
        await #expect(throws: (any Error).self) { try await store.open() }
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: locked.path)
        try await store.open()
        #expect(!FileManager.default.fileExists(atPath: locked.path))
        await store.close()
    }

    /// An erased item's file is unreadable without its key. One that cannot be removed must not lock the owner out: the
    /// library opens, the other leftovers go, and a later open removes the file once it can.
    @Test func aStuckLeftoverFileNeverKeepsTheLibraryClosed() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.openJournalFixture()
        let id = UUID()
        try await beginJournal(store, id: id)
        try await appendInChunks(store, id: id, samples: sineSamples(16_000))
        try await store.finishDictationJournal(id: id, text: textFields("Harbor"))
        try await store.setDictationOutcome(id: id, .inserted, fieldGroupID: nil)
        try await store.reconcileDictationJournals()
        let dictation = try #require(regularFiles(under: fixture.root).first { $0.pathExtension == "haloaudio" })

        // A deleted meeting's receipt, and an attachment that no note has.
        let meeting = fixture.root.appending(path: "Audio/\(UUID().uuidString.lowercased()).haloaudio")
        try Data("x".utf8).write(to: meeting)
        try await store.write { db in
            try db.execute(
                sql: "INSERT INTO meeting_purge_pending (relative_path) VALUES (?)",
                arguments: ["Audio/\(meeting.lastPathComponent)"])
        }
        let attachments = fixture.root.appending(path: "Attachments", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: attachments, withIntermediateDirectories: true)
        let names = [UUID(), UUID()].map { $0.uuidString.lowercased() }.sorted()
        #expect(names.allSatisfy(LocalStore.isNoteAttachmentName))
        let (attachment, other) = (attachments.appending(path: names[0]), attachments.appending(path: names[1]))
        for url in [attachment, other] { try Data("x".utf8).write(to: url) }

        let stuck = [dictation, meeting, attachment]
        for url in stuck { #expect(chflags(url.path, UInt32(UF_IMMUTABLE)) == 0) }
        defer { for url in stuck { _ = chflags(url.path, 0) } }
        // The delete says that its cleanup failed; the words and the key are gone.
        await #expect(throws: (any Error).self) { try await store.deleteDictation(id: LocalStore.key(id)) }
        await store.close()

        let again = fixture.store()
        try await again.openJournalFixture()
        #expect(try await again.dictation(id: LocalStore.key(id)) == nil)
        #expect(!FileManager.default.fileExists(atPath: other.path))
        try await again.runRetention(at: Date())
        await again.close()

        for url in stuck { #expect(chflags(url.path, 0) == 0) }
        let last = fixture.store()
        try await last.openJournalFixture()
        for url in stuck { #expect(!FileManager.default.fileExists(atPath: url.path)) }
        await last.close()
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

        #expect(
            try await store.setDictationText(
                id: LocalStore.key(id), fields: textFields("recovered words"), audioExpiresAt: nil))
        // A second pass finds it transcribed and writes nothing.
        #expect(
            !(try await store.setDictationText(
                id: LocalStore.key(id), fields: textFields("late words"), audioExpiresAt: nil)))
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

    /// The journal forces every 10th frame to the disk, so a power loss can leave several frames of zeros where the
    /// file size reached the disk but the data did not.
    @Test func aZeroFilledTailOfThreeFramesRecoversSixSeconds() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let id = UUID()
        let input = sineSamples(9 * AudioFile.samplesPerFrame)
        let (staging, recordingID) = try await interrupted(fixture, id: id, samples: input)
        let handle = try FileHandle(forWritingTo: staging)
        try handle.seek(toOffset: UInt64(AudioFile.headerLength + 6 * fullFrame))
        try handle.write(contentsOf: Data(count: 3 * fullFrame))
        try handle.close()

        let store = fixture.store()
        try await store.open()
        #expect(await store.lastRecoveryCounts == DictationRecoveryCounts(recovered: 1, empty: 0))
        let record = try #require(try await store.dictation(id: LocalStore.key(id)))
        #expect(record.hasAudio)
        #expect(!record.audioUnreadable)
        #expect(record.audioMilliseconds == 6_000)
        #expect(try await store.readSamples(recordingID: recordingID) == Array(input.prefix(96_000)))
    }

    @Test func untilTranscribedAudioIsShreddedWhenTheTextLands() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let id = UUID()
        let (_, recordingID) = try await interrupted(fixture, id: id, samples: sineSamples(32_000))
        let store = fixture.store()
        try await store.open()
        let audio = fixture.root.appending(path: "Audio/\(recordingID).haloaudio")
        #expect(FileManager.default.fileExists(atPath: audio.path))
        try await store.setDictationText(
            id: LocalStore.key(id), fields: textFields("words"), audioExpiresAt: Date().addingTimeInterval(-1))
        let record = try #require(try await store.dictation(id: LocalStore.key(id)))
        #expect(record.state == .done)
        #expect(!record.hasAudio)
        #expect(!FileManager.default.fileExists(atPath: audio.path))
    }

    /// The key-down secure-field crash proof (fix-secure-field-history D7): a journal with less than one second of
    /// audio has no sealed frame, so a crash before its discard commits leaves nothing that recovery keeps.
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

    @Test(arguments: [false, true])
    func firstFrameOrFormatFailurePreservesDictation(changeHeader: Bool) async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let id = UUID()
        let (url, recordingID) = try await interrupted(fixture, id: id, samples: sineSamples(16_000))
        var original = try Data(contentsOf: url)
        if changeHeader {
            original[8] = 2
            original[34] = 2
        } else {
            original[AudioFile.headerLength + 16] ^= 1
        }
        try original.write(to: url)
        let reopened = fixture.store()
        try await reopened.open()
        let record = try #require(try await reopened.dictation(id: LocalStore.key(id)))
        #expect(record.audioUnreadable)
        #expect(try await wrappedKey(reopened, recordingID: recordingID) != nil)
        #expect(try Data(contentsOf: url) == original)
        await #expect(throws: (any Error).self) { try await reopened.readSamples(recordingID: recordingID) }
    }

    /// A dictation refused at a password field is discarded while it records; once the discard commits, a relaunch
    /// recovers nothing from its journal (fix-secure-field-history D7).
    @Test func aDiscardedJournalIsNotRecovered() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let id = UUID()
        let first = fixture.store()
        try await first.open()
        try await beginJournal(first, id: id)
        try await appendInChunks(first, id: id, samples: sineSamples(48_000))
        try await first.discardDictation(id: id)
        await first.close()

        let store = fixture.store()
        try await store.open()
        #expect(await store.lastRecoveryCounts == DictationRecoveryCounts(recovered: 0, empty: 0))
        #expect(try await store.dictation(id: LocalStore.key(id)) == nil)
        let recordings = try await store.withDatabase { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM recording") ?? -1
        }
        #expect(recordings == 0)
        #expect(try await store.recoveredDictationIDs().isEmpty)
        #expect(regularFiles(under: fixture.root.appending(path: "Staging")).isEmpty)
        #expect(regularFiles(under: fixture.root.appending(path: "Audio")).isEmpty)
        await store.close()
    }

    @Test func aCorruptOnlyFrameIsKeptUnreadable() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let id = UUID()
        let (staging, recordingID) = try await interrupted(
            fixture, id: id, samples: sineSamples(AudioFile.samplesPerFrame))
        #expect(fileSize(staging) == AudioFile.headerLength + fullFrame)
        try flipByte(staging, at: AudioFile.headerLength + fullFrame - 1)
        let before = try Data(contentsOf: staging)

        let store = fixture.store()
        try await store.open()
        #expect(await store.lastRecoveryCounts == DictationRecoveryCounts(recovered: 1, empty: 0))
        let record = try #require(try await store.dictation(id: LocalStore.key(id)))
        #expect(record.state == .untranscribed)
        #expect(record.recovered)
        #expect(record.audioUnreadable)
        #expect(try await wrappedKey(store, recordingID: recordingID) != nil)
        #expect(try Data(contentsOf: staging) == before)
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

    /// One journal whose file cannot be finalized stays for the next launch; the others recover and open succeeds.
    @Test func aJournalThatCannotBeFinalizedIsTriedAgainAtTheNextLaunch() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let blocked = UUID()
        let other = UUID()
        let input = sineSamples(118_400)
        let first = fixture.store()
        try await first.open()
        try await beginJournal(first, id: blocked)
        try await appendInChunks(first, id: blocked, samples: input)
        try await beginJournal(first, id: other)
        try await appendInChunks(first, id: other, samples: sineSamples(32_000))
        let recordingID = try #require(try await first.dictation(id: LocalStore.key(blocked))?.recordingID)
        await first.close()
        let staging = fixture.root.appending(path: "Staging/\(recordingID).haloaudio")
        // A torn tail needs a truncate, and a read-only file refuses it.
        try truncateFile(staging, to: AudioFile.headerLength + 6 * fullFrame + 300)
        try FileManager.default.setAttributes([.posixPermissions: 0o400], ofItemAtPath: staging.path)
        let before = try Data(contentsOf: staging)

        let store = fixture.store()
        try await store.open()
        #expect(await store.lastRecoveryCounts == DictationRecoveryCounts(recovered: 1, empty: 0))
        #expect(try await store.recoveredDictationIDs() == [LocalStore.key(other)])
        let pending = try await store.withDatabase { db in
            try String.fetchOne(
                db, sql: "SELECT state FROM dictation WHERE id = ?", arguments: [LocalStore.key(blocked)])
        }
        #expect(pending == "recording")
        #expect(try Data(contentsOf: staging) == before)
        await store.close()

        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: staging.path)
        let again = fixture.store()
        try await again.open()
        #expect(await again.lastRecoveryCounts == DictationRecoveryCounts(recovered: 1, empty: 0))
        let record = try #require(try await again.dictation(id: LocalStore.key(blocked)))
        #expect(record.state == .untranscribed)
        #expect(record.recovered)
        #expect(record.audioMilliseconds == 6_000)
        #expect(!FileManager.default.fileExists(atPath: staging.path))
        #expect(try await again.readSamples(recordingID: recordingID) == Array(input.prefix(96_000)))
    }
}
