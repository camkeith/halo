import CryptoKit
import Foundation
import GRDB
import HaloCore

extension LocalStore {
    /// The previous versions stay for Undo; older ones are deleted with the journal's copies of their words, unless
    /// they hold lines the person edited.
    static let keptSummaryVersions = 3

    /// The finished transcript of a meeting, or nil while it is recording, waiting for its final pass or in Trash.
    public func meetingSummaryInput(id: String) async throws -> MeetingSummaryInput? {
        try await exclusive {
            try await self.read { db in
                guard let snapshot = try Self.storedMeetingPlaybackSnapshot(db, id: id), snapshot.record.state == .done
                else { return nil }
                return MeetingSummaryInput(
                    record: snapshot.record, segments: snapshot.segments, speakers: snapshot.speakers,
                    transcriptKey: try Self.transcriptKey(db, id: id))
            }
        }
    }

    /// SHA-256 over the name of the other side and the id, the words and the trust label of every segment, and, once
    /// the meeting's people were told apart, what the transcript calls whoever says it, so that naming, linking, joining
    /// or moving offers a new summary (add-meeting-speakers task 3.1). Without speakers the key is what it always was,
    /// so no stored summary turns stale. `retrieval_revision` would not do: live captions do not raise it, and Trash
    /// does without changing a word.
    private static func transcriptKey(_ db: Database, id: String) throws -> String {
        var hash = SHA256()
        func add(_ text: String) {
            let bytes = Data(text.utf8)
            hash.update(data: Data("\(bytes.count):".utf8))
            hash.update(data: bytes)
        }
        add(try String.fetchOne(db, sql: "SELECT speaker_others FROM meeting WHERE id=?", arguments: [id]) ?? "")
        let ids = try String.fetchAll(
            db, sql: "SELECT id FROM transcript_segment WHERE meeting_id=? AND pass='final'", arguments: [id])
        let labels = try meetingLineLabels(db, meetingID: id, lines: ids)
        let rows = try Row.fetchCursor(
            db, sql: "SELECT id,text,taint FROM transcript_segment WHERE meeting_id=? ORDER BY id", arguments: [id])
        while let row = try rows.next() {
            for column in ["id", "text", "taint"] { add(row[column]) }
            if let label = labels[row["id"]] {
                add(label.text)
                add(label.speakerID ?? "")
            }
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Writes a new version and makes it current. Refused (`conflict`) when the transcript changed since `input` was
    /// read, and (`invalidJournal`) when a line cites nothing or something outside this meeting: no line is stored
    /// without evidence. Returns the change set that Undo reverts, or nil for a meeting's first summary.
    @discardableResult
    public func saveMeetingSummary(
        _ draft: MeetingSummaryDraft, for input: MeetingSummaryInput, at time: Date
    ) async throws -> String? {
        let meeting = input.record.id
        let stamp = StoreTime.string(from: time)
        return try await exclusive {
            try await self.write { db in
                guard
                    try Int.fetchOne(
                        db,
                        sql: """
                            SELECT 1 FROM meeting WHERE id=? AND state='done' AND trashed_at IS NULL
                              AND redaction_generation=?
                            """, arguments: [meeting, input.record.redactionGeneration]) != nil,
                    try Self.transcriptKey(db, id: meeting) == input.transcriptKey
                else { throw StoreError.conflict }
                let version = Self.newID()
                try db.execute(
                    sql: """
                        INSERT INTO meeting_summary(id,meeting_id,created_at,template,model_id,model_ms,
                          transcript_key,redaction_generation,dropped_lines) VALUES (?,?,?,?,?,?,?,?,?)
                        """,
                    arguments: [
                        version, meeting, stamp, draft.template, draft.modelID, draft.milliseconds,
                        input.transcriptKey, input.record.redactionGeneration, draft.droppedLines,
                    ])
                let taint = try Self.summaryTaint(db, meeting: meeting)
                for (position, line) in draft.lines.enumerated() {
                    try Self.insertSummaryLine(
                        db, line, version: version, meeting: meeting, position: position, taint: taint)
                }
                let replaced = try MeetingSummaryJournal.currentVersion(db, meeting: meeting)
                let set = try MeetingSummaryJournal.activate(
                    db, meeting: meeting, version: version, createdAt: stamp)
                try db.execute(
                    sql: """
                        DELETE FROM meeting_summary WHERE meeting_id=?1 AND is_current=0 AND id IS NOT ?3 AND id NOT IN (
                          SELECT id FROM meeting_summary WHERE meeting_id=?1 ORDER BY is_current DESC,rowid DESC LIMIT ?2)
                          AND NOT EXISTS (
                            SELECT 1 FROM meeting_summary_line l WHERE l.summary_id=meeting_summary.id AND l.touched=1)
                        """, arguments: [meeting, Self.keptSummaryVersions, replaced])
                return set
            }
        }
    }

    /// The highest label of everything the model read: every segment, whatever a line cites, since anyone's words can
    /// steer any line, and a title that came from an invitation. The occurrence date marks every calendar link; only a
    /// repeating event has a series key. A link made after a summary raises nothing: it fills an empty title only, so
    /// that summary never read it. The transcript still has the input's key here.
    static func summaryTaint(_ db: Database, meeting: String) throws -> TaintLabel {
        guard
            let outside = try Bool.fetchOne(
                db,
                sql: """
                    SELECT in_person=1 OR calendar_series_key IS NOT NULL OR occurrence_date IS NOT NULL
                    FROM meeting WHERE id=?
                    """, arguments: [meeting])
        else { throw StoreError.invalidJournal }
        return try String.fetchAll(
            db, sql: "SELECT DISTINCT taint FROM transcript_segment WHERE meeting_id=?", arguments: [meeting]
        ).reduce(outside ? .mixed : .firstParty) { result, stored in
            guard let label = TaintLabel(rawValue: stored) else { throw StoreError.invalidJournal }
            return TaintRuns.maximum(result, label)
        }
    }

    private static func insertSummaryLine(
        _ db: Database, _ line: MeetingSummaryLineDraft, version: String, meeting: String, position: Int,
        taint: TaintLabel
    ) throws {
        guard !line.segmentIDs.isEmpty else { throw StoreError.invalidJournal }
        for segment in line.segmentIDs {
            guard
                try Int.fetchOne(
                    db, sql: "SELECT 1 FROM transcript_segment WHERE id=? AND meeting_id=?",
                    arguments: [segment, meeting]) != nil
            else { throw StoreError.invalidJournal }
        }
        let id = newID()
        try db.execute(
            sql: """
                INSERT INTO meeting_summary_line(id,summary_id,kind,heading,position,text,machine_text,owner,due_phrase,
                  due_day,status,taint,written_in) VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?)
                """,
            arguments: [
                id, version, line.kind.rawValue, line.heading, position, line.text, line.text, line.owner,
                line.duePhrase, line.dueDay, line.kind == .action ? ActionItemStatus.suggested.rawValue : nil,
                taint.rawValue, version,
            ])
        var ordinal = 0
        for segment in line.segmentIDs {
            // Every segment has a block of its own with the same id, written with the segment.
            try db.execute(
                sql: "INSERT OR IGNORE INTO meeting_summary_evidence(line_id,ordinal,block_id) VALUES (?,?,?)",
                arguments: [id, ordinal, segment])
            ordinal += 1
        }
    }

    /// Changes one line through the journal. Nil when nothing changed. Any change to a suggestion adds it.
    @discardableResult
    public func editMeetingSummaryLine(id: String, _ edit: MeetingSummaryEdit, at time: Date) async throws -> String? {
        let key: String
        let changes: [(field: String, value: String?)]
        switch edit {
        case .text(let text):
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { throw StoreError.invalidText }
            (key, changes) = ("meeting.editSummary", [("text", trimmed)])
        case .owner(let owner):
            let trimmed = owner?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            (key, changes) = ("meeting.actionOwner", [("owner", trimmed.isEmpty ? nil : trimmed)])
        case .dueDay(let day):
            // The spoken phrase no longer describes a day the person chose or cleared.
            (key, changes) = ("meeting.actionDue", [("due_day", day), ("due_phrase", nil)])
        case .status(let status):
            (key, changes) = (
                status == .dismissed ? "meeting.dismissAction" : "meeting.actionStatus", [("status", status.rawValue)]
            )
        case .remove:
            (key, changes) = ("meeting.removeSummaryLine", [("removed", "1")])
        }
        let stamp = StoreTime.string(from: time)
        return try await exclusive {
            try await self.write { db in
                try MeetingSummaryJournal.edit(db, line: id, changes: changes, key: key, createdAt: stamp)
            }
        }
    }

    public func meetingSummary(meetingID: String) async throws -> MeetingSummaryRecord? {
        try await exclusive {
            try await self.read { db in try Self.storedSummary(db, meeting: meetingID) }
        }
    }

    public func observeMeetingSummary(_ meetingID: String) throws -> AsyncThrowingStream<MeetingSummaryRecord?, Error> {
        try observeLibrary { db in try Self.storedSummary(db, meeting: meetingID) }
    }

    /// Every added action item of a current summary, newest meeting first. Meetings in Trash are left out.
    public func actionItems() async throws -> [ActionItemRecord] {
        try await exclusive {
            try await self.read { db in try Self.storedActionItems(db) }
        }
    }

    public func observeActionItems() throws -> AsyncThrowingStream<[ActionItemRecord], Error> {
        try observeLibrary { db in try Self.storedActionItems(db) }
    }

    /// The finished meetings without a summary that still wait for one, oldest first (launch recovery).
    public func meetingsWithoutSummary(since date: Date) async throws -> [String] {
        let stamp = StoreTime.string(from: date)
        return try await exclusive {
            try await self.read { db in
                try String.fetchAll(
                    db,
                    sql: """
                        SELECT id FROM meeting m WHERE state='done' AND trashed_at IS NULL AND created_at>=?
                          AND NOT EXISTS (SELECT 1 FROM meeting_summary s WHERE s.meeting_id=m.id)
                        ORDER BY created_at,id
                        """, arguments: [stamp])
            }
        }
    }

    private static func storedSummary(_ db: Database, meeting: String) throws -> MeetingSummaryRecord? {
        guard
            let row = try Row.fetchOne(
                db,
                sql: """
                    SELECT s.* FROM meeting_summary s JOIN meeting m ON m.id=s.meeting_id
                    WHERE s.meeting_id=? AND s.is_current=1 AND m.trashed_at IS NULL
                    """, arguments: [meeting])
        else { return nil }
        let id: String = row["id"]
        let created: String = row["created_at"]
        let touched =
            try Int.fetchOne(
                db, sql: "SELECT 1 FROM meeting_summary_line WHERE summary_id=? AND touched=1 LIMIT 1",
                arguments: [id]) != nil
        return MeetingSummaryRecord(
            id: id, meetingID: meeting, createdAt: StoreTime.date(from: created) ?? .distantPast,
            template: row["template"], modelID: row["model_id"], milliseconds: row["model_ms"],
            droppedLines: row["dropped_lines"],
            isStale: try row["transcript_key"] as String != transcriptKey(db, id: meeting), isTouched: touched,
            lines: try lines(db, matching: "l.summary_id=?", arguments: [id]).map(\.line))
    }

    private static func storedActionItems(_ db: Database) throws -> [ActionItemRecord] {
        let lines = try lines(
            db, matching: "l.kind='action' AND l.status<>'suggested' AND s.is_current=1 AND m.trashed_at IS NULL",
            arguments: [])
        var speakers: [String: [MeetingSpeakerRecord]] = [:]
        return try lines.map { entry in
            let meeting: String = entry.row["meeting_id"]
            if speakers[meeting] == nil { speakers[meeting] = try meetingSpeakerRecords(db, id: meeting) }
            return ActionItemRecord(
                meetingID: meeting, meetingTitle: entry.row["title"],
                meetingDate: (entry.row["meeting_date"] as String?).flatMap(StoreTime.date(from:)) ?? .distantPast,
                othersLabel: entry.row["speaker_others"], inPerson: entry.row["in_person"],
                speakers: speakers[meeting] ?? [], line: entry.line)
        }
    }

    private static func lines(
        _ db: Database, matching filter: String, arguments: StatementArguments
    ) throws -> [(row: Row, line: MeetingSummaryLine)] {
        let shown = "l.removed=0 AND l.replaced_by IS NULL AND l.status IS NOT 'dismissed'"
        let rows = try Row.fetchAll(
            db,
            sql: """
                SELECT l.*,s.meeting_id,m.title,m.speaker_others,m.in_person,COALESCE(m.started_at,m.created_at) AS meeting_date
                FROM meeting_summary_line l JOIN meeting_summary s ON s.id=l.summary_id JOIN meeting m ON m.id=s.meeting_id
                WHERE \(shown) AND \(filter)
                ORDER BY meeting_date DESC,m.id,l.position,l.rowid
                """, arguments: arguments)
        var citations: [String: [TranscriptCitation]] = [:]
        let evidence = try Row.fetchAll(
            db,
            sql: """
                SELECT e.line_id,e.block_id FROM meeting_summary_evidence e
                JOIN meeting_summary_line l ON l.id=e.line_id JOIN meeting_summary s ON s.id=l.summary_id
                JOIN meeting m ON m.id=s.meeting_id WHERE \(shown) AND \(filter) ORDER BY e.line_id,e.ordinal
                """, arguments: arguments)
        for row in evidence {
            if let citation = try transcriptCitation(db, blockID: row["block_id"]) {
                citations[row["line_id"], default: []].append(citation)
            }
        }
        return try rows.map { row in
            guard let kind = MeetingSummaryLineKind(rawValue: row["kind"]),
                let taint = TaintLabel(rawValue: row["taint"])
            else { throw StoreError.invalidJournal }
            let id: String = row["id"]
            return (
                row,
                MeetingSummaryLine(
                    id: id, kind: kind, heading: row["heading"], text: row["text"], owner: row["owner"],
                    duePhrase: row["due_phrase"], dueDay: row["due_day"],
                    status: (row["status"] as String?).flatMap(ActionItemStatus.init(rawValue:)), taint: taint,
                    isTouched: row["touched"], isReworded: row["text"] as String != row["machine_text"],
                    citations: citations[id] ?? [])
            )
        }
    }

    /// Resolves one block of a visible meeting to its current segments and words.
    public func transcriptCitation(meetingID: String, blockID: String) async throws -> TranscriptCitation? {
        try await exclusive {
            try await self.read { db in
                guard
                    try Int.fetchOne(
                        db,
                        sql: """
                            SELECT 1 FROM transcript_block b JOIN meeting m ON m.id=b.meeting_id
                            WHERE b.id=? AND m.id=? AND m.trashed_at IS NULL
                            """, arguments: [blockID, meetingID]) != nil
                else { return nil }
                return try Self.transcriptCitation(db, blockID: blockID)
            }
        }
    }

    static func transcriptCitation(_ db: Database, blockID: String) throws -> TranscriptCitation? {
        guard
            let block = try Row.fetchOne(db, sql: "SELECT * FROM transcript_block WHERE id=?", arguments: [blockID]),
            let track = MeetingTrack(rawValue: block["track"])
        else { return nil }
        let parts = try Row.fetchAll(
            db,
            sql: """
                SELECT s.id,s.text,s.speaker_id FROM transcript_block_part p JOIN transcript_segment s ON s.id=p.segment_id
                WHERE p.block_id=? ORDER BY p.ordinal
                """, arguments: [blockID])
        let bytes = Data(parts.map { $0["text"] as String }.joined(separator: " ").utf8)
        let start: Int = block["byte_start"]
        let count: Int = block["byte_count"]
        let quote = parts.isEmpty || start + count > bytes.count ? nil : bytes.dropFirst(start).prefix(count)
        // Each line's speaker is read after its joins, so a quote whose lines came from two speakers the owner later
        // joined reads the joined speaker's label and not "Others" (task 2.6).
        let speakers = Set(try parts.map { try ($0["speaker_id"] as String?).map { try joinedSpeaker(db, $0) } })
        return TranscriptCitation(
            blockID: blockID, track: track, startMs: block["start_ms"], endMs: block["end_ms"],
            segmentIDs: parts.map { $0["id"] }, quote: quote.flatMap { String(data: $0, encoding: .utf8) },
            speakerID: speakers.count == 1 ? speakers.first ?? nil : nil)
    }
}
