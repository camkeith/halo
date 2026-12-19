import Darwin
import Foundation
import GRDB
import HaloCore

/// The journal has a subset of the library columns. Bind the stored values without converting
/// timestamps, replacement ordinals or wrapped keys through the presentation model.
private struct JournalSnapshot: Sendable {
    private static let dictation = """
        id, created_at, created_at_fraction, expires_at, bundle_id, raw_text, cleaned_text, state,
        language, mode, app_name, engine, audio_ms, decode_ms, outcome, field_group_id, cleanup_model,
        cleanup_ms, ai_edit_undone, recovered, speech_ms, word_count, tz_offset_min, previous_text,
        previous_engine, previous_decode_ms, corrected_text
        """
    private static let recording = """
        id, subject_kind, subject_id, created_at, audio_expires_at, sample_rate, channel_count,
        frame_count, byte_count, relative_path, wrapped_file_key
        """
    private static let replacement = """
        dictation_id, ordinal, original, replacement, occurrence, kind, source, note, undone
        """

    let recordingID: String
    let text: [DatabaseValue]
    let audio: [DatabaseValue]?
    let replacements: [[DatabaseValue]]

    init?(_ db: Database, id: String, reopening: Bool = false, includeStale: Bool = false) throws {
        guard
            let row = try Row.fetchOne(
                db, sql: "SELECT \(Self.dictation), original_recording_id FROM dictation WHERE id = ?", arguments: [id])
        else { return nil }
        let state: String = row["state"]
        if !reopening
            && ((!includeStale && state == "recording") || (state == "done" && (row["outcome"] as String?) == nil))
        {
            return nil
        }
        guard let original: String = row["original_recording_id"] else { throw StoreError.invalidJournal }
        recordingID = original
        text = row.dropLast().map(\.1)
        let recording = try Row.fetchOne(
            db, sql: "SELECT \(Self.recording) FROM recording WHERE subject_id = ?", arguments: [id])
        guard recording == nil ? state == "done" : recording?["id"] as String? == original else {
            throw StoreError.invalidJournal
        }
        if let recording {
            guard let uuid = UUID(uuidString: original), LocalStore.key(uuid) == original,
                recording["relative_path"] as String == "PendingDictationAudio/\(original).haloaudio"
            else { throw StoreError.invalidJournal }
        }
        audio = recording?.map(\.1)
        replacements = try Row.fetchAll(
            db, sql: "SELECT \(Self.replacement) FROM dictation_replacement WHERE dictation_id = ? ORDER BY ordinal",
            arguments: [id]
        ).map { $0.map(\.1) }
    }

    func publish(_ db: Database, id: String) throws {
        if let receipt = try String.fetchOne(
            db, sql: "SELECT recording_id FROM dictation_publication WHERE dictation_id = ?", arguments: [id])
        {
            guard receipt == recordingID else { throw StoreError.invalidJournal }
            // A committed deletion or expiry may already have removed either canonical row.
            return
        }
        func insert(_ table: String, _ columns: String, _ values: [DatabaseValue]) throws {
            let bindings = Array(repeating: "?", count: values.count).joined(separator: ",")
            try db.execute(
                sql: "INSERT INTO \(table) (\(columns)) VALUES (\(bindings))",
                arguments: StatementArguments(values))
        }
        try insert("dictation", Self.dictation, text)
        if let audio { try insert("recording", Self.recording, audio) }
        for replacement in replacements { try insert("dictation_replacement", Self.replacement, replacement) }
        try db.execute(
            sql: "INSERT INTO dictation_publication (dictation_id, recording_id) VALUES (?, ?)",
            arguments: [id, recordingID])
    }
}

extension LocalStore {
    #if DEBUG
        enum PublicationStep: String, Codable, CaseIterable, Sendable {
            case beforeCommit, afterCommit, beforeRetirement, afterRetirement, afterRename, afterPathCommit,
                afterReceipt
        }

        func observePublication(_ probe: (@Sendable (PublicationStep) throws -> Void)?) {
            publicationProbe = probe
        }
    #endif

    /// A nil job means the ordinary store already committed on its primary writer. Capture
    /// this journal's identity so a delayed task cannot publish across a close and reopen.
    public func historyPublication(id: String) async -> (@Sendable () async throws -> Bool)? {
        guard let journal = dictationJournalDatabase else { return nil }
        return { try await self.publishDictation(id: id, expected: journal) }
    }

