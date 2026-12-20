import Foundation
import GRDB

/// Original decisions follow unchanged occurrences, even after an imported note is edited.
enum VaultImportProvenance {
    struct Decision {
        let targetNoteID: String?
        let targetAttachmentID: String?
    }

    static func isClipping(_ db: Database, noteID: String) throws -> Bool {
        guard try db.tableExists("source_item") else { return false }
        return try Bool.fetchOne(db, sql: "SELECT clipping FROM source_item WHERE note_id = ?", arguments: [noteID])
            == true
    }

    static func decisions(_ db: Database, versionID: String?) throws -> [NSRange: Decision] {
        guard let versionID, try db.tableExists("source_occurrence") else { return [:] }
        let rows = try Row.fetchAll(
            db.cachedStatement(
                sql: """
                    SELECT utf16_start, utf16_length, target_note_id, target_attachment_id FROM source_occurrence WHERE version_id = ?
                    """), arguments: [versionID])
        var decisions: [NSRange: Decision] = [:]
        for row in rows {
            let range = NSRange(location: row["utf16_start"], length: row["utf16_length"])
            decisions[range] = Decision(
                targetNoteID: row["target_note_id"], targetAttachmentID: row["target_attachment_id"])
        }
        return decisions
    }

    /// Treat a single intact copy as a block so repeated Markdown punctuation in an edit cannot take its place.
    private static func unchangedBodyOffset(_ oldBody: String, in newBody: String) -> Int? {
        if oldBody.utf16.elementsEqual(newBody.utf16) { return 0 }
        guard !oldBody.isEmpty else { return nil }
        let text = newBody as NSString
        let match = text.range(of: oldBody, options: .literal)
        guard match.location != NSNotFound else { return nil }
        let next = match.location + 1
        let remainder = NSRange(location: next, length: text.length - next)
        return text.range(of: oldBody, options: .literal, range: remainder).location == NSNotFound
            ? match.location : nil
    }

    static func carry(
        _ db: Database, noteID: String, from versionID: String?, oldBody: String, to newVersionID: String,
        newBody: String
    ) throws {
        guard let versionID, try db.tableExists("source_version") else { return }
        try db.execute(
            sql: """
                INSERT INTO source_version (version_id, note_id, provenance)
                SELECT ?, note_id, provenance FROM source_version WHERE version_id = ? AND note_id = ?
                """, arguments: [newVersionID, versionID, noteID])
        guard db.changesCount == 1 else { return }
        if let offset = unchangedBodyOffset(oldBody, in: newBody) {
            try db.execute(
                sql: """
                    INSERT INTO source_occurrence
                        (version_id, ordinal, utf16_start, utf16_length, syntax, pending_note_id, target_note_id, target_attachment_id)
                    SELECT ?, ordinal, utf16_start + ?, utf16_length, syntax, pending_note_id, target_note_id, target_attachment_id
                    FROM source_occurrence WHERE version_id = ?
                    """, arguments: [newVersionID, offset, versionID])
            return
        }
        let rows = try Row.fetchAll(
            db,
            sql: """
                SELECT ordinal, utf16_start, utf16_length, syntax, pending_note_id, target_note_id, target_attachment_id
                FROM source_occurrence WHERE version_id = ?
                """, arguments: [versionID])
        guard !rows.isEmpty, !newBody.isEmpty else { return }
        let previous = Array(oldBody.utf16)
        let next = Array(newBody.utf16)
        let matching = try TaintRuns.matchedOldIndex(previous: previous, next: next)
        var nextIndex = [Int?](repeating: nil, count: previous.count)
        for (index, oldIndex) in matching.enumerated() {
            if let oldIndex { nextIndex[oldIndex] = index }
        }
        for row in rows {
            let start: Int = row["utf16_start"]
            let length: Int = row["utf16_length"]
            guard start >= 0, start < previous.count, length > 0, length <= previous.count - start,
                let newStart = nextIndex[start],
                (0..<length).allSatisfy({ nextIndex[start + $0] == newStart + $0 })
            else { continue }
            let ordinal: Int = row["ordinal"]
            let syntax: String = row["syntax"]
            let pending: String? = row["pending_note_id"]
            let attachment: String? = row["target_attachment_id"]
            let target: String? = row["target_note_id"]
            try db.execute(
                sql: """
                    INSERT INTO source_occurrence
                        (version_id, ordinal, utf16_start, utf16_length, syntax, pending_note_id, target_note_id, target_attachment_id)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                    """, arguments: [newVersionID, ordinal, newStart, length, syntax, pending, target, attachment])
        }
    }
}
