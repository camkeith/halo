import CryptoKit
import Darwin
import Foundation
import GRDB
import HaloCore

/// One dictation journal while it records: the open staging file, its unwrapped key and the samples not yet
/// sealed into a full frame. Lives only inside `LocalStore`.
struct OpenJournal {
    let recordingID: String
    let recordingUUID: UUID
    let relativePath: String
    let handle: FileHandle
    var fileKey: Data
    let noncePrefix: Data
    /// Float32 for a dictation, 16-bit PCM for a meeting track (add-meeting-capture D6).
    var format: AudioFile.SampleFormat = .float32
    var frameIndex: UInt32 = 0
    var pending: [Float] = []
    var journaledSamples = 0
    var bytes: Int
    var failed = false
}

/// How a journal ended: a finished file in `Audio/`, no audio to keep, or a failed write (mostly a full disk) that
/// left the file in `Staging/` with `frames` complete frames and perhaps a partly written one after them. A meeting
/// track keeps those complete frames, as crash recovery does (add-meeting-capture).
enum JournalEnd {
    case audio(recordingID: String, frames: Int, bytes: Int, relativePath: String, samples: Int)
    case noAudio(recordingID: String, relativePath: String)
    case failed(recordingID: String, relativePath: String, frames: Int)
}

/// A recording-state dictation found at open.
private struct InterruptedJournal: Sendable {
    let dictationID: String
    let recordingID: String?
    let relativePath: String?
    let wrappedKey: Data?
}

private struct RecordingInfo: Sendable {
    let id: String
    let audioExpiresAt: String?
    let frameCount: Int
}

extension LocalStore {
    // MARK: Journal

    /// Inserts the dictation (`recording`) and its recording row in one durable commit and opens the staging file.
    /// A nil `expiresAt` keeps the dictation forever. A nil `audioExpiresAt` keeps the audio with the dictation.
    /// The row keeps `timeZone`'s offset at `createdAt` (`tz_offset_min`); no later write changes it.
    public func beginDictationJournal(
        id: UUID, createdAt: Date, language: String?, mode: String?, appName: String?, bundleID: String?,
        expiresAt: Date?, audioExpiresAt: Date?, timeZone: TimeZone = .current
    ) async throws {
        try await journalExclusive("begin") {
            try await self.beginJournalNow(
                id: Self.key(id), createdAt: createdAt, language: language, mode: mode, appName: appName,
                bundleID: bundleID, expiresAt: expiresAt, audioExpiresAt: audioExpiresAt,
                timeZoneOffsetMinutes: timeZone.secondsFromGMT(for: createdAt) / 60)
        }
    }

    /// Buffers samples and seals one synced frame each time a second of audio is complete. After a failed write the
    /// journal stops taking audio; the failure is thrown once.
    public func appendJournal(id: UUID, samples: [Float]) async throws {
        try await journalExclusive("append") {
            try self.appendJournalNow(id: Self.key(id), samples: samples)
        }
    }

    /// Seals the last frame and stores the text with state `done` in one durable commit. An independent journal
    /// keeps audio pending until publication. With no audio (none captured, or a failed write), it keeps the text; after a
    /// failed write its file is unlinked before the commit, so the words have the audio's space.
    public func finishDictationJournal(id: UUID, text: DictationTextFields, discardAudio: Bool = false) async throws {
        try await journalExclusive("finish") {
            try await self.finishJournalNow(id: Self.key(id), text: text, discardAudio: discardAudio)
        }
    }

    /// Finishes the file like `finishDictationJournal` and keeps the dictation `untranscribed` for a later
    /// transcription. After a failed write it keeps the frames written before the failure, as recovery does. With
    /// no audio to keep, the dictation is deleted.
    public func markUntranscribed(id: UUID) async throws {
        try await journalExclusive("untranscribed", lendDuringPreflight: false) {
            try await self.markUntranscribedNow(id: Self.key(id))
        }
    }

    /// Closes the journal if open and deletes the dictation, its recording row and its file.
    public func discardDictation(id: UUID) async throws {
        let key = Self.key(id)
        let needsPrimary = try await journalExclusive("discard", lendDuringPreflight: false) {
            if let journal = self.dictationJournalDatabase {
                if self.publishingDictations.contains(key) { return true }
                let present = try await journal.read { db in
                    try String.fetchOne(db, sql: "SELECT id FROM dictation WHERE id = ?", arguments: [key])
                }
                if present == nil { return true }
            }
            try await self.discardJournalNow(id: key, database: self.dictationJournalDatabase)
            return false
        }
        // Never wait for a publisher while holding the journal FIFO.
        if needsPrimary {
            try await exclusive("discardPublished") {
                guard let journal = self.dictationJournalDatabase else { throw StoreError.notOpen }
                if self.publishingDictations.contains(key) {
                    // A failed transfer can leave either or both copies. Retire the side copy first.
                    let receipt = try await self.read { db in
                        try String.fetchOne(
                            db, sql: "SELECT recording_id FROM dictation_publication WHERE dictation_id = ?",
                            arguments: [key])
                    }
                    if let receipt {
                        let original = try await journal.read { db in
                            try String.fetchOne(
                                db, sql: "SELECT original_recording_id FROM dictation WHERE id = ?", arguments: [key])
                        }
                        guard let recording = UUID(uuidString: receipt), Self.key(recording) == receipt,
                            original == nil || original == receipt
                        else { throw StoreError.invalidJournal }
                    }
                    try await self.discardJournalNow(id: key, database: journal, unlink: receipt == nil)
                    try await self.deleteDictationNow(id: key)
                    if let receipt {
                        // The file rename may have landed before its path update. Both keys are gone now.
                        try self.removeRelative("PendingDictationAudio/\(receipt).haloaudio")
                        try self.removeRelative("Audio/\(receipt).haloaudio")
                        try await self.retirePublicationReceipt(id: key)
                        try await self.requireFullTruncate()
                    }
                    self.publishingDictations.remove(key)
                    return
                }
                try await self.deleteDictationNow(id: key)
            }
        }
    }

    /// Stores how the session settled.
    public func setDictationOutcome(id: UUID, _ outcome: DictationOutcomeCode, fieldGroupID: UUID? = nil) async throws {
        let key = Self.key(id)
        try await journalExclusive("outcome") {
            guard !self.publishingDictations.contains(key) else { throw StoreError.invalidJournal }
            let journal = self.dictationJournalDatabase
            try await self.journalWrite(database: journal, durable: false) { db in
                let group = outcome == .inserted ? fieldGroupID.map(Self.key) : nil
                if journal != nil {
                    guard
                        let row = try Row.fetchOne(
                            db, sql: "SELECT outcome, field_group_id FROM dictation WHERE id = ?", arguments: [key])
                    else { throw StoreError.invalidJournal }
                    if let prior: String = row["outcome"] {
                        guard prior == outcome.rawValue, (row["field_group_id"] as String?) == group else {
                            throw StoreError.invalidJournal
                        }
                        return
                    }
                }
                try db.execute(
                    sql: "UPDATE dictation SET outcome = ?, field_group_id = ? WHERE id = ?",
                    arguments: [outcome.rawValue, group, key])
            }
        }
    }

    // MARK: Reads

    /// Dictations newest first, `limit` at a time, starting after `before`. A live `recording` row and a trashed one
    /// are not listed.
    public func dictationSummaries(before: DictationSummary?, limit: Int) async throws -> [DictationSummary] {
        try await dictationSummaries(before: before, limit: limit, range: nil)
    }

    /// The same paging, bounded to the half-open evidence range.
    public func dictationSummaries(
        before: DictationSummary?, limit: Int, range: DateInterval?
    ) async throws -> [DictationSummary] {
        let cursor = before.map { summary in
            let time = StoreTime.dictationStart(summary.createdAt)
            return (time.second, time.fraction, summary.id)
        }
        return try await exclusive {
            try await self.read { db in
                try Self.summaries(db, cursor: cursor, id: nil, limit: limit, range: range)
            }
        }
    }

