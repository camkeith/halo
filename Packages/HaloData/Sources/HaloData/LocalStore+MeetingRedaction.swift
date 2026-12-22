import CryptoKit
import Darwin
import Foundation
import GRDB
import HaloCore

/// One stored recording to seal again with a part of it silent: for Redact, or a late zero of a conversation
/// (add-always-on D6.8).
struct RedactionRecording: Equatable, Sendable {
    let id: String
    let path: String
    let wrappedKey: Data
    let frames: Int
    let offset: Int

    init(_ row: Row) {
        id = row["id"]
        path = row["relative_path"]
        wrappedKey = row["wrapped_file_key"]
        frames = row["frame_count"]
        offset = row["start_offset_ms"]
    }

    init(id: String, path: String, wrappedKey: Data, frames: Int, offset: Int) {
        self.id = id
        self.path = path
        self.wrappedKey = wrappedKey
        self.frames = frames
        self.offset = offset
    }
}

struct RedactionReplacement: Sendable {
    let previous: RedactionRecording
    let id: String
    let bytes: Int
    let wrappedKey: Data
    /// `Audio`, or `Staging` for a journal that goes on in the new file.
    let directory: String

    var filename: String { "\(id).haloaudio" }
    var path: String { "\(directory)/\(filename)" }
}

/// What a journal needs to go on in the file that replaced its own.
struct ResealedJournal {
    let id: UUID
    let handle: FileHandle
    let fileKey: Data
    let noncePrefix: Data
}

/// The library's `Audio` and `Staging` folders, held open so a path that changes meanwhile leads nowhere else.
struct RecordingFolders {
    let audio: Int32
    let staging: Int32

    init(root: URL) throws {
        let flags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
        let library = Darwin.open(root.path, flags)
        guard library >= 0 else { throw StoreError.fileSystem }
        defer { _ = Darwin.close(library) }
        audio = openat(library, "Audio", flags)
        guard audio >= 0 else { throw StoreError.fileSystem }
        staging = openat(library, "Staging", flags)
        guard staging >= 0 else {
            _ = Darwin.close(audio)
            throw StoreError.fileSystem
        }
    }

    func close() {
        _ = Darwin.close(audio)
        _ = Darwin.close(staging)
    }
}

/// Why a redaction threw and what it left behind. After any other error nothing was erased; `StoreError.conflict` then means
/// that the transcript no longer holds the segment as it was shown.
public enum MeetingRedactionFailure: Error, Equatable, Sendable {
    /// The write committed: the words are gone. An encrypted copy of the old audio waits for the next open.
    case cleanupLeft
    /// The write reported an error and the store could not be read afterwards.
    case unknown
    /// Nothing was erased: the meeting is in Trash.
    case inTrash
}

extension LocalStore {
    /// Erases one transcript segment for good. The selected segment supplies the
    /// time interval to clear on both tracks. This also clears audio that bled into the other channel.
    public func redactMeetingSegment(meetingID: String, segmentID: String) async throws {
        try await exclusiveWithGraphWithdrawal {
            guard let audioKey else { throw StoreError.notOpen }
            let (span, recordings, generation) = try await read { db in
                let (span, recordings) = try Self.redactionInputs(db, meeting: meetingID, segment: segmentID)
                return (span, recordings, try Self.meetingRedactionGeneration(db, meeting: meetingID))
            }
            let folders = try RecordingFolders(root: root)
            defer { folders.close() }

            var staged: [RedactionReplacement] = []
            var isWriting = false
            do {
                for recording in recordings {
                    try Task.checkCancellation()
                    let samplesPerMs = SpeechAudioFormat.sampleRate / 1_000
                    let lower = max(0, span.lowerBound - recording.offset) * samplesPerMs
                    let upper = (span.upperBound - recording.offset) * samplesPerMs
                    if let (replacement, _) = try reseal(
                        recording, silencing: lower..<upper, audioKey: audioKey, in: folders)
                    {
                        staged.append(replacement)
                    }
                }
                try Task.checkCancellation()
                await invalidateMeetingPlayback(meetingID)
                let replacements = staged
                isWriting = true
                try await durableWrite { db in
                    let (currentSpan, currentRecordings) = try Self.redactionInputs(
                        db, meeting: meetingID, segment: segmentID)
                    guard currentSpan == span, currentRecordings == recordings else { throw StoreError.conflict }
                    try MemorySources.willRemove(db, .redaction(meetingID: meetingID, segmentID: segmentID))
                    try Self.commitRedaction(db, meeting: meetingID, span: span, replacements: replacements)
                }
            } catch {
                for replacement in staged {
                    let id = replacement.id
                    let referenced = try? await read { db in
                        try Bool.fetchOne(
                            db, sql: "SELECT EXISTS(SELECT 1 FROM recording WHERE id = ?)", arguments: [id])
                    }
                    // A writer can report an error after committing. Keep any replacement whose commit is uncertain.
                    if referenced == false { _ = unlinkat(folders.audio, replacement.filename, 0) }
                }
                guard isWriting else { throw error }
                // Only this write raises the generation. A segment that is gone proves nothing: a new final transcript
                // replaces every segment and keeps the words.
                let stored = try? await read { db in try Self.meetingRedactionGeneration(db, meeting: meetingID) }
                guard let stored else { throw MeetingRedactionFailure.unknown }
                guard stored != generation else { throw error }
            }
            do {
                try await requireFullTruncate()
                try await finishMeetingPurgesAfterTruncate()
            } catch {
                // The receipt stays for the next open.
                throw MeetingRedactionFailure.cleanupLeft
            }
        }
    }

