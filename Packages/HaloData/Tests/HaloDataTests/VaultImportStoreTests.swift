import Foundation
import GRDB
import Synchronization
import Testing

@testable import HaloData

@Suite struct VaultImportStoreTests {
    private func entry(
        _ id: String, source: String = "batch", title: String? = nil, body: String = "",
        folders: [String] = [], clipping: Bool = false, trustedText: Bool = false,
        occurrences: [VaultImportNote.Occurrence] = []
    ) -> VaultImportNote {
        VaultImportNote(
            sourceID: source, entryID: "entry-\(id)", noteID: id, title: title ?? id, body: body,
            folders: folders, clipping: clipping, trustedText: trustedText, occurrences: occurrences)
    }

    @Test func unverifiedRecoveryRejectsImportWritesBeforeCreatingFiles() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = LocalStore(root: fixture.root, keys: fixture.keys, requiresNotesRecovery: true)
        try await store.open()
        await store.setNoteIndexer(FakeNoteIndexer())
        let time = Date()
        let note = entry("map", body: "Imported fixture")
        let bytes = Data([0, 0xFF, 13, 10])
        let attachment = VaultImportAttachment(
            id: UUID(), name: "Map.pdf", contentType: "application/pdf", bytes: Data("%PDF-1.7".utf8))
        let asset = VaultSourceAsset(
            id: UUID(), sourceID: "batch", entryID: "board", originalRelativeName: "Board.canvas", kind: .canvas)
        let staging = await store.stagingURL
        let attachments = await store.attachmentsURL
        let requireNoStaging: @Sendable () async throws -> Void = {
            try #require(try FileManager.default.contentsOfDirectory(atPath: staging.path).isEmpty)
        }