    /// Acquire the primary gate first. Only the claim uses the journal FIFO, so a different
    /// session can begin even while the primary commit or checkpoint is blocked.
    @discardableResult func publishDictation(
        id: String, expected: DictationJournalDatabase? = nil
    ) async throws -> Bool {
        try await exclusive {
            guard let journal = self.dictationJournalDatabase, expected == nil || journal === expected else {
                throw StoreError.notOpen
            }
            try await self.publishDictationNow(id: id, journal: journal)
            return try await self.read { db in
                try String.fetchOne(
                    db, sql: "SELECT id FROM dictation WHERE id = ? AND state != 'recording' AND trashed_at IS NULL",
                    arguments: [id]) != nil
            }
        }
    }

    /// Caller already owns the primary gate. Copy a finite set of identities, not the audio keys
    /// or text. Claim each separately so independent journal writes run between primary commits.
    func reconcileDictationJournals(
        ids: Set<String>? = nil, recordingID: String? = nil, includeStale: Bool = false
    ) async throws {
        guard let journal = dictationJournalDatabase else { return }
        let candidates = try await journalExclusive("inventory") {
            let live = Set(self.liveJournalIDs)
            return try await journal.read { db in
                try Row.fetchAll(
                    db,
                    sql: """
                        SELECT id, original_recording_id FROM dictation
                        WHERE (state = 'done' AND outcome IS NOT NULL)
                          OR state = 'untranscribed' OR (? AND state = 'recording')
                        ORDER BY rowid
                        """, arguments: [includeStale]
                ).compactMap { row -> (String, String)? in
                    let id: String = row["id"]
                    guard !live.contains(id), ids?.contains(id) != false else { return nil }
                    guard let original: String = row["original_recording_id"] else { throw StoreError.invalidJournal }
                    guard recordingID == nil || recordingID == original else { return nil }
                    return (id, original)
                }
            }
        }
        for (id, original) in candidates {
            try await deferringMissingAudio(id: id) {
                try await publishDictationNow(id: id, journal: journal, original: original, includeStale: includeStale)
            }
        }
        try await finishRemainingPublications(ids: ids, recordingID: recordingID)
    }

    /// Whether the dictation is still in the journal, so the library has no row for it yet.
    func isJournaled(_ id: String) async throws -> Bool {
        guard let journal = dictationJournalDatabase else { return false }
        return try await journalExclusive("inventory") {
            try await journal.read { db in
                try String.fetchOne(db, sql: "SELECT id FROM dictation WHERE id = ?", arguments: [id])
            } != nil
        }
    }

    private func publishDictationNow(
        id: String, journal: DictationJournalDatabase, original: String? = nil, includeStale: Bool = false
    ) async throws {
        let snapshot = try await journalExclusive("claim") {
            guard self.openJournals[id] == nil else { return nil as JournalSnapshot? }
            let snapshot = try await journal.read { try JournalSnapshot($0, id: id, includeStale: includeStale) }
            if let original, snapshot?.recordingID != original { return nil }
            if snapshot != nil { self.publishingDictations.insert(id) }
            return snapshot
        }
        if snapshot != nil || self.publishingDictations.contains(id) {
            try await transfer(snapshot, id: id, journal: journal)
            publishingDictations.remove(id)
        }
    }

    /// The words are already in the library when only the audio is missing or damaged. Its receipt stays for the
    /// next try, so one file never stops the library from opening or the other dictations from moving.
    private func deferringMissingAudio(
        id: String, requiresAudio: Bool = false, _ body: () async throws -> Void
    ) async throws {
        do {
            try await body()
        } catch StoreError.invalidAudio where !requiresAudio {
            publishingDictations.remove(id)
            HaloLog.store.notice("history publication deferred reason=invalidAudio")
        }
    }