    private static func redactionInputs(_ db: Database, meeting: String, segment: String) throws
        -> (Range<Int>, [RedactionRecording])
    {
        guard
            let row = try Row.fetchOne(
                db,
                sql: """
                    SELECT s.start_ms, s.end_ms FROM transcript_segment s
                    JOIN meeting m ON m.id = s.meeting_id
                    WHERE m.id = ? AND s.id = ? AND m.trashed_at IS NULL AND m.state NOT IN ('recording', 'paused')
                    """, arguments: [meeting, segment])
        else {
            let isInTrash = try Bool.fetchOne(
                db, sql: "SELECT trashed_at IS NOT NULL FROM meeting WHERE id = ?", arguments: [meeting])
            if isInTrash == true { throw MeetingRedactionFailure.inTrash }
            throw StoreError.conflict
        }
        let start: Int = row["start_ms"]
        let endMs: Int = row["end_ms"]
        let limit = Int.max / (SpeechAudioFormat.sampleRate / 1_000)
        guard start >= 0, start < limit, endMs >= start, endMs <= limit else {
            throw StoreError.invalidAudio
        }
        let end = max(start + 1, endMs)
        let recordings = try Row.fetchAll(
            db,
            sql: """
                SELECT id, relative_path, wrapped_file_key, frame_count, start_offset_ms FROM recording
                WHERE subject_kind = 'meeting' AND subject_id = ? AND start_offset_ms < ? ORDER BY id
                """, arguments: [meeting, end]
        ).map(RedactionRecording.init)
        return (start..<end, recordings)
    }