    /// Dictations that began inside `interval` (its end excluded), oldest first, for the calendar's dictation lane
    /// (add-calendar-views D7, D29). A live `recording` row is not listed.
    public func dictationSummaries(in interval: DateInterval) async throws -> [DictationSummary] {
        try await exclusive {
            try await self.read { db in
                Array(try Self.summaries(db, cursor: nil, id: nil, limit: -1, range: interval).reversed())
            }
        }
    }

    /// One dictation's list row, or nil when it does not exist, is still recording or is in Trash.
    public func dictationSummary(id: String) async throws -> DictationSummary? {
        try await exclusive {
            try await self.read { db in
                try Self.summaries(db, cursor: nil, id: id, limit: 1).first
            }
        }
    }

    /// `limit` -1 lists every row.
    private static func summaries(
        _ db: Database, cursor: (String, TimeInterval, String)?, id: String?, limit: Int, range: DateInterval? = nil
    ) throws -> [DictationSummary] {
        let shown = LibrarySearch.copyTextSQL("dictation")
        var sql = """
            SELECT id, created_at, created_at_fraction, app_name, audio_ms, state, outcome, recovered, language, engine,
              ai_edit_undone, field_group_id,
              (corrected_text IS NOT NULL) AS corrected,
              (cleaned_text IS NOT NULL AND cleaned_text != raw_text
                AND trim(cleaned_text, \(LibrarySearch.spacesAndLines)) != '') AS cleaned_differs,
              substr(\(shown), 1, 200) AS preview,
              (\(shown) != '') AS has_copy_text,
              (\(shown) = raw_text) AS shown_equals_raw,
              EXISTS (
                SELECT 1 FROM recording
                WHERE subject_kind = 'dictation' AND subject_id = dictation.id AND frame_count > 0
              ) AS has_audio
            FROM dictation
            WHERE state != 'recording' AND trashed_at IS NULL
            """
        var arguments: StatementArguments = []
        if let range {
            sql += " AND created_at >= ? AND created_at < ?"
            arguments += [StoreTime.string(from: range.start), StoreTime.string(from: range.end)]
        }
        if let cursor {
            sql += " AND (created_at, created_at_fraction, id) < (?, ?, ?)"
            arguments += [cursor.0, cursor.1, cursor.2]
        }
        if let id {
            sql += " AND id = ?"
            arguments += [id]
        }
        sql += " ORDER BY created_at DESC, created_at_fraction DESC, id DESC LIMIT ?"
        arguments += [limit]
        return try Row.fetchAll(db, sql: sql, arguments: arguments).map { row in
            let createdAt = try dictationStartDate(row)
            let state: String = row["state"]
            let outcome: String? = row["outcome"]
            let recovered: Int = row["recovered"]
            let equal: Int = row["shown_equals_raw"]
            let audio: Int = row["has_audio"]
            let differs: Int = row["cleaned_differs"]
            let undone: Int = row["ai_edit_undone"]
            let corrected: Int = row["corrected"]
            let hasCopyText: Int = row["has_copy_text"]
            return DictationSummary(
                id: row["id"], createdAt: createdAt, preview: row["preview"], appName: row["app_name"],
                audioMilliseconds: row["audio_ms"], state: DictationState(rawValue: state) ?? .done,
                outcome: outcome.flatMap(DictationOutcomeCode.init(rawValue:)), recovered: recovered == 1,
                shownEqualsRaw: equal == 1, language: row["language"], engine: row["engine"],
                hasAudio: audio == 1, cleanedDiffers: differs == 1, aiEditUndone: undone == 1,
                corrected: corrected == 1, hasCopyText: hasCopyText == 1,
                fieldGroupID: (row["field_group_id"] as String?).flatMap(UUID.init(uuidString:)))
        }
    }

    /// One dictation with every field, or nil when it does not exist.
    public func dictation(id: String) async throws -> DictationRecord? {
        try await exclusive {
            try await self.read { try Self.dictationRecord($0, id: id) }
        }
    }

    private static func dictationRecord(_ db: Database, id: String) throws -> DictationRecord? {
        guard let row = try Row.fetchOne(db, sql: "SELECT * FROM dictation WHERE id = ?", arguments: [id])
        else { return nil }
        let recording = try Row.fetchOne(
            db,
            sql: """
                SELECT id, audio_expires_at, frame_count FROM recording
                WHERE subject_kind = 'dictation' AND subject_id = ?
                ORDER BY created_at DESC, id DESC LIMIT 1
                """,
            arguments: [id]
        ).map {
            RecordingInfo(id: $0["id"], audioExpiresAt: $0["audio_expires_at"], frameCount: $0["frame_count"])
        }
        return try Self.record(row, recording: recording, replacements: Self.replacements(db, id: id))
    }

    /// A History barrier needs the exact session even while Vault holds the primary gate. The
    /// journal FIFO excludes discard, claim and side retirement. A committed receipt makes the
    /// library authoritative even if its row was subsequently removed.
    public func historyDictation(id: String, verifyingRetryAudio: Bool) async throws -> DictationRecord? {
        if let journal = dictationJournalDatabase {
            return try await journalExclusive("historyRead") {
                let pending = try await journal.read { try Self.dictationRecord($0, id: id) }
                var useJournal = pending != nil
                if useJournal, self.publishingDictations.contains(id) {
                    useJournal = try await self.read { db in
                        try String.fetchOne(
                            db, sql: "SELECT recording_id FROM dictation_publication WHERE dictation_id = ?",
                            arguments: [id]) == nil
                    }
                }
                if useJournal {
                    return try await self.checkedHistoryRecord(
                        pending, journal: journal, verifyingRetryAudio: verifyingRetryAudio)
                }
                let record = try await self.read { try Self.visibleHistoryRecord($0, id: id) }
                let checked = try await self.checkedHistoryRecord(
                    record, journal: nil, verifyingRetryAudio: verifyingRetryAudio)
                if verifyingRetryAudio, let checked {
                    // Primary deletion and audio expiry can commit while the file is being authenticated.
                    let current = try await self.read { try Self.visibleHistoryRecord($0, id: id) }
                    guard current == checked else { return nil }
                }
                return checked
            }
        }
        return try await exclusive {
            let record = try await self.read { try Self.dictationRecord($0, id: id) }
            return try await self.checkedHistoryRecord(record, journal: nil, verifyingRetryAudio: verifyingRetryAudio)
        }
    }

    private static func visibleHistoryRecord(_ db: Database, id: String) throws -> DictationRecord? {
        guard
            try String.fetchOne(
                db, sql: "SELECT id FROM dictation WHERE id = ? AND trashed_at IS NULL", arguments: [id]) != nil
        else { return nil }
        return try dictationRecord(db, id: id)
    }

    private func checkedHistoryRecord(
        _ record: DictationRecord?, journal: DictationJournalDatabase?, verifyingRetryAudio: Bool
    ) async throws -> DictationRecord? {
        guard verifyingRetryAudio else { return record }
        guard let record, record.state == .untranscribed, record.hasAudio, !record.audioUnreadable,
            let recordingID = record.recordingID,
            try await !readSamplesNow(recordingID: recordingID, journal: journal).isEmpty
        else { return nil }
        return record
    }

    /// Recovered dictations still waiting for text whose audio can be read, oldest first. A dictation the owner moved
    /// to Trash is not transcribed (add-trash-everywhere D3).
    public func recoveredDictationIDs() async throws -> [String] {
        try await exclusive {
            try await self.read { db in
                try String.fetchAll(
                    db,
                    sql: """
                        SELECT d.id FROM dictation d
                        WHERE d.recovered = 1 AND d.state = 'untranscribed' AND d.trashed_at IS NULL
                          AND EXISTS (
                            SELECT 1 FROM recording r
                            WHERE r.subject_kind = 'dictation' AND r.subject_id = d.id AND r.frame_count > 0)
                        ORDER BY d.created_at, d.id
                        """)
            }
        }
    }

