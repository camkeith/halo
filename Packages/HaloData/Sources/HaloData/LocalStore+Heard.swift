import Darwin
import Foundation
import GRDB
import HaloCore

/// What one retention sweep erased of what Always-on heard (add-always-on D9). Counts only.
public struct HeardRetention: Equatable, Sendable {
    /// Conversations erased with their words: past the words' limit, or left with nothing to read.
    public var conversations = 0
    /// Conversations that lost audio past its limit and kept their words, or still wait for them.
    public var audio = 0

    public init(conversations: Int = 0, audio: Int = 0) {
        self.conversations = conversations
        self.audio = audio
    }

    var logLine: String { "alwaysOn retention conversations=\(conversations) audio=\(audio)" }
}

/// The steps of a late zero before its commit, where a crash leaves something for the next open.
enum HeardZeroStep: Sendable {
    /// The marker is durable; the old audio is untouched.
    case marked
    /// The silenced copies are on disk; no row names them yet.
    case resealed
}

/// What Always-on heard (add-always-on D2, D9). A conversation is a `meeting` row with `origin = 'heard'` and one Me
/// track, so its pieces are journaled with `beginMeetingJournal`, `appendMeetingAudio` and `finishMeetingJournal`, and
/// it is read, transcribed, renamed, redacted, trashed and restored by the meetings' own functions. This file holds
/// what only a conversation has: how it starts and ends, late zeros, its two hard limits, and Delete All.
extension LocalStore {
    /// Not recording, in Trash or not: what the limits and Delete All may erase. A conversation that is recording is
    /// ended by its controller first.
    private static let heardAtRestSQL =
        "SELECT id FROM meeting WHERE origin = 'heard' AND state NOT IN ('recording', 'paused')"

    // MARK: One conversation

    /// Inserts a conversation that starts recording, in one durable commit, and returns its id. It is in person: anyone
    /// near the Mac can be in it. `textExpiresAt` nil keeps its words forever; the audio's limit is given with each
    /// piece, at `beginMeetingJournal`.
    @discardableResult
    public func createHeard(id: UUID = UUID(), startedAt: Date, language: String?, textExpiresAt: Date?) async throws
        -> String
    {
        let id = Self.key(id)
        let stamp = StoreTime.string(from: startedAt)
        let expires = textExpiresAt.map { StoreTime.string(from: $0) }
        try await exclusive {
            try await self.durableWrite { db in
                try db.execute(
                    sql: """
                        INSERT INTO meeting (
                          id, created_at, started_at, state, in_person, language, origin, heard_expires_at
                        ) VALUES (?, ?, ?, 'recording', 1, ?, 'heard', ?)
                        """,
                    arguments: [id, stamp, stamp, language, expires])
            }
        }
        return id
    }

    /// The conversation ended: it waits for its transcript, with the length its pieces reach.
    public func finishHeard(id: String, endedAt: Date) async throws {
        let stamp = StoreTime.string(from: endedAt)
        try await exclusive {
            try await self.durableWrite { db in
                try db.execute(
                    sql: """
                        UPDATE meeting SET state = 'processing', ended_at = ?, duration_ms = (
                          SELECT MAX(start_offset_ms + frame_count * 1000) FROM recording
                          WHERE subject_kind = 'meeting' AND subject_id = meeting.id AND frame_count > 0)
                        WHERE id = ? AND origin = 'heard' AND state = 'recording'
                        """, arguments: [stamp, id])
                guard db.changesCount == 1 else { throw StoreError.invalidJournal }
            }
        }
    }

    /// Erases a conversation in which no words were found, with its audio, at once and not through Trash (D7). False,
    /// and nothing changes, when it has words, is recording, is no conversation, or has audio that a pass has yet to
    /// read: all of it before the pass is written, and after it a piece without a frame count, which the pass skipped.
    @discardableResult
    public func discardHeard(id: String) async throws -> Bool {
        try await exclusive {
            try await self.eraseHeardNow(
                matching: """
                    \(Self.heardAtRestSQL) AND id = ?
                      AND NOT EXISTS (SELECT 1 FROM transcript_segment WHERE meeting_id = meeting.id)
                      AND NOT EXISTS (SELECT 1 FROM recording WHERE subject_kind = 'meeting'
                        AND subject_id = meeting.id AND (meeting.state <> 'done' OR frame_count = 0))
                    """, arguments: [id]) == 1
        }
    }

