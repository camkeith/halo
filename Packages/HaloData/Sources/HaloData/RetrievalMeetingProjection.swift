import Foundation
import GRDB
import HaloCore

/// Final transcript evidence from a single meeting in the caller's read transaction.
struct RetrievalMeetingProjection: Sendable {
    struct Part: Sendable {
        // The insert trigger assigns the segment ID to its original block. Historical blocks can
        // later point to these segments too, but never produce another copy of the same passage.
        let segmentID: String
        var blockID: String { segmentID }
        /// Half-open UTF-16 offsets in the original block and in the assembled passage.
        let blockRange: Range<Int>
        let windowRange: Range<Int>
        let time: GraphEvidenceTime
        let taint: SegmentTaint
    }

    struct Window: Sendable {
        let track: MeetingTrack
        fileprivate(set) var text = ""
        fileprivate(set) var parts: [Part] = []

        var taint: SegmentTaint {
            parts.contains { $0.taint == .mixed } ? .mixed : .firstParty
        }
    }

    let meetingID: String
    let startedAt: Date
    let revision: Int
    let redactionGeneration: Int
    let windows: [Window]

    func isCurrent(_ db: Database) throws -> Bool {
        try Int.fetchOne(
            db,
            sql: """
                SELECT 1 FROM meeting WHERE id = ? AND state = 'done' AND trashed_at IS NULL AND origin = 'meeting'
                  AND retrieval_revision = ? AND redaction_generation = ?
                """, arguments: [meetingID, revision, redactionGeneration]) != nil
    }

    static let originalBlockJoin = """
        LEFT JOIN transcript_block b ON b.id = s.id AND b.meeting_id = s.meeting_id
          AND b.track = s.track AND b.start_ms = s.start_ms AND b.end_ms = s.end_ms
          AND b.byte_start = 0 AND b.byte_count = length(CAST(s.text AS BLOB))
          AND EXISTS (SELECT 1 FROM transcript_block_part p
                      WHERE p.block_id = b.id AND p.ordinal = 0 AND p.segment_id = s.id)
          AND NOT EXISTS (SELECT 1 FROM transcript_block_part p
                          WHERE p.block_id = b.id AND p.ordinal != 0)
        """

    static func read(_ db: Database, meetingID: String, mayProceed: () -> Bool = { true }) throws -> Self? {
        guard
            let meeting = try Row.fetchOne(
                db,
                sql: """
                    SELECT started_at, retrieval_revision, redaction_generation FROM meeting
                    WHERE id = ? AND state = 'done' AND trashed_at IS NULL AND origin = 'meeting'
                    """, arguments: [meetingID]),
            let stamp: String = meeting["started_at"], let startedAt = StoreTime.date(from: stamp)
        else { return nil }

        let rows = try Row.fetchCursor(
            db,
            sql: """
                SELECT s.id, s.track, s.start_ms, s.end_ms, s.text, s.taint, b.id AS block_id
                FROM transcript_segment s
                \(originalBlockJoin)
                WHERE s.meeting_id = ? AND s.pass = 'final'
                ORDER BY s.start_ms, s.track, s.rowid
                """, arguments: [meetingID])
        var windows: [Window] = []
        while let row = try rows.next() {
            try Task.checkCancellation()
            guard mayProceed() else { throw RetrievalProjectionParked() }
            let start: Int = row["start_ms"]
            let end: Int = row["end_ms"]
            guard let id: String = row["block_id"], start >= 0, end >= start,
                let track = MeetingTrack(rawValue: row["track"]), let taint = SegmentTaint(rawValue: row["taint"])
            else { throw StoreError.invalidJournal }
            let instant = startedAt.addingTimeInterval(Double(start) / 1_000)
            let time: GraphEvidenceTime =
                start == end
                ? .point(instant) : .interval(start: instant, end: startedAt.addingTimeInterval(Double(end) / 1_000))
            let text: String = row["text"]
            let source = text as NSString
            var lower = 0
            while lower < source.length {
                try Task.checkCancellation()
                guard mayProceed() else { throw RetrievalProjectionParked() }
                let upper = boundary(in: source, from: lower)
                let range = lower..<upper
                if windows.last?.track != track || lower > 0
                    || (windows.last?.text.utf16.count ?? 0) + 1 + range.count > AskPassages.windowLimit
                {
                    windows.append(Window(track: track))
                }
                let index = windows.count - 1
                if !windows[index].text.isEmpty { windows[index].text.append(" ") }
                let offset = windows[index].text.utf16.count
                windows[index].text.append(source.substring(with: NSRange(range)))
                windows[index].parts.append(
                    Part(
                        segmentID: id, blockRange: range, windowRange: offset..<(offset + range.count),
                        time: time, taint: taint))
                lower = upper
            }
        }
        return Self(
            meetingID: meetingID, startedAt: startedAt, revision: meeting["retrieval_revision"],
            redactionGeneration: meeting["redaction_generation"],
            windows: windows)
    }

    private static func boundary(in source: NSString, from lower: Int) -> Int {
        let limit = lower + AskPassages.windowLimit
        guard limit < source.length else { return source.length }
        let boundary = source.rangeOfComposedCharacterSequence(at: limit).location
        // An unusually long combining sequence can exceed an entire window. Keep each scalar intact.
        guard boundary > lower else {
            return UTF16.isTrailSurrogate(source.character(at: limit)) ? limit - 1 : limit
        }
        let space = source.rangeOfCharacter(
            from: .whitespacesAndNewlines, options: .backwards, range: NSRange(lower..<boundary))
        return space.location == NSNotFound ? boundary : NSMaxRange(space)
    }
}
