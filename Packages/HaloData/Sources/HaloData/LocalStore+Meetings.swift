import CryptoKit
import Darwin
import Foundation
import GRDB
import HaloCore

/// The meetings whose journals one successful store open recovered.
public struct MeetingRecoveryBatch: Equatable, Sendable {
    public let count: Int
    public let newestID: String

    public init(count: Int, newestID: String) {
        self.count = count
        self.newestID = newestID
    }
}

/// A recording of a meeting track that was journaling when the app stopped.
private struct InterruptedTrack: Sendable {
    let recordingID: String
    let relativePath: String
    let wrappedKey: Data
}

extension LocalStore {
    // MARK: Meeting and journal (add-meeting-capture D6)

    /// Inserts a `recording` meeting in one durable commit and returns its id. The title (from a calendar event,
    /// or nil) is not journaled; later renames are.
    @discardableResult
    public func createMeeting(
        createdAt: Date, title: String?, sourceApp: String?, inPerson: Bool, language: String?,
        calendarSeriesKey: String?, occurrenceDate: Date?, calendarProof: MeetingCalendarProof? = nil,
        comparesVoices: Bool = false
    ) async throws -> String {
        let id = Self.newID()
        let stamp = StoreTime.string(from: createdAt)
        let occurrence = occurrenceDate.map { StoreTime.string(from: $0) }
        try await exclusive {
            let check = calendarProof.map { _ in self.notesRecoveryCheck() }
            try await self.durableWrite { db in
                try db.execute(
                    sql: """
                        INSERT INTO meeting (
                          id, created_at, title, started_at, state, source_app, in_person, language,
                          calendar_series_key, occurrence_date
                        ) VALUES (?, ?, ?, ?, 'recording', ?, ?, ?, ?, ?)
                        """,
                    arguments: [
                        id, stamp, title, stamp, sourceApp, inPerson ? 1 : 0, language, calendarSeriesKey, occurrence,
                    ])
                if comparesVoices {
                    try db.execute(sql: "UPDATE meeting SET compares_voices = 1 WHERE id = ?", arguments: [id])
                }
                // Graph consent and recovery can lapse during capture. The recording still belongs to the owner.
                if let calendarProof, let check, (try? check(db)) != nil {
                    try calendarProof.insertIfCurrent(db, meetingID: id)
                }
            }
        }
        return id
    }

    /// Inserts the track's recording row (durable) and opens its `Staging/` file. The meeting must be `recording`.
    /// `startOffsetMs` places the recording on the meeting timeline (a resumed meeting appends recordings).
    /// `audioExpiresAt` nil keeps the audio forever; the sweep never removes it before the final pass is done.
    public func beginMeetingJournal(
        id: String, track: MeetingTrack, startOffsetMs: Int, createdAt: Date, audioExpiresAt: Date?
    ) async throws {
        try await exclusive {
            await self.invalidateMeetingPlayback(id)
            try await self.beginMeetingJournalNow(
                id: id, track: track, startOffsetMs: startOffsetMs, createdAt: createdAt,
                audioExpiresAt: audioExpiresAt)
        }
    }

    /// Seals one synced frame per 16,000 samples (`F_FULLFSYNC` every tenth). After a failed write the track stops
    /// taking audio; the failure is thrown once.
    public func appendMeetingAudio(id: String, track: MeetingTrack, samples: [Float]) async throws {
        try await exclusive {
            try self.appendJournalNow(
                id: Self.journalKey(meetingID: id, track: track), samples: samples, log: "meeting")
        }
    }

    /// Seals the tail and moves the file to `Audio/` in one durable commit. A track with no audio keeps no recording.
    /// A track whose write failed (mostly a full disk) keeps every complete frame written before the failure, as
    /// crash recovery does: the torn tail is cut and the file moves to `Audio/`. It keeps no recording only when no
    /// complete frame is left. If a file step fails here too, the recording stays with no frame count and the next
    /// open salvages it.
    public func finishMeetingJournal(id: String, track: MeetingTrack) async throws {
        try await exclusive {
            let end = try self.endJournal(Self.journalKey(meetingID: id, track: track), log: "meeting")
            // With no complete frame it ends like a track with no audio (a half-written first frame would read
            // as unverified evidence and be kept).
            if case .failed(let recordingID, let relativePath, let frames) = end, frames > 0 {
                try await self.salvageTrack(recordingID: recordingID, relativePath: relativePath)
                return
            }
            do {
                try await self.durableWrite { db in
                    try Self.storeEnd(db, end)
                }
            } catch let commitError {
                // The file is in `Audio/` but the row still names `Staging/` with no frame count: repair the row
                // from the file now, so the final pass has the track. If that fails too, recovery keeps it later.
                guard case .audio(let recordingID, _, _, let relativePath, _) = end else { throw commitError }
                do {
                    try await self.salvageTrack(recordingID: recordingID, relativePath: relativePath)
                } catch {
                    throw commitError
                }
                return
            }
            try await self.settleNoAudio(end)
        }
    }

    /// Keeps the complete frames of a track whose journal is no longer open (`recoverTrack`).
    func salvageTrack(recordingID: String, relativePath: String) async throws {
        guard let audioKey else { throw StoreError.notOpen }
        let wrapped = try await read { db in
            try Data.fetchOne(
                db, sql: "SELECT wrapped_file_key FROM recording WHERE id = ?", arguments: [recordingID])
        }
        guard let wrapped else { throw StoreError.invalidJournal }
        try await recoverTrack(
            InterruptedTrack(recordingID: recordingID, relativePath: relativePath, wrappedKey: wrapped),
            audioKey: audioKey)
    }

    /// Stores confirmed live captions as `live` segments. `onSpeakers` is the fallback for drafts without a route.
    public func insertLiveSegments(
        meetingID: String, track: MeetingTrack, segments: [MeetingSegmentDraft], onSpeakers: Bool,
        redactionGeneration: Int = 0
    ) async throws {
        guard !segments.isEmpty else { return }
        try await exclusive {
            try await self.write { db in
                try Self.checkMeetingRedaction(db, meeting: meetingID, generation: redactionGeneration)
                let inPerson = try Self.inPerson(db, meetingID: meetingID)
                let allowed = try Self.captionsOutsideRedactions(
                    db, meeting: meetingID, generation: redactionGeneration, drafts: segments)
                for segment in allowed {
                    let taint = MeetingJournal.taint(
                        track: track, inPerson: inPerson, onSpeakers: segment.capturedOnSpeakers ?? onSpeakers)
                    try Self.insertSegment(db, meetingID: meetingID, track: track, pass: .live, segment, taint: taint)
                }
            }
        }
    }

    /// Stores one span: a gap, a stretch on speakers or a bleed gate.
    public func addSpan(meetingID: String, _ span: MeetingSpan) async throws {
        try await exclusive {
            try await self.write { db in
                try Self.insertMeetingSpan(db, meetingID: meetingID, span)
            }
        }
    }

    /// Return the generation from the same durable commit that starts the new live pass.
    @discardableResult
    public func resumeMeeting(id: String, gapStartMs: Int, gapEndMs: Int) async throws -> Int {
        let span = MeetingSpan(track: nil, startMs: gapStartMs, endMs: gapEndMs, reason: .paused)
        return try await exclusiveWithMeetingGraphWithdrawal(id: id) {
            await self.invalidateMeetingPlayback(id)
            return try await self.durableWrite { db in
                try db.execute(
                    sql: """
                        UPDATE meeting SET state = 'recording', ended_at = NULL, duration_ms = NULL,
                          auto_stop_reason = NULL
                        WHERE id = ? AND trashed_at IS NULL AND state NOT IN ('recording', 'paused')
                        """,
                    arguments: [id])
                guard db.changesCount == 1 else { throw StoreError.invalidJournal }
                try Self.insertMeetingSpan(db, meetingID: id, span)
                return try Self.meetingRedactionGeneration(db, meeting: id)
            }
        }
    }