    /// Called under the primary gate before accepting journal work or repairing paths.
    /// Stale recording rows move intact and are then handled by the ordinary recovery pass.
    /// `requiresAudio` refuses an incomplete copy while a library is being restored, so the owner can complete it.
    func replayDictationJournal(_ journal: DictationJournalDatabase, requiresAudio: Bool) async throws {
        // Backups can omit the entire protected audio directory. Preserve that evidence until
        // all receipts drain so a retry after termination can make the same decision.
        let pendingAudioOmitted = try !audioDirectoryExists(pendingAudioURL)
        let ids = try await journal.read { try String.fetchAll($0, sql: "SELECT id FROM dictation ORDER BY rowid") }
        for id in ids {
            let snapshot = try await journal.read { try JournalSnapshot($0, id: id, reopening: true) }
            try await deferringMissingAudio(id: id, requiresAudio: requiresAudio) {
                try await transfer(snapshot, id: id, journal: journal, pendingAudioOmitted: pendingAudioOmitted)
            }
        }
        // A process may have died between durable journal retirement and receipt removal.
        try await finishRemainingPublications(pendingAudioOmitted: pendingAudioOmitted, requiresAudio: requiresAudio)
        try preparePendingAudio()
    }

    private func finishRemainingPublications(
        ids: Set<String>? = nil, recordingID: String? = nil, pendingAudioOmitted: Bool = false,
        requiresAudio: Bool = false
    ) async throws {
        let remaining = try await read { db in
            try Row.fetchAll(db, sql: "SELECT dictation_id, recording_id FROM dictation_publication").compactMap {
                row -> String? in
                let id: String = row["dictation_id"]
                let recording: String = row["recording_id"]
                guard ids?.contains(id) != false, recordingID == nil || recording == recordingID else { return nil }
                return id
            }
        }
        for id in remaining {
            try await deferringMissingAudio(id: id, requiresAudio: requiresAudio) {
                try await finishPublication(id: id, pendingAudioOmitted: pendingAudioOmitted)
            }
            publishingDictations.remove(id)
        }
    }

    private func transfer(
        _ snapshot: JournalSnapshot?, id: String, journal: DictationJournalDatabase, pendingAudioOmitted: Bool = false
    ) async throws {
        #if DEBUG
            let probe = publicationProbe
        #endif
        if let snapshot {
            try await durableWrite { db in
                try snapshot.publish(db, id: id)
                #if DEBUG
                    try probe?(.beforeCommit)
                #endif
            }
            #if DEBUG
                try probe?(.afterCommit)
            #endif
            func retire() async throws {
                try await journal.write { db in
                    try db.execute(sql: "DELETE FROM dictation WHERE id = ?", arguments: [id])
                    guard db.changesCount == 1 else { throw StoreError.invalidJournal }
                    #if DEBUG
                        try probe?(.beforeRetirement)
                    #endif
                }
            }
            if dictationJournalDatabase === journal {
                try await journalExclusive("retire", retire)
            } else {
                // Startup has exclusive access and has not yet admitted any journal callers.
                try await retire()
            }
            #if DEBUG
                try probe?(.afterRetirement)
            #endif
        }
        try await finishPublication(id: id, pendingAudioOmitted: pendingAudioOmitted)
        #if DEBUG
            try probe?(.afterReceipt)
        #endif
    }

    func retirePublicationReceipt(id: String) async throws {
        try await durableWrite { db in
            try db.execute(sql: "DELETE FROM dictation_publication WHERE dictation_id = ?", arguments: [id])
        }
    }
}

extension LocalStore {
    var pendingAudioURL: URL { root.appending(path: "PendingDictationAudio", directoryHint: .isDirectory) }

    func hasDictationJournal() throws -> Bool {
        func exists(_ path: String) throws -> Bool {
            var info = stat()
            if lstat(path, &info) == 0 { return true }
            guard errno == ENOENT else { throw StoreError.fileSystem }
            return false
        }
        let pendingAudioExists = try audioDirectoryExists(pendingAudioURL)
        let database = root.appending(path: DictationJournalDatabase.filename).path
        if try exists(database) { return true }
        for suffix in ["-journal", "-wal", "-shm"] where try exists(database + suffix) {
            throw StoreError.invalidJournal
        }
        if pendingAudioExists, try !fileManager.contentsOfDirectory(atPath: pendingAudioURL.path).isEmpty {
            throw StoreError.invalidJournal
        }
        return false
    }

    func preparePendingAudio() throws {
        if mkdir(pendingAudioURL.path, 0o700) != 0, errno != EEXIST { throw StoreError.fileSystem }
        guard try audioDirectoryExists(pendingAudioURL) else { throw StoreError.invalidPath }
        try protect(pendingAudioURL, complete: Self.canApplyClassAOnDirectory, excludeBackup: true)
    }

