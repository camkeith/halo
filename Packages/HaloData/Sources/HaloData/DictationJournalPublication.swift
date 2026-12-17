import Foundation
import GRDB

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

    init?(_ db: Database, id: String, reopening: Bool) throws {
        guard
            let row = try Row.fetchOne(
                db, sql: "SELECT \(Self.dictation), original_recording_id FROM dictation WHERE id = ?", arguments: [id])
        else { return nil }
        let state: String = row["state"]
        if !reopening && (state == "recording" || (state == "done" && (row["outcome"] as String?) == nil)) {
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
            case beforeCommit, afterCommit, beforeRetirement, afterRetirement, afterReceipt
        }

        func observePublication(_ probe: (@Sendable (PublicationStep) throws -> Void)?) {
            publicationProbe = probe
        }
    #endif

    /// A nil job means the ordinary store already committed on its primary writer. Capture
    /// this journal's identity so a delayed task cannot publish across a close and reopen.
    public func historyPublication(id: String) -> (@Sendable () async throws -> Bool)? {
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
            let snapshot = try await self.journalExclusive("claim") {
                let snapshot = try await journal.read { try JournalSnapshot($0, id: id, reopening: false) }
                if snapshot != nil { self.publishingDictations.insert(id) }
                return snapshot
            }
            if snapshot != nil || self.publishingDictations.contains(id) {
                try await self.transfer(snapshot, id: id, journal: journal)
                self.publishingDictations.remove(id)
            }
            return try await self.read { db in
                try String.fetchOne(
                    db, sql: "SELECT id FROM dictation WHERE id = ? AND state != 'recording' AND trashed_at IS NULL",
                    arguments: [id]) != nil
            }
        }
    }

    /// Called under the primary gate before accepting journal work or repairing paths.
    /// Stale recording rows move intact and are then handled by the ordinary recovery pass.
    func replayDictationJournal(_ journal: DictationJournalDatabase) async throws {
        let ids = try await journal.read { try String.fetchAll($0, sql: "SELECT id FROM dictation ORDER BY rowid") }
        for id in ids {
            let snapshot = try await journal.read { try JournalSnapshot($0, id: id, reopening: true) }
            try await transfer(snapshot, id: id, journal: journal)
        }
        // A process may have died between durable journal retirement and receipt removal.
        try await durableWrite { try $0.execute(sql: "DELETE FROM dictation_publication") }
    }

    private func transfer(_ snapshot: JournalSnapshot?, id: String, journal: DictationJournalDatabase) async throws {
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
        try await retirePublicationReceipt(id: id)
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