    static func insertMeetingSpan(_ db: Database, meetingID: String, _ span: MeetingSpan) throws {
        try db.execute(
            sql: """
                INSERT INTO meeting_span (id, meeting_id, track, start_ms, end_ms, reason)
                VALUES (?, ?, ?, ?, ?, ?)
                """,
            arguments: [
                Self.newID(), meetingID, span.track?.rawValue, span.startMs, span.endMs, span.reason.rawValue,
            ])
    }

    /// Stores the state in a durable commit, with the end time, duration and auto-stop reason when given. Reaching
    /// `recording` (a start, or Resume after a stop) clears the end time, duration and auto-stop reason, so a later
    /// recovery measures the recordings and a later stop stores its own. Reaching `done` runs the retention sweep
    /// when this meeting's audio window has passed, so Until transcribed audio goes as soon as the final transcript
    /// is stored.
    public func setMeetingState(
        id: String, _ state: MeetingState, endedAt: Date? = nil, durationMs: Int? = nil, autoStopReason: String? = nil
    ) async throws {
        let ended = endedAt.map { StoreTime.string(from: $0) }
        let now = Date()
        let stamp = StoreTime.string(from: now)
        let sql =
            state == .recording
            ? "UPDATE meeting SET state = ?, ended_at = ?, duration_ms = ?, auto_stop_reason = ? WHERE id = ?"
            : """
            UPDATE meeting SET state = ?, ended_at = COALESCE(?, ended_at),
              duration_ms = COALESCE(?, duration_ms), auto_stop_reason = COALESCE(?, auto_stop_reason)
            WHERE id = ?
            """
        try await exclusiveWithMeetingGraphWithdrawal(id: id, when: state != .done) {
            if state == .recording || state == .paused || state == .processing {
                await self.invalidateMeetingPlayback(id)
            }
            let due = try await self.durableWrite { db -> Bool in
                try db.execute(sql: sql, arguments: [state.rawValue, ended, durationMs, autoStopReason, id])
                guard db.changesCount > 0 else { throw StoreError.invalidJournal }
                guard state == .done else { return false }
                return try Self.audioDue(db, meetingID: id, at: stamp)
            }
            if due { try await self.retainNow(at: now) }
        }
    }

    /// The final pass finished: `done` in a durable commit, then the retention sweep when the audio window has
    /// passed. Refused (`invalidJournal`) while the meeting is journaling again, so a pass that loses the race with
    /// Resume never ends a recording meeting or lets the sweep reach its open journal.
    public func markFinalDone(id: String, redactionGeneration: Int = 0) async throws {
        let now = Date()
        let stamp = StoreTime.string(from: now)
        try await exclusive {
            let due = try await self.durableWrite { db -> Bool in
                try Self.checkMeetingRedaction(db, meeting: id, generation: redactionGeneration)
                try db.execute(
                    sql: "UPDATE meeting SET state = 'done' WHERE id = ? AND state NOT IN ('recording', 'paused')",
                    arguments: [id])
                guard db.changesCount > 0 else { throw StoreError.invalidJournal }
                return try Self.audioDue(db, meetingID: id, at: stamp)
            }
            if due { try await self.retainNow(at: now) }
        }
    }

    /// True when one of the meeting's recordings has an audio window that has passed.
    private static func audioDue(_ db: Database, meetingID: String, at stamp: String) throws -> Bool {
        try Bool.fetchOne(
            db,
            sql: """
                SELECT EXISTS (
                  SELECT 1 FROM recording WHERE subject_kind = 'meeting' AND subject_id = ?
                    AND audio_expires_at IS NOT NULL AND audio_expires_at <= ?)
                """,
            arguments: [meetingID, stamp]) ?? false
    }

    /// The meeting language (D9): a setting of the meeting, not journaled.
    public func setMeetingLanguage(id: String, language: String?) async throws {
        try await updateMeeting(id: id, sql: "UPDATE meeting SET language = ? WHERE id = ?", [language, id])
    }

    /// Atomically request another pass without taking a recording or a trashed meeting out of its state. With
    /// `comparesVoices` (Tell Speakers Apart for a meeting recorded without it, add-meeting-speakers D11) the same write
    /// records that the owner chose to have its voices compared, so its next pass separates and a refused pass leaves
    /// the flag as it was. The flag is not journaled: the owner chose it for this meeting, and the pass can be redone.
    /// It is refused for a conversation, whose voices are never compared (add-always-on D14).
    public func prepareFinalTranscript(id: String, language: String?, comparesVoices: Bool = false) async throws {
        try await exclusiveWithMeetingGraphWithdrawal(id: id) {
            await self.invalidateMeetingPlayback(id)
            try await durableWrite { db in
                try db.execute(
                    sql: """
                        UPDATE meeting SET state = 'processing', language = COALESCE(?, language), auto_stop_reason = NULL,
                          compares_voices = CASE WHEN ? THEN 1 ELSE compares_voices END
                        WHERE id = ? AND trashed_at IS NULL AND state NOT IN ('recording', 'paused')
                          AND NOT (? AND origin = 'heard')
                        """, arguments: [language, comparesVoices, id, comparesVoices])
                guard db.changesCount == 1 else { throw StoreError.invalidJournal }
            }
        }
    }

    public func setOthersCaptured(id: String, _ value: OthersCaptured) async throws {
        try await updateMeeting(
            id: id, sql: "UPDATE meeting SET others_captured = ? WHERE id = ?", [value.rawValue, id])
    }

    /// A final pass that stopped part way: state `failed` and where it stopped on the meeting timeline. Refused
    /// (`invalidJournal`) if the meeting is in Trash or journaling again (Resume won the race).
    public func markFinalFailed(id: String, stoppedMs: Int, redactionGeneration: Int = 0) async throws {
        try await updateMeeting(
            id: id,
            sql: """
                UPDATE meeting SET state = 'failed', final_stopped_ms = ?
                WHERE id = ? AND trashed_at IS NULL AND state NOT IN ('recording', 'paused')
                  AND redaction_generation = ?
                """,
            [stoppedMs, id, redactionGeneration], withdrawGraph: true)
    }

    /// Publishes all decoded tracks, metadata and `done` in one durable transaction. A track without kept audio
    /// is left alone. Only after publication can Until transcribed retention remove audio. `recordings` is what the pass
    /// read, by default what the library holds now: in a conversation only their words are replaced (`unheardLines`).
    public func commitFinalTranscript(
        id: String, tracks: [MeetingTrack: MeetingTranscript], redactionGeneration: Int = 0,
        read recordings: [MeetingRecordingInfo]? = nil
    ) async throws {
        let now = Date()
        let stamp = StoreTime.string(from: now)
        try await exclusiveWithMeetingGraphWithdrawal(id: id, when: !tracks.isEmpty) {
            try Task.checkCancellation()
            let (due, erased) = try await self.durableWrite { db -> (Bool, Bool) in
                let indexed = try Self.hasMeetingChunks(db, id)
                try Self.checkMeetingRedaction(db, meeting: id, generation: redactionGeneration)
                try db.execute(
                    sql: """
                        UPDATE meeting SET state = 'done', final_stopped_ms = NULL
                        WHERE id = ? AND trashed_at IS NULL AND state NOT IN ('recording', 'paused')
                        """, arguments: [id])
                guard db.changesCount > 0 else { throw StoreError.invalidJournal }
                var erasedGraph = false
                for track in MeetingTrack.allCases {
                    guard let transcript = tracks[track] else { continue }
                    let drafts = transcript.segments.map {
                        MeetingSegmentDraft(
                            startMs: $0.startMilliseconds, endMs: $0.endMilliseconds, text: $0.text, gated: $0.gated,
                            speaker: $0.speaker)
                    }
                    if try Self.replaceTrackSegments(
                        db, meetingID: id, track: track, drafts: drafts, engine: transcript.engine.rawValue,
                        ms: transcript.decodeMilliseconds, redactionGeneration: redactionGeneration, read: recordings)
                    {
                        erasedGraph = true
                    }
                }
                let erasedIndex = try indexed && !Self.hasMeetingChunks(db, id)
                return (try Self.audioDue(db, meetingID: id, at: stamp), erasedIndex || erasedGraph)
            }
            if erased { try await self.requireFullTruncate() }
            if due {
                do {
                    try await self.retainNow(at: now)
                } catch {
                    // The transcript is already committed. A later retention sweep can retry.
                    HaloLog.store.notice("retention failed reason=meetingAudio")
                }
            }
        }
    }

