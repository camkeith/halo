import CryptoKit
import Darwin
import Foundation
import GRDB
import Testing

@testable import HaloData

@Suite struct ShippingRelocationTests {
    private static let productionID = "io.github.camkeith.halo"
    private struct Stop: Error {}

    private func relocationSource(_ fixture: StoreFixture) throws -> ShippingRelocationSource {
        let source = try ShippingRelocationSource.open(in: fixture.support)
        return try #require(source)
    }

    @Test func sharedLeaseBlocksInventoryAndCannotBeTakenDuringStaging() async throws {
        try await withCommittedWAL { fixture, key, _, stage in
            let writer = open(fixture.root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard writer >= 0 else { throw StoreError.fileSystem }
            defer { _ = close(writer) }
            guard flock(writer, LOCK_SH | LOCK_NB) == 0 else { throw StoreError.fileSystem }

            // A caller with a contended lease must stop before it even inspects this entry.
            let unexpected = fixture.root.appending(path: "unexpected")
            try Data([0x41]).write(to: unexpected)
            let before = try sourceState(fixture.root)
            #expect(throws: POSIXError(.EWOULDBLOCK)) {
                try ShippingDatabaseSnapshot.stage(from: relocationSource(fixture), in: stage, key: key)
            }
            #expect(!FileManager.default.fileExists(atPath: stage.path))
            #expect(!FileManager.default.fileExists(atPath: fixture.support.appending(path: "storage-layout-v1").path))
            #expect(try sourceState(fixture.root) == before)
            try FileManager.default.removeItem(at: unexpected)
            guard flock(writer, LOCK_UN) == 0 else { throw StoreError.fileSystem }

            let quiescent = try sourceState(fixture.root)
            let snapshot = try ShippingDatabaseSnapshot.stage(from: relocationSource(fixture), in: stage, key: key) {
                let result = flock(writer, LOCK_SH | LOCK_NB)
                let lockError = errno
                #expect(result == -1 && lockError == EWOULDBLOCK)
            }
            #expect(FileManager.default.fileExists(atPath: snapshot.path))
            #expect(try sourceState(fixture.root) == quiescent)
            let reacquired = flock(writer, LOCK_SH | LOCK_NB)
            let lockError = errno
            #expect(reacquired == 0, "Shared lock after stage returned errno \(lockError)")
        }
    }

    @Test func participatingOpenAndUnlockRefuseAnIndependentExclusiveHolder() async throws {
        let fixture = StoreFixture(bundleIdentifier: Self.productionID)
        defer { fixture.remove() }
        let legacy = fixture.store()
        try await legacy.open()
        await legacy.close()
        let secret = try #require(await fixture.keys.recoverySecret())
        let export = fixture.root.appending(path: "Exports.tmp/lease-control")
        try Data([0x42]).write(to: export)
        let before = try sourceState(fixture.root)
        let keys = LeaseProbeKeys()
        let store = participatingStore(fixture, keys: keys)
        let holder = try ChildLease(root: fixture.root)
        try #require(holder.status == "held")
        await #expect(throws: POSIXError(.EWOULDBLOCK)) { try await store.open() }
        await #expect(throws: POSIXError(.EWOULDBLOCK)) { try await store.unlock(secret: secret) }
        #expect(await keys.calls.isEmpty)
        #expect(try sourceState(fixture.root) == before)
        #expect(try Data(contentsOf: export) == Data([0x42]))
        try holder.finish()

        try await store.unlock(secret: secret)
        #expect(!FileManager.default.fileExists(atPath: export.path))
        #expect(await keys.calls.contains("installRecoveredKeys"))
        let busy = try ChildLease(root: fixture.root)
        #expect(busy.status == "busy")
        try busy.finish()
        await store.close()
        let afterClose = try ChildLease(root: fixture.root)
        #expect(afterClose.status == "held")
        try afterClose.finish()
    }

    @Test func participatingStoreRetainsItsLeaseWhileAJournalIsOpen() async throws {
        let fixture = StoreFixture(bundleIdentifier: Self.productionID)
        defer { fixture.remove() }
        let legacy = fixture.store()
        try await legacy.open()
        await legacy.close()
        let store = participatingStore(fixture)
        try await store.open()
        let session = UUID()
        try await beginJournal(store, id: session)
        try await store.appendJournal(id: session, samples: sineSamples(16_000))
        try await store.open()
        try await store.unlock(secret: Data())
        #expect(try await store.dictation(id: session.uuidString.lowercased())?.state == .recording)
        let contender = try ChildLease(root: fixture.root)
        #expect(contender.status == "busy")
        try contender.finish()
        let secondStore = participatingStore(fixture)
        await #expect(throws: POSIXError(.EWOULDBLOCK)) { try await secondStore.open() }
        #expect(throws: POSIXError(.EWOULDBLOCK)) { try relocationSource(fixture) }

        let closedPool = try #require(await store.pool)
        await store.close()
        await #expect(throws: StoreError.invalidJournal) { try await store.appendJournal(id: session, samples: [0]) }
        let afterClose = try ChildLease(root: fixture.root)
        try #require(afterClose.status == "held")
        try requireClosedPool(closedPool)
        try afterClose.finish()
        try await secondStore.open()
        #expect(try await secondStore.dictation(id: session.uuidString.lowercased())?.recovered == true)
        await secondStore.close()
    }