    /// Dictations, not recording, created at or before `date`: what a retention window ending there deletes.
    public func dictationCount(createdBefore date: Date) async throws -> Int {
        let stamp = StoreTime.string(from: date)
        return try await exclusive {
            try await self.reconcileDictationJournals(includeStale: true)
            let live = self.liveJournalIDs
            return try await self.read { db in
                try Int.fetchOne(
                    db, sql: "SELECT COUNT(*) FROM dictation WHERE created_at <= ? AND \(Self.notLive("id", live))",
                    arguments: [stamp] + StatementArguments(live)) ?? 0
            }
        }
    }

    /// Transcribed dictations created at or before `date` that still have audio: what an audio window ending there
    /// deletes. Untranscribed audio stays with its dictation.
    public func dictationAudioCount(createdBefore date: Date) async throws -> Int {
        let stamp = StoreTime.string(from: date)
        return try await exclusive {
            try await self.reconcileDictationJournals()
            return try await self.read { db in
                try Int.fetchOne(
                    db,
                    sql: """
                        SELECT COUNT(DISTINCT d.id) FROM dictation d
                        JOIN recording r ON r.subject_kind = 'dictation' AND r.subject_id = d.id
                        WHERE d.state = 'done' AND d.created_at <= ?
                        """,
                    arguments: [stamp]) ?? 0
            }
        }
    }

    // MARK: Retention

    /// Recomputes every settled dictation's windows from its `created_at`, then runs the sweep. Only rows whose window
    /// changes are written, so an unchanged setting does not re-index every dictation's text. A nil `keepSeconds`
    /// keeps dictations forever. `audioSeconds` is the audio window of transcribed dictations (nil keeps audio with
    /// the dictation); with `untilTranscribed` their audio is deleted now instead. Untranscribed audio always stays
    /// with its dictation so it can still be transcribed. A `recording` dictation is never touched.
    public func applyDictationRetention(
        keepSeconds: TimeInterval?, audioSeconds: TimeInterval?, untilTranscribed: Bool, at instant: Date
    ) async throws {
        let keep = keepSeconds.map { "+\(Int($0.rounded())) seconds" }
        let audio = untilTranscribed ? nil : audioSeconds.map { "+\(Int($0.rounded())) seconds" }
        let stamp = StoreTime.string(from: instant)
        try await exclusive {
            try await self.reconcileDictationJournals(includeStale: true)
            let live = self.liveJournalIDs
            try await self.write { db in
                let keepWindow = """
                    CASE WHEN ? IS NULL THEN ? ELSE strftime('%Y-%m-%dT%H:%M:%SZ', created_at, ?) END
                    """
                try db.execute(
                    sql: """
                        UPDATE dictation SET expires_at = \(keepWindow)
                        WHERE expires_at IS NOT (\(keepWindow)) AND \(Self.notLive("id", live))
                        """,
                    arguments: [keep, StoreTime.forever, keep, keep, StoreTime.forever, keep]
                        + StatementArguments(live))
                let audioWindow = """
                    (SELECT CASE
                      WHEN d.state != 'done' THEN NULL
                      WHEN ? THEN ?
                      WHEN ? IS NULL THEN NULL
                      ELSE strftime('%Y-%m-%dT%H:%M:%SZ', d.created_at, ?) END
                    FROM dictation d WHERE d.id = recording.subject_id)
                    """
                try db.execute(
                    sql: """
                        UPDATE recording SET audio_expires_at = \(audioWindow)
                        WHERE subject_kind = 'dictation'
                          AND subject_id IN (SELECT id FROM dictation WHERE state != 'recording')
                          AND audio_expires_at IS NOT \(audioWindow)
                        """,
                    arguments: [untilTranscribed, stamp, audio, audio, untilTranscribed, stamp, audio, audio])
            }
            try await self.retainNow(at: instant, reconciled: true)
        }
    }

    // MARK: Updates

    /// Stores the first transcription of an `untranscribed` dictation (recovered or not) and marks it `done`; a
    /// recovered one settles as `recovered`. False, with nothing written, when the dictation is no longer
    /// untranscribed (another pass stored its text first). The audio window starts now that the dictation has text:
    /// `audioExpiresAt` (nil keeps the audio with the dictation), and audio already past it is shredded at once, so
    /// "Until transcribed" audio does not outlive the transcription.
    @discardableResult
    public func setDictationText(id: String, fields: DictationTextFields, audioExpiresAt: Date?) async throws -> Bool {
        let audioExpires = audioExpiresAt.map { StoreTime.string(from: $0) }
        return try await exclusive {
            let stored = try await self.write { db -> Bool in
                try db.execute(
                    sql: """
                        UPDATE dictation SET
                          raw_text = ?, cleaned_text = ?, cleanup_model = ?, cleanup_ms = ?, ai_edit_undone = 0,
                          engine = ?, language = COALESCE(?, language), audio_ms = COALESCE(?, audio_ms),
                          decode_ms = ?, speech_ms = ?, word_count = ?, state = 'done', corrected_text = NULL,
                          outcome = CASE WHEN recovered = 1 THEN 'recovered' ELSE outcome END
                        WHERE id = ? AND state = 'untranscribed'
                        """,
                    arguments: Self.textArguments(fields) + [id])
                guard db.changesCount > 0 else { return false }
                try Self.storeReplacements(db, id: id, fields.replacements)
                try db.execute(
                    sql:
                        "UPDATE recording SET audio_expires_at = ? WHERE subject_kind = 'dictation' AND subject_id = ?",
                    arguments: [audioExpires, id])
                return true
            }
            let now = Date()
            if stored, let audioExpiresAt, audioExpiresAt <= now { try await self.retainNow(at: now) }
            return stored
        }
    }

    /// Replaces the text with a retry's, keeping the whole current transcript as the previous one so the retry never
    /// destroys words: the raw and cleaned text, the cleanup model and time, the Undo AI Edit choice, the corrected
    /// text, the engine, the decode time and the replacement log. The retry's replacement log becomes the current one
    /// and it has no corrected text (add-personalization D23).
    public func retryDictation(id: String, fields: DictationTextFields) async throws {
        try await exclusive {
            try await self.write { db in
                try db.execute(
                    sql: """
                        UPDATE dictation SET
                          previous_text = raw_text, previous_cleaned_text = cleaned_text,
                          previous_cleanup_model = cleanup_model, previous_cleanup_ms = cleanup_ms,
                          previous_ai_edit_undone = ai_edit_undone, previous_corrected_text = corrected_text,
                          previous_engine = engine, previous_decode_ms = decode_ms,
                          previous_speech_ms = speech_ms, previous_word_count = word_count,
                          raw_text = ?, cleaned_text = ?, cleanup_model = ?, cleanup_ms = ?, ai_edit_undone = 0,
                          engine = ?, language = COALESCE(?, language), audio_ms = COALESCE(?, audio_ms),
                          decode_ms = ?, speech_ms = ?, word_count = ?, corrected_text = NULL
                        WHERE id = ? AND state = 'done'
                        """,
                    arguments: Self.textArguments(fields) + [id])
                guard db.changesCount > 0 else { throw StoreError.invalidJournal }
                let replaced = try Self.replacements(db, id: id)
                try Self.storeReplacements(db, id: id, replaced, in: .previous)
                try Self.storeReplacements(db, id: id, fields.replacements)
            }
        }
    }