    /// The ids of conversations in `states`, oldest first, those in Trash left out: the ones that still wait for their
    /// transcript, which only Always-on's own queue writes (D17).
    public func heardIDs(in states: [MeetingState]) async throws -> [String] {
        try await ids(of: .heard, in: states)
    }

    /// Marks samples of the conversation as a dictation's: they are silent there, because the words are in Dictations.
    /// A range may come twice or overlap one already stored, and the store keeps their union. Ignored for a
    /// conversation that is gone.
    public func addHeardDictation(id: String, samples: Range<Int>) async throws {
        guard let span = Self.milliseconds(covering: samples) else { return }
        try await exclusive {
            try await self.write { db in
                guard try Self.isHeard(db, id) else { return }
                let touching = """
                    FROM meeting_span WHERE meeting_id = ? AND reason = 'dictation' AND start_ms <= ? AND end_ms >= ?
                    """
                let arguments: StatementArguments = [id, span.upperBound, span.lowerBound]
                let stored = try Row.fetchOne(
                    db, sql: "SELECT MIN(start_ms) AS first, MAX(end_ms) AS last \(touching)", arguments: arguments)
                try db.execute(sql: "DELETE \(touching)", arguments: arguments)
                try Self.insertMeetingSpan(
                    db, meetingID: id,
                    MeetingSpan(
                        track: .me, startMs: min(span.lowerBound, stored?["first"] ?? span.lowerBound),
                        endMs: max(span.upperBound, stored?["last"] ?? span.upperBound), reason: .dictation))
            }
        }
    }

    // MARK: Late zeros (D6.8)

    /// Writes `samples` of the conversation, counted from its first, again as silence under a new key and a new nonce
    /// prefix, shreds the old key and file, and removes the words made from them: a dictation or Halo's own sound whose
    /// signal came after they were journaled. It works while the conversation records, after it ended and in Trash,
    /// may repeat for a range, and is ignored for a conversation that is gone. A running transcription is refused by
    /// the raised redaction generation and has to run again.
    ///
    /// The zero is durable from its first step: a marker the next `open()` honors before recovery reads any audio. When
    /// it fails, this throws and the conversation keeps its row and no audio, so the range is never readable.
    public func zeroHeard(id: String, samples: Range<Int>) async throws {
        let samples = max(0, samples.lowerBound)..<max(0, samples.upperBound)
        guard !samples.isEmpty else { return }
        // A cancelled zero would cost the conversation its audio, so the caller's cancellation does not reach it.
        try await Task {
            try await self.exclusive {
                let origin = try await self.read { db in
                    try String.fetchOne(db, sql: "SELECT origin FROM meeting WHERE id = ?", arguments: [id])
                }
                guard let origin else { return }
                guard origin == MeetingOrigin.heard.rawValue else { throw StoreError.invalidJournal }
                try await self.zeroHeardNow(id: id, samples: samples)
            }
        }.value
    }

    /// Every zero that a stop cut off, before recovery can hand the range to a transcription. One that fails again
    /// leaves the conversation without audio, and never stops the library from opening. A library whose markers cannot
    /// be read does not open.
    func redoHeardZerosNow() async throws {
        let pending = try await read { db in
            try Row.fetchAll(
                db, sql: "SELECT * FROM heard_zero_pending ORDER BY meeting_id, start_sample, end_sample"
            ).map { row in
                (id: row["meeting_id"] as String, samples: (row["start_sample"] as Int)..<(row["end_sample"] as Int))
            }
        }
        for (id, samples) in pending { try? await zeroHeardNow(id: id, samples: samples) }
        if !pending.isEmpty { HaloLog.store.notice("alwaysOn zero redone count=\(pending.count, privacy: .public)") }
    }

