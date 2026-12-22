import CryptoKit
import Darwin
import Foundation
import GRDB
import HaloCore
import os

private enum ClassAProbe {
    static let file: Bool = {
        let url = FileManager.default.temporaryDirectory.appending(path: "halo-classa-\(UUID().uuidString).bin")
        defer { try? FileManager.default.removeItem(at: url) }
        return mark(url, creating: true)
    }()

    static let directory: Bool = {
        let directory = FileManager.default.temporaryDirectory.appending(
            path: "halo-classa-dir-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try (directory as NSURL).setResourceValue(URLFileProtection.complete, forKey: .fileProtectionKey)
        } catch {
            return false
        }
        guard mark(directory.appending(path: "child.bin"), creating: true) else { return false }
        let parent = try? directory.resourceValues(forKeys: [.fileProtectionKey]).fileProtection
        return parent == .complete
    }()

    private static func mark(_ url: URL, creating: Bool) -> Bool {
        if creating {
            guard FileManager.default.createFile(atPath: url.path, contents: Data([0])) else { return false }
        }
        do {
            try (url as NSURL).setResourceValue(URLFileProtection.complete, forKey: .fileProtectionKey)
            return try url.resourceValues(forKeys: [.fileProtectionKey]).fileProtection == .complete
        } catch {
            return false
        }
    }
}

public enum SearchScope: String, Sendable, CaseIterable {
    case dictation
    case meeting
    /// A conversation Always-on heard (add-always-on D8): the `meeting` rows of that origin, which `meeting` leaves out.
    case heard
    case note
    /// Ask chats (add-ask D14). A hit is the conversation; `SearchHit.versionID` names the matching message.
    case chat

    /// What `type:` takes.
    var typeName: String { self == .heard ? "conversation" : rawValue }
}

public enum SubjectKind: String, Sendable {
    case dictation
    case meeting
}

/// A bounded display preview and whether the underlying dictation has text available for Copy.
public struct DictationPreview: Equatable, Sendable {
    public let text: String
    public let hasCopyText: Bool
}

/// One library list row. The title is display text: Dictation, the meeting or note title, or Meeting or Note when
/// that title is empty. It never carries transcript text. `folderID` and `tagIDs` (sorted) are filled for notes only.
/// A meeting carries its source app in `appName`, its duration in `audioMilliseconds`, its state and in-person flag.
public struct LibraryRow: Equatable, Sendable {
    public let id: String
    public let createdAt: Date
    public let title: String
    public let folderID: String?
    public let tagIDs: [String]
    /// A dictation's app, length, state, outcome and recovered flag, for the row's second line; nil or false for
    /// other kinds.
    public let appName: String?
    public let audioMilliseconds: Int?
    public let state: DictationState?
    public let outcome: DictationOutcomeCode?
    public let recovered: Bool
    /// A meeting's state; nil for other kinds.
    public let meetingState: MeetingState?
    public let inPerson: Bool

    public init(
        id: String, createdAt: Date, title: String, folderID: String? = nil, tagIDs: [String] = [],
        appName: String? = nil, audioMilliseconds: Int? = nil, state: DictationState? = nil,
        outcome: DictationOutcomeCode? = nil, recovered: Bool = false, meetingState: MeetingState? = nil,
        inPerson: Bool = false
    ) {
        self.id = id
        self.createdAt = createdAt
        self.title = title
        self.folderID = folderID
        self.tagIDs = tagIDs
        self.appName = appName
        self.audioMilliseconds = audioMilliseconds
        self.state = state
        self.outcome = outcome
        self.recovered = recovered
        self.meetingState = meetingState
        self.inPerson = inPerson
    }
}

/// One note, meeting, conversation, chat or dictation in Trash. Halo erases it 30 days after `trashedAt`, the retention rule
/// `runRetention` applies; a meeting's audio stays until then, encrypted, and is crypto-shredded with it unless its
/// audio window erases it first (add-meeting-capture D6). A dictation keeps its audio, encrypted, until then, or
/// earlier when its own retention window (`expiresAt`) ends first: retention expiry skips Trash
/// (add-trash-everywhere D4). So does what Always-on heard, by the limit of its words (add-always-on D9).
public struct TrashRow: Equatable, Sendable {
    public let id: String
    public let kind: TrashKind
    /// Display text: a note's title or Note, a meeting's title or Meeting, a conversation's title or Conversation, a
    /// chat's title or Chat, a dictation's preview (empty before it is transcribed).
    public let title: String
    public let trashedAt: Date
    public let eraseAt: Date

    public init(id: String, kind: TrashKind = .note, title: String, trashedAt: Date, expiresAt: Date? = nil) {
        self.id = id
        self.kind = kind
        self.title = title
        self.trashedAt = trashedAt
        let purge = trashedAt.addingTimeInterval(StoreTime.retentionSeconds)
        self.eraseAt = expiresAt.map { min($0, purge) } ?? purge
    }
}

/// What one Move to Trash of dictations did: its change set (Undo is `undoChangeSet`) and how many it moved.
public struct DictationTrashResult: Equatable, Sendable {
    public let changeSetID: String
    public let count: Int

    public init(changeSetID: String, count: Int) {
        self.changeSetID = changeSetID
        self.count = count
    }
}