        await #expect(throws: StoreError.recoveryRequired) {
            try await store.beginVaultImport(sourceID: "batch", at: time)
        }
        await #expect(throws: StoreError.recoveryRequired) {
            try await store.importVaultNote(note, attachments: [attachment], at: time, waitForWork: requireNoStaging)
        }
        await #expect(throws: StoreError.recoveryRequired) {
            try await store.importVaultSourceAsset(asset, bytes: bytes, waitForWork: requireNoStaging)
        }
        #expect(try await store.vaultImportStatuses().isEmpty)
        #expect(try await store.noteBody(id: note.noteID) == nil)
        #expect(try await store.vaultSourceAssetBytes(id: asset.id) == nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: staging.path).isEmpty)
        if FileManager.default.fileExists(atPath: attachments.path) {
            #expect(try FileManager.default.contentsOfDirectory(atPath: attachments.path).isEmpty)
        }

        let key = try #require(try await store.pendingVaultRecoveryKey())
        try await store.confirmVaultRecovery(key: key)
        try await store.beginVaultImport(sourceID: "batch", at: time)
        try await store.importVaultNote(note, attachments: [attachment], at: time)
        try await store.importVaultSourceAsset(asset, bytes: bytes)
        try await store.finishVaultImport(sourceID: "batch")
        #expect(try await store.noteBody(id: note.noteID) == note.body)
        #expect(try await store.attachmentData(name: attachment.name)?.data == attachment.bytes)
        #expect(try await store.vaultSourceAssetBytes(id: asset.id) == bytes)
        await store.close()
    }

    @Test func removedSourceCannotBeRecreatedByNextEntryOrRetry() async throws {
        try await withIndexedStore { store, _ in
            try await store.beginVaultImport(sourceID: "batch", at: Date())
            let first = entry("first")
            try await store.importVaultNote(first, at: Date())
            try await store.withWrite { db in
                try db.execute(sql: "DELETE FROM source WHERE id = 'batch'")
            }
            for note in [entry("next"), first] {
                await #expect(throws: StoreError.conflict) {
                    try await store.importVaultNote(note, at: Date())
                }
            }
            await #expect(throws: StoreError.conflict) { try await store.finishVaultImport(sourceID: "batch") }
            #expect(try await store.vaultImportStatuses().isEmpty)
            #expect(try await store.noteVersionID(id: "next") == nil)
        }
    }

    @Test func finishedSourceReportsOnlyCommittedMembersAndRefusesWrites() async throws {
        try await withIndexedStore { store, _ in
            try await store.beginVaultImport(sourceID: "batch", at: Date())
            let note = entry("first")
            try await store.importVaultNote(note, at: Date())
            try await store.importVaultNote(note, at: Date())
            try await store.withWrite { db in
                try db.execute(
                    sql: "INSERT INTO source_asset VALUES ('a','batch','asset','board.base','base',1,'sha',X'02')")
            }
            try await store.finishVaultImport(sourceID: "batch")
            for next in [note, entry("next")] {
                await #expect(throws: StoreError.conflict) {
                    try await store.importVaultNote(next, at: Date())
                }
            }
            #expect(
                try await store.vaultImportStatuses() == [
                    VaultImportStatus(sourceID: "batch", complete: true, noteCount: 1, assetCount: 1)
                ])
        }
    }

    @Test func retryPreservesVersionFolderAndForeignOrigin() async throws {
        try await withIndexedStore { store, indexer in
            try await store.beginVaultImport(sourceID: "batch", at: Date())
            _ = try await store.createFolder(name: "Inbox", parentID: nil, at: Date())
            let note = entry("a", body: "🌲 Redwoods", folders: ["inbox", "Trees"], clipping: true)
            try await store.importVaultNote(note, at: Date())
            let version = try #require(try await store.noteVersionID(id: "a"))
            try await store.importVaultNote(note, at: Date())
            try await store.importVaultNote(entry("b", folders: ["Inbox", "trees"]), at: Date())
            #expect(try await store.noteVersionID(id: "a") == version)
            let folders = try await store.folders()
            #expect(folders.count == 2)
            let parent = try #require(folders.first { $0.name == "Inbox" })
            #expect(folders.first { $0.parentID == parent.id }?.noteCount == 2)
            #expect(try await store.search(.note, query: "Redwoods") == ["a"])
            #expect(try await store.noteTaintRuns(id: "a") == [TaintRun(start: 0, end: 11, label: .thirdParty)])
            let provenance = try await store.withDatabase { db in
                try Data.fetchOne(
                    db,
                    sql: """
                        SELECT v.provenance FROM source_version v JOIN source_item i ON i.note_id = v.note_id
                        WHERE i.clipping = 1 AND v.version_id = ?
                        """, arguments: [version])
            }
            #expect(provenance == Data(TaintLabel.thirdParty.rawValue.utf8))
            #expect(!indexer.calls.contains { $0.insideWrite })
        }
    }

    @Test func trustAppliesToEligibleTextAndClippingOriginSurvivesAnEdit() async throws {
        try await withIndexedStore { store, _ in
            let time = Date()
            try await store.beginVaultImport(sourceID: "batch", at: time)
            try await store.importVaultNote(entry("owned", body: "My text", trustedText: true), at: time)
            try await store.importVaultNote(entry("untrusted", body: "Foreign"), at: time)
            let source = "---\nsource: https://example.com\n---\n"
            let pasted = "Imported excerpt."
            try await store.importVaultNote(
                entry("clip", body: source + pasted, clipping: true, trustedText: true), at: time)
            let initialVersion = try #require(try await store.noteVersionID(id: "clip"))
            let initialTaint = try await store.noteTaintRuns(id: "clip")
            #expect(try await store.noteTaintRuns(id: "owned").isEmpty)
            #expect(
                try await store.noteTaintRuns(id: "untrusted") == [
                    .init(start: 0, end: 7, label: .thirdParty)
                ])
            #expect(initialTaint == [.init(start: 0, end: (source + pasted).utf16.count, label: .thirdParty)])

            let edited = pasted + "\nMy comment."
            _ = try await store.commitNote(
                id: "clip", title: "clip", body: edited, author: .owner,
                runs: [.init(start: 0, end: pasted.utf16.count, label: .thirdParty)], at: time)
            await #expect(throws: StoreError.invalidJournal) {
                try await store.markNoteAsOwn(id: "clip", start: 0, end: pasted.utf16.count, at: time)
            }
            let labels = try TaintRuns.labels(for: edited, runs: await store.noteTaintRuns(id: "clip"))
            #expect(labels.prefix(pasted.utf16.count).allSatisfy { $0 == .thirdParty })
            #expect(labels.last == .firstParty)
            let restored = try await store.restoreNoteVersion(id: "clip", versionID: initialVersion, at: time)
            #expect(try await store.noteTaintRuns(id: "clip") == initialTaint)
            _ = try await store.undoChangeSet(id: restored, at: time)
            #expect(try await store.noteBody(id: "clip") == edited)
            // The clipping stays third-party after the Undo and a reindex, without its `source:` property.
            try await store.reindexNote(id: "clip")
            let settled = try TaintRuns.labels(for: edited, runs: await store.noteTaintRuns(id: "clip"))
            #expect(settled == labels)
            await #expect(throws: StoreError.invalidJournal) {
                try await store.markNoteAsOwn(id: "clip", start: 0, end: pasted.utf16.count, at: time)
            }
        }
    }

    @Test func cancelledEntryLeavesNoMembershipAndCanRetry() async throws {
        try await withIndexedStore { store, _ in
            try await store.beginVaultImport(sourceID: "batch", at: Date())
            let note = entry("cancelled", body: "retry")
            let task = Task {
                withUnsafeCurrentTask { $0?.cancel() }
                try await store.importVaultNote(note, at: Date())
            }
            await #expect(throws: CancellationError.self) { try await task.value }
            #expect(try await store.noteVersionID(id: note.noteID) == nil)
            try await store.importVaultNote(note, at: Date())
            #expect(try await store.noteBody(id: note.noteID) == "retry")
        }
    }

    @Test func importPreparationLetsTheJournalWriteAndRejectsAChangedLinkVersion() async throws {
        try await withIndexedStore { store, indexer in
            let time = Date()
            try await store.beginVaultImport(sourceID: "batch", at: time)
            let origin = entry(
                "origin", body: "[[Target]]",
                occurrences: [.init(targetRange: NSRange(location: 2, length: 6), targetNoteID: "target")])
            try await store.importVaultNote(origin, at: time)
            let target = entry("target", title: "Target")
            let pause = PausedVaultNoteIndex(indexer: indexer, body: origin.body)
            await store.setNoteIndexer(pause)
            let importing = Task {
                defer { pause.started.continuation.finish() }
                try await store.importVaultNote(target, at: time)
            }
            defer { pause.resume.signal() }
            var events = pause.started.stream.makeAsyncIterator()
            try #require(await events.next() != nil)

            let dictation = UUID()
            try await store.beginDictationJournal(
                id: dictation, createdAt: time, language: nil, mode: nil, appName: nil,
                bundleID: nil, expiresAt: nil, audioExpiresAt: nil)
            #expect(!pause.timedOut.withLock { $0 })
            _ = try await store.commitNote(
                id: origin.noteID, title: origin.title, body: "Updated",
                author: .owner, at: time.addingTimeInterval(1))

            pause.resume.signal()
            await #expect(throws: StoreError.conflict) { try await importing.value }
            #expect(try await store.noteVersionID(id: target.noteID) == nil)
            await store.setNoteIndexer(indexer)
            try await store.importVaultNote(target, at: time)
            #expect(try await store.backlinks(noteID: target.noteID).isEmpty)
            try await store.discardDictation(id: dictation)
        }
    }

    #if DEBUG
        private func importWithBarrier(
            _ store: LocalStore, note: VaultImportNote, time: Date, pause: VaultNoteWriterBarrier, afterUpdates: Bool
        ) -> Task<Void, Error> {
            Task {
                defer { pause.started.continuation.finish() }
                try await LocalStore.$vaultNoteTransactionProbe.withValue({ db in
                    try #require(db.isInsideTransaction)
                    if afterUpdates {
                        db.add(transactionObserver: VaultNoteCommitObserver(pause: pause), extent: .nextTransaction)
                    } else {
                        try pause.hold()
                    }
                }) {
                    try await store.importVaultNote(note, at: time)
                }
            }
        }

        @Test(.timeLimit(.minutes(1)), arguments: [false, true])
        func independentJournalCommitsWhileNoteWriterIsHeld(afterUpdates: Bool) async throws {
            let fixture = StoreFixture()
            defer { fixture.remove() }
            let store = fixture.store()
            try await store.open()
            try await store.enableIndependentJournalForTesting()
            await store.setNoteIndexer(FakeNoteIndexer())
            let keys = await fixture.keys.libraryKeys()
            let key = try DictationJournalDatabase.journalKey(#require(keys.database))
            let audioKey = try #require(keys.audio)
            var config = Configuration()
            config.readonly = true
            config.prepareDatabase { try LocalStore.prepareCipher($0, key: key) }
            let reader = try DatabaseQueue(
                path: fixture.root.appending(path: DictationJournalDatabase.filename).path, configuration: config)
            defer { try? reader.close() }
            let time = Date()
            try await store.beginVaultImport(sourceID: "batch", at: time)
            let note = entry("held-note", body: "Held note transaction")
            let pause = VaultNoteWriterBarrier()
            let importing = importWithBarrier(store, note: note, time: time, pause: pause, afterUpdates: afterUpdates)
            defer { pause.resume.signal() }
            var events = pause.started.stream.makeAsyncIterator()
            try #require(await events.next() != nil)
            #expect(store.isInWriteTransaction == !afterUpdates)
            let stages = Mutex<[String]>([])
            await store.observeVaultJournal { stage, wait in
                stages.withLock { $0.append(String(describing: stage)) }
                #expect(wait == nil)
            }
            let session = UUID()
            let id = LocalStore.key(session)
            let group = UUID()
            let transcript = "Recorded during a Vault note transaction"
            let frame = sineSamples(16_000)
            try await beginJournal(store, id: session, at: time)
            let wrapped = try await reader.read { db in
                try #require(
                    try Data.fetchOne(
                        db,
                        sql: """
                            SELECT wrapped_file_key FROM recording r JOIN dictation d ON r.subject_id = d.id
                            WHERE d.id = ? AND d.state = 'recording' AND r.frame_count = 0
                            """, arguments: [id]))
            }
            let fileKey = try unwrapFileKey(wrapped, audioKey: audioKey)
            try await store.appendJournal(id: session, samples: frame)
            try await store.appendJournal(id: session, samples: frame)
            try await store.finishDictationJournal(id: session, text: textFields(transcript))
            let path = try await reader.read { db in
                try #require(
                    try String.fetchOne(
                        db,
                        sql: """
                            SELECT relative_path FROM recording r JOIN dictation d ON r.subject_id = d.id
                            WHERE d.id = ? AND d.state = 'done' AND d.raw_text = ? AND d.audio_ms = 2000
                              AND d.mode = 'pushToTalk' AND d.language = 'en' AND d.outcome IS NULL
                              AND r.frame_count = 2 AND r.wrapped_file_key = ?
                            """, arguments: [id, transcript, wrapped]))
            }
            let frames = try AudioFile.readCompleteFrames(
                from: fixture.root.appending(path: path), fileKey: fileKey, context: .dictation)
            #expect(!frames.corrupt && !frames.tornTail)
            #expect(frames.samples == frame + frame)
            try await store.setDictationOutcome(id: session, .inserted, fieldGroupID: group)
            let fieldGroup = try await reader.read { db in
                try String.fetchOne(
                    db, sql: "SELECT field_group_id FROM dictation WHERE id = ? AND outcome = 'inserted'",
                    arguments: [id])
            }
            #expect(fieldGroup == LocalStore.key(group))
            #expect(stages.withLock { $0 } == ["begin", "append", "append", "finish", "outcome"])
            let publish = try #require(await store.historyPublication(id: id))
            let publishing = Task { try await publish() }
            let settled = try await store.historyDictation(id: id, verifyingRetryAudio: false)
            #expect(settled?.state == .done && settled?.shownText == transcript && settled?.outcome == .inserted)
            #expect(try await store.historyDictation(id: id, verifyingRetryAudio: true) == nil)
            let retry = UUID()
            let retryID = LocalStore.key(retry)
            try await beginJournal(store, id: retry)
            try await store.appendJournal(id: retry, samples: frame)
            try await store.markUntranscribed(id: retry)
            let failed = try await store.historyDictation(id: retryID, verifyingRetryAudio: true)
            #expect(failed?.state == .untranscribed && failed?.hasAudio == true)
            let until = UUID()
            let untilID = LocalStore.key(until)
            try await beginJournal(store, id: until)
            try await store.appendJournal(id: until, samples: frame)
            try await store.finishDictationJournal(id: until, text: textFields("text only"), discardAudio: true)
            try await store.setDictationOutcome(id: until, .inserted)
            let textOnly = try await store.historyDictation(id: untilID, verifyingRetryAudio: false)
            #expect(textOnly?.shownText == "text only" && textOnly?.hasAudio == false)
            #expect(try await store.read { db in try Int.fetchOne(db, sql: "SELECT count(*) FROM dictation") } == 0)
            await store.observeVaultJournal(nil)
            pause.resume.signal()
            try await importing.value
            #expect(try await publishing.value)
            try await store.prepareVaultDictationExport()
            #expect(try await store.historyDictation(id: id, verifyingRetryAudio: false) == settled)
            #expect(try await store.historyDictation(id: retryID, verifyingRetryAudio: true) == failed)
            #expect(try await store.readSamples(recordingID: #require(settled?.recordingID)) == frame + frame)
            #expect(try await store.readSamples(recordingID: #require(failed?.recordingID)) == frame)
            #expect(try await store.noteBody(id: note.noteID) == note.body)
            await store.close()
        }

        @Test(.timeLimit(.minutes(1)), arguments: [false, true])
        func independentDiscardDuringVaultCommit(afterFinish: Bool) async throws {
            let fixture = StoreFixture()
            defer { fixture.remove() }
            let store = fixture.store()
            try await store.open()
            try await store.enableIndependentJournalForTesting()
            let journal = try #require(await store.dictationJournalDatabase)
            await store.setNoteIndexer(FakeNoteIndexer())
            let time = Date()
            try await store.beginVaultImport(sourceID: "batch", at: time)
            let pause = VaultNoteWriterBarrier()
            let importing = importWithBarrier(store, note: entry("held"), time: time, pause: pause, afterUpdates: true)
            defer { pause.resume.signal() }
            var events = pause.started.stream.makeAsyncIterator()
            try #require(await events.next() != nil)
            let session = UUID()
            try await beginJournal(store, id: session)
            try await store.appendJournal(id: session, samples: sineSamples(16_000))
            if afterFinish {
                try await store.finishDictationJournal(id: session, text: textFields("discarded session"))
            }
            let path = try await journal.read { db in
                try #require(try String.fetchOne(db, sql: "SELECT relative_path FROM recording"))
            }
            let url = fixture.root.appending(path: path)
            #expect(FileManager.default.fileExists(atPath: url.path))
            try await store.discardDictation(id: session)
            #expect(!FileManager.default.fileExists(atPath: url.path))
            try await journal.read { db throws -> Void in
                #expect(try Int.fetchOne(db, sql: "SELECT count(*) FROM recording") == 0)
                #expect(try Int.fetchOne(db, sql: "SELECT count(*) FROM dictation") == 0)
            }
            pause.resume.signal()
            try await importing.value
            await store.close()
        }

        @Test(arguments: [false, true])
        func independentJournalKeepsCompleteUntranscribedFramesAndDiscardsThem(failAppend: Bool) async throws {
            let fixture = StoreFixture()
            defer { fixture.remove() }
            let store = fixture.store()
            try await store.open()
            try await store.enableIndependentJournalForTesting()
            let journal = try #require(await store.dictationJournalDatabase)
            let session = UUID()
            let frame = sineSamples(16_000)
            try await beginJournal(store, id: session)
            try await store.appendJournal(id: session, samples: frame)
            if failAppend {
                await store.failNextIndependentFrame()
                await #expect(throws: StoreError.diskFull) {
                    try await store.appendJournal(id: session, samples: frame)
                }
            }
            try await store.markUntranscribed(id: session)
            let (path, wrapped) = try await journal.read { db -> (String, Data) in
                let row = try #require(
                    try Row.fetchOne(
                        db,
                        sql: """
                            SELECT relative_path, wrapped_file_key FROM recording r JOIN dictation d ON d.id = r.subject_id
                            WHERE d.state = 'untranscribed' AND d.recovered = 0 AND d.audio_ms = 1000 AND r.frame_count = 1
                            """))
                return (row["relative_path"], row["wrapped_file_key"])
            }
            let audioKey = try #require(await fixture.keys.audioKey())
            let url = fixture.root.appending(path: path)
            let frames = try AudioFile.readCompleteFrames(
                from: url, fileKey: unwrapFileKey(wrapped, audioKey: audioKey), context: .dictation)
            #expect(frames.samples == frame)
            #expect(!frames.corrupt && !frames.tornTail)
            try await store.discardDictation(id: session)
            #expect(!FileManager.default.fileExists(atPath: url.path))
            let remaining = try await journal.read { db in
                try Int.fetchOne(db, sql: "SELECT (SELECT count(*) FROM recording) + (SELECT count(*) FROM dictation)")
            }
            #expect(remaining == 0)
            await store.close()
        }

        @Test(.timeLimit(.minutes(1)), arguments: [false, true])
        func admittedNoteWriterBlocksTheCurrentJournal(afterUpdates: Bool) async throws {
            try await withIndexedStore { store, _ in
                let time = Date()
                try await store.beginVaultImport(sourceID: "batch", at: time)
                let note = entry("held-note", body: "Held note transaction")
                let pause = VaultNoteWriterBarrier()
                let importing = importWithBarrier(
                    store, note: note, time: time, pause: pause, afterUpdates: afterUpdates)
                defer { pause.resume.signal() }
                var events = pause.started.stream.makeAsyncIterator()
                try #require(await events.next() != nil)
                #expect(store.isInWriteTransaction == !afterUpdates)

                let dictation = UUID()
                let transcript = "Durable journal after the writer releases"
                let frame = Array(repeating: Float(0.25), count: 16_000)
                let beginWaits = Mutex<[LocalStore.VaultJournalWait]>([])
                await store.observeVaultJournal { stage, wait in
                    if String(describing: stage) == "begin", let wait {
                        beginWaits.withLock { $0.append(wait) }
                    }
                }
                let recording = Task {
                    try await beginJournal(store, id: dictation, at: time)
                    try await store.appendJournal(id: dictation, samples: frame)
                    try await store.appendJournal(id: dictation, samples: frame)
                    try await store.finishDictationJournal(id: dictation, text: textFields(transcript))
                    try await store.setDictationOutcome(id: dictation, .inserted)
                }
                let deadline = ContinuousClock.now + waitLimit(.seconds(3))
                while !(await store.hasQueuedStoreOperation("begin")), ContinuousClock.now < deadline {
                    try await Task.sleep(for: .milliseconds(1))
                }
                #expect(await store.hasQueuedStoreOperation("begin"))
                let id = LocalStore.key(dictation)
                let beforeRelease = try await store.read { db in
                    try Int.fetchOne(
                        db, sql: "SELECT count(*) FROM dictation WHERE id = ?", arguments: [id])
                }
                #expect(beforeRelease == 0)

                pause.resume.signal()
                try await importing.value
                try await recording.value
                await store.observeVaultJournal(nil)
                let waits = beginWaits.withLock { $0 }
                try #require(waits.count == 1)
                guard case .storeGate(let owner, let phase, let runningWrite, _, let admission) = waits[0] else {
                    Issue.record("Expected a wait for the admitted Vault note writer")
                    return
                }
                #expect(String(describing: owner) == "importVaultNote(_:attachments:at:canPublish:waitForWork:)")
                #expect(phase.map { String(describing: $0) } == "databaseWrite")
                #expect(runningWrite == !afterUpdates)
                #expect(admission > .zero)

                #expect(try await store.noteBody(id: note.noteID) == note.body)
                let record = try #require(try await store.dictation(id: id))
                #expect(record.state == .done)
                #expect(record.rawText == transcript)
                #expect(record.outcome == .inserted)
                let recordingID = try #require(record.recordingID)
                #expect(try await store.readSamples(recordingID: recordingID) == frame + frame)
            }
        }
    #endif

    @Test func aDifferentSourceCannotSatisfyThePendingID() async throws {
        try await withIndexedStore { store, _ in
            try await store.beginVaultImport(sourceID: "batch", at: Date())
            let origin = entry(
                "origin", body: "[[Target]]",
                occurrences: [
                    .init(targetRange: NSRange(location: 2, length: 6), targetNoteID: "target")
                ])
            try await store.importVaultNote(origin, at: Date())
            try await store.beginVaultImport(sourceID: "other", at: Date())
            try await store.importVaultNote(entry("target", source: "other"), at: Date())
            try await store.reindexNote(id: origin.noteID)
            #expect(try await store.outgoingLinks(noteID: origin.noteID).isEmpty)
            let sameSource = entry("later", source: "other", body: "[[Target]]", occurrences: origin.occurrences)
            try await store.importVaultNote(sameSource, at: Date())
            #expect(try await store.backlinks(noteID: "target").map(\.sourceNoteID) == ["later"])
        }
    }

    @Test func resolvesMultiplePredecessorsWithDifferentLinkSpans() async throws {
        try await withIndexedStore { store, _ in
            try await store.beginVaultImport(sourceID: "batch", at: Date())
            let origins = [("left", "[[Target]]", 2), ("right", "See [[Target]]", 6)]
            for (id, body, offset) in origins {
                let note = entry(
                    id, body: body,
                    occurrences: [.init(targetRange: NSRange(location: offset, length: 6), targetNoteID: "target")])
                try await store.importVaultNote(note, at: Date())
                #expect(try await store.outgoingLinks(noteID: id).isEmpty)
            }
            try await store.importVaultNote(entry("target", title: "Target"), at: Date())
            let backlinks = try await store.backlinks(noteID: "target")
            #expect(Set(backlinks.map(\.sourceNoteID)) == Set(origins.map { $0.0 }))
        }
    }

    @Test func importedDecisionsSurviveShiftedEditsRestoresAndUndo() async throws {
        try await withIndexedStore { store, _ in
            let time = Date()
            try await store.beginVaultImport(sourceID: "batch", at: time)
            let ambient = try await store.createNote(title: "Missing", at: time)
            let added = try await store.createNote(title: "Added", at: time)
            let original = "[[Twin]] [[Missing]]"
            let note = entry(
                "origin", body: original,
                occurrences: [
                    .init(targetRange: NSRange(location: 2, length: 4), targetNoteID: "planned"),
                    .init(targetRange: NSRange(location: 11, length: 7), targetNoteID: nil),
                ])
            try await store.importVaultNote(note, at: time)
            let initial = try #require(try await store.noteVersionID(id: note.noteID))
            let edited = "📌\n" + original + "\n[[Added]]"
            _ = try await store.commitNote(id: note.noteID, title: note.title, body: edited, author: .owner, at: time)
            try await store.importVaultNote(entry("planned", title: "Elsewhere"), at: time)
            try await store.finishVaultImport(sourceID: "batch")
            try await store.reindexNote(id: note.noteID)
            #expect(try await store.backlinks(noteID: ambient).isEmpty)
            #expect(try await store.backlinks(noteID: "planned").map(\.sourceNoteID) == [note.noteID])
            #expect(try await store.backlinks(noteID: added).map(\.sourceNoteID) == [note.noteID])

            let restored = try await store.restoreNoteVersion(id: note.noteID, versionID: initial, at: time)
            #expect(try await store.backlinks(noteID: ambient).isEmpty)
            #expect(try await store.backlinks(noteID: "planned").map(\.sourceNoteID) == [note.noteID])
            #expect(try await store.backlinks(noteID: added).isEmpty)
            _ = try await store.undoChangeSet(id: restored, at: time)
            #expect(try await store.noteBody(id: note.noteID) == edited)
            #expect(try await store.backlinks(noteID: ambient).isEmpty)
            #expect(try await store.backlinks(noteID: "planned").map(\.sourceNoteID) == [note.noteID])
            #expect(try await store.backlinks(noteID: added).map(\.sourceNoteID) == [note.noteID])
        }
    }

    @Test func titleCollisionRollsBackMembershipAndFolders() async throws {
        try await withIndexedStore { store, _ in
            try await store.beginVaultImport(sourceID: "batch", at: Date())
            let original = try await store.createNote(title: "Existing", body: "untouched", at: Date())
            await #expect(throws: StoreError.titleTaken) {
                try await store.importVaultNote(entry("new", title: "existing", folders: ["New"]), at: Date())
            }
            #expect(try await store.folders().isEmpty)
            #expect(try await store.noteBody(id: original) == "untouched")
            let count = try await store.withDatabase { db in
                try Int.fetchOne(db, sql: "SELECT count(*) FROM source_item")
            }
            #expect(count == 0)
        }
    }

    @Test func onlyPlannedOccurrencePromotesAcrossReopenRenameAndReindex() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let first = fixture.store()
        try await first.open()
        try await first.beginVaultImport(sourceID: "batch", at: Date())
        await first.setNoteIndexer(FakeNoteIndexer())
        let ambient = try await first.createNote(title: "Name", at: Date())
        let note = entry(
            "origin", body: "[[Name]] [[Name]] [[Missing]]",
            occurrences: [
                .init(targetRange: NSRange(location: 2, length: 4), targetNoteID: "planned"),
                .init(targetRange: NSRange(location: 11, length: 4), targetNoteID: nil),
                .init(targetRange: NSRange(location: 20, length: 7), targetNoteID: nil),
            ])
        try await first.importVaultNote(note, at: Date())
        try await first.reindexNote(id: note.noteID)
        #expect(try await first.outgoingLinks(noteID: note.noteID).isEmpty)
        await first.close()

        let store = fixture.store()
        try await store.open()
        #expect(
            try await store.vaultImportStatuses() == [
                VaultImportStatus(sourceID: "batch", complete: false, noteCount: 1, assetCount: 0)
            ])
        let indexer = FakeNoteIndexer()
        indexer.watch(store)
        await store.setNoteIndexer(indexer)
        try await store.importVaultNote(note, at: Date())
        let alias = try await store.createNote(title: "Other", body: "---\naliases: Missing\n---\n", at: Date())
        #expect(try await store.outgoingLinks(noteID: note.noteID).isEmpty)
        try await store.importVaultNote(entry("planned"), at: Date())
        #expect(try await store.backlinks(noteID: "planned").map(\.sourceNoteID) == [note.noteID])
        _ = try await store.commitNote(id: "planned", title: "Renamed", body: "", author: .owner, at: Date())
        try await store.reindexNote(id: note.noteID)
        #expect(try await store.outgoingLinks(noteID: note.noteID).map(\.targetNoteID) == ["planned"])
        #expect(try await store.backlinks(noteID: ambient).isEmpty)
        #expect(try await store.backlinks(noteID: alias).isEmpty)
        let native = try await store.createNote(title: "Native", body: "[[Name]]", at: Date())
        #expect(try await store.backlinks(noteID: ambient).map(\.sourceNoteID) == [native])
        #expect(!indexer.calls.contains { $0.insideWrite })
        await store.close()
    }
}