    /// The final pass for one track in one transaction: the track's `live` (and any earlier `final`) segments go,
    /// the `final` ones come in with `transcript_fts` following, so search never sees both. Taint comes from the
    /// in-person flag and the stored `speakers` spans. `ms` is the pass time stored as `final_ms`.
    public func replaceSegments(
        meetingID: String, track: MeetingTrack, with segments: [MeetingSegmentDraft], engine: String, ms: Int,
        redactionGeneration: Int = 0
    ) async throws {
        try await exclusiveWithMeetingGraphWithdrawal(id: meetingID) {
            let erased = try await self.write { db in
                let indexed = try Self.hasMeetingChunks(db, meetingID)
                try Self.checkMeetingRedaction(db, meeting: meetingID, generation: redactionGeneration)
                let erasedGraph = try Self.replaceTrackSegments(
                    db, meetingID: meetingID, track: track, drafts: segments, engine: engine, ms: ms,
                    redactionGeneration: redactionGeneration)
                return try erasedGraph || (indexed && !Self.hasMeetingChunks(db, meetingID))
            }
            if erased { try await self.requireFullTruncate() }
        }
    }

    private static func hasMeetingChunks(_ db: Database, _ id: String) throws -> Bool {
        guard try db.tableExists("retrieval_chunk") else { return false }
        return try Int.fetchOne(
            db, sql: "SELECT 1 FROM retrieval_chunk WHERE meeting_id = ? LIMIT 1", arguments: [id]) != nil
    }

    private static func replaceTrackSegments(
        _ db: Database, meetingID: String, track: MeetingTrack, drafts: [MeetingSegmentDraft], engine: String, ms: Int,
        redactionGeneration: Int, read recordings: [MeetingRecordingInfo]? = nil
    ) throws -> Bool {
        let segments = try captionsOutsideRedactions(
            db, meeting: meetingID, generation: redactionGeneration, drafts: drafts)
        let inPerson = try Self.inPerson(db, meetingID: meetingID)
        let speakers = try Row.fetchAll(
            db,
            sql: """
                SELECT start_ms, end_ms FROM meeting_span
                WHERE meeting_id = ? AND reason = 'speakers' AND (track IS NULL OR track = ?)
                """,
            arguments: [meetingID, track.rawValue]
        ).map { row -> (Int, Int) in (row["start_ms"], row["end_ms"]) }
        func segmentTaint(_ segment: MeetingSegmentDraft) -> SegmentTaint {
            let onSpeakers = speakers.contains { $0.0 < segment.endMs && segment.startMs < $0.1 }
            return MeetingJournal.taint(track: track, inPerson: inPerson, onSpeakers: onSpeakers)
        }
        let stored = try Row.fetchAll(
            db,
            sql: """
                SELECT * FROM transcript_segment WHERE meeting_id = ? AND track = ? ORDER BY rowid
                """, arguments: [meetingID, track.rawValue])
        let kept = try unheardLines(db, meetingID: meetingID, track: track, stored: stored, read: recordings)
        let current = kept.isEmpty ? stored : stored.filter { !kept.contains($0["id"]) }
        let separates = try hasSpeakers(db)
        let ordinals =
            try separates
            ? Dictionary(
                uniqueKeysWithValues: Row.fetchAll(
                    db, sql: "SELECT id, ordinal FROM meeting_speaker WHERE meeting_id = ? AND track = ?",
                    arguments: [meetingID, track.rawValue]
                ).map { ($0["id"] as String, $0["ordinal"] as Int) }) : [:]
        let assignments = MeetingSpeakerMap.assign(
            old: current.map {
                MeetingSpeakerMap.OldLine(
                    startMs: $0["start_ms"], endMs: $0["end_ms"], speakerID: $0["speaker_id"],
                    moved: ($0["speaker_moved"] as Bool?) ?? false)
            },
            new: segments.map { MeetingSpeakerMap.NewLine(startMs: $0.startMs, endMs: $0.endMs, speaker: $0.speaker) },
            ordinals: ordinals)
        let unchanged =
            current.count == segments.count
            && zip(zip(current, segments), assignments).allSatisfy { pair, assignment in
                let (row, segment) = pair
                let speaker: String?
                switch assignment.speaker {
                case .new: return false
                case .existing(let id): speaker = id
                case nil: speaker = nil
                }
                return (row["pass"] as String) == "final" && (row["start_ms"] as Int) == segment.startMs
                    && (row["end_ms"] as Int) == segment.endMs && (row["gated"] as Bool) == segment.gated
                    && (row["taint"] as String) == segmentTaint(segment).rawValue
                    && (row["text"] as String).utf8.elementsEqual(segment.text.utf8)
                    && (row["speaker_id"] as String?) == speaker
                    && ((row["speaker_moved"] as Bool?) ?? false) == assignment.moved
            }
        var erasedGraph = false
        if !unchanged {
            erasedGraph = try GraphLifecycle.removeMeeting(db, id: meetingID, track: track.rawValue)
            if try db.columns(in: "meeting").contains(where: { $0.name == "retrieval_revision" }) {
                try db.execute(
                    sql: "UPDATE meeting SET retrieval_revision = retrieval_revision + 1 WHERE id = ?",
                    arguments: [meetingID])
            }
            var blocks = try TranscriptBlocks.snapshot(db, meeting: meetingID, track: track)
            try db.execute(
                sql: """
                    DELETE FROM transcript_segment WHERE meeting_id = ? AND track = ?
                      AND id NOT IN (SELECT value FROM json_each(?))
                    """,
                arguments: [
                    meetingID, track.rawValue, String(decoding: try JSONEncoder().encode(kept), as: UTF8.self),
                ])
            if !kept.isEmpty { blocks = try TranscriptBlocks.broken(db, blocks, meeting: meetingID, track: track) }
            let added = try Self.addSpeakers(
                db, meetingID: meetingID, track: track, assignments: assignments,
                after: ordinals.values.max() ?? 0)
            for (segment, assignment) in zip(segments, assignments) {
                let speaker: String? =
                    switch assignment.speaker {
                    case .existing(let id): id
                    case .new(let index): added[index]
                    case nil: nil
                    }
                try Self.insertSegment(
                    db, meetingID: meetingID, track: track, pass: .final, segment, taint: segmentTaint(segment),
                    speakerID: speaker, speakerMoved: assignment.moved)
            }
            try TranscriptBlocks.remap(db, blocks, meeting: meetingID, track: track)
            if separates { try Self.removeUnheardSpeakers(db, meetingID: meetingID) }
        }
        if track == .others, assignments.contains(where: { $0.speaker != nil }) {
            // The call's speakers take the place of the call audio's name, which nothing shows from here on and the
            // owner can no longer rename, so it goes, journaled under its own message: nobody renamed it (D9).
            _ = try MeetingJournal.set(
                db, meetingID: meetingID, field: "speaker_others", value: nil,
                messageKey: "meeting.speakersReplaceCallName",
                createdAt: StoreTime.string(from: Date()))
        }
        try db.execute(
            sql: "UPDATE meeting SET final_engine = ?, final_ms = ? WHERE id = ?",
            arguments: [engine, ms, meetingID])
        return erasedGraph
    }

    /// How long before its audio begins a pass can time a line, because the recognizer places words in steps.
    private static let lineLeadMs = 200

