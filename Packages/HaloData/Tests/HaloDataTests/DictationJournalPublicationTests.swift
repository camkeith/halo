#if DEBUG
    import Darwin
    import Foundation
    import GRDB
    import HaloCore
    import Testing

    @testable import HaloData

    @Suite struct DictationJournalPublicationTests {
        private let session = UUID()
        private let group = UUID()
        private let at = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded() + 0.375)
        private let replacement = StoredReplacement(
            original: "Shivon", replacement: "Siobhan", occurrence: 0, kind: .alias, source: .dictionary)

        private var id: String { LocalStore.key(session) }

        private func stage(_ store: LocalStore, samples: Int = 32_000, settle: Bool = true) async throws -> String {
            try await store.openJournalFixture()
            try await beginJournal(store, id: session, at: at)
            try await appendInChunks(store, id: session, samples: sineSamples(samples))
            let journal = try #require(await store.dictationJournalDatabase)
            let recording = try await journal.read {
                try #require(try String.fetchOne($0, sql: "SELECT id FROM recording"))
            }
            let path = try await journal.read { try String.fetchOne($0, sql: "SELECT relative_path FROM recording") }
            #expect(path == "PendingDictationAudio/\(recording).haloaudio")
            var fields = textFields("Shivon peregrine")
            fields.cleanedText = "Siobhan peregrine"
            fields.replacements = [replacement]
            fields.speechMilliseconds = 950
            fields.wordCount = 2
            fields.cleanupModel = "rules"
            fields.cleanupMilliseconds = 4
            try await store.finishDictationJournal(id: session, text: fields)
            if settle { try await store.setDictationOutcome(id: session, .inserted, fieldGroupID: group) }
            return recording
        }

        private func verify(_ store: LocalStore, recording: String, pending: Int = 0) async throws {
            let row = try #require(try await store.dictation(id: id))
            #expect(row.id == id && row.recordingID == recording && row.createdAt == at)
            #expect(row.state == .done && row.outcome == .inserted && !row.recovered)
            #expect(row.mode == "pushToTalk" && row.language == "en" && row.bundleID == "com.apple.Notes")
            #expect(row.appName == "Notes" && row.engine == "parakeetUltra")
            #expect(row.rawText == "Shivon peregrine" && row.cleanedText == "Siobhan peregrine")
            #expect(row.decodeMilliseconds == 120 && row.audioMilliseconds == 2000)
            #expect(row.speechMilliseconds == 950 && row.wordCount == 2)
            #expect(row.cleanupModel == "rules" && row.cleanupMilliseconds == 4)
            #expect(row.replacements == [replacement])
            #expect(try await store.dictationSummary(id: id)?.fieldGroupID == group)
            #expect(try await store.readSamples(recordingID: recording) == sineSamples(32_000))
            #expect(try await store.search(.dictation, query: "peregrine") == [id])
            try await store.withDatabase { db throws -> Void in
                #expect(try Int.fetchOne(db, sql: "SELECT count(*) FROM dictation_publication") == 0)
                #expect(try Int.fetchOne(db, sql: "SELECT count(*) FROM recording") == 1)
                #expect(
                    try String.fetchOne(db, sql: "SELECT relative_path FROM recording")
                        == "Audio/\(recording).haloaudio")
            }
            let journal = try #require(await store.dictationJournalDatabase)
            try await journal.read { db throws -> Void in
                for table in ["dictation", "recording", "dictation_replacement"] {
                    let expected = table == "dictation" ? pending : 0
                    #expect(try Int.fetchOne(db, sql: "SELECT count(*) FROM \(table)") == expected)
                }
            }
        }

        @Test func deletionWaitsForRetirementAndOldJobCannotCrossReopen() async throws {
            let fixture = StoreFixture()
            defer { fixture.remove() }
            let store = fixture.store()
            _ = try await stage(store)
            let job = try #require(await store.historyPublication(id: id))
            await store.observePublication { if $0 == .afterCommit { throw StoreError.diskFull } }
            await #expect(throws: StoreError.diskFull) { try await job() }
            await #expect(throws: StoreError.diskFull) { try await store.deleteDictation(id: id) }
            #expect(try await store.historyDictation(id: id, verifyingRetryAudio: false) != nil)
            await store.observePublication(nil)
            try await store.deleteDictation(id: id)
            #expect(try await store.historyDictation(id: id, verifyingRetryAudio: false) == nil)
            await store.close()
            try await store.openJournalFixture()
            await #expect(throws: StoreError.notOpen) { try await job() }
            #expect(try await store.historyDictation(id: id, verifyingRetryAudio: false) == nil)
            await store.close()
        }

        enum Maintenance: CaseIterable, Sendable { case discard, deleteAll, trash, audioExpiry }

        @Test(arguments: Maintenance.allCases)
        func maintenanceReconcilesAfterTheAudioRename(action: Maintenance) async throws {
            let fixture = StoreFixture()
            defer { fixture.remove() }
            let store = fixture.store()
            let recording = try await stage(store)
            let journal = try #require(await store.dictationJournalDatabase)
            let wrapped = try await journal.read { db in
                try #require(try Data.fetchOne(db, sql: "SELECT wrapped_file_key FROM recording"))
            }
            let marker = Data("Siobhan peregrine".utf8)
            let before = try await journal.read { db in
                try Data.fetchAll(db, sql: "SELECT data FROM sqlite_dbpage WHERE schema = 'main'")
            }
            #expect(contains(wrapped, in: before) && contains(marker, in: before))
            await store.observePublication { if $0 == .afterRename { throw StoreError.diskFull } }
            await #expect(throws: StoreError.diskFull) { try await store.publishDictation(id: id) }
            await store.observePublication(nil)
            #expect(try await store.readSamples(recordingID: recording) == sineSamples(32_000))
            let live = UUID()
            try await beginJournal(store, id: live, at: at)
            try await appendInChunks(store, id: live, samples: sineSamples(16_000))
            let liveID = LocalStore.key(live)
            let livePath = try await journal.read { db in
                try #require(
                    try String.fetchOne(
                        db, sql: "SELECT relative_path FROM recording WHERE subject_id = ?",
                        arguments: [liveID]))
            }
            switch action {
            case .discard: try await store.discardDictation(id: session)
            case .deleteAll: #expect(try await store.deleteAllDictations() == [id])
            case .trash:
                #expect(try await store.trashAllDictations(at: at)?.count == 1)
                #expect(try await store.trashRows().map(\.id) == [id])
                try await store.emptyTrash()
            case .audioExpiry:
                try await store.applyDictationRetention(
                    keepSeconds: nil, audioSeconds: 0, untilTranscribed: false, at: at)
            }
            let files = FileManager.default
            for directory in ["PendingDictationAudio", "Audio"] {
                #expect(
                    !files.fileExists(atPath: fixture.root.appending(path: "\(directory)/\(recording).haloaudio").path))
            }
            #expect(files.fileExists(atPath: fixture.root.appending(path: livePath).path))
            #expect(try await store.historyDictation(id: liveID, verifyingRetryAudio: false) != nil)
            let sidePages = try await journal.read { db in
                try Data.fetchAll(db, sql: "SELECT data FROM sqlite_dbpage WHERE schema = 'main'")
            }
            #expect(!contains(wrapped, in: sidePages) && !contains(marker, in: sidePages))
            let primaryPages = try await decryptedPages(store)
            #expect(!contains(wrapped, in: primaryPages))
            #expect(contains(marker, in: primaryPages) == (action == .audioExpiry))
            let wal = URL(filePath: fixture.databaseURL.path + "-wal")
            #expect(((try? wal.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0) == 0)
            #expect(
                !files.fileExists(
                    atPath: fixture.root.appending(path: DictationJournalDatabase.filename + "-journal").path))
            try await store.discardDictation(id: live)
            await store.close()
            try await store.openJournalFixture()
            let retained = try await store.dictation(id: id)
            #expect((retained != nil) == (action == .audioExpiry))
            #expect(retained?.recordingID == nil)
            await store.close()
        }

        @Test func emptyTrashTruncatesTheWalForATextOnlyJournal() async throws {
            let fixture = StoreFixture()
            defer { fixture.remove() }
            let store = fixture.store()
            _ = try await stage(store, samples: 0)
            #expect(try await store.trashAllDictations(at: at)?.count == 1)
            try await store.emptyTrash()
            let wal = URL(filePath: fixture.databaseURL.path + "-wal")
            #expect(((try? wal.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0) == 0)
            #expect(!contains(Data("Siobhan peregrine".utf8), in: try await decryptedPages(store)))
            await store.close()
            try await store.openJournalFixture()
            #expect(try await store.search(.dictation, query: "peregrine").isEmpty)
            await store.close()
        }

        @Test func exportFencesSettledSessionsAndInvalidatesSubsequentPromotion() async throws {
            let fixture = StoreFixture()
            defer { fixture.remove() }
            let store = fixture.store()
            let recording = try await stage(store)
            let pending = UUID()
            try await beginJournal(store, id: pending)
            try await store.finishDictationJournal(id: pending, text: textFields("pending"))
            try await store.prepareVaultDictationExport()
            try await verify(store, recording: recording, pending: 1)
            let generation = try await store.vaultExportGeneration()
            #expect(try await store.vaultDictationExportExpiry(at: at) != nil)
            let page = try await store.vaultDictationExportPage(at: at)
            #expect(page.map(\.id) == [id] && page.first?.text == "Siobhan peregrine")
            try await store.setDictationOutcome(id: pending, .inserted)
            try await store.publishDictation(id: LocalStore.key(pending))
            await #expect(throws: VaultExportError.invalidated) {
                try await store.publishVaultExport(generation: generation) { Issue.record("Published stale bytes") }
            }
            let thread = AskThread.start(text: "what did I say", lookIn: askScope(), at: at)
            let version = try #require(thread.selectedPath().first)
            try await store.createConversation(id: thread.id, firstVersion: version, attachments: [], at: at)
            let reply = try await store.beginReply(versionID: version.id, at: at)
            let source = AskSourceRecord(number: 1, kind: "dictation", itemID: id, excerpt: page.first?.text)
            try await store.finishReply(
                id: reply, state: .done, text: "[1]", modelID: nil, durationMs: 1,
                sources: [source], at: at)
            let details = try await store.replyDetails(conversationID: thread.id)
            #expect(details[version.id]?.sources.first?.excerpt == "Siobhan peregrine")
            await store.close()
        }

        @Test func applicationStoresCreateAndLeaseTheJournalWithoutAFixtureFlag() async throws {
            let fixture = StoreFixture()
            defer { fixture.remove() }
            let store = LocalStore(root: fixture.root, keys: fixture.keys, independentDictationJournal: true)
            let second = fixture.store()
            try await store.open()
            let journal = try #require(await store.dictationJournalDatabase)
            #expect(await store.holdsWriterLease)
            let audio = sineSamples(16_000)
            try await beginJournal(store, id: session)
            try await appendInChunks(store, id: session, samples: audio)
            await #expect(throws: POSIXError(.EWOULDBLOCK)) { try await second.open() }
            try await store.finishDictationJournal(id: session, text: textFields("ordinary journal"))
            try await store.setDictationOutcome(id: session, .inserted)
            let recording = try await journal.read { db in
                try #require(try String.fetchOne(db, sql: "SELECT id FROM recording"))
            }
            #expect(try await store.dictation(id: id) == nil)
            #expect(
                try await store.historyDictation(id: id, verifyingRetryAudio: false)?.cleanedText == "ordinary journal")
            await store.close()

            try await second.open()
            #expect(await second.holdsWriterLease)
            #expect(try await second.search(.dictation, query: "ordinary") == [id])
            #expect(try await second.readSamples(recordingID: recording) == audio)
            await second.close()
        }

        @Test(arguments: [false, true])
        func interruptedFirstJournalCreationKeepsTheLibraryRecoverable(upgrading: Bool) async throws {
            let fixture = StoreFixture()
            defer { fixture.remove() }
            let kept: String?
            if upgrading {
                let prior = fixture.store()
                try await prior.open()
                kept = try await prior.insertDictation(
                    rawText: "before upgrade", cleanedText: nil, bundleID: nil, createdAt: at)
                await prior.close()
            } else {
                kept = nil
            }

            let store = LocalStore(root: fixture.root, keys: fixture.keys, independentDictationJournal: true)
            let name = DictationJournalDatabase.filename
            let final = fixture.root.appending(path: name)
            await store.observeDictationJournalBootstrap { candidate in
                #expect(!FileManager.default.fileExists(atPath: final.path))
                #expect(
                    candidate.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent == "Exports.tmp"
                )
                #expect(try Data(contentsOf: candidate).count > 0)
                throw StoreError.diskFull
            }
            await #expect(throws: StoreError.diskFull) { try await store.open() }
            #expect(!FileManager.default.fileExists(atPath: final.path))

            let partial = fixture.root.appending(
                path: "Exports.tmp/journal-bootstrap-abandoned", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: partial, withIntermediateDirectories: false)
            try Data().write(to: partial.appending(path: name))
            await store.observeDictationJournalBootstrap(nil)
            try await store.open()
            let journal = try #require(await store.dictationJournalDatabase)
            #expect(try await journal.read { try Int.fetchOne($0, sql: "PRAGMA user_version") } == 2)
            #expect(try await store.vaultRecoveryStatus() == .unconfirmedWithPendingKey)
            if let kept { #expect(try await store.dictationRawText(id: kept) == "before upgrade") }
            #expect(FileManager.default.fileExists(atPath: final.path))
            #expect(!FileManager.default.fileExists(atPath: partial.path))
            await store.close()
        }

        @Test func aRecoveryKeyRestoresPendingAudioWithAnEmptyKeychain() async throws {
            let fixture = StoreFixture()
            defer { fixture.remove() }
            let store = fixture.store()
            let recording = try await stage(store)
            let secret = try #require(await fixture.keys.recoverySecret())
            let copied = fixture.support.appending(path: "copied")
            await store.close()
            try FileManager.default.copyItem(at: fixture.root, to: copied)
            let keys = MemoryKeyStore()
            let restored = LocalStore(root: copied, keys: keys)
            await #expect(throws: StoreError.recoveryRequired) { try await restored.open() }
            try await restored.unlock(secret: secret)
            #expect(try await restored.vaultRecoveryStatus() == .confirmed)
            try await verify(restored, recording: recording)
            await restored.close()
            try await restored.open()
            try await verify(restored, recording: recording)
            await restored.close()
            let source = fixture.root.appending(path: "PendingDictationAudio/\(recording).haloaudio")
            #expect(FileManager.default.fileExists(atPath: source.path))
        }

        enum BackupPhase: CaseIterable, Sendable { case pending, interruptedRestore, publishedPath }

        @Test(arguments: BackupPhase.allCases)
        func aBackupWithoutAudioRestoresThePendingTranscript(phase: BackupPhase) async throws {
            let fixture = StoreFixture()
            defer { fixture.remove() }
            let store = fixture.store()
            let recording = try await stage(store)
            if phase == .publishedPath {
                await store.observePublication { if $0 == .afterPathCommit { throw StoreError.diskFull } }
                await #expect(throws: StoreError.diskFull) { try await store.publishDictation(id: id) }
            }
            let interrupted = UUID()
            try await beginJournal(store, id: interrupted)
            try await appendInChunks(store, id: interrupted, samples: sineSamples(16_000))
            let secret = try #require(await fixture.keys.recoverySecret())
            let copied = fixture.support.appending(path: "copied")
            await store.close()
            let files = FileManager.default
            try files.copyItem(at: fixture.root, to: copied)
            for directory in ["Audio", "Staging", "PendingDictationAudio"] {
                try files.removeItem(at: copied.appending(path: directory))
            }
            let keys = MemoryKeyStore()
            let restored = LocalStore(root: copied, keys: keys)
            await #expect(throws: StoreError.recoveryRequired) { try await restored.open() }
            if phase == .interruptedRestore {
                await restored.observePublication { if $0 == .afterRetirement { throw StoreError.diskFull } }
                await #expect(throws: StoreError.diskFull) { try await restored.unlock(secret: secret) }
                #expect(!files.fileExists(atPath: copied.appending(path: "PendingDictationAudio").path))
                await restored.observePublication(nil)
                try await restored.open()
                try await restored.confirmVaultRecovery(key: RecoverySecret.text(from: secret))
            } else {
                try await restored.unlock(secret: secret)
            }
            #expect(try await restored.vaultRecoveryStatus() == .confirmed)
            for reopen in [false, true] {
                if reopen { try await restored.open() }
                let row = try #require(try await restored.dictation(id: id))
                #expect(row.createdAt == at && row.cleanedText == "Siobhan peregrine" && row.outcome == .inserted)
                #expect(row.recordingID == nil && row.replacements == [replacement])
                #expect(try await restored.dictationSummary(id: id)?.fieldGroupID == group)
                #expect(try await restored.search(.dictation, query: "peregrine") == [id])
                #expect(try await restored.dictation(id: LocalStore.key(interrupted)) == nil)
                try await restored.withDatabase { db throws -> Void in
                    #expect(try Int.fetchOne(db, sql: "SELECT count(*) FROM dictation_publication") == 0)
                    #expect(try Int.fetchOne(db, sql: "SELECT count(*) FROM recording") == 0)
                }
                await restored.close()
            }
            let directory = phase == .publishedPath ? "Audio" : "PendingDictationAudio"
            let source = fixture.root.appending(path: "\(directory)/\(recording).haloaudio")
            #expect(files.fileExists(atPath: source.path))
        }

        @Test func aMissingFileInAnIncludedAudioDirectoryRequiresACompleteCopy() async throws {
            let fixture = StoreFixture()
            defer { fixture.remove() }
            let store = fixture.store()
            let recording = try await stage(store)
            let secret = try #require(await fixture.keys.recoverySecret())
            let copied = fixture.support.appending(path: "copied")
            await store.close()
            let files = FileManager.default
            try files.copyItem(at: fixture.root, to: copied)
            let path = "PendingDictationAudio/\(recording).haloaudio"
            let missing = copied.appending(path: path)
            try files.removeItem(at: missing)
            let restored = LocalStore(root: copied, keys: MemoryKeyStore())
            await #expect(throws: StoreError.invalidAudio) { try await restored.unlock(secret: secret) }
            try files.copyItem(at: fixture.root.appending(path: path), to: missing)
            try await restored.unlock(secret: secret)
            try await verify(restored, recording: recording)
            await restored.close()
        }

        enum AudioFault: CaseIterable, Sendable { case missing, damaged }

        @Test(arguments: AudioFault.allCases)
        func oneBrokenAudioFileNeverKeepsTheLibraryClosed(fault: AudioFault) async throws {
            let fixture = StoreFixture()
            defer { fixture.remove() }
            let store = fixture.store()
            let recording = try await stage(store)
            let other = UUID()
            try await beginJournal(store, id: other)
            try await appendInChunks(store, id: other, samples: sineSamples(16_000))
            try await store.finishDictationJournal(id: other, text: textFields("Harbor"))
            try await store.setDictationOutcome(id: other, .inserted, fieldGroupID: group)
            await store.close()
            let files = FileManager.default
            let file = fixture.root.appending(path: "PendingDictationAudio/\(recording).haloaudio")
            let saved = fixture.support.appending(path: "saved")
            try files.moveItem(at: file, to: saved)
            if fault == .damaged {
                #expect(files.createFile(atPath: file.path, contents: Data(), attributes: [.posixPermissions: 0o600]))
            }

            for _ in 0..<2 {
                try await store.openJournalFixture()
                let row = try #require(try await store.dictation(id: id))
                #expect(row.state == .done && row.cleanedText == "Siobhan peregrine")
                #expect(try await store.search(.dictation, query: "peregrine") == [id])
                let kept = try #require(try await store.dictation(id: LocalStore.key(other))?.recordingID)
                #expect(try await store.readSamples(recordingID: kept) == sineSamples(16_000))
                await #expect(throws: (any Error).self) { try await store.readSamples(recordingID: recording) }
                try await store.runRetention(at: at)
                await store.close()
            }

            // The file came back: the next open finishes the move.
            try? files.removeItem(at: file)
            try files.moveItem(at: saved, to: file)
            try await store.openJournalFixture()
            #expect(try await store.readSamples(recordingID: recording) == sineSamples(32_000))
            try await store.withDatabase { db throws -> Void in
                #expect(try Int.fetchOne(db, sql: "SELECT count(*) FROM dictation_publication") == 0)
            }
            await store.close()
        }

        @Test func aDictationWithMissingAudioCanStillBeDeleted() async throws {
            let fixture = StoreFixture()
            defer { fixture.remove() }
            let store = fixture.store()
            let recording = try await stage(store)
            try FileManager.default.removeItem(
                at: fixture.root.appending(path: "PendingDictationAudio/\(recording).haloaudio"))
            try await store.deleteDictation(id: id)
            #expect(try await store.dictation(id: id) == nil)
            await store.close()
            try await store.openJournalFixture()
            #expect(try await store.dictation(id: id) == nil)
            try await store.withDatabase { db throws -> Void in
                #expect(try Int.fetchOne(db, sql: "SELECT count(*) FROM dictation_publication") == 0)
                #expect(try Int.fetchOne(db, sql: "SELECT count(*) FROM recording") == 0)
            }
            await store.close()
        }

        enum RecoveryFault: CaseIterable, Sendable {
            case wrongSecret, wrongAudioKey, wrongJournalKey, plaintext, missing
        }

        @Test(arguments: RecoveryFault.allCases)
        func unverifiedPendingCopiesLeaveTheKeychainAndAudioIntact(fault: RecoveryFault) async throws {
            let fixture = StoreFixture()
            defer { fixture.remove() }
            let store = fixture.store()
            let recording = try await stage(store)
            let databaseKey = try #require(await fixture.keys.databaseKey())
            let secret = try #require(await fixture.keys.recoverySecret())
            let copied = fixture.support.appending(path: "copied")
            await store.close()
            let files = FileManager.default
            try files.copyItem(at: fixture.root, to: copied)
            let journal = copied.appending(path: DictationJournalDatabase.filename)
            let alternate = Data(repeating: 8, count: 32)
            let expected: StoreError
            switch fault {
            case .wrongSecret:
                expected = .wrongRecoverySecret
            case .wrongAudioKey:
                let envelope = try RecoverySecret.seal(databaseKey: databaseKey, audioKey: alternate, secret: secret)
                try envelope.write(to: copied.appending(path: "recovery.bin"))
                expected = .wrongKey
            case .wrongJournalKey:
                let impostor = fixture.support.appending(path: "impostor")
                try files.createDirectory(at: impostor, withIntermediateDirectories: false)
                try DictationJournalDatabase(root: impostor, databaseKey: alternate).close()
                try files.removeItem(at: journal)
                try files.moveItem(at: impostor.appending(path: DictationJournalDatabase.filename), to: journal)
                expected = .wrongKey
            case .plaintext:
                try Data("SQLite format 3\0".utf8).write(to: journal)
                expected = .plaintextDatabase
            case .missing:
                try files.removeItem(at: journal)
                expected = .invalidJournal
            }
            let pending = copied.appending(path: "PendingDictationAudio/\(recording).haloaudio")
            let audioBefore = try Data(contentsOf: pending)
            let journalBefore = files.fileExists(atPath: journal.path) ? try Data(contentsOf: journal) : nil
            let keys = MemoryKeyStore()
            let restored = LocalStore(root: copied, keys: keys)
            let supplied = fault == .wrongSecret ? Data(repeating: 9, count: secret.count) : secret
            await #expect(throws: expected) { try await restored.unlock(secret: supplied) }
            #expect(await keys.databaseKey() == nil)
            #expect(await keys.audioKey() == nil)
            #expect(try Data(contentsOf: pending) == audioBefore)
            let journalAfter = files.fileExists(atPath: journal.path) ? try Data(contentsOf: journal) : nil
            #expect(journalAfter == journalBefore)
        }

        @Test func relocationRefusesAnActualPendingSessionWithoutChangingIt() async throws {
            let fixture = StoreFixture(bundleIdentifier: "io.github.camkeith.halo")
            defer { fixture.remove() }
            let store = fixture.store()
            let recording = try await stage(store)
            await store.close()
            let journal = fixture.root.appending(path: DictationJournalDatabase.filename)
            let pending = fixture.root.appending(path: "PendingDictationAudio/\(recording).haloaudio")
            let sideBefore = try Data(contentsOf: journal)
            let audioBefore = try Data(contentsOf: pending)
            #expect(throws: StoreError.invalidPath) { try ShippingRelocationSource.open(in: fixture.support) }
            #expect(try Data(contentsOf: journal) == sideBefore)
            #expect(try Data(contentsOf: pending) == audioBefore)
            try await store.open()
            try await verify(store, recording: recording)
            await store.close()
        }

        @Test func retryAndDiscardPublishedSession() async throws {
            let fixture = StoreFixture()
            defer { fixture.remove() }
            let store = fixture.store()
            let recording = try await stage(store)
            try await store.publishDictation(id: id)
            try await store.publishDictation(id: id)
            try await verify(store, recording: recording)
            await #expect(throws: StoreError.invalidJournal) { try await beginJournal(store, id: session) }
            for _ in 0..<2 {
                await store.close()
                try await store.openJournalFixture()
                try await verify(store, recording: recording)
            }
            try await store.discardDictation(id: session)
            await store.close()
            try await store.openJournalFixture()
            #expect(try await store.dictation(id: id) == nil)
            #expect(try await store.search(.dictation, query: "peregrine").isEmpty)
            await store.close()
        }

        @Test(arguments: [true, false])
        func orphanReceiptNeverRepublishes(matching: Bool) async throws {
            let fixture = StoreFixture()
            defer { fixture.remove() }
            let store = fixture.store()
            let recording = try await stage(store)
            try await store.withWrite { db in
                try db.execute(
                    sql: "INSERT INTO dictation_publication VALUES (?, ?)",
                    arguments: [id, matching ? recording : LocalStore.newID()])
            }
            await store.close()
            for _ in 0..<2 {
                if matching {
                    try await store.openJournalFixture()
                    #expect(try await store.dictation(id: id) == nil)
                    #expect(try await store.search(.dictation, query: "peregrine").isEmpty)
                    await store.close()
                } else {
                    await #expect(throws: StoreError.invalidJournal) { try await store.openJournalFixture() }
                    #expect(
                        FileManager.default.fileExists(
                            atPath: fixture.root.appending(path: "PendingDictationAudio/\(recording).haloaudio").path))
                }
            }
        }

        @Test func finishedBeforeOutcomeAndWithoutAudio() async throws {
            let fixture = StoreFixture()
            defer { fixture.remove() }
            let store = fixture.store()
            _ = try await stage(store, samples: 0, settle: false)
            try await store.publishDictation(id: id)
            #expect(try await store.dictation(id: id) == nil)
            await store.close()
            try await store.openJournalFixture()
            let row = try #require(try await store.dictation(id: id))
            #expect(row.outcome == nil && row.recordingID == nil && row.cleanedText == "Siobhan peregrine")
            await store.close()
        }

        @Test func upgradesTextOnlyJournalAndRetriesReceipt() async throws {
            let fixture = StoreFixture()
            defer { fixture.remove() }
            let store = fixture.store()
            _ = try await stage(store, samples: 0)
            let journal = try #require(await store.dictationJournalDatabase)
            try await journal.write { db in
                try db.execute(
                    sql: """
                        DROP TRIGGER journal_recording_identity;
                        ALTER TABLE dictation DROP COLUMN original_recording_id;
                        PRAGMA user_version = 1;
                        """)
            }
            await store.close()
            await store.observePublication { if $0 == .afterCommit { throw StoreError.diskFull } }
            await #expect(throws: StoreError.diskFull) { try await store.openJournalFixture() }
            await store.observePublication(nil)
            for _ in 0..<2 {
                try await store.openJournalFixture()
                let row = try #require(try await store.dictation(id: id))
                #expect(row.recordingID == nil && row.outcome == .inserted && row.replacements == [replacement])
                #expect(try await store.search(.dictation, query: "peregrine") == [id])
                await store.close()
            }
        }

        enum Tail: CaseIterable, Sendable { case unwritten, torn, corrupt }

        @Test(arguments: Tail.allCases)
        func interruptedAudio(tail: Tail) async throws {
            let fixture = StoreFixture()
            defer { fixture.remove() }
            let store = fixture.store()
            try await store.openJournalFixture()
            try await beginJournal(store, id: session)
            let journal = try #require(await store.dictationJournalDatabase)
            let recording = try await journal.read {
                try #require(try String.fetchOne($0, sql: "SELECT id FROM recording"))
            }
            let samples = sineSamples(tail == .unwritten ? 300 : 48_000)
            try await appendInChunks(store, id: session, samples: samples)
            await store.close()
            let staging = fixture.root.appending(path: "PendingDictationAudio/\(recording).haloaudio")
            let end = AudioFile.headerLength + AudioFile.frameLength(samples: AudioFile.samplesPerFrame)
            switch tail {
            case .unwritten: break
            case .torn: try truncateFile(staging, to: end + 300)
            case .corrupt: try flipByte(staging, at: end + 62)
            }
            for _ in 0..<2 {
                try await store.openJournalFixture()
                let row = try await store.dictation(id: id)
                switch tail {
                case .unwritten: #expect(row == nil)
                case .torn:
                    #expect(row?.recovered == true && row?.state == .untranscribed)
                    #expect(try await store.readSamples(recordingID: recording) == Array(samples.prefix(16_000)))
                case .corrupt: #expect(row?.audioUnreadable == true)
                }
                await store.close()
            }
        }

        @Test(arguments: LocalStore.PublicationStep.allCases)
        func retryInterruptedTransfer(step: LocalStore.PublicationStep) async throws {
            let fixture = StoreFixture()
            defer { fixture.remove() }
            let store = fixture.store()
            let recording = try await stage(store)
            try await store.setDictationOutcome(id: session, .inserted, fieldGroupID: group)
            await #expect(throws: StoreError.invalidJournal) {
                try await store.setDictationOutcome(id: session, .inserted, fieldGroupID: UUID())
            }
            await store.observePublication { if $0 == step { throw StoreError.diskFull } }
            await #expect(throws: StoreError.diskFull) { try await store.publishDictation(id: id) }
            await #expect(throws: StoreError.invalidJournal) {
                try await store.setDictationOutcome(id: session, .insertedUnverified)
            }
            await #expect(throws: StoreError.invalidJournal) { try await beginJournal(store, id: session) }
            await store.observePublication(nil)
            try await store.publishDictation(id: id)
            try await verify(store, recording: recording)
            await store.close()
        }

        @Test(arguments: [true, false])
        func discardDuringCommit(failing: Bool) async throws {
            let fixture = StoreFixture()
            defer { fixture.remove() }
            let store = fixture.store()
            let recording = try await stage(store)
            let started = AsyncStream<Void>.makeStream()
            let resume = DispatchSemaphore(value: 0)
            defer { resume.signal() }
            await store.observePublication { step in
                guard step == .beforeCommit else { return }
                started.continuation.yield()
                guard resume.wait(timeout: .now() + waitLimit(.seconds(8)) / .seconds(1)) == .success else {
                    throw StoreError.invalidJournal
                }
                if failing { throw StoreError.diskFull }
            }
            let promotion = Task {
                defer { started.continuation.finish() }
                try await store.publishDictation(id: id)
            }
            var events = started.stream.makeAsyncIterator()
            try #require(await events.next() != nil)
            let discard = Task { try await store.discardDictation(id: session) }
            let deadline = ContinuousClock.now + waitLimit(.seconds(3))
            while !(await store.hasQueuedStoreOperation("discardPublished")), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(1))
            }
            try #require(await store.hasQueuedStoreOperation("discardPublished"))
            let other = UUID()
            try await beginJournal(store, id: other)
            try await store.discardDictation(id: other)
            resume.signal()
            if failing {
                await #expect(throws: StoreError.diskFull) { try await promotion.value }
            } else {
                try await promotion.value
            }
            try await discard.value
            let path = fixture.root.appending(path: "Audio/\(recording).haloaudio")
            #expect(!FileManager.default.fileExists(atPath: path.path))
            await store.observePublication(nil)
            await store.close()
            try await store.openJournalFixture()
            #expect(try await store.dictation(id: id) == nil)
            #expect(try await store.search(.dictation, query: "peregrine").isEmpty)
            await store.close()
        }

        @Test func handoffRequiresOneValidCopy() async throws {
            let fixture = StoreFixture()
            defer { fixture.remove() }
            let store = fixture.store()
            let recording = try await stage(store)
            let source = fixture.root.appending(path: "PendingDictationAudio/\(recording).haloaudio")
            let destination = fixture.root.appending(path: "Audio/\(recording).haloaudio")
            let saved = fixture.root.appending(path: "saved")
            let files = FileManager.default
            try files.copyItem(at: source, to: destination)
            await #expect(throws: StoreError.invalidJournal) { try await store.publishDictation(id: id) }
            #expect(try Data(contentsOf: source) == Data(contentsOf: destination))
            try files.removeItem(at: destination)
            try files.moveItem(at: source, to: saved)
            await #expect(throws: StoreError.invalidAudio) { try await store.publishDictation(id: id) }
            try files.createSymbolicLink(at: destination, withDestinationURL: saved)
            await #expect(throws: StoreError.invalidPath) { try await store.publishDictation(id: id) }
            try files.removeItem(at: destination)
            try files.moveItem(at: saved, to: source)
            try await store.publishDictation(id: id)
            try await verify(store, recording: recording)
            await store.close()
        }

        private struct Child: Codable {
            let root: URL
            let database: Data
            let audio: Data
            let step: LocalStore.PublicationStep
            let pid: pid_t
        }

        @Test(.enabled(if: ProcessInfo.processInfo.arguments.contains("--test-bundle-path"), "Requires SwiftPM child"))
        func publicationSurvivesProcessDeath() async throws {
            if ProcessInfo.processInfo.environment["HALO_PUBLICATION_CHILD"] == "1" {
                let input = try JSONDecoder().decode(Child.self, from: FileHandle.standardInput.readDataToEndOfFile())
                try #require(input.pid == getpid())
                let keys = MemoryKeyStore()
                try await keys.installRecoveredKeys(database: input.database, audio: input.audio)
                let store = LocalStore(root: input.root, keys: keys)
                await store.observePublication { step in
                    guard step == input.step else { return }
                    kill(getpid(), SIGKILL)
                    // The signal can land on another thread, and this one would run on into the next step.
                    while true { pause() }
                }
                try await store.openJournalFixture()
                Issue.record("Did not reach publication boundary")
                return
            }
            let arguments = ProcessInfo.processInfo.arguments
            let index = try #require(arguments.firstIndex(of: "--test-bundle-path"))
            let bundle = arguments[index + 1]
            for step in LocalStore.PublicationStep.allCases {
                let fixture = StoreFixture()
                defer { fixture.remove() }
                let store = fixture.store()
                let recording = try await stage(store)
                await store.close()
                let keys = await fixture.keys.libraryKeys()
                let child = Process()
                child.executableURL = URL(filePath: arguments[0])
                child.arguments = [
                    "--test-bundle-path", bundle, "--filter", "publicationSurvivesProcessDeath", bundle,
                    "--testing-library", "swift-testing",
                ]
                var environment = ProcessInfo.processInfo.environment
                environment["HALO_PUBLICATION_CHILD"] = "1"
                child.environment = environment
                let pipe = Pipe()
                child.standardInput = pipe
                try child.run()
                let input = Child(
                    root: fixture.root, database: try #require(keys.database), audio: try #require(keys.audio),
                    step: step, pid: child.processIdentifier)
                try pipe.fileHandleForWriting.write(contentsOf: JSONEncoder().encode(input))
                try pipe.fileHandleForWriting.close()
                child.waitUntilExit()
                try #require(child.terminationReason == .uncaughtSignal && child.terminationStatus == SIGKILL)
                let moved = [.afterRename, .afterPathCommit, .afterReceipt].contains(step)
                for folder in ["PendingDictationAudio", "Audio", "Staging"] {
                    let path = fixture.root.appending(path: "\(folder)/\(recording).haloaudio")
                    let expected = folder == (moved ? "Audio" : "PendingDictationAudio")
                    #expect(FileManager.default.fileExists(atPath: path.path) == expected)
                }
                for _ in 0..<2 {
                    try await store.openJournalFixture()
                    try await verify(store, recording: recording)
                    await store.close()
                }
            }
        }
    }
#endif
