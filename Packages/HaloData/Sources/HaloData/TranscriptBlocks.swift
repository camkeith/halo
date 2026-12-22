import Foundation
import GRDB
import HaloCore

extension LocalStore {
    // Internal until derived-store redaction is available.
    func transcriptBlockParts(meetingID: String, blockID: String) async throws -> [String] {
        try await exclusive {
            try await self.read { db in
                try String.fetchAll(
                    db,
                    sql: """
                        SELECT p.segment_id FROM transcript_block b
                        JOIN meeting m ON m.id = b.meeting_id
                        JOIN transcript_block_part p ON p.block_id = b.id
                        WHERE m.trashed_at IS NULL AND m.id = ? AND b.id = ?
                        ORDER BY p.ordinal
                        """, arguments: [meetingID, blockID])
            }
        }
    }
}

enum TranscriptBlocks {
    static func snapshot(_ db: Database, meeting: String, track: MeetingTrack) throws -> [Row] {
        try Row.fetchAll(
            db,
            sql: """
                SELECT b.id, b.start_ms, b.end_ms, count(*) AS parts,
                  substr(CAST(group_concat(s.text, ' ' ORDER BY p.ordinal) AS BLOB),
                         b.byte_start + 1, b.byte_count) AS quote
                FROM transcript_block b JOIN transcript_block_part p ON p.block_id = b.id
                JOIN transcript_segment s ON s.id = p.segment_id
                WHERE b.meeting_id = ? AND b.track = ?
                GROUP BY b.id ORDER BY b.start_ms
                """, arguments: [meeting, track.rawValue])
    }

    /// The `blocks` that lost a line to a pass which kept some, with no part left, for `remap`. One whose lines all
    /// stayed is left as it is.
    static func broken(_ db: Database, _ blocks: [Row], meeting: String, track: MeetingTrack) throws -> [Row] {
        let left = Dictionary(
            uniqueKeysWithValues: try Row.fetchAll(
                db,
                sql: """
                    SELECT p.block_id, count(*) AS parts FROM transcript_block b
                    JOIN transcript_block_part p ON p.block_id = b.id
                    WHERE b.meeting_id = ? AND b.track = ? GROUP BY p.block_id
                    """, arguments: [meeting, track.rawValue]
            ).map { ($0["block_id"] as String, $0["parts"] as Int) })
        return try blocks.filter { block in
            let id: String = block["id"]
            guard let parts = left[id] else { return true }
            guard parts < block["parts"] as Int else { return false }
            try db.execute(sql: "DELETE FROM transcript_block_part WHERE block_id = ?", arguments: [id])
            return true
        }
    }

    static func remap(_ db: Database, _ blocks: [Row], meeting: String, track: MeetingTrack) throws {
        let segments = try Row.fetchAll(
            db,
            sql: """
                SELECT id, text, start_ms, end_ms FROM transcript_segment
                WHERE meeting_id = ? AND track = ? ORDER BY start_ms, rowid
                """, arguments: [meeting, track.rawValue])
        var lower = 0
        for block in blocks {
            let start: Int = block["start_ms"]
            let end: Int = block["end_ms"]
            let quote: Data = block["quote"]
            guard !quote.isEmpty else { continue }
            while lower < segments.count && (segments[lower]["end_ms"] as Int) <= start {
                lower += 1
            }
            let candidates = segments[lower...].prefix { ($0["start_ms"] as Int) < end }
                .filter { ($0["end_ms"] as Int) > start }
            var text = Data()
            var spans: [(String, Range<Int>)] = []
            for row in candidates {
                if !spans.isEmpty { text.append(32) }
                let offset = text.count
                text.append(contentsOf: (row["text"] as String).utf8)
                spans.append((row["id"], offset..<text.count))
            }
            guard let match = text.range(of: quote),
                match.lowerBound == 0 || text[match.lowerBound - 1] == 32,
                match.upperBound == text.count || text[match.upperBound] == 32,
                text.range(of: quote, in: (match.lowerBound + 1)..<text.count) == nil
            else { continue }
            let parts = spans.filter { $0.1.overlaps(match) }
            guard let first = parts.first, first.1.contains(match.lowerBound),
                parts.last?.1.contains(match.upperBound - 1) == true
            else { continue }
            let id: String = block["id"]
            try db.execute(
                sql: "UPDATE transcript_block SET byte_start = ? WHERE id = ?",
                arguments: [match.lowerBound - first.1.lowerBound, id])
            for (index, part) in parts.enumerated() {
                try db.execute(
                    sql: "INSERT INTO transcript_block_part VALUES (?, ?, ?)",
                    arguments: [id, index, part.0])
            }
        }
    }
}