    /// The stored lines of a conversation that began where a pass had no audio, by id. Its audio expires piece by piece
    /// while its words keep a longer limit of their own (add-always-on D9), so a pass written again, by Redo or after a
    /// late zero, hears only what is left and may replace only that. Empty for a meeting, whose words it replaces whole.
    private static func unheardLines(
        _ db: Database, meetingID: String, track: MeetingTrack, stored: [Row], read recordings: [MeetingRecordingInfo]?
    ) throws -> Set<String> {
        guard !stored.isEmpty, let meeting = try storedMeeting(db, id: meetingID), meeting.origin == .heard
        else { return [] }
        let heard = (recordings ?? meeting.recordings).filter { $0.track == track && $0.frameCount > 0 }
            .map { ($0.startOffsetMs - lineLeadMs)..<($0.startOffsetMs + $0.frameCount * 1_000) }
        return Set(
            stored.compactMap { line in
                let start: Int = line["start_ms"]
                return heard.contains { $0.contains(start) } ? nil : line["id"]
            })
    }

    // MARK: Journaled fields

    /// Renames the meeting through the change journal (`meeting.rename`). Nil when the title is unchanged.
    @discardableResult
    public func renameMeeting(id: String, title: String?, at time: Date) async throws -> String? {
        try await journalSet(id: id, field: "title", value: title, key: "meeting.rename", at: time)
    }

    /// Renames the Others label (`meeting.renameSpeaker`); nil shows "Others". Nil when unchanged.
    @discardableResult
    public func renameOthersSpeaker(id: String, label: String?, at time: Date) async throws -> String? {
        try await journalSet(id: id, field: "speaker_others", value: label, key: "meeting.renameSpeaker", at: time)
    }

    /// Sets the in-person flag (`meeting.inPerson`). On marks every Me segment `mixed`. Nil when unchanged.
    @discardableResult
    public func setInPerson(id: String, _ inPerson: Bool, at time: Date) async throws -> String? {
        try await journalSet(id: id, field: "in_person", value: inPerson ? "1" : "0", key: "meeting.inPerson", at: time)
    }

    /// Names the meeting's speakers in one change set (`meeting.nameSpeakers`, add-meeting-speakers D9, D10): speaker
    /// id to typed name, nil, blank, invisible or a reserved word ("Me", "Others", "Speaker 2") to clear it. Returns
    /// the set for Undo, or nil when no name changed. A speaker a Redo removed is skipped. Refused (`invalidJournal`)
    /// for a speaker of another meeting or a meeting in Trash.
    @discardableResult
    public func nameMeetingSpeakers(meetingID: String, names: [String: String?], at time: Date) async throws -> String?
    {
        let stamp = StoreTime.string(from: time)
        return try await exclusive {
            try await self.write { db in
                try MeetingSpeakerJournal.name(db, meeting: meetingID, names: names, createdAt: stamp)
            }
        }
    }

    // MARK: Trash

    /// Moves the meeting to Trash through the journal, hiding it from search and lists. Its audio stays, encrypted
    /// and playable, so Restore puts back everything its audio window still allows; it is crypto-shredded by Empty
    /// Trash, Delete Now, the 30-day Trash purge or its audio window, which keeps running in Trash (retention expiry
    /// erases in place and never waits for the purge). Returns the change set id for Undo. A meeting still
    /// journaling audio is refused.
    @discardableResult
    public func trashMeeting(id: String, at time: Date) async throws -> String {
        let stamp = StoreTime.string(from: time)
        return try await exclusiveWithGraphWithdrawal {
            await self.invalidateMeetingPlayback(id)
            return try await self.write { db in
                try MeetingJournal.trash(db, meetingID: id, createdAt: stamp)
            }
        }
    }

    /// Returns a trashed meeting with its title, transcript and whatever audio its window left, and returns the
    /// change set id.
    @discardableResult
    public func restoreMeeting(id: String, at time: Date) async throws -> String {
        let stamp = StoreTime.string(from: time)
        return try await exclusive {
            try await self.write { db in
                try MeetingJournal.restore(db, meetingID: id, createdAt: stamp)
            }
        }
    }

    /// Purges the meeting now: its recordings, segments, spans and FTS rows, then the row itself.
    public func deleteMeetingNow(id: String) async throws {
        let handlers = derivedHandlers
        try await exclusiveWithGraphWithdrawal {
            await self.invalidateMeetingPlayback(id)
            try await self.write { db in
                try Self.purgeInactiveMeeting(db, id: id, handlers: handlers)
            }
            try await self.requireFullTruncate()
            try await self.finishMeetingPurgesAfterTruncate()
        }
    }

    /// Under the exclusive store gate, keep the entire receipt until every unlink succeeds.
    func finishMeetingPurgesAfterTruncate() async throws {
        let pending = try await read { db in
            try String.fetchAll(db, sql: "SELECT relative_path FROM meeting_purge_pending")
        }
        guard !pending.isEmpty else { return }
        try unlinkPurgedMeetingAudio(pending)
        try await write { db in
            try db.execute(sql: "DELETE FROM meeting_purge_pending")
        }
        try await requireFullTruncate()
    }

    private func unlinkPurgedMeetingAudio(_ pending: [String]) throws {
        var byDirectory: [String: [String]] = [:]
        for path in pending where !path.isEmpty {
            let id = try fileURL(path).deletingPathExtension().lastPathComponent
            let filename = "\(id).haloaudio"
            guard UUID(uuidString: id) != nil,
                path == "Audio/\(filename)" || path == "Staging/\(filename)"
            else { throw StoreError.invalidPath }
            let directory = path.hasPrefix("Audio/") ? "Audio" : "Staging"
            byDirectory[directory, default: []].append(filename)
        }
        guard !byDirectory.isEmpty else { return }
        let flags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
        let library = Darwin.open(root.path, flags)
        guard library >= 0 else { throw StoreError.fileSystem }
        defer { _ = Darwin.close(library) }
        for (directory, names) in byDirectory {
            let folder = openat(library, directory, flags)
            if folder < 0, errno == ENOENT { continue }
            guard folder >= 0 else { throw StoreError.fileSystem }
            defer { _ = Darwin.close(folder) }
            // Keep the directory anchored even if the pathname changes. Never recurse into a directory.
            for filename in names {
                guard unlinkat(folder, filename, 0) == 0 || errno == ENOENT else { throw StoreError.fileSystem }
            }
            guard fsync(folder) == 0 else { throw StoreError.fileSystem }
        }
    }

    static func purgeInactiveMeeting(_ db: Database, id: String, handlers: [any DerivedDataHandler]) throws {
        let state = try String.fetchOne(db, sql: "SELECT state FROM meeting WHERE id = ?", arguments: [id])
        guard let state, state != MeetingState.recording.rawValue, state != MeetingState.paused.rawValue
        else { throw StoreError.invalidJournal }
        try MeetingJournal.purge(db, meetingID: id, handlers: handlers)
    }

    // MARK: Retention

    /// How long a meeting whose final pass failed keeps audio past its window, counted from when it ended, so the
    /// owner can try the pass again (#193). The meeting page names the day the audio goes.
    public static let failedMeetingAudioGrace: TimeInterval = 7 * 86_400

    /// The meetings whose passed audio windows retention acts on, with one argument, the sweep instant (#193):
    /// finished meetings; failed ones once `failedMeetingAudioGrace` has passed since they ended; and every meeting
    /// in Trash that is not journaling, because no final pass writes to a meeting in Trash.
    /// Conversations are not here: their audio limit is a rule of its own (`sweepHeard`, add-always-on D9).
    static let sweepableMeetingsSQL = """
        SELECT id FROM meeting WHERE origin = 'meeting' AND (state = 'done'
          OR (state = 'failed' AND strftime(
            '%Y-%m-%dT%H:%M:%SZ', COALESCE(ended_at, created_at), '+\(Int(failedMeetingAudioGrace)) seconds') <= ?)
          OR (trashed_at IS NOT NULL AND state NOT IN ('recording', 'paused')))
        """