    private func zeroHeardNow(id: String, samples: Range<Int>) async throws {
        await invalidateMeetingPlayback(id)
        do {
            try await durableWrite { db in
                try db.execute(
                    sql: "INSERT OR IGNORE INTO heard_zero_pending VALUES (?, ?, ?)",
                    arguments: [id, samples.lowerBound, samples.upperBound])
            }
            try afterHeardZeroStep?(.marked)
            try await sealAgainWithSilence(id: id, samples: samples)
        } catch {
            HaloLog.store.notice("alwaysOn zero failed reason=\(Self.reason(error), privacy: .public)")
            try? await dropHeardAudio(id: id, zeroing: samples)
            throw error
        }
        // The old key is out of the database. What is left of it in the log, and its file, go now or at the next sweep.
        await deferringCleanup("meetings") {
            try await requireFullTruncate()
            try await finishMeetingPurgesAfterTruncate()
        }
    }

    private func sealAgainWithSilence(id: String, samples: Range<Int>) async throws {
        guard let audioKey else { throw StoreError.notOpen }
        guard let span = Self.milliseconds(covering: samples) else { throw StoreError.invalidAudio }
        let key = Self.journalKey(meetingID: id, track: .me)
        // A piece whose finish could not move its file, or one a stop cut off, is finished first. A pass skipped it if
        // the conversation is `done`, so it is `processing` again (`recoverTrack`).
        for recording in try await heardRecordings(id: id)
        where recording.frames == 0 && recording.id != openJournals[key]?.recordingID {
            try await salvageTrack(recordingID: recording.id, relativePath: recording.path)
        }
        let folders = try RecordingFolders(root: root)
        defer { folders.close() }
        var staged: [RedactionReplacement] = []
        var resealed: ResealedJournal?
        do {
            for recording in try await heardRecordings(id: id) {
                let offset = recording.offset * SpeechAudioFormat.sampleRate / 1_000
                guard samples.upperBound > offset else { continue }
                let covered = max(0, samples.lowerBound - offset)..<(samples.upperBound - offset)
                if recording.id == openJournals[key]?.recordingID {
                    if let (replacement, journal) = try silenceOpenJournal(
                        key, recording, covered, audioKey: audioKey, in: folders)
                    {
                        staged.append(replacement)
                        resealed = journal
                    }
                } else {
                    guard recording.frames > 0 else { throw StoreError.invalidAudio }
                    if let (replacement, _) = try reseal(
                        recording, silencing: covered, audioKey: audioKey, in: folders)
                    {
                        staged.append(replacement)
                    }
                }
            }
            try afterHeardZeroStep?(.resealed)
            let replacements = staged
            try await durableWrite { db in
                try Self.removeHeardWords(db, id: id, span: span, replacements: replacements)
                try db.execute(
                    sql: "DELETE FROM heard_zero_pending WHERE meeting_id = ? AND start_sample = ? AND end_sample = ?",
                    arguments: [id, samples.lowerBound, samples.upperBound])
            }
        } catch {
            // They hold no more than the audio the caller drops now, under keys no row will name.
            for replacement in staged { try? removeRelative(replacement.path) }
            throw error
        }
        guard let resealed, var journal = openJournals.removeValue(forKey: key) else { return }
        try? journal.handle.close()
        journal.fileKey.resetBytes(in: 0..<journal.fileKey.count)
        var next = OpenJournal(
            recordingID: Self.key(resealed.id), recordingUUID: resealed.id,
            relativePath: "Staging/\(Self.key(resealed.id)).haloaudio", handle: resealed.handle,
            fileKey: resealed.fileKey, noncePrefix: resealed.noncePrefix, format: journal.format, bytes: journal.bytes)
        next.frameIndex = journal.frameIndex
        next.pending = journal.pending
        next.journaledSamples = journal.journaledSamples
        next.failed = journal.failed
        openJournals[key] = next
    }

    /// The piece being journaled: its unsealed tail is silenced in memory, and its sealed frames move to a new file in
    /// `Staging/`. Nil when no sealed frame is covered.
    private func silenceOpenJournal(
        _ key: String, _ recording: RedactionRecording, _ covered: Range<Int>, audioKey: Data,
        in folders: RecordingFolders
    ) throws -> (RedactionReplacement, ResealedJournal?)? {
        guard var journal = openJournals.removeValue(forKey: key) else { throw StoreError.invalidJournal }
        defer { openJournals[key] = journal }
        let sealed = Int(journal.frameIndex) * AudioFile.samplesPerFrame
        let tail = (max(covered.lowerBound, sealed) - sealed)..<max(covered.upperBound - sealed, 0)
        if tail.lowerBound < min(tail.upperBound, journal.pending.count) {
            for index in tail.lowerBound..<min(tail.upperBound, journal.pending.count) { journal.pending[index] = 0 }
        }
        guard journal.frameIndex > 0 else { return nil }
        // After a failed write a partly written frame can follow the complete ones.
        if journal.failed { try truncate(try fileURL(journal.relativePath), to: journal.bytes) }
        return try reseal(
            RedactionRecording(
                id: recording.id, path: recording.path, wrappedKey: recording.wrappedKey,
                frames: Int(journal.frameIndex), offset: recording.offset),
            silencing: covered, audioKey: audioKey, in: folders, journaling: true)
    }