    /// Writes the recording again under a new key and a new nonce prefix with `samples` of it silent, durably, and
    /// returns what the caller commits in place of the old row; nil when nothing in it is covered. AES-GCM frames are
    /// sealed with the prefix and the frame index under one file key, so sealing the same file again would reuse a
    /// nonce. A finished recording's new file goes to `Audio/`; `journaling` leaves it open in `Staging/` for the
    /// journal that goes on in it.
    func reseal(
        _ recording: RedactionRecording, silencing samples: Range<Int>, audioKey: Data, in folders: RecordingFolders,
        journaling: Bool = false
    ) throws -> (RedactionReplacement, ResealedJournal?)? {
        let (audio, staging) = (folders.audio, folders.staging)
        guard recording.offset >= 0, recording.frames > 0, UInt32(exactly: recording.frames) != nil,
            let sourceID = UUID(uuidString: recording.id)
        else { throw StoreError.invalidAudio }
        guard samples.lowerBound < recording.frames * AudioFile.samplesPerFrame else { return nil }
        let name = "\(recording.id).haloaudio"
        guard recording.path == "Audio/\(name)" || recording.path == "Staging/\(name)" else {
            throw StoreError.invalidPath
        }
        let primary = recording.path.hasPrefix("Audio/") ? audio : staging
        let alternate = primary == audio ? staging : audio
        let flags = O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC
        var input = openat(primary, name, flags)
        if input < 0, errno == ENOENT { input = openat(alternate, name, flags) }
        guard input >= 0 else { throw StoreError.fileSystem }
        let source = FileHandle(fileDescriptor: input, closeOnDealloc: true)
        var metadata = stat()
        guard fstat(input, &metadata) == 0, metadata.st_mode & S_IFMT == S_IFREG else { throw StoreError.invalidAudio }

        let replacementID = UUID()
        let id = replacementID.uuidString.lowercased()
        let filename = "\(id).haloaudio"
        let output = openat(staging, filename, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard output >= 0 else { throw StoreError.fileSystem }
        let target = FileHandle(fileDescriptor: output, closeOnDealloc: true)
        var moved = false
        var completed = false
        defer {
            if !completed { _ = unlinkat(moved ? audio : staging, filename, 0) }
        }
        var sourceKey = try Self.unwrap(recording.wrappedKey, audioKey: audioKey)
        defer { sourceKey.resetBytes(in: 0..<sourceKey.count) }
        var replacementKey = try randomBytes(32)
        defer { replacementKey.resetBytes(in: 0..<replacementKey.count) }
        let prefix = try randomBytes(4)
        let silenced = try AudioFile.writeRedactedMeetingAudio(
            from: source, sourceID: sourceID, sourceKey: SymmetricKey(data: sourceKey), frameCount: recording.frames,
            to: target, replacementID: replacementID, replacementKey: SymmetricKey(data: replacementKey),
            replacementPrefix: prefix, silencing: samples)
        guard silenced > 0 else { return nil }
        let wrapped = try wrap(fileKey: replacementKey, audioKey: audioKey)
        guard let bytes = Int(exactly: try target.offset()) else { throw StoreError.invalidAudio }
        if journaling {
            guard fcntl(output, F_FULLFSYNC) == 0, fsync(staging) == 0 else { throw StoreError.fileSystem }
            completed = true
            return (
                RedactionReplacement(
                    previous: recording, id: id, bytes: bytes, wrappedKey: wrapped, directory: "Staging"),
                ResealedJournal(
                    id: replacementID, handle: target, fileKey: Data(Array(replacementKey)), noncePrefix: prefix)
            )
        }
        try protect(try fileURL("Staging/\(filename)"), complete: Self.canApplyClassA, excludeBackup: false)
        guard fcntl(output, F_FULLFSYNC) == 0,
            renameatx_np(staging, filename, audio, filename, UInt32(RENAME_EXCL)) == 0
        else { throw StoreError.fileSystem }
        moved = true
        guard fsync(audio) == 0, fsync(staging) == 0, fcntl(output, F_FULLFSYNC) == 0 else {
            throw StoreError.fileSystem
        }
        completed = true
        return (
            RedactionReplacement(previous: recording, id: id, bytes: bytes, wrappedKey: wrapped, directory: "Audio"),
            nil
        )
    }

    /// `refusingLaterWords` keeps the span, so words a pass makes later from another track are refused there too. A
    /// late zero does not: its audio is silent now, and the words beside it must come back when the pass runs again
    /// (add-always-on D6.8).
    static func commitRedaction(
        _ db: Database, meeting: String, span: Range<Int>, replacements: [RedactionReplacement],
        refusingLaterWords: Bool = true
    ) throws {
        let arguments: StatementArguments = [meeting, span.upperBound, span.lowerBound]
        try GraphLifecycle.redactMeeting(db, id: meeting, span: span)
        try db.execute(
            sql: "UPDATE meeting SET redaction_generation = redaction_generation + 1 WHERE id = ?",
            arguments: [meeting])
        if refusingLaterWords {
            try db.execute(
                sql: "INSERT INTO meeting_redaction_span VALUES (?, ?, ?)",
                arguments: [meeting, span.lowerBound, span.upperBound])
        }
        try db.execute(
            sql: """
                DELETE FROM transcript_block WHERE id IN (
                    SELECT part.block_id FROM transcript_block_part part
                    JOIN transcript_segment s ON s.id = part.segment_id
                    WHERE s.meeting_id = ? AND s.start_ms < ? AND max(s.end_ms, s.start_ms + 1) > ?
                )
                """, arguments: arguments)
        try db.execute(
            sql: """
                DELETE FROM transcript_block WHERE meeting_id = ? AND start_ms < ? AND max(end_ms, start_ms + 1) > ?
                """,
            arguments: arguments)
        try db.execute(
            sql: """
                DELETE FROM transcript_segment WHERE meeting_id = ? AND start_ms < ? AND max(end_ms, start_ms + 1) > ?
                """,
            arguments: arguments)
        // A name typed for a speaker heard only in the redacted span goes too (add-meeting-speakers D8).
        try removeUnheardSpeakers(db, meetingID: meeting)
        try db.execute(sql: "INSERT OR IGNORE INTO meeting_purge_pending VALUES ('')")
        for replacement in replacements {
            let prior = replacement.previous
            try MeetingJournal.enqueueAudioPurge(db, id: prior.id, path: prior.path)
            try db.execute(
                sql: """
                    UPDATE recording SET id = ?, byte_count = ?, relative_path = ?, wrapped_file_key = ? WHERE id = ?
                    """,
                arguments: [
                    replacement.id, replacement.bytes, replacement.path, replacement.wrappedKey, prior.id,
                ])
            guard db.changesCount == 1 else { throw StoreError.conflict }
        }
    }

    static func meetingRedactionGeneration(_ db: Database, meeting: String) throws -> Int {
        guard
            let generation = try Int.fetchOne(
                db, sql: "SELECT redaction_generation FROM meeting WHERE id = ?",
                arguments: [meeting])
        else { throw StoreError.invalidJournal }
        return generation
    }

    static func checkMeetingRedaction(_ db: Database, meeting: String, generation: Int) throws {
        guard try meetingRedactionGeneration(db, meeting: meeting) == generation else { throw StoreError.conflict }
    }

    static func captionsOutsideRedactions(
        _ db: Database, meeting: String, generation: Int, drafts: [MeetingSegmentDraft]
    ) throws -> [MeetingSegmentDraft] {
        guard generation > 0 else { return drafts }
        let spans = try Row.fetchAll(
            db, sql: "SELECT start_ms, end_ms FROM meeting_redaction_span WHERE meeting_id = ?",
            arguments: [meeting]
        ).map { row in (row["start_ms"] as Int)..<(row["end_ms"] as Int) }
        return drafts.filter { draft in
            // A zero-length caption is still inside a redaction if its timestamp is covered.
            !spans.contains { span in
                span.contains(draft.startMs) || (draft.startMs < span.lowerBound && span.lowerBound < draft.endMs)
            }
        }
    }
}