    /// When retention erases the audio of a meeting whose final pass failed: its earliest audio window, but not
    /// before `failedMeetingAudioGrace` after it ended. Nil when its audio is kept forever or is gone, and for a
    /// conversation, which has no grace.
    public static func failedMeetingAudioDeletion(_ record: MeetingRecord) -> Date? {
        guard record.origin == .meeting else { return nil }
        let windows = record.recordings.filter { $0.frameCount > 0 }.compactMap(\.audioExpiresAt)
        guard let window = windows.min() else { return nil }
        return max(window, (record.endedAt ?? record.createdAt).addingTimeInterval(failedMeetingAudioGrace))
    }

    /// Recomputes the meeting recordings' audio window from their `created_at`, then sweeps: one track's when `track`
    /// is given (Keep my audio and Keep call audio are separate windows, owner decision 2026-12-07), every track's
    /// when nil. `audioSeconds` nil keeps audio forever; `untilTranscribed` expires it now, so it goes once the final
    /// pass is done. The sweep removes audio only of the meetings `sweepableMeetingsSQL` names: never of a meeting
    /// journaling or waiting for its final pass outside Trash, and of a failed one only after its grace. A
    /// conversation keeps its own limits (`applyHeardRetention`).
    public func applyMeetingRetention(
        track: MeetingTrack? = nil, audioSeconds: TimeInterval?, untilTranscribed: Bool, at instant: Date
    ) async throws {
        let audio = untilTranscribed ? nil : audioSeconds.map { "+\(Int($0.rounded())) seconds" }
        let stamp = StoreTime.string(from: instant)
        let only = track?.rawValue
        try await exclusive {
            try await self.write { db in
                let window = """
                    (CASE WHEN ? THEN ? WHEN ? IS NULL THEN NULL
                      ELSE strftime('%Y-%m-%dT%H:%M:%SZ', created_at, ?) END)
                    """
                try db.execute(
                    sql: """
                        UPDATE recording SET audio_expires_at = \(window)
                        WHERE subject_kind = 'meeting' AND (? IS NULL OR track = ?)
                          AND subject_id IN (SELECT id FROM meeting WHERE origin = 'meeting')
                          AND audio_expires_at IS NOT \(window)
                        """,
                    arguments: [
                        untilTranscribed, stamp, audio, audio, only, only, untilTranscribed, stamp, audio, audio,
                    ])
            }
            try await self.retainNow(at: instant)
        }
    }

    /// How many meetings the sweep may act on (finished, failed past their grace, or in Trash) have audio of `track`
    /// (every track when nil) recorded at or before `date`: the meetings a shorter window erases now (D17). Nil
    /// `date` counts every such meeting with that audio (Until transcribed).
    public func meetingAudioCount(track: MeetingTrack? = nil, createdBefore date: Date?) async throws -> Int {
        let stamp = date.map { StoreTime.string(from: $0) }
        let now = StoreTime.string(from: Date())
        let only = track?.rawValue
        return try await exclusive {
            try await self.read { db in
                try Int.fetchOne(
                    db,
                    sql: """
                        SELECT COUNT(DISTINCT m.id) FROM meeting m
                        JOIN recording r ON r.subject_kind = 'meeting' AND r.subject_id = m.id
                        WHERE m.id IN (\(Self.sweepableMeetingsSQL)) AND r.frame_count > 0
                          AND (? IS NULL OR r.created_at <= ?) AND (? IS NULL OR r.track = ?)
                        """,
                    arguments: [now, stamp, stamp, only, only]) ?? 0
            }
        }
    }

    /// Delete All Meeting Audio (D17): crypto-shreds the audio of every meeting that is not recording and not waiting
    /// for its final pass, in the existing delete order. A meeting in Trash is never waiting: no pass writes to it
    /// (#193). Titles and transcripts stay, and so does the audio of conversations.
    public func deleteAllMeetingAudio() async throws {
        let filter = """
            subject_kind = 'meeting' AND subject_id NOT IN (
              SELECT id FROM meeting WHERE origin = 'heard' OR state IN ('recording', 'paused')
                OR (trashed_at IS NULL AND state IN ('processing', 'interrupted')))
            """
        try await exclusive {
            try await self.invalidateMeetingPlayback(sql: "SELECT subject_id FROM recording WHERE \(filter)")
            try await self.shred(pathsSQL: "SELECT relative_path FROM recording WHERE \(filter)", arguments: []) { db in
                try db.execute(sql: "DELETE FROM recording WHERE \(filter)")
            }
        }
    }

    /// Links a meeting to the calendar event found after a late Calendar grant (D14): the title is set only while it
    /// is still the default, and the series key and occurrence only while they are empty. Not journaled, like the
    /// title a meeting gets at creation.
    public func linkMeetingCalendar(id: String, title: String, seriesKey: String?, occurrenceDate: Date) async throws {
        let occurrence = StoreTime.string(from: occurrenceDate)
        try await exclusive {
            try await self.write { db in
                try db.execute(
                    sql: """
                        UPDATE meeting SET
                          title = CASE WHEN title IS NULL OR trim(title) = '' THEN ? ELSE title END,
                          calendar_series_key = COALESCE(calendar_series_key, ?),
                          occurrence_date = COALESCE(occurrence_date, ?)
                        WHERE id = ? AND origin = 'meeting'
                        """,
                    arguments: [title, seriesKey, occurrence, id])
            }
        }
    }

    // MARK: Reads

    /// The ids of meetings in `states`, oldest first, trashed ones excluded: launch recovery finds the meetings that
    /// still wait for their final pass (`interrupted`, `processing`). A conversation is in `heardIDs(in:)` only, so
    /// nothing that runs meetings' passes ever takes one (add-always-on D17).
    public func meetingIDs(in states: [MeetingState]) async throws -> [String] {
        try await ids(of: .meeting, in: states)
    }

    func ids(of origin: MeetingOrigin, in states: [MeetingState]) async throws -> [String] {
        guard !states.isEmpty else { return [] }
        let marks = Array(repeating: "?", count: states.count).joined(separator: ", ")
        return try await exclusive {
            try await self.read { db in
                try String.fetchAll(
                    db,
                    sql: """
                        SELECT id FROM meeting WHERE state IN (\(marks)) AND trashed_at IS NULL AND origin = ?
                        ORDER BY created_at, id
                        """,
                    arguments: StatementArguments(states.map(\.rawValue) + [origin.rawValue]))
            }
        }
    }

    /// One meeting with its recordings and spans, or nil. A trashed meeting still reads.
    public func meeting(id: String) async throws -> MeetingRecord? {
        try await exclusive {
            try await self.read { db in
                try Self.storedMeeting(db, id: id)
            }
        }
    }

    /// Keep the page's transcript and audio membership at the same generation, even during a redaction.
    /// A visible meeting may still be recording or have lost its audio to retention.
    public func meetingPlaybackSnapshot(id: String) async throws -> MeetingPlaybackSnapshot? {
        try await exclusive {
            try await self.read { db in try Self.storedMeetingPlaybackSnapshot(db, id: id) }
        }
    }

    public func observeMeetingPlayback(_ id: String) throws -> AsyncThrowingStream<MeetingPlaybackSnapshot?, Error> {
        try observeLibrary { db in try Self.storedMeetingPlaybackSnapshot(db, id: id) }
    }

    static func storedMeetingPlaybackSnapshot(_ db: Database, id: String) throws -> MeetingPlaybackSnapshot? {
        guard let record = try storedMeeting(db, id: id), record.trashedAt == nil else { return nil }
        return try MeetingPlaybackSnapshot(
            record: record, segments: storedMeetingSegments(db, id: id), speakers: storedMeetingSpeakers(db, id: id))
    }

