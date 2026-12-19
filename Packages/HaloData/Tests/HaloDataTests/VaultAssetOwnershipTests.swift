import Foundation
import GRDB
import Synchronization
import Testing

@testable import HaloData

@Suite struct VaultAssetOwnershipTests {
    private let bytes = Data([0xEF, 0xBB, 0xBF, 0xFF, 0, 0x0D, 0x0A, 0x7B, 0x7D])

    private func asset(_ name: String = "Folder/Board.canvas") -> VaultSourceAsset {
        VaultSourceAsset(
            id: UUID(), sourceID: "batch", entryID: name, originalRelativeName: name,
            kind: name.hasSuffix(".base") ? .base : .canvas)
    }

    @Test func assetOnlyImportRoundTripsAfterReopenAndRetry() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let first = fixture.store()
        try await first.open()
        try await first.beginVaultImport(sourceID: "batch", at: Date())
        let canvas = asset()
        let base = asset("Folder/Board.base")
        try await first.importVaultSourceAsset(canvas, bytes: bytes)
        try await first.importVaultSourceAsset(canvas, bytes: bytes)
        try await first.importVaultSourceAsset(base, bytes: Data())
        await #expect(throws: StoreError.conflict) {
            try await first.importVaultSourceAsset(canvas, bytes: Data())
        }
        try await first.finishVaultImport(sourceID: "batch")
        await first.close()

        let store = fixture.store()
        try await store.open()
        #expect(try await store.vaultSourceAssetBytes(id: canvas.id) == bytes)
        #expect(try await store.vaultSourceAssetBytes(id: base.id) == Data())
        #expect(
            try await store.vaultImportStatuses() == [
                VaultImportStatus(sourceID: "batch", complete: true, noteCount: 0, assetCount: 2)
            ])
        let counts = try await store.withDatabase { db in
            try [
                Int.fetchOne(db, sql: "SELECT count(*) FROM note"), Int.fetchOne(db, sql: "SELECT count(*) FROM edge"),
            ]
        }
        #expect(counts == [0, 0])
        #expect(try await store.attachmentData(name: "Board.canvas") == nil)
        await store.close()
    }

    @Test(arguments: [false, true])
    func dictationJournalCommitsDuringAssetDirectorySync(cancelImport: Bool) async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        try await store.beginVaultImport(sourceID: "batch", at: Date())
        let canvas = asset()
        let reachedSync = AsyncStream<Void>.makeStream()
        let allowSync = DispatchSemaphore(value: 0)
        let paused = Mutex(false)
        let publishing = Task {
            defer { reachedSync.continuation.finish() }
            try await store.importVaultSourceAsset(
                canvas, bytes: bytes, didStage: {},
                beforeSync: { _ in
                    let first = paused.withLock {
                        if $0 { return false }
                        $0 = true
                        return true
                    }
                    guard first else { return }
                    reachedSync.continuation.yield()
                    guard allowSync.wait(timeout: .now() + waitLimit(.seconds(5)) / .seconds(1)) == .success else {
                        throw StoreError.fileSystem
                    }
                })
        }
        defer { allowSync.signal() }
        var events = reachedSync.stream.makeAsyncIterator()
        try #require(await events.next() != nil)

        let journal = UUID()
        try await store.beginDictationJournal(
            id: journal, createdAt: Date(), language: nil, mode: nil, appName: nil, bundleID: nil, expiresAt: nil,
            audioExpiresAt: nil)
        #expect(
            try await store.read { db in
                try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM source_asset")
            } == 0)
        if cancelImport { publishing.cancel() }

        allowSync.signal()
        if cancelImport {
            await #expect(throws: CancellationError.self) { try await publishing.value }
            #expect(try await store.vaultSourceAssetBytes(id: canvas.id) == nil)
            let directory = await store.attachmentsURL
            let destination = directory.appending(path: canvas.id.uuidString.lowercased())
            #expect(!FileManager.default.fileExists(atPath: destination.path))
            try await store.importVaultSourceAsset(canvas, bytes: bytes)
        } else {
            try await publishing.value
        }
        #expect(try await store.vaultSourceAssetBytes(id: canvas.id) == bytes)
        #expect(try await store.dictation(id: LocalStore.key(journal))?.state == .recording)
        try await store.discardDictation(id: journal)
        await store.close()
    }

    @Test(.timeLimit(.minutes(1)), arguments: [false, true])
    func journalCommitsWhilePublicationWaitsForDictation(cancelImport: Bool) async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        try await store.beginVaultImport(sourceID: "batch", at: Date())
        let canvas = asset()
        let allowed = Mutex(true)
        let finalCheckStarted = Mutex(false)
        let afterSync = Mutex(false)
        let parked = AsyncStream<Void>.makeStream()
        let resume = AsyncStream<Void>.makeStream()
        let publication = Task {
            defer { parked.continuation.finish() }
            try await store.importVaultSourceAsset(
                canvas, bytes: bytes, canPublish: { allowed.withLock { $0 } },
                waitForWork: {
                    guard afterSync.withLock({ $0 }) else { return }
                    let first = finalCheckStarted.withLock { started in
                        if started { return false }
                        started = true
                        return true
                    }
                    if first {
                        // Key-down closes admission after the first wait has found the gate open.
                        allowed.withLock { $0 = false }
                        return
                    }
                    parked.continuation.yield()
                    var stream = resume.stream.makeAsyncIterator()
                    _ = await stream.next()
                }, didStage: {}, beforeSync: { _ in afterSync.withLock { $0 = true } })
        }
        defer {
            allowed.withLock { $0 = true }
            resume.continuation.finish()
            publication.cancel()
        }
        var events = parked.stream.makeAsyncIterator()
        try #require(await events.next() != nil)

        let journal = UUID()
        try await store.beginDictationJournal(
            id: journal, createdAt: Date(), language: nil, mode: nil, appName: nil, bundleID: nil, expiresAt: nil,
            audioExpiresAt: nil)
        let samples = sineSamples(16_000)
        try await store.appendJournal(id: journal, samples: samples)
        try await store.finishDictationJournal(id: journal, text: textFields("dictation during publication"))
        try await store.setDictationOutcome(id: journal, .inserted)
        let outcome = try await store.read { db in
            try String.fetchOne(
                db, sql: "SELECT outcome FROM dictation WHERE id=?", arguments: [LocalStore.key(journal)])
        }
        #expect(outcome == DictationOutcomeCode.inserted.rawValue)
        #expect(try await store.read { db in try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM source_asset") } == 0)

        if cancelImport { publication.cancel() }
        allowed.withLock { $0 = true }
        resume.continuation.finish()
        if cancelImport {
            await #expect(throws: CancellationError.self) { try await publication.value }
            #expect(try await store.vaultSourceAssetBytes(id: canvas.id) == nil)
            try await store.importVaultSourceAsset(canvas, bytes: bytes)
        } else {
            try await publication.value
        }
        #expect(try await store.vaultSourceAssetBytes(id: canvas.id) == bytes)
        let record = try #require(try await store.dictation(id: LocalStore.key(journal)))
        let recordingID = try #require(record.recordingID)
        #expect(try await store.readSamples(recordingID: recordingID) == samples)
        await store.close()
    }

    @Test func interruptedStageCannotPublishAfterCloseAndReopen() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        try await store.beginVaultImport(sourceID: "batch", at: Date())
        let canvas = asset()
        let stage = await store.stagingURL
        await #expect(throws: StoreError.notOpen) {
            try await store.importVaultSourceAsset(
                canvas, bytes: bytes,
                didStage: {
                    try await store.exclusive { try await store.sweepAttachmentFiles() }
                    #expect(try FileManager.default.contentsOfDirectory(atPath: stage.path).count == 1)
                    await store.close()
                    try await store.open()
                })
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: stage.path).isEmpty)
        #expect(try await store.vaultSourceAssetBytes(id: canvas.id) == nil)
        try await store.importVaultSourceAsset(canvas, bytes: bytes)
        #expect(try await store.vaultSourceAssetBytes(id: canvas.id) == bytes)
        await store.close()
    }

    @Test func anotherOpenKeepsLiveStage() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        try await store.beginVaultImport(sourceID: "batch", at: Date())
        let canvas = asset()
        let second = fixture.store()
        try await store.importVaultSourceAsset(
            canvas, bytes: bytes,
            didStage: {
                try await second.open()
                await second.close()
            })
        #expect(try await store.vaultSourceAssetBytes(id: canvas.id) == bytes)
        await store.close()
    }

    @Test func cancellationAfterOpeningAStageLeavesNoAsset() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        try await store.beginVaultImport(sourceID: "batch", at: Date())
        let canvas = asset()
        let staging = await store.stagingURL
        await #expect(throws: CancellationError.self) {
            try await store.importVaultSourceAsset(
                canvas, bytes: bytes,
                waitForWork: {
                    if try !FileManager.default.contentsOfDirectory(atPath: staging.path).isEmpty {
                        throw CancellationError()
                    }
                })
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: staging.path).isEmpty)
        #expect(try await store.vaultSourceAssetBytes(id: canvas.id) == nil)
        await store.close()
    }

    @Test func restartAndSourceDeletionSweepOnlyUnownedCiphertext() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let indexer = FakeNoteIndexer()
        await store.setNoteIndexer(indexer)
        let note = try await store.createNote(title: "Native", at: Date())
        let name = try await store.addAttachment(
            noteID: note, name: "photo.png", contentType: "image/png", data: bytes, taint: .thirdParty, at: Date())
        try await store.commitNote(id: note, title: "Native", body: "![[\(name)]]", author: .owner, at: Date())
        try await store.beginVaultImport(sourceID: "batch", at: Date())
        let canvas = asset()
        try await store.importVaultSourceAsset(canvas, bytes: bytes)
        let directory = await store.attachmentsURL
        let committed = directory.appending(path: canvas.id.uuidString.lowercased())
        let orphan = directory.appending(path: UUID().uuidString.lowercased())
        let ciphertext = try Data(contentsOf: committed)
        #expect(ciphertext != bytes)
        try ciphertext.write(to: orphan)
        let stage = await store.stagingURL.appending(
            path: UUID().uuidString.lowercased() + LocalStore.vaultAssetStageSuffix)
        try ciphertext.write(to: stage)
        await store.close()

        try await store.open()
        #expect(!FileManager.default.fileExists(atPath: orphan.path))
        #expect(!FileManager.default.fileExists(atPath: stage.path))
        #expect(try await store.vaultSourceAssetBytes(id: canvas.id) == bytes)
        try await store.exclusive {
            try await store.write { db in
                try db.execute(sql: "DELETE FROM source WHERE id = 'batch'")
            }
            try await store.sweepAttachmentFiles()
        }
        #expect(!FileManager.default.fileExists(atPath: committed.path))
        #expect(try await store.vaultSourceAssetBytes(id: canvas.id) == nil)
        #expect(try await store.attachmentData(name: name)?.data == bytes)
        await store.close()
    }

    @Test func invalidMappingAndOversizeFailBeforeStaging() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        for name in ["/root.canvas", "../bad.canvas", "Folder//bad.canvas", "Folder/.obsidian/bad.canvas", "bad.png"] {
            await #expect(throws: StoreError.invalidPath) {
                try await store.importVaultSourceAsset(asset(name), bytes: bytes)
            }
        }
        await #expect(throws: StoreError.attachmentTooLarge) {
            try await store.importVaultSourceAsset(
                asset(), bytes: Data(count: LocalStore.vaultImportAssetByteLimit + 1))
        }
        let stage = await store.stagingURL
        #expect(try FileManager.default.contentsOfDirectory(atPath: stage.path).isEmpty)
        await store.close()
    }
}