    /// Swaps the current and previous transcripts, every field `retryDictation` keeps and the replacement logs, so
    /// the dictation shows exactly what it showed before the retry. A swap is its own inverse. A previous transcript
    /// kept before v6 has only its raw words, which it shows as before. False when there is no previous transcript.
    @discardableResult
    public func restorePreviousTranscript(id: String) async throws -> Bool {
        try await exclusive {
            try await self.write { db in
                // Every right-hand side reads the row as it was, so one statement swaps.
                try db.execute(
                    sql: """
                        UPDATE dictation SET
                          raw_text = previous_text, previous_text = raw_text,
                          cleaned_text = COALESCE(previous_cleaned_text, previous_text),
                          previous_cleaned_text = cleaned_text,
                          cleanup_model = previous_cleanup_model, previous_cleanup_model = cleanup_model,
                          cleanup_ms = previous_cleanup_ms, previous_cleanup_ms = cleanup_ms,
                          ai_edit_undone = previous_ai_edit_undone, previous_ai_edit_undone = ai_edit_undone,
                          corrected_text = previous_corrected_text, previous_corrected_text = corrected_text,
                          engine = previous_engine, previous_engine = engine,
                          decode_ms = previous_decode_ms, previous_decode_ms = decode_ms,
                          speech_ms = previous_speech_ms, previous_speech_ms = speech_ms,
                          word_count = previous_word_count, previous_word_count = word_count
                        WHERE id = ? AND previous_text IS NOT NULL
                        """,
                    arguments: [id])
                guard db.changesCount > 0 else { return false }
                let current = try Self.replacements(db, id: id)
                let previous = try Self.replacements(db, id: id, in: .previous)
                try Self.storeReplacements(db, id: id, previous)
                try Self.storeReplacements(db, id: id, current, in: .previous)
                return true
            }
        }
    }

    public func setAIEditUndone(id: String, _ undone: Bool) async throws {
        try await exclusive {
            try await self.write { db in
                try db.execute(
                    sql: "UPDATE dictation SET ai_edit_undone = ? WHERE id = ?", arguments: [undone ? 1 : 0, id])
            }
        }
    }

    /// Stores the text saved by Correct… (add-personalization D11). It becomes the shown text; nil puts back the text
    /// without a correction (Edit › Undo of the first Correct…).
    public func setCorrectedText(id: String, text: String?) async throws {
        try await exclusive {
            try await self.write { db in
                try db.execute(
                    sql: "UPDATE dictation SET corrected_text = ? WHERE id = ? AND state = 'done'",
                    arguments: [text, id])
                guard db.changesCount > 0 else { throw StoreError.invalidJournal }
            }
        }
    }

    /// Undoes one live replacement in the kept text (D10), in one transaction: that occurrence of the replacement in
    /// the shown text becomes the original words, the row is marked undone, later live rows with the same
    /// replacement move back one occurrence, the pair is tombstoned (not for a snippet) and the new shown text is
    /// stored as the corrected text. Returns the new shown text, or nil when there is no live row.
    public func undoReplacement(dictationID: String, ordinal: Int, at time: Date = Date()) async throws -> String? {
        let stamp = StoreTime.string(from: time)
        return try await exclusive {
            try await self.write { db -> String? in
                guard
                    let dictation = try Row.fetchOne(
                        db, sql: "SELECT * FROM dictation WHERE id = ? AND state = 'done'", arguments: [dictationID])
                else { return nil }
                let replacements = try Self.replacements(db, id: dictationID)
                guard let target = replacements.first(where: { $0.ordinal == ordinal }), !target.undone else {
                    return nil
                }
                let shown = try Self.record(dictation, recording: nil, replacements: replacements).shownText
                let text = Self.replacing(
                    occurrence: target.occurrence, of: target.replacement, in: shown, with: target.original)
                try db.execute(
                    sql: "UPDATE dictation_replacement SET undone = 1 WHERE dictation_id = ? AND ordinal = ?",
                    arguments: [dictationID, ordinal])
                try db.execute(
                    sql: """
                        UPDATE dictation_replacement SET occurrence = occurrence - 1
                        WHERE dictation_id = ? AND undone = 0 AND replacement = ? AND occurrence > ?
                        """,
                    arguments: [dictationID, target.replacement, target.occurrence])
                if target.kind != .snippet {
                    try Self.insertTombstone(db, span: target.original, term: target.replacement, stamp: stamp)
                }
                if text != shown {
                    try db.execute(
                        sql: "UPDATE dictation SET corrected_text = ? WHERE id = ?", arguments: [text, dictationID])
                }
                return text
            }
        }
    }

    /// A dictation's replacement state before a replacement Undo, so Edit › Undo can put it back (D10): the corrected
    /// text, each row's undone flag and occurrence, and which of its pairs were already tombstoned.
    public struct ReplacementMark: Sendable, Equatable {
        struct Row: Sendable, Equatable {
            let undone: Bool
            let occurrence: Int
        }

        public let dictationID: String
        let correctedText: String?
        /// By ordinal.
        let rows: [Int: Row]
        let tombstoned: Set<TombstonePair>
    }

    /// Reads the mark `restoreReplacements` puts back; nil for a missing or unfinished dictation.
    public func replacementMark(dictationID: String) async throws -> ReplacementMark? {
        try await withDatabase { db -> ReplacementMark? in
            guard
                let dictation = try Row.fetchOne(
                    db, sql: "SELECT corrected_text FROM dictation WHERE id = ? AND state = 'done'",
                    arguments: [dictationID])
            else { return nil }
            let replacements = try Self.replacements(db, id: dictationID)
            var tombstoned: Set<TombstonePair> = []
            for pair in Self.tombstonePairs(replacements) where try Self.isTombstoned(db, pair) {
                tombstoned.insert(pair)
            }
            return ReplacementMark(
                dictationID: dictationID, correctedText: dictation["corrected_text"],
                rows: Dictionary(
                    uniqueKeysWithValues: replacements.map {
                        ($0.ordinal, ReplacementMark.Row(undone: $0.undone, occurrence: $0.occurrence))
                    }),
                tombstoned: tombstoned)
        }
    }

    /// Puts a dictation's replacements back as `mark` read them, in one transaction: the corrected text, each row's
    /// undone flag and occurrence, and no tombstone for its pairs that was not there then. Returns the shown text, or
    /// nil when the dictation is gone.
    public func restoreReplacements(_ mark: ReplacementMark) async throws -> String? {
        try await exclusive {
            try await self.write { db -> String? in
                try db.execute(
                    sql: "UPDATE dictation SET corrected_text = ? WHERE id = ? AND state = 'done'",
                    arguments: [mark.correctedText, mark.dictationID])
                guard db.changesCount > 0 else { return nil }
                for (ordinal, row) in mark.rows {
                    try db.execute(
                        sql: """
                            UPDATE dictation_replacement SET undone = ?, occurrence = ?
                            WHERE dictation_id = ? AND ordinal = ?
                            """,
                        arguments: [row.undone ? 1 : 0, row.occurrence, mark.dictationID, ordinal])
                }
                let replacements = try Self.replacements(db, id: mark.dictationID)
                for pair in Self.tombstonePairs(replacements) where !mark.tombstoned.contains(pair) {
                    try db.execute(
                        sql: "DELETE FROM vocabulary_tombstone WHERE span_folded = ? AND term_folded = ?",
                        arguments: [pair.spanFold, pair.termFold])
                }
                guard
                    let dictation = try Row.fetchOne(
                        db, sql: "SELECT * FROM dictation WHERE id = ?", arguments: [mark.dictationID])
                else { return nil }
                return try Self.record(dictation, recording: nil, replacements: replacements).shownText
            }
        }
    }

    /// The tombstone pairs a replacement Undo writes for these rows: every kind but a snippet (D10).
    private static func tombstonePairs(_ replacements: [StoredReplacement]) -> Set<TombstonePair> {
        Set(
            replacements.filter { $0.kind != .snippet }.compactMap { row in
                let pair = TombstonePair(spanFold: TermFold.key(row.original), termFold: TermFold.key(row.replacement))
                return pair.spanFold.isEmpty || pair.termFold.isEmpty ? nil : pair
            })
    }

    private static func isTombstoned(_ db: Database, _ pair: TombstonePair) throws -> Bool {
        try Bool.fetchOne(
            db,
            sql: """
                SELECT EXISTS (
                  SELECT 1 FROM vocabulary_tombstone
                  WHERE span_folded = ? AND term_folded = ? AND trashed_at IS NULL
                )
                """,
            arguments: [pair.spanFold, pair.termFold]) ?? false
    }

    // MARK: Trash (add-trash-everywhere D2 to D4)