    private static func storedMeeting(_ db: Database, id: String) throws -> MeetingRecord? {
        guard let row = try Row.fetchOne(db, sql: "SELECT * FROM meeting WHERE id = ?", arguments: [id])
        else { return nil }
        let recordings = try Row.fetchAll(
            db,
            sql: """
                SELECT id, track, start_offset_ms, frame_count, audio_expires_at FROM recording
                WHERE subject_kind = 'meeting' AND subject_id = ?
                ORDER BY start_offset_ms, track, id
                """,
            arguments: [id]
        ).map { row -> MeetingRecordingInfo in
            let track: String? = row["track"]
            let expires: String? = row["audio_expires_at"]
            return MeetingRecordingInfo(
                id: row["id"], track: track.flatMap(MeetingTrack.init(rawValue:)) ?? .me,
                startOffsetMs: row["start_offset_ms"], frameCount: row["frame_count"],
                audioExpiresAt: expires.flatMap(StoreTime.date(from:)))
        }
        let spans = try Row.fetchAll(
            db,
            sql: """
                SELECT track, start_ms, end_ms, reason FROM meeting_span
                WHERE meeting_id = ? ORDER BY start_ms, id
                """,
            arguments: [id]
        ).compactMap { row -> MeetingSpan? in
            let track: String? = row["track"]
            let reason: String = row["reason"]
            guard let reason = MeetingSpanReason(rawValue: reason) else { return nil }
            return MeetingSpan(
                track: track.flatMap(MeetingTrack.init(rawValue:)), startMs: row["start_ms"],
                endMs: row["end_ms"], reason: reason)
        }
        return try Self.meetingRecord(row, recordings: recordings, spans: spans)
    }

    /// The meeting's segments on the meeting timeline, in time order.
    public func meetingSegments(id: String) async throws -> [MeetingSegment] {
        try await exclusive {
            try await self.read { db in
                try Self.storedMeetingSegments(db, id: id)
            }
        }
    }

    static func storedMeetingSegments(_ db: Database, id: String) throws -> [MeetingSegment] {
        try Row.fetchAll(
            db,
            sql: """
                SELECT * FROM transcript_segment
                WHERE meeting_id = ? ORDER BY start_ms, track, rowid
                """,
            arguments: [id]
        ).map { row in
            let track: String = row["track"]
            let pass: String = row["pass"]
            let taint: String = row["taint"]
            let gated: Int = row["gated"]
            guard let track = MeetingTrack(rawValue: track), let pass = TranscriptPass(rawValue: pass),
                let taint = SegmentTaint(rawValue: taint)
            else { throw StoreError.invalidJournal }
            return MeetingSegment(
                id: row["id"], track: track, pass: pass, startMs: row["start_ms"], endMs: row["end_ms"],
                text: row["text"], taint: taint, gated: gated == 1, speakerID: row["speaker_id"],
                speakerMoved: (row["speaker_moved"] as Bool?) ?? false)
        }
    }

    /// The meeting's speakers by track and ordinal, with a linked person's name.
    public func meetingSpeakers(id: String) async throws -> [MeetingSpeakerRecord] {
        try await exclusive {
            try await self.read { db in try Self.storedMeetingSpeakers(db, id: id) }
        }
    }

    static func storedMeetingSpeakers(_ db: Database, id: String) throws -> [MeetingSpeakerRecord] {
        guard try hasSpeakers(db) else { return [] }
        return try Row.fetchAll(
            db,
            sql: """
                SELECT s.id, s.track, s.ordinal, s.name, s.person_id, e.display_name, s.is_owner, s.named_by,
                  s.merged_into
                FROM meeting_speaker s LEFT JOIN entity e ON e.id = s.person_id
                WHERE s.meeting_id = ? ORDER BY s.track, s.ordinal, s.id
                """,
            arguments: [id]
        ).map { row in
            let track: String = row["track"]
            let namedBy: String? = row["named_by"]
            guard let track = MeetingTrack(rawValue: track) else { throw StoreError.invalidJournal }
            return MeetingSpeakerRecord(
                id: row["id"], track: track, ordinal: row["ordinal"], name: row["name"], personID: row["person_id"],
                personName: row["display_name"], isOwner: row["is_owner"],
                namedBy: namedBy.flatMap(MeetingSpeakerNamer.init(rawValue:)), mergedInto: row["merged_into"])
        }
    }

    // MARK: Recovery

    /// Recovers one meeting left `recording` or `paused` (the wake path, D5): closes its open journals, keeps every
    /// complete frame, drops torn tails, finishes the files and sets the meeting `interrupted`, or a conversation
    /// `processing`: it ended there, and nobody resumes one. False when the meeting was not journaling.
    @discardableResult
    public func recoverMeeting(id: String) async throws -> Bool {
        try await exclusive {
            try await self.recoverMeetingNow(id: id)
        }
    }

    /// Every meeting left journaling at the last stop, recovered at open. One meeting's failure leaves it for the
    /// next launch and never stops the library from opening. A conversation is recovered the same way and not counted:
    /// nobody is told "Recovered 1 meeting." for one (add-always-on D8).
    func recoverMeetingsNow() async throws -> MeetingRecoveryBatch? {
        let interrupted = try await read { db in
            try Row.fetchAll(
                db,
                sql: """
                    SELECT id, origin = 'heard' AS is_heard FROM meeting WHERE state IN ('recording', 'paused')
                    ORDER BY created_at, id
                    """
            ).map { row in (id: row["id"] as String, isHeard: row["is_heard"] as Bool) }
        }
        var count = 0
        var newestID: String?
        for (id, isHeard) in interrupted {
            do {
                if try await recoverMeetingNow(id: id), !isHeard {
                    count += 1
                    newestID = id
                }
            } catch {
                let reason = (error as? StoreError)?.reason ?? "other"
                HaloLog.store.notice("meeting journal failed reason=\(reason, privacy: .public)")
            }
        }
        // A stopped meeting whose track could not be salvaged at its finish (a file step or the commit failed too)
        // keeps that recording with no frame count; nothing journals at open, so salvage it now.
        let leftover = try await read { db in
            try Row.fetchAll(
                db,
                sql: """
                    SELECT r.id, r.relative_path, r.wrapped_file_key FROM recording r
                    JOIN meeting m ON r.subject_kind = 'meeting' AND m.id = r.subject_id
                    WHERE r.frame_count = 0 AND m.state NOT IN ('recording', 'paused')
                    """
            ).map { row in
                InterruptedTrack(
                    recordingID: row["id"], relativePath: row["relative_path"], wrappedKey: row["wrapped_file_key"])
            }
        }
        if let audioKey {
            for track in leftover {
                do {
                    try await recoverTrack(track, audioKey: audioKey)
                } catch {
                    let reason = (error as? StoreError)?.reason ?? "other"
                    HaloLog.store.notice("meeting journal failed reason=\(reason, privacy: .public)")
                }
            }
        }
        await dropUnreadableHeardAudio(at: Date())
        return newestID.map { MeetingRecoveryBatch(count: count, newestID: $0) }
    }

