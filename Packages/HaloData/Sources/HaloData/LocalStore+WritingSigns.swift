import Foundation
import GRDB
import HaloCore

/// Where a sign of writing style came from (add-writing-styles-and-languages D8).
public enum WritingSignSource: String, Sendable, CaseIterable {
    /// The same field, read again at the next dictation.
    case field
    /// Correct… in Dictations.
    case correction
}

/// Signs of writing style (D9): evidence, not edits, so they are not journaled. They pass the gate learned spellings
/// pass, and `LearnedSources.willDelete` takes them with their dictation.
extension LocalStore {
    /// The signs kept for each kind and trait. A habit reads the newest five.
    static let writingSignLimit = 20

    /// Stores one dictation's signs, at most one per trait: a later one for the same dictation replaces it. Returns
    /// how many it stored, none when the dictation was deleted or is in Trash.
    @discardableResult public func recordWritingSigns(
        _ signs: [StyleSign], kind: WritingKind, source: WritingSignSource, from origin: LearnedOrigin,
        at time: Date = Date(), calendar: Calendar = .current
    ) async throws -> Int {
        guard !signs.isEmpty, WritingKind.learning.contains(kind) else { return 0 }
        let stamp = StoreTime.string(from: time)
        let day = Self.localDay(time, calendar: calendar)
        return try await learning(from: origin) { db, learned in
            let dictation: String? =
                switch learned {
                case .dictation(let id): id
                case .permanent: nil
                }
            for sign in signs {
                try db.execute(
                    sql: """
                        INSERT INTO writing_sign (id, kind, trait, value, source, dictation_id, day, created_at)
                        VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                        ON CONFLICT (dictation_id, trait) DO UPDATE SET
                          kind = excluded.kind, value = excluded.value, source = excluded.source, day = excluded.day,
                          created_at = excluded.created_at
                        """,
                    arguments: [
                        LocalStore.key(UUID()), kind.rawValue, sign.trait.rawValue, sign.value.rawValue,
                        source.rawValue, dictation, day, stamp,
                    ])
                try db.execute(
                    sql: """
                        DELETE FROM writing_sign WHERE id IN (
                          SELECT id FROM writing_sign WHERE kind = ? AND trait = ?
                          ORDER BY created_at DESC, rowid DESC LIMIT -1 OFFSET ?)
                        """,
                    arguments: [kind.rawValue, sign.trait.rawValue, Self.writingSignLimit])
            }
            return signs.count
        } ?? 0
    }

    /// Every sign that counts, newest first. One whose dictation is in Trash does not count until it is put back.
    public func writingSigns() async throws -> [RecordedStyleSign] {
        try await read { db in
            try Row.fetchAll(
                db,
                sql: """
                    SELECT writing_sign.kind, trait, value, day FROM writing_sign
                    LEFT JOIN dictation ON dictation.id = writing_sign.dictation_id
                    WHERE dictation.trashed_at IS NULL
                    ORDER BY writing_sign.created_at DESC, writing_sign.rowid DESC
                    """
            ).compactMap { row in
                guard let kind = WritingKind(rawValue: row["kind"]), let trait = StyleTrait(rawValue: row["trait"]),
                    let value = StyleSignValue(rawValue: row["value"])
                else { return nil }
                return RecordedStyleSign(kind: kind, trait: trait, value: value, day: row["day"])
            }
        }
    }

    /// Forgets the signs of a kind, or of one of its traits: Undo of a habit and Restore Defaults.
    public func clearWritingSigns(kind: WritingKind, trait: StyleTrait? = nil) async throws {
        try await write { db in
            try db.execute(
                sql: "DELETE FROM writing_sign WHERE kind = ? AND (? IS NULL OR trait = ?)",
                arguments: [kind.rawValue, trait?.rawValue, trait?.rawValue])
        }
    }

    /// Forgets what a correction said about style, when the owner undoes that correction.
    public func removeCorrectionSigns(dictationID: String) async throws {
        try await write { db in
            try db.execute(
                sql: "DELETE FROM writing_sign WHERE dictation_id = ? AND source = 'correction'",
                arguments: [dictationID])
        }
    }

    /// "2026-12-21" in the owner's own day.
    static func localDay(_ date: Date, calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }
}

extension LearnedSources {
    /// Before a dictation row goes: the owner's deletion takes its signs, and expiry on its own window leaves only the
    /// code and the day (add-writing-styles-and-languages D9).
    static func removeWritingSigns(_ db: Database, dictationID id: String, erasing: Bool) throws {
        // False only in a test library opened at an older version.
        guard try db.tableExists("writing_sign") else { return }
        try db.execute(
            sql: erasing
                ? "DELETE FROM writing_sign WHERE dictation_id = ?"
                : "UPDATE writing_sign SET dictation_id = NULL WHERE dictation_id = ?",
            arguments: [id])
    }
}