    /// Moves settled dictations to Trash in one journaled change set: they leave the lists and search, and keep their
    /// text and encrypted audio until Put Back, Delete Now, Empty Trash, the 30-day purge or their own retention
    /// window. Nil, with nothing written, when none could move (already in Trash, recording or gone).
    @discardableResult
    public func trashDictations(ids: [String], at time: Date) async throws -> DictationTrashResult? {
        let stamp = StoreTime.string(from: time)
        return try await exclusive {
            try await self.reconcileDictationJournals(ids: Set(ids))
            return try await self.write { db in
                try ChangeJournal.trashDictations(db, ids: ids, createdAt: stamp).map {
                    DictationTrashResult(changeSetID: $0.setID, count: $0.count)
                }
            }
        }
    }

    /// Settings › Privacy › Delete All Dictations, Move to Trash: every settled dictation not in Trash yet, in one
    /// change set. Nil when there is none.
    @discardableResult
    public func trashAllDictations(at time: Date) async throws -> DictationTrashResult? {
        let stamp = StoreTime.string(from: time)
        return try await exclusive {
            try await self.reconcileDictationJournals()
            return try await self.write { db in
                let ids = try String.fetchAll(
                    db,
                    sql: """
                        SELECT id FROM dictation WHERE state != 'recording' AND trashed_at IS NULL
                        ORDER BY created_at DESC, id DESC
                        """)
                return try ChangeJournal.trashDictations(db, ids: ids, createdAt: stamp).map {
                    DictationTrashResult(changeSetID: $0.setID, count: $0.count)
                }
            }
        }
    }

    /// Put Back: returns trashed dictations to the lists with their text and whatever audio their windows kept, in
    /// one change set. Nil when none was in Trash.
    @discardableResult
    public func restoreDictations(ids: [String], at time: Date) async throws -> DictationTrashResult? {
        let stamp = StoreTime.string(from: time)
        return try await exclusive {
            try await self.reconcileDictationJournals(ids: Set(ids))
            return try await self.write { db in
                try ChangeJournal.restoreDictations(db, ids: ids, createdAt: stamp).map {
                    DictationTrashResult(changeSetID: $0.setID, count: $0.count)
                }
            }
        }
    }

    /// Erase Immediately: deletes every dictation and its audio, those in Trash included, except a live `recording`
    /// journal. Publishes the exact committed IDs before cleanup, even if a later checkpoint or unlink throws.
    @discardableResult public func deleteAllDictations(
        onCommit: (@MainActor @Sendable (Set<String>) -> Void)? = nil
    ) async throws -> Set<String> {
        try await exclusive {
            try await self.reconcileDictationJournals(includeStale: true)
            let live = self.liveJournalIDs
            let recordings = Self.notLive("subject_id", live)
            let dictations = Self.notLive("id", live)
            return try await self.shred(
                pathsSQL: """
                    SELECT relative_path FROM recording
                    WHERE subject_kind = 'dictation' AND \(recordings)
                    """,
                arguments: StatementArguments(live), onCommit: onCommit
            ) { db in
                try db.execute(
                    sql: "DELETE FROM recording WHERE subject_kind = 'dictation' AND \(recordings)",
                    arguments: StatementArguments(live))
                try LearnedSources.willDelete(
                    db,
                    dictationIDs: try String.fetchAll(
                        db, sql: "SELECT id FROM dictation WHERE \(dictations)", arguments: StatementArguments(live)),
                    erasing: true, at: StoreTime.string(from: Date()))
                let ids = try String.fetchAll(
                    db, sql: "DELETE FROM dictation WHERE \(dictations) RETURNING id",
                    arguments: StatementArguments(live))
                return Set(ids)
            }
        }
    }

    /// The dictations recording right now: their journal is open in this process. Every other `recording` row is
    /// stale, left by a recovery or a finish that could not write its file (#176), and Delete All and retention
    /// treat it as any other dictation. Independent sessions begun after reconciliation remain
    /// outside the primary transaction until the gate is released.
    var liveJournalIDs: [String] { Array(openJournals.keys) }

    /// A condition true when `column` is not one of `live`, whose ids bind to its placeholders in order.
    static func notLive(_ column: String, _ live: [String]) -> String {
        live.isEmpty ? "1" : "\(column) NOT IN (\(Array(repeating: "?", count: live.count).joined(separator: ",")))"
    }

    // MARK: Journal internals

    private func journalWrite(
        database: DictationJournalDatabase?, durable: Bool = true,
        _ updates: @Sendable (Database) throws -> Void
    ) async throws {
        if let database {
            try await database.write(updates)
        } else if durable {
            try await durableWrite(updates)
        } else {
            try await write(updates)
        }
    }

    private func discardJournalNow(id: String, database: DictationJournalDatabase?, unlink: Bool = true) async throws {
        guard let database else {
            try await deleteDictationNow(id: id)
            return
        }
        closeJournal(id)
        let recordingID = try await database.write { db in
            let recordingID = try String.fetchOne(
                db, sql: "SELECT id FROM recording WHERE subject_id = ?", arguments: [id])
            // Cascades to the wrapped recording key and any replacements in this transaction.
            try db.execute(sql: "DELETE FROM dictation WHERE id = ?", arguments: [id])
            return recordingID
        }
        if unlink, let recordingID {
            try removeRelative("PendingDictationAudio/\(recordingID).haloaudio")
        }
    }

    private func beginJournalNow(
        id: String, createdAt: Date, language: String?, mode: String?, appName: String?, bundleID: String?,
        expiresAt: Date?, audioExpiresAt: Date?, timeZoneOffsetMinutes: Int
    ) async throws {
        guard let audioKey else { throw StoreError.notOpen }
        guard openJournals[id] == nil, !publishingDictations.contains(id) else { throw StoreError.invalidJournal }
        if dictationJournalDatabase != nil {
            // The journal FIFO protects the claim. A WAL reader can see prior publications
            // without queueing behind an admitted Vault writer or staging a duplicate file.
            let published = try await read { db in
                try String.fetchOne(db, sql: "SELECT id FROM dictation WHERE id = ?", arguments: [id])
            }
            guard published == nil else { throw StoreError.invalidJournal }
        }
        let recordingID = Self.newID()
        guard let recordingUUID = UUID(uuidString: recordingID) else { throw StoreError.fileSystem }
        var fileKey = try randomBytes(32)
        var opened = false
        defer { if !opened { fileKey.resetBytes(in: 0..<fileKey.count) } }
        let prefix = try randomBytes(4)
        let directory = dictationJournalDatabase == nil ? "Staging" : "PendingDictationAudio"
        let relative = "\(directory)/\(recordingID).haloaudio"
        let staging = try fileURL(relative)
        let header = AudioFile.header(recordingID: recordingUUID, noncePrefix: prefix)
        do {
            try header.write(to: staging, options: [.atomic])
        } catch {
            throw Self.journalFileFailure(error)
        }
        try setMode(0o600, at: staging)
        let wrapped = try wrap(fileKey: fileKey, audioKey: audioKey)
        let start = StoreTime.dictationStart(createdAt)
        let expires = expiresAt.map { StoreTime.string(from: $0) } ?? StoreTime.forever
        let audioExpires = audioExpiresAt.map { StoreTime.string(from: $0) }
        let headerBytes = header.count
        do {
            try await journalWrite(database: dictationJournalDatabase) { db in
                let time = try self.dictationStartInsert(in: db, start: start)
                // A test can open a store stopped before v8-speech-timing, which has no offset column.
                let hasOffset = try db.columns(in: "dictation").contains { $0.name == "tz_offset_min" }
                if hasOffset {
                    try db.execute(
                        literal: """
                            INSERT INTO dictation (
                              id, \(time.columns), expires_at, bundle_id, raw_text, cleaned_text, state, language,
                              mode, app_name, tz_offset_min
                            ) VALUES (
                              \(id), \(time.values), \(expires), \(bundleID), '', NULL, 'recording', \(language),
                              \(mode), \(appName), \(timeZoneOffsetMinutes)
                            )
                            """)
                } else {
                    try db.execute(
                        literal: """
                            INSERT INTO dictation (
                              id, \(time.columns), expires_at, bundle_id, raw_text, cleaned_text, state, language,
                              mode, app_name
                            ) VALUES (
                              \(id), \(time.values), \(expires), \(bundleID), '', NULL, 'recording', \(language),
                              \(mode), \(appName)
                            )
                            """)
                }
                try db.execute(
                    sql: """
                        INSERT INTO recording (
                          id, subject_kind, subject_id, created_at, audio_expires_at,
                          sample_rate, channel_count, frame_count, byte_count, relative_path, wrapped_file_key
                        ) VALUES (?, 'dictation', ?, ?, ?, ?, 1, 0, ?, ?, ?)
                        """,
                    arguments: [
                        recordingID, id, start.second, audioExpires, SpeechAudioFormat.sampleRate, headerBytes,
                        relative,
                        wrapped,
                    ])
            }
        } catch {
            try? removeRelative(relative)
            HaloLog.store.notice("history journal failed reason=database")
            throw error
        }
        let handle: FileHandle
        do {
            handle = try FileHandle(forWritingTo: staging)
            try handle.seekToEnd()
        } catch {
            let failure = Self.journalFileFailure(error)
            try await discardJournalNow(id: id, database: dictationJournalDatabase)
            throw failure
        }
        openJournals[id] = OpenJournal(
            recordingID: recordingID, recordingUUID: recordingUUID, relativePath: relative, handle: handle,
            fileKey: fileKey, noncePrefix: prefix, bytes: headerBytes)
        opened = true
        HaloLog.store.notice("history journal open")
    }