    private func recoverMeetingNow(id: String) async throws -> Bool {
        guard let audioKey else { throw StoreError.notOpen }
        for track in MeetingTrack.allCases {
            closeJournal(Self.journalKey(meetingID: id, track: track))
        }
        let state = try await read { db in
            try String.fetchOne(db, sql: "SELECT state FROM meeting WHERE id = ?", arguments: [id])
        }
        guard state == MeetingState.recording.rawValue || state == MeetingState.paused.rawValue else { return false }
        // A finished recording has frames in its row; a journal's row has none until its finish commits.
        let tracks = try await read { db in
            try Row.fetchAll(
                db,
                sql: """
                    SELECT id, relative_path, wrapped_file_key FROM recording
                    WHERE subject_kind = 'meeting' AND subject_id = ? AND frame_count = 0
                    """,
                arguments: [id]
            ).map { row in
                InterruptedTrack(
                    recordingID: row["id"], relativePath: row["relative_path"], wrappedKey: row["wrapped_file_key"])
            }
        }
        for track in tracks {
            try await recoverTrack(track, audioKey: audioKey)
        }
        // Finished rows are in the authenticated database. Every non-final frame is full, so with two or
        // more frames the possible total byte counts of Float32 and Int16 cannot overlap.
        let finished = try await read { db in
            try Row.fetchAll(
                db,
                sql: """
                    SELECT id, start_offset_ms, byte_count, frame_count FROM recording
                    WHERE subject_kind = 'meeting' AND subject_id = ? AND frame_count > 0
                    """, arguments: [id]
            ).map { row -> (String, Int, Int, Int) in
                (row["id"], row["start_offset_ms"] ?? 0, row["byte_count"], row["frame_count"])
            }
        }
        var duration: Int?
        for (recordingID, start, bytes, count) in finished {
            let samples: Int
            if count == 1 {
                guard let audio = try? await readSamplesNow(recordingID: recordingID) else { continue }
                samples = audio.count
            } else {
                let payload = bytes - AudioFile.headerLength - count * AudioFile.frameOverhead
                let width = payload > count * AudioFile.samplesPerFrame * 2 ? 4 : 2
                samples = payload / width
            }
            duration = max(duration ?? 0, start + Self.milliseconds(samples))
        }
        let recoveredDuration = duration
        try await durableWrite { db in
            try db.execute(
                sql: """
                    UPDATE meeting SET state = CASE origin WHEN 'heard' THEN 'processing' ELSE 'interrupted' END,
                      duration_ms = COALESCE(duration_ms, ?) WHERE id = ?
                    """,
                arguments: [recoveredDuration, id])
        }
        return true
    }

    /// Keeps a track's complete frames and moves the file to `Audio/`. A missing or empty journal leaves no
    /// recording; a corrupt one stays as it is with no frame count. A `done` meeting whose track came back is
    /// `processing` again in the same commit, so its final pass runs with that track before the audio window can take
    /// it and before anything takes the audio for transcribed; any other state stays.
    private func recoverTrack(_ track: InterruptedTrack, audioKey: Data) async throws {
        let recordingID = track.recordingID
        let finished = "Audio/\(recordingID).haloaudio"
        // A finish (or an earlier recovery) that moved the file but whose commit failed or was cut off leaves the
        // row naming `Staging/` while the file is already in `Audio/`.
        let path = recordingFileExists(track.relativePath) ? track.relativePath : finished
        guard let url = try? fileURL(path), fileManager.fileExists(atPath: url.path) else {
            try await shred(pathsSQL: "SELECT relative_path FROM recording WHERE id = ?", arguments: [recordingID]) {
                db in
                try db.execute(sql: "DELETE FROM recording WHERE id = ?", arguments: [recordingID])
            }
            return
        }
        let frames: (samples: Int, validLength: Int, tornTail: Bool, corrupt: Bool)?
        do {
            var fileKey = try Self.unwrap(track.wrappedKey, audioKey: audioKey)
            defer { fileKey.resetBytes(in: 0..<fileKey.count) }
            frames = try AudioFile.countCompleteFrames(
                from: url, fileKey: SymmetricKey(data: fileKey), context: .meeting)
        } catch {
            frames = nil
        }
        guard let frames, !frames.corrupt else { return }
        if frames.samples == 0 {
            try await shred(pathsSQL: "SELECT relative_path FROM recording WHERE id = ?", arguments: [recordingID]) {
                db in
                try db.execute(sql: "DELETE FROM recording WHERE id = ?", arguments: [recordingID])
            }
            return
        }
        try truncate(url, to: frames.validLength)
        try protect(url, complete: Self.canApplyClassA, excludeBackup: false)
        try setMode(0o600, at: url)
        if path != finished {
            do {
                try fileManager.moveItem(at: url, to: try fileURL(finished))
            } catch {
                throw StoreError.fileSystem
            }
        }
        let frameCount = (frames.samples + AudioFile.samplesPerFrame - 1) / AudioFile.samplesPerFrame
        let bytes = frames.validLength
        try await durableWrite { db in
            try db.execute(
                sql: "UPDATE recording SET frame_count = ?, byte_count = ?, relative_path = ? WHERE id = ?",
                arguments: [frameCount, bytes, finished, recordingID])
            try db.execute(
                sql: """
                    UPDATE meeting SET state = 'processing' WHERE state = 'done'
                      AND id = (SELECT subject_id FROM recording WHERE id = ? AND subject_kind = 'meeting')
                    """, arguments: [recordingID])
            // `finishHeard` gave an ended conversation the length its pieces reached without this one.
            try db.execute(
                sql: """
                    UPDATE meeting SET duration_ms = MAX(COALESCE(meeting.duration_ms, 0), piece.end_ms)
                    FROM (SELECT subject_id, start_offset_ms + frame_count * 1000 AS end_ms FROM recording
                          WHERE id = ? AND subject_kind = 'meeting') AS piece
                    WHERE meeting.id = piece.subject_id AND origin = 'heard' AND state NOT IN ('recording', 'paused')
                    """, arguments: [recordingID])
        }
    }

    // MARK: Internals

    static func journalKey(meetingID: String, track: MeetingTrack) -> String {
        "meeting:\(meetingID):\(track.rawValue)"
    }

    private func beginMeetingJournalNow(
        id: String, track: MeetingTrack, startOffsetMs: Int, createdAt: Date, audioExpiresAt: Date?
    ) async throws {
        guard let audioKey else { throw StoreError.notOpen }
        let key = Self.journalKey(meetingID: id, track: track)
        guard openJournals[key] == nil else { throw StoreError.invalidJournal }
        let recordingID = Self.newID()
        guard let recordingUUID = UUID(uuidString: recordingID) else { throw StoreError.fileSystem }
        var fileKey = try randomBytes(32)
        var opened = false
        defer { if !opened { fileKey.resetBytes(in: 0..<fileKey.count) } }
        let prefix = try randomBytes(4)
        let relative = "Staging/\(recordingID).haloaudio"
        let staging = try fileURL(relative)
        let header = AudioFile.header(recordingID: recordingUUID, noncePrefix: prefix, format: .int16)
        do {
            try header.write(to: staging, options: [.atomic])
        } catch {
            HaloLog.store.notice("meeting journal failed reason=fileSystem")
            throw StoreError.fileSystem
        }
        try setMode(0o600, at: staging)
        let wrapped = try wrap(fileKey: fileKey, audioKey: audioKey)
        let stamp = StoreTime.string(from: createdAt)
        let audioExpires = audioExpiresAt.map { StoreTime.string(from: $0) }
        let headerBytes = header.count
        do {
            try await durableWrite { db in
                let state = try String.fetchOne(db, sql: "SELECT state FROM meeting WHERE id = ?", arguments: [id])
                guard state == MeetingState.recording.rawValue else { throw StoreError.invalidJournal }
                try db.execute(
                    sql: """
                        INSERT INTO recording (
                          id, subject_kind, subject_id, created_at, audio_expires_at, sample_rate, channel_count,
                          frame_count, byte_count, relative_path, wrapped_file_key, track, start_offset_ms
                        ) VALUES (?, 'meeting', ?, ?, ?, ?, 1, 0, ?, ?, ?, ?, ?)
                        """,
                    arguments: [
                        recordingID, id, stamp, audioExpires, SpeechAudioFormat.sampleRate, headerBytes, relative,
                        wrapped, track.rawValue, startOffsetMs,
                    ])
            }
        } catch {
            try? removeRelative(relative)
            let reason = (error as? StoreError)?.reason ?? "database"
            HaloLog.store.notice("meeting journal failed reason=\(reason, privacy: .public)")
            throw error
        }
        let handle: FileHandle
        do {
            handle = try FileHandle(forWritingTo: staging)
            try handle.seekToEnd()
        } catch {
            HaloLog.store.notice("meeting journal failed reason=fileSystem")
            try await shred(pathsSQL: "SELECT relative_path FROM recording WHERE id = ?", arguments: [recordingID]) {
                db in
                try db.execute(sql: "DELETE FROM recording WHERE id = ?", arguments: [recordingID])
            }
            throw StoreError.fileSystem
        }
        openJournals[key] = OpenJournal(
            recordingID: recordingID, recordingUUID: recordingUUID, relativePath: relative, handle: handle,
            fileKey: fileKey, noncePrefix: prefix, format: .int16, bytes: headerBytes)
        opened = true
    }