    private func audioDirectoryExists(_ url: URL) throws -> Bool {
        var info = stat()
        if lstat(url.path, &info) != 0 {
            guard errno == ENOENT else { throw StoreError.fileSystem }
            return false
        }
        guard info.st_mode & S_IFMT == S_IFDIR, info.st_uid == geteuid(), info.st_mode & 0o777 == 0o700
        else { throw StoreError.invalidPath }
        return true
    }

    private func hasPublicationAudio(_ url: URL, recording: UUID) throws -> Bool {
        var info = stat()
        if lstat(url.path, &info) != 0 {
            guard errno == ENOENT else { throw StoreError.fileSystem }
            return false
        }
        guard info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1, info.st_uid == geteuid(),
            info.st_mode & 0o777 == 0o600
        else { throw StoreError.invalidPath }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let expected = AudioFile.header(recordingID: recording, noncePrefix: Data(count: 4))
        guard let header = try handle.read(upToCount: expected.count), header.count == expected.count,
            header.dropLast(4) == expected.dropLast(4)
        else { throw StoreError.invalidAudio }
        return true
    }

    /// Older versions sweep Audio and Staging on open. Keep the file outside both until
    /// the primary row exists. After rename even an old open repairs that row by UUID.
    private func finishPublication(id: String, pendingAudioOmitted: Bool) async throws {
        let item = try await read { db -> (String, String)? in
            guard
                let row = try Row.fetchOne(
                    db,
                    sql: """
                        SELECT r.id, r.relative_path FROM dictation_publication p
                        JOIN recording r ON r.subject_id = p.dictation_id AND r.id = p.recording_id
                        WHERE p.dictation_id = ? AND r.subject_kind = 'dictation'
                        """, arguments: [id])
            else { return nil }
            return (row["id"], row["relative_path"])
        }
        if let (recording, path) = item {
            guard let uuid = UUID(uuidString: recording), Self.key(uuid) == recording else {
                throw StoreError.invalidJournal
            }
            let pending = "PendingDictationAudio/\(recording).haloaudio"
            let final = "Audio/\(recording).haloaudio"
            guard path == pending || path == final else { throw StoreError.invalidPath }
            let hasPendingDirectory = try audioDirectoryExists(pendingAudioURL)
            guard hasPendingDirectory != pendingAudioOmitted, try audioDirectoryExists(audioURL)
            else { throw StoreError.invalidPath }
            let source = try fileURL(pending)
            let destination = try fileURL(final)
            let moved = try hasPublicationAudio(destination, recording: uuid)
            if try hasPublicationAudio(source, recording: uuid) {
                guard path == pending, !moved else { throw StoreError.invalidJournal }
                guard renamex_np(source.path, destination.path, UInt32(RENAME_EXCL)) == 0 else {
                    throw StoreError.fileSystem
                }
                #if DEBUG
                    try publicationProbe?(.afterRename)
                #endif
            } else if !moved {
                guard pendingAudioOmitted else { throw StoreError.invalidAudio }
                // The journal copy is durably retired. Retain only a stored transcript,
                // clearing the missing recording's key and completing its exact receipt.
                try await durableWrite { db in
                    try db.execute(
                        sql: "DELETE FROM recording WHERE id = ? AND subject_id = ? AND relative_path = ?",
                        arguments: [recording, id, path])
                    guard db.changesCount == 1 else { throw StoreError.invalidJournal }
                    try db.execute(sql: "DELETE FROM dictation WHERE id = ? AND state != 'done'", arguments: [id])
                    try db.execute(
                        sql: "DELETE FROM dictation_publication WHERE dictation_id = ? AND recording_id = ?",
                        arguments: [id, recording])
                    guard db.changesCount == 1 else { throw StoreError.invalidJournal }
                }
                return
            }
            let directories = pendingAudioOmitted ? [audioURL] : [audioURL, pendingAudioURL]
            for directory in directories {
                let fd = Darwin.open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                guard fd >= 0 else { throw StoreError.fileSystem }
                defer { _ = Darwin.close(fd) }
                guard fsync(fd) == 0 else { throw StoreError.fileSystem }
            }
            if path != final {
                try await durableWrite { db in
                    try db.execute(
                        sql: "UPDATE recording SET relative_path = ? WHERE id = ? AND relative_path = ?",
                        arguments: [final, recording, pending])
                    guard db.changesCount == 1 else { throw StoreError.invalidJournal }
                }
                #if DEBUG
                    try publicationProbe?(.afterPathCommit)
                #endif
            }
        }
        try await retirePublicationReceipt(id: id)
    }
}