    /// `log` is the line's first word: `history` for dictations, `meeting` for meeting tracks.
    func appendJournalNow(id: String, samples: [Float], log: String = "history") throws {
        guard var journal = openJournals.removeValue(forKey: id) else { throw StoreError.invalidJournal }
        defer { openJournals[id] = journal }
        if journal.failed { return }
        journal.pending.append(contentsOf: samples)
        journal.journaledSamples += samples.count
        do {
            while journal.pending.count >= AudioFile.samplesPerFrame {
                try Self.writeFrame(
                    &journal, samples: Array(journal.pending.prefix(AudioFile.samplesPerFrame)),
                    writer: journalFrameWriter)
                journal.pending.removeFirst(AudioFile.samplesPerFrame)
            }
        } catch {
            // The file stays: if the app stops before the words commit, the next open recovers the frames written
            // before the failure (the app hands the words to history before it inserts, but history commits them
            // later, so a cut-off journal's words may or may not have reached a text field). The finish of
            // dictation words unlinks it before their commit (QA RES-2).
            journal.failed = true
            try? journal.handle.close()
            throw recordJournalFailure(error, log: log)
        }
    }

    /// Logs a journal frame failure through `journalFileFailure` and keeps it as `lastJournalFailure`. `log` is the
    /// line's first word: `history` for dictations, `meeting` for meeting tracks.
    private func recordJournalFailure(_ error: any Error, log: String = "history") -> StoreError {
        let failure = Self.journalFileFailure(error, log: log)
        lastJournalFailure = failure
        return failure
    }

    /// Logs a journal file failure and returns the error to throw: `diskFull` for a full disk, else `fileSystem`.
    static func journalFileFailure(_ error: any Error, log: String = "history") -> StoreError {
        let failure: StoreError = StoreError.isDiskFull(error) ? .diskFull : .fileSystem
        HaloLog.store.notice("\(log, privacy: .public) journal failed reason=\(failure.reason, privacy: .public)")
        return failure
    }

    private func finishJournalNow(id: String, text: DictationTextFields, discardAudio: Bool) async throws {
        let end = try endJournal(id)
        if case .failed(_, let relativePath, _) = end {
            // A failed write is mostly a full disk: give the audio's space back before the words' commit, so they
            // still fit (QA RES-2, #176). Unlink, because on a full APFS volume a truncate fails with ENOSPC and
            // keeps the blocks. This is the one file unlinked before its commit; the ciphertext only goes sooner.
            // If the commit then fails, the next open deletes the cut-off journal, as it does any journal with no
            // audio.
            try? removeRelative(relativePath)
        }
        var fields = text
        if case .audio(_, _, _, _, let samples) = end, fields.audioMilliseconds == nil {
            fields.audioMilliseconds = Self.milliseconds(samples)
        }
        let arguments = Self.textArguments(fields) + [id]
        let withoutTiming: StatementArguments = [
            fields.rawText, fields.cleanedText ?? fields.rawText, fields.cleanupModel, fields.cleanupMilliseconds,
            fields.engine, fields.language, fields.audioMilliseconds, fields.decodeMilliseconds, id,
        ]
        let finished = fields
        // Until Transcribed retires this wrapped key in the very commit that makes the text durable.
        let retained: JournalEnd
        if discardAudio, case .audio(let recordingID, _, _, let path, _) = end {
            retained = .noAudio(recordingID: recordingID, relativePath: path)
        } else {
            retained = end
        }
        try await journalWrite(database: dictationJournalDatabase) { db in
            try Self.storeEnd(db, retained)
            // A test can finish a journal in a store stopped before v8-speech-timing.
            let hasTiming = try db.columns(in: "dictation").contains { $0.name == "speech_ms" }
            if hasTiming {
                try db.execute(
                    sql: """
                        UPDATE dictation SET
                          raw_text = ?, cleaned_text = ?, cleanup_model = ?, cleanup_ms = ?, ai_edit_undone = 0,
                          engine = ?, language = COALESCE(?, language), audio_ms = COALESCE(?, audio_ms),
                          decode_ms = ?, speech_ms = ?, word_count = ?, state = 'done'
                        WHERE id = ?
                        """,
                    arguments: arguments)
            } else {
                try db.execute(
                    sql: """
                        UPDATE dictation SET
                          raw_text = ?, cleaned_text = ?, cleanup_model = ?, cleanup_ms = ?, ai_edit_undone = 0,
                          engine = ?, language = COALESCE(?, language), audio_ms = COALESCE(?, audio_ms),
                          decode_ms = ?, state = 'done'
                        WHERE id = ?
                        """,
                    arguments: withoutTiming)
            }
            try Self.storeReplacements(db, id: id, finished.replacements)
        }
        try await settleNoAudio(retained, database: dictationJournalDatabase)
        if case .audio(_, let frames, _, _, _) = retained {
            HaloLog.store.notice("history journal finish frames=\(frames, privacy: .public)")
        }
    }

    private func markUntranscribedNow(id: String) async throws {
        let end = try endJournal(id)
        if case .failed(_, _, let frames) = end, frames > 0 {
            // No words to commit, so the audio's space is not needed: keep the frames written before the failure,
            // cutting a partly written one, as recovery would (#176). If a file step fails here too, the row stays
            // `recording` and the next open recovers it.
            guard let audioKey else { throw StoreError.notOpen }
            if let item = try await interruptedJournals(dictationID: id, database: dictationJournalDatabase).first {
                _ = try await recoverJournal(
                    item, audioKey: audioKey, recovered: false, database: dictationJournalDatabase)
            }
            return
        }
        guard case .audio(_, let frames, _, _, let samples) = end else {
            try await discardJournalNow(id: id, database: dictationJournalDatabase)
            return
        }
        let milliseconds = Self.milliseconds(samples)
        try await journalWrite(database: dictationJournalDatabase) { db in
            try Self.storeEnd(db, end)
            try db.execute(
                sql: "UPDATE dictation SET state = 'untranscribed', audio_ms = ? WHERE id = ?",
                arguments: [milliseconds, id])
        }
        HaloLog.store.notice("history journal finish frames=\(frames, privacy: .public)")
    }