    @Test func participatingFailuresReleaseTheLeaseForRetry() async throws {
        let fixture = StoreFixture(bundleIdentifier: Self.productionID)
        defer { fixture.remove() }
        let keys = LeaseProbeKeys()
        try FileManager.default.createDirectory(
            at: fixture.root.deletingLastPathComponent(), withIntermediateDirectories: true)
        try privateDirectory(fixture.root)
        #expect(!FileManager.default.fileExists(atPath: fixture.recoveryURL.path))
        let store = participatingStore(fixture, keys: keys)
        await keys.refuseRecoverySeal()
        await #expect(throws: StoreError.fileSystem) { try await store.open() }
        #expect(await keys.calls.contains("saveRecoverySecret"))
        #expect(await store.pool == nil)
        #expect(await store.audioKey == nil)
        let afterFailedLoad = try ChildLease(root: fixture.root)
        #expect(afterFailedLoad.status == "held")
        try afterFailedLoad.finish()

        await #expect(throws: StoreError.wrongRecoverySecret) {
            try await store.unlock(secret: Data(repeating: 0, count: 16))
        }
        let afterFailedUnlock = try ChildLease(root: fixture.root)
        #expect(afterFailedUnlock.status == "held")
        try afterFailedUnlock.finish()
        try await store.open()
        #expect(await store.pool != nil)
        #expect(try await store.vaultRecoveryStatus() == .unconfirmedWithoutPendingKey)
        await store.close()
    }

    @Test func participatingStoreRequiresAnExistingUnlinkedRoot() async throws {
        let fixture = StoreFixture(bundleIdentifier: Self.productionID)
        defer { fixture.remove() }
        let keys = LeaseProbeKeys()
        let store = participatingStore(fixture, keys: keys)
        await #expect(throws: StoreError.invalidPath) { try await store.open() }
        #expect(!FileManager.default.fileExists(atPath: fixture.support.path))
        let redirected = fixture.support.appending(path: "other", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: redirected, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(
            at: fixture.root.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: fixture.root, withDestinationURL: redirected)
        await #expect(throws: StoreError.invalidPath) { try await store.unlock(secret: Data()) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: redirected.path).isEmpty)
        #expect(await keys.calls.isEmpty)
    }

    @Test func participatingStoreDestructionReleasesTheLease() async throws {
        let fixture = StoreFixture(bundleIdentifier: Self.productionID)
        defer { fixture.remove() }
        let legacy = fixture.store()
        try await legacy.open()
        await legacy.close()
        var store: LocalStore? = participatingStore(fixture)
        try await store?.open()
        let closedPool = try #require(await store?.pool)
        let busy = try ChildLease(root: fixture.root)
        #expect(busy.status == "busy")
        try busy.finish()
        store = nil
        let afterDestruction = try await waitForLeaseRelease(at: fixture.root)
        try requireClosedPool(closedPool)
        try afterDestruction.finish()
    }

    @Test func deferredSQLiteCloseRetainsLeaseUntilTheLastStatementFinalizes() async throws {
        let fixture = StoreFixture(bundleIdentifier: Self.productionID)
        defer { fixture.remove() }
        try FileManager.default.createDirectory(at: fixture.root, withIntermediateDirectories: true)
        let store = participatingStore(fixture)
        try await store.open()

        var pool = await store.pool
        // Assigned, not initialized: Xcode 27 wants `weak let` for the latter, which Xcode 26 does not accept.
        weak var closingPool: DatabasePool?
        closingPool = pool
        var statement: Statement? = try makeUnfinishedStatement(try #require(pool))
        await store.close()
        #expect(await store.pool == nil)
        #expect(await store.audioKey == nil)
        let busy = try ChildLease(root: fixture.root)
        #expect(busy.status == "busy")
        try busy.finish()

        pool = nil
        try #require(closingPool == nil)
        let deferred = try ChildLease(root: fixture.root)
        #expect(deferred.status == "busy")
        try deferred.finish()
        withExtendedLifetime(statement) {}
        statement = nil
        let afterFinalization = try await waitForLeaseRelease(at: fixture.root)
        try afterFinalization.finish()
    }

    private func waitForLeaseRelease(at root: URL) async throws -> ChildLease {
        let deadline = ContinuousClock.now + waitLimit(.seconds(5))
        repeat {
            let attempt = try ChildLease(root: root)
            if attempt.status == "held" { return attempt }
            try attempt.finish()
            try await Task.sleep(for: .milliseconds(25))
        } while ContinuousClock.now < deadline
        Issue.record("The SQLite teardown did not release the writer lease.")
        throw StoreError.fileSystem
    }

    private func makeUnfinishedStatement(_ pool: DatabasePool) throws -> Statement {
        try pool.writeWithoutTransaction { try $0.makeStatement(sql: "SELECT 1") }
    }

    private func requireClosedPool(_ pool: DatabasePool) throws {
        let error = #expect(throws: DatabaseError.self) {
            try pool.barrierWriteWithoutTransaction { try $0.execute(sql: "CREATE TABLE should_never_write (id INT)") }
        }
        try #require(error?.resultCode == .SQLITE_MISUSE)
        #expect(throws: StoreError.notOpen) { try pool.makeSnapshot() }
    }

    private func participatingStore(_ fixture: StoreFixture, keys: (any KeyStore)? = nil) -> LocalStore {
        LocalStore(
            root: fixture.root, keys: keys ?? fixture.keys, migrationTarget: nil,
            requiresRelocationWriterLease: true)
    }

    @Test func snapshotKeepsCommittedWALRowsWithoutChangingSource() async throws {
        try await withCommittedWAL { fixture, key, id, stage in
            let before = try sourceState(fixture.root)
            let snapshot = try ShippingDatabaseSnapshot.stage(from: relocationSource(fixture), in: stage, key: key)
            #expect(snapshot == stage.appending(path: "halo.db"))
            #expect(mode(of: stage) == 0o700)
            #expect(mode(of: snapshot) == 0o600)
            #expect(try Data(contentsOf: snapshot).prefix(16) != Data("SQLite format 3\0".utf8))
            let db = try connection(snapshot, key: key)
            let text = try db.read {
                try String.fetchOne($0, sql: "SELECT raw_text FROM dictation WHERE id = ?", arguments: [id])
            }
            #expect(text == "WAL-only relocation marker")
            let stagedFiles = try FileManager.default.contentsOfDirectory(atPath: stage.path).sorted()
            #expect(stagedFiles == ["halo.db", "recovery.bin"])
            #expect(!FileManager.default.fileExists(atPath: fixture.support.appending(path: "storage-layout-v1").path))
            #expect(try sourceState(fixture.root) == before)
        }
    }

    @Test func refusesReplacementAfterSourceInventory() async throws {
        try await withCommittedWAL { fixture, key, _, stage in
            let source = try relocationSource(fixture)
            let manager = FileManager.default
            let original = try manager.attributesOfItem(atPath: fixture.recoveryURL.path)
            let originalInode = try #require(original[.systemFileNumber] as? NSNumber)
            let envelope = try Data(contentsOf: fixture.recoveryURL)
            try envelope.write(to: fixture.recoveryURL, options: .atomic)
            let replacement = try manager.attributesOfItem(atPath: fixture.recoveryURL.path)
            let replacementInode = try #require(replacement[.systemFileNumber] as? NSNumber)
            try #require(replacementInode != originalInode)
            let before = try sourceState(fixture.root)
            var copiedAllInputs = false
            #expect(throws: StoreError.invalidPath) {
                try ShippingDatabaseSnapshot.stage(from: source, in: stage, key: key) {
                    copiedAllInputs = true
                }
            }
            #expect(!copiedAllInputs)
            #expect(!FileManager.default.fileExists(atPath: stage.path))
            #expect(try sourceState(fixture.root) == before)
        }
    }

    @Test(arguments: ["dictation-journal.db", "dictation-journal.db-journal", "PendingDictationAudio"])
    func refusesPendingDictationInputsAddedAfterInventory(name: String) async throws {
        try await withCommittedWAL { fixture, key, _, stage in
            let source = try relocationSource(fixture)
            let newInput = fixture.root.appending(path: name)
            if name == "PendingDictationAudio" {
                try FileManager.default.createDirectory(at: newInput, withIntermediateDirectories: false)
            } else {
                try Data([0x41]).write(to: newInput)
            }
            let before = try sourceState(fixture.root)
            #expect(throws: StoreError.invalidPath) {
                try ShippingDatabaseSnapshot.stage(from: source, in: stage, key: key)
            }
            #expect(!FileManager.default.fileExists(atPath: stage.path))
            #expect(try sourceState(fixture.root) == before)
        }
    }

    #if DEBUG
        @Test func relocatesDrainedJournalAndReplaysCanonicalAudio() async throws {
            let fixture = StoreFixture(bundleIdentifier: Self.productionID)
            defer { fixture.remove() }
            let store = fixture.store()
            try await store.openJournalFixture()
            let session = UUID()
            let id = LocalStore.key(session)
            let samples = sineSamples(32_000)
            try await beginJournal(store, id: session)
            try await appendInChunks(store, id: session, samples: samples)
            try await store.finishDictationJournal(id: session, text: textFields("drained kestrel"))
            try await store.setDictationOutcome(id: session, .inserted)
            try #require(try await store.publishDictation(id: id))
            let recording = try #require(try await store.dictation(id: id)?.recordingID)
            let key = try #require(await fixture.keys.databaseKey())
            await store.close()
            let before = try sourceState(fixture.root)
            let destination = fixture.support.appending(path: "relocation-destination")
            let workspace = destination.appending(path: "relocation-workspace")
            try privateDirectory(destination)
            try privateDirectory(workspace)
            let source = try relocationSource(fixture)
            try #require(source.hasDictationJournal)
            let staged = try ShippingStagingWorkspace.stage(from: source, in: workspace, key: key)
            try ShippingStagingWorkspace.withRecognizedReady(from: source, in: workspace, key: key) { db in
                #expect(db == staged)
                let names = try FileManager.default.contentsOfDirectory(atPath: db.deletingLastPathComponent().path)
                #expect(!names.contains(DictationJournalDatabase.filename))
                #expect(!names.contains("PendingDictationAudio"))
            }
            let placed = try await ShippingStagingWorkspace.placeVerified(
                from: source, in: destination, keys: fixture.keys)
            let relocated = LocalStore(root: placed.deletingLastPathComponent(), keys: fixture.keys)
            for _ in 0..<2 {
                try await relocated.open()
                #expect(try await relocated.dictation(id: id)?.recordingID == recording)
                #expect(try await relocated.search(.dictation, query: "kestrel") == [id])
                #expect(try await relocated.readSamples(recordingID: recording) == samples)
                await relocated.close()
            }
            #expect(try sourceState(fixture.root) == before)
        }

        enum JournalFault: CaseIterable, Sendable {
            case textOnly, receiptOnly, wrongKey, plaintext, future, changedSchema, rollback, wal, permissions
        }

        @Test(arguments: JournalFault.allCases)
        func refusesUnprovenJournalWithoutChangingSource(fault: JournalFault) async throws {
            let fixture = StoreFixture(bundleIdentifier: Self.productionID)
            defer { fixture.remove() }
            let store = fixture.store()
            try await store.openJournalFixture()
            let key = try #require(await fixture.keys.databaseKey())
            let side = try #require(await store.dictationJournalDatabase)
            if fault == .textOnly {
                let id = UUID()
                try await beginJournal(store, id: id)
                try await store.finishDictationJournal(id: id, text: textFields("pending without audio"))
                try await store.setDictationOutcome(id: id, .inserted)
            } else if fault == .receiptOnly {
                try await store.withWrite { db in
                    try db.execute(sql: "INSERT INTO dictation_publication VALUES ('receipt', 'recording')")
                }
            } else if fault == .future {
                try await side.write { try $0.execute(sql: "PRAGMA user_version = 99") }
            } else if fault == .changedSchema {
                try await side.write { try $0.execute(sql: "CREATE TABLE extra (text TEXT)") }
            }
            await store.close()
            let file = fixture.root.appending(path: DictationJournalDatabase.filename)
            let manager = FileManager.default
            switch fault {
            case .wrongKey:
                try manager.removeItem(at: file)
                try DictationJournalDatabase(root: fixture.root, databaseKey: Data(repeating: 7, count: 32)).close()
            case .plaintext: try Data("SQLite format 3\0".utf8).write(to: file)
            case .rollback, .wal:
                let suffix = fault == .rollback ? "-journal" : "-wal"
                try Data([1]).write(to: URL(filePath: file.path + suffix))
            case .permissions: try manager.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
            default: break
            }
            let before = try sourceState(fixture.root)
            let workspace = fixture.support.appending(path: "relocation-workspace")
            try privateDirectory(workspace)
            #expect(throws: (any Error).self) {
                try ShippingStagingWorkspace.stage(from: relocationSource(fixture), in: workspace, key: key)
            }
            #expect(try manager.contentsOfDirectory(atPath: workspace.path).isEmpty)
            #expect(try sourceState(fixture.root) == before)
        }

        enum JournalChange: CaseIterable, Sendable { case replacement, addition, folder, sidecar }

        @Test(arguments: JournalChange.allCases)
        func refusesJournalChangesAfterProof(change: JournalChange) async throws {
            let fixture = StoreFixture(bundleIdentifier: Self.productionID)
            defer { fixture.remove() }
            let store = fixture.store()
            try await store.openJournalFixture()
            let key = try #require(await fixture.keys.databaseKey())
            await store.close()
            let source = try relocationSource(fixture)
            let manager = FileManager.default
            let file = fixture.root.appending(path: DictationJournalDatabase.filename)
            let folder = fixture.root.appending(path: "PendingDictationAudio")
            let stage = fixture.support.appending(path: "relocation-stage")
            var copied = false
            #expect(throws: StoreError.invalidPath) {
                try ShippingDatabaseSnapshot.stage(from: source, in: stage, key: key) {
                    copied = true
                    switch change {
                    case .replacement:
                        let saved = fixture.support.appending(path: "saved")
                        try manager.moveItem(at: file, to: saved)
                        try manager.copyItem(at: saved, to: file)
                    case .addition:
                        try Data([1]).write(to: folder.appending(path: "\(LocalStore.newID()).haloaudio"))
                    case .folder:
                        try manager.moveItem(at: folder, to: fixture.support.appending(path: "saved"))
                        try privateDirectory(folder)
                    case .sidecar:
                        try Data([1]).write(to: URL(filePath: file.path + "-journal"))
                    }
                }
            }
            #expect(copied)
            #expect(!manager.fileExists(atPath: stage.path))
        }
    #endif

    @Test func stagesCompletedAndInterruptedAudioAndRecoversTheStagedCopy() async throws {
        let fixture = StoreFixture(bundleIdentifier: Self.productionID)
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let completed = UUID()
        let interrupted = UUID()
        let moved = UUID()
        let samples = sineSamples(2 * AudioFile.samplesPerFrame)
        for id in [completed, interrupted, moved] {
            try await beginJournal(store, id: id)
            try await appendInChunks(store, id: id, samples: samples)
        }
        try await store.finishDictationJournal(id: completed, text: textFields("completed recording"))
        let completedID = try #require(try await store.dictation(id: LocalStore.key(completed))?.recordingID)
        let interruptedID = try #require(try await store.dictation(id: LocalStore.key(interrupted))?.recordingID)
        let movedID = try #require(try await store.dictation(id: LocalStore.key(moved))?.recordingID)
        let key = try #require(await fixture.keys.databaseKey())
        await store.close()

        let completedPath = "Audio/\(completedID).haloaudio"
        let interruptedPath = "Staging/\(interruptedID).haloaudio"
        let beforeMove = "Staging/\(movedID).haloaudio"
        let movedPath = "Audio/\(movedID).haloaudio"
        let oneFrame = AudioFile.frameLength(samples: AudioFile.samplesPerFrame)
        try truncateFile(fixture.root.appending(path: interruptedPath), to: AudioFile.headerLength + oneFrame + 300)
        try FileManager.default.moveItem(
            at: fixture.root.appending(path: beforeMove), to: fixture.root.appending(path: movedPath))
        let before = try sourceState(fixture.root)
        let stage = fixture.support.appending(path: "relocation-stage", directoryHint: .isDirectory)
        let source = try relocationSource(fixture)
        #expect(throws: Stop.self) {
            try ShippingDatabaseSnapshot.stage(from: source, in: stage, key: key) {
                #expect(try Data(contentsOf: stage.appending(path: interruptedPath)) == before[interruptedPath]?.bytes)
                throw Stop()
            }
        }
        #expect(!FileManager.default.fileExists(atPath: stage.path))
        #expect(try sourceState(fixture.root) == before)

        let original = fixture.support.appending(path: "original", directoryHint: .isDirectory)
        try FileManager.default.moveItem(at: fixture.root, to: original)
        let snapshot = try ShippingDatabaseSnapshot.stage(from: source, in: stage, key: key)
        for folder in ShippingRelocationSource.audioFolders {
            #expect(mode(of: stage.appending(path: folder)) == 0o700)
        }
        for path in [completedPath, interruptedPath, movedPath] {
            let file = stage.appending(path: path)
            #expect(mode(of: file) == 0o600)
            #expect(try Data(contentsOf: file) == before[path]?.bytes)
        }
        let db = try connection(snapshot, key: key)
        let paths = try await db.read { try String.fetchSet($0, sql: "SELECT relative_path FROM recording") }
        #expect(paths == [completedPath, interruptedPath, beforeMove])
        try db.close()

        let relocated = LocalStore(root: stage, keys: fixture.keys)
        try await relocated.open()
        #expect(await relocated.lastRecoveryCounts == DictationRecoveryCounts(recovered: 2, empty: 0))
        #expect(try await relocated.readSamples(recordingID: completedID) == samples)
        #expect(try await relocated.readSamples(recordingID: interruptedID) == Array(samples.prefix(samples.count / 2)))
        #expect(try await relocated.readSamples(recordingID: movedID) == samples)
        await relocated.close()
        try await relocated.open()
        #expect(await relocated.lastRecoveryCounts == DictationRecoveryCounts(recovered: 0, empty: 0))
        #expect(try await relocated.readSamples(recordingID: movedID) == samples)
        await relocated.close()
        #expect(try sourceState(original) == before)
    }

    @Test(.enabled(if: SwiftPMRunner.isActive, "kills a SwiftPM test child; make release-fixtures SUITE=relocation"))
    func retriesAPrivateStageAfterTheCopyingProcessDies() async throws {
        if ProcessInfo.processInfo.environment["HALO_TEST_STAGING_CHILD"] == "1" {
            let input = try JSONDecoder().decode(
                StagingChildInput.self, from: FileHandle.standardInput.readDataToEndOfFile())
            let prefix = "halo-data-"
            let name = input.support.lastPathComponent
            guard input.parent == getppid(), input.child == getpid(), name.hasPrefix(prefix),
                UUID(uuidString: String(name.dropFirst(prefix.count))) != nil,
                input.support.deletingLastPathComponent().standardizedFileURL
                    == FileManager.default.temporaryDirectory.standardizedFileURL
            else { throw StoreError.fileSystem }
            func openSource() throws -> ShippingRelocationSource {
                try #require(try ShippingRelocationSource.open(in: input.support))
            }
            func stop() throws {
                try Data(String(getpid()).utf8).write(
                    to: input.support.appending(path: "staging-child-checkpoint"), options: .withoutOverwriting)
                guard kill(getpid(), SIGKILL) == 0 else { throw StoreError.fileSystem }
                // Another thread can receive the process-directed signal. Keep this thread at the checkpoint.
                while true { _ = pause() }
            }
            if let audio = input.placementAudio {
                let keys = MemoryKeyStore()
                await keys.saveDatabaseKey(input.key)
                await keys.saveAudioKey(audio)
                if let secret = input.placementSecret { await keys.saveRecoverySecret(secret) }
                let destination = input.support.appending(path: "relocation-destination")
                if let phase = input.activationPhase {
                    _ = try await ShippingStagingWorkspace.activate(
                        in: destination, access: fixtureAccess(database: input.key, audio: audio),
                        recoverySecret: keys.recoverySecret,
                        source: openSource, checkpoint: { if $0 == phase { try stop() } })
                } else {
                    _ = try await ShippingStagingWorkspace.placeVerified(
                        from: openSource(), in: destination, keys: keys,
                        checkpoint: { if $0 == .placed { try stop() } })
                }
            } else {
                _ = try ShippingStagingWorkspace.stage(
                    from: openSource(), in: input.support.appending(path: "relocation-workspace"), key: input.key
                ) { if $0 == (input.published ? .published : .copied) { try stop() } }
            }
            return
        }
        let fixture = StoreFixture(bundleIdentifier: Self.productionID)
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        _ = try await store.walTruncateCounts()
        let id = UUID()
        let samples = sineSamples(AudioFile.samplesPerFrame)
        try await beginJournal(store, id: id)
        try await appendInChunks(store, id: id, samples: samples)
        try await store.finishDictationJournal(id: id, text: textFields("process death marker"))
        let recording = try #require(try await store.dictation(id: LocalStore.key(id))?.recordingID)
        let key = try #require(await fixture.keys.databaseKey())
        // The nonparticipating fixture writer stays idle, keeping its committed WAL available for both copies.
        try #require(fileSize(fixture.root.appending(path: "halo.db-wal")) > 32)
        let original = try sourceState(fixture.root)
        let support = fixture.support
        let workspace = support.appending(path: "relocation-workspace")
        try FileManager.default.createDirectory(
            at: workspace, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        try killPrivateStager(support: support, key: key, published: false)
        let partial = workspace.appending(path: "pending/payload")
        for name in ["halo.db", "halo.db-wal", "recovery.bin", "Audio/\(recording).haloaudio"] {
            #expect(try Data(contentsOf: partial.appending(path: name)) == original[name]?.bytes)
        }
        #expect(!FileManager.default.fileExists(atPath: workspace.appending(path: "ready").path))
        let source = try relocationSource(fixture)
        let result = try ShippingStagingWorkspace.stage(from: source, in: workspace, key: key)
        #expect(!FileManager.default.fileExists(atPath: workspace.appending(path: "pending").path))
        #expect(result == workspace.appending(path: "ready/halo.db"))
        let staged = LocalStore(root: result.deletingLastPathComponent(), keys: fixture.keys)
        try await staged.open()
        #expect(try await staged.dictation(id: LocalStore.key(id))?.shownText == "process death marker")
        #expect(try await staged.readSamples(recordingID: recording) == samples)
        await staged.close()
        let ready = try sourceState(result.deletingLastPathComponent())
        #expect(throws: (any Error).self) {
            try ShippingStagingWorkspace.stage(from: source, in: workspace, key: key)
        }
        #expect(try sourceState(result.deletingLastPathComponent()) == ready)
        #expect(try sourceState(fixture.root) == original)
        await store.close()
    }

    private func killPrivateStager(
        support: URL, key: Data, published: Bool, placementAudio: Data? = nil, placementSecret: Data? = nil,
        activationPhase: ShippingStagingWorkspace.ActivationStep? = nil
    ) throws {
        let parent = getpid()
        let checkpoint = support.appending(path: "staging-child-checkpoint")
        let arguments = ProcessInfo.processInfo.arguments
        let bundleFlag = try #require(arguments.firstIndex(of: "--test-bundle-path"))
        let bundle = arguments[bundleFlag + 1]
        let process = Process()
        process.executableURL = URL(filePath: arguments[0])
        process.arguments = [
            "--test-bundle-path", bundle, "--filter", "retriesAPrivateStageAfterTheCopyingProcessDies",
            bundle, "--testing-library", "swift-testing",
        ]
        var environment = ProcessInfo.processInfo.environment
        environment["HALO_TEST_STAGING_CHILD"] = "1"
        process.environment = environment
        let input = Pipe()
        process.standardInput = input
        try process.run()
        let context = StagingChildInput(
            support: support, key: key, parent: parent, child: process.processIdentifier, published: published,
            placementAudio: placementAudio, placementSecret: placementSecret, activationPhase: activationPhase)
        try input.fileHandleForWriting.write(contentsOf: JSONEncoder().encode(context))
        try input.fileHandleForWriting.close()
        process.waitUntilExit()
        try #require(process.terminationReason == .uncaughtSignal && process.terminationStatus == SIGKILL)
        let child = try #require(Int32(try String(contentsOf: checkpoint, encoding: .utf8)))
        try #require(child == process.processIdentifier && child != parent)
    }

    @Test(.enabled(if: SwiftPMRunner.isActive, "kills a SwiftPM test child; make release-fixtures SUITE=relocation"))
    func recognizesReadyAfterThePublishingProcessDies() async throws {
        try await withCommittedWAL { fixture, key, _, _ in
            let workspace = fixture.support.appending(path: "relocation-workspace")
            try privateDirectory(workspace)
            let original = try sourceState(fixture.root)
            try killPrivateStager(support: fixture.support, key: key, published: true)
            let ready = workspace.appending(path: "ready")
            let wrapper = workspace.appending(path: "pending")
            try #require(try FileManager.default.contentsOfDirectory(atPath: wrapper.path).isEmpty)
            let before = try sourceState(ready)
            func inode(_ url: URL) throws -> NSNumber {
                try #require(try FileManager.default.attributesOfItem(atPath: url.path)[.systemFileNumber] as? NSNumber)
            }
            let directoryInode = try inode(ready)
            let databaseInode = try inode(ready.appending(path: "halo.db"))
            let source = try relocationSource(fixture)
            for _ in 0..<2 {
                let observed = try ShippingStagingWorkspace.withRecognizedReady(from: source, in: workspace, key: key) {
                    try Data(contentsOf: $0)
                }
                #expect(observed == before["halo.db"]?.bytes)
            }
            #expect(try FileManager.default.contentsOfDirectory(atPath: wrapper.path).isEmpty)
            #expect(try inode(ready) == directoryInode)
            #expect(try inode(ready.appending(path: "halo.db")) == databaseInode)
            #expect(try sourceState(ready) == before)
            #expect(try sourceState(fixture.root) == original)
        }
    }

    @Test func recognizesANormallyPublishedReadyOnlyWhileAllThreeLeasesAreHeld() async throws {
        try await withCommittedWAL { fixture, key, id, _ in
            let workspace = fixture.support.appending(path: "relocation-workspace")
            try privateDirectory(workspace)
            let source = try relocationSource(fixture)
            let database = try ShippingStagingWorkspace.stage(from: source, in: workspace, key: key)
            let ready = database.deletingLastPathComponent()
            let original = try sourceState(fixture.root)
            let before = try sourceState(ready)
            let holder = try ChildLease(root: ready)
            try #require(holder.status == "held")
            #expect(throws: POSIXError(.EWOULDBLOCK)) {
                try ShippingStagingWorkspace.withRecognizedReady(from: source, in: workspace, key: key) { _ in
                    Issue.record("A busy stage reached the reader")
                }
            }
            try holder.finish()
            let text = try ShippingStagingWorkspace.withRecognizedReady(from: source, in: workspace, key: key) {
                snapshot in
                #expect(snapshot == database)
                for root in [fixture.root, workspace, ready] {
                    let probe = try ChildLease(root: root)
                    #expect(probe.status == "busy")
                    try probe.finish()
                }
                let queue = try connection(snapshot, key: key)
                defer { try? queue.close() }
                return try queue.read {
                    try String.fetchOne($0, sql: "SELECT raw_text FROM dictation WHERE id = ?", arguments: [id])
                }
            }
            #expect(text == "WAL-only relocation marker")
            #expect(try sourceState(ready) == before)
            #expect(try sourceState(fixture.root) == original)
            #expect(try FileManager.default.contentsOfDirectory(atPath: workspace.path) == ["ready"])
        }
    }

    @Test func rejectsForeignUnsealedOrSubstitutedReadyWithoutTouchingIt() async throws {
        try await withCommittedWAL { fixture, key, _, _ in
            let manager = FileManager.default
            let workspace = fixture.support.appending(path: "relocation-workspace")
            try privateDirectory(workspace)
            let source = try relocationSource(fixture)
            let ready = try ShippingStagingWorkspace.stage(from: source, in: workspace, key: key)
                .deletingLastPathComponent()
            let original = try sourceState(ready)
            func refuse(_ root: URL, _ providedKey: Data) {
                #expect(throws: StoreError.invalidPath) {
                    try ShippingStagingWorkspace.withRecognizedReady(from: source, in: root, key: providedKey) { _ in
                        Issue.record("An ambiguous stage reached the reader")
                    }
                }
            }
            refuse(workspace, Data(repeating: 0, count: key.count))
            let unownedSource = fixture.root.appending(path: "unrecognized-after-inventory")
            try Data([0xff]).write(to: unownedSource)
            refuse(workspace, key)
            #expect(try Data(contentsOf: unownedSource) == Data([0xff]))
            try manager.removeItem(at: unownedSource)
            let wrong = StoreFixture(bundleIdentifier: Self.productionID)
            defer { wrong.remove() }
            try makeInventoryFixture(wrong)
            #expect(throws: StoreError.invalidPath) {
                try ShippingStagingWorkspace.withRecognizedReady(from: relocationSource(wrong), in: workspace, key: key)
                { _ in
                    Issue.record("A different source reached the reader")
                }
            }
            let pending = workspace.appending(path: "pending")
            try privateDirectory(pending)
            refuse(workspace, key)
            #expect(try manager.contentsOfDirectory(atPath: pending.path).isEmpty)
            try manager.removeItem(at: pending)
            let unknown = ready.appending(path: "unknown")
            try manager.createSymbolicLink(at: unknown, withDestinationURL: fixture.databaseURL)
            refuse(workspace, key)
            #expect(try manager.destinationOfSymbolicLink(atPath: unknown.path) == fixture.databaseURL.path)
            try manager.removeItem(at: unknown)
            let other = fixture.support.appending(path: "second")
            try privateDirectory(other)
            let otherWorkspace = other.appending(path: "relocation-workspace")
            try privateDirectory(otherWorkspace)
            let moved = otherWorkspace.appending(path: "ready")
            try manager.moveItem(at: ready, to: moved)
            refuse(otherWorkspace, key)
            try manager.copyItem(at: moved, to: ready)
            refuse(workspace, key)
            #expect(try sourceState(ready) == original)
            try manager.removeItem(at: ready)
            try manager.moveItem(at: moved, to: ready)
            let attribute = "io.github.camkeith.halo.private-ready-v1"
            let size = getxattr(ready.path, attribute, nil, 0, 0, 0)
            try #require((1...4096).contains(size))
            var data = Data(count: size)
            let count = data.withUnsafeMutableBytes { getxattr(ready.path, attribute, $0.baseAddress, size, 0, 0) }
            try #require(count == size)
            var object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
            object["signature"] = Data(repeating: 0, count: 32).base64EncodedString()
            let forged = try JSONSerialization.data(withJSONObject: object)
            let result = forged.withUnsafeBytes {
                setxattr(ready.path, attribute, $0.baseAddress, $0.count, 0, XATTR_REPLACE)
            }
            guard result == 0 else { throw StoreError.fileSystem }
            refuse(workspace, key)
            guard removexattr(ready.path, attribute, 0) == 0 else { throw StoreError.fileSystem }
            refuse(workspace, key)
            #expect(try sourceState(ready) == original)
        }
    }

    @Test func refusesChangedReadyCiphertextAndSourceWALAfterReinventory() async throws {
        try await withCommittedWAL { fixture, key, _, _ in
            let manager = FileManager.default
            let leaf = UUID().uuidString.lowercased() + ".haloaudio"
            let audio = "Audio/" + leaf
            try Data([0x48]).write(to: fixture.root.appending(path: audio))
            for path in ["halo.db", "recovery.bin", audio] {
                let parent = fixture.support.appending(path: UUID().uuidString)
                try privateDirectory(parent)
                let workspace = parent.appending(path: "relocation-workspace")
                try privateDirectory(workspace)
                let source = try relocationSource(fixture)
                let ready = try ShippingStagingWorkspace.stage(from: source, in: workspace, key: key)
                    .deletingLastPathComponent()
                let file = ready.appending(path: path)
                let writer = try FileHandle(forWritingTo: file)
                try writer.write(contentsOf: Data([0x45]))
                try writer.close()
                let changed = try sourceState(ready)
                #expect(throws: StoreError.invalidPath) {
                    try ShippingStagingWorkspace.withRecognizedReady(from: source, in: workspace, key: key) { _ in
                        Issue.record("Modified ciphertext reached the reader")
                    }
                }
                #expect(try sourceState(ready) == changed)
            }
            let workspace = fixture.support.appending(path: "relocation-workspace")
            try privateDirectory(workspace)
            _ = try ShippingStagingWorkspace.stage(from: relocationSource(fixture), in: workspace, key: key)
            let ready = workspace.appending(path: "ready")
            let before = try sourceState(ready)
            let wal = fixture.root.appending(path: "halo.db-wal")
            let inode = try #require(try manager.attributesOfItem(atPath: wal.path)[.systemFileNumber] as? NSNumber)
            let prior = try Data(contentsOf: wal)
            let queue = try connection(fixture.databaseURL, key: key, readonly: false)
            try queue.write { try $0.execute(sql: "UPDATE dictation SET raw_text = 'advanced'") }
            try queue.close()
            try #require(try Data(contentsOf: wal) != prior)
            try #require(try manager.attributesOfItem(atPath: wal.path)[.systemFileNumber] as? NSNumber == inode)
            let changedSource = try sourceState(fixture.root)
            #expect(throws: StoreError.invalidPath) {
                try ShippingStagingWorkspace.withRecognizedReady(
                    from: relocationSource(fixture), in: workspace, key: key
                ) { _ in
                    Issue.record("An older generation reached the reader")
                }
            }
            #expect(try sourceState(ready) == before)
            #expect(try sourceState(fixture.root) == changedSource)
        }
    }

    @Test(.enabled(if: SwiftPMRunner.isActive, "kills a SwiftPM test child; make release-fixtures SUITE=relocation"))
    func resumesExactPrecommitPlacementAfterTheMovingChildDies() async throws {
        let fixture = StoreFixture(bundleIdentifier: Self.productionID)
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        _ = try await store.walTruncateCounts()
        let id = UUID()
        try await beginJournal(store, id: id)
        try await appendInChunks(store, id: id, samples: sineSamples(AudioFile.samplesPerFrame))
        try await store.finishDictationJournal(id: id, text: textFields("precommit placement"))
        let db = try #require(await fixture.keys.databaseKey())
        let audio = try #require(await fixture.keys.audioKey())
        let secret = try #require(await fixture.keys.recoverySecret())
        let original = try sourceState(fixture.root)
        let destination = fixture.support.appending(path: "relocation-destination")
        try privateDirectory(destination)
        let workspace = destination.appending(path: "relocation-workspace")
        try privateDirectory(workspace)
        let readyDB = try ShippingStagingWorkspace.stage(from: relocationSource(fixture), in: workspace, key: db)
        let inode = try #require(
            try FileManager.default.attributesOfItem(atPath: readyDB.path)[.systemFileNumber] as? NSNumber)
        try killPrivateStager(
            support: fixture.support, key: db, published: false, placementAudio: audio, placementSecret: secret)
        let final = destination.appending(path: "HaloData.noindex")
        try #require(!FileManager.default.fileExists(atPath: readyDB.path))
        let before = try sourceState(final)
        let installed = MemoryKeyStore()
        await installed.saveDatabaseKey(db)
        let manager = FileManager.default
        let saved = fixture.support.appending(path: "original-placed")
        try manager.moveItem(at: final, to: saved)
        try manager.copyItem(at: saved, to: final)
        await installed.saveAudioKey(audio)
        await #expect(throws: StoreError.invalidPath) {
            try await ShippingStagingWorkspace.placeVerified(
                from: relocationSource(fixture), in: destination, keys: installed)
        }
        #expect(try sourceState(final) == before)
        try manager.removeItem(at: final)
        try manager.moveItem(at: saved, to: final)
        await installed.saveAudioKey(Data(repeating: 0, count: 32))
        await #expect(throws: StoreError.invalidAudio) {
            try await ShippingStagingWorkspace.placeVerified(
                from: relocationSource(fixture), in: destination, keys: installed)
        }
        #expect(try sourceState(final) == before)
        // Without a pending secret the matching audio key must authenticate the sealed recording itself.
        await installed.saveAudioKey(audio)
        let placed = try await ShippingStagingWorkspace.placeVerified(
            from: relocationSource(fixture), in: destination, keys: installed)
        #expect(placed.path == final.appending(path: "halo.db").path)
        #expect(try FileManager.default.attributesOfItem(atPath: placed.path)[.systemFileNumber] as? NSNumber == inode)
        #expect(try sourceState(final) == before)
        #expect(try sourceState(fixture.root) == original)
        #expect(!FileManager.default.fileExists(atPath: destination.appending(path: "storage-layout-v1").path))
        #expect(await installed.databaseKey() == db)
        #expect(await installed.audioKey() == audio)
        await store.close()
    }

    @Test func placementPreservesAnIncompleteFirstJournalFrameOnlyWithIndependentPairEvidence() async throws {
        enum Case { case envelope, peerRecording, unproven, badTag }
        for testCase: Case in [.envelope, .peerRecording, .unproven, .badTag] {
            let fixture = StoreFixture(bundleIdentifier: Self.productionID)
            defer { fixture.remove() }
            let store = fixture.store()
            try await store.open()
            let id = UUID()
            let samples = sineSamples(AudioFile.samplesPerFrame)
            try await beginJournal(store, id: id)
            try await appendInChunks(store, id: id, samples: samples)
            let recording = try #require(try await store.dictation(id: LocalStore.key(id))?.recordingID)
            if testCase == .peerRecording {
                let peer = UUID()
                try await beginJournal(store, id: peer)
                try await appendInChunks(store, id: peer, samples: samples)
                try await store.finishDictationJournal(id: peer, text: textFields("independent recording"))
            }
            await store.close()
            let path = "Staging/" + recording + ".haloaudio"
            let journal = fixture.root.appending(path: path)
            var bytes = try Data(contentsOf: journal)
            try #require(
                bytes.count == AudioFile.headerLength + AudioFile.frameLength(samples: AudioFile.samplesPerFrame))
            if testCase == .badTag {
                bytes[bytes.count - 1] ^= 1
            } else {
                bytes = Data(bytes.prefix(AudioFile.headerLength + (testCase == .envelope ? 3 : 44)))
            }
            try bytes.write(to: journal)
            let before = try sourceState(fixture.root)
            let destination = fixture.support.appending(path: "relocation-destination")
            let workspace = destination.appending(path: "relocation-workspace")
            try privateDirectory(destination)
            try privateDirectory(workspace)
            let source = try relocationSource(fixture)
            let db = try #require(await fixture.keys.databaseKey())
            let keys = MemoryKeyStore()
            await keys.saveDatabaseKey(db)
            await keys.saveAudioKey(try #require(await fixture.keys.audioKey()))
            if testCase == .envelope || testCase == .badTag {
                await keys.saveRecoverySecret(try #require(await fixture.keys.recoverySecret()))
            }
            _ = try ShippingStagingWorkspace.stage(from: source, in: workspace, key: db)
            if testCase == .badTag || testCase == .unproven {
                let expected: StoreError = testCase == .badTag ? .invalidAudio : .wrongKey
                await #expect(throws: expected) {
                    try await ShippingStagingWorkspace.placeVerified(from: source, in: destination, keys: keys)
                }
                #expect(try Data(contentsOf: workspace.appending(path: "ready/" + path)) == bytes)
                #expect(!FileManager.default.fileExists(atPath: destination.appending(path: "HaloData.noindex").path))
            } else {
                let placed = try await ShippingStagingWorkspace.placeVerified(from: source, in: destination, keys: keys)
                #expect(try Data(contentsOf: placed.deletingLastPathComponent().appending(path: path)) == bytes)
            }
            #expect(try sourceState(fixture.root) == before)
        }
    }

    private func fixtureAccess(database: Data, audio: Data) throws -> ShippingKeyPairAuthority.Access {
        let owner = ShippingKeyPairAuthority()
        try owner.replace { try .init(database: database, audio: audio) }
        return try owner.access()
    }

    @Test func activationRefusesKeysAssembledAcrossGenerations() async throws {
        try await withPrecommitFixture { _, source, destination, keys, _ in
            let database = try #require(await keys.databaseKey())
            let audio = try #require(await keys.audioKey())
            let owner = ShippingKeyPairAuthority()
            let first = try ShippingKeyPairAuthority.Pair(database: database, audio: Data(repeating: 0, count: 32))
            let second = try ShippingKeyPairAuthority.Pair(database: Data(repeating: 0, count: 32), audio: audio)
            for (pair, failure) in [(first, StoreError.wrongKey), (second, .invalidPath)] {
                try owner.replace { pair }
                await #expect(throws: failure) {
                    try await ShippingStagingWorkspace.activate(
                        in: destination, access: owner.access(), recoverySecret: keys.recoverySecret,
                        source: {
                            #expect(throws: ShippingKeyPairAuthority.Failure.busy) { try owner.replace { second } }
                            return source
                        })
                }
            }
        }
    }

    private func expectDeniedActivation(
        _ failure: ShippingKeyPairAuthority.Failure, in destination: URL,
        access: () throws -> ShippingKeyPairAuthority.Access
    ) async {
        var writerStarts = 0
        await #expect(throws: failure) {
            _ = try await ShippingStagingWorkspace.activate(
                in: destination, access: access(),
                recoverySecret: {
                    Issue.record("Denied activation requested the pending secret")
                    return nil
                },
                source: {
                    Issue.record("Denied activation inventoried the source")
                    throw StoreError.invalidPath
                },
                checkpoint: { _ in Issue.record("Denied activation reached a receipt checkpoint") })
            writerStarts += 1
        }
        #expect(writerStarts == 0)
    }

    @Test func activationRefusesUnavailableAndStaleAuthorityBeforeSourceAccess() async throws {
        try await withPrecommitFixture { _, _, destination, keys, _ in
            let owner = ShippingKeyPairAuthority()
            let database = try #require(await keys.databaseKey())
            let audio = try #require(await keys.audioKey())
            let complete = try ShippingKeyPairAuthority.Pair(database: database, audio: audio)
            await expectDeniedActivation(.absent, in: destination, access: owner.access)
            try owner.setLocked(true)
            await expectDeniedActivation(.locked, in: destination, access: owner.access)
            try owner.setLocked(false)
            await expectDeniedActivation(.absent, in: destination, access: owner.access)
            try owner.replace { complete }
            let original = try owner.access()
            try owner.setLocked(true)
            await expectDeniedActivation(.locked, in: destination, access: { original })
            try owner.setLocked(false)
            #expect(throws: ShippingKeyPairAuthority.Failure.stale) {
                try owner.replace {
                    try owner.replace { complete }
                    return complete
                }
            }
            await expectDeniedActivation(.stale, in: destination, access: { original })
            #expect(!FileManager.default.fileExists(atPath: destination.appending(path: "HaloData.noindex").path))
        }
    }

    @Test func activationPinsTheLastCompleteGenerationThroughReceiptBarriers() async throws {
        try await withPrecommitFixture(activated: true) { _, source, destination, keys, _ in
            let owner = ShippingKeyPairAuthority()
            let database = try #require(await keys.databaseKey())
            let audio = try #require(await keys.audioKey())
            let complete = try ShippingKeyPairAuthority.Pair(database: database, audio: audio)
            let other = try ShippingKeyPairAuthority.Pair(database: Data(repeating: 1, count: 32), audio: audio)
            try owner.replace { complete }
            let original = try owner.access()
            #expect(throws: StoreError.fileSystem) {
                try owner.replace {
                    // Simulate an interrupted read of the candidate's second key.
                    throw StoreError.fileSystem
                }
            }
            #expect(throws: StoreError.wrongKey) {
                try owner.replace { try .init(database: other.database, audio: Data()) }
            }
            let (preparing, candidateReady) = AsyncStream<Void>.makeStream()
            let allowCommit = DispatchSemaphore(value: 0)
            let attempted = DispatchSemaphore(value: 0)
            DispatchQueue.global().async {
                defer {
                    candidateReady.finish()
                    attempted.signal()
                }
                #expect(throws: ShippingKeyPairAuthority.Failure.busy) {
                    try owner.replace {
                        candidateReady.yield(())
                        try #require(
                            allowCommit.wait(timeout: .now() + waitLimit(.seconds(20)) / .seconds(1)) == .success)
                        return other
                    }
                }
            }
            defer { allowCommit.signal() }
            var ready = preparing.makeAsyncIterator()
            try #require(await ready.next() != nil)
            var secretReads = 0
            var sourceReads = 0
            var attempts: [ShippingStagingWorkspace.ActivationStep] = []
            for _ in 0..<2 {
                _ = try await ShippingStagingWorkspace.activate(
                    in: destination, access: original,
                    recoverySecret: {
                        secretReads += 1
                        return await keys.recoverySecret()
                    },
                    source: {
                        sourceReads += 1
                        return source
                    },
                    checkpoint: { step in
                        guard [.willPublish, .published, .syncParent, .syncDevice].contains(step) else { return }
                        if step == .willPublish {
                            allowCommit.signal()
                            try #require(
                                attempted.wait(timeout: .now() + waitLimit(.seconds(20)) / .seconds(1)) == .success)
                        }
                        #expect(throws: ShippingKeyPairAuthority.Failure.busy) { try owner.replace { other } }
                        attempts.append(step)
                    })
            }
            #expect(attempts == [.willPublish, .published, .syncParent, .syncDevice, .syncParent, .syncDevice])
            #expect(secretReads == 1 && sourceReads == 1)
            try owner.replace { other }
            await #expect(throws: ShippingKeyPairAuthority.Failure.stale) {
                try await ShippingStagingWorkspace.activate(
                    in: destination, access: original,
                    recoverySecret: {
                        Issue.record("Stale access read a secret")
                        return nil
                    },
                    source: {
                        Issue.record("Stale access inventoried a source")
                        return source
                    })
            }
        }
    }

    @Test func committedWriterKeepsReceiptAndLibraryLeasesThroughOpen() async throws {
        try await withPrecommitFixture(activated: true) { _, source, destination, keys, _ in
            let database = try #require(await keys.databaseKey())
            let audio = try #require(await keys.audioKey())
            let pair = try ShippingKeyPairAuthority.Pair(database: database, audio: audio)
            let authority = ShippingKeyPairAuthority()
            try authority.replace { pair }
            let access = try authority.access()
            let location = try await ShippingStagingWorkspace.activate(
                in: destination, access: access, recoverySecret: keys.recoverySecret, source: { source })
            let library = location.deletingLastPathComponent()
            let receipt = destination.appending(path: ShippingActivationReceipt.name)
            let receiptBytes = try Data(contentsOf: receipt)
            let recovery = library.appending(path: "recovery.bin")
            let envelope = try Data(contentsOf: recovery)
            try FileManager.default.removeItem(at: recovery)
            var barriers: [ShippingStagingWorkspace.ActivationStep] = []
            let store = try await ShippingStagingWorkspace.openCommittedStore(
                in: destination, access: access,
                checkpoint: { step in
                    barriers.append(step)
                    #expect(throws: ShippingKeyPairAuthority.Failure.busy) { try authority.replace { pair } }
                    #expect(throws: POSIXError(.EWOULDBLOCK)) { _ = try ShippingLibraryLease.open(at: destination) }
                    #expect(throws: POSIXError(.EWOULDBLOCK)) { _ = try ShippingLibraryLease.open(at: library) }
                })
            #expect(barriers == [.syncParent, .syncDevice])
            #expect(await store.root.path == library.path)
            #expect(try await store.withDatabase { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM dictation") } == 1)
            #expect(await store.audioKey == audio)
            #expect(!FileManager.default.fileExists(atPath: recovery.path))
            #expect(throws: POSIXError(.EWOULDBLOCK)) { _ = try ShippingLibraryLease.open(at: library) }
            _ = try ShippingLibraryLease.open(at: destination)
            await #expect(throws: StoreError.recoveryRequired) {
                try await store.insertNote(title: "Unconfirmed", body: "fixture", createdAt: Date())
            }
            try envelope.write(to: recovery, options: .atomic)
            // The write takes its mode from the process's umask, which other stores change while they open.
            guard chmod(recovery.path, 0o600) == 0 else { throw StoreError.fileSystem }
            let secret = try #require(await keys.recoverySecret())
            try await store.confirmVaultRecovery(key: RecoverySecret.text(from: secret))
            let note = try await store.insertNote(title: "Admitted writer", body: "fixture", createdAt: Date())
            await store.close()
            _ = try ShippingLibraryLease.open(at: library)
            let beforeRefusedReopen = try sourceState(library)
            await #expect(throws: StoreError.notOpen) { try await store.open() }
            await #expect(throws: StoreError.notOpen) { try await store.unlock(secret: Data()) }
            #expect(try sourceState(library) == beforeRefusedReopen)

            try await access.withPair { installed in
                let parent = try ShippingLibraryLease.open(at: destination)
                defer { withExtendedLifetime(parent) {} }
                let activation = try ShippingActivationReceipt(
                    parent: parent.library, destination: destination, pair: installed,
                    mount: ShippingActivationReceipt.Mount.observe(parent.library))
                let admission = try #require(
                    try activation.committed(sync: ShippingActivationReceipt.sync, checkpoint: { _ in }))
                let reopened = try await LocalStore.openCommitted(admission)
                #expect(
                    try await reopened.withDatabase {
                        try String.fetchOne($0, sql: "SELECT title FROM note WHERE id = ?", arguments: [note])
                    } == "Admitted writer")
                await #expect(throws: StoreError.notOpen) {
                    _ = try await LocalStore.openCommitted(admission)
                }
                await reopened.close()
                _ = try ShippingLibraryLease.open(at: library)
                await #expect(throws: StoreError.notOpen) {
                    _ = try await LocalStore.openCommitted(admission)
                }
            }
            #expect(try Data(contentsOf: receipt) == receiptBytes)
        }
    }

    @Test func committedWriterRefusesMissingOrForeignReceiptWithoutWriting() async throws {
        try await withPrecommitFixture(activated: true) { _, source, destination, keys, access in
            let location = try await ShippingStagingWorkspace.activate(
                in: destination, access: access, recoverySecret: keys.recoverySecret, source: { source })
            let library = location.deletingLastPathComponent()
            let receipt = destination.appending(path: ShippingActivationReceipt.name)
            let saved = destination.appending(path: "original-receipt")
            let manager = FileManager.default
            let before = try sourceState(library)
            try manager.moveItem(at: receipt, to: saved)

            await #expect(throws: StoreError.invalidPath) {
                _ = try await ShippingStagingWorkspace.openCommittedStore(
                    in: destination, access: access)
            }
            #expect(!manager.fileExists(atPath: receipt.path))
            #expect(try sourceState(library) == before)

            try manager.copyItem(at: saved, to: receipt)
            let foreign = try Data(contentsOf: receipt)
            await #expect(throws: StoreError.invalidPath) {
                _ = try await ShippingStagingWorkspace.openCommittedStore(
                    in: destination, access: access)
            }
            #expect(try Data(contentsOf: receipt) == foreign)
            #expect(mode(of: receipt) == 0o600)
            #expect(try sourceState(library) == before)

            try manager.removeItem(at: receipt)
            try manager.moveItem(at: saved, to: receipt)
        }
    }

    @Test func committedWriterRefusesReplacedLibraryOrDatabaseAtTheLastBarrier() async throws {
        for replaceLibrary in [true, false] {
            try await withPrecommitFixture(activated: true) { _, source, destination, keys, access in
                let location = try await ShippingStagingWorkspace.activate(
                    in: destination, access: access, recoverySecret: keys.recoverySecret, source: { source })
                let library = location.deletingLastPathComponent()
                let receipt = destination.appending(path: ShippingActivationReceipt.name)
                let receiptBytes = try Data(contentsOf: receipt)
                let manager = FileManager.default
                var replaced: [String: FileState]?
                await #expect(throws: StoreError.invalidPath) {
                    _ = try await ShippingStagingWorkspace.openCommittedStore(
                        in: destination, access: access,
                        checkpoint: { step in
                            guard step == .syncDevice else { return }
                            let original = replaceLibrary ? library : location
                            let other = destination.appending(path: "displaced")
                            try manager.moveItem(at: original, to: other)
                            try manager.copyItem(at: other, to: original)
                            replaced = try sourceState(library)
                        })
                }
                #expect(try sourceState(library) == (try #require(replaced)))
                #expect(try Data(contentsOf: receipt) == receiptBytes)
                _ = try ShippingLibraryLease.open(at: destination)
                _ = try ShippingLibraryLease.open(at: library)
            }
        }
    }

    @Test func committedWriterRefusesUnsafeLeavesAndDenialsWithoutWriting() async throws {
        try await withPrecommitFixture(activated: true) { _, source, destination, keys, _ in
            let database = try #require(await keys.databaseKey())
            let audio = try #require(await keys.audioKey())
            let pair = try ShippingKeyPairAuthority.Pair(database: database, audio: audio)
            let authority = ShippingKeyPairAuthority()
            try authority.replace { pair }
            let access = try authority.access()
            let location = try await ShippingStagingWorkspace.activate(
                in: destination, access: access, recoverySecret: keys.recoverySecret, source: { source })
            let library = location.deletingLastPathComponent()
            let receipt = destination.appending(path: ShippingActivationReceipt.name)
            let receiptBytes = try Data(contentsOf: receipt)
            let before = try sourceState(library)
            let manager = FileManager.default
            let control = destination.appending(path: "foreign-data")
            let sentinel = Data([0x42])
            try sentinel.write(to: control)
            let wal = library.appending(path: "halo.db-wal")
            let recording = library.appending(path: "Audio/\(UUID().uuidString.lowercased()).haloaudio")
            for unsafe in [wal, recording] {
                try manager.createSymbolicLink(at: unsafe, withDestinationURL: control)
                await #expect(throws: StoreError.invalidPath) {
                    _ = try await ShippingStagingWorkspace.openCommittedStore(
                        in: destination, access: access)
                }
                #expect(try manager.destinationOfSymbolicLink(atPath: unsafe.path) == control.path)
                #expect(try Data(contentsOf: control) == sentinel)
                try manager.removeItem(at: unsafe)
            }

            let holder = try ChildLease(root: library)
            try #require(holder.status == "held")
            await #expect(throws: POSIXError(.EWOULDBLOCK)) {
                _ = try await ShippingStagingWorkspace.openCommittedStore(
                    in: destination, access: access)
            }
            try holder.finish()

            try authority.setLocked(true)
            await #expect(throws: ShippingKeyPairAuthority.Failure.locked) {
                _ = try await ShippingStagingWorkspace.openCommittedStore(
                    in: destination, access: access,
                    checkpoint: { _ in Issue.record("Locked authority reached a receipt barrier") })
            }
            try authority.setLocked(false)
            try authority.replace { pair }
            await #expect(throws: ShippingKeyPairAuthority.Failure.stale) {
                _ = try await ShippingStagingWorkspace.openCommittedStore(
                    in: destination, access: access,
                    checkpoint: { _ in Issue.record("Stale authority reached a receipt barrier") })
            }
            #expect(try sourceState(library) == before)
            #expect(try Data(contentsOf: receipt) == receiptBytes)
            _ = try ShippingLibraryLease.open(at: library)
        }
    }

    @Test(.enabled(if: SwiftPMRunner.isActive, "kills a SwiftPM test child; make release-fixtures SUITE=relocation"))
    func activationRestartsAtTemporaryAndPublishedReceiptCheckpoints() async throws {
        typealias Step = ShippingStagingWorkspace.ActivationStep
        for phase: Step in [.temporaryCreated, .temporarySynced, .published] {
            let fixture = StoreFixture(bundleIdentifier: Self.productionID)
            defer { fixture.remove() }
            let store = fixture.store()
            try await store.open()
            let id = try await store.insertDictation(
                rawText: "before activation", cleanedText: nil, bundleID: nil, createdAt: Date())
            await store.close()
            let original = try sourceState(fixture.root)
            let db = try #require(await fixture.keys.databaseKey())
            let audio = try #require(await fixture.keys.audioKey())
            let secret = try #require(await fixture.keys.recoverySecret())
            let destination = fixture.support.appending(path: "relocation-destination")
            let workspace = destination.appending(path: "relocation-workspace")
            try privateDirectory(destination)
            try privateDirectory(workspace)
            _ = try ShippingStagingWorkspace.stage(from: relocationSource(fixture), in: workspace, key: db)
            try killPrivateStager(
                support: fixture.support, key: db, published: false,
                placementAudio: audio, placementSecret: secret, activationPhase: phase)
            let access = try fixtureAccess(database: db, audio: audio)
            let receipt = destination.appending(path: "storage-layout-v1")
            let published = phase == .published
            #expect(FileManager.default.fileExists(atPath: receipt.path) == published)
            let manager = FileManager.default
            func inode(_ url: URL) throws -> NSNumber {
                let attributes = try manager.attributesOfItem(atPath: url.path)
                guard let number = attributes[.systemFileNumber] as? NSNumber else { throw StoreError.invalidPath }
                return number
            }
            let temporary = try manager.contentsOfDirectory(at: destination, includingPropertiesForKeys: nil).filter {
                ShippingActivationReceipt.isTemporary($0.lastPathComponent)
            }
            let originalInode: NSNumber
            if published {
                originalInode = try inode(receipt)
            } else {
                originalInode = try inode(try #require(temporary.first))
            }
            var reads = 0
            let selected = try await ShippingStagingWorkspace.activate(
                in: destination, access: access, recoverySecret: fixture.keys.recoverySecret,
                source: {
                    reads += 1
                    guard !published else { throw StoreError.invalidPath }
                    return try relocationSource(fixture)
                })
            #expect(reads == (published ? 0 : 1))
            #expect(selected.path == destination.appending(path: "HaloData.noindex/halo.db").path)
            #expect(mode(of: receipt) == 0o600)
            if phase == .temporaryCreated {
                #expect(try Data(contentsOf: try #require(temporary.first)).isEmpty)
                #expect(try inode(receipt) != originalInode)
            } else {
                #expect(try inode(receipt) == originalInode)
            }
            let marker = try Data(contentsOf: receipt)
            let queue = try connection(selected, key: db, readonly: false)
            try await queue.write {
                try $0.execute(sql: "UPDATE dictation SET raw_text = 'after activation' WHERE id = ?", arguments: [id])
            }
            try queue.close()
            let reopened = try await ShippingStagingWorkspace.activate(
                in: destination, access: access, recoverySecret: fixture.keys.recoverySecret,
                source: {
                    Issue.record("A committed receipt consulted the original source")
                    throw StoreError.invalidPath
                })
            #expect(reopened == selected)
            #expect(try Data(contentsOf: receipt) == marker)
            #expect(try sourceState(fixture.root) == original)
        }
    }

    @Test func activationStopsOnReceiptSyncErrorsAndRechecksPublishedBarriersWithoutSource() async throws {
        try await withPrecommitFixture(activated: true) { fixture, source, destination, keys, access in
            typealias Step = ShippingStagingWorkspace.ActivationStep
            let marker = destination.appending(path: "storage-layout-v1")
            let manager = FileManager.default
            var sourceCalls = 0
            for failure: Step in [.syncTemporary, .syncParent, .syncDevice] {
                let committedBeforeCall = manager.fileExists(atPath: marker.path)
                var events: [Step] = []
                await #expect(throws: StoreError.fileSystem) {
                    try await ShippingStagingWorkspace.activate(
                        in: destination, access: access, recoverySecret: keys.recoverySecret,
                        source: {
                            sourceCalls += 1
                            guard !committedBeforeCall else { throw StoreError.invalidPath }
                            return source
                        },
                        sync: { fd, step in
                            step == failure ? -1 : ShippingActivationReceipt.sync(fd, step)
                        },
                        checkpoint: { step in
                            events.append(step)
                            if step == .published {
                                for root in [
                                    fixture.root, destination, destination.appending(path: "relocation-workspace"),
                                    destination.appending(path: "HaloData.noindex"),
                                ] {
                                    let probe = try ChildLease(root: root)
                                    #expect(probe.status == "busy")
                                    try probe.finish()
                                }
                            }
                        })
                }
                #expect(events.last == failure)
                #expect(manager.fileExists(atPath: marker.path) == (failure != .syncTemporary))
                if committedBeforeCall { #expect(events == [.syncParent, .syncDevice]) }
            }
            #expect(sourceCalls == 2)
            let unchanged = try Data(contentsOf: marker)
            let offline = fixture.support.appending(path: "unavailable-original")
            let workspace = destination.appending(path: "relocation-workspace")
            let unused = fixture.support.appending(path: "unavailable-workspace")
            try manager.moveItem(at: fixture.root, to: offline)
            defer { try? manager.moveItem(at: offline, to: fixture.root) }
            try manager.moveItem(at: workspace, to: unused)
            defer { try? manager.moveItem(at: unused, to: workspace) }
            var recovered: [Step] = []
            let db = try await ShippingStagingWorkspace.activate(
                in: destination, access: access,
                recoverySecret: {
                    Issue.record("Committed receipt attempted pending secret access")
                    return nil
                },
                source: {
                    Issue.record("Committed receipt attempted legacy inventory")
                    throw StoreError.invalidPath
                }, checkpoint: { recovered.append($0) })
            #expect(db.path == destination.appending(path: "HaloData.noindex/halo.db").path)
            #expect(recovered == [.syncParent, .syncDevice])
            #expect(try Data(contentsOf: marker) == unchanged)
        }
    }

    // Independent wire-format oracle using stat and Foundation JSON, including the original private receipt.
    private func fixtureReceipt(
        in destination: URL, device: dev_t, volume: UUID?, database: Data, audio: Data
    ) throws -> Data {
        let version = volume == nil ? 1 : 2
        let header = Data("HALO_LAYOUT_V\(version)\n".utf8)
        var binding: [String: Any] = ["version": version]
        if let volume { binding["volume"] = volume.uuidString }
        let library = destination.appending(path: "HaloData.noindex")
        for (role, file) in [
            ("parent", destination), ("library", library), ("database", library.appending(path: "halo.db")),
            ("receipt", destination.appending(path: "storage-layout-v1")),
        ] {
            var info = stat()
            guard lstat(file.path, &info) == 0 else { throw StoreError.fileSystem }
            var object = [
                "inode": NSNumber(value: info.st_ino),
                "born": NSNumber(value: info.st_birthtimespec.tv_sec),
                "nanoseconds": NSNumber(value: info.st_birthtimespec.tv_nsec),
            ]
            if version == 1 { object["device"] = NSNumber(value: device) }
            binding[role] = object
        }
        let key = HKDF<SHA256>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: database), salt: audio,
            info: Data("io.github.camkeith.halo.storage-layout-v1".utf8), outputByteCount: 32)
        let encoded = try JSONSerialization.data(withJSONObject: binding, options: .sortedKeys)
        return header
            + Data(HMAC<SHA256>.authenticationCode(for: version == 1 ? encoded : header + encoded, using: key))
    }

    @Test func committedReceiptRecognizesAPFSObjectsAfterDeviceRenumbering() async throws {
        try await withPrecommitFixture(activated: true) { _, source, destination, keys, access in
            let volume = UUID()
            let first = try await ShippingStagingWorkspace.activate(
                in: destination, access: access, recoverySecret: keys.recoverySecret, source: { source },
                mount: { _ in .init(device: 11, volume: volume) })
            let receipt = destination.appending(path: ShippingActivationReceipt.name)
            let issued = try Data(contentsOf: receipt)
            func reopen(_ device: dev_t, _ uuid: UUID?) async throws -> URL {
                try await ShippingStagingWorkspace.activate(
                    in: destination, access: access,
                    recoverySecret: {
                        Issue.record("Committed receipt requested a secret")
                        return nil
                    },
                    source: {
                        Issue.record("Committed receipt requested its original source")
                        throw StoreError.invalidPath
                    },
                    mount: { _ in .init(device: device, volume: uuid) })
            }
            let selected = try await reopen(27, volume)
            #expect(selected == first)
            await #expect(throws: StoreError.invalidPath) { try await reopen(11, UUID()) }
            await #expect(throws: StoreError.invalidPath) { try await reopen(11, nil) }
            #expect(try Data(contentsOf: receipt) == issued)
            let database = try #require(await keys.databaseKey())
            let audio = try #require(await keys.audioKey())
            #expect(
                issued
                    == (try fixtureReceipt(
                        in: destination, device: 11, volume: volume, database: database, audio: audio)))
            let legacy = try fixtureReceipt(in: destination, device: 11, volume: nil, database: database, audio: audio)
            func writeInPlace(_ bytes: Data) throws {
                let handle = try FileHandle(forWritingTo: receipt)
                defer { try? handle.close() }
                try handle.write(contentsOf: bytes)
            }
            try writeInPlace(legacy)
            let old = try await reopen(11, nil)
            #expect(old == first)
            await #expect(throws: StoreError.invalidPath) { try await reopen(27, volume) }
            #expect(try Data(contentsOf: receipt) == legacy)
            var unknown = legacy
            unknown["HALO_LAYOUT_V".utf8.count] = 0x33
            try writeInPlace(unknown)
            await #expect(throws: StoreError.invalidPath) { try await reopen(11, volume) }
            #expect(try Data(contentsOf: receipt) == unknown)
        }
    }

    @Test func activationPreservesForeignReceiptsAndRefusesSubstitutedDestinations() async throws {
        try await withPrecommitFixture(activated: true) { fixture, source, destination, keys, access in
            let manager = FileManager.default
            let marker = destination.appending(path: "storage-layout-v1")
            let final = destination.appending(path: "HaloData.noindex")
            let db = final.appending(path: "halo.db")
            let saved = fixture.support.appending(path: "saved")
            let sentinel = Data("foreign receipt".utf8)
            var sourceCalls = 0
            func rejected(_ installed: ShippingKeyPairAuthority.Access) async {
                await #expect(throws: StoreError.invalidPath) {
                    try await ShippingStagingWorkspace.activate(
                        in: destination, access: installed, recoverySecret: keys.recoverySecret,
                        source: {
                            sourceCalls += 1
                            return source
                        })
                }
            }
            try manager.createSymbolicLink(at: marker, withDestinationURL: fixture.databaseURL)
            await rejected(access)
            #expect(try manager.destinationOfSymbolicLink(atPath: marker.path) == fixture.databaseURL.path)
            try manager.removeItem(at: marker)
            await #expect(throws: StoreError.fileSystem) {
                try await ShippingStagingWorkspace.activate(
                    in: destination, access: access, recoverySecret: keys.recoverySecret,
                    source: { source },
                    checkpoint: {
                        if $0 == .willPublish { try sentinel.write(to: marker, options: .withoutOverwriting) }
                    })
            }
            #expect(try Data(contentsOf: marker) == sentinel)
            await rejected(access)
            #expect(try Data(contentsOf: marker) == sentinel)
            try manager.removeItem(at: marker)
            _ = try await ShippingStagingWorkspace.activate(
                in: destination, access: access, recoverySecret: keys.recoverySecret, source: { source })
            let authentic = try Data(contentsOf: marker)
            let badKey = Data(repeating: 0, count: 32)
            let database = try #require(await keys.databaseKey())
            let audio = try #require(await keys.audioKey())
            await rejected(try fixtureAccess(database: database, audio: badKey))
            await rejected(try fixtureAccess(database: badKey, audio: audio))
            #expect(try Data(contentsOf: marker) == authentic)
            try manager.linkItem(at: marker, to: saved)
            await rejected(access)
            try manager.removeItem(at: saved)
            for item in [marker, db, final] {
                try manager.moveItem(at: item, to: saved)
                try manager.copyItem(at: saved, to: item)
                await rejected(access)
                try manager.removeItem(at: item)
                try manager.moveItem(at: saved, to: item)
            }
            let writer = try FileHandle(forWritingTo: marker)
            var tampered = authentic
            tampered[tampered.count - 1] ^= 1
            try writer.write(contentsOf: tampered)
            try writer.close()
            await rejected(access)
            #expect(try Data(contentsOf: marker) == tampered)
            #expect(sourceCalls == 0)
        }
    }

    private func withPrecommitFixture(
        activated: Bool = false,
        _ body: (StoreFixture, ShippingRelocationSource, URL, MemoryKeyStore, ShippingKeyPairAuthority.Access)
            async throws -> Void
    ) async throws {
        let fixture = StoreFixture(bundleIdentifier: Self.productionID)
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let id = UUID()
        try await beginJournal(store, id: id)
        try await appendInChunks(store, id: id, samples: sineSamples(AudioFile.samplesPerFrame))
        try await store.finishDictationJournal(id: id, text: textFields("placement fixture"))
        await store.close()
        let original = try sourceState(fixture.root)
        let db = try #require(await fixture.keys.databaseKey())
        let audio = try #require(await fixture.keys.audioKey())
        let secret = try #require(await fixture.keys.recoverySecret())
        let installed = MemoryKeyStore()
        await installed.saveDatabaseKey(db)
        await installed.saveAudioKey(audio)
        await installed.saveRecoverySecret(secret)
        let destination = fixture.support.appending(path: "relocation-destination")
        try privateDirectory(destination)
        let workspace = destination.appending(path: "relocation-workspace")
        try privateDirectory(workspace)
        let source = try relocationSource(fixture)
        _ = try ShippingStagingWorkspace.stage(from: source, in: workspace, key: db)
        try await body(fixture, source, destination, installed, fixtureAccess(database: db, audio: audio))
        #expect(try sourceState(fixture.root) == original)
        #expect(await fixture.keys.databaseKey() == db)
        #expect(await fixture.keys.audioKey() == audio)
        #expect(await fixture.keys.recoverySecret() == secret)
        #expect(await installed.databaseKey() == db)
        #expect(await installed.audioKey() == audio)
        #expect(await installed.recoverySecret() == secret)
        #expect(
            FileManager.default.fileExists(atPath: destination.appending(path: "storage-layout-v1").path) == activated)
    }

    @Test(arguments: [false, true])
    func relocateAConfirmedLibraryWithNoAudio(stalePending: Bool) async throws {
        let fixture = StoreFixture(bundleIdentifier: Self.productionID)
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let database = try #require(await fixture.keys.databaseKey())
        let audio = try #require(await fixture.keys.audioKey())
        let secret = try #require(await fixture.keys.recoverySecret())
        let envelope = try Data(contentsOf: fixture.recoveryURL)
        try await store.durableWrite { db in
            try VaultRecoveryConfirmation.record(in: db, envelope: envelope, audioKey: audio)
            #expect(try VaultRecoveryConfirmation.verifies(in: db, envelope: envelope, audioKey: audio))
            #expect(try !VaultRecoveryConfirmation.verifies(in: db, envelope: Data(), audioKey: audio))
        }
        await store.close()
        await fixture.keys.retireRecoverySecret(matching: secret)
        if stalePending { await fixture.keys.saveRecoverySecret(Data(repeating: 0, count: 16)) }

        let destination = fixture.support.appending(path: "relocation-destination")
        let workspace = destination.appending(path: "relocation-workspace")
        try privateDirectory(destination)
        try privateDirectory(workspace)
        let source = try relocationSource(fixture)
        _ = try ShippingStagingWorkspace.stage(from: source, in: workspace, key: database)
        await fixture.keys.saveAudioKey(Data(repeating: 0, count: 32))
        await #expect(throws: stalePending ? StoreError.wrongRecoverySecret : .wrongKey) {
            try await ShippingStagingWorkspace.placeVerified(from: source, in: destination, keys: fixture.keys)
        }
        await fixture.keys.saveAudioKey(audio)
        let placed = try await ShippingStagingWorkspace.placeVerified(from: source, in: destination, keys: fixture.keys)
        #expect(FileManager.default.fileExists(atPath: placed.path))
    }

    @Test func precommitPlacementRejectsWrongKeysAndConflictingNames() async throws {
        try await withPrecommitFixture { fixture, source, destination, keys, _ in
            let manager = FileManager.default
            let ready = destination.appending(path: "relocation-workspace/ready")
            let final = destination.appending(path: "HaloData.noindex")
            let before = try sourceState(ready)
            let mixed = MemoryKeyStore()
            let db = try #require(await keys.databaseKey())
            let audio = try #require(await keys.audioKey())
            let secret = try #require(await keys.recoverySecret())
            await mixed.saveAudioKey(audio)
            await #expect(throws: StoreError.wrongKey) {
                try await ShippingStagingWorkspace.placeVerified(from: source, in: destination, keys: mixed)
            }
            await mixed.saveDatabaseKey(Data(repeating: 0, count: 32))
            await #expect(throws: StoreError.invalidPath) {
                try await ShippingStagingWorkspace.placeVerified(from: source, in: destination, keys: mixed)
            }
            await mixed.saveDatabaseKey(db)
            await mixed.saveRecoverySecret(secret)
            await mixed.saveAudioKey(Data(repeating: 0, count: 32))
            await #expect(throws: StoreError.wrongKey) {
                try await ShippingStagingWorkspace.placeVerified(from: source, in: destination, keys: mixed)
            }
            #expect(try sourceState(ready) == before)
            #expect(!manager.fileExists(atPath: final.path))
            for name in ["storage-layout-v1", "unknown", "HaloData.noindex"] {
                let foreign = destination.appending(path: name)
                let sentinel = Data([0x73])
                try sentinel.write(to: foreign, options: .withoutOverwriting)
                await #expect(throws: StoreError.invalidPath) {
                    try await ShippingStagingWorkspace.placeVerified(from: source, in: destination, keys: keys)
                }
                #expect(try Data(contentsOf: foreign) == sentinel)
                try manager.removeItem(at: foreign)
            }
            try manager.createSymbolicLink(at: final, withDestinationURL: fixture.root)
            await #expect(throws: StoreError.invalidPath) {
                try await ShippingStagingWorkspace.placeVerified(from: source, in: destination, keys: keys)
            }
            #expect(try manager.destinationOfSymbolicLink(atPath: final.path) == fixture.root.path)
            try manager.removeItem(at: final)
            let busy = try ChildLease(root: destination)
            try #require(busy.status == "held")
            await #expect(throws: POSIXError(.EWOULDBLOCK)) {
                try await ShippingStagingWorkspace.placeVerified(from: source, in: destination, keys: keys)
            }
            try busy.finish()
            try manager.moveItem(at: ready, to: final)
            // A valid ready seal without prior binding to this final slot cannot prove placement.
            await #expect(throws: StoreError.invalidPath) {
                try await ShippingStagingWorkspace.placeVerified(from: source, in: destination, keys: keys)
            }
            #expect(try sourceState(final) == before)
        }
    }

    @Test func precommitPlacementStopsAtEachFailedSyncAndResumesInOrder() async throws {
        try await withPrecommitFixture { _, source, destination, keys, _ in
            typealias Step = ShippingStagingWorkspace.PlacementStep
            let manager = FileManager.default
            let ready = destination.appending(path: "relocation-workspace/ready")
            let final = destination.appending(path: "HaloData.noindex")
            for failure: Step in [
                .syncFile, .syncDirectory, .syncPayload, .syncOldParent, .syncDestinationParent, .syncDevice,
            ] {
                var events: [Step] = []
                await #expect(throws: StoreError.fileSystem) {
                    try await ShippingStagingWorkspace.placeVerified(
                        from: source, in: destination, keys: keys,
                        sync: { fd, step in
                            if step == failure { return -1 }
                            return ShippingStagingWorkspace.syncForPlacement(fd, step)
                        }, checkpoint: { events.append($0) })
                }
                #expect(events.last == failure)
                let postMove: [Step] = [.syncOldParent, .syncDestinationParent, .syncDevice]
                let moved = postMove.contains(failure)
                #expect(manager.fileExists(atPath: final.path) == moved)
                #expect(manager.fileExists(atPath: ready.path) == !moved)
                #expect(!manager.fileExists(atPath: destination.appending(path: "storage-layout-v1").path))
            }
            var retry: [Step] = []
            let db = try await ShippingStagingWorkspace.placeVerified(
                from: source, in: destination, keys: keys, checkpoint: { retry.append($0) })
            #expect(db.path == final.appending(path: "halo.db").path)
            #expect(
                retry == [
                    .syncFile, .syncFile, .syncFile, .syncDirectory, .syncPayload, .syncOldParent,
                    .syncDestinationParent, .syncDevice,
                ])
        }
    }

    @Test func privatePlacementPreservesAFinalCreatedBeforeRename() async throws {
        try await withPrecommitFixture { _, source, destination, keys, _ in
            let manager = FileManager.default
            let final = destination.appending(path: "HaloData.noindex")
            let ready = destination.appending(path: "relocation-workspace/ready")
            let before = try sourceState(ready)
            let sentinel = Data([0xe4])
            await #expect(throws: StoreError.fileSystem) {
                try await ShippingStagingWorkspace.placeVerified(
                    from: source, in: destination, keys: keys,
                    checkpoint: { if $0 == .willPlace { try sentinel.write(to: final, options: .withoutOverwriting) } })
            }
            #expect(try Data(contentsOf: final) == sentinel)
            #expect(try sourceState(ready) == before)
            try manager.removeItem(at: final)
            var steps: [ShippingStagingWorkspace.PlacementStep] = []
            _ = try await ShippingStagingWorkspace.placeVerified(
                from: source, in: destination, keys: keys,
                checkpoint: { steps.append($0) })
            #expect(
                steps == [
                    .syncFile, .syncFile, .syncFile, .syncDirectory, .syncPayload, .willPlace, .placed,
                    .syncOldParent, .syncDestinationParent, .syncDevice,
                ])
        }
    }

    @Test func rejectsForeignBusyAndActivePrivateDestinations() async throws {
        try await withCommittedWAL { fixture, key, _, _ in
            let source = try relocationSource(fixture)
            let workspace = fixture.support.appending(path: "relocation-workspace")
            let manager = FileManager.default
            try privateDirectory(workspace)
            let holder = try ChildLease(root: workspace)
            try #require(holder.status == "held")
            #expect(throws: POSIXError(.EWOULDBLOCK)) {
                try ShippingStagingWorkspace.stage(from: source, in: workspace, key: key)
            }
            try holder.finish()
            #expect(try manager.contentsOfDirectory(atPath: workspace.path).isEmpty)

            for name in ["ready", "storage-layout-v1", "unrelated", "pending"] {
                let foreign = workspace.appending(path: name)
                try privateDirectory(foreign)
                let sentinel = foreign.appending(path: "preserve")
                try Data([0x73]).write(to: sentinel)
                #expect(throws: StoreError.invalidPath) {
                    try ShippingStagingWorkspace.stage(from: source, in: workspace, key: key)
                }
                #expect(try Data(contentsOf: sentinel) == Data([0x73]))
                try manager.removeItem(at: foreign)
            }

            let inside = fixture.root.appending(path: "relocation-workspace")
            try privateDirectory(inside)
            #expect(throws: StoreError.invalidPath) {
                try ShippingStagingWorkspace.stage(from: source, in: inside, key: key)
            }
            #expect(try manager.contentsOfDirectory(atPath: inside.path).isEmpty)
            try manager.removeItem(at: inside)
            let other = fixture.support.appending(path: "other-library")
            try privateDirectory(other)
            let active = other.appending(path: "relocation-workspace")
            try privateDirectory(active)
            let database = other.appending(path: "halo.db")
            try Data([0x17]).write(to: database)
            #expect(throws: StoreError.invalidPath) {
                try ShippingStagingWorkspace.stage(from: source, in: active, key: key)
            }
            #expect(try Data(contentsOf: database) == Data([0x17]))

            let app = fixture.root.deletingLastPathComponent()
            try manager.moveItem(at: app, to: workspace.appending(path: app.lastPathComponent))
            defer { try? manager.moveItem(at: workspace.appending(path: app.lastPathComponent), to: app) }
            #expect(throws: StoreError.invalidPath) {
                try ShippingStagingWorkspace.stage(from: source, in: workspace, key: key)
            }
            #expect(try manager.contentsOfDirectory(atPath: workspace.path) == [app.lastPathComponent])
        }
    }

    @Test func preservesAnAmbiguousInterruptedPrivateStage() async throws {
        try await withCommittedWAL { fixture, key, _, _ in
            let manager = FileManager.default
            let workspace = fixture.support.appending(path: "relocation-workspace")
            try privateDirectory(workspace)
            let leaf = UUID().uuidString.lowercased() + ".haloaudio"
            try Data([0x48]).write(to: fixture.root.appending(path: "Audio/" + leaf))
            let original = try sourceState(fixture.root)
            let source = try relocationSource(fixture)
            let pending = workspace.appending(path: "pending")
            let payload = pending.appending(path: "payload")
            let database = payload.appending(path: "halo.db")
            let foreign = payload.appending(path: "unrecognized")
            #expect(throws: StoreError.invalidPath) {
                try ShippingStagingWorkspace.stage(from: source, in: workspace, key: key) { step in
                    guard step == .copied else { return }
                    try Data([0x50]).write(to: foreign)
                }
            }
            func expectPreserved() throws {
                #expect(throws: StoreError.invalidPath) {
                    try ShippingStagingWorkspace.stage(from: source, in: workspace, key: key)
                }
                #expect(try Data(contentsOf: database) == original["halo.db"]?.bytes)
            }
            try expectPreserved()
            #expect(try Data(contentsOf: foreign) == Data([0x50]))
            try manager.removeItem(at: foreign)
            let wrong = StoreFixture(bundleIdentifier: Self.productionID)
            defer { wrong.remove() }
            try makeInventoryFixture(wrong)
            #expect(throws: StoreError.invalidPath) {
                try ShippingStagingWorkspace.stage(from: relocationSource(wrong), in: workspace, key: key)
            }
            let holder = try ChildLease(root: payload)
            try #require(holder.status == "held")
            #expect(throws: POSIXError(.EWOULDBLOCK)) {
                try ShippingStagingWorkspace.stage(from: source, in: workspace, key: key)
            }
            try holder.finish()
            let sidecar = payload.appending(path: "halo.db-journal")
            try manager.createSymbolicLink(at: sidecar, withDestinationURL: fixture.databaseURL)
            try expectPreserved()
            try manager.removeItem(at: sidecar)
            try manager.linkItem(at: fixture.databaseURL, to: sidecar)
            try expectPreserved()
            try manager.removeItem(at: sidecar)

            // Replacements have the same names, modes and bytes, including a copied xattr on the wrapper.
            for item in [payload.appending(path: "Audio"), payload, pending] {
                let saved = fixture.support.appending(path: "saved")
                try manager.moveItem(at: item, to: saved)
                try manager.copyItem(at: saved, to: item)
                try expectPreserved()
                try manager.removeItem(at: item)
                try manager.moveItem(at: saved, to: item)
            }
            let invalid = Data("unknown-claim".utf8)
            let set = invalid.withUnsafeBytes {
                setxattr(
                    pending.path, "io.github.camkeith.halo.private-stage-v1", $0.baseAddress, $0.count, 0, XATTR_REPLACE
                )
            }
            guard set == 0 else { throw StoreError.fileSystem }
            try expectPreserved()
            #expect(try sourceState(fixture.root) == original)
        }
    }

    @Test func refusesToSweepAReplacedCopiedDatabaseOnRetry() async throws {
        try await withCommittedWAL { fixture, key, _, _ in
            let source = try relocationSource(fixture)
            let workspace = fixture.support.appending(path: "relocation-workspace")
            try privateDirectory(workspace)
            let database = workspace.appending(path: "pending/payload/halo.db")
            let foreign = Data("other database".utf8)
            #expect(throws: StoreError.invalidPath) {
                try ShippingStagingWorkspace.stage(from: source, in: workspace, key: key) { step in
                    guard step == .copied else { return }
                    try foreign.write(to: database, options: .atomic)
                    guard chmod(database.path, 0o600) == 0 else { throw StoreError.fileSystem }
                }
            }
            #expect(throws: StoreError.invalidPath) {
                try ShippingStagingWorkspace.stage(from: source, in: workspace, key: key)
            }
            #expect(try Data(contentsOf: database) == foreign)
        }
    }

    @Test func privatePublicationPreservesAReadyDestinationCreatedDuringCopy() async throws {
        try await withCommittedWAL { fixture, key, _, _ in
            let audio = fixture.root.appending(path: "Audio/" + UUID().uuidString.lowercased() + ".haloaudio")
            try Data([0x48]).write(to: audio)
            let source = try relocationSource(fixture)
            let workspace = fixture.support.appending(path: "relocation-workspace")
            try privateDirectory(workspace)
            let abandoned = workspace.appending(path: ".prepare-" + UUID().uuidString.lowercased())
            try privateDirectory(abandoned)
            let skeleton = abandoned.appending(path: "payload")
            try privateDirectory(skeleton)
            try privateDirectory(skeleton.appending(path: "Staging"))
            // Collide at claim publication after the whole preparation has been recorded.
            let collision = workspace.appending(path: "pending")
            let marker = Data([0x64])
            #expect(throws: StoreError.fileSystem) {
                try ShippingStagingWorkspace.stage(from: source, in: workspace, key: key) { step in
                    guard step == .prepared else { return }
                    try marker.write(to: collision, options: .withoutOverwriting)
                }
            }
            #expect(try Data(contentsOf: collision) == marker)
            #expect(
                Set(try FileManager.default.contentsOfDirectory(atPath: workspace.path)) == [
                    abandoned.lastPathComponent, "pending",
                ])
            try FileManager.default.removeItem(at: collision)
            let ready = workspace.appending(path: "ready")
            let sentinel = ready.appending(path: "preserve")
            #expect(throws: StoreError.invalidPath) {
                try ShippingStagingWorkspace.stage(from: source, in: workspace, key: key) { step in
                    guard step == .copied else { return }
                    try privateDirectory(ready)
                    try Data([0x53]).write(to: sentinel)
                }
            }
            #expect(try Data(contentsOf: sentinel) == Data([0x53]))
            #expect(try FileManager.default.contentsOfDirectory(atPath: skeleton.path) == ["Staging"])
        }
    }

    private func privateDirectory(_ url: URL) throws {
        guard mkdir(url.path, 0o700) == 0 else { throw StoreError.fileSystem }
    }

    /// Waits up to 2 s until `url`'s backup exclusion attribute is `excluded`.
    private func awaitBackupExclusion(_ url: URL, excluded: Bool) throws {
        let deadline = ContinuousClock.now + waitLimit(.seconds(5))
        while ContinuousClock.now < deadline {
            if (try? ShippingDatabaseSnapshot.verifyBackupExclusion(url, expected: excluded)) != nil { return }
            usleep(10_000)
        }
        try ShippingDatabaseSnapshot.verifyBackupExclusion(url, expected: excluded)
    }

    @Test func verifiesRecordingBackupExclusionsOnThePrivateStage() async throws {
        try await withCommittedWAL { fixture, key, _, stage in
            for folder in ["Audio", "Staging"] {
                let name = "\(folder)/\(LocalStore.key(UUID())).haloaudio"
                try Data([0x48]).write(to: fixture.root.appending(path: name))
            }
            let original = try sourceState(fixture.root)
            let source = try relocationSource(fixture)
            let snapshot = try ShippingDatabaseSnapshot.stage(from: source, in: stage, key: key)
            for folder in ["Audio", "Staging"] {
                let directory = stage.appending(path: folder, directoryHint: .isDirectory)
                try awaitBackupExclusion(directory, excluded: true)
                let recordings = try FileManager.default.contentsOfDirectory(
                    at: directory, includingPropertiesForKeys: nil
                ).filter { !$0.lastPathComponent.hasPrefix(".") }
                try #require(recordings.count == 1)
                for recording in recordings {
                    try awaitBackupExclusion(recording, excluded: true)
                }
            }
            for included in [stage, snapshot, stage.appending(path: "recovery.bin")] {
                try ShippingDatabaseSnapshot.verifyBackupExclusion(included, expected: false)
            }
            try FileManager.default.removeItem(at: stage)

            for folder in ["Audio", "Staging"] {
                #expect(throws: StoreError.fileSystem) {
                    try ShippingDatabaseSnapshot.stage(from: source, in: stage, key: key) {
                        let published = stage.appending(path: folder, directoryHint: .isDirectory)
                        // This folder was never excluded, so the attribute the check reads is absent.
                        try FileManager.default.removeItem(at: published)
                        try FileManager.default.createDirectory(
                            at: published, withIntermediateDirectories: false)
                    }
                }
                try #require(!FileManager.default.fileExists(atPath: stage.path))
            }
            #expect(try sourceState(fixture.root) == original)
        }
    }

    @Test func refusesAudioFolderReplacementAndNewFolderAfterCopy() async throws {
        for existsAtInventory in [true, false] {
            try await withCommittedWAL { fixture, key, _, stage in
                let directory = fixture.root.appending(path: "Staging", directoryHint: .isDirectory)
                if !existsAtInventory { try FileManager.default.removeItem(at: directory) }
                let source = try relocationSource(fixture)
                var after: [String: FileState]?
                #expect(throws: StoreError.invalidPath) {
                    try ShippingDatabaseSnapshot.stage(from: source, in: stage, key: key) {
                        if existsAtInventory {
                            let original = fixture.support.appending(path: "old-staging", directoryHint: .isDirectory)
                            try FileManager.default.moveItem(at: directory, to: original)
                        }
                        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
                        after = try sourceState(fixture.root)
                    }
                }
                #expect(!FileManager.default.fileExists(atPath: stage.path))
                #expect(try sourceState(fixture.root) == after)
            }
        }
    }

    @Test func preservesAbsentAudioAndRefusesUnsafeRecordingPaths() async throws {
        let fixture = StoreFixture(bundleIdentifier: Self.productionID)
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let id = UUID()
        try await beginJournal(store, id: id)
        try await appendInChunks(store, id: id, samples: sineSamples(AudioFile.samplesPerFrame))
        try await store.finishDictationJournal(id: id, text: textFields("backup omitted this recording"))
        let recordingID = try #require(try await store.dictation(id: LocalStore.key(id))?.recordingID)
        let key = try #require(await fixture.keys.databaseKey())
        await store.close()
        let path = "Audio/\(recordingID).haloaudio"
        try FileManager.default.removeItem(at: fixture.root.appending(path: path))
        let before = try sourceState(fixture.root)
        let stage = fixture.support.appending(path: "relocation-stage", directoryHint: .isDirectory)
        let snapshot = try ShippingDatabaseSnapshot.stage(from: relocationSource(fixture), in: stage, key: key)
        let staged = try connection(snapshot, key: key)
        let storedPath = try await staged.read { try String.fetchOne($0, sql: "SELECT relative_path FROM recording") }
        #expect(storedPath == path)
        try staged.close()
        #expect(!FileManager.default.fileExists(atPath: stage.appending(path: path).path))
        #expect(try sourceState(fixture.root) == before)
        try FileManager.default.removeItem(at: stage)

        let writer = try connection(fixture.databaseURL, key: key, readonly: false)
        try await writer.write { db in
            try db.execute(sql: "UPDATE recording SET relative_path = ?", arguments: ["../\(recordingID).haloaudio"])
        }
        try writer.close()
        let tampered = try sourceState(fixture.root)
        #expect(throws: StoreError.invalidPath) {
            try ShippingDatabaseSnapshot.stage(from: relocationSource(fixture), in: stage, key: key)
        }
        #expect(!FileManager.default.fileExists(atPath: stage.path))
        #expect(try sourceState(fixture.root) == tampered)
    }

    @Test func refusesAudioReplacementBeforeCopyAndInventoryChangesAfterCopy() async throws {
        try await withCommittedWAL { fixture, key, _, stage in
            let audio = fixture.root.appending(path: "Audio/\(LocalStore.key(UUID())).haloaudio")
            let bytes = Data("audio fixture".utf8)
            try bytes.write(to: audio)
            do {
                let source = try relocationSource(fixture)
                try bytes.write(to: audio, options: .atomic)
                let before = try sourceState(fixture.root)
                var copiedAllInputs = false
                #expect(throws: StoreError.invalidPath) {
                    try ShippingDatabaseSnapshot.stage(from: source, in: stage, key: key) {
                        copiedAllInputs = true
                    }
                }
                try #require(!FileManager.default.fileExists(atPath: stage.path))
                #expect(!copiedAllInputs)
                #expect(try sourceState(fixture.root) == before)
            }

            let added = fixture.root.appending(path: "Staging/\(LocalStore.key(UUID())).haloaudio")
            for addsFile in [false, true] {
                let source = try relocationSource(fixture)
                var after: [String: FileState]?
                #expect(throws: StoreError.invalidPath) {
                    try ShippingDatabaseSnapshot.stage(from: source, in: stage, key: key) {
                        if addsFile {
                            try bytes.write(to: added)
                        } else {
                            try flipByte(audio, at: 0)
                        }
                        after = try sourceState(fixture.root)
                    }
                }
                #expect(!FileManager.default.fileExists(atPath: stage.path))
                #expect(try sourceState(fixture.root) == after)
            }
        }
    }

    @Test func refusesWALAdvanceAfterCopy() async throws {
        try await withCommittedWAL { fixture, key, _, stage in
            let writer = try connection(fixture.databaseURL, key: key, readonly: false)
            defer { try? writer.close() }
            let source = try relocationSource(fixture)
            let wal = fixture.root.appending(path: "halo.db-wal")
            let originalSize = fileSize(wal)
            var newState: [String: FileState]?
            #expect(throws: StoreError.invalidPath) {
                try ShippingDatabaseSnapshot.stage(from: source, in: stage, key: key) {
                    try writer.write { try $0.execute(sql: "PRAGMA user_version = 42") }
                    try #require(fileSize(wal) > originalSize)
                    newState = try sourceState(fixture.root)
                }
            }
            #expect(!FileManager.default.fileExists(atPath: stage.path))
            let committed = try #require(newState)
            #expect(try sourceState(fixture.root) == committed)
        }
    }

    @Test func refusesNewOptionalSourceFileAfterCopy() async throws {
        let fixture = StoreFixture(bundleIdentifier: Self.productionID)
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let key = try #require(await fixture.keys.databaseKey())
        await store.close()
        let source = try relocationSource(fixture)
        let wal = fixture.root.appending(path: "halo.db-wal")
        try #require(!source.files.contains("halo.db-wal"))
        let stage = fixture.support.appending(path: "relocation-stage", directoryHint: .isDirectory)
        let marker = Data("new source sidecar".utf8)
        #expect(throws: StoreError.invalidPath) {
            try ShippingDatabaseSnapshot.stage(from: source, in: stage, key: key) {
                try marker.write(to: wal)
            }
        }
        #expect(!FileManager.default.fileExists(atPath: stage.path))
        #expect(try Data(contentsOf: wal) == marker)
    }

    @Test func interruptionAfterEnvelopeCopyCleansStageAndAllowsRetry() async throws {
        try await withCommittedWAL { fixture, key, _, stage in
            let before = try sourceState(fixture.root)
            let envelope = try Data(contentsOf: fixture.recoveryURL)
            let stagedEnvelope = stage.appending(path: "recovery.bin")
            #expect(throws: Stop.self) {
                try ShippingDatabaseSnapshot.stage(from: relocationSource(fixture), in: stage, key: key) {
                    #expect(fileSize(stage.appending(path: "halo.db-wal")) > 32)
                    try #require(try Data(contentsOf: stagedEnvelope) == envelope)
                    throw Stop()
                }
            }
            #expect(!FileManager.default.fileExists(atPath: stage.path))
            #expect(try sourceState(fixture.root) == before)
            let snapshot = try ShippingDatabaseSnapshot.stage(from: relocationSource(fixture), in: stage, key: key)
            #expect(FileManager.default.fileExists(atPath: snapshot.path))
            #expect(try Data(contentsOf: stagedEnvelope) == envelope)
            #expect(try sourceState(fixture.root) == before)
        }
    }

    @Test func wrongKeyLeavesNoStagedDatabase() async throws {
        try await withCommittedWAL { fixture, key, _, stage in
            let before = try sourceState(fixture.root)
            let wrongKey = Data(key.map { $0 ^ 0xFF })
            #expect(throws: StoreError.wrongKey) {
                try ShippingDatabaseSnapshot.stage(
                    from: relocationSource(fixture), in: stage, key: wrongKey)
            }
            #expect(!FileManager.default.fileExists(atPath: stage.path))
            #expect(try sourceState(fixture.root) == before)
        }
    }

    @Test func snapshotAcceptsOlderRegisteredPrefixWithoutMigratingIt() async throws {
        let fixture = StoreFixture(bundleIdentifier: Self.productionID)
        defer { fixture.remove() }
        let store = LocalStore(root: fixture.root, keys: fixture.keys, migrationTarget: "v4-library-views")
        try await store.open()
        let key = try #require(await fixture.keys.databaseKey())
        await store.close()
        let before = try sourceState(fixture.root)
        #expect(before["recovery.bin"] == nil)
        let stage = fixture.support.appending(path: "relocation-stage", directoryHint: .isDirectory)
        let snapshot = try ShippingDatabaseSnapshot.stage(from: relocationSource(fixture), in: stage, key: key)
        #expect(try FileManager.default.contentsOfDirectory(atPath: stage.path) == ["halo.db"])
        let db = try connection(snapshot, key: key)
        let migrations = try await db.read {
            try String.fetchAll($0, sql: "SELECT identifier FROM grdb_migrations ORDER BY rowid")
        }
        #expect(migrations == ["v1", "v2", "v3", "v4-library-views"])
        #expect(try sourceState(fixture.root) == before)
    }

    @Test func refusesDisabledSearchSecureDelete() async throws {
        try await expectSearchIndexRefusal(
            """
            INSERT INTO dictation_fts(dictation_fts, rank) VALUES('secure-delete', 0)
            """
        )
        try await expectSearchIndexRefusal("INSERT INTO ask_fts(ask_fts, rank) VALUES('secure-delete', 0)")
    }

    @Test func refusesSearchIndexMissingItsContentRow() async throws {
        try await expectSearchIndexRefusal(
            """
            INSERT INTO dictation_fts(dictation_fts, rowid, raw_text, cleaned_text, corrected_text)
            SELECT 'delete', rowid, raw_text, cleaned_text, corrected_text FROM dictation
            """
        )
    }

    @Test func refusesSearchIndexMissingSyncTrigger() async throws {
        try await expectSearchIndexRefusal("DROP TRIGGER note_fts_update")
        try await expectSearchIndexRefusal("DROP TRIGGER ask_fts_version_delete")
    }

    @Test func refusesSearchIndexWithDifferentContentBinding() async throws {
        try await expectSearchIndexRefusal(
            """
            DROP TABLE dictation_fts;
            CREATE VIRTUAL TABLE dictation_fts USING fts5(
                raw_text, cleaned_text, corrected_text, content='', tokenize='unicode61'
            );
            INSERT INTO dictation_fts(dictation_fts, rank) VALUES('secure-delete', 1);
            """
        )
    }

    @Test func refusesFutureMigration() async throws {
        try await expectRefusal([
            "v1", "v2", "v3", "v4-library-views", "v5-personalization", "v6-retry-previous", "v6-ask",
            "v99-future",
        ])
    }

    @Test func refusesFutureMigrationCommittedOnlyInWAL() async throws {
        try await withCommittedWAL { fixture, key, _, stage in
            let writer = try connection(fixture.databaseURL, key: key, readonly: false)
            defer { try? writer.close() }
            let checkpointed = try Data(contentsOf: fixture.databaseURL)
            let wal = fixture.root.appending(path: "halo.db-wal")
            let walSize = fileSize(wal)
            try writer.write { db in
                try db.execute(sql: "INSERT INTO grdb_migrations (identifier) VALUES ('v99-future')")
            }
            try #require(try Data(contentsOf: fixture.databaseURL) == checkpointed)
            try #require(fileSize(wal) > walSize)
            let before = try sourceState(fixture.root)
            #expect(throws: StoreError.cipherMismatch) {
                try ShippingDatabaseSnapshot.stage(from: relocationSource(fixture), in: stage, key: key)
            }
            #expect(!FileManager.default.fileExists(atPath: stage.path))
            #expect(!FileManager.default.fileExists(atPath: fixture.support.appending(path: "storage-layout-v1").path))
            #expect(try sourceState(fixture.root) == before)
        }
    }

    @Test func refusesGapInMigrationHistory() async throws {
        try await expectRefusal(["v1", "v3"])
    }

    @Test func refusesReorderedMigrationHistory() async throws {
        try await expectRefusal(["v2", "v1"])
    }

    @Test func refusesEmptyMigrationHistory() async throws {
        try await expectRefusal([])
    }

    @Test func inventoriesAudioAndRecoveryWithWALWhileSkippingTransientFiles() async throws {
        try await withCommittedWAL { fixture, key, _, stage in
            let audio = "00000000-0000-0000-0000-000000000001.haloaudio"
            let journal = "00000000-0000-0000-0000-000000000002.haloaudio"
            let audioPath = fixture.root.appending(path: "Audio/\(audio)")
            let journalPath = fixture.root.appending(path: "Staging/\(journal)")
            let export = fixture.root.appending(path: "Exports.tmp/unfinished")
            let marker = Data([0x41, 0x42])
            for file in [audioPath, journalPath, export] { try marker.write(to: file) }
            let before = try sourceState(fixture.root)
            let source = try relocationSource(fixture)
            #expect(source.files == ["Audio/\(audio)", "Staging/\(journal)", "halo.db", "halo.db-wal", "recovery.bin"])
            _ = try ShippingDatabaseSnapshot.stage(from: source, in: stage, key: key)
            let stagedFiles = try FileManager.default.contentsOfDirectory(atPath: stage.path).sorted()
            #expect(stagedFiles == ["Audio", "Staging", "halo.db", "recovery.bin"])
            #expect(try Data(contentsOf: stage.appending(path: "Audio/\(audio)")) == marker)
            #expect(try Data(contentsOf: stage.appending(path: "Staging/\(journal)")) == marker)
            #expect(try sourceState(fixture.root) == before)
            for file in [audioPath, journalPath, export] {
                #expect(try Data(contentsOf: file) == marker)
            }
        }
    }

    @Test func ignoresDebugLibraryWhenProductionIsAbsent() throws {
        let debug = StoreFixture()
        defer { debug.remove() }
        try makeInventoryFixture(debug)
        let before = try sourceState(debug.root)
        #expect(try ShippingRelocationSource.open(in: debug.support) == nil)
        #expect(try sourceState(debug.root) == before)
    }

    @Test func refusesIncompleteProductionLibrary() throws {
        let fixture = StoreFixture(bundleIdentifier: Self.productionID)
        defer { fixture.remove() }
        try FileManager.default.createDirectory(at: fixture.root, withIntermediateDirectories: true)
        #expect(throws: StoreError.invalidPath) {
            try ShippingRelocationSource.open(in: fixture.support)
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.root.path).isEmpty)
    }

    @Test func refusesSymlinkedProductionComponents() throws {
        for redirectParent in [true, false] {
            let fixture = StoreFixture(bundleIdentifier: Self.productionID)
            defer { fixture.remove() }
            let target = StoreLocation.root(applicationSupport: fixture.support, bundleIdentifier: "other")
            try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
            let file = target.appending(path: "halo.db")
            let marker = Data([0x41])
            try marker.write(to: file)
            let link = redirectParent ? fixture.root.deletingLastPathComponent() : fixture.root
            let destination = redirectParent ? target.deletingLastPathComponent() : target
            try FileManager.default.createDirectory(
                at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: destination)
            #expect(throws: StoreError.invalidPath) {
                try ShippingRelocationSource.open(in: fixture.support)
            }
            #expect(try Data(contentsOf: file) == marker)
        }
    }

    @Test func refusesUnexpectedLibraryAndJournalNames() throws {
        for path in [
            "Attachments", "Audio/not-a-recording.haloaudio", "Staging/FFFFFFFF-FFFF-FFFF-FFFF-FFFFFFFFFFFF.haloaudio",
        ] {
            let fixture = StoreFixture(bundleIdentifier: Self.productionID)
            defer { fixture.remove() }
            try makeInventoryFixture(fixture)
            let item = fixture.root.appending(path: path)
            try FileManager.default.createDirectory(
                at: item.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data().write(to: item)
            #expect(throws: StoreError.invalidPath) {
                try ShippingRelocationSource.open(in: fixture.support)
            }
            #expect(try Data(contentsOf: item).isEmpty)
        }
    }

    @Test func refusesNonregularAndLinkedItems() throws {
        let fixture = StoreFixture(bundleIdentifier: Self.productionID)
        defer { fixture.remove() }
        try makeInventoryFixture(fixture)
        let manager = FileManager.default
        let sidecar = fixture.root.appending(path: "halo.db-wal")
        let marker = Data([0x41])
        let other = fixture.support.appending(path: "other.db")
        try marker.write(to: other)
        try manager.linkItem(at: other, to: sidecar)
        try expectUnsafeInventory(fixture)
        try manager.removeItem(at: sidecar)
        guard mkfifo(sidecar.path, 0o600) == 0 else { throw StoreError.fileSystem }
        try expectUnsafeInventory(fixture)
        try manager.removeItem(at: sidecar)
        try manager.createSymbolicLink(at: sidecar, withDestinationURL: fixture.support.appending(path: "missing"))
        try expectUnsafeInventory(fixture)
        try manager.removeItem(at: sidecar)
        let exports = fixture.root.appending(path: "Exports.tmp")
        try manager.createSymbolicLink(at: exports, withDestinationURL: fixture.support)
        try expectUnsafeInventory(fixture)
        #expect(try Data(contentsOf: other) == marker)
    }

    @Test func databaseAndRecoveryCopiesUseTheInventoriedDirectoryAfterRename() async throws {
        let fixture = StoreFixture(bundleIdentifier: Self.productionID)
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let id = try await store.insertDictation(
            rawText: "original library", cleanedText: nil, bundleID: nil, createdAt: Date())
        let key = try #require(await fixture.keys.databaseKey())
        let audioKey = try #require(await fixture.keys.audioKey())
        let secret = try #require(await fixture.keys.recoverySecret())
        await store.close()
        let originalEnvelope = try Data(contentsOf: fixture.recoveryURL)
        let source = try relocationSource(fixture)
        let original = fixture.support.appending(path: "original", directoryHint: .isDirectory)
        try FileManager.default.moveItem(at: fixture.root, to: original)
        try makeInventoryFixture(fixture)
        try Data("different envelope".utf8).write(to: fixture.recoveryURL)
        // The replacement directory can be leased while the original inode remains leased at its new name.
        #expect(try relocationSource(fixture).files == ["halo.db", "recovery.bin"])
        let before = try sourceState(fixture.root)
        let stage = fixture.support.appending(path: "relocation-stage", directoryHint: .isDirectory)
        let snapshot = try ShippingDatabaseSnapshot.stage(from: source, in: stage, key: key)
        let stagedEnvelope = stage.appending(path: "recovery.bin")
        #expect(mode(of: stagedEnvelope) == 0o600)
        let bytes = try Data(contentsOf: stagedEnvelope)
        #expect(bytes == originalEnvelope)
        let recovered = try RecoverySecret.open(envelope: bytes, secret: secret)
        let databaseKeyMatches = recovered.database == key
        let audioKeyMatches = recovered.audio == audioKey
        #expect(databaseKeyMatches)
        #expect(audioKeyMatches)
        let db = try connection(snapshot, key: key)
        let text = try await db.read {
            try String.fetchOne($0, sql: "SELECT raw_text FROM dictation WHERE id = ?", arguments: [id])
        }
        #expect(text == "original library")
        #expect(try sourceState(fixture.root) == before)
    }

    private func makeInventoryFixture(_ fixture: StoreFixture) throws {
        try FileManager.default.createDirectory(at: fixture.root, withIntermediateDirectories: true)
        try Data("fixture database".utf8).write(to: fixture.databaseURL)
    }

    private func expectUnsafeInventory(_ fixture: StoreFixture) throws {
        #expect(throws: StoreError.invalidPath) {
            try ShippingRelocationSource.open(in: fixture.support)
        }
    }

    private func expectRefusal(_ identifiers: [String]) async throws {
        let fixture = StoreFixture(bundleIdentifier: Self.productionID)
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let key = try #require(await fixture.keys.databaseKey())
        await store.close()
        let db = try connection(fixture.databaseURL, key: key, readonly: false)
        try await db.write { db in
            try db.execute(sql: "DELETE FROM grdb_migrations")
            for id in identifiers {
                try db.execute(sql: "INSERT INTO grdb_migrations (identifier) VALUES (?)", arguments: [id])
            }
        }
        try db.close()
        let before = try sourceState(fixture.root)
        let stage = fixture.support.appending(path: "relocation-stage", directoryHint: .isDirectory)
        #expect(throws: StoreError.cipherMismatch) {
            try ShippingDatabaseSnapshot.stage(from: relocationSource(fixture), in: stage, key: key)
        }
        #expect(!FileManager.default.fileExists(atPath: stage.path))
        #expect(try sourceState(fixture.root) == before)
    }

    private func expectSearchIndexRefusal(_ sql: String) async throws {
        try await withCommittedWAL { fixture, key, _, stage in
            let db = try connection(fixture.databaseURL, key: key, readonly: false)
            try db.write { try $0.execute(sql: sql) }
            try db.close()
            let before = try sourceState(fixture.root)
            #expect(throws: StoreError.cipherMismatch) {
                try ShippingDatabaseSnapshot.stage(from: relocationSource(fixture), in: stage, key: key)
            }
            #expect(!FileManager.default.fileExists(atPath: stage.path))
            #expect(!FileManager.default.fileExists(atPath: fixture.support.appending(path: "storage-layout-v1").path))
            #expect(try sourceState(fixture.root) == before)
        }
    }

    @Test func aColdRollbackJournalStaysOutOfTheRelocation() async throws {
        try await withCommittedWAL { fixture, key, _, stage in
            let journal = fixture.root.appending(path: "halo.db-journal")
            try Data(count: 8).write(to: journal)
            let source = try relocationSource(fixture)
            #expect(source.files.contains("halo.db"))
            #expect(!source.files.contains("halo.db-journal"))
            _ = try source.snapshotGeneration()
            _ = try ShippingDatabaseSnapshot.stage(from: source, in: stage, key: key)
            let magic = Data([0xd9, 0xd5, 0x05, 0xf9, 0x20, 0xa1, 0x63, 0xd7])
            let later = fixture.support.appending(path: "journal-after-copy")
            #expect(throws: StoreError.invalidPath) {
                try ShippingDatabaseSnapshot.stage(from: source, in: later, key: key) {
                    try magic.write(to: journal)
                }
            }
            #expect(throws: StoreError.invalidPath) { try source.snapshotGeneration() }
            #expect(throws: StoreError.invalidPath) { try source.validateSnapshotInputs() }
            let manager = FileManager.default
            try manager.removeItem(at: journal)
            try manager.createSymbolicLink(at: journal, withDestinationURL: fixture.databaseURL)
            #expect(throws: StoreError.invalidPath) { try source.snapshotGeneration() }
            try manager.removeItem(at: journal)
            try manager.linkItem(at: fixture.databaseURL, to: journal)
            #expect(throws: StoreError.invalidPath) { try source.snapshotGeneration() }
        }
    }

    private func withCommittedWAL(
        _ body: (StoreFixture, Data, String, URL) throws -> Void
    ) async throws {
        let fixture = StoreFixture(bundleIdentifier: Self.productionID)
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        do {
            _ = try await store.walTruncateCounts()
            let key = try #require(await fixture.keys.databaseKey())
            let checkpointed = try Data(contentsOf: fixture.databaseURL)
            let id = try await store.insertDictation(
                rawText: "WAL-only relocation marker", cleanedText: nil, bundleID: nil, createdAt: Date())
            try #require(try Data(contentsOf: fixture.databaseURL) == checkpointed)
            try #require(fileSize(fixture.root.appending(path: "halo.db-wal")) > 32)
            // This fixture deliberately uses a legacy nonparticipating writer. It stays idle and open to keep
            // the committed WAL from being checkpointed on close.
            try body(fixture, key, id, fixture.support.appending(path: "relocation-stage", directoryHint: .isDirectory))
        } catch {
            await store.close()
            throw error
        }
        await store.close()
    }

    private struct FileState: Equatable {
        let bytes: Data
        let mode: Int
    }

    private func sourceState(_ root: URL) throws -> [String: FileState] {
        var state = [".": FileState(bytes: Data(), mode: mode(of: root))]
        for file in try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) {
            let bytes = file.hasDirectoryPath ? Data() : try Data(contentsOf: file)
            let name = file.lastPathComponent
            state[name] = FileState(bytes: bytes, mode: mode(of: file))
            if file.hasDirectoryPath && ShippingRelocationSource.audioFolders.contains(name) {
                for audio in try FileManager.default.contentsOfDirectory(at: file, includingPropertiesForKeys: nil) {
                    state["\(name)/\(audio.lastPathComponent)"] = FileState(
                        bytes: try Data(contentsOf: audio), mode: mode(of: audio))
                }
            }
        }
        return state
    }

    private func connection(_ url: URL, key: Data, readonly: Bool = true) throws -> DatabaseQueue {
        var configuration = Configuration()
        configuration.readonly = readonly
        configuration.prepareDatabase {
            try LocalStore.prepareCipher($0, key: key)
        }
        return try DatabaseQueue(path: url.path, configuration: configuration)
    }
}