    /// A zero that failed: the conversation keeps its row and no audio, and loses the words made from the range. When
    /// even that commit fails (a full disk) the files are unlinked, and the next open settles the rows and the words
    /// from the marker. If the marker did not fit either, nothing remembers the range: a finished piece's row stays
    /// until the audio's limit, and words already made from the range stay until the zero is repeated.
    private func dropHeardAudio(id: String, zeroing samples: Range<Int>) async throws {
        closeJournal(Self.journalKey(meetingID: id, track: .me))
        let recordings = (try? await heardRecordings(id: id)) ?? []
        guard let span = Self.milliseconds(covering: samples) else { return }
        do {
            try await durableWrite { db in
                try Self.removeHeardWords(db, id: id, span: span, replacements: [])
                for row in try Row.fetchAll(
                    db,
                    sql: "SELECT id, relative_path FROM recording WHERE subject_kind = 'meeting' AND subject_id = ?",
                    arguments: [id])
                {
                    try MeetingJournal.enqueueAudioPurge(db, id: row["id"], path: row["relative_path"])
                }
                try db.execute(
                    sql: "DELETE FROM recording WHERE subject_kind = 'meeting' AND subject_id = ?", arguments: [id])
                try db.execute(sql: "DELETE FROM heard_zero_pending WHERE meeting_id = ?", arguments: [id])
            }
        } catch {
            for recording in recordings {
                for folder in ["Audio", "Staging"] { try? removeRelative("\(folder)/\(recording.id).haloaudio") }
            }
            throw error
        }
        await deferringCleanup("meetings") {
            try await requireFullTruncate()
            try await finishMeetingPurgesAfterTruncate()
        }
    }

    /// The words made from `span` go as a redaction takes them, and the raised generation refuses a pass that read the
    /// old audio. The new audio is silent there, so words a later pass makes beside it are kept.
    private static func removeHeardWords(
        _ db: Database, id: String, span: Range<Int>, replacements: [RedactionReplacement]
    ) throws {
        let segments = try String.fetchAll(
            db,
            sql: """
                SELECT id FROM transcript_segment WHERE meeting_id = ? AND start_ms < ? AND max(end_ms, start_ms + 1) > ?
                """, arguments: [id, span.upperBound, span.lowerBound])
        for segment in segments {
            try MemorySources.willRemove(db, .redaction(meetingID: id, segmentID: segment))
        }
        try commitRedaction(db, meeting: id, span: span, replacements: replacements, refusingLaterWords: false)
    }

    private func heardRecordings(id: String) async throws -> [RedactionRecording] {
        try await read { db in
            try Row.fetchAll(
                db,
                sql: """
                    SELECT id, relative_path, wrapped_file_key, frame_count, start_offset_ms FROM recording
                    WHERE subject_kind = 'meeting' AND subject_id = ? ORDER BY start_offset_ms, id
                    """, arguments: [id]
            ).map(RedactionRecording.init)
        }
    }

    // MARK: Limits (D9)