    /// Seals the last samples, closes the audio file and wipes its key. Only the primary journal moves the file to
    /// `Audio/` here. A failed write leaves the file at its original path for the caller (`failed`).
    func endJournal(_ id: String, log: String = "history") throws -> JournalEnd {
        guard var journal = openJournals.removeValue(forKey: id) else { throw StoreError.invalidJournal }
        defer { journal.fileKey.resetBytes(in: 0..<journal.fileKey.count) }
        if journal.failed {
            try? journal.handle.close()
            return .failed(
                recordingID: journal.recordingID, relativePath: journal.relativePath, frames: Int(journal.frameIndex))
        }
        if journal.journaledSamples == 0 {
            try? journal.handle.close()
            return .noAudio(recordingID: journal.recordingID, relativePath: journal.relativePath)
        }
        do {
            if !journal.pending.isEmpty {
                try Self.writeFrame(&journal, samples: journal.pending, writer: journalFrameWriter)
                journal.pending = []
            }
            try journal.handle.close()
            let staged = try fileURL(journal.relativePath)
            // Protect before the move, so nothing can fail after the file reaches `Audio/`.
            try protect(staged, complete: Self.canApplyClassA, excludeBackup: false)
            try setMode(0o600, at: staged)
            let finished: String
            if journal.relativePath.hasPrefix("PendingDictationAudio/") {
                finished = journal.relativePath
            } else {
                finished = "Audio/\(journal.recordingID).haloaudio"
                try fileManager.moveItem(at: staged, to: try fileURL(finished))
            }
            return .audio(
                recordingID: journal.recordingID, frames: Int(journal.frameIndex), bytes: journal.bytes,
                relativePath: finished, samples: journal.journaledSamples)
        } catch {
            try? journal.handle.close()
            _ = recordJournalFailure(error, log: log)
            return .failed(
                recordingID: journal.recordingID, relativePath: journal.relativePath, frames: Int(journal.frameIndex))
        }
    }

    /// Closes an open journal without finishing it and wipes its key. The rows stay for recovery or a delete.
    func closeJournal(_ id: String) {
        guard var journal = openJournals.removeValue(forKey: id) else { return }
        try? journal.handle.close()
        journal.fileKey.resetBytes(in: 0..<journal.fileKey.count)
    }

    /// Truncate the library WAL before unlink. An independent journal retired its rollback file at commit.
    func settleNoAudio(_ end: JournalEnd, database: DictationJournalDatabase? = nil) async throws {
        switch end {
        case .audio: return
        case .noAudio(_, let relativePath), .failed(_, let relativePath, _):
            if database == nil { try await requireFullTruncate() }
            try removeRelative(relativePath)
        }
    }

    static func storeEnd(_ db: Database, _ end: JournalEnd) throws {
        switch end {
        case .audio(let recordingID, let frames, let bytes, let relativePath, _):
            try db.execute(
                sql: "UPDATE recording SET frame_count = ?, byte_count = ?, relative_path = ? WHERE id = ?",
                arguments: [frames, bytes, relativePath, recordingID])
        case .noAudio(let recordingID, _), .failed(let recordingID, _, _):
            try db.execute(sql: "DELETE FROM recording WHERE id = ?", arguments: [recordingID])
        }
    }

    private static func writeFrame(
        _ journal: inout OpenJournal, samples: [Float], writer: @Sendable (FileHandle, Data) throws -> Void
    ) throws {
        let frame = try AudioFile.frame(
            index: journal.frameIndex, samples: samples, recordingID: journal.recordingUUID,
            noncePrefix: journal.noncePrefix, fileKey: SymmetricKey(data: journal.fileKey), format: journal.format)
        try writer(journal.handle, frame)
        journal.bytes += frame.count
        journal.frameIndex += 1
        try AudioFile.synchronize(journal.handle, frameNumber: Int(journal.frameIndex))
    }

    /// Commits with `synchronous = FULL`, so the commit is flushed with `F_FULLFSYNC`, then restores `NORMAL`.
    /// `synchronous` cannot change inside a transaction, so the transaction is opened here.
    func durableWrite<T: Sendable>(_ updates: @Sendable (Database) throws -> T) async throws -> T {
        guard let pool else { throw StoreError.notOpen }
        let record = recordsSynchronous
        let result = try await pool.writeWithoutTransaction { db -> (value: T, levels: [Int]) in
            var levels: [Int] = []
            var value: T?
            try db.execute(sql: "PRAGMA synchronous = FULL")
            do {
                try db.inTransaction {
                    value = try updates(db)
                    if record { levels.append(try Int.fetchOne(db, sql: "PRAGMA synchronous") ?? -1) }
                    return .commit
                }
            } catch {
                try? db.execute(sql: "PRAGMA synchronous = NORMAL")
                throw error
            }
            try db.execute(sql: "PRAGMA synchronous = NORMAL")
            if record { levels.append(try Int.fetchOne(db, sql: "PRAGMA synchronous") ?? -1) }
            guard let value else { throw StoreError.fileSystem }
            return (value, levels)
        }
        synchronousLevels += result.levels
        return result.value
    }

    // MARK: Recovery

    /// Turns every `recording` dictation into a recovered, untranscribed one. Keeps every complete frame, cuts a
    /// torn tail, and moves the file to `Audio/`. A corrupt file is kept as it is with no frame count (its record
    /// reports `audioUnreadable`). A journal with no complete frame is deleted.
    func recoverDictationsNow() async throws -> DictationRecoveryCounts {
        guard let audioKey else { throw StoreError.notOpen }
        let interrupted = try await interruptedJournals()
        var recovered = 0
        var empty = 0
        for item in interrupted {
            // One journal's file error leaves it for the next launch; it never stops the library from opening.
            do {
                if try await recoverJournal(item, audioKey: audioKey) { recovered += 1 } else { empty += 1 }
            } catch {
                let reason = (error as? StoreError).map { String(describing: $0) } ?? "other"
                HaloLog.store.notice("history recovery failed reason=\(reason, privacy: .public)")
            }
        }
        return DictationRecoveryCounts(recovered: recovered, empty: empty)
    }

    /// The `recording` dictations with their recording rows, oldest first; only `dictationID`'s when given.
    private func interruptedJournals(
        dictationID: String? = nil, database: DictationJournalDatabase? = nil
    ) async throws -> [InterruptedJournal] {
        let fetch: @Sendable (Database) throws -> [InterruptedJournal] = { db in
            try Row.fetchAll(
                db,
                sql: """
                    SELECT d.id AS dictation_id, r.id AS recording_id, r.relative_path, r.wrapped_file_key
                    FROM dictation d
                    LEFT JOIN recording r ON r.subject_kind = 'dictation' AND r.subject_id = d.id
                    WHERE d.state = 'recording' AND (? IS NULL OR d.id = ?)
                    ORDER BY d.created_at, d.id
                    """,
                arguments: [dictationID, dictationID]
            ).map { row in
                InterruptedJournal(
                    dictationID: row["dictation_id"], recordingID: row["recording_id"],
                    relativePath: row["relative_path"], wrappedKey: row["wrapped_file_key"])
            }
        }
        if let database { return try await database.read(fetch) }
        return try await read(fetch)
    }