private final class PausedVaultNoteIndex: NoteIndexing {
    let started = AsyncStream<Void>.makeStream()
    let resume = DispatchSemaphore(value: 0)
    let timedOut = Mutex(false)
    let indexer: FakeNoteIndexer
    let body: String

    init(indexer: FakeNoteIndexer, body: String) {
        self.indexer = indexer
        self.body = body
    }

    func index(title: String, body: String) -> NoteIndexInput {
        if body == self.body {
            started.continuation.yield()
            if resume.wait(timeout: .now() + waitLimit(.seconds(5)) / .seconds(1)) == .timedOut {
                timedOut.withLock { $0 = true }
            }
        }
        return indexer.index(title: title, body: body)
    }
}

#if DEBUG
    extension LocalStore {
        fileprivate func failNextIndependentFrame() {
            journalFrameWriter = { handle, bytes in
                try handle.write(contentsOf: bytes.prefix(bytes.count / 2))
                throw POSIXError(.ENOSPC)
            }
        }
    }

    private final class VaultNoteWriterBarrier: Sendable {
        let started = AsyncStream<Void>.makeStream()
        let resume = DispatchSemaphore(value: 0)

        func hold() throws {
            started.continuation.yield()
            guard resume.wait(timeout: .now() + waitLimit(.seconds(5)) / .seconds(1)) == .success else {
                throw StoreError.fileSystem
            }
        }
    }

    private final class VaultNoteCommitObserver: TransactionObserver {
        let pause: VaultNoteWriterBarrier

        init(pause: VaultNoteWriterBarrier) {
            self.pause = pause
        }

        func observes(eventsOfKind eventKind: DatabaseEventKind) -> Bool { false }
        func databaseDidChange(with event: DatabaseEvent) {}
        func databaseWillCommit() throws { try pause.hold() }
        func databaseDidCommit(_ db: Database) {}
        func databaseDidRollback(_ db: Database) {}
    }
#endif