private struct StagingChildInput: Codable {
    let support: URL
    let key: Data
    let parent: pid_t
    let child: pid_t
    let published: Bool
    let placementAudio: Data?
    let placementSecret: Data?
    let activationPhase: ShippingStagingWorkspace.ActivationStep?
}

/// Opens its own descriptor in a distinct process. Closing stdin acknowledges teardown after the lock probe.
private final class ChildLease {
    private let child: Process
    private let release: FileHandle
    let status: String

    init(root: URL) throws {
        let child = Process()
        let release = Pipe()
        let ready = Pipe()
        child.executableURL = URL(filePath: "/usr/bin/python3")
        child.arguments = [
            "-I", "-B", "-c",
            #"""
            import errno, fcntl, os, select, sys
            fd = os.open(sys.argv[1], os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW | os.O_CLOEXEC)
            try:
                fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
                status = "held"
            except OSError as error:
                if error.errno != errno.EWOULDBLOCK:
                    raise
                status = "busy"
            os.write(1, f"{os.getpid()} {status}\n".encode())
            if status == "held":
                if not select.select([0], [], [], 15)[0] or os.read(0, 1):
                    sys.exit(1)
            os.close(fd)
            """#, root.path,
        ]
        child.standardInput = release
        child.standardOutput = ready
        try child.run()
        let releaseWriter = release.fileHandleForWriting
        do {
            let readyDescriptor = ready.fileHandleForReading.fileDescriptor
            var event = pollfd(fd: readyDescriptor, events: Int16(POLLIN), revents: 0)
            guard poll(&event, 1, 5_000) == 1, event.revents & Int16(POLLIN) != 0 else {
                throw StoreError.fileSystem
            }
            var bytes = [UInt8](repeating: 0, count: 64)
            let count = bytes.withUnsafeMutableBytes { read(readyDescriptor, $0.baseAddress, $0.count) }
            guard count > 0,
                let line = String(bytes: bytes.prefix(count), encoding: .utf8),
                line.hasSuffix("\n")
            else { throw StoreError.fileSystem }
            let fields = line.dropLast().split(separator: " ")
            guard fields.count == 2, Int32(fields[0]) == child.processIdentifier,
                child.processIdentifier != getpid(), ["held", "busy"].contains(fields[1])
            else { throw StoreError.fileSystem }
            self.child = child
            self.release = releaseWriter
            status = String(fields[1])
        } catch {
            try? releaseWriter.close()
            if child.isRunning { child.terminate() }
            child.waitUntilExit()
            throw error
        }
    }

    func finish() throws {
        try release.close()
        child.waitUntilExit()
        guard child.terminationStatus == 0 else { throw StoreError.fileSystem }
    }

    deinit {
        try? release.close()
        if child.isRunning { child.waitUntilExit() }
    }
}

private actor LeaseProbeKeys: KeyStore {
    private let memory = MemoryKeyStore()
    private(set) var calls: [String] = []
    private var refuseSeal = false

    func refuseRecoverySeal() { refuseSeal = true }

    func databaseKey() async -> Data? {
        calls.append("databaseKey")
        return await memory.databaseKey()
    }

    func audioKey() async -> Data? {
        calls.append("audioKey")
        return await memory.audioKey()
    }

    func recoverySecret() async -> Data? {
        calls.append("recoverySecret")
        return await memory.recoverySecret()
    }

    func saveDatabaseKey(_ data: Data) async {
        calls.append("saveDatabaseKey")
        await memory.saveDatabaseKey(data)
    }

    func saveAudioKey(_ data: Data) async {
        calls.append("saveAudioKey")
        await memory.saveAudioKey(data)
    }

    func installRecoveredKeys(database: Data, audio: Data) async throws {
        calls.append("installRecoveredKeys")
        try await memory.installRecoveredKeys(database: database, audio: audio)
    }

    func saveRecoverySecret(_ data: Data) async throws {
        calls.append("saveRecoverySecret")
        if refuseSeal { throw POSIXError(.EWOULDBLOCK) }
        await memory.saveRecoverySecret(data)
    }

    func retireRecoverySecret(matching secret: Data) async {
        calls.append("retireRecoverySecret")
        await memory.retireRecoverySecret(matching: secret)
    }

    func removeDatabaseKey() async {
        calls.append("removeDatabaseKey")
        await memory.removeDatabaseKey()
    }

    func removeAudioKey() async {
        calls.append("removeAudioKey")
        await memory.removeAudioKey()
    }
}

/// Process-death fixtures relaunch the SwiftPM test runner with `--test-bundle-path`. The Xcode-hosted run has no such
/// runner, so those cases run under `swift test`, where `make release-fixtures SUITE=relocation` requires them to pass.
private enum SwiftPMRunner {
    static let isActive = ProcessInfo.processInfo.arguments.contains("--test-bundle-path")
}