    /// Recovers one interrupted journal: true when it was kept as an untranscribed dictation, false when it was
    /// deleted. `recovered` marks it recovered after a quit (launch recovery); a live transcription failure after a
    /// failed write passes false.
    private func recoverJournal(
        _ item: InterruptedJournal, audioKey: Data, recovered: Bool = true, database: DictationJournalDatabase? = nil
    ) async throws -> Bool {
        guard let recordingID = item.recordingID, let stored = item.relativePath, let wrapped = item.wrappedKey else {
            try await discardJournalNow(id: item.dictationID, database: database)
            return false
        }
        let directory = database == nil ? "Audio" : "PendingDictationAudio"
        let finished = "\(directory)/\(recordingID).haloaudio"
        if database != nil, stored != finished { throw StoreError.invalidJournal }
        // Primary recovery also handles a finish that moved the file before updating its row.
        let path = recordingFileExists(stored) ? stored : finished
        guard let url = try? fileURL(path), fileManager.fileExists(atPath: url.path) else {
            try await discardJournalNow(id: item.dictationID, database: database)
            return false
        }
        let frames: (samples: [Float], validLength: Int, tornTail: Bool, corrupt: Bool)?
        do {
            var fileKey = try Self.unwrap(wrapped, audioKey: audioKey)
            defer { fileKey.resetBytes(in: 0..<fileKey.count) }
            frames = try AudioFile.readCompleteFrames(
                from: url, fileKey: SymmetricKey(data: fileKey), context: .dictation)
        } catch {
            frames = nil
        }
        guard let frames, !frames.corrupt else {
            try await journalWrite(database: database, durable: false) { db in
                try db.execute(
                    sql: "UPDATE dictation SET state = 'untranscribed', recovered = ? WHERE id = ?",
                    arguments: [recovered, item.dictationID])
            }
            return true
        }
        if frames.samples.isEmpty {
            try await discardJournalNow(id: item.dictationID, database: database)
            return false
        }
        try truncate(url, to: frames.validLength)
        // Protect before the move, so the move is the last file step before the commit.
        try protect(url, complete: Self.canApplyClassA, excludeBackup: false)
        try setMode(0o600, at: url)
        if path != finished {
            do {
                try fileManager.moveItem(at: url, to: try fileURL(finished))
            } catch {
                throw StoreError.fileSystem
            }
        }
        let frameCount = (frames.samples.count + AudioFile.samplesPerFrame - 1) / AudioFile.samplesPerFrame
        let milliseconds = Self.milliseconds(frames.samples.count)
        let bytes = frames.validLength
        let dictationID = item.dictationID
        try await journalWrite(database: database) { db in
            try db.execute(
                sql: "UPDATE recording SET frame_count = ?, byte_count = ?, relative_path = ? WHERE id = ?",
                arguments: [frameCount, bytes, finished, recordingID])
            try db.execute(
                sql: "UPDATE dictation SET state = 'untranscribed', recovered = ?, audio_ms = ? WHERE id = ?",
                arguments: [recovered, milliseconds, dictationID])
        }
        return true
    }

    func truncate(_ url: URL, to length: Int) throws {
        do {
            let size = try fileManager.attributesOfItem(atPath: url.path)[.size] as? NSNumber
            guard size?.intValue != length else { return }
            let handle = try FileHandle(forWritingTo: url)
            defer { try? handle.close() }
            try handle.truncate(atOffset: UInt64(length))
            try handle.synchronize()
            _ = fcntl(handle.fileDescriptor, F_FULLFSYNC)
        } catch {
            throw StoreError.fileSystem
        }
    }

    // MARK: Helpers

    static func key(_ id: UUID) -> String { id.uuidString.lowercased() }

    /// A dictation's replacement log: the shown transcript's, or the one a retry replaced (v6).
    private enum ReplacementLog: String {
        case current = "dictation_replacement"
        case previous = "dictation_previous_replacement"
    }

    /// Replaces the dictation's replacement log with `replacements`, numbered by position.
    private static func storeReplacements(
        _ db: Database, id: String, _ replacements: [StoredReplacement], in log: ReplacementLog = .current
    ) throws {
        try db.execute(sql: "DELETE FROM \(log.rawValue) WHERE dictation_id = ?", arguments: [id])
        for (ordinal, item) in replacements.enumerated() {
            try db.execute(
                sql: """
                    INSERT INTO \(log.rawValue) (
                      dictation_id, ordinal, original, replacement, occurrence, kind, source, note, undone
                    ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """,
                arguments: [
                    id, ordinal, item.original, item.replacement, item.occurrence, item.kind.rawValue,
                    item.source.rawValue, item.note?.rawValue, item.undone ? 1 : 0,
                ])
        }
    }

    private static func replacements(_ db: Database, id: String, in log: ReplacementLog = .current) throws
        -> [StoredReplacement]
    {
        try Row.fetchAll(
            db, sql: "SELECT * FROM \(log.rawValue) WHERE dictation_id = ? ORDER BY ordinal", arguments: [id]
        ).map { row in
            let note: String? = row["note"]
            let undone: Int = row["undone"]
            guard let kind = Replacement.Kind(rawValue: row["kind"]),
                let source = Replacement.Source(rawValue: row["source"])
            else { throw StoreError.invalidJournal }
            var item = StoredReplacement(
                original: row["original"], replacement: row["replacement"], occurrence: row["occurrence"],
                kind: kind, source: source, note: note.flatMap(Replacement.Note.init(rawValue:)), undone: undone != 0)
            item.ordinal = row["ordinal"]
            return item
        }
    }

    /// `text` with its `occurrence`-th (from 0) literal match of `target` replaced; unchanged when there is none.
    static func replacing(occurrence: Int, of target: String, in text: String, with original: String) -> String {
        guard !target.isEmpty, occurrence >= 0 else { return text }
        var searchStart = text.startIndex
        var seen = 0
        while let range = text.range(of: target, range: searchStart..<text.endIndex) {
            if seen == occurrence {
                return text.replacingCharacters(in: range, with: original)
            }
            seen += 1
            searchStart = range.upperBound
        }
        return text
    }

    static func milliseconds(_ samples: Int) -> Int {
        samples * 1000 / SpeechAudioFormat.sampleRate
    }

    /// raw, cleaned, cleanup model, cleanup ms, engine, language, audio ms, decode ms, speech ms, word count.
    private static func textArguments(_ fields: DictationTextFields) -> StatementArguments {
        [
            fields.rawText, fields.cleanedText ?? fields.rawText, fields.cleanupModel, fields.cleanupMilliseconds,
            fields.engine, fields.language, fields.audioMilliseconds, fields.decodeMilliseconds,
            fields.speechMilliseconds, fields.wordCount,
        ]
    }

    static func dictationStartDate(_ row: Row) throws -> Date {
        guard let second = StoreTime.date(from: row["created_at"]) else { throw StoreError.fileSystem }
        let fraction: TimeInterval? = row["created_at_fraction"]
        return second.addingTimeInterval(fraction ?? 0)
    }

    private static func record(_ row: Row, recording: RecordingInfo?, replacements: [StoredReplacement]) throws
        -> DictationRecord
    {
        let createdAt = try dictationStartDate(row)
        guard let expiresAt = StoreTime.date(from: row["expires_at"]) else { throw StoreError.fileSystem }
        let raw: String = row["raw_text"]
        let cleaned: String? = row["cleaned_text"]
        let stateText: String = row["state"]
        let state = DictationState(rawValue: stateText) ?? .done
        let outcome: String? = row["outcome"]
        let undone: Int = row["ai_edit_undone"]
        let recovered: Int = row["recovered"]
        let audioExpires = recording?.audioExpiresAt.flatMap { StoreTime.date(from: $0) }
        let frames = recording?.frameCount ?? 0
        return DictationRecord(
            id: row["id"], createdAt: createdAt, expiresAt: expiresAt, bundleID: row["bundle_id"], rawText: raw,
            cleanedText: cleaned ?? raw, state: state, language: row["language"], mode: row["mode"],
            appName: row["app_name"], engine: row["engine"], audioMilliseconds: row["audio_ms"],
            decodeMilliseconds: row["decode_ms"], outcome: outcome.flatMap(DictationOutcomeCode.init(rawValue:)),
            cleanupModel: row["cleanup_model"], cleanupMilliseconds: row["cleanup_ms"], aiEditUndone: undone == 1,
            recovered: recovered == 1, previousText: row["previous_text"], previousEngine: row["previous_engine"],
            previousDecodeMilliseconds: row["previous_decode_ms"], recordingID: recording?.id,
            audioExpiresAt: audioExpires, hasAudio: frames > 0,
            audioUnreadable: recording != nil && frames == 0 && state != .recording,
            correctedText: row["corrected_text"], replacements: replacements,
            speechMilliseconds: row["speech_ms"], wordCount: row["word_count"],
            timeZoneOffsetMinutes: row["tz_offset_min"])
    }
}

extension LocalStore {
    /// Tests only: start recording `PRAGMA synchronous` inside and after each durable write.
    func recordSynchronousLevels() {
        recordsSynchronous = true
        synchronousLevels = []
    }
}