    /// Recomputes both limits of every conversation and sweeps: the words from when it started, the audio from when each
    /// piece was recorded. `textSeconds` nil keeps the words forever; audio always has a limit.
    @discardableResult
    public func applyHeardRetention(textSeconds: TimeInterval?, audioSeconds: TimeInterval, at instant: Date)
        async throws -> HeardRetention
    {
        let text = textSeconds.map { "+\(Int($0.rounded())) seconds" }
        let audio = "+\(Int(audioSeconds.rounded())) seconds"
        return try await exclusive {
            try await self.write { db in
                let words = "strftime('%Y-%m-%dT%H:%M:%SZ', created_at, ?)"
                try db.execute(
                    sql: """
                        UPDATE meeting SET heard_expires_at = \(words)
                        WHERE origin = 'heard' AND heard_expires_at IS NOT \(words)
                        """, arguments: [text, text])
                try db.execute(
                    sql: """
                        UPDATE recording SET audio_expires_at = \(words)
                        WHERE subject_kind = 'meeting' AND audio_expires_at IS NOT \(words)
                          AND subject_id IN (SELECT id FROM meeting WHERE origin = 'heard')
                        """, arguments: [audio, audio])
            }
            return try await self.retainNow(at: instant)
        }
    }

    /// How many conversations lose words or audio now if the limits reach back only to these instants: the number a
    /// shorter choice names before it erases anything. Nil leaves that limit out. Trash counts, where both limits go on.
    public func heardCount(textBefore: Date?, audioBefore: Date?) async throws -> Int {
        let text = textBefore.map { StoreTime.string(from: $0) }
        let audio = audioBefore.map { StoreTime.string(from: $0) }
        return try await exclusive {
            try await self.read { db in
                try Int.fetchOne(
                    db,
                    sql: """
                        SELECT COUNT(*) FROM (\(Self.heardAtRestSQL) AND (created_at <= ? OR EXISTS (
                          SELECT 1 FROM recording WHERE subject_kind = 'meeting' AND subject_id = meeting.id
                            AND frame_count > 0 AND created_at <= ?)))
                        """, arguments: [text, audio]) ?? 0
            }
        }
    }

    /// The bytes the conversations' audio takes, Trash included.
    public func heardBytes() async throws -> Int {
        try await exclusive {
            try await self.read { db in
                try Int.fetchOne(
                    db,
                    sql: """
                        SELECT SUM(byte_count) FROM recording WHERE subject_kind = 'meeting'
                          AND subject_id IN (SELECT id FROM meeting WHERE origin = 'heard')
                        """) ?? 0
            }
        }
    }

    /// Whether any conversation is kept outside Trash, so its list has something to show.
    public func hasHeard() async throws -> Bool {
        try await exclusive {
            try await self.read { db in
                try Bool.fetchOne(
                    db, sql: "SELECT EXISTS(SELECT 1 FROM meeting WHERE origin = 'heard' AND trashed_at IS NULL)")
                    == true
            }
        }
    }

    /// Recordings past the audio limit. It holds whether or not the words were written, in Trash too. A piece with no
    /// frame count waits for the next open, which salvages it or drops it (`dropUnreadableHeardAudio`).
    private static let heardAudioDueSQL = """
        FROM recording WHERE subject_kind = 'meeting' AND frame_count > 0 AND audio_expires_at <= ?
          AND subject_id IN (\(heardAtRestSQL))
        """

    /// The conversations a sweep changes, for a page that plays one: the instant is bound twice.
    static let heardDueSQL =
        "\(heardAtRestSQL) AND heard_expires_at <= ? UNION SELECT subject_id \(heardAudioDueSQL)"

    /// One sweep's part for conversations: the words' limit takes the whole row, the audio's limit takes the recordings
    /// and their keys, and a conversation that has neither words nor audio left goes too. The files are unlinked from
    /// the purge receipt after the sweep's truncate.
    static func sweepHeard(_ db: Database, at stamp: String, handlers: [any DerivedDataHandler]) throws
        -> HeardRetention
    {
        let expired = try String.fetchAll(
            db, sql: "\(heardAtRestSQL) AND heard_expires_at <= ?", arguments: [stamp])
        for id in expired { try MeetingJournal.purge(db, meetingID: id, handlers: handlers) }
        let audio = try dropHeardRecordings(db, "\(heardAudioDueSQL)", arguments: [stamp])
        let empty = try purgeEmptied(db, among: audio, handlers: handlers)
        return HeardRetention(conversations: expired.count + empty, audio: audio.count - empty)
    }

