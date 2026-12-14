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

public enum SearchScope: String, Sendable {
    case dictation
    case meeting
    case note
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

    public init(
        id: String, createdAt: Date, title: String, folderID: String? = nil, tagIDs: [String] = [],
        appName: String? = nil, audioMilliseconds: Int? = nil, state: DictationState? = nil,
        outcome: DictationOutcomeCode? = nil, recovered: Bool = false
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
    }
}

/// One note in Trash. Halo erases it 30 days after `trashedAt`, the retention rule `runRetention` applies.
public struct TrashRow: Equatable, Sendable {
    public let id: String
    public let title: String
    public let trashedAt: Date
    public let eraseAt: Date

    public init(id: String, title: String, trashedAt: Date) {
        self.id = id
        self.title = title
        self.trashedAt = trashedAt
        self.eraseAt = trashedAt.addingTimeInterval(StoreTime.retentionSeconds)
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
    /// The name the editor's migration had before it was renumbered after personalization and meeting capture.
    static let notesMigrationFormerNames: Set<String> = ["v5-notes-editor"]
    /// SHA-256 of the editor tables', indexes' and triggers' DDL as `v5-notes-editor` left them, joined by NUL in
    /// name order. A former receipt counts as applied only when the schema it left matches this.
    private static let notesFormerSchemaDigest = "366b8fdeec7842c29ef3c0e3ed0c85224f96154a3a085747c001e92c1d6a9fea"
    private static let readerCount = 1
    private static let cacheKiBPerConnection = 131_072

    let root: URL
    private let keys: any KeyStore
    let fileManager = FileManager.default
    /// Tests only: migrate up to this identifier and skip the steps that need later schema.
    private let migrationTarget: String?
    var pool: DatabasePool?
    private var databaseKey: Data?
    var audioKey: Data?
    /// Open dictation journals by lowercased dictation id. Key bytes are wiped when one ends.
    var openJournals: [String: OpenJournal] = [:]
    /// Tests only: when true, durable writes record `PRAGMA synchronous` inside and after the transaction.
    var recordsSynchronous = false
    var synchronousLevels: [Int] = []
    /// What crash recovery found at the last open.
    public internal(set) var lastRecoveryCounts = DictationRecoveryCounts(recovered: 0, empty: 0)
    private var derivedHandlers: [any DerivedDataHandler] = []
    private var journalHandlerReady = false
    /// Parses bodies for the index (add-notes-editor D6). Nil in store unit tests: body writes leave `indexed_at` NULL.
    var noteIndexer: (any NoteIndexing)?
    private let writeFlag = OSAllocatedUnfairLock(initialState: false)
    private var operationInFlight = false
    private var operationWaiters: [CheckedContinuation<Void, Never>] = []
    private(set) var openedLog: String?
    /// Search statements run since open, for tests of cancellation.
    private(set) var searchStatementCount = 0

    public init(root: URL, keys: any KeyStore) {
        self.init(root: root, keys: keys, migrationTarget: nil)
    }

    init(root: URL, keys: any KeyStore, migrationTarget: String?) {
        self.root = root
        self.keys = keys
        self.migrationTarget = migrationTarget
    }

    /// Opens the library. Opening a store that is already open does nothing, so crash recovery never runs over a
    /// dictation journal that is still recording. A failed open leaves the store closed, so the next call runs every
    /// open step again.
    public func open() async throws {
        try await exclusive {
            guard self.pool == nil else { return }
            do {
                try await self.openNow()
            } catch let error as StoreError {
                self.closeAfterFailedOpen()
                HaloLog.store.notice("store open failed reason=\(error.reason, privacy: .public)")
                throw error
            } catch {
                self.closeAfterFailedOpen()
                HaloLog.store.notice("store open failed reason=fileSystem")
                throw StoreError.fileSystem
            }
        }
    }

    private func closeAfterFailedOpen() {
        for key in Array(openJournals.keys) {
            closeJournal(key)
        }
        pool = nil
        databaseKey = nil
        audioKey = nil
    }

    public func close() async {
        await acquire()
        // An open journal stays `recording` on disk; the next open recovers it.
        for key in Array(openJournals.keys) {
            closeJournal(key)
        }
        pool = nil
        databaseKey = nil
        audioKey = nil
        release()
    }

    /// Restores the two keys from `recovery.bin` and opens the same database.
    public func unlock(secret: Data) async throws {
        try await exclusive {
            try await self.unlockNow(secret: secret)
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
        try await exclusive {
            try await self.undoChangeSetNow(id: id, at: time)
        }
    }

    /// Undoes every available change set with this turn id, newest first. An unknown turn returns an empty list.
    public func undoTurn(id: String, at time: Date) async throws -> [UndoResult] {
        try await exclusive {
            try await self.undoTurnNow(id: id, at: time)
        }
    }

    /// Moves a note to Trash and returns the change set id. Search hides it. The body stays readable until purge.
    @discardableResult
    public func trashNote(id: String, at time: Date) async throws -> String {
        try await exclusive {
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

    /// Purges the note and its versions now. An agent pin does not keep them.
    public func deleteNoteNow(id: String) async throws {
        try await exclusive {
            try await self.purgeNoteNow(id: id)
            try await self.requireFullTruncate()
            try await self.sweepAttachmentFiles()
        }
    }

    /// Purges a note from Trash. A confirmation for a restored or already purged note does nothing.
    public func deleteTrashedNoteNow(id: String) async throws {
        try await exclusive {
            if try await self.purgeNoteNow(id: id, onlyIfTrashed: true) {
                try await self.requireFullTruncate()
            }
        }
    }

    /// Trashed notes, newest trash first. An empty title is Note. The body is not read.
    public func trashRows() async throws -> [TrashRow] {
        try await exclusive {
            try await self.read { db in
                let rows = try Row.fetchAll(
                    db,
                    sql: """
                        SELECT id, trashed_at,
                          CASE WHEN title IS NULL OR trim(title) = '' THEN 'Note' ELSE title END AS title
                        FROM note
                        WHERE trashed_at IS NOT NULL
                        ORDER BY trashed_at DESC, id DESC
                        """)
                return try rows.map { row in
                    let stamp: String = row["trashed_at"]
                    guard let trashedAt = StoreTime.date(from: stamp) else { throw StoreError.invalidJournal }
                    return TrashRow(id: row["id"], title: row["title"], trashedAt: trashedAt)
                }
            }
        }
    }

    /// Purges every trashed note now, then checks one full WAL truncate. Not undoable.
    public func emptyTrash() async throws {
        try await exclusive {
            let ids = try await self.read { db in
                try String.fetchAll(db, sql: "SELECT id FROM note WHERE trashed_at IS NOT NULL")
            }
            for id in ids {
                try await self.purgeNoteNow(id: id)
            }
            try await self.requireFullTruncate()
            try await self.sweepAttachmentFiles()
        }
    }

    /// Drops every non-current version. The current body stays. A change set that pointed at a removed version
    /// becomes a tombstone, so Undo skips it. Attachments that only the removed versions embedded are deleted.
    public func removeNoteHistory(id: String) async throws {
        try await exclusive {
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

    public func deleteDictation(id: String) async throws {
        try await exclusive {
            try await self.deleteDictationNow(id: id)
        }
    }

    public func deleteRecording(id: String) async throws {
        try await exclusive {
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
    /// and an empty note title is Note. Trashed notes are omitted. Transcript text is not read.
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
            try await self.write { db in
                try Folders.create(db, name: name, parentID: parentID, createdAt: stamp)
            }
        }
    }

    /// Renames a folder under the same rules as `createFolder`.
    @discardableResult
    public func renameFolder(id: String, name: String, at time: Date) async throws -> String {
        let stamp = StoreTime.string(from: time)
        return try await exclusive {
            try await self.write { db in try Folders.rename(db, id: id, name: name, createdAt: stamp) }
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
            try await self.write { db in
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
            try await self.writeRecordingNow(
                subject: subject, subjectID: subjectID, samples: samples, createdAt: createdAt)
        }
    }

    public func readSamples(recordingID: String) async throws -> [Float] {
        try await exclusive {
            try await self.readSamplesNow(recordingID: recordingID)
        }
    }

    public func runRetention(at instant: Date) async throws {
        try await exclusive {
            try await self.retainNow(at: instant)
        }
    }

    /// Applies the history horizon, then the storage cap. A nil cap is 2147483648 bytes. Attachments that only the
    /// thinned versions embedded are deleted.
    @discardableResult
    public func thinHistory(at instant: Date, capBytes: Int? = nil) async throws -> StorageReport {
        try await exclusive {
            let report = try await self.thinNow(at: instant, capBytes: capBytes)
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

    public func migrationIdentifiers() async throws -> [String] {
        try await exclusive {
            try await self.read { db in
                try String.fetchAll(db, sql: "SELECT identifier FROM grdb_migrations ORDER BY identifier")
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
        try await exclusive {
            try await self.write { db in
                try db.execute(sql: "DELETE FROM note_version WHERE note_id = ?", arguments: [noteID])
            }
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

    private func unlockNow(secret: Data) async throws {
        let envelope: Data
        do {
            envelope = try Data(contentsOf: recoveryURL)
        } catch {
            throw StoreError.wrongRecoverySecret
        }
        let opened = try RecoverySecret.open(envelope: envelope, secret: secret)
        let before = try? Data(contentsOf: databaseURL)
        do {
            try await keys.saveDatabaseKey(opened.database)
            try await keys.saveAudioKey(opened.audio)
            try await openNow()
        } catch {
            let after = try? Data(contentsOf: databaseURL)
            if before != after {
                throw StoreError.fileSystem
            }
            throw error
        }
    }

    private func insertDictationNow(
        rawText: String, cleanedText: String?, bundleID: String?, createdAt: Date
    ) async throws -> String {
        let id = Self.newID()
        try await write { db in
            try db.execute(
                sql: """
                    INSERT INTO dictation (id, created_at, expires_at, bundle_id, raw_text, cleaned_text)
                    VALUES (?, ?, ?, ?, ?, ?)
                    """,
                arguments: [
                    id, StoreTime.string(from: createdAt), StoreTime.expires(after: createdAt), bundleID, rawText,
                    cleanedText,
                ]
            )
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
        return try await write { db in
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
        return try await write { db in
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
        return try await write { db in
            let set = try ChangeJournal.markOwn(
                db, noteID: id, start: start, end: end, author: author, createdAt: stamp)
            if let input { try NoteGraph.write(db, noteID: id, input: input, author: author.rawValue) }
            return set
        }
    }

    /// Undo's body is a three-way merge known only inside the transaction, so it is parsed there (D6).
    private func undoChangeSetNow(id: String, at time: Date) async throws -> UndoResult {
        let stamp = StoreTime.string(from: time)
        let indexer = noteIndexer
        return try await write { db in
            let noteIDs = try ChangeJournal.noteIDs(db, changeSetIDs: [id])
            let result = try ChangeJournal.undo(
                db, changeSetID: id, createdAt: stamp, indexedAt: indexer == nil ? nil : stamp)
            if let indexer, result.state == .undone {
                try Self.reindexInside(db, noteIDs: noteIDs, indexer: indexer)
            }
            return result
        }
    }

    private func undoTurnNow(id: String, at time: Date) async throws -> [UndoResult] {
        let stamp = StoreTime.string(from: time)
        let indexer = noteIndexer
        return try await write { db in
            let setIDs = try String.fetchAll(
                db, sql: "SELECT id FROM change_set WHERE turn_id = ? AND undo_state = 'available'", arguments: [id])
            let noteIDs = try ChangeJournal.noteIDs(db, changeSetIDs: setIDs)
            let results = try ChangeJournal.undoTurn(
                db, turnID: id, createdAt: stamp, indexedAt: indexer == nil ? nil : stamp)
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
        return try await write { db in
            let set = try ChangeJournal.restore(db, noteID: id, createdAt: stamp)
            if let input { try NoteGraph.write(db, noteID: id, input: input, author: ChangeAuthor.owner.rawValue) }
            return set
        }
    }

    /// Purges one note. The caller checks the full WAL truncate once after its last purge.
    @discardableResult
    private func purgeNoteNow(id: String, onlyIfTrashed: Bool = false) async throws -> Bool {
        let handlers = derivedHandlers
        return try await write { db in
            if onlyIfTrashed {
                let row = try Int.fetchOne(
                    db, sql: "SELECT 1 FROM note WHERE id = ? AND trashed_at IS NOT NULL", arguments: [id])
                guard row != nil else { return false }
            }
            try ChangeJournal.deleteNow(db, noteID: id, handlers: handlers)
            return true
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

    func deleteDictationNow(id: String) async throws {
        closeJournal(id)
        try await shred(
            pathsSQL: "SELECT relative_path FROM recording WHERE subject_kind = 'dictation' AND subject_id = ?",
            arguments: [id]
        ) { db in
            try db.execute(
                sql: "DELETE FROM recording WHERE subject_kind = 'dictation' AND subject_id = ?",
                arguments: [id]
            )
            try db.execute(sql: "DELETE FROM dictation WHERE id = ?", arguments: [id])
        }
    }

    private func deleteRecordingNow(id: String) async throws {
        try await shred(pathsSQL: "SELECT relative_path FROM recording WHERE id = ?", arguments: [id]) { db in
            try db.execute(sql: "DELETE FROM recording WHERE id = ?", arguments: [id])
        }
    }

    func searchNow(_ scope: SearchScope, query: String) async throws -> [String] {
        let sql: String
        switch scope {
        case .dictation:
            sql = """
                SELECT dictation.id FROM dictation
                JOIN dictation_fts ON dictation.rowid = dictation_fts.rowid
                WHERE dictation_fts MATCH ?
                """
        case .meeting:
            sql = """
                SELECT meeting.id FROM meeting
                JOIN meeting_fts ON meeting.rowid = meeting_fts.rowid
                WHERE meeting_fts MATCH ?
                """
        case .note:
            sql = """
                SELECT note.id FROM note
                JOIN note_fts ON note.rowid = note_fts.rowid
                WHERE note_fts MATCH ? AND note.trashed_at IS NULL AND note.is_template = 0
                """
        }
        do {
            return try await read { db in
                try String.fetchAll(db, sql: sql, arguments: [query])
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
        let sql: String
        switch scope {
        case .dictation:
            // The title is a literal. The transcript columns are not selected. A dictation still recording has no
            // text yet and is not listed (add-dictation-history D2).
            sql = """
                SELECT id, created_at, 'Dictation' AS title, app_name, audio_ms, state, outcome, recovered
                FROM dictation
                WHERE state != 'recording'
                ORDER BY created_at DESC, id DESC
                """
        case .meeting:
            sql = """
                SELECT id, created_at,
                  CASE WHEN title IS NULL OR trim(title) = '' THEN 'Meeting' ELSE title END AS title
                FROM meeting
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
                    let state: String = row["state"]
                    let outcome: String? = row["outcome"]
                    let recovered: Int = row["recovered"]
                    items.append(
                        LibraryRow(
                            id: id, createdAt: createdAt, title: title, appName: row["app_name"],
                            audioMilliseconds: row["audio_ms"], state: DictationState(rawValue: state),
                            outcome: outcome.flatMap(DictationOutcomeCode.init(rawValue:)), recovered: recovered == 1))
                    continue
                }
                guard scope == .note else {
                    items.append(LibraryRow(id: id, createdAt: createdAt, title: title))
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
        let header = AudioFile.header(recordingID: uuid, noncePrefix: prefix)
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
                index: frameIndex, samples: chunk, recordingID: uuid, noncePrefix: prefix, fileKey: fileKey)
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

    private func readSamplesNow(recordingID: String) async throws -> [Float] {
        guard let audioKey else { throw StoreError.notOpen }
        let row = try await read { db -> (path: String, wrapped: Data)? in
            guard
                let fetched = try Row.fetchOne(
                    db, sql: "SELECT relative_path, wrapped_file_key FROM recording WHERE id = ?",
                    arguments: [recordingID])
            else { return nil }
            let path: String = fetched["relative_path"]
            let wrapped: Data = fetched["wrapped_file_key"]
            return (path, wrapped)
        }
        guard let row else { throw StoreError.invalidAudio }
        var fileKey = try unwrap(row.wrapped, audioKey: audioKey)
        defer { fileKey.resetBytes(in: 0..<fileKey.count) }
        return try AudioFile.readSamples(from: try fileURL(row.path), fileKey: SymmetricKey(data: fileKey))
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

    /// The sweep: expired dictations with their audio, expired audio of transcribed dictations and of meetings (the
    /// text stays; untranscribed audio stays with its dictation), and due trashed notes. A `recording` dictation and
    /// its journal are never touched.
    func retainNow(at instant: Date) async throws {
        guard pool != nil else { throw StoreError.notOpen }
        let stamp = StoreTime.string(from: instant)
        let handlers = derivedHandlers
        // Due when trashed_at is at or before this instant minus 30 days. A note that was never trashed stays.
        let trashCutoff = StoreTime.string(from: instant.addingTimeInterval(-StoreTime.retentionSeconds))
        let (paths, deleted, shredded) = try await write { db -> ([String], Int, Int) in
            let dictationIDs = try String.fetchAll(
                db, sql: "SELECT id FROM dictation WHERE expires_at <= ? AND state != 'recording'", arguments: [stamp])
            var paths: [String] = []
            if !dictationIDs.isEmpty {
                let marks = Array(repeating: "?", count: dictationIDs.count).joined(separator: ",")
                let arguments = StatementArguments(dictationIDs)
                paths += try String.fetchAll(
                    db,
                    sql: """
                        SELECT relative_path FROM recording
                        WHERE subject_kind = 'dictation' AND subject_id IN (\(marks))
                        """,
                    arguments: arguments
                )
                try db.execute(
                    sql: "DELETE FROM recording WHERE subject_kind = 'dictation' AND subject_id IN (\(marks))",
                    arguments: arguments
                )
                try db.execute(
                    sql: "DELETE FROM dictation WHERE expires_at <= ? AND state != 'recording'", arguments: [stamp])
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
            paths += try String.fetchAll(
                db,
                sql: """
                    SELECT relative_path FROM recording
                    WHERE subject_kind = 'meeting' AND audio_expires_at IS NOT NULL AND audio_expires_at <= ?
                    """,
                arguments: [stamp]
            )
            try db.execute(
                sql: """
                    DELETE FROM recording
                    WHERE subject_kind = 'meeting' AND audio_expires_at IS NOT NULL AND audio_expires_at <= ?
                    """,
                arguments: [stamp]
            )
            let trashedNotes = try String.fetchAll(
                db,
                sql: "SELECT id FROM note WHERE trashed_at IS NOT NULL AND trashed_at <= ?",
                arguments: [trashCutoff]
            )
            for noteID in trashedNotes {
                try ChangeJournal.purge(db, noteID: noteID, handlers: handlers)
            }
            try ChangeJournal.expireDeletedNames(db, cutoff: trashCutoff)
            return (paths, dictationIDs.count, dictationAudio.count)
        }
        try await requireFullTruncate()
        for path in paths {
            try removeRelative(path)
        }
        try await sweepAttachmentFiles()
        HaloLog.store.notice("retention dictations=\(deleted, privacy: .public) audio=\(shredded, privacy: .public)")
    }

    private func openNow() async throws {
        try createDirectories()
        let databaseExists = fileManager.fileExists(atPath: databaseURL.path)
        let recoveryExists = fileManager.fileExists(atPath: recoveryURL.path)
        if databaseExists, try headerIsPlaintext() { throw StoreError.plaintextDatabase }
        let storedDatabase = try await keys.databaseKey()
        let storedAudio = try await keys.audioKey()
        if databaseExists, storedDatabase == nil || storedAudio == nil { throw StoreError.recoveryRequired }
        if !databaseExists, recoveryExists { throw StoreError.recoveryRequired }

        let keyDB: Data
        let keyAudio: Data
        var sealRecovery = false
        if let storedDatabase, let storedAudio {
            keyDB = storedDatabase
            keyAudio = storedAudio
            sealRecovery = !recoveryExists
        } else {
            keyDB = try randomBytes(32)
            keyAudio = try randomBytes(32)
            try await keys.saveDatabaseKey(keyDB)
            try await keys.saveAudioKey(keyAudio)
            sealRecovery = true
        }
        databaseKey = keyDB
        audioKey = keyAudio
        try openPool(key: keyDB, databaseExisted: databaseExists)
        try migrate()
        if try headerIsPlaintext() {
            pool = nil
            throw StoreError.plaintextDatabase
        }
        if migrationTarget != nil { return }
        try await write { db in
            try NoteTitles.fillMissingKeys(db)
        }
        try applyDirectoryFlags()
        try setMode(0o700, at: root)
        try setMode(0o600, at: databaseURL)
        try emptyDirectory(exportsURL)
        try await repairRecordingPaths()
        if sealRecovery {
            var secret = try RecoverySecret.random()
            defer { secret.resetBytes(in: 0..<secret.count) }
            let envelope = try RecoverySecret.seal(databaseKey: keyDB, audioKey: keyAudio, secret: secret)
            try writePrivate(envelope, to: recoveryURL)
            try await keys.saveRecoverySecret(secret)
            HaloLog.store.notice("recovery sealed")
        }
        registerJournalHandler()
        lastRecoveryCounts = try await recoverDictationsNow()
        let recovery = "history recovered count=\(lastRecoveryCounts.recovered) empty=\(lastRecoveryCounts.empty)"
        HaloLog.store.notice("\(recovery, privacy: .public)")
        try await retainNow(at: Date())
        _ = try await thinNow(at: Date(), capBytes: nil)
        try await requireFullTruncate()
        // Unlink only after the truncate. A committed delete whose checkpoint did not finish
        // can still hold a wrapped file key in a freed page or the WAL.
        try await deleteUnreferenced(directory: stagingURL, prefix: "Staging")
        try await deleteUnreferenced(directory: audioURL, prefix: "Audio")
        try await sweepAttachmentFiles()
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
    }

    private func openPool(key: Data, databaseExisted: Bool) throws {
        var configuration = Configuration()
        configuration.maximumReaderCount = Self.readerCount
        configuration.busyMode = .immediateError
        configuration.prepareDatabase { db in
            try Self.prepare(db, key: key)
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

    private static func prepare(_ db: Database, key: Data) throws {
        try db.useRawKey(key)
        let version = try String.fetchOne(db, sql: "PRAGMA cipher_version") ?? ""
        let provider = try String.fetchOne(db, sql: "PRAGMA cipher_provider") ?? ""
        let hmac = try String.fetchOne(db, sql: "PRAGMA cipher_hmac_algorithm") ?? ""
        guard version.hasPrefix("4.20.0"), provider == "commoncrypto", hmac == "HMAC_SHA256" else {
            throw StoreError.cipherMismatch
        }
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
        let v1 = try migrationSQL(name: "v1")
        let v2 = try migrationSQL(name: "v2")
        let v3 = try migrationSQL(name: "v3")
        let v4 = try migrationSQL(name: "v4-library-views")
        let v5 = try migrationSQL(name: "v5-personalization")
        let notes = try migrationSQL(name: Self.notesMigration)
        let v1Digest = SHA256.hash(data: Data(v1.utf8)).map { String(format: "%02x", $0) }.joined()
        let v2Digest = SHA256.hash(data: Data(v2.utf8)).map { String(format: "%02x", $0) }.joined()
        let v3Digest = SHA256.hash(data: Data(v3.utf8)).map { String(format: "%02x", $0) }.joined()
        let v4Digest = SHA256.hash(data: Data(v4.utf8)).map { String(format: "%02x", $0) }.joined()
        let v5Digest = SHA256.hash(data: Data(v5.utf8)).map { String(format: "%02x", $0) }.joined()
        let notesDigest = SHA256.hash(data: Data(notes.utf8)).map { String(format: "%02x", $0) }.joined()
        guard
            v1Digest == Self.migrationV1Digest, v2Digest == Self.migrationV2Digest,
            v3Digest == Self.migrationV3Digest, v4Digest == Self.migrationV4Digest,
            v5Digest == Self.migrationV5Digest, notesDigest == Self.migrationNotesDigest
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
            let digest = SHA256.hash(data: Data(definitions.joined(separator: "\0").utf8))
                .map { String(format: "%02x", $0) }.joined()
            guard digest == Self.notesFormerSchemaDigest else { throw StoreError.cipherMismatch }
        }
        if let migrationTarget {
            try migrator.migrate(pool, upTo: migrationTarget)
        } else {
            try migrator.migrate(pool)
        }
    }

    private func migrationSQL(name: String) throws -> String {
        guard
            let url = Bundle.module.url(forResource: name, withExtension: "sql", subdirectory: "Migrations")
                ?? Bundle.module.url(forResource: name, withExtension: "sql")
        else { throw StoreError.fileSystem }
        return try String(contentsOf: url, encoding: .utf8)
    }

    func shred(
        pathsSQL: String, arguments: StatementArguments, delete: @escaping @Sendable (Database) throws -> Void
    ) async throws {
        let paths = try await write { db -> [String] in
            let paths = try String.fetchAll(db, sql: pathsSQL, arguments: arguments)
            try delete(db)
            return paths
        }
        try await requireFullTruncate()
        for path in paths {
            try removeRelative(path)
        }
    }

    /// The journal and graph handlers have to be registered before retention, so a due trash purge drops versions,
    /// edges, aliases and properties.
    private func registerJournalHandler() {
        if journalHandlerReady { return }
        derivedHandlers.append(JournalDerivedData())
        derivedHandlers.append(GraphDerivedData())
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

    func write<T: Sendable>(_ updates: @Sendable (Database) throws -> T) async throws -> T {
        guard let pool else { throw StoreError.notOpen }
        let flag = writeFlag
        return try await pool.write { db in
            flag.withLock { $0 = true }
            defer { flag.withLock { $0 = false } }
            return try updates(db)
        }
    }

    /// Tests only: true while a write transaction of this store is open.
    nonisolated var isInWriteTransaction: Bool {
        writeFlag.withLock { $0 }
    }

    func read<T: Sendable>(_ value: @Sendable (Database) throws -> T) async throws -> T {
        guard let pool else { throw StoreError.notOpen }
        return try await pool.read(value)
    }

    func exclusive<T: Sendable>(_ body: () async throws -> T) async throws -> T {
        await acquire()
        do {
            let value = try await body()
            release()
            return value
        } catch {
            release()
            throw error
        }
    }

    private func acquire() async {
        if !operationInFlight {
            operationInFlight = true
            return
        }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            operationWaiters.append(continuation)
        }
    }

    private func release() {
        if operationWaiters.isEmpty {
            operationInFlight = false
            return
        }
        operationWaiters.removeFirst().resume()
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

    private func recordingFileExists(_ relative: String) -> Bool {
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
        for url in [root, audioURL, stagingURL, exportsURL, attachmentsURL] {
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
        // Attachments are backed up (add-notes-editor D12): Class A only, never excluded.
        try protect(attachmentsURL, complete: Self.canApplyClassAOnDirectory, excludeBackup: false)
    }

    /// True when this process can set `NSURLFileProtectionComplete` on a file and read it back.
    static let canApplyClassA = ClassAProbe.file

    /// True when a Class A directory still accepts a new file. A stuck class returns EPERM on create.
    static let canApplyClassAOnDirectory = ClassAProbe.directory

    func protect(_ url: URL, complete: Bool, excludeBackup: Bool) throws {
        if excludeBackup {
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            var mutable = url
            do {
                try mutable.setResourceValues(values)
            } catch {
                throw StoreError.fileSystem
            }
        }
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

    /// Unlinks files no recording names. A file named after a known recording is kept wherever it lies, so a
    /// recovery that moved a file but failed to commit its new path keeps it for the next launch's repair.
    private func deleteUnreferenced(directory: URL, prefix: String) async throws {
        let (paths, ids) = try await read { db in
            (
                try String.fetchSet(db, sql: "SELECT relative_path FROM recording"),
                try String.fetchSet(db, sql: "SELECT id FROM recording")
            )
        }
        let children = try fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        for child in children {
            let relative = "\(prefix)/\(child.lastPathComponent)"
            let name = child.lastPathComponent
            let recordingID = name.hasSuffix(".haloaudio") ? String(name.dropLast(".haloaudio".count)) : nil
            if !paths.contains(relative), !(recordingID.map(ids.contains) ?? false) {
                try fileManager.removeItem(at: child)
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
        let prefix = try handle.read(upToCount: 16) ?? Data()
        return prefix == Self.sqliteHeader
    }

    func wrap(fileKey: Data, audioKey: Data) throws -> Data {
        let sealed = try AES.GCM.seal(fileKey, using: SymmetricKey(data: audioKey))
        guard let combined = sealed.combined else { throw StoreError.fileSystem }
        var wrapped = Data([1])
        wrapped.append(combined)
        return wrapped
    }

    func unwrap(_ wrapped: Data, audioKey: Data) throws -> Data {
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