/// The encrypted library. Only `Halo.app` constructs this. The database key stays in this actor.
public actor LocalStore {
    private static let sqliteHeader = Data("SQLite format 3\u{0}".utf8)
    private static let migrationV1Digest = "f06dcfa3ff974a43a170288d74ac5f830a48e25d14e04e37ad8cf3565da554f7"
    private static let migrationV2Digest = "9457a8e945f6aecdc1bbce63439b3e8f74905b96d312eeb06ab6b43b87ddfe90"
    private static let migrationV3Digest = "1efc486a5fd844fdd83f19db0b4c26224776b8a1292dac99e49e1fdf133bcf9d"
    private static let migrationV4Digest = "3b19bfa2f59a04d3be8fc1a49c298a18a6a0e2e4f1b1baa82d0d9a3145ac7e65"
    private static let migrationV5Digest = "653ba3c3bfcef9f08bd6b731cf669af85d6bffba625b5354eb74682d1962e8da"
    /// `v7-notes-editor.sql` (add-notes-editor D23): the editor schema, byte-identical to the branch's former
    /// `v5-notes-editor.sql`, so its pin is unchanged.
    private static let migrationNotesDigest = "b4c0aed18b3d2c305fd4743319fc2917944304618a84e72c32024ff49bfe5557"
    static let notesMigration = "v7-notes-editor"
    /// Dictionary and snippet bulk removals (issue 169). Registered after `v8-speech-timing`.
    static let dictionaryTrashMigration = "v9-dictionary-snippet-trash"
    private static let migrationDictionaryTrashDigest =
        "faea0362f9e43bc6c6de9429f51b10caf2d79c6568aef33017bbcbc3a7cfa352"
    /// The name the editor's migration had before it was renumbered after personalization and meeting capture.
    static let notesMigrationFormerNames: Set<String> = ["v5-notes-editor"]
    /// SHA-256 of the editor tables', indexes' and triggers' DDL as `v5-notes-editor` left them, joined by NUL in
    /// name order. A former receipt counts as applied only when the schema it left matches this.
    private static let notesFormerSchemaDigest = "366b8fdeec7842c29ef3c0e3ed0c85224f96154a3a085747c001e92c1d6a9fea"
    /// `v6-meeting-capture.sql` (add-meeting-capture D6). This change's migration was `v4-meeting-capture` before
    /// the merge with add-library-views and `v5-meeting-capture` before the merge with add-personalization; a Debug
    /// library that applied it under either name counts it as applied.
    static let meetingMigration = "v6-meeting-capture"
    static let meetingMigrationFormerNames: Set<String> = ["v4-meeting-capture", "v5-meeting-capture"]
    private static let migrationMeetingDigest = "3b8f4e931daf823213c480d962b2d396bb3cdadac96fc24678c3055060a10561"
    private static let migrationV6Digest = "eb5e6d8edbdf61567a498d4856c8b9908e8377286d357608262c9c2f2b3e2ad8"
    private static let migrationV6AskDigest = "83c1649eb5908028df40b33eded012b0f6b0c6b39a569dc9be2af89eb84950b5"
    /// `v8-speech-timing.sql` (add-speech-timing D8), registered after the meeting migration in the lead's order.
    private static let migrationV8Digest = "21af06720146ead34ef45fce75963902bf8bb06c9dd4092147a46720c09c7b75"
    private static let fieldGroupsDigest = "3d0ab8ede23d7459bdb8e48d67e95193dd7cc9bdae29fd5be81e5266074357d9"
    private static let dictationPrecisionDigest = "8071f0490b3d4add39edad0b34521e9678908762253b29474814822956360116"
    /// `v12-trash.sql` (add-trash-everywhere D1, D14). It registers after `v11-dictation-start-precision`. A library that applied
    /// the former `v6-trash` name keeps that schema when it matches the pin.
    static let trashMigration = "v12-trash"
    private static let migrationVaultDigest = "e7e0f7b97892f09c8e6566e2ff98eefcb20b99acb5fac897c95ae955c6247156"
    private static let migrationTrashDigest = "bc96250b08407bd22fc92b113da77d7871019567d77443564ed9e179b366cc81"
    /// The name the trash migration had on its branch before it took its final slot (D14).
    static let trashMigrationFormerNames: Set<String> = ["v6-trash"]
    /// SHA-256 of the `dictation_journal_ad` trigger's and `dictation_trashed_at` index's DDL, joined by NUL in name
    /// order. A former receipt counts as applied only when the schema it left matches this.
    private static let trashFormerSchemaDigest = "4f84e4664d5a42261572d892cf9ded49771cbdd3e81078af36dfeaa2d55b9991"
    private static let readerCount = 1
    private static let cacheKiBPerConnection = 131_072

    let root: URL
    private let keys: (any KeyStore)?
    let fileManager = FileManager.default
    /// Tests only: migrate up to this identifier and skip the steps that need later schema.
    private let migrationTarget: String?
    let includesAsk: Bool
    /// Tests only: inject a failure immediately before synchronizing an attachment directory descriptor.
    let beforeAskAttachmentDirectorySync: @Sendable (Int32) throws -> Void
    /// Tests only: inject a failure after a single-chat purge commits, before truncating the WAL.
    let beforeAskDeleteCheckpoint: @Sendable () throws -> Void
    /// Tests only: runs after each step of a Forget, and can fail it there.
    var afterForgetStep: (@Sendable (ForgetStep) throws -> Void)?
    // The files and the live blob rows are the durable inputs for this sweep; open also reconstructs it.
    var askDeleteCleanupPending = false
    private let requiresRelocationWriterLease: Bool
    private let requiresNotesRecovery: Bool
    private let createsDictationJournal: Bool
    /// Counts the commits that removed text Ask may have read (speed-up-answers D6).
    public nonisolated let removedText: RemovedText
    private var relocationWriterLease: ShippingLibraryLease?
    /// True while this store holds the library's writer lease, so it is the library's only writer.
    var holdsWriterLease: Bool { relocationWriterLease != nil }
    var vaultAssetStages: Set<String> = []
    /// Settings › Privacy › Suggest people and companies. While off, no text is read for names nobody added.
    var findsGraphNames = true
    var pool: DatabasePool?
    private(set) var vaultExportSession = UUID()
    private var meetingPlaybackInvalidation: (@MainActor @Sendable (Set<String>?) -> Void)?

    public nonisolated let graphPresentationFence = GraphPresentationFence()
    /// Stop and wipe playback for the supplied meetings, or all meetings on close. This synchronous callback
    /// runs under the exclusive store gate, before a mutation that may still fail. Never re-enter the store.
    public func setMeetingPlaybackInvalidationHandler(
        _ handler: (@MainActor @Sendable (Set<String>?) -> Void)?
    ) async {
        await acquire(#function)
        meetingPlaybackInvalidation = handler
        release()
    }

    func invalidateMeetingPlayback(_ id: String) async {
        await meetingPlaybackInvalidation?([id])
    }

    /// Select under the same exclusive gate as the following write. An idle sweep must leave playback alone.
    func invalidateMeetingPlayback(sql: String, arguments: StatementArguments = []) async throws {
        guard let handler = meetingPlaybackInvalidation else { return }
        let ids = try await read { db in Set(try String.fetchAll(db, sql: sql, arguments: arguments)) }
        if !ids.isEmpty { await handler(ids) }
    }

    /// The store observations started on `pool`, which a close stops first (issue #220).
    let libraryObservations = StoreObservations()
    /// True while a close waits for those observations; no observation starts then.
    var closingPool = false
    // Until publication and startup reconciliation are available, only disposable fixtures opt in.
    var publishingDictations = Set<String>()
    #if DEBUG
        private var independentJournalFixture = false
        private var beforeDictationJournalPublish: (@Sendable (URL) throws -> Void)?
        var publicationProbe: (@Sendable (PublicationStep) throws -> Void)?
    #endif
    private(set) var dictationJournalDatabase: DictationJournalDatabase?
    private var databaseKey: Data?
    var audioKey: Data?
    /// Open dictation journals by lowercased dictation id. Key bytes are wiped when one ends.
    var openJournals: [String: OpenJournal] = [:]
    /// Dictations that reached their own window since the library opened. Their rows are gone like deleted ones, and
    /// learning from them still needs the difference; it happens within minutes, so memory is enough
    /// (add-small-requests D2).
    var expiredDictations: Set<String> = []
    /// Writes one sealed journal frame to its file. Tests inject a full disk's partial write and `ENOSPC`.
    var journalFrameWriter: @Sendable (FileHandle, Data) throws -> Void = { try $0.write(contentsOf: $1) }
    /// Tests only: what runs after each step of a late zero, to copy the library there as a crash would leave it.
    var afterHeardZeroStep: (@Sendable (HeardZeroStep) throws -> Void)?
    /// The last journal file failure, `diskFull` or `fileSystem`; tests read it.
    var lastJournalFailure: StoreError?
    /// Tests only: when true, durable writes record `PRAGMA synchronous` inside and after the transaction.
    var recordsSynchronous = false
    var synchronousLevels: [Int] = []
    /// What crash recovery found at the last open.
    public internal(set) var lastRecoveryCounts = DictationRecoveryCounts(recovered: 0, empty: 0)
    /// Meetings recovered by this open, with the newest in creation order (add-meeting-capture D6).
    public private(set) var lastMeetingRecoveryBatch: MeetingRecoveryBatch?
    public var lastMeetingRecoveryCount: Int { lastMeetingRecoveryBatch?.count ?? 0 }
    var derivedHandlers: [any DerivedDataHandler] = []
    private var journalHandlerReady = false
    /// Parses bodies for the index (add-notes-editor D6). Nil in store unit tests: body writes leave `indexed_at` NULL.
    var noteIndexer: (any NoteIndexing)?
    let calendarGraphReadGate = CalendarGraphReadGate()
    let contactsGraphReadGate = CalendarGraphReadGate()
    private let writeFlag = OSAllocatedUnfairLock(initialState: false)
    private var operationOwner: StaticString?
    private var vaultAdmitsJournal = false
    private var vaultJournalOwner: StaticString?
    private var vaultJournalWaiters: [(StaticString, CheckedContinuation<Void, Never>)] = []
    private var vaultJournalDrained: CheckedContinuation<Void, Never>?
    #if DEBUG
        public enum VaultJournalWait: Sendable {
            case storeGate(
                StaticString, vaultPhase: StaticString?, runningWrite: Bool,
                queuedAt: ContinuousClock.Instant, admission: Duration)
            case databaseBusy
        }

        private var vaultJournalProbe: (@Sendable (StaticString, VaultJournalWait?) -> Void)?
        var vaultPublicationPhase: StaticString?
        var graphWithdrawalProbe: (@Sendable () async -> Void)?
    #endif
    private var operationWaiters: [(StaticString, CheckedContinuation<Void, Never>)] = []
    private(set) var openedLog: String?
    /// Search statements run since open, for tests of cancellation.
    private(set) var searchStatementCount = 0

    /// Every library runs the full schema, `v6-ask` included (add-ask D3).
    public init(
        root: URL, keys: any KeyStore, requiresNotesRecovery: Bool = false,
        independentDictationJournal: Bool = false
    ) {
        self.init(
            root: root, keys: keys, migrationTarget: nil, includesAsk: true,
            requiresRelocationWriterLease: independentDictationJournal,
            requiresNotesRecovery: requiresNotesRecovery, createsDictationJournal: independentDictationJournal)
    }

    /// Tests only: `includesAsk` false builds a library from before `v6-ask`, to check the upgrade path.
    init(
        root: URL, keys: (any KeyStore)?, migrationTarget: String?, includesAsk: Bool = true,
        requiresRelocationWriterLease: Bool = false,
        requiresNotesRecovery: Bool = false, createsDictationJournal: Bool = false,
        removedText: RemovedText = .shared,
        beforeAskAttachmentDirectorySync: @escaping @Sendable (Int32) throws -> Void = { _ in },
        beforeAskDeleteCheckpoint: @escaping @Sendable () throws -> Void = {}
    ) {
        self.root = root
        self.keys = keys
        self.migrationTarget = migrationTarget
        self.includesAsk = includesAsk
        self.beforeAskAttachmentDirectorySync = beforeAskAttachmentDirectorySync
        self.beforeAskDeleteCheckpoint = beforeAskDeleteCheckpoint
        self.requiresRelocationWriterLease = requiresRelocationWriterLease
        self.requiresNotesRecovery = requiresNotesRecovery
        self.createsDictationJournal = createsDictationJournal
        self.removedText = removedText
    }

    static func openCommitted(
        _ library: ShippingActivationReceipt.CommittedLibrary
    ) async throws -> LocalStore {
        let store = LocalStore(
            root: library.databaseURL.deletingLastPathComponent(), keys: nil, migrationTarget: nil,
            requiresRelocationWriterLease: true, requiresNotesRecovery: true, createsDictationJournal: true)
        try await store.openCommitted(library)
        return store
    }

    private func openCommitted(_ library: ShippingActivationReceipt.CommittedLibrary) async throws {
        let writer = try library.takeWriter()
        relocationWriterLease = writer.lease
        do {
            try createDirectories()
            try await openWithKeys(database: writer.pair.database, audio: writer.pair.audio, databaseExists: true)
        } catch {
            await closeStorageAfterObservations()
            throw error
        }
    }

    isolated deinit {
        calendarGraphReadGate.invalidate()
        contactsGraphReadGate.invalidate()
        if relocationWriterLease != nil { closeStorage() }
    }

    /// Opens the library. Opening a store that is already open does nothing, so crash recovery never runs over a
    /// dictation journal that is still recording. A failed open leaves the store closed, so the next call runs every
    /// open step again.
    public func open() async throws {
        try await exclusive {
            guard self.pool == nil else { return }
            guard self.keys != nil else { throw StoreError.notOpen }
            do {
                try await self.openWithWriterLease { try await self.openNow() }
            } catch let error as StoreError {
                HaloLog.store.notice("store open failed reason=\(error.reason, privacy: .public)")
                throw error
            } catch let error as POSIXError where error.code == .EWOULDBLOCK {
                HaloLog.store.notice("store open failed reason=relocationBusy")
                throw error
            } catch {
                HaloLog.store.notice("store open failed reason=fileSystem")
                throw StoreError.fileSystem
            }
        }
    }

    private func openWithWriterLease(_ load: () async throws -> Void) async throws {
        let needsLease = try requiresRelocationWriterLease || (migrationTarget == nil && hasDictationJournal())
        if needsLease {
            if createsDictationJournal {
                // First launch needs a root to lease. All database preparation follows the lock.
                try fileManager.createDirectory(
                    at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            }
            relocationWriterLease = try ShippingLibraryLease.open(at: root)
        }
        do {
            try await load()
        } catch {
            await closeStorageAfterObservations()
            // Only the directory lock acquisition can report relocation contention.
            if needsLease, (error as? POSIXError)?.code == .EWOULDBLOCK {
                throw StoreError.fileSystem
            }
            throw error
        }
    }

    /// Stops the store observations and waits for their queued reads, then closes the library (issue #220).
    private func closeStorageAfterObservations() async {
        calendarGraphReadGate.invalidate()
        contactsGraphReadGate.invalidate()
        closingPool = true
        if dictationJournalDatabase != nil { await drainVaultJournal() }
        await withGraphPresentationWithdrawal {
            if pool != nil { await meetingPlaybackInvalidation?(nil) }
            await stopLibraryObservations()
            closeStorage()
        }
    }

    private func closeStorage() {
        // Async callers stopped the observations and waited first. The isolated deinit cannot wait, so stop any left.
        _ = libraryObservations.stopAll()
        // An open journal stays `recording` on disk; the next open recovers it.
        for key in Array(openJournals.keys) {
            closeJournal(key)
        }
        for stage in vaultAssetStages {
            try? removeRelative("Staging/\(stage)")
        }
        vaultAssetStages.removeAll()
        // A pool alias can outlive this actor: a value observation releases its pool later, on the writer queue.
        // Close the connections now, before unlocking, so the last close (a WAL checkpoint under an exclusive lock)
        // never runs during the next open, which fails at once on a busy lock (issue #214).
        do {
            if relocationWriterLease == nil {
                // Readers first, as the pool's own teardown does, so the writer closes last and folds the WAL back.
                pool?.releaseMemory()
            }
            try pool?.close()
        } catch {
            HaloLog.store.notice("store close deferred reason=fileSystem")
        }
        do {
            try dictationJournalDatabase?.close()
        } catch {
            HaloLog.store.notice("dictation journal close deferred reason=fileSystem")
        }
        publishingDictations.removeAll()
        dictationJournalDatabase = nil
        pool = nil
        vaultExportSession = UUID()
        databaseKey = nil
        audioKey = nil
        lastMeetingRecoveryBatch = nil
        relocationWriterLease = nil
        closingPool = false
    }

    public func close() async {
        await acquire(#function)
        await closeStorageAfterObservations()
        release()
    }

    /// Restores the two keys from `recovery.bin` and opens the same database.
    public func unlock(secret: Data) async throws {
        try await exclusive {
            guard self.keys != nil else { throw StoreError.notOpen }
            guard self.pool == nil else { return }
            try await self.openWithWriterLease { try await self.unlockNow(secret: secret) }
        }
    }

    public func vaultRecoveryStatus() async throws -> VaultRecoveryStatus {
        try await exclusive {
            guard self.pool != nil, let databaseKey = self.databaseKey, let audioKey = self.audioKey else {
                return .locked
            }
            guard let envelope = try self.availableRecoveryEnvelope() else { return .unconfirmedWithoutPendingKey }
            let confirmed = try await self.read { db in
                try VaultRecoveryConfirmation.verifies(in: db, envelope: envelope, audioKey: audioKey)
            }
            if confirmed { return .confirmed }
            guard let secret = try await self.keys?.recoverySecret(),
                let recovered = try? RecoverySecret.open(envelope: envelope, secret: secret),
                recovered.database == databaseKey, recovered.audio == audioKey
            else { return .unconfirmedWithoutPendingKey }
            return .unconfirmedWithPendingKey
        }
    }

    /// Confirms the envelope against both keys of the open library before retiring
    /// the matching pending key. An owner can also enter a key kept outside Halo.
    public func confirmVaultRecovery(key text: String) async throws {
        var secret = try RecoverySecret.decode(text)
        defer { secret.resetBytes(in: secret.startIndex..<secret.endIndex) }
        try await exclusive {
            guard self.pool != nil, let databaseKey = self.databaseKey, let audioKey = self.audioKey else {
                throw StoreError.notOpen
            }
            guard let envelope = try self.readRecoveryEnvelope() else { throw StoreError.wrongRecoverySecret }
            let recovered = try RecoverySecret.open(envelope: envelope, secret: secret)
            guard recovered.database == databaseKey, recovered.audio == audioKey else { throw StoreError.wrongKey }
            try await self.durableWrite { db in
                try VaultRecoveryConfirmation.record(in: db, envelope: envelope, audioKey: audioKey)
            }
            try await self.keys?.retireRecoverySecret(matching: secret)
        }
    }

    /// Offers the pending key when it opens the current envelope for the live library.
    public func pendingVaultRecoveryKey() async throws -> String? {
        try await exclusive {
            guard self.pool != nil, let databaseKey = self.databaseKey, let audioKey = self.audioKey,
                let envelope = try self.availableRecoveryEnvelope(), let secret = try await self.keys?.recoverySecret(),
                let recovered = try? RecoverySecret.open(envelope: envelope, secret: secret),
                recovered.database == databaseKey, recovered.audio == audioKey
            else { return nil }
            let confirmed = try await self.read { db in
                try VaultRecoveryConfirmation.verifies(in: db, envelope: envelope, audioKey: audioKey)
            }
            return confirmed ? nil : RecoverySecret.text(from: secret)
        }
    }

    /// Explicitly replaces an unavailable recovery envelope while keeping the open library's keys.
    public func reissueVaultRecovery() async throws -> String {
        try await exclusive {
            guard self.pool != nil, let keys = self.keys, let databaseKey = self.databaseKey,
                let audioKey = self.audioKey
            else { throw StoreError.notOpen }
            if let current = try self.availableRecoveryEnvelope() {
                let confirmed = try await self.read { db in
                    try VaultRecoveryConfirmation.verifies(in: db, envelope: current, audioKey: audioKey)
                }
                guard !confirmed else { throw StoreError.conflict }
                if let pending = try await keys.recoverySecret(),
                    let recovered = try? RecoverySecret.open(envelope: current, secret: pending),
                    recovered.database == databaseKey, recovered.audio == audioKey
                {
                    throw StoreError.conflict
                }
            }
            try await self.read { db in
                try Self.validateRecoveryEvidence(in: db, audioKey: audioKey)
            }
            var secret = try RecoverySecret.random()
            defer { secret.resetBytes(in: secret.startIndex..<secret.endIndex) }
            let replacement = try RecoverySecret.seal(databaseKey: databaseKey, audioKey: audioKey, secret: secret)
            let verified = try RecoverySecret.open(envelope: replacement, secret: secret)
            guard verified.database == databaseKey, verified.audio == audioKey else { throw StoreError.wrongKey }
            // An interruption here leaves the old envelope active. After the atomic replacement, the new pending
            // key opens the new envelope and can be shown again until the owner confirms it.
            self.calendarGraphReadGate.invalidate()
            self.contactsGraphReadGate.invalidate()
            try await keys.saveRecoverySecret(secret)
            try self.writePrivate(replacement, to: self.recoveryURL)
            return RecoverySecret.text(from: secret)
        }
    }

    @discardableResult
    public func insertDictation(
        rawText: String, cleanedText: String?, bundleID: String?, createdAt: Date
    ) async throws -> String {
        try await exclusive {
            try await self.insertDictationNow(
                rawText: rawText, cleanedText: cleanedText, bundleID: bundleID, createdAt: createdAt)
        }
    }

    @discardableResult
    public func insertMeeting(title: String?, createdAt: Date) async throws -> String {
        try await exclusive {
            try await self.insertMeetingNow(title: title, createdAt: createdAt)
        }
    }

    @discardableResult
    public func insertNote(title: String?, body: String, createdAt: Date) async throws -> String {
        let body = body.nativeUTF8
        return try await exclusive {
            try await self.insertNoteNow(title: title, body: body, createdAt: createdAt)
        }
    }

    /// Writes one change set for a title change, a body change, or both. Body text stays on the versions.
    /// `runs` nil keeps unchanged taint and labels new units by author. An empty list claims first-party.
    @discardableResult
    public func commitNote(
        id: String, title: String?, body: String, author: ChangeAuthor, turnID: String? = nil,
        runs: [TaintRun]? = nil, at time: Date
    ) async throws -> String {
        let body = body.nativeUTF8
        return try await exclusive {
            try await self.commitNoteNow(
                id: id, title: title, body: body, author: author, turnID: turnID, runs: runs, at: time)
        }
    }

    /// Clears one UTF-16 span to first-party and writes a `marked-own` version. An agent author writes nothing.
    @discardableResult
    public func markNoteAsOwn(id: String, start: Int, end: Int, author: ChangeAuthor = .owner, at time: Date)
        async throws -> String
    {
        try await exclusive {
            try await self.markNoteAsOwnNow(id: id, start: start, end: end, author: author, at: time)
        }
    }

    /// Reverts one available change set over every object it names. A field whose value changed since is kept and
    /// reported. Expired, tombstone, and undone write nothing. Redo is undo of `recordedChangeSetID`.
    @discardableResult
    public func undoChangeSet(id: String, at time: Date) async throws -> UndoResult {
        try await exclusiveWithGraphWithdrawal {
            try await self.undoChangeSetNow(id: id, at: time)
        }
    }

    /// Undoes every available change set with this turn id, newest first. An unknown turn returns an empty list.
    public func undoTurn(id: String, at time: Date) async throws -> [UndoResult] {
        try await exclusiveWithGraphWithdrawal {
            try await self.undoTurnNow(id: id, at: time)
        }
    }

    /// Undoes what one Ask step changed (add-agent-tools D7), newest first, in one transaction. A note the step created
    /// goes to Trash while the owner has not changed it. An unknown step throws `invalidChat`; a step with nothing
    /// left to undo returns an empty list.
    public func undoStep(id: String, at time: Date) async throws -> [UndoResult] {
        try await exclusiveWithGraphWithdrawal {
            guard
                let turn = try await self.read({ db in
                    try String.fetchOne(db, sql: "SELECT turn_id FROM ask_step WHERE id = ?", arguments: [id])
                })
            else { throw StoreError.invalidChat }
            try await self.invalidateMeetingPlaybackForUndo(id: turn, turn: true)
            let stamp = StoreTime.string(from: time)
            let indexer = self.noteIndexer
            let includesAsk = self.includesAsk
            let checkRecovery = self.notesRecoveryCheck()
            return try await self.write { db in
                let setIDs = try String.fetchAll(
                    db, sql: "SELECT id FROM change_set WHERE turn_id = ? AND undo_state = 'available'",
                    arguments: [turn])
                let noteIDs = try ChangeJournal.noteIDs(db, changeSetIDs: setIDs)
                if !noteIDs.isEmpty { try checkRecovery(db) }
                let results = try ChangeJournal.undoStep(
                    db, turnID: turn, createdAt: stamp, indexedAt: indexer == nil ? nil : stamp,
                    includesAsk: includesAsk)
                if let indexer { try Self.reindexInside(db, noteIDs: noteIDs, indexer: indexer) }
                return results
            }
        }
    }

    /// Moves a note to Trash and returns the change set id. Search hides it. The body stays readable until purge.
    @discardableResult
    public func trashNote(id: String, at time: Date) async throws -> String {
        try await exclusiveWithGraphWithdrawal {
            try await self.trashNoteNow(id: id, at: time)
        }
    }

    /// Returns a trashed note to search and returns the change set id. A missing note is not recreated. Only
    /// `trashed_at` is cleared: the note's folder is a live folder or none, so it lands there.
    @discardableResult
    public func restoreNote(id: String, at time: Date) async throws -> String {
        try await exclusive {
            try await self.restoreNoteNow(id: id, at: time)
        }
    }

    /// Purges the note and its versions now. An agent pin does not keep them. `onErase` runs once the purge commits,
    /// before the cleanup that can still throw.
    public func deleteNoteNow(id: String, onErase: (@MainActor @Sendable () -> Void)? = nil) async throws {
        try await exclusiveWithGraphWithdrawal {
            try await self.purgeNoteNow(id: id)
            await onErase?()
            try await self.requireFullTruncate()
            try await self.sweepAttachmentFiles()
        }
    }

    /// The same, unless the owner remembered something from the note. Returns whether it purged. Nothing can be
    /// remembered between the check and the purge.
    public func deleteUnrememberedNote(id: String) async throws -> Bool {
        try await exclusiveWithGraphWithdrawal {
            let isRemembered = try await self.read { db in
                try Bool.fetchOne(
                    db, sql: "SELECT EXISTS (SELECT 1 FROM memory_source WHERE kind = 'note' AND source_id = ?)",
                    arguments: [id]) ?? false
            }
            if isRemembered { return false }
            try await self.purgeNoteNow(id: id)
            try await self.requireFullTruncate()
            try await self.sweepAttachmentFiles()
            return true
        }
    }

    /// Purges a note that is still untouched: not in Trash, an empty body, no version but its creation, and a title
    /// `keep` accepts (`keep` also answers false when the caller no longer wants the purge). The check and the purge
    /// are one transaction, so a write that commits first keeps the note (add-notes-editor D7). Returns whether it
    /// purged.
    @discardableResult
    public func discardUntouchedNote(id: String, if keep: @escaping @Sendable (_ title: String?) -> Bool)
        async throws -> Bool
    {
        let handlers = derivedHandlers
        return try await exclusiveWithGraphWithdrawal {
            let purged = try await self.write { db -> Bool in
                guard
                    let row = try Row.fetchOne(
                        db, sql: "SELECT title, body, trashed_at FROM note WHERE id = ?", arguments: [id])
                else { return false }
                let title: String? = row["title"]
                let body: String = row["body"]
                let trashed: String? = row["trashed_at"]
                guard trashed == nil, body.isEmpty, try NoteHistory.versions(db, noteID: id).count <= 1, keep(title)
                else { return false }
                try ChangeJournal.deleteNow(db, noteID: id, handlers: handlers)
                return true
            }
            guard purged else { return false }
            try await self.requireFullTruncate()
            try await self.sweepAttachmentFiles()
            return true
        }
    }

    /// Confirms one Library Trash note, meeting or dictation against current storage. A chat leaves Trash through
    /// `deleteConversation` (add-ask), so it returns false here, as a restored or already purged item does. A
    /// dictation's audio is crypto-shredded with it.
    @discardableResult
    public func deleteTrashedItem(
        id: String, kind: TrashKind, onErase: (@MainActor @Sendable () -> Void)? = nil
    ) async throws -> Bool {
        if kind == .dictation {
            return try await exclusive {
                try await self.eraseTrashedDictationsNow(only: id, onErase: onErase) > 0
            }
        }
        let handlers = derivedHandlers
        return try await exclusiveWithGraphWithdrawal(when: kind == .note || kind == .meeting) {
            if kind == .meeting || kind == .heard {
                try await self.invalidateMeetingPlayback(
                    sql: "SELECT id FROM meeting WHERE id = ? AND trashed_at IS NOT NULL", arguments: [id])
            }
            let deleted = try await self.write { db -> Bool in
                switch kind {
                case .note:
                    guard
                        try String.fetchOne(db, sql: "SELECT trashed_at FROM note WHERE id = ?", arguments: [id])
                            != nil
                    else { return false }
                    try ChangeJournal.deleteNow(db, noteID: id, handlers: handlers)
                    return true
                case .meeting, .heard:
                    guard
                        try String.fetchOne(db, sql: "SELECT trashed_at FROM meeting WHERE id = ?", arguments: [id])
                            != nil
                    else { return false }
                    try Self.purgeInactiveMeeting(db, id: id, handlers: handlers)
                    return true
                case .chat, .dictation: return false
                case .word, .spelling, .suggestion, .snippet:
                    guard try PersonalizationTrash.purgeOne(db, id: id, kind: kind) else { return false }
                    return true
                }
            }
            guard deleted else { return false }
            await onErase?()
            try await self.requireFullTruncate()
            if kind == .meeting || kind == .heard { try await self.finishMeetingPurgesAfterTruncate() }
            // A purged note's attachment files go at once (add-notes-editor D12); Ask's files are never candidates.
            if kind == .note { try await self.sweepAttachmentFiles() }
            return true
        }
    }

    /// Purges a note from Trash. A confirmation for a restored or already purged note does nothing.
    public func deleteTrashedNoteNow(id: String) async throws {
        try await deleteTrashedItem(id: id, kind: .note)
    }

    /// Trashed notes, meetings, conversations, chats and dictations, newest trash first. An empty title is Note,
    /// Meeting, Conversation or Chat.
    /// A dictation's title is its preview (empty before it is transcribed) and its `eraseAt` is the earlier of the
    /// purge and its own expiry. No body, transcript or message is read.
    public func trashRows() async throws -> [TrashRow] {
        let preview = LibrarySearch.previewSQL("dictation")
        let text = LibrarySearch.copyTextSQL("dictation")
        return try await exclusive {
            let chats =
                self.includesAsk
                ? """
                UNION ALL
                SELECT id, 'chat' AS kind, trashed_at, NULL AS expires_at,
                  CASE WHEN trim(title) = '' THEN 'Chat' ELSE title END AS title
                FROM ask_conversation
                WHERE trashed_at IS NOT NULL
                """ : ""
            return try await self.read { db in
                let rows = try Row.fetchAll(
                    db,
                    sql: """
                        SELECT id, 'note' AS kind, trashed_at, NULL AS expires_at,
                          CASE WHEN title IS NULL OR trim(title) = '' THEN 'Note' ELSE title END AS title
                        FROM note
                        WHERE trashed_at IS NOT NULL
                        UNION ALL
                        SELECT id, origin AS kind, trashed_at, heard_expires_at AS expires_at,
                          CASE WHEN title IS NOT NULL AND trim(title) != '' THEN title
                            WHEN origin = 'heard' THEN 'Conversation' ELSE 'Meeting' END AS title
                        FROM meeting
                        WHERE trashed_at IS NOT NULL
                        UNION ALL
                        SELECT id, 'word' AS kind, trashed_at, NULL AS expires_at, term AS title
                        FROM dictionary_entry
                        WHERE trashed_at IS NOT NULL
                        UNION ALL
                        SELECT dictionary_alias.id, 'spelling' AS kind, dictionary_alias.trashed_at, NULL AS expires_at,
                          dictionary_alias.text AS title
                        FROM dictionary_alias
                        JOIN dictionary_entry ON dictionary_entry.id = dictionary_alias.entry_id
                        WHERE dictionary_alias.trashed_at IS NOT NULL
                          AND dictionary_entry.trashed_at IS NULL
                        UNION ALL
                        SELECT id, 'suggestion' AS kind, trashed_at, NULL AS expires_at,
                          wrong_text || ' for ' || right_text AS title
                        FROM learn_candidate
                        WHERE trashed_at IS NOT NULL
                        UNION ALL
                        SELECT id, 'snippet' AS kind, trashed_at, NULL AS expires_at, trigger_phrase AS title
                        FROM snippet
                        WHERE trashed_at IS NOT NULL
                        \(chats)
                        UNION ALL
                        SELECT id, 'dictation' AS kind, trashed_at, expires_at,
                          CASE WHEN (\(text)) != '' THEN \(preview) ELSE '' END AS title
                        FROM dictation
                        WHERE trashed_at IS NOT NULL
                        ORDER BY trashed_at DESC, id DESC
                        """)
                return try rows.map { row in
                    let stamp: String = row["trashed_at"]
                    let kindName: String = row["kind"]
                    let expires: String? = row["expires_at"]
                    guard let trashedAt = StoreTime.date(from: stamp), let kind = TrashKind(rawValue: kindName) else {
                        throw StoreError.invalidJournal
                    }
                    return TrashRow(
                        id: row["id"], kind: kind, title: row["title"], trashedAt: trashedAt,
                        expiresAt: expires.flatMap(StoreTime.date(from:)))
                }
            }
        }
    }

    /// Purges Trash, including owner identities, then checks one full WAL truncate and unlinks
    /// the purged meetings' and dictations' audio and removes the attachment files no chat references any more. Not
    /// undoable. A dictation's audio is crypto-shredded with it. A cleanup failure after the chat purge commits
    /// defers the chats' files to the sweep, as for Delete Immediately; with non-chat items in Trash a
    /// failed truncate still throws. Returns the purged chat ids, so windows can let go of them. `onChatsPurged` gets
    /// them as soon as that purge commits, before anything after it can throw. A supplied graph revision map limits
    /// the owner erasure to the rows reviewed in the window, including an empty map when it showed none. `onErase` runs
    /// after each purge that erased something, so a caller can tell a refusal from an erase that stopped partway.
    @discardableResult
    public func emptyTrash(
        confirmingGraphIdentities graphRevisions: [String: String]? = nil,
        onChatsPurged: (@MainActor @Sendable ([String]) -> Void)? = nil,
        onErase: (@MainActor @Sendable () -> Void)? = nil
    ) async throws -> [String] {
        let handlers = derivedHandlers
        return try await exclusiveWithGraphWithdrawal {
            try await self.reconcileDictationJournals()
            let (ids, identities) = try await self.write { db in
                let identities: Int
                if let graphRevisions {
                    for (id, revision) in graphRevisions {
                        try GraphIdentityJournal.erase(db, nodeKey: id, expected: revision)
                    }
                    identities = graphRevisions.count
                } else {
                    identities = try GraphIdentityJournal.purgeTrash(db)
                }
                let ids = try String.fetchAll(db, sql: "SELECT id FROM note WHERE trashed_at IS NOT NULL")
                try ChangeJournal.purgeNotes(db, noteIDs: ids, handlers: handlers)
                return (ids, identities)
            }
            if identities > 0 || !ids.isEmpty { await onErase?() }
            // Purging deletes the rows and wrapped keys for any meeting audio its retention window still keeps.
            // The files are unlinked after the full truncate.
            let trashedMeetings = "SELECT id FROM meeting WHERE trashed_at IS NOT NULL"
            try await self.invalidateMeetingPlayback(sql: trashedMeetings)
            let meetings = try await self.write { db -> [String] in
                let meetings = try String.fetchAll(db, sql: trashedMeetings)
                for id in meetings {
                    try MeetingJournal.purge(db, meetingID: id, handlers: handlers)
                }
                return meetings
            }
            if !meetings.isEmpty { await onErase?() }
            let dictations = try await self.write { db -> (paths: [String], count: Int) in
                let ids = try String.fetchAll(db, sql: "SELECT id FROM dictation WHERE trashed_at IS NOT NULL")
                return (try Self.deleteDictationRows(db, ids: ids), ids.count)
            }
            if dictations.count > 0 { await onErase?() }
            let personalization = try await self.write { db in
                try PersonalizationTrash.purgeAll(db, cutoff: nil)
            }
            if personalization > 0 { await onErase?() }
            // The chats go last, so no other purge can fail between erasing them and removing their files.
            var chats: [String] = []
            var paths: [String] = []
            if self.includesAsk {
                (chats, paths) = try await self.write { db in
                    let chats = try String.fetchAll(
                        db, sql: "SELECT id FROM ask_conversation WHERE trashed_at IS NOT NULL")
                    return (chats, try AskStore.purge(db, conversationIDs: chats))
                }
                if !chats.isEmpty {
                    await onErase?()
                    await onChatsPurged?(chats)
                }
            }
            if identities > 0 || !ids.isEmpty || !meetings.isEmpty || dictations.count > 0 || personalization > 0 {
                // Notes and meeting audio keep their checked truncate. The chats are erased already, so their files
                // wait for the sweep.
                do {
                    if !chats.isEmpty { try self.beforeAskDeleteCheckpoint() }
                    try await self.requireFullTruncate()
                } catch {
                    if !paths.isEmpty { self.askDeleteCleanupPending = true }
                    throw error
                }
            }
            // Like Delete Immediately, a cleanup failure after the commit is deferred, not reported as a refusal.
            await self.finishCommittedAskPurge(paths)
            if !meetings.isEmpty { try await self.finishMeetingPurgesAfterTruncate() }
            for path in dictations.paths {
                try self.removeRelative(path)
            }
            // The purged notes' attachment files (add-notes-editor D12). The sweep never touches Ask's files.
            try await self.sweepAttachmentFiles()
            return chats
        }
    }

    /// Drops every non-current version. The current body stays. A change set that pointed at a removed version
    /// becomes a tombstone, so Undo skips it. Attachments that only the removed versions embedded are deleted.
    public func removeNoteHistory(id: String) async throws {
        try await exclusiveWithGraphWithdrawal {
            try await self.removeNoteHistoryNow(id: id)
        }
    }

    /// Appends a handler. Open registers the journal and graph handlers. Later calls run after those.
    public func registerDerivedData(_ handler: any DerivedDataHandler) {
        derivedHandlers.append(handler)
    }

    /// Tests only: the registered handlers' kinds, in call order.
    var derivedHandlerKinds: [String] { derivedHandlers.map(\.kind) }

    /// The change set's sentence, from its template key and the live note title, folder name or tag path.
    public func changeMessage(id: String) async throws -> String {
        try await exclusive {
            try await self.read { db in
                try ChangeJournal.message(db, changeSetID: id)
            }
        }
    }

    /// Erases one dictation now, wherever it is (Delete Immediately; add-trash-everywhere D5): its rows and wrapped
    /// audio key in one transaction, a full WAL truncate, then the audio file. Publishes the exact committed IDs
    /// before cleanup. Move to Trash is `trashDictations`.
    public func deleteDictation(
        id: String, onCommit: (@MainActor @Sendable (Set<String>) -> Void)? = nil
    ) async throws {
        try await exclusive {
            try await self.reconcileDictationJournals(ids: [id])
            try await self.deleteDictationNow(id: id, includingRecording: false, onCommit: onCommit)
        }
    }

    public func deleteRecording(id: String) async throws {
        try await exclusive {
            try await self.reconcileDictationJournals(recordingID: id)
            try await self.invalidateMeetingPlayback(
                sql: "SELECT subject_id FROM recording WHERE subject_kind = 'meeting' AND id = ?", arguments: [id])
            try await self.deleteRecordingNow(id: id)
        }
    }

    public func search(_ scope: SearchScope, query: String) async throws -> [String] {
        try await exclusive {
            try await self.searchNow(scope, query: query)
        }
    }

    /// Library search (D8, D9) over `kinds`, one statement per kind, hits grouped notes, meetings, dictations.
    /// `range` is the Lens range, half-open. `calendar` and its time zone turn `after:` and `before:` into local day
    /// starts. Returns `SearchResults.cancelled`, with no statement run, when the task is cancelled while it waits for
    /// the store. Storage errors are thrown. Only an FTS5 query-syntax error becomes the unreadable problem.
    public func searchLibrary(
        _ query: SearchQuery, kinds: Set<SearchScope>, range: DateInterval? = nil, calendar: Calendar,
        limit: Int = 200
    ) async throws -> SearchResults {
        try await exclusive {
            try await self.searchLibraryNow(query, kinds: kinds, range: range, calendar: calendar, limit: limit)
        }
    }

    /// The first line of each displayed transcript, trimmed and cut to 120 characters in SQL.
    public func dictationPreviews(ids: [String]) async throws -> [String: String] {
        try await dictationPreviewRows(ids: ids).mapValues(\.text)
    }

    /// Read each bounded preview and its underlying Copy availability in the same batch.
    public func dictationPreviewRows(ids: [String]) async throws -> [String: DictationPreview] {
        try await exclusive {
            let preview = LibrarySearch.previewSQL("dictation")
            let text = LibrarySearch.copyTextSQL("dictation")
            return try await self.dictationColumns("\(preview) AS preview, (\(text)) != '' AS has_text", ids: ids) {
                DictationPreview(text: $0["preview"], hasCopyText: $0["has_text"])
            }
        }
    }

    /// Each dictation's displayed transcript, preserving its original bytes when nonblank.
    public func dictationTexts(ids: [String]) async throws -> [String: String] {
        try await exclusive {
            try await self.dictationColumns("\(LibrarySearch.copyTextSQL("dictation")) AS value", ids: ids) {
                $0["value"] as String
            }
        }
    }

    /// Library list rows, newest first. A dictation title is the word Dictation. An empty meeting title is Meeting
    /// and an empty note title is Note. Trashed notes and meetings are omitted. Transcript text is not read.
    public func libraryRows(_ scope: SearchScope) async throws -> [LibraryRow] {
        try await exclusive {
            try await self.libraryRowsNow(scope)
        }
    }

    /// Every folder, ordered by case-folded name. Counts exclude trashed notes.
    public func folders() async throws -> [FolderRow] {
        try await exclusive {
            try await self.read { db in try Folders.all(db) }
        }
    }

    /// Creates a folder under `parentID`, or at the top level when nil. Throws `invalidFolder` for a name that is
    /// empty after trimming, longer than 120 characters, contains `/`, or is taken by a sibling in any case.
    @discardableResult
    public func createFolder(name: String, parentID: String?, at time: Date) async throws -> String {
        let stamp = StoreTime.string(from: time)
        return try await exclusive {
            try await self.writeNote { db in
                try Folders.create(db, name: name, parentID: parentID, createdAt: stamp)
            }
        }
    }

    /// Renames a folder under the same rules as `createFolder`.
    @discardableResult
    public func renameFolder(id: String, name: String, at time: Date) async throws -> String {
        let stamp = StoreTime.string(from: time)
        return try await exclusive {
            try await self.writeNote { db in try Folders.rename(db, id: id, name: name, createdAt: stamp) }
        }
    }

    /// Deletes a folder. Its notes, trashed ones included, and its child folders move to its parent. No note is
    /// trashed. Throws `invalidFolder`, writing nothing, when a child's name is taken in the parent.
    @discardableResult
    public func deleteFolder(id: String, at time: Date) async throws -> String {
        let stamp = StoreTime.string(from: time)
        return try await exclusive {
            try await self.write { db in try Folders.delete(db, id: id, createdAt: stamp) }
        }
    }

    /// Files the notes into `folderID`, or at the top level when nil, in one change. Nil when every note is already
    /// there, so nothing is recorded and there is nothing to undo.
    @discardableResult
    public func fileNotes(ids: [String], folderID: String?, at time: Date) async throws -> String? {
        let stamp = StoreTime.string(from: time)
        return try await exclusive {
            try await self.writeNote { db in
                try Folders.file(db, noteIDs: ids, folderID: folderID, createdAt: stamp)
            }
        }
    }

    /// Every tag, ordered by case-folded path. Counts exclude trashed notes. Parent tags are implied by paths. The
    /// rows come from note text through the indexer (add-notes-editor D13); the App's `NotesCoordinator` makes the
    /// tag actions as journaled body edits with `commitNotes`.
    public func tags() async throws -> [TagRow] {
        try await exclusive {
            try await self.read { db in try Tags.all(db) }
        }
    }

    @discardableResult
    public func writeRecording(subject: SubjectKind, subjectID: String, samples: [Float], createdAt: Date) async throws
        -> String
    {
        try await exclusive {
            if subject == .meeting { await self.invalidateMeetingPlayback(subjectID) }
            return try await self.writeRecordingNow(
                subject: subject, subjectID: subjectID, samples: samples, createdAt: createdAt)
        }
    }

    public func readSamples(recordingID: String) async throws -> [Float] {
        try await exclusive {
            try await self.readSamplesNow(recordingID: recordingID)
        }
    }

    /// The recording's samples in one zeroable buffer for the transcript player (add-transcript-player D9). Nothing is
    /// written to disk; the caller zeroes it when the detail closes.
    public func readSampleBuffer(recordingID: String) async throws -> DecryptedSamples {
        try await exclusive {
            try await self.withRecordingFile(recordingID: recordingID) { url, fileKey, context in
                try AudioFile.readSampleBuffer(from: url, fileKey: fileKey, context: context)
            }
        }
    }

    /// Up to `count` one-second frames of a finished recording from frame `first` (0-based), decrypted. Only those
    /// frames are read, and the store is free between calls, so a long meeting track streams with a few seconds in
    /// memory. Throws `invalidAudio` for a recording with no finished frames or a `first` past its last frame.
    public func readFrames(recordingID: String, first: Int, count: Int) async throws -> [Float] {
        try await exclusive {
            let samples = try await readFrameBufferNow(recordingID: recordingID, first: first, count: count)
            defer { samples.zero() }
            return samples.withSamples(in: 0..<samples.count) { Array($0) } ?? []
        }
    }

    /// Read a playback chunk from a visible, stopped meeting. The caller owns at most ten seconds of decrypted
    /// samples per call and zeroes them after the audio engine has released the buffer.
    public func readMeetingPlaybackFrames(
        meetingID: String, recordingID: String, redactionGeneration: Int, first: Int, count: Int
    ) async throws -> DecryptedSamples {
        guard (1...10).contains(count) else { throw StoreError.invalidAudio }
        return try await exclusive {
            try await readFrameBufferNow(
                recordingID: recordingID, first: first, count: count,
                meeting: (meetingID, redactionGeneration))
        }
    }

    private func readFrameBufferNow(
        recordingID: String, first: Int, count: Int, meeting: (id: String, generation: Int)? = nil
    ) async throws -> DecryptedSamples {
        guard let audioKey else { throw StoreError.notOpen }
        let row = try await read { db -> (path: String, wrapped: Data, subject: String, frames: Int) in
            if let meeting {
                try Self.checkMeetingRedaction(db, meeting: meeting.id, generation: meeting.generation)
                guard
                    try Bool.fetchOne(
                        db,
                        sql: """
                            SELECT EXISTS(SELECT 1 FROM meeting WHERE id = ? AND trashed_at IS NULL
                                AND state IN ('done', 'interrupted', 'failed'))
                            """, arguments: [meeting.id]) == true
                else { throw StoreError.invalidAudio }
            }
            guard
                let fetched = try Row.fetchOne(
                    db,
                    sql: """
                        SELECT relative_path, wrapped_file_key, subject_kind, subject_id, frame_count FROM recording WHERE id = ?
                        """, arguments: [recordingID])
            else { throw StoreError.invalidAudio }
            let subject: String = fetched["subject_kind"]
            if let meeting {
                guard subject == SubjectKind.meeting.rawValue, (fetched["subject_id"] as String) == meeting.id else {
                    throw StoreError.invalidAudio
                }
            }
            return (fetched["relative_path"], fetched["wrapped_file_key"], subject, fetched["frame_count"])
        }
        var fileKey = try Self.unwrap(row.wrapped, audioKey: audioKey)
        defer { fileKey.resetBytes(in: 0..<fileKey.count) }
        return try AudioFile.readFrameBuffer(
            from: try fileURL(row.path), fileKey: SymmetricKey(data: fileKey),
            context: row.subject == SubjectKind.meeting.rawValue ? .meeting : .dictation, first: first,
            count: count, total: row.frames)
    }
    public func runRetention(at instant: Date) async throws {
        _ = try await exclusive {
            try await self.retainNow(at: instant)
        }
    }

    /// Applies the history horizon, then the storage cap. A nil cap is 2147483648 bytes. Attachments that only the
    /// thinned versions embedded are deleted.
    @discardableResult
    public func thinHistory(at instant: Date, capBytes: Int? = nil) async throws -> StorageReport {
        try await exclusiveWithGraphWithdrawal {
            let report = try await self.thinNow(at: instant, capBytes: capBytes)
            try await self.requireFullTruncate()
            try await self.sweepAttachmentFiles()
            return report
        }
    }

    /// The storage report at the production cap. Does not delete versions.
    public func storageReport() async throws -> StorageReport {
        try await exclusive {
            try await self.read { db in
                try HistoryThinning.report(
                    db, at: StoreTime.string(from: Date()), capBytes: HistoryThinning.defaultCap)
            }
        }
    }

    /// The note body as of `instant`, from versions only. A trashed note still reads. A purged note does not.
    public func noteText(id: String, asOf instant: Date) async throws -> String? {
        try await exclusive {
            try await self.read { db in
                try HistoryThinning.noteText(db, noteID: id, asOf: StoreTime.string(from: instant))
            }
        }
    }

    public func dictationRawText(id: String) async throws -> String? {
        try await exclusive {
            try await self.read { db in
                try String.fetchOne(db, sql: "SELECT raw_text FROM dictation WHERE id = ?", arguments: [id])
            }
        }
    }

    public func meetingTitle(id: String) async throws -> String? {
        try await exclusive {
            try await self.read { db in
                try String.fetchOne(db, sql: "SELECT title FROM meeting WHERE id = ?", arguments: [id])
            }
        }
    }

    public func noteBody(id: String) async throws -> String? {
        try await exclusive {
            try await self.read { db in
                try String.fetchOne(db, sql: "SELECT body FROM note WHERE id = ?", arguments: [id])
            }
        }
    }

    /// Taint runs on the current version. An empty list means the whole body is first-party.
    public func noteTaintRuns(id: String) async throws -> [TaintRun] {
        try await exclusive {
            try await self.read { db in
                guard
                    let row = try Row.fetchOne(
                        db, sql: "SELECT current_version_id FROM note WHERE id = ?", arguments: [id])
                else { throw StoreError.invalidJournal }
                let versionID: String? = row["current_version_id"]
                return try TaintRuns.load(db, versionID: versionID)
            }
        }
    }

    public func recordingCount(subject: SubjectKind, subjectID: String) async throws -> Int {
        try await exclusive {
            try await self.read { db in
                try Int.fetchOne(
                    db,
                    sql: "SELECT COUNT(*) FROM recording WHERE subject_kind = ? AND subject_id = ?",
                    arguments: [subject.rawValue, subjectID]
                ) ?? 0
            }
        }
    }

    /// The migrations this library ran, in the order they were applied.
    public func migrationIdentifiers() async throws -> [String] {
        try await exclusive {
            try await self.read { db in
                try String.fetchAll(db, sql: "SELECT identifier FROM grdb_migrations ORDER BY rowid")
            }
        }
    }

    /// Writes one note version for `body` at `createdAt` and points `current_version_id` at it.
    @discardableResult
    func writeNoteVersion(noteID: String, body: String, createdAt: Date) async throws -> String {
        let stamp = StoreTime.string(from: createdAt)
        return try await exclusive {
            try await self.write { db in
                try SectionManifest.insertVersion(db, noteID: noteID, body: body, createdAt: stamp)
            }
        }
    }

    /// The body stored by `versionID`, rebuilt from its sections.
    func noteVersionBody(id versionID: String) async throws -> String {
        try await exclusive {
            try await self.read { db in
                try SectionManifest.body(db, versionID: versionID)
            }
        }
    }

    /// Drops every version of the note. The note row stays. Unreferenced blobs go with the cascade.
    func purgeNoteVersions(noteID: String) async throws {
        try await exclusiveWithGraphWithdrawal {
            try await self.write { db in
                try GraphLifecycle.removeNote(db, id: noteID, keepingCurrent: false)
                try db.execute(sql: "DELETE FROM note_version WHERE note_id = ?", arguments: [noteID])
            }
            try await self.requireFullTruncate()
        }
    }

    /// One baseline version for each note that has none. A second call inserts nothing.
    func backfillBaselineVersions() async throws {
        try await exclusive {
            try await self.write { db in
                try SectionManifest.backfill(db)
            }
        }
    }

    func withDatabase<T: Sendable>(_ body: @Sendable (Database) throws -> T) async throws -> T {
        try await exclusive {
            try await self.read(body)
        }
    }

    func withWrite<T: Sendable>(_ body: @Sendable (Database) throws -> T) async throws -> T {
        try await exclusive {
            try await self.write(body)
        }
    }

    private func readRecoveryEnvelope() throws -> Data? {
        guard fileManager.fileExists(atPath: recoveryURL.path) else { return nil }
        let handle = try FileHandle(forReadingFrom: recoveryURL)
        defer { try? handle.close() }
        guard let data = try handle.read(upToCount: 4097), !data.isEmpty, data.count <= 4096 else {
            throw StoreError.wrongRecoverySecret
        }
        return data
    }

    private func availableRecoveryEnvelope() throws -> Data? {
        do {
            return try readRecoveryEnvelope()
        } catch StoreError.wrongRecoverySecret {
            return nil
        }
    }

    private func retryVaultRecoveryRetirement() async {
        do {
            guard let keys, let databaseKey, let audioKey, let envelope = try readRecoveryEnvelope() else { return }
            let confirmed = try await read { db in
                try VaultRecoveryConfirmation.verifies(in: db, envelope: envelope, audioKey: audioKey)
            }
            guard confirmed, let secret = try await keys.recoverySecret(),
                let recovered = try? RecoverySecret.open(envelope: envelope, secret: secret),
                recovered.database == databaseKey, recovered.audio == audioKey
            else { return }
            try await keys.retireRecoverySecret(matching: secret)
        } catch {
            HaloLog.store.notice("recovery pending key retirement deferred")
        }
    }

    private func unlockNow(secret: Data) async throws {
        guard let keys else { throw StoreError.notOpen }
        guard let envelope = try readRecoveryEnvelope() else { throw StoreError.wrongRecoverySecret }
        let opened = try RecoverySecret.open(envelope: envelope, secret: secret)
        try validateRecoveryCandidate(databaseKey: opened.database, audioKey: opened.audio)
        let journal = try existingDictationJournal(databaseKey: opened.database, audioKey: opened.audio)
        try await keys.installRecoveredKeys(database: opened.database, audio: opened.audio)
        try createDirectories()
        try await openWithKeys(
            database: opened.database, audio: opened.audio, databaseExists: true, restoredJournal: journal)
        if migrationTarget == nil {
            try await durableWrite { db in
                try VaultRecoveryConfirmation.record(in: db, envelope: envelope, audioKey: opened.audio)
            }
            await retryVaultRecoveryRetirement()
        }
    }

    private func validateRecoveryCandidate(databaseKey: Data, audioKey: Data) throws {
        guard fileManager.fileExists(atPath: databaseURL.path) else { throw StoreError.recoveryRequired }
        if try headerIsPlaintext() { throw StoreError.plaintextDatabase }
        var configuration = Configuration()
        configuration.readonly = true
        configuration.prepareDatabase { db in
            try Self.prepareCipher(db, key: databaseKey)
            try db.execute(sql: "PRAGMA query_only = ON")
        }
        do {
            let candidate = try DatabaseQueue(path: databaseURL.path, configuration: configuration)
            try candidate.read { db in
                guard try db.tableExists("recording"), try db.tableExists("grdb_migrations"),
                    try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM grdb_migrations") ?? 0 > 0
                else { throw StoreError.wrongKey }
                try Self.validateRecoveryEvidence(in: db, audioKey: audioKey)
            }
            try candidate.close()
        } catch let error as DatabaseError where Self.isNotADatabase(error) {
            throw StoreError.wrongKey
        }
    }

    private static func validateRecoveryEvidence(in db: Database, audioKey: Data) throws {
        guard try VaultRecoveryConfirmation.audioKeyMatches(in: db, envelope: nil, audioKey: audioKey) != false
        else { throw StoreError.wrongKey }
        for table in ["recording", "ask_blob"] where try db.tableExists(table) {
            guard let wrapped = try Data.fetchOne(db, sql: "SELECT wrapped_file_key FROM \(table) LIMIT 1")
            else { continue }
            guard var fileKey = try? Self.unwrap(wrapped, audioKey: audioKey) else { throw StoreError.wrongKey }
            defer { fileKey.resetBytes(in: fileKey.startIndex..<fileKey.endIndex) }
            guard fileKey.count == 32 else { throw StoreError.wrongKey }
        }
    }

    nonisolated func dictationStartInsert(
        in db: Database, start: (second: String, fraction: TimeInterval)
    ) throws -> (columns: SQL, values: SQL) {
        // Only migration fixtures open a capped schema. Keep the original writer available to populate those stores.
        if migrationTarget != nil,
            try !db.columns(in: "dictation").contains(where: { $0.name == "created_at_fraction" })
        {
            return ("created_at", "\(start.second)")
        }
        return ("created_at, created_at_fraction", "\(start.second), \(start.fraction)")
    }

    private func insertDictationNow(
        rawText: String, cleanedText: String?, bundleID: String?, createdAt: Date
    ) async throws -> String {
        let id = Self.newID()
        let timeZoneOffsetMinutes = TimeZone.current.secondsFromGMT(for: createdAt) / 60
        let start = StoreTime.dictationStart(createdAt)
        let expires = StoreTime.expires(after: createdAt)
        try await write { db in
            let time = try self.dictationStartInsert(in: db, start: start)
            // A migration test can open a store stopped before v8-speech-timing. That table has no offset column.
            let hasOffset = try db.columns(in: "dictation").contains { $0.name == "tz_offset_min" }
            if hasOffset {
                try db.execute(
                    literal: """
                        INSERT INTO dictation (
                          id, \(time.columns), expires_at, bundle_id, raw_text, cleaned_text, tz_offset_min
                        ) VALUES (
                          \(id), \(time.values), \(expires), \(bundleID), \(rawText), \(cleanedText),
                          \(timeZoneOffsetMinutes)
                        )
                        """)
            } else {
                try db.execute(
                    literal: """
                        INSERT INTO dictation (id, \(time.columns), expires_at, bundle_id, raw_text, cleaned_text)
                        VALUES (\(id), \(time.values), \(expires), \(bundleID), \(rawText), \(cleanedText))
                        """)
            }
        }
        return id
    }

    private func insertMeetingNow(title: String?, createdAt: Date) async throws -> String {
        let id = Self.newID()
        let stamp = StoreTime.string(from: createdAt)
        try await write { db in
            try db.execute(
                sql: "INSERT INTO meeting (id, created_at, title, started_at, ended_at) VALUES (?, ?, ?, NULL, NULL)",
                arguments: [id, stamp, title]
            )
        }
        return id
    }

    private func insertNoteNow(title: String?, body: String, createdAt: Date) async throws -> String {
        let stamp = StoreTime.string(from: createdAt)
        let input = noteIndexer?.index(title: title ?? "", body: body)
        return try await writeNote { db in
            let id = try ChangeJournal.createNote(
                db, title: title, body: body, createdAt: stamp, indexedAt: input == nil ? nil : stamp)
            if let input { try NoteGraph.write(db, noteID: id, input: input, author: ChangeAuthor.owner.rawValue) }
            return id
        }
    }

    /// The body is parsed before the write transaction (D6), so the parse never holds the SQLite writer.
    private func commitNoteNow(
        id: String, title: String?, body: String, author: ChangeAuthor, turnID: String?, runs: [TaintRun]?,
        at time: Date
    ) async throws -> String {
        let stamp = StoreTime.string(from: time)
        let input = noteIndexer?.index(title: title ?? "", body: body)
        return try await writeNote { db in
            let set = try ChangeJournal.commit(
                db, noteID: id, title: title, body: body, author: author, turnID: turnID, runs: runs,
                createdAt: stamp, indexedAt: input == nil ? nil : stamp)
            if let input { try NoteGraph.write(db, noteID: id, input: input, author: author.rawValue) }
            return set
        }
    }

    private func markNoteAsOwnNow(id: String, start: Int, end: Int, author: ChangeAuthor, at time: Date) async throws
        -> String
    {
        let stamp = StoreTime.string(from: time)
        let input = try await currentIndexInput(noteID: id)
        return try await writeNote { db in
            let set = try ChangeJournal.markOwn(
                db, noteID: id, start: start, end: end, author: author, createdAt: stamp)
            if let input { try NoteGraph.write(db, noteID: id, input: input, author: author.rawValue) }
            return set
        }
    }

    /// Undoing a restore can put a visible meeting back into Trash. Renames and stale restores leave it alone.
    private func invalidateMeetingPlaybackForUndo(id: String, turn: Bool) async throws {
        let key = turn ? "turn_id" : "id"
        try await invalidateMeetingPlayback(
            sql: """
                SELECT m.id FROM change_set c JOIN change_field f ON f.change_set_id = c.id
                JOIN meeting m ON m.id = f.object_id
                WHERE c.\(key) = ? AND c.undo_state = 'available' AND f.object_kind = 'meeting'
                  AND f.field_name = 'trashed_at' AND f.before_value IS NOT NULL AND f.after_value IS NULL
                  AND m.trashed_at IS NULL AND m.state NOT IN ('recording', 'paused')
                """, arguments: [id])
    }

    /// Undo's body is a three-way merge known only inside the transaction, so it is parsed there (D6).
    private func undoChangeSetNow(id: String, at time: Date) async throws -> UndoResult {
        try await invalidateMeetingPlaybackForUndo(id: id, turn: false)
        let stamp = StoreTime.string(from: time)
        let indexer = noteIndexer
        let includesAsk = includesAsk
        let checkRecovery = notesRecoveryCheck()
        return try await write { db in
            let noteIDs = try ChangeJournal.noteIDs(db, changeSetIDs: [id])
            if !noteIDs.isEmpty { try checkRecovery(db) }
            let result = try ChangeJournal.undo(
                db, changeSetID: id, createdAt: stamp, indexedAt: indexer == nil ? nil : stamp,
                includesAsk: includesAsk, graphCreatedAt: StoreTime.retrievalStamp(from: time))
            if let indexer, result.state == .undone {
                try Self.reindexInside(db, noteIDs: noteIDs, indexer: indexer)
            }
            return result
        }
    }

    private func undoTurnNow(id: String, at time: Date) async throws -> [UndoResult] {
        try await invalidateMeetingPlaybackForUndo(id: id, turn: true)
        let stamp = StoreTime.string(from: time)
        let indexer = noteIndexer
        let includesAsk = includesAsk
        let checkRecovery = notesRecoveryCheck()
        return try await write { db in
            let setIDs = try String.fetchAll(
                db, sql: "SELECT id FROM change_set WHERE turn_id = ? AND undo_state = 'available'", arguments: [id])
            let noteIDs = try ChangeJournal.noteIDs(db, changeSetIDs: setIDs)
            if !noteIDs.isEmpty { try checkRecovery(db) }
            let results = try ChangeJournal.undoTurn(
                db, turnID: id, createdAt: stamp, indexedAt: indexer == nil ? nil : stamp,
                includesAsk: includesAsk)
            if let indexer { try Self.reindexInside(db, noteIDs: noteIDs, indexer: indexer) }
            return results
        }
    }

    /// Parses the stored title and body before a write that keeps the body (restore, Mark as Mine, reindex).
    /// Nil when no indexer is registered or the note is gone.
    func currentIndexInput(noteID: String) async throws -> NoteIndexInput? {
        guard let indexer = noteIndexer else { return nil }
        let row = try await read { db -> (title: String?, body: String)? in
            guard
                let row = try Row.fetchOne(db, sql: "SELECT title, body FROM note WHERE id = ?", arguments: [noteID])
            else { return nil }
            let title: String? = row["title"]
            let body: String = row["body"]
            return (title, body)
        }
        guard let row else { return nil }
        return indexer.index(title: row.title ?? "", body: row.body)
    }

    private static func reindexInside(_ db: Database, noteIDs: [String], indexer: any NoteIndexing) throws {
        for noteID in noteIDs {
            guard
                let row = try Row.fetchOne(db, sql: "SELECT title, body FROM note WHERE id = ?", arguments: [noteID])
            else { continue }
            let title: String? = row["title"]
            let body: String = row["body"]
            let input = indexer.index(title: title ?? "", body: body)
            try NoteGraph.write(db, noteID: noteID, input: input, author: ChangeAuthor.owner.rawValue)
        }
    }

    private func trashNoteNow(id: String, at time: Date) async throws -> String {
        let stamp = StoreTime.string(from: time)
        return try await write { db in
            try ChangeJournal.trash(db, noteID: id, createdAt: stamp)
        }
    }

    private func restoreNoteNow(id: String, at time: Date) async throws -> String {
        let stamp = StoreTime.string(from: time)
        let input = try await currentIndexInput(noteID: id)
        return try await writeNote { db in
            let set = try ChangeJournal.restore(db, noteID: id, createdAt: stamp)
            if let input { try NoteGraph.write(db, noteID: id, input: input, author: ChangeAuthor.owner.rawValue) }
            return set
        }
    }

    /// Purges one note. The caller checks the full WAL truncate once after its last purge.
    private func purgeNoteNow(id: String) async throws {
        let handlers = derivedHandlers
        try await write { db in
            try ChangeJournal.deleteNow(db, noteID: id, handlers: handlers)
        }
    }

    private func removeNoteHistoryNow(id: String) async throws {
        let handlers = derivedHandlers
        try await write { db in
            try ChangeJournal.removeHistory(db, noteID: id, handlers: handlers)
        }
        try await requireFullTruncate()
        try await sweepAttachmentFiles()
    }

    func deleteDictationNow(
        id: String, includingRecording: Bool = true,
        onCommit: (@MainActor @Sendable (Set<String>) -> Void)? = nil
    ) async throws {
        if includingRecording { closeJournal(id) }
        try await shred(
            pathsSQL: """
                SELECT relative_path FROM recording WHERE subject_kind = 'dictation' AND subject_id = ?
                AND (? OR NOT EXISTS (SELECT 1 FROM dictation WHERE id = ? AND state = 'recording'))
                """,
            arguments: [id, includingRecording, id], onCommit: onCommit
        ) { db in
            try db.execute(
                sql: """
                    DELETE FROM recording WHERE subject_kind = 'dictation' AND subject_id = ?
                    AND (? OR NOT EXISTS (SELECT 1 FROM dictation WHERE id = ? AND state = 'recording'))
                    """,
                arguments: [id, includingRecording, id]
            )
            try LearnedSources.willDelete(
                db, dictationIDs: [id], erasing: true, at: StoreTime.string(from: Date()))
            let ids = try String.fetchAll(
                db, sql: "DELETE FROM dictation WHERE id = ? AND (? OR state != 'recording') RETURNING id",
                arguments: [id, includingRecording])
            return Set(ids)
        }
    }

    /// Erases trashed dictations (one, or all with nil) with their audio: one transaction, a full WAL truncate, then
    /// the files. Returns how many it erased; with none it writes nothing.
    func eraseTrashedDictationsNow(
        only id: String?, onErase: (@MainActor @Sendable () -> Void)? = nil
    ) async throws -> Int {
        try await reconcileDictationJournals(ids: id.map { [$0] })
        let filter = id == nil ? "" : " AND id = ?"
        let arguments: StatementArguments = id.map { [$0] } ?? []
        let (paths, count) = try await write { db -> ([String], Int) in
            let ids = try String.fetchAll(
                db, sql: "SELECT id FROM dictation WHERE trashed_at IS NOT NULL\(filter)", arguments: arguments)
            guard !ids.isEmpty else { return ([], 0) }
            return (try Self.deleteDictationRows(db, ids: ids), ids.count)
        }
        guard count > 0 else { return 0 }
        await onErase?()
        try await requireFullTruncate()
        for path in paths {
            try removeRelative(path)
        }
        return count
    }

    /// Deletes the dictations and their recording rows (the wrapped keys) inside the caller's transaction and returns
    /// the audio files to unlink after the full truncate. The replacement log cascades; the delete trigger tombstones
    /// their change sets. What a dictation taught goes with it only when it was in Trash or is `erasing`
    /// (`LearnedSources`).
    static func deleteDictationRows(_ db: Database, ids: [String], erasing: Bool = false) throws -> [String] {
        try LearnedSources.willDelete(db, dictationIDs: ids, erasing: erasing, at: StoreTime.string(from: Date()))
        var paths: [String] = []
        var start = 0
        while start < ids.count {
            let chunk = Array(ids[start..<min(start + 500, ids.count)])
            start += chunk.count
            let marks = Array(repeating: "?", count: chunk.count).joined(separator: ",")
            let arguments = StatementArguments(chunk)
            paths += try String.fetchAll(
                db,
                sql:
                    "SELECT relative_path FROM recording WHERE subject_kind = 'dictation' AND subject_id IN (\(marks))",
                arguments: arguments)
            try db.execute(
                sql: "DELETE FROM recording WHERE subject_kind = 'dictation' AND subject_id IN (\(marks))",
                arguments: arguments)
            try db.execute(sql: "DELETE FROM dictation WHERE id IN (\(marks))", arguments: arguments)
        }
        return paths
    }

    private func deleteRecordingNow(id: String) async throws {
        try await shred(pathsSQL: "SELECT relative_path FROM recording WHERE id = ?", arguments: [id]) { db in
            try db.execute(sql: "DELETE FROM recording WHERE id = ?", arguments: [id])
        }
    }

    /// The origin of the `meeting` rows a scope lists. A literal from the enum, so it can stand in SQL text.
    static func origin(_ scope: SearchScope) -> String {
        (scope == .heard ? MeetingOrigin.heard : .meeting).rawValue
    }

    func searchNow(_ scope: SearchScope, query: String) async throws -> [String] {
        guard pool != nil else { throw StoreError.notOpen }
        if scope == .chat, !includesAsk { return [] }
        let sql: String
        var arguments: StatementArguments = [query]
        switch scope {
        case .dictation:
            sql = """
                SELECT dictation.id FROM dictation
                JOIN dictation_fts ON dictation.rowid = dictation_fts.rowid
                WHERE dictation_fts MATCH ? AND dictation.trashed_at IS NULL
                """
        case .meeting, .heard:
            let origin = Self.origin(scope)
            // The one meeting search path (add-meeting-capture D6): titles, or transcript text from the final pass,
            // or from live captions while that track has no final pass. Trashed meetings are hidden.
            sql = """
                SELECT meeting.id FROM meeting
                JOIN meeting_fts ON meeting.rowid = meeting_fts.rowid
                WHERE meeting_fts MATCH ? AND meeting.trashed_at IS NULL AND meeting.origin = '\(origin)'
                UNION
                SELECT segment.meeting_id FROM transcript_segment AS segment
                JOIN transcript_fts ON segment.rowid = transcript_fts.rowid
                JOIN meeting ON meeting.id = segment.meeting_id
                WHERE transcript_fts MATCH ? AND meeting.trashed_at IS NULL AND meeting.origin = '\(origin)'
                  AND (
                    segment.pass = 'final'
                    OR NOT EXISTS (
                      SELECT 1 FROM transcript_segment AS final
                      WHERE final.meeting_id = segment.meeting_id AND final.track = segment.track
                        AND final.pass = 'final'))
                """
            arguments = [query, query]
        case .note:
            sql = """
                SELECT note.id FROM note
                JOIN note_fts ON note.rowid = note_fts.rowid
                WHERE note_fts MATCH ? AND note.trashed_at IS NULL AND note.is_template = 0
                """
        case .chat:
            sql = """
                SELECT DISTINCT ask_conversation.id FROM ask_fts
                JOIN ask_version ON ask_version.rowid = ask_fts.rowid
                JOIN ask_turn ON ask_turn.id = ask_version.turn_id
                JOIN ask_conversation ON ask_conversation.id = ask_turn.conversation_id
                WHERE ask_fts MATCH ? AND ask_conversation.trashed_at IS NULL
                """
        }
        do {
            let bound = arguments
            return try await read { db in
                try String.fetchAll(db, sql: sql, arguments: bound)
            }
        } catch let error as StoreError {
            throw error
        } catch let error as DatabaseError where error.resultCode == .SQLITE_ERROR {
            throw StoreError.invalidQuery
        }
    }

    private func searchLibraryNow(
        _ query: SearchQuery, kinds: Set<SearchScope>, range: DateInterval?, calendar: Calendar, limit: Int
    ) async throws -> SearchResults {
        if Task.isCancelled { return .cancelled }
        guard pool != nil else { throw StoreError.notOpen }
        guard !query.isEmpty else { return SearchResults(groups: [], problems: query.problems) }
        let started = ContinuousClock.now
        var groups: [SearchGroup] = []
        for kind in SearchQuery.orderedKinds(kinds) {
            if Task.isCancelled { return .cancelled }
            if kind == .chat, !includesAsk { continue }
            guard let plan = query.plan(for: kind) else { continue }
            let (hitsStatement, countStatement) = LibrarySearch.statements(
                kind: kind, plan: plan, range: range, calendar: calendar, limit: limit)
            searchStatementCount += 1
            do {
                let hits = try await read { db in try LibrarySearch.hits(db, hitsStatement, kind: kind) }
                var total = hits.count
                if hits.count >= limit {
                    searchStatementCount += 1
                    total = try await read { db in
                        try Int.fetchOne(db, sql: countStatement.sql, arguments: countStatement.arguments) ?? 0
                    }
                }
                if !hits.isEmpty { groups.append(SearchGroup(kind: kind, hits: hits, total: total)) }
            } catch  where LibrarySearch.isQuerySyntaxError(error) {
                return SearchResults(groups: [], problems: query.problems + [SearchResults.unreadableProblem])
            }
        }
        let elapsed = ContinuousClock.now - started
        let ms = Int(elapsed.components.seconds * 1000 + elapsed.components.attoseconds / 1_000_000_000_000_000)
        let hitCount = groups.reduce(0) { $0 + $1.hits.count }
        HaloLog.store.info("\(SearchLogLine(ms: ms, kinds: kinds.count, hits: hitCount).text, privacy: .public)")
        return SearchResults(groups: groups, problems: query.problems)
    }

    private func dictationColumns<Value: Sendable>(
        _ columns: String, ids: [String], decode: @escaping @Sendable (Row) -> Value
    ) async throws -> [String: Value] {
        var values: [String: Value] = [:]
        var start = 0
        while start < ids.count {
            let chunk = Array(ids[start..<min(start + 500, ids.count)])
            start += chunk.count
            let marks = Array(repeating: "?", count: chunk.count).joined(separator: ", ")
            let sql = "SELECT id, \(columns) FROM dictation WHERE id IN (\(marks))"
            let pairs = try await read { db in
                try Row.fetchAll(db, sql: sql, arguments: StatementArguments(chunk)).map { row -> (String, Value) in
                    (row["id"], decode(row))
                }
            }
            for (id, value) in pairs { values[id] = value }
        }
        return values
    }

    private func libraryRowsNow(_ scope: SearchScope) async throws -> [LibraryRow] {
        guard pool != nil else { throw StoreError.notOpen }
        if scope == .chat, !includesAsk { return [] }
        let sql: String
        switch scope {
        case .dictation:
            // The title is a literal. The transcript columns are not selected. A dictation still recording has no
            // text yet and is not listed (add-dictation-history D2).
            sql = """
                SELECT id, created_at, created_at_fraction, 'Dictation' AS title, app_name, audio_ms, state, outcome,
                  recovered
                FROM dictation
                WHERE state != 'recording' AND trashed_at IS NULL
                ORDER BY created_at DESC, created_at_fraction DESC, id DESC
                """
        case .meeting, .heard:
            sql = """
                SELECT id, created_at,
                  CASE WHEN title IS NULL OR trim(title) = '' THEN '\(scope == .heard ? "Conversation" : "Meeting")'
                    ELSE title END AS title,
                  source_app, duration_ms, state, in_person
                FROM meeting
                WHERE trashed_at IS NULL AND origin = '\(Self.origin(scope))'
                ORDER BY created_at DESC, id DESC
                """
        case .note:
            sql = """
                SELECT id, created_at,
                  CASE WHEN title IS NULL OR trim(title) = '' THEN 'Note' ELSE title END AS title,
                  folder_id,
                  (SELECT group_concat(tag_id, ',') FROM (
                    SELECT tag_id FROM note_tag WHERE note_tag.note_id = note.id ORDER BY tag_id
                  )) AS tag_ids
                FROM note
                WHERE trashed_at IS NULL AND is_template = 0
                ORDER BY created_at DESC, id DESC
                """
        case .chat:
            // A chat's list date is its last activity.
            sql = """
                SELECT id, updated_at AS created_at, title
                FROM ask_conversation
                WHERE trashed_at IS NULL
                ORDER BY updated_at DESC, id DESC
                """
        }
        return try await read { db in
            let rows = try Row.fetchAll(db, sql: sql)
            var items: [LibraryRow] = []
            items.reserveCapacity(rows.count)
            for row in rows {
                let id: String = row["id"]
                let stamp: String = row["created_at"]
                let title: String = row["title"]
                guard let createdAt = StoreTime.date(from: stamp) else { throw StoreError.fileSystem }
                if scope == .dictation {
                    let fraction: TimeInterval = row["created_at_fraction"]
                    let state: String = row["state"]
                    let outcome: String? = row["outcome"]
                    let recovered: Int = row["recovered"]
                    items.append(
                        LibraryRow(
                            id: id, createdAt: createdAt.addingTimeInterval(fraction), title: title,
                            appName: row["app_name"],
                            audioMilliseconds: row["audio_ms"], state: DictationState(rawValue: state),
                            outcome: outcome.flatMap(DictationOutcomeCode.init(rawValue:)), recovered: recovered == 1))
                    continue
                }
                if scope == .meeting || scope == .heard {
                    let state: String = row["state"]
                    let inPerson: Int = row["in_person"]
                    items.append(
                        LibraryRow(
                            id: id, createdAt: createdAt, title: title, appName: row["source_app"],
                            audioMilliseconds: row["duration_ms"], meetingState: MeetingState(rawValue: state),
                            inPerson: inPerson == 1))
                    continue
                }
                let tagIDs: String? = row["tag_ids"]
                items.append(
                    LibraryRow(
                        id: id, createdAt: createdAt, title: title, folderID: row["folder_id"],
                        tagIDs: tagIDs.map { $0.split(separator: ",").map(String.init) } ?? []))
            }
            return items
        }
    }

    private func writeRecordingNow(subject: SubjectKind, subjectID: String, samples: [Float], createdAt: Date)
        async throws -> String
    {
        if samples.isEmpty { throw StoreError.invalidAudio }
        guard let audioKey else { throw StoreError.notOpen }
        let id = Self.newID()
        guard let uuid = UUID(uuidString: id) else { throw StoreError.fileSystem }
        var fileKeyData = try randomBytes(32)
        defer { fileKeyData.resetBytes(in: 0..<fileKeyData.count) }
        let fileKey = SymmetricKey(data: fileKeyData)
        var prefix = try randomBytes(4)
        defer { prefix.resetBytes(in: 0..<prefix.count) }
        let relative = "Staging/\(id).haloaudio"
        let staging = try fileURL(relative)
        // A meeting's audio is 16-bit PCM like its journaled tracks (add-meeting-capture D6); other subjects Float32.
        let format: AudioFile.SampleFormat = subject == .meeting ? .int16 : .float32
        let header = AudioFile.header(recordingID: uuid, noncePrefix: prefix, format: format)
        do {
            try header.write(to: staging, options: [.atomic])
        } catch {
            throw StoreError.fileSystem
        }
        try setMode(0o600, at: staging)
        let wrapped = try wrap(fileKey: fileKeyData, audioKey: audioKey)
        let stamp = StoreTime.string(from: createdAt)
        try await write { db in
            try db.execute(
                sql: """
                    INSERT INTO recording (
                      id, subject_kind, subject_id, created_at, audio_expires_at,
                      sample_rate, channel_count, frame_count, byte_count, relative_path, wrapped_file_key
                    ) VALUES (?, ?, ?, ?, ?, ?, 1, 0, ?, ?, ?)
                    """,
                arguments: [
                    id, subject.rawValue, subjectID, stamp, StoreTime.expires(after: createdAt),
                    SpeechAudioFormat.sampleRate, header.count, relative, wrapped,
                ]
            )
        }
        let handle = try FileHandle(forWritingTo: staging)
        var closed = false
        defer { if !closed { try? handle.close() } }
        try handle.seekToEnd()
        var offset = 0
        var frameIndex: UInt32 = 0
        var bytes = header.count
        while offset < samples.count {
            let count = min(AudioFile.samplesPerFrame, samples.count - offset)
            let chunk = Array(samples[offset..<(offset + count)])
            let frame = try AudioFile.frame(
                index: frameIndex, samples: chunk, recordingID: uuid, noncePrefix: prefix, fileKey: fileKey,
                format: format)
            try handle.write(contentsOf: frame)
            bytes += frame.count
            try AudioFile.synchronize(handle, frameNumber: Int(frameIndex) + 1)
            let storedFrames = Int(frameIndex) + 1
            let storedBytes = bytes
            try await write { db in
                try db.execute(
                    sql: "UPDATE recording SET frame_count = ?, byte_count = ? WHERE id = ?",
                    arguments: [storedFrames, storedBytes, id]
                )
            }
            offset += count
            frameIndex += 1
        }
        let finished = "Audio/\(id).haloaudio"
        let destination = try fileURL(finished)
        try handle.close()
        closed = true
        try fileManager.moveItem(at: staging, to: destination)
        try await write { db in
            try db.execute(sql: "UPDATE recording SET relative_path = ? WHERE id = ?", arguments: [finished, id])
        }
        try protect(destination, complete: Self.canApplyClassA, excludeBackup: false)
        try setMode(0o600, at: destination)
        return id
    }

    func readSamplesNow(recordingID: String, journal: DictationJournalDatabase? = nil) async throws -> [Float] {
        try await withRecordingFile(recordingID: recordingID, journal: journal) { url, fileKey, context in
            try AudioFile.readSamples(from: url, fileKey: fileKey, context: context)
        }
    }

    /// Runs `body` with the recording's file, its unwrapped file key, whose bytes are reset afterwards, and the read
    /// context its subject needs (a meeting track's 16-bit frames, add-meeting-capture D6).
    private func withRecordingFile<T>(
        recordingID: String, journal: DictationJournalDatabase? = nil,
        _ body: (URL, SymmetricKey, AudioFile.ReadContext) throws -> T
    ) async throws -> T {
        guard let audioKey else { throw StoreError.notOpen }
        @Sendable func lookup(_ db: Database) throws -> (path: String, wrapped: Data, subject: String)? {
            guard
                let fetched = try Row.fetchOne(
                    db, sql: "SELECT relative_path, wrapped_file_key, subject_kind FROM recording WHERE id = ?",
                    arguments: [recordingID])
            else { return nil }
            let path: String = fetched["relative_path"]
            let wrapped: Data = fetched["wrapped_file_key"]
            return (path, wrapped, fetched["subject_kind"])
        }
        let row: (path: String, wrapped: Data, subject: String)?
        if let journal { row = try await journal.read(lookup) } else { row = try await read(lookup) }
        guard let row else { throw StoreError.invalidAudio }
        var path = row.path
        if journal == nil, row.subject == SubjectKind.dictation.rawValue,
            path == "PendingDictationAudio/\(recordingID).haloaudio", !recordingFileExists(path)
        {
            // The published row can outlive the durable rename before its path update commits.
            path = "Audio/\(recordingID).haloaudio"
        }
        var fileKey = try Self.unwrap(row.wrapped, audioKey: audioKey)
        defer { fileKey.resetBytes(in: 0..<fileKey.count) }
        return try body(
            try fileURL(path), SymmetricKey(data: fileKey),
            row.subject == SubjectKind.meeting.rawValue ? .meeting : .dictation)
    }

    private func thinNow(at instant: Date, capBytes: Int?) async throws -> StorageReport {
        let cap = capBytes ?? HistoryThinning.defaultCap
        let outcome = try await write { db in
            let outcome = try HistoryThinning.apply(db, at: StoreTime.string(from: instant), capBytes: cap)
            try NoteGraph.dropStaleEvidence(db, noteID: nil)
            return outcome
        }
        let overCap = outcome.report.overCap ? "1" : "0"
        let line = "thin dropped=\(outcome.dropped) pinned=\(outcome.pinnedVersions) overCap=\(overCap)"
        HaloLog.store.notice("\(line, privacy: .public)")
        return outcome.report
    }

    /// The sweep deletes expired dictations with their audio and purges due trashed notes, meetings, chats and
    /// dictations. It also erases expired audio for transcribed dictations and `done` meetings, including meetings
    /// in Trash, without deleting their text. Restore returns only the audio that has not expired. A dictation in
    /// Trash is erased when its own window ends or 30 days after it was trashed (add-trash-everywhere D4). A
    /// dictation recording now, a journaling meeting and their journals are never touched; a stale `recording`
    /// dictation row expires like any other (#176). Conversations go through the same steps under their own two
    /// limits (`sweepHeard`, add-always-on D9); returns what those erased.
    @discardableResult
    func retainNow(at instant: Date, reconciled: Bool = false) async throws -> HeardRetention {
        guard pool != nil else { throw StoreError.notOpen }
        if !reconciled { try await reconcileDictationJournals(includeStale: true) }
        let stamp = StoreTime.string(from: instant)
        let cutoff = instant.addingTimeInterval(-StoreTime.retentionSeconds)
        let trashCutoff = StoreTime.string(from: cutoff)
        let (purgesGraphSources, expiredIdentities) = try await read { db in
            let expired = try GraphIdentityJournal.expired(db, cutoff: cutoff)
            let sourcesDue =
                try Bool.fetchOne(
                    db,
                    sql: """
                        SELECT EXISTS(SELECT 1 FROM note WHERE trashed_at <= ?)
                            OR EXISTS(SELECT 1 FROM meeting WHERE trashed_at <= ?)
                        """,
                    arguments: [trashCutoff, trashCutoff]) == true
            return (sourcesDue, expired)
        }
        if purgesGraphSources || !expiredIdentities.isEmpty {
            return try await withGraphPresentationWithdrawal {
                try await self.sweepRetention(
                    stamp: stamp, trashCutoff: trashCutoff, expiredIdentities: expiredIdentities)
            }
        } else {
            return try await sweepRetention(
                stamp: stamp, trashCutoff: trashCutoff, expiredIdentities: expiredIdentities)
        }
    }

    private func sweepRetention(stamp: String, trashCutoff: String, expiredIdentities: [GraphOwnerIdentity])
        async throws -> HeardRetention
    {
        let live = liveJournalIDs
        let notLive = Self.notLive("id", live)
        let handlers = derivedHandlers
        let includesAsk = includesAsk
        // A track with no frame count is a journal not yet finished or salvaged (a finish whose commit failed);
        // the next open salvages it and queues the final pass again, so its audio waits until then.
        let meetingAudio = """
            FROM recording
            WHERE subject_kind = 'meeting' AND audio_expires_at IS NOT NULL AND audio_expires_at <= ?
              AND frame_count > 0 AND subject_id IN (\(Self.sweepableMeetingsSQL))
            """
        let expiredMeetings = "SELECT id FROM meeting WHERE trashed_at IS NOT NULL AND trashed_at <= ?"
        try await invalidateMeetingPlayback(
            sql: "\(expiredMeetings) UNION SELECT subject_id \(meetingAudio)", arguments: [trashCutoff, stamp, stamp])
        try await invalidateMeetingPlayback(sql: Self.heardDueSQL, arguments: [stamp, stamp])
        let (paths, askPaths, deleted, shredded, expired, heard) = try await write {
            db -> ([String], [String], Int, Int, Set<String>, HeardRetention) in
            _ = try GraphIdentityJournal.purgeTrash(db, expired: expiredIdentities)
            // Own window, or 30 days in Trash (add-trash-everywhere D4). A live journal stays; a stale `recording`
            // row still expires with its window (#176).
            let dictationIDs = try String.fetchAll(
                db,
                sql: """
                    SELECT id FROM dictation
                    WHERE \(notLive)
                      AND (
                        expires_at <= ?
                        OR (trashed_at IS NOT NULL AND trashed_at <= ?)
                      )
                    """,
                arguments: StatementArguments(live) + [stamp, trashCutoff])
            let expired = try String.fetchSet(
                db, sql: "SELECT id FROM dictation WHERE \(notLive) AND expires_at <= ? AND trashed_at IS NULL",
                arguments: StatementArguments(live) + [stamp])
            var paths: [String] = []
            if !dictationIDs.isEmpty {
                paths += try Self.deleteDictationRows(db, ids: dictationIDs)
            }
            let dictationAudio = try String.fetchAll(
                db,
                sql: """
                    SELECT relative_path FROM recording
                    WHERE subject_kind = 'dictation' AND audio_expires_at IS NOT NULL AND audio_expires_at <= ?
                      AND subject_id IN (SELECT id FROM dictation WHERE state = 'done')
                    """,
                arguments: [stamp]
            )
            try db.execute(
                sql: """
                    DELETE FROM recording
                    WHERE subject_kind = 'dictation' AND audio_expires_at IS NOT NULL AND audio_expires_at <= ?
                      AND subject_id IN (SELECT id FROM dictation WHERE state = 'done')
                    """,
                arguments: [stamp]
            )
            paths += dictationAudio
            let trashedMeetings = try String.fetchAll(
                db,
                sql: expiredMeetings, arguments: [trashCutoff]
            )
            for meetingID in trashedMeetings {
                try MeetingJournal.purge(db, meetingID: meetingID, handlers: handlers)
            }
            paths += try String.fetchAll(db, sql: "SELECT relative_path \(meetingAudio)", arguments: [stamp, stamp])
            try db.execute(sql: "DELETE \(meetingAudio)", arguments: [stamp, stamp])
            let heard = try Self.sweepHeard(db, at: stamp, handlers: handlers)
            let trashedNotes = try String.fetchAll(
                db,
                sql: "SELECT id FROM note WHERE trashed_at IS NOT NULL AND trashed_at <= ?",
                arguments: [trashCutoff]
            )
            try ChangeJournal.purgeNotes(db, noteIDs: trashedNotes, handlers: handlers)
            var askPaths: [String] = []
            if includesAsk {
                askPaths = try AskStore.purge(
                    db,
                    conversationIDs: try String.fetchAll(
                        db, sql: "SELECT id FROM ask_conversation WHERE trashed_at IS NOT NULL AND trashed_at <= ?",
                        arguments: [trashCutoff]))
            }
            try ChangeJournal.expireDeletedNames(db, cutoff: trashCutoff)
            _ = try PersonalizationTrash.purgeAll(db, cutoff: trashCutoff)
            return (paths, askPaths, dictationIDs.count, dictationAudio.count, expired, heard)
        }
        expiredDictations.formUnion(expired)
        // The chats are erased. If a step below fails, the next retention sweeps their files.
        if !askPaths.isEmpty { askDeleteCleanupPending = true }
        try await requireFullTruncate()
        await deferringCleanup("meetings") { try await finishMeetingPurgesAfterTruncate() }
        for path in paths {
            await deferringCleanup("audio") { try removeRelative(path) }
        }
        if let journal = dictationJournalDatabase {
            await deferringCleanup("recordings") { try await sweepRecordingFiles(journal: journal) }
        }
        await deferringCleanup("attachments") { try await sweepAttachmentFiles() }
        await deferringCleanup("chats") { try removePurgedAskAttachments(askPaths) }
        if askDeleteCleanupPending {
            await deferringCleanup("chats") { try await sweepAttachments() }
        }
        HaloLog.store.notice("retention dictations=\(deleted, privacy: .public) audio=\(shredded, privacy: .public)")
        if heard != HeardRetention() { HaloLog.store.notice("\(heard.logLine, privacy: .public)") }
        return heard
    }

    /// Runs a file cleanup that follows a committed erase. The rows and the wrapped keys are gone, so a file that
    /// cannot be removed is unreadable: it is logged, the next open or retention tries again, and it never keeps the
    /// owner out of the library.
    /// Returns whether it ran to its end.
    @discardableResult
    func deferringCleanup(_ step: String, _ body: () async throws -> Void) async -> Bool {
        do {
            try await body()
            return true
        } catch {
            HaloLog.store.error("cleanup deferred step=\(step, privacy: .public)")
            return false
        }
    }

    private func openNow() async throws {
        guard let keys else { throw StoreError.notOpen }
        try createDirectories()
        let databaseExists = fileManager.fileExists(atPath: databaseURL.path)
        let recoveryExists = fileManager.fileExists(atPath: recoveryURL.path)
        if databaseExists, try headerIsPlaintext() { throw StoreError.plaintextDatabase }
        let (storedDatabase, storedAudio) = try await keys.libraryKeys()
        if databaseExists, storedDatabase == nil || storedAudio == nil { throw StoreError.recoveryRequired }
        if !databaseExists, try recoveryExists || hasDictationJournal() { throw StoreError.recoveryRequired }

        let keyDB: Data
        let keyAudio: Data
        var sealRecovery = false
        if let storedDatabase, let storedAudio {
            keyDB = storedDatabase
            keyAudio = storedAudio
            sealRecovery = !databaseExists
        } else {
            keyDB = try randomBytes(32)
            keyAudio = try randomBytes(32)
            try await keys.saveDatabaseKey(keyDB)
            try await keys.saveAudioKey(keyAudio)
            sealRecovery = true
        }
        try await openWithKeys(
            database: keyDB, audio: keyAudio, databaseExists: databaseExists,
            sealRecoveryWith: sealRecovery ? keys : nil)
    }

    private func existingDictationJournal(databaseKey: Data, audioKey: Data) throws -> DictationJournalDatabase? {
        guard migrationTarget == nil, try hasDictationJournal() else { return nil }
        guard includesAsk, let lease = relocationWriterLease else { throw StoreError.invalidJournal }
        return try DictationJournalDatabase(
            root: root, databaseKey: databaseKey, lease: lease, allowCreate: false, verifyingAudioKey: audioKey)
    }

    private func openWithKeys(
        database keyDB: Data, audio keyAudio: Data, databaseExists: Bool,
        sealRecoveryWith keys: (any KeyStore)? = nil, restoredJournal: DictationJournalDatabase? = nil
    ) async throws {
        let existingJournal = try restoredJournal ?? existingDictationJournal(databaseKey: keyDB, audioKey: keyAudio)
        databaseKey = keyDB
        audioKey = keyAudio
        try openPool(key: keyDB, databaseExisted: databaseExists)
        try migrate()
        // Committed admission checks its pinned header before SQLite takes its file locks.
        if self.keys != nil, try headerIsPlaintext() {
            if relocationWriterLease == nil { pool = nil }
            throw StoreError.plaintextDatabase
        }
        if migrationTarget != nil { return }
        if pool != nil { try await writeWithoutStep { [removedText] db in try removedText.watch(db) } }
        try await write { db in
            try NoteTitles.fillMissingKeys(db)
        }
        try applyDirectoryFlags()
        try setMode(0o700, at: root)
        try setMode(0o600, at: databaseURL)
        try emptyDirectory(exportsURL)
        let pendingPurge = try await read { db in
            try Bool.fetchOne(db, sql: "SELECT EXISTS(SELECT 1 FROM meeting_purge_pending)") == true
        }
        if pendingPurge {
            await deferringCleanup("log") {
                try await requireFullTruncate()
                try await finishMeetingPurgesAfterTruncate()
            }
        }
        if let keys {
            var secret = try RecoverySecret.random()
            defer { secret.resetBytes(in: 0..<secret.count) }
            let envelope = try RecoverySecret.seal(databaseKey: keyDB, audioKey: keyAudio, secret: secret)
            try writePrivate(envelope, to: recoveryURL)
            try await keys.saveRecoverySecret(secret)
            HaloLog.store.notice("recovery sealed")
        }
        let journal: DictationJournalDatabase?
        if let existingJournal {
            try await replayDictationJournal(existingJournal, requiresAudio: restoredJournal != nil)
            journal = existingJournal
        } else {
            if includesAsk {
                let pending = try await read { db in
                    try Bool.fetchOne(db, sql: "SELECT EXISTS(SELECT 1 FROM dictation_publication)") == true
                }
                guard !pending else { throw StoreError.invalidJournal }
            }
            #if DEBUG
                let createJournal = createsDictationJournal || independentJournalFixture
            #else
                let createJournal = createsDictationJournal
            #endif
            if createJournal {
                try preparePendingAudio()
                journal = try createDictationJournal(databaseKey: keyDB)
            } else {
                journal = nil
            }
        }
        try await repairRecordingPaths()
        await retryVaultRecoveryRetirement()
        registerJournalHandler()
        try await redoHeardZerosNow()
        lastRecoveryCounts = try await recoverDictationsNow()
        let recovery = "history recovered count=\(lastRecoveryCounts.recovered) empty=\(lastRecoveryCounts.empty)"
        HaloLog.store.notice("\(recovery, privacy: .public)")
        let meetingRecoveryBatch = try await recoverMeetingsNow()
        try await retainNow(at: Date())
        _ = try await thinNow(at: Date(), capBytes: nil)
        try await requireFullTruncate()
        // Unlink only after the truncate. A committed delete whose checkpoint did not finish
        // can still hold a wrapped file key in a freed page or the WAL.
        await deferringCleanup("recordings") { try await sweepRecordingFiles(journal: journal) }
        await deferringCleanup("attachments") { try await sweepAttachmentFiles() }
        if includesAsk { await deferringCleanup("chats") { try await sweepAttachments() } }
        let version = try await read { db in
            try String.fetchOne(db, sql: "PRAGMA cipher_version") ?? ""
        }
        let cipher = version.hasPrefix("4.20.0") ? "4.20.0" : version
        let perConnection = try await read { db -> Int in
            let cache = try Int.fetchOne(db, sql: "PRAGMA cache_size") ?? 0
            guard cache == -Self.cacheKiBPerConnection else { throw StoreError.cipherMismatch }
            return -cache
        }
        let connections = Self.readerCount + 1
        let shown = Self.publicRoot(root)
        let line = Self.openLogLine(
            cipher: cipher, perConnectionKiB: perConnection, connections: connections, root: shown)
        openedLog = line
        HaloLog.store.notice("\(line, privacy: .public)")
        let vault = Self.fileVaultState()
        HaloLog.store.notice("filevault=\(vault, privacy: .public)")
        dictationJournalDatabase = journal
        lastMeetingRecoveryBatch = meetingRecoveryBatch
        HaloLog.store.notice("meeting recovered count=\(self.lastMeetingRecoveryCount, privacy: .public)")
    }

    private func createDictationJournal(databaseKey: Data) throws -> DictationJournalDatabase {
        let bootstrap = exportsURL.appending(path: "journal-bootstrap-\(UUID())", directoryHint: .isDirectory)
        guard mkdir(bootstrap.path, 0o700) == 0 else { throw StoreError.fileSystem }
        defer { try? fileManager.removeItem(at: bootstrap) }
        try DictationJournalDatabase(root: bootstrap, databaseKey: databaseKey, lease: relocationWriterLease).close()
        let filename = DictationJournalDatabase.filename
        let staged = bootstrap.appending(path: filename)
        let destination = root.appending(path: filename)
        #if DEBUG
            try beforeDictationJournalPublish?(staged)
        #endif
        guard renamex_np(staged.path, destination.path, UInt32(RENAME_EXCL)) == 0 else { throw StoreError.fileSystem }
        for directory in [root, bootstrap] {
            let fd = Darwin.open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard fd >= 0 else { throw StoreError.fileSystem }
            defer { _ = Darwin.close(fd) }
            guard fsync(fd) == 0 else { throw StoreError.fileSystem }
        }
        return try DictationJournalDatabase(
            root: root, databaseKey: databaseKey, lease: relocationWriterLease, allowCreate: false)
    }

    private func openPool(key: Data, databaseExisted: Bool) throws {
        var configuration = Configuration()
        configuration.maximumReaderCount = Self.readerCount
        configuration.busyMode = .immediateError
        if let lease = relocationWriterLease {
            configuration.prepareDatabase { [weak lease] db in
                // A retained pool can otherwise create a new snapshot after close.
                guard let lease else { throw StoreError.notOpen }
                try lease.retainThroughClose(of: db.sqliteConnection)
                try Self.prepare(db, key: key)
            }
        } else {
            configuration.prepareDatabase { db in
                try Self.prepare(db, key: key)
            }
        }
        do {
            pool = try DatabasePool(path: databaseURL.path, configuration: configuration)
        } catch let error as StoreError {
            pool = nil
            throw error
        } catch let error as DatabaseError {
            pool = nil
            if databaseExisted, Self.isNotADatabase(error) { throw StoreError.wrongKey }
            throw StoreError.fileSystem
        } catch {
            pool = nil
            throw StoreError.fileSystem
        }
    }

    static func prepareCipher(_ db: Database, key: Data) throws {
        try db.useRawKey(key)
        let version = try String.fetchOne(db, sql: "PRAGMA cipher_version") ?? ""
        let provider = try String.fetchOne(db, sql: "PRAGMA cipher_provider") ?? ""
        let hmac = try String.fetchOne(db, sql: "PRAGMA cipher_hmac_algorithm") ?? ""
        guard version.hasPrefix("4.20.0"), provider == "commoncrypto", hmac == "HMAC_SHA256" else {
            throw StoreError.cipherMismatch
        }
    }

    private static func prepare(_ db: Database, key: Data) throws {
        try prepareCipher(db, key: key)
        try db.execute(sql: "PRAGMA secure_delete = ON")
        try db.execute(sql: "PRAGMA temp_store = MEMORY")
        try db.execute(sql: "PRAGMA cache_size = -\(cacheKiBPerConnection)")
        try db.execute(sql: "PRAGMA mmap_size = 0")
        // A durable commit (synchronous FULL) and every checkpoint flush the drive cache with F_FULLFSYNC.
        try db.execute(sql: "PRAGMA fullfsync = ON")
        try db.execute(sql: "PRAGMA checkpoint_fullfsync = ON")
        let secure = try Int.fetchOne(db, sql: "PRAGMA secure_delete")
        let temp = try Int.fetchOne(db, sql: "PRAGMA temp_store")
        let mmap = try Int64.fetchOne(db, sql: "PRAGMA mmap_size")
        let cache = try Int.fetchOne(db, sql: "PRAGMA cache_size")
        let fullfsync = try Int.fetchOne(db, sql: "PRAGMA fullfsync")
        let checkpointFullfsync = try Int.fetchOne(db, sql: "PRAGMA checkpoint_fullfsync")
        guard secure == 1, temp == 2, mmap == 0, cache == -cacheKiBPerConnection, fullfsync == 1,
            checkpointFullfsync == 1
        else {
            throw StoreError.cipherMismatch
        }
    }

    private func migrate() throws {
        guard let pool else { throw StoreError.notOpen }
        let migrator = try Self.migrationPlan(includesAsk: includesAsk)
        if let migrationTarget {
            try migrator.migrate(pool, upTo: migrationTarget)
        } else {
            try migrator.migrate(pool)
        }
    }

    /// Shared with the release snapshot check so both paths use the same order and verified SQL resources.
    static func migrationPlan(includesAsk: Bool = true) throws -> DatabaseMigrator {
        let v1 = try migrationSQL(name: "v1")
        let v2 = try migrationSQL(name: "v2")
        let v3 = try migrationSQL(name: "v3")
        let v4 = try migrationSQL(name: "v4-library-views")
        let v5 = try migrationSQL(name: "v5-personalization")
        let notes = try migrationSQL(name: Self.notesMigration)
        let dictionaryTrash = try migrationSQL(name: Self.dictionaryTrashMigration)
        let v6 = try migrationSQL(name: "v6-retry-previous")
        let meetings = try migrationSQL(name: Self.meetingMigration)
        let v8 = try migrationSQL(name: "v8-speech-timing")
        let fieldGroups = try migrationSQL(name: "v10-dictation-field-groups")
        let precision = try migrationSQL(name: "v11-dictation-start-precision")
        let publication = try migrationSQL(name: "v28-dictation-publication")
        let calendarGraphGrant = try migrationSQL(name: "v30-calendar-graph-grant")
        let graphMeetingRoots = try migrationSQL(name: "v31-graph-meeting-roots")
        let graphLayout = try migrationSQL(name: "v32-graph-layout")
        let graphSources = try migrationSQL(name: "v33-graph-sources")
        let meetingCalendarProof = try migrationSQL(name: "v35-meeting-calendar-proof")
        let graphInboxSeed = try migrationSQL(name: "v36-graph-inbox-seed")
        let graphNameReview = try migrationSQL(name: "v37-graph-name-review")
        let meetingSummaries = try migrationSQL(name: "v39-meeting-summaries")
        let semanticIndex = try migrationSQL(name: "v41-semantic-index")
        let learnedSources = try migrationSQL(name: "v43-learned-sources")
        let agentMemory = try migrationSQL(name: "v44-agent-memory")
        let meetingSpeakers = try migrationSQL(name: "v46-meeting-speakers")
        let askSteps = try migrationSQL(name: "v47-ask-steps")
        let alwaysOn = try migrationSQL(name: "v48-always-on")
        let connectedServers = try migrationSQL(name: "v49-mcp-servers")
        let writingSigns = try migrationSQL(name: "v53-writing-signs")
        let graphNamedViews = try migrationSQL(name: "v34-graph-named-views")
        let aliasHistory = try migrationSQL(name: "v29-graph-alias")
        let graphMeetingWork = try migrationSQL(name: "v27-graph-meeting-work")
        let graphNoteWork = try migrationSQL(name: "v26-graph-note-work")
        let askRetrievalLineage = try migrationSQL(name: "v25-ask-retrieval-lineage")
        let retrievalProjection = try migrationSQL(name: "v24-retrieval-projection")
        let graph = try migrationSQL(name: "v23-knowledge-graph")
        let noteRevisions = try migrationSQL(name: "v22-note-retrieval-revisions")
        let meetingRevisions = try migrationSQL(name: "v21-meeting-retrieval-revisions")
        let retrieval = try migrationSQL(name: "v20-context-retrieval")
        let askMeetingWrites = try migrationSQL(name: "v19-ask-meeting-citation-writes")
        let askMeetingLineage = try migrationSQL(name: "v18-ask-meeting-lineage")
        let askMeetingSources = try migrationSQL(name: "v17-ask-meeting-sources")
        let redaction = try migrationSQL(name: "v16-meeting-redaction")
        let purge = try migrationSQL(name: "v15-meeting-purge")
        let blocks = try migrationSQL(name: "v14-meeting-notes")
        let vault = try migrationSQL(name: "v13-notes-vault")
        let trash = try migrationSQL(name: Self.trashMigration)
        let summariesDigest = SHA256.hash(data: Data(meetingSummaries.utf8)).map { String(format: "%02x", $0) }.joined()
        let semanticIndexDigest = SHA256.hash(data: Data(semanticIndex.utf8)).map { String(format: "%02x", $0) }
            .joined()
        let publicationDigest = SHA256.hash(data: Data(publication.utf8)).map { String(format: "%02x", $0) }.joined()
        let calendarGraphGrantDigest = SHA256.hash(data: Data(calendarGraphGrant.utf8))
            .map { String(format: "%02x", $0) }.joined()
        let aliasHistoryDigest = SHA256.hash(data: Data(aliasHistory.utf8)).map { String(format: "%02x", $0) }.joined()
        let v1Digest = SHA256.hash(data: Data(v1.utf8)).map { String(format: "%02x", $0) }.joined()
        let v2Digest = SHA256.hash(data: Data(v2.utf8)).map { String(format: "%02x", $0) }.joined()
        let v3Digest = SHA256.hash(data: Data(v3.utf8)).map { String(format: "%02x", $0) }.joined()
        let v4Digest = SHA256.hash(data: Data(v4.utf8)).map { String(format: "%02x", $0) }.joined()
        let v5Digest = SHA256.hash(data: Data(v5.utf8)).map { String(format: "%02x", $0) }.joined()
        let notesDigest = SHA256.hash(data: Data(notes.utf8)).map { String(format: "%02x", $0) }.joined()
        let dictionaryTrashDigest = SHA256.hash(data: Data(dictionaryTrash.utf8)).map { String(format: "%02x", $0) }
            .joined()
        let v6Digest = SHA256.hash(data: Data(v6.utf8)).map { String(format: "%02x", $0) }.joined()
        let meetingDigest = SHA256.hash(data: Data(meetings.utf8)).map { String(format: "%02x", $0) }.joined()
        let v8Digest = SHA256.hash(data: Data(v8.utf8)).map { String(format: "%02x", $0) }.joined()
        let fieldGroupsDigest = SHA256.hash(data: Data(fieldGroups.utf8)).map { String(format: "%02x", $0) }.joined()
        let precisionDigest = SHA256.hash(data: Data(precision.utf8)).map { String(format: "%02x", $0) }.joined()
        let askRetrievalDigest = SHA256.hash(data: Data(askRetrievalLineage.utf8))
            .map { String(format: "%02x", $0) }.joined()
        let projectionDigest = SHA256.hash(data: Data(retrievalProjection.utf8))
            .map { String(format: "%02x", $0) }.joined()
        let graphDigest = SHA256.hash(data: Data(graph.utf8)).map { String(format: "%02x", $0) }.joined()
        let noteRevisionsDigest = SHA256.hash(data: Data(noteRevisions.utf8))
            .map { String(format: "%02x", $0) }.joined()
        let meetingRevisionsDigest = SHA256.hash(data: Data(meetingRevisions.utf8))
            .map { String(format: "%02x", $0) }.joined()
        let retrievalDigest = SHA256.hash(data: Data(retrieval.utf8)).map { String(format: "%02x", $0) }.joined()
        let meetingWritesDigest = SHA256.hash(data: Data(askMeetingWrites.utf8)).map { String(format: "%02x", $0) }
            .joined()
        let lineageDigest = SHA256.hash(data: Data(askMeetingLineage.utf8)).map { String(format: "%02x", $0) }.joined()
        let askSourcesDigest = SHA256.hash(data: Data(askMeetingSources.utf8)).map { String(format: "%02x", $0) }
            .joined()
        let redactionDigest = SHA256.hash(data: Data(redaction.utf8)).map { String(format: "%02x", $0) }.joined()
        let purgeDigest = SHA256.hash(data: Data(purge.utf8)).map { String(format: "%02x", $0) }.joined()
        let blockDigest = SHA256.hash(data: Data(blocks.utf8)).map { String(format: "%02x", $0) }.joined()
        let vaultDigest = SHA256.hash(data: Data(vault.utf8)).map { String(format: "%02x", $0) }.joined()
        let trashDigest = SHA256.hash(data: Data(trash.utf8)).map { String(format: "%02x", $0) }.joined()
        guard
            summariesDigest == "41bd8862039e6fae7735aceffdb66f398efb1be3f8a8538f89b7b67791901c4e",
            semanticIndexDigest == "f1f8e7cf1ec60937471520889949e2e05b76256bd7c4a246e90f9a3a8ac82963",
            publicationDigest == "bd22eaa25fb442fabfa37be9d3ee4dba81bb0f71135b429c2c154efa3bd94ead",
            calendarGraphGrantDigest == "6866f0d335d6d80de8461b9869aac2b74fdd46f1aba6621340fb13e35475c332",
            aliasHistoryDigest == "9e8e84d97cae11dd3424044bf6ccdb8e8d5582ce0bbe4aa87a1ca9fe043a63f8",
            v1Digest == Self.migrationV1Digest, v2Digest == Self.migrationV2Digest,
            v3Digest == Self.migrationV3Digest, v4Digest == Self.migrationV4Digest,
            v5Digest == Self.migrationV5Digest, v6Digest == Self.migrationV6Digest,
            meetingDigest == Self.migrationMeetingDigest,
            notesDigest == Self.migrationNotesDigest,
            v8Digest == Self.migrationV8Digest,
            dictionaryTrashDigest == Self.migrationDictionaryTrashDigest,
            fieldGroupsDigest == Self.fieldGroupsDigest, precisionDigest == Self.dictationPrecisionDigest,
            askRetrievalDigest == "dd616e5367f63cb651b27184c1aec481634990d23148c939b789db6fcda5bcca",
            projectionDigest == "fe6e38d63808caeb73649fa982c90a0c61a123b3c7d3195ff88eb98a7b448c7b",
            graphDigest == "41d111508957d74e884b2205ce670eb2b561c2dc2a352d6c5825724c8652e1a1",
            noteRevisionsDigest == "9f18514c2cad3f7618b4136638e73b83236b1d367e24022f303b8b8d94625ef6",
            meetingRevisionsDigest == "d488d561ed28b7c8012fc1a6599782d09a53f37d3a4dfb9e9f6f7905d8a83961",
            retrievalDigest == "07ba3a86ec318bd32300dc0b87084ec940d1c4598462e94678d3495d357ff385",
            meetingWritesDigest == "c12d5144a42dd6fa8dee9d51c7a75c4dd0ddeb8edbbcc7f32c31e344a7b4f074",
            lineageDigest == "07cc141ea0e054ebb233598e4992cbe4674cd85ed800800170a8fb6d53f5c2d7",
            askSourcesDigest == "a9661e060adbd52fa953482c910a32f48f6e7dfda37b082554525b5a165e045a",
            redactionDigest == "fbbaaadc3b234243d8d626e4dfbfb8688d8776fc1c2a78dd96e051fe2588f915",
            purgeDigest == "6c9f8105a19900d5b570969f7fa9bc5be7bc95ee08d71fbe6802eb3186967a93",
            blockDigest == "6fa60db6d30cf223900536eabf338334cb966844b8ee99253bfd630be2a4c8b2",
            trashDigest == Self.migrationTrashDigest, vaultDigest == Self.migrationVaultDigest
        else {
            throw StoreError.cipherMismatch
        }
        var migrator = DatabaseMigrator()
        migrator.registerMigration("v1") { db in
            try db.execute(sql: v1)
        }
        migrator.registerMigration("v2") { db in
            try db.execute(sql: v2)
            try SectionManifest.backfill(db)
        }
        migrator.registerMigration("v3") { db in
            try db.execute(sql: v3)
        }
        migrator.registerMigration("v4-library-views") { db in
            try db.execute(sql: v4)
        }
        migrator.registerMigration("v5-personalization") { db in
            try db.execute(sql: v5)
        }
        migrator.registerMigration("v6-retry-previous") { db in
            try db.execute(sql: v6)
        }
        if includesAsk {
            let ask = try migrationSQL(name: "v6-ask")
            let askDigest = SHA256.hash(data: Data(ask.utf8)).map { String(format: "%02x", $0) }.joined()
            guard askDigest == Self.migrationV6AskDigest else { throw StoreError.cipherMismatch }
            migrator.registerMigration("v6-ask") { db in
                try db.execute(sql: ask)
            }
        }
        // Registration order: v6-retry-previous, v6-ask, v6-meeting-capture, v7-notes-editor,
        // v8-speech-timing, v9-dictionary-snippet-trash, then v10-dictation-field-groups
        // and v11-dictation-start-precision, then v12-trash, v13-notes-vault, v14-meeting-notes, v15-meeting-purge
        // and v16-meeting-redaction, then v17-ask-meeting-sources and v18-ask-meeting-lineage for stores with Ask.
        // The meeting migration touches the meeting and recording tables only, disjoint from v6-retry-previous
        // (dictation) and the Ask tables, so either order is the same schema, and GRDB runs a migration registered
        // before one already applied (a Debug library that took v6-meeting-capture before v6-ask existed gains v6-ask
        // at its next open).
        migrator.registerMigration(Self.meetingMigration, merging: Self.meetingMigrationFormerNames) { db, applied in
            guard applied.isDisjoint(with: Self.meetingMigrationFormerNames) else { return }
            try db.execute(sql: meetings)
        }
        migrator.registerMigration(Self.notesMigration, merging: Self.notesMigrationFormerNames) { db, applied in
            guard !applied.isDisjoint(with: Self.notesMigrationFormerNames) else {
                try db.execute(sql: notes)
                return
            }
            // A former receipt skips the SQL only when the editor schema it left is exactly the pinned one, constraints,
            // indexes and FTS triggers included; anything else must not authorize skipping the migration.
            let definitions = try String.fetchAll(
                db,
                sql: """
                    SELECT sql FROM sqlite_schema
                    WHERE tbl_name IN ('note', 'note_alias', 'note_property', 'property_type',
                                       'graph_node', 'edge', 'edge_evidence', 'attachment')
                      AND sql IS NOT NULL
                    ORDER BY name
                    """)
            let digest = SHA256.hash(data: Data(definitions.joined(separator: "\u{0}").utf8))
                .map { String(format: "%02x", $0) }.joined()
            guard digest == Self.notesFormerSchemaDigest else { throw StoreError.cipherMismatch }
        }
        // Runs only once per library, so a library migrated under an earlier name of this migration
        // reopens after the lead renumbers it (SQLite has no ADD COLUMN IF NOT EXISTS).
        migrator.registerMigration("v8-speech-timing") { db in
            if try !db.columns(in: "dictation").contains(where: { $0.name == "speech_ms" }) {
                try db.execute(sql: v8)
            }
        }
        migrator.registerMigration(Self.dictionaryTrashMigration) { db in
            try db.execute(sql: dictionaryTrash)
        }
        migrator.registerMigration("v10-dictation-field-groups") { db in
            try db.execute(sql: fieldGroups)
        }
        migrator.registerMigration("v11-dictation-start-precision") { db in
            try db.execute(sql: precision)
        }
        // After v11-dictation-start-precision. A former v6-trash receipt skips the SQL only when its schema matches.
        migrator.registerMigration(Self.trashMigration, merging: Self.trashMigrationFormerNames) { db, applied in
            guard !applied.isDisjoint(with: Self.trashMigrationFormerNames) else {
                try db.execute(sql: trash)
                return
            }
            // A v6-trash receipt skips the SQL only when the column, index and trigger it left are exactly the
            // pinned ones; anything else must not authorize skipping the migration.
            let column = try Row.fetchAll(db, sql: "PRAGMA table_info(dictation)")
                .contains { $0["name"] as String? == "trashed_at" && $0["type"] as String? == "TEXT" }
            let definitions = try String.fetchAll(
                db,
                sql: """
                    SELECT sql FROM sqlite_schema
                    WHERE name IN ('dictation_trashed_at', 'dictation_journal_ad') AND sql IS NOT NULL
                    ORDER BY name
                    """)
            let digest = SHA256.hash(data: Data(definitions.joined(separator: "\u{0}").utf8))
                .map { String(format: "%02x", $0) }.joined()
            guard column, digest == Self.trashFormerSchemaDigest else { throw StoreError.cipherMismatch }
        }
        migrator.registerMigration("v13-notes-vault") { db in
            try db.execute(sql: vault)
        }
        migrator.registerMigration("v14-meeting-notes") { db in
            try db.execute(sql: blocks)
        }
        migrator.registerMigration("v15-meeting-purge") { db in
            try db.execute(sql: purge)
        }
        migrator.registerMigration("v16-meeting-redaction") { db in
            try db.execute(sql: redaction)
        }
        if includesAsk {
            migrator.registerMigration("v17-ask-meeting-sources") { db in
                try db.execute(sql: askMeetingSources)
            }
            migrator.registerMigration("v18-ask-meeting-lineage") { db in
                try db.execute(sql: askMeetingLineage)
            }
            migrator.registerMigration("v19-ask-meeting-citation-writes") { db in
                try db.execute(sql: askMeetingWrites)
            }
            migrator.registerMigration("v20-context-retrieval") { db in
                try db.execute(sql: retrieval)
            }
            migrator.registerMigration("v21-meeting-retrieval-revisions") { db in
                try db.execute(sql: meetingRevisions)
            }
            migrator.registerMigration("v22-note-retrieval-revisions") { db in
                try db.execute(sql: noteRevisions)
            }
            migrator.registerMigration("v23-knowledge-graph") { db in
                try db.execute(sql: graph)
            }
            migrator.registerMigration("v24-retrieval-projection") { db in
                try db.execute(sql: retrievalProjection)
            }
            migrator.registerMigration("v25-ask-retrieval-lineage") { db in
                try db.execute(sql: askRetrievalLineage)
            }
            migrator.registerMigration("v26-graph-note-work") { db in
                try db.execute(sql: graphNoteWork)
            }
            migrator.registerMigration("v27-graph-meeting-work") { db in
                try db.execute(sql: graphMeetingWork)
            }
            migrator.registerMigration("v28-dictation-publication") { db in
                try db.execute(sql: publication)
            }
            migrator.registerMigration("v29-graph-alias") { db in
                try db.execute(sql: aliasHistory)
            }
            migrator.registerMigration("v30-calendar-graph-grant") { db in
                try db.execute(sql: calendarGraphGrant)
            }
            migrator.registerMigration("v31-graph-meeting-roots") { db in
                try db.execute(sql: graphMeetingRoots)
            }
            migrator.registerMigration("v32-graph-layout") { db in
                try db.execute(sql: graphLayout)
            }
            migrator.registerMigration("v33-graph-sources") { db in
                try db.execute(sql: graphSources)
            }
            migrator.registerMigration("v34-graph-named-views") { db in
                try db.execute(sql: graphNamedViews)
            }
            migrator.registerMigration("v35-meeting-calendar-proof") { db in
                try db.execute(sql: meetingCalendarProof)
            }
            migrator.registerMigration("v36-graph-inbox-seed") { db in
                try db.execute(sql: graphInboxSeed)
            }
            migrator.registerMigration("v37-graph-name-review") { db in
                try db.execute(sql: graphNameReview)
            }
            migrator.registerMigration("v39-meeting-summaries") { db in
                try db.execute(sql: meetingSummaries)
            }
            migrator.registerMigration("v41-semantic-index") { db in
                try db.execute(sql: semanticIndex)
            }
            migrator.registerMigration("v43-learned-sources") { db in
                try db.execute(sql: learnedSources)
            }
            migrator.registerMigration("v44-agent-memory") { db in
                try db.execute(sql: agentMemory)
            }
            migrator.registerMigration("v46-meeting-speakers") { db in
                try db.execute(sql: meetingSpeakers)
            }
            migrator.registerMigration("v47-ask-steps") { db in
                try db.execute(sql: askSteps)
            }
            migrator.registerMigration("v48-always-on") { db in
                try db.execute(sql: alwaysOn)
            }
            migrator.registerMigration("v49-mcp-servers") { db in
                try db.execute(sql: connectedServers)
            }
            migrator.registerMigration("v53-writing-signs") { db in
                try db.execute(sql: writingSigns)
            }
        }
        return migrator
    }

    static func migrationSQL(name: String) throws -> String {
        guard
            let url = Bundle.module.url(forResource: name, withExtension: "sql", subdirectory: "Migrations")
                ?? Bundle.module.url(forResource: name, withExtension: "sql")
        else { throw StoreError.fileSystem }
        return try String(contentsOf: url, encoding: .utf8)
    }

    @discardableResult func shred<Result: Sendable>(
        pathsSQL: String, arguments: StatementArguments,
        onCommit: (@MainActor @Sendable (Result) -> Void)? = nil,
        delete: @escaping @Sendable (Database) throws -> Result
    ) async throws -> Result {
        let (paths, result) = try await write { db in
            let paths = try String.fetchAll(db, sql: pathsSQL, arguments: arguments)
            return (paths, try delete(db))
        }
        // The database write has committed. Revoke UI actions without waiting for secure cleanup.
        await onCommit?(result)
        try await requireFullTruncate()
        for path in paths {
            try removeRelative(path)
        }
        return result
    }

    /// The journal and graph handlers have to be registered before retention, so a due trash purge drops versions,
    /// edges, aliases and properties.
    private func registerJournalHandler() {
        if journalHandlerReady { return }
        derivedHandlers.append(JournalDerivedData())
        derivedHandlers.append(GraphDerivedData())
        derivedHandlers.append(MeetingDerivedData())
        if includesAsk { derivedHandlers.append(AskExcerptHandler()) }
        journalHandlerReady = true
    }

    private func truncateCheckpoint() async throws -> (walFrameCount: Int, checkpointedFrameCount: Int) {
        guard let pool else { throw StoreError.notOpen }
        do {
            return try await pool.barrierWriteWithoutTransaction { db in
                try db.checkpoint(.truncate)
            }
        } catch let error as DatabaseError where error.resultCode == .SQLITE_BUSY {
            throw StoreError.checkpointIncomplete
        }
    }

    func requireFullTruncate() async throws {
        let counts = try await truncateCheckpoint()
        guard counts.walFrameCount == 0, counts.checkpointedFrameCount == 0 else {
            throw StoreError.checkpointIncomplete
        }
    }

    /// Runs `wal_checkpoint(TRUNCATE)` and returns both frame counts. Tests read them after a purge.
    func walTruncateCounts() async throws -> (walFrameCount: Int, checkpointedFrameCount: Int) {
        try await exclusive {
            try await self.truncateCheckpoint()
        }
    }

    /// Call under `exclusive`. The same envelope proof that controls recovery is checked in the write transaction.
    func writeNote<T: Sendable>(_ updates: @Sendable (Database) throws -> T) async throws -> T {
        let check = notesRecoveryCheck()
        #if DEBUG
            if let observer = VaultWorkTrace.observer {
                return try await write { db in
                    try VaultWorkTrace.$observer.withValue(observer) {
                        try VaultWorkTrace.measure {
                            try check(db)
                            return try updates(db)
                        }
                    }
                }
            }
        #endif
        return try await write { db in
            try check(db)
            return try updates(db)
        }
    }

    func requireNotesWriteAccess() async throws {
        if requiresNotesRecovery { try await read(notesRecoveryCheck()) }
    }

    /// Preflight a file publication in the same snapshot as its recovery check.
    func readForNotesWrite<T: Sendable>(_ value: @Sendable (Database) throws -> T) async throws -> T {
        let check = notesRecoveryCheck()
        return try await read { db in
            try check(db)
            return try value(db)
        }
    }

    func notesRecoveryCheck() -> @Sendable (Database) throws -> Void {
        guard requiresNotesRecovery else { return { _ in } }
        let envelope = try? availableRecoveryEnvelope()
        let audioKey = audioKey
        return { db in
            guard let envelope, let audioKey,
                try VaultRecoveryConfirmation.verifies(in: db, envelope: envelope, audioKey: audioKey)
            else { throw StoreError.recoveryRequired }
        }
    }

    func write<T: Sendable>(_ updates: @Sendable (Database) throws -> T) async throws -> T {
        guard let pool else { throw StoreError.notOpen }
        let flag = writeFlag
        // Read on this task: GRDB runs the closure on its own queue, where no task-local value is set (D7).
        let step = Self.stepWrite
        return try await pool.write { db in
            flag.withLock { $0 = true }
            defer { flag.withLock { $0 = false } }
            guard let mark = try AskSteps.open(db, step) else { return try updates(db) }
            let value = try updates(db)
            try AskSteps.close(db, mark)
            return value
        }
    }

    /// A write outside `write`'s transaction: `write`'s hook cannot mark its change sets as an Ask step's, so it throws
    /// `invalidChat` while a step is open (lint guard 24 keeps every such write here).
    func writeWithoutStep<T: Sendable>(_ updates: @Sendable (Database) throws -> T) async throws -> T {
        guard let pool else { throw StoreError.notOpen }
        if let step = Self.stepWrite, !step.isClosed { throw StoreError.invalidChat }
        return try await pool.writeWithoutTransaction(updates)
    }

    /// Tests only: true while a write transaction of this store is open.
    nonisolated var isInWriteTransaction: Bool {
        writeFlag.withLock { $0 }
    }

    func read<T: Sendable>(_ value: @Sendable (Database) throws -> T) async throws -> T {
        guard let pool else { throw StoreError.notOpen }
        return try await pool.read(value)
    }

    func exclusive<T: Sendable>(
        _ owner: StaticString = #function, _ body: () async throws -> T
    ) async throws -> T {
        await acquire(owner)
        do {
            let value = try await body()
            release()
            return value
        } catch {
            release()
            throw error
        }
    }

    #if DEBUG
        /// Only the synthetic G0 store installs a probe. It observes the real journal admissions.
        public func observeVaultJournal(
            _ operation: (@Sendable (StaticString, VaultJournalWait?) -> Void)?
        ) {
            vaultJournalProbe = operation
        }

        /// Explicit opt-in for reopening a disposable fixture before any audio maintenance.
        func openJournalFixture() async throws {
            guard keys is MemoryKeyStore, pool == nil, migrationTarget == nil, includesAsk else {
                throw StoreError.invalidJournal
            }
            independentJournalFixture = true
            try await open()
        }

        func observeDictationJournalBootstrap(_ probe: (@Sendable (URL) throws -> Void)?) {
            beforeDictationJournalPublish = probe
        }

        /// Opt in before the first session.
        public func enableIndependentJournalForTesting() async throws {
            try await exclusive {
                let path = self.root.appending(path: DictationJournalDatabase.filename).path
                guard self.keys is MemoryKeyStore, self.migrationTarget == nil, self.includesAsk,
                    let key = self.databaseKey, self.pool != nil,
                    self.dictationJournalDatabase == nil, self.openJournals.isEmpty,
                    !self.fileManager.fileExists(atPath: path),
                    try await self.read({ db in try Int.fetchOne(db, sql: "SELECT count(*) FROM dictation") }) == 0
                else { throw StoreError.invalidJournal }
                try self.preparePendingAudio()
                self.dictationJournalDatabase = try DictationJournalDatabase(
                    root: self.root, databaseKey: key, lease: self.relocationWriterLease)
                self.independentJournalFixture = true
            }
        }

        func hasQueuedStoreOperation(_ owner: StaticString) -> Bool {
            operationWaiters.contains { String(describing: $0.0) == String(describing: owner) }
        }
    #endif

    /// A journal on the primary writer borrows the FIFO during preflight and file publication.
    /// An independent journal owns the FIFO throughout publication.
    func vaultPublication(_ owner: StaticString = #function, _ work: () async throws -> Void) async throws {
        try await exclusive(owner) {
            precondition(!vaultAdmitsJournal && (dictationJournalDatabase != nil || vaultJournalOwner == nil))
            vaultAdmitsJournal = true
            do {
                try await work()
            } catch {
                await closeVaultJournalAdmission()
                throw error
            }
            await closeVaultJournalAdmission()
        }
    }

    /// Stop lending the FIFO before writing. Only a journal sharing the primary writer must drain.
    func admitVaultDatabaseWrite(
        waiting waitForWork: @Sendable () async throws -> Void, allowed: @Sendable () -> Bool
    ) async throws {
        precondition(vaultAdmitsJournal)
        while true {
            try await waitForWork()
            try Task.checkCancellation()
            if dictationJournalDatabase != nil || vaultJournalOwner == nil, allowed() {
                vaultAdmitsJournal = false
                return
            }
            await drainVaultJournal()
        }
    }

    private func closeVaultJournalAdmission() async {
        vaultAdmitsJournal = false
        if dictationJournalDatabase == nil { await drainVaultJournal() }
    }

    private func drainVaultJournal() async {
        if vaultJournalOwner != nil {
            await withCheckedContinuation { vaultJournalDrained = $0 }
        }
    }

    private func acquireVaultJournal(_ stage: StaticString) async {
        if vaultJournalOwner == nil {
            vaultJournalOwner = stage
        } else {
            await withCheckedContinuation { vaultJournalWaiters.append((stage, $0)) }
        }
    }

    private func releaseVaultJournal() {
        if vaultJournalWaiters.isEmpty {
            vaultJournalOwner = nil
            vaultJournalDrained?.resume()
            vaultJournalDrained = nil
        } else {
            let (owner, next) = vaultJournalWaiters.removeFirst()
            vaultJournalOwner = owner
            next.resume()
        }
    }

    /// Cleanup can need both a reader and a checkpoint, so it must finish even when the import was cancelled.
    func sweepFailedVaultPublication() async {
        await closeVaultJournalAdmission()
        let cleanup = Task { try? await sweepAttachmentFiles() }
        _ = await cleanup.value
    }

    @concurrent nonisolated static func syncVaultPublication(_ flush: @Sendable () throws -> Void) async throws {
        try flush()
    }

    func journalExclusive<Value: Sendable>(
        _ stage: StaticString, lendDuringPreflight: Bool = true, _ body: () async throws -> Value
    ) async throws -> Value {
        // The independent database uses the same FIFO throughout the session, even during Vault commit.
        if dictationJournalDatabase != nil {
            guard !closingPool else { throw StoreError.notOpen }
        } else if !lendDuringPreflight {
            return try await exclusive(stage, body)
        }
        let usesVaultLane = dictationJournalDatabase != nil || vaultAdmitsJournal
        #if DEBUG
            let probe = vaultJournalProbe
            let collision:
                (
                    owner: StaticString, phase: StaticString?, writing: Bool, queuedAt: ContinuousClock.Instant
                )?
            if probe != nil, let owner = usesVaultLane ? vaultJournalOwner : operationOwner {
                collision = (owner, vaultPublicationPhase, isInWriteTransaction, .now)
            } else {
                collision = nil
            }
        #endif
        func run() async throws -> Value {
            #if DEBUG
                probe?(
                    stage,
                    collision.map {
                        .storeGate(
                            $0.owner, vaultPhase: $0.phase, runningWrite: $0.writing, queuedAt: $0.queuedAt,
                            admission: $0.queuedAt.duration(to: .now))
                    })
            #endif
            return try await body()
        }
        do {
            if usesVaultLane {
                await acquireVaultJournal(stage)
                defer { releaseVaultJournal() }
                return try await run()
            }
            return try await exclusive(stage, run)
        } catch {
            #if DEBUG
                if let database = error as? DatabaseError,
                    database.resultCode == .SQLITE_BUSY || database.resultCode == .SQLITE_LOCKED
                {
                    probe?(stage, .databaseBusy)
                }
            #endif
            throw error
        }
    }

    private func acquire(_ owner: StaticString) async {
        if operationOwner == nil {
            operationOwner = owner
            return
        }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            operationWaiters.append((owner, continuation))
        }
    }

    private func release() {
        if operationWaiters.isEmpty {
            operationOwner = nil
            return
        }
        let (owner, waiter) = operationWaiters.removeFirst()
        operationOwner = owner
        waiter.resume()
    }

    /// Points a row at the file that exists. A rename that landed before the path update must not look unreferenced.
    private func repairRecordingPaths() async throws {
        let rows = try await read { db -> [(id: String, path: String)] in
            try Row.fetchAll(db, sql: "SELECT id, relative_path FROM recording").map { row in
                let id: String = row["id"]
                let path: String = row["relative_path"]
                return (id, path)
            }
        }
        for row in rows {
            let finished = "Audio/\(row.id).haloaudio"
            let staged = "Staging/\(row.id).haloaudio"
            let desired: String
            if recordingFileExists(finished) {
                desired = finished
            } else if recordingFileExists(staged) {
                desired = staged
            } else {
                continue
            }
            if desired == row.path { continue }
            try await write { db in
                try db.execute(
                    sql: "UPDATE recording SET relative_path = ? WHERE id = ?",
                    arguments: [desired, row.id]
                )
            }
        }
    }

    func recordingFileExists(_ relative: String) -> Bool {
        guard let url = try? fileURL(relative) else { return false }
        return fileManager.fileExists(atPath: url.path)
    }

    static func openLogLine(cipher: String, perConnectionKiB: Int, connections: Int, root: String) -> String {
        let cap = perConnectionKiB * connections
        return "store opened cipher=\(cipher) cacheCapKiB=\(cap) connections=\(connections) root=\(root)"
    }

    private func createDirectories() throws {
        let previous = umask(0o077)
        defer { _ = umask(previous) }
        for url in [root, audioURL, stagingURL, exportsURL] {
            var attributes: [FileAttributeKey: Any] = [.posixPermissions: 0o700]
            if url != root, url != exportsURL, Self.canApplyClassAOnDirectory {
                attributes[.protectionKey] = FileProtectionType.complete
            }
            try fileManager.createDirectory(at: url, withIntermediateDirectories: true, attributes: attributes)
            try setMode(0o700, at: url)
        }
        try applyDirectoryFlags()
    }

    private func applyDirectoryFlags() throws {
        try protect(audioURL, complete: Self.canApplyClassAOnDirectory, excludeBackup: true)
        try protect(stagingURL, complete: Self.canApplyClassAOnDirectory, excludeBackup: true)
        try protect(exportsURL, complete: false, excludeBackup: true)
        // Attachments are backed up (add-notes-editor D12): Class A only, never excluded. The folder exists only once a
        // note or a chat has an attachment (`ensureAttachmentsDirectory()`, add-ask's lazy creation).
        if attachmentsDirectoryExists() {
            try protect(attachmentsURL, complete: Self.canApplyClassAOnDirectory, excludeBackup: false)
        }
    }

    /// True when this process can set `NSURLFileProtectionComplete` on a file and read it back.
    static let canApplyClassA = ClassAProbe.file

    /// True when a Class A directory still accepts a new file. A stuck class returns EPERM on create.
    static let canApplyClassAOnDirectory = ClassAProbe.directory

    static func excludeFromBackup(_ url: URL) throws {
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var mutable = url
        do {
            try mutable.setResourceValues(values)
        } catch {
            throw StoreError.fileSystem
        }
    }

    func protect(_ url: URL, complete: Bool, excludeBackup: Bool) throws {
        if excludeBackup { try Self.excludeFromBackup(url) }
        if complete {
            do {
                try (url as NSURL).setResourceValue(URLFileProtection.complete, forKey: .fileProtectionKey)
            } catch {
                throw StoreError.fileSystem
            }
        }
    }

    func setMode(_ mode: Int, at url: URL) throws {
        do {
            try fileManager.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path)
        } catch {
            throw StoreError.fileSystem
        }
    }

    private func emptyDirectory(_ url: URL) throws {
        let children = try fileManager.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)
        for child in children {
            try fileManager.removeItem(at: child)
        }
    }

    /// Called under primary admission, after the full checkpoint. Inventory files first: a
    /// new recording staged after this point can never be considered an orphan. A begin that
    /// has staged its header but not committed its row must finish before the journal read.
    private func sweepRecordingFiles(journal: DictationJournalDatabase?) async throws {
        // A link in a folder's place could lead outside the library, so only a real folder is swept.
        func children(_ folder: URL) throws -> [URL] {
            let type = try? fileManager.attributesOfItem(atPath: folder.path)[.type] as? FileAttributeType
            guard type == .typeDirectory else { return [] }
            return try fileManager.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        }
        let staging = try children(stagingURL)
        let audio = try children(audioURL)
        let pending = journal == nil ? [] : try children(pendingAudioURL)
        @Sendable func references(_ db: Database) throws -> (Set<String>, Set<String>) {
            (
                try String.fetchSet(db, sql: "SELECT relative_path FROM recording"),
                try String.fetchSet(db, sql: "SELECT id FROM recording")
            )
        }
        var (paths, ids) = try await read(references)
        if let journal {
            let side: (Set<String>, Set<String>)
            if dictationJournalDatabase === journal {
                side = try await journalExclusive("audioInventory") { try await journal.read(references) }
            } else {
                // Startup has not admitted journal sessions.
                side = try await journal.read(references)
            }
            paths.formUnion(side.0)
            ids.formUnion(side.1)
        }
        await deleteUnreferenced(staging, prefix: "Staging", paths: paths, ids: ids)
        await deleteUnreferenced(audio, prefix: "Audio", paths: paths, ids: ids)
        await deleteUnreferenced(pending, prefix: "PendingDictationAudio", paths: paths, ids: ids)
    }

    /// Protect both locations when a move landed before the path update. One stuck file does not keep the rest.
    private func deleteUnreferenced(_ children: [URL], prefix: String, paths: Set<String>, ids: Set<String>) async {
        for child in children {
            let relative = "\(prefix)/\(child.lastPathComponent)"
            let name = child.lastPathComponent
            let recordingID = name.hasSuffix(".haloaudio") ? String(name.dropLast(".haloaudio".count)) : nil
            if !paths.contains(relative), !(recordingID.map(ids.contains) ?? false) {
                if prefix == "Staging", name.hasSuffix(Self.vaultAssetStageSuffix) {
                    // A second store can open the same root while a utility task is sealing this payload.
                    let fd = Darwin.open(child.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC | O_EXLOCK)
                    if fd < 0, errno == EWOULDBLOCK { continue }
                    if fd >= 0 {
                        defer { _ = Darwin.close(fd) }
                        await deferringCleanup("recordings") { try fileManager.removeItem(at: child) }
                        continue
                    }
                }
                await deferringCleanup("recordings") {
                    do {
                        try fileManager.removeItem(at: child)
                    } catch CocoaError.fileNoSuchFile {
                        // A concurrent finish or discard moved or unlinked this candidate.
                    }
                }
            }
        }
    }

    func removeRelative(_ relative: String) throws {
        let url = try fileURL(relative)
        if fileManager.fileExists(atPath: url.path) {
            try fileManager.removeItem(at: url)
        }
    }

    func fileURL(_ relative: String) throws -> URL {
        try AudioFile.validateRelativePath(relative)
        // Standardize the base first so a new child uses the same filesystem alias.
        let base = root.standardizedFileURL
        let url = base.appending(path: relative).standardizedFileURL
        let rootPath = base.path
        guard url.path == rootPath || url.path.hasPrefix(rootPath + "/") else { throw StoreError.invalidPath }
        return url
    }

    func writePrivate(_ data: Data, to url: URL) throws {
        let previous = umask(0o077)
        defer { _ = umask(previous) }
        do {
            try data.write(to: url, options: .atomic)
            try setMode(0o600, at: url)
        } catch let error as StoreError {
            throw error
        } catch {
            throw StoreError.fileSystem
        }
    }

    private func headerIsPlaintext() throws -> Bool {
        guard fileManager.fileExists(atPath: databaseURL.path) else { return false }
        let handle = try FileHandle(forReadingFrom: databaseURL)
        defer { try? handle.close() }
        return try Self.headerIsPlaintext(handle)
    }

    static func headerIsPlaintext(_ database: FileHandle) throws -> Bool {
        try database.read(upToCount: sqliteHeader.count) == sqliteHeader
    }

    func wrap(fileKey: Data, audioKey: Data) throws -> Data {
        let sealed = try AES.GCM.seal(fileKey, using: SymmetricKey(data: audioKey))
        guard let combined = sealed.combined else { throw StoreError.fileSystem }
        var wrapped = Data([1])
        wrapped.append(combined)
        return wrapped
    }

    static func unwrap(_ wrapped: Data, audioKey: Data) throws -> Data {
        guard wrapped.first == 1, wrapped.count > 1 else { throw StoreError.invalidAudio }
        do {
            let box = try AES.GCM.SealedBox(combined: wrapped.dropFirst())
            return try AES.GCM.open(box, using: SymmetricKey(data: audioKey))
        } catch {
            throw StoreError.invalidAudio
        }
    }

    private var databaseURL: URL { root.appending(path: "halo.db") }
    private var recoveryURL: URL { root.appending(path: "recovery.bin") }
    var audioURL: URL { root.appending(path: "Audio", directoryHint: .isDirectory) }
    var stagingURL: URL { root.appending(path: "Staging", directoryHint: .isDirectory) }
    private var exportsURL: URL { root.appending(path: "Exports.tmp", directoryHint: .isDirectory) }

    static func newID() -> String { UUID().uuidString.lowercased() }

    private static func isNotADatabase(_ error: DatabaseError) -> Bool {
        error.resultCode == .SQLITE_NOTADB || error.extendedResultCode == .SQLITE_NOTADB
    }

    private static func publicRoot(_ url: URL) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path
        let path = url.standardizedFileURL.path
        if path == home { return "~" }
        if path.hasPrefix(home + "/") { return "~" + path.dropFirst(home.count) }
        return path
    }

    private static func fileVaultState() -> String {
        #if HALO_APP_STORE
            // App Sandbox blocks fdesetup; the answer only feeds a log line (add-macos-testflight D4).
            return "unknown"
        #else
            let process = Process()
            process.executableURL = URL(filePath: "/usr/bin/fdesetup")
            process.arguments = ["status"]
            let output = Pipe()
            process.standardOutput = output
            process.standardError = Pipe()
            do {
                try process.run()
                process.waitUntilExit()
                let data = output.fileHandleForReading.readDataToEndOfFile()
                let text = String(decoding: data, as: UTF8.self)
                if text.contains("FileVault is On") { return "on" }
                if text.contains("FileVault is Off") { return "off" }
                return "unknown"
            } catch {
                return "unknown"
            }
        #endif
    }
}

extension String {
    /// The text in native contiguous UTF-8. A body bridged from an `NSString` (an editor's text, an `NSString` edit)
    /// reads every character through Objective-C; the parse, the section split, the taint diff and the binds each
    /// walk it, so a long note's write converts it once at the store's door (add-notes-editor task 13.4).
    var nativeUTF8: String {
        var copy = self
        copy.makeContiguousUTF8()
        return copy
    }
}