    private func journalSet(id: String, field: String, value: String?, key: String, at time: Date) async throws
        -> String?
    {
        let stamp = StoreTime.string(from: time)
        return try await exclusive {
            try await self.write { db in
                try MeetingJournal.set(
                    db, meetingID: id, field: field, value: value, messageKey: key, createdAt: stamp)
            }
        }
    }

    private func updateMeeting(id: String, sql: String, _ arguments: StatementArguments, withdrawGraph: Bool = false)
        async throws
    {
        try await exclusiveWithMeetingGraphWithdrawal(id: id, when: withdrawGraph) {
            try await self.write { db in
                try db.execute(sql: sql, arguments: arguments)
                guard db.changesCount > 0 else { throw StoreError.invalidJournal }
            }
        }
    }

    /// Read eligibility under the same store lease as the write. Initial capture has no final evidence to revoke.
    private func exclusiveWithMeetingGraphWithdrawal<T: Sendable>(
        _ owner: StaticString = #function, id: String, when needed: Bool = true, _ body: () async throws -> T
    ) async throws -> T {
        try await exclusive(owner) {
            let eligible =
                needed
                ? try await self.read { db in
                    try Bool.fetchOne(
                        db,
                        sql: "SELECT EXISTS(SELECT 1 FROM meeting WHERE id=? AND state='done' AND trashed_at IS NULL)",
                        arguments: [id]) == true
                } : false
            if eligible { return try await self.withGraphPresentationWithdrawal(body) }
            return try await body()
        }
    }

    /// Whether other people can be on the Me track. Always for a conversation, whatever its flag says, so nothing heard
    /// is ever first-party (add-always-on D2).
    private static func inPerson(_ db: Database, meetingID: String) throws -> Bool {
        guard let row = try Row.fetchOne(db, sql: "SELECT * FROM meeting WHERE id = ?", arguments: [meetingID])
        else { throw StoreError.invalidJournal }
        // A store that stopped at an earlier migration (tests) has no origin.
        return row["in_person"] || (row["origin"] as String?) == MeetingOrigin.heard.rawValue
    }

    /// `AND <alias>origin='meeting'`: leaves conversations out (add-always-on D8). Empty in a store that stopped at an
    /// earlier migration (tests), which has none. For the queries such a store still runs.
    static func meetingsOnly(_ db: Database, alias: String = "") throws -> String {
        try db.columns(in: "meeting").contains { $0.name == "origin" } ? "AND \(alias)origin='meeting'" : ""
    }

    private static func insertSegment(
        _ db: Database, meetingID: String, track: MeetingTrack, pass: TranscriptPass, _ segment: MeetingSegmentDraft,
        taint: SegmentTaint, speakerID: String? = nil, speakerMoved: Bool = false
    ) throws {
        // A store opened before the speaker migration (tests at an older target) never has a speaker to write.
        let speaker = speakerID != nil || speakerMoved
        var values: [(any DatabaseValueConvertible)?] = [
            newID(), meetingID, track.rawValue, pass.rawValue, segment.startMs, segment.endMs, segment.text,
            taint.rawValue, segment.gated ? 1 : 0,
        ]
        if speaker { values += [speakerID, speakerMoved ? 1 : 0] }
        let columns = speaker ? ", speaker_id, speaker_moved" : ""
        let marks = speaker ? ", ?, ?" : ""
        try db.execute(
            sql: """
                INSERT INTO transcript_segment (
                  id, meeting_id, track, pass, start_ms, end_ms, text, taint, gated\(columns)
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?\(marks))
                """,
            arguments: StatementArguments(values))
    }

    /// Whether the store has the speaker tables; a store opened at an older migration target (tests) has not.
    static func hasSpeakers(_ db: Database) throws -> Bool {
        try db.tableExists("meeting_speaker")
    }

    /// Adds a `meeting_speaker` row for each new speaker of a pass, numbered after `after` in index order (the pass
    /// numbers its speakers by first speech). Returns the row id for each index.
    private static func addSpeakers(
        _ db: Database, meetingID: String, track: MeetingTrack, assignments: [MeetingSpeakerMap.Assignment],
        after: Int
    ) throws -> [Int: String] {
        let indexes = Set(
            assignments.compactMap { assignment -> Int? in
                guard case .new(let index)? = assignment.speaker else { return nil }
                return index
            }
        ).sorted()
        var added: [Int: String] = [:]
        for (offset, index) in indexes.enumerated() {
            let id = newID()
            try db.execute(
                sql: "INSERT INTO meeting_speaker (id, meeting_id, track, ordinal) VALUES (?, ?, ?, ?)",
                arguments: [id, meetingID, track.rawValue, after + offset + 1])
            added[index] = id
        }
        return added
    }

    /// Deletes the meeting's speakers that have no line left, except one that a speaker with lines is joined into,
    /// directly or along a chain: deleting it would take the name off those lines (D8). A join loop with no line goes
    /// too (`UNION` stops the walk at a speaker already kept). Their journal values go with them (`v46` triggers).
    static func removeUnheardSpeakers(_ db: Database, meetingID: String) throws {
        guard try hasSpeakers(db) else { return }
        try db.execute(
            sql: """
                WITH RECURSIVE kept(id) AS (
                  SELECT m.id FROM meeting_speaker m WHERE m.meeting_id = ?1
                    AND EXISTS (SELECT 1 FROM transcript_segment s WHERE s.speaker_id = m.id)
                  UNION
                  SELECT m.merged_into FROM meeting_speaker m JOIN kept ON m.id = kept.id
                  WHERE m.merged_into IS NOT NULL
                )
                DELETE FROM meeting_speaker WHERE meeting_id = ?1 AND id NOT IN (SELECT id FROM kept)
                """, arguments: [meetingID])
    }

    private static func meetingRecord(
        _ row: Row, recordings: [MeetingRecordingInfo], spans: [MeetingSpan]
    ) throws -> MeetingRecord {
        func date(_ column: String) -> Date? {
            let text: String? = row[column]
            return text.flatMap(StoreTime.date(from:))
        }
        let created: String = row["created_at"]
        guard let createdAt = StoreTime.date(from: created) else { throw StoreError.fileSystem }
        let state: String = row["state"]
        let others: String = row["others_captured"]
        let inPerson: Int = row["in_person"]
        // A store that stopped at an earlier migration (tests) has no such column.
        let origin: String? = row["origin"]
        return MeetingRecord(
            id: row["id"], createdAt: createdAt, title: row["title"], startedAt: date("started_at"),
            endedAt: date("ended_at"), state: MeetingState(rawValue: state) ?? .done,
            origin: origin.flatMap(MeetingOrigin.init(rawValue:)) ?? .meeting, heardExpiresAt: date("heard_expires_at"),
            sourceApp: row["source_app"],
            inPerson: inPerson == 1, calendarSeriesKey: row["calendar_series_key"],
            occurrenceDate: date("occurrence_date"), othersCaptured: OthersCaptured(rawValue: others) ?? .unknown,
            autoStopReason: row["auto_stop_reason"], trashedAt: date("trashed_at"), language: row["language"],
            durationMs: row["duration_ms"], finalEngine: row["final_engine"], finalMs: row["final_ms"],
            finalStoppedMs: row["final_stopped_ms"], speakerOthers: row["speaker_others"],
            redactionGeneration: row["redaction_generation"],
            comparesVoices: (row["compares_voices"] as Bool?) ?? false,
            recordings: recordings,
            spans: spans)
    }
}