    /// After an open has salvaged what it could: a piece it could not read, past its limit. Nothing journals now, and
    /// the limit is a promise about time, so it does not wait for the words' limit as a meeting's evidence does.
    func dropUnreadableHeardAudio(at instant: Date) async {
        let stamp = StoreTime.string(from: instant)
        let handlers = derivedHandlers
        await deferringCleanup("meetings") {
            try await self.write { db in
                let dropped = try Self.dropHeardRecordings(
                    db,
                    """
                    FROM recording WHERE subject_kind = 'meeting' AND frame_count = 0 AND audio_expires_at <= ?
                      AND subject_id IN (\(Self.heardAtRestSQL))
                    """, arguments: [stamp])
                _ = try Self.purgeEmptied(db, among: dropped, handlers: handlers)
            }
        }
    }

    /// Deletes the recordings `source` selects, queues their files, and returns the conversations they belonged to.
    private static func dropHeardRecordings(_ db: Database, _ source: String, arguments: StatementArguments) throws
        -> Set<String>
    {
        let rows = try Row.fetchAll(db, sql: "SELECT id, relative_path, subject_id \(source)", arguments: arguments)
        guard !rows.isEmpty else { return [] }
        try db.execute(sql: "INSERT OR IGNORE INTO meeting_purge_pending VALUES ('')")
        for row in rows { try MeetingJournal.enqueueAudioPurge(db, id: row["id"], path: row["relative_path"]) }
        try db.execute(sql: "DELETE \(source)", arguments: arguments)
        return Set(rows.map { $0["subject_id"] as String })
    }

    private static func purgeEmptied(_ db: Database, among ids: Set<String>, handlers: [any DerivedDataHandler]) throws
        -> Int
    {
        var purged = 0
        for id in ids.sorted() {
            let isEmpty = try Bool.fetchOne(
                db,
                sql: """
                    SELECT NOT EXISTS (SELECT 1 FROM transcript_segment WHERE meeting_id = ?1)
                      AND NOT EXISTS (SELECT 1 FROM recording WHERE subject_kind = 'meeting' AND subject_id = ?1)
                    """, arguments: [id])
            guard isEmpty == true else { continue }
            try MeetingJournal.purge(db, meetingID: id, handlers: handlers)
            purged += 1
        }
        return purged
    }

    // MARK: Delete All

    /// Moves every conversation that is not recording to Trash, in one transaction, and returns the change sets for
    /// Undo, one per conversation.
    @discardableResult
    public func trashAllHeard(at time: Date) async throws -> [String] {
        let stamp = StoreTime.string(from: time)
        let kept = "\(Self.heardAtRestSQL) AND trashed_at IS NULL"
        return try await exclusive {
            try await self.invalidateMeetingPlayback(sql: kept)
            return try await self.write { db in
                try String.fetchAll(db, sql: kept).map { try MeetingJournal.trash(db, meetingID: $0, createdAt: stamp) }
            }
        }
    }

    /// Erases every conversation that is not recording now and for good, those in Trash included, and returns how many.
    @discardableResult
    public func deleteAllHeardNow() async throws -> Int {
        try await exclusive { try await self.eraseHeardNow(matching: Self.heardAtRestSQL) }
    }

    private func eraseHeardNow(matching sql: String, arguments: StatementArguments = []) async throws -> Int {
        let handlers = derivedHandlers
        try await invalidateMeetingPlayback(sql: sql, arguments: arguments)
        let count = try await write { db in
            let ids = try String.fetchAll(db, sql: sql, arguments: arguments)
            for id in ids { try MeetingJournal.purge(db, meetingID: id, handlers: handlers) }
            return ids.count
        }
        guard count > 0 else { return 0 }
        try await requireFullTruncate()
        try await finishMeetingPurgesAfterTruncate()
        return count
    }

    // MARK: Internals

    private static func isHeard(_ db: Database, _ id: String) throws -> Bool {
        try Int.fetchOne(db, sql: "SELECT 1 FROM meeting WHERE id = ? AND origin = 'heard'", arguments: [id]) != nil
    }

    /// The milliseconds that hold `samples`, rounded outward.
    private static func milliseconds(covering samples: Range<Int>) -> Range<Int>? {
        let perMs = SpeechAudioFormat.sampleRate / 1_000
        let lower = max(0, samples.lowerBound)
        guard samples.upperBound > lower else { return nil }
        return (lower / perMs)..<((samples.upperBound - 1) / perMs + 1)
    }

    private static func reason(_ error: any Error) -> String { (error as? StoreError)?.reason ?? "other" }
}
