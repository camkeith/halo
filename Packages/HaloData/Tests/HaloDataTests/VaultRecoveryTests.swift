import Foundation
import HaloData
import Testing

@Suite struct VaultRecoveryTests {
    @Test func protectedNoteWritesRequireConfirmationWhileReadsAndDeletionRemainAvailable() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let predecessor = fixture.store()
        try await predecessor.open()
        let date = Date()
        let note = try await predecessor.createNote(title: "Existing", body: "before", at: date)
        let remove = try await predecessor.createNote(title: "Remove", at: date)
        let version = try #require(try await predecessor.noteVersionID(id: note))
        await predecessor.close()

        let store = LocalStore(root: fixture.root, keys: fixture.keys, requiresNotesRecovery: true)
        try await store.open()
        #expect(try await store.vaultRecoveryStatus() == .unconfirmedWithPendingKey)
        #expect(try await store.noteBody(id: note) == "before")
        let base = NoteBase(versionID: version, title: "Existing")
        await #expect(throws: StoreError.recoveryRequired) {
            try await store.createNote(title: "New note", at: date)
        }
        await #expect(throws: StoreError.recoveryRequired) {
            try await store.saveNote(id: note, base: base, body: "changed", runs: nil, at: date)
        }
        await #expect(throws: StoreError.recoveryRequired) {
            try await store.addAttachment(
                noteID: note, name: "test.pdf", contentType: "application/pdf", data: Data("%PDF-1.7".utf8),
                taint: .thirdParty, at: date)
        }
        #expect(try await store.noteVersionID(id: note) == version)
        #expect(try await store.attachmentData(name: "test.pdf") == nil)
        try await store.trashNote(id: remove, at: date)
        try await store.deleteTrashedNoteNow(id: remove)
        #expect(try await store.noteRecord(id: remove) == nil)
        _ = try await store.insertDictation(rawText: "kept", cleanedText: nil, bundleID: nil, createdAt: date)

        let key = try #require(try await store.pendingVaultRecoveryKey())
        try await store.confirmVaultRecovery(key: key)
        _ = try await store.saveNote(id: note, base: base, body: "changed", runs: nil, at: date)
        #expect(try await store.noteBody(id: note) == "changed")
    }

    @Test func reissueRecoversAnInterruptedPendingSaveWithoutOverwritingAvailableKeys() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let originalKey = try #require(await fixture.keys.recoverySecret())
        let oldBackupEnvelope = try Data(contentsOf: fixture.recoveryURL)
        await #expect(throws: StoreError.conflict) { try await store.reissueVaultRecovery() }

        // Simulate termination after saving a pending replacement but before publishing its envelope.
        await fixture.keys.saveRecoverySecret(Data(repeating: 1, count: 16))
        await store.close()
        let reopened = fixture.store()
        try await reopened.open()
        #expect(try await reopened.pendingVaultRecoveryKey() == nil)
        #expect(try Data(contentsOf: fixture.recoveryURL) == oldBackupEnvelope)

        let key = try await reopened.reissueVaultRecovery()
        let secret = try RecoverySecret.decode(key)
        let backupKeys = try RecoverySecret.open(envelope: oldBackupEnvelope, secret: originalKey)
        #expect(throws: StoreError.wrongRecoverySecret) {
            try RecoverySecret.open(envelope: oldBackupEnvelope, secret: secret)
        }
        await reopened.close()
        try await reopened.open()
        #expect(try await reopened.vaultRecoveryStatus() == .unconfirmedWithPendingKey)
        #expect(try await reopened.pendingVaultRecoveryKey() == key)
        #expect(await fixture.keys.databaseKey() == backupKeys.database)
        #expect(await fixture.keys.audioKey() == backupKeys.audio)
        try await reopened.confirmVaultRecovery(key: key)
        #expect(try await reopened.pendingVaultRecoveryKey() == nil)
        await #expect(throws: StoreError.conflict) { try await reopened.reissueVaultRecovery() }
    }

    @Test func restoringAnUnconfirmedCopyKeepsItsVersionsAndAttachments() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        await store.setNoteIndexer(FakeNoteIndexer())
        let date = Date()
        let note = try await store.createNote(title: "Restore", body: "first", at: date)
        let version = try #require(try await store.noteVersionID(id: note))
        let bytes = Data("%PDF-1.7 fixture".utf8)
        let name = try await store.addAttachment(
            noteID: note, name: "source.pdf", contentType: "application/pdf", data: bytes, taint: .thirdParty, at: date)
        let body = "second ![[\(name)]]"
        try await store.commitNote(id: note, title: nil, body: body, author: .owner, at: date.addingTimeInterval(1))
        let key = try #require(await fixture.keys.recoverySecret())
        let copied = fixture.support.appending(path: "copied")
        await store.close()
        try FileManager.default.copyItem(at: fixture.root, to: copied)
        let freshKeys = MemoryKeyStore()
        let restored = LocalStore(root: copied, keys: freshKeys)
        await #expect(throws: StoreError.recoveryRequired) { try await restored.open() }
        try await restored.unlock(secret: key)
        #expect(try await restored.vaultRecoveryStatus() == .confirmed)
        #expect(try await restored.noteBody(id: note) == body)
        #expect(try await restored.noteVersionText(versionID: version) == "first")
        #expect(try await restored.attachmentData(name: name)?.data == bytes)
        #expect(await freshKeys.recoverySecret() == nil)
    }

    @Test func aMissingDatabaseDoesNotReplaceKeysOrCreateALibrary() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        await store.close()
        let secret = try #require(await fixture.keys.recoverySecret())
        try FileManager.default.removeItem(at: fixture.databaseURL)
        let existingDatabase = Data(repeating: 3, count: 32)
        let existingAudio = Data(repeating: 4, count: 32)
        await fixture.keys.saveDatabaseKey(existingDatabase)
        await fixture.keys.saveAudioKey(existingAudio)

        await #expect(throws: StoreError.recoveryRequired) { try await store.unlock(secret: secret) }
        #expect(await fixture.keys.databaseKey() == existingDatabase)
        #expect(await fixture.keys.audioKey() == existingAudio)
        #expect(!FileManager.default.fileExists(atPath: fixture.databaseURL.path))
    }

    @Test(arguments: [false, true])
    func aRecoveryEnvelopeWithWrongLibraryKeysDoesNotReplaceThem(wrongAudioKey: Bool) async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let id = UUID()
        try await beginJournal(store, id: id)
        try await appendInChunks(store, id: id, samples: sineSamples(16_000))
        try await store.finishDictationJournal(id: id, text: textFields("restore fixture"))
        await store.close()

        let database = try #require(await fixture.keys.databaseKey())
        let audio = try #require(await fixture.keys.audioKey())
        let secret = try #require(await fixture.keys.recoverySecret())
        let other = Data(repeating: 7, count: 32)
        let envelope = try RecoverySecret.seal(
            databaseKey: wrongAudioKey ? database : other, audioKey: wrongAudioKey ? other : audio, secret: secret)
        try envelope.write(to: fixture.recoveryURL)
        let bytes = try Data(contentsOf: fixture.databaseURL)

        await #expect(throws: StoreError.wrongKey) { try await store.unlock(secret: secret) }
        #expect(await fixture.keys.databaseKey() == database)
        #expect(await fixture.keys.audioKey() == audio)
        #expect(try Data(contentsOf: fixture.databaseURL) == bytes)
        #expect(try await store.vaultRecoveryStatus() == .locked)
    }

    @Test func confirmingTheActiveEnvelopeRetiresOnlyItsPendingKey() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        #expect(try await store.vaultRecoveryStatus() == .locked)
        try await store.open()
        #expect(try await store.vaultRecoveryStatus() == .unconfirmedWithPendingKey)
        let pending = try #require(await fixture.keys.recoverySecret())
        let database = try #require(await fixture.keys.databaseKey())
        let audio = try #require(await fixture.keys.audioKey())
        let envelope = try Data(contentsOf: fixture.recoveryURL)

        await #expect(throws: StoreError.wrongRecoverySecret) {
            try await store.confirmVaultRecovery(key: RecoverySecret.text(from: Data(repeating: 0, count: 16)))
        }
        #expect(await fixture.keys.recoverySecret() == pending)

        try await store.confirmVaultRecovery(key: RecoverySecret.text(from: pending))
        #expect(await fixture.keys.recoverySecret() == nil)
        #expect(await fixture.keys.databaseKey() == database)
        #expect(await fixture.keys.audioKey() == audio)
        #expect(try Data(contentsOf: fixture.recoveryURL) == envelope)
        await store.close()

        let reopened = fixture.store()
        try await reopened.open()
        #expect(try await reopened.vaultRecoveryStatus() == .confirmed)
    }

    @Test func aKnownKeyCanConfirmAnOpenLibraryWithoutAPendingCopy() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let pending = try #require(await fixture.keys.recoverySecret())
        await fixture.keys.retireRecoverySecret(matching: pending)
        #expect(try await store.vaultRecoveryStatus() == .unconfirmedWithoutPendingKey)
        try await store.confirmVaultRecovery(key: RecoverySecret.text(from: pending))
        #expect(try await store.vaultRecoveryStatus() == .confirmed)
    }

    @Test(arguments: [false, true])
    func reopenRetriesRetirementOnlyForTheActiveEnvelope(wrongPendingKey: Bool) async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let key = try #require(await fixture.keys.recoverySecret())
        try await store.confirmVaultRecovery(key: RecoverySecret.text(from: key))
        await store.close()

        let pending = wrongPendingKey ? Data(repeating: 0, count: 16) : key
        await fixture.keys.saveRecoverySecret(pending)
        let reopened = fixture.store()
        try await reopened.open()
        #expect(try await reopened.vaultRecoveryStatus() == .confirmed)
        #expect(await fixture.keys.recoverySecret() == (wrongPendingKey ? pending : nil))
    }

    @Test func anEnvelopeForDifferentKeysCannotConfirmTheOpenLibrary() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let secret = try #require(await fixture.keys.recoverySecret())
        let original = try Data(contentsOf: fixture.recoveryURL)
        let other = try RecoverySecret.seal(
            databaseKey: Data(repeating: 1, count: 32), audioKey: Data(repeating: 2, count: 32), secret: secret)
        try other.write(to: fixture.recoveryURL)
        #expect(try await store.vaultRecoveryStatus() == .unconfirmedWithoutPendingKey)
        await #expect(throws: StoreError.wrongKey) {
            try await store.confirmVaultRecovery(key: RecoverySecret.text(from: secret))
        }
        #expect(await fixture.keys.recoverySecret() == secret)

        try original.write(to: fixture.recoveryURL)
        try await store.confirmVaultRecovery(key: RecoverySecret.text(from: secret))
        try other.write(to: fixture.recoveryURL)
        #expect(try await store.vaultRecoveryStatus() == .unconfirmedWithoutPendingKey)
    }

    /// Task 3.5's remaining integration half: the gate sits at the import transaction, and Forget and Delete keep
    /// working on the same unlocked, unconfirmed library (D5, O1).
    @Test func anUnconfirmedLibraryRefusesAReviewedImportWhileForgetAndDeleteStayAvailable() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let time = try storeInstant("2026-03-01T10:00:00Z")
        let earlier = fixture.store()
        try await earlier.open()
        await earlier.setNoteIndexer(FakeNoteIndexer())
        try await earlier.beginVaultImport(sourceID: "earlier", at: time)
        for id in ["imported-one", "imported-two"] {
            try await earlier.importVaultNote(
                VaultImportNote(
                    sourceID: "earlier", entryID: "entry-" + id, noteID: id, title: id, body: "earlier body",
                    folders: [], clipping: false, occurrences: []), at: time)
        }
        let asset = VaultSourceAsset(
            id: UUID(), sourceID: "earlier", entryID: "board", originalRelativeName: "Board.canvas", kind: .canvas)
        try await earlier.importVaultSourceAsset(asset, bytes: Data("{}".utf8))
        try await earlier.finishVaultImport(sourceID: "earlier")
        let spare = try await earlier.createNote(title: "Spare", body: "delete me", at: time)
        await earlier.close()

        let store = LocalStore(root: fixture.root, keys: fixture.keys, requiresNotesRecovery: true)
        try await store.open()
        await store.setNoteIndexer(FakeNoteIndexer())
        #expect(try await store.vaultRecoveryStatus() == .unconfirmedWithPendingKey)

        // A fully reviewed batch, with one occurrence already bound to a committed note.
        let body = "See [[imported-one]]."
        let reviewed = VaultImportNote(
            sourceID: "reviewed", entryID: "entry", noteID: "reviewed-note", title: "Reviewed", body: body,
            folders: ["Trips"], clipping: false,
            occurrences: [
                .init(
                    targetRange: (body as NSString).range(of: "imported-one"), targetNoteID: "imported-one")
            ])
        await #expect(throws: StoreError.recoveryRequired) {
            try await store.beginVaultImport(sourceID: "reviewed", at: time)
        }
        await #expect(throws: StoreError.recoveryRequired) {
            try await store.importVaultNote(reviewed, at: time)
        }
        #expect(try await store.vaultImportStatuses().map(\.sourceID) == ["earlier"])
        #expect(try await store.noteBody(id: "reviewed-note") == nil)
        #expect(try await store.folders().isEmpty)

        // Forget the earlier source, with its opaque asset, and delete an unrelated note.
        let preview = try #require(try await store.vaultForgetPreview(sourceID: "earlier"))
        #expect(preview.noteCount == 2)
        let result = try await store.forgetVaultSource(confirming: preview)
        #expect(result == .forgotten(noteIDs: ["imported-one", "imported-two"], cleanupPending: false))
        #expect(try await store.vaultSourceAssetBytes(id: asset.id) == nil)
        try await store.trashNote(id: spare, at: time)
        try await store.deleteTrashedNoteNow(id: spare)
        #expect(try await store.noteRecord(id: spare) == nil)

        // None of that confirmed anything, and the pending key is still the way in.
        #expect(try await store.vaultRecoveryStatus() == .unconfirmedWithPendingKey)
        let key = try #require(try await store.pendingVaultRecoveryKey())
        try await store.confirmVaultRecovery(key: key)
        try await store.beginVaultImport(sourceID: "reviewed", at: time)
        try await store.importVaultNote(reviewed, at: time)
        #expect(try await store.noteBody(id: "reviewed-note") == body)
        await store.close()
    }
}
