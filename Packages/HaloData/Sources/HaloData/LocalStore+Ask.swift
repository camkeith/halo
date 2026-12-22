import CryptoKit
import Foundation
import GRDB
import HaloCore
import Synchronization

/// An admitted input to this Ask reply was invalidated. The name preserves the original meeting error API.
public enum AskMeetingInputError: Error, Equatable {
    case erased
}

/// Refusal leaves the reply writable so Ask can finish the same turn with local evidence.
public enum AskSearchOnlyCommitError: Error, Equatable {
    case approvalRevoked
}

/// Calls the actual SQLite commit synchronously while approval is still current.
public typealias AskSearchOnlyCommit = @Sendable (_ commit: () throws -> Void) throws -> Void

/// Ask chats in the library (add-ask D3, D14). Every call runs inside the store's one-at-a-time `exclusive`, so the
/// store serializes its own operations. Other stores can open and write the same library.
extension LocalStore {
    // MARK: Writes

    /// Creates a chat with its first message and returns the chat id. The title comes from the message (D14) unless
    /// one is passed. New attachment content is written to `Attachments/` first, then every row in one transaction
    /// (D3 rule 3); `attachments` are the draft's cards, and only those `firstVersion` lists are stored.
    @discardableResult
    public func createConversation(
        id: String? = nil, title: String? = nil, firstVersion: AskVersion, attachments: [AskDraftAttachment],
        at time: Date, startsReply: Bool = false
    ) async throws -> String {
        let chatID = id ?? Self.newID()
        let chatTitle = title ?? AskThread.title(from: firstVersion.text, attachments: firstVersion.attachments)
        let stamp = StoreTime.string(from: time)
        try await exclusive {
            try await self.writeVersion(firstVersion, drafts: attachments, startsReply: startsReply) { db in
                try db.execute(
                    sql: """
                        INSERT INTO ask_conversation (id, title, created_at, updated_at) VALUES (?, ?, ?, ?)
                        """,
                    arguments: [chatID, chatTitle, stamp, stamp])
                try AskStore.insertTurn(
                    db, id: firstVersion.turnID, conversationID: chatID, parentVersionID: nil,
                    createdAt: firstVersion.sentAt)
                return 1
            }
        }
        return chatID
    }

    /// Sends a message after `parentVersionID` (nil only for a chat's first turn) as a new turn, selected.
    public func appendTurn(
        conversationID: String, parentVersionID: String?, version: AskVersion, attachments: [AskDraftAttachment],
        startsReply: Bool = false
    ) async throws {
        try await exclusive {
            try await self.writeVersion(version, drafts: attachments, startsReply: startsReply) { db in
                let turns =
                    try Int.fetchOne(
                        db,
                        sql: """
                            SELECT COUNT(*) FROM ask_turn WHERE conversation_id = ? AND parent_version_id IS ?
                            """,
                        arguments: [conversationID, parentVersionID]) ?? 0
                guard turns == 0, try AskStore.activeConversation(db, id: conversationID) else {
                    throw StoreError.invalidChat
                }
                if let parentVersionID {
                    guard try AskStore.conversationID(db, versionID: parentVersionID) == conversationID else {
                        throw StoreError.invalidChat
                    }
                }
                try AskStore.insertTurn(
                    db, id: version.turnID, conversationID: conversationID, parentVersionID: parentVersionID,
                    createdAt: version.sentAt)
                try AskStore.touch(db, conversationID: conversationID, at: version.sentAt)
                return 1
            }
        }
    }

    /// Adds an edit or retry of `turnID` (rules 1 and 2). Its ordinal is the turn's next one; with `select` it becomes
    /// the turn's shown version. Turns that followed another version stay attached to it.
    public func addVersion(
        turnID: String, version: AskVersion, attachments: [AskDraftAttachment], select: Bool, startsReply: Bool = false
    ) async throws {
        guard version.turnID == turnID else { throw StoreError.invalidChat }
        try await exclusive {
            try await self.writeVersion(
                version, drafts: attachments, selected: select, startsReply: startsReply
            ) { db in
                guard
                    let chat = try String.fetchOne(
                        db, sql: "SELECT conversation_id FROM ask_turn WHERE id = ?", arguments: [turnID]),
                    try AskStore.activeConversation(db, id: chat)
                else { throw StoreError.invalidChat }
                if select {
                    try db.execute(sql: "UPDATE ask_version SET selected = 0 WHERE turn_id = ?", arguments: [turnID])
                }
                try AskStore.touch(db, conversationID: chat, at: version.sentAt)
                return try Int.fetchOne(
                    db, sql: "SELECT COALESCE(MAX(ordinal), 0) + 1 FROM ask_version WHERE turn_id = ?",
                    arguments: [turnID]) ?? 1
            }
        }
    }

    /// Shows a version and its own later turns.
    public func selectVersion(id: String) async throws {
        try await exclusive {
            try await self.write { db in
                guard
                    let turn = try String.fetchOne(
                        db, sql: "SELECT turn_id FROM ask_version WHERE id = ?", arguments: [id])
                else { throw StoreError.invalidChat }
                try db.execute(
                    sql: "UPDATE ask_version SET selected = 0 WHERE turn_id = ? AND selected = 1", arguments: [turn])
                try db.execute(sql: "UPDATE ask_version SET selected = 1 WHERE id = ?", arguments: [id])
            }
        }
    }

    /// Branch into New Chat (rule 8): copies the selected path through `throughVersionID` into a new chat with new
    /// ids and the same texts, replies, sources and attachment links (no byte copy), titled from its first message.
    /// One `branched-chat` change set; undoing it moves the new chat to Trash. Returns the new chat's id.
    @discardableResult
    public func branchConversation(throughVersionID: String, at time: Date) async throws -> String {
        try await branchConversationWithUndo(throughVersionID: throughVersionID, at: time).chatID
    }

    /// Returns the branch and its change set from the same transaction for the window's Undo command.
    public func branchConversationWithUndo(throughVersionID: String, at time: Date) async throws
        -> (chatID: String, changeSetID: String)
    {
        let stamp = StoreTime.string(from: time)
        return try await exclusive {
            try await self.write { db in
                guard let source = try AskStore.conversationID(db, versionID: throughVersionID),
                    try AskStore.activeConversation(db, id: source),
                    let thread = try AskStore.thread(db, id: source)
                else { throw StoreError.invalidChat }
                let path = thread.selectedPath()
                guard let end = path.firstIndex(where: { $0.id == throughVersionID }) else {
                    throw StoreError.invalidChat
                }
                let chatID = Self.newID()
                let title = AskThread.title(from: path[0].text, attachments: path[0].attachments)
                try db.execute(
                    sql: "INSERT INTO ask_conversation (id, title, created_at, updated_at) VALUES (?, ?, ?, ?)",
                    arguments: [chatID, title, stamp, stamp])
                var parent: String?
                for version in path[...end] {
                    let turnID = Self.newID()
                    let versionID = Self.newID()
                    try AskStore.insertTurn(
                        db, id: turnID, conversationID: chatID, parentVersionID: parent, createdAt: version.sentAt)
                    var copy = version
                    copy.id = versionID
                    copy.turnID = turnID
                    try AskStore.insertVersion(db, copy, ordinal: 1, selected: true)
                    try AskStore.insertLinks(db, versionID: versionID, refs: version.attachments)
                    try AskInputSpans.copy(db, from: version.id, to: versionID)
                    try AskStore.copyReply(db, fromVersionID: version.id, toVersionID: versionID, branchedAt: stamp)
                    parent = versionID
                }
                try db.execute(
                    sql: """
                        UPDATE ask_conversation SET last_model_id = (
                          SELECT last_model_id FROM ask_conversation WHERE id = ?) WHERE id = ?
                        """,
                    arguments: [source, chatID])
                let changeSetID = try AskJournal.record(
                    db, chatID: chatID, key: "branched-chat", field: "trashed_at", before: stamp, after: nil,
                    createdAt: stamp)
                return (chatID, changeSetID)
            }
        }
    }

    // MARK: Replies

    /// Starts the reply to a version or returns the id of its existing waiting reply. Never restarts a final reply.
    @discardableResult
    public func beginReply(versionID: String, at time: Date) async throws -> String {
        let id = Self.newID()
        let stamp = StoreTime.string(from: time)
        return try await exclusive {
            try await self.write { db in
                guard
                    let chat = try AskStore.conversationID(db, versionID: versionID),
                    try AskStore.activeConversation(db, id: chat)
                else { throw StoreError.invalidChat }
                try db.execute(
                    sql: """
                        INSERT INTO ask_reply (id, version_id, state, started_at) VALUES (?, ?, 'waiting', ?)
                        ON CONFLICT(version_id) DO NOTHING
                        """,
                    arguments: [id, versionID, stamp])
                guard
                    let waiting = try String.fetchOne(
                        db, sql: "SELECT id FROM ask_reply WHERE version_id = ? AND state = 'waiting'",
                        arguments: [versionID])
                else { throw StoreError.invalidChat }
                return waiting
            }
        }
    }

    /// Settles an unadmitted version without changing a reply that already started writing or finished.
    public func stopUnadmittedReply(versionID: String, at time: Date) async throws {
        let id = Self.newID()
        let stamp = StoreTime.string(from: time)
        try await exclusive {
            try await self.write { db in
                try db.execute(
                    sql: """
                        INSERT INTO ask_reply (id, version_id, state, started_at, finished_at)
                        SELECT ?, id, 'stopped', ?, ? FROM ask_version WHERE id = ?
                        ON CONFLICT(version_id) DO UPDATE SET state = 'stopped', finished_at = excluded.finished_at
                        WHERE ask_reply.state = 'waiting'
                        """,
                    arguments: [id, stamp, stamp, versionID])
            }
        }
    }

    /// Records what the reply looked at (the evidence line), as soon as search returns.
    public func setReplyEvidence(id: String, evidence: AskEvidenceRecord) async throws {
        try await exclusive {
            try await self.write { db in
                try AskStore.requireMeetingInputs(id, db)
                try db.execute(
                    sql: """
                        UPDATE ask_reply SET evidence_kinds = ?, evidence_passages = ?, evidence_items = ?,
                          evidence_dates = ?
                        WHERE id = ?
                        """,
                    arguments: [
                        evidence.kinds.joined(separator: ","), evidence.passages, evidence.items,
                        evidence.dates?.stored, id,
                    ])
            }
        }
    }

    /// Bind meeting and indexed prompt inputs, and the ids of every memory version in the prompt, before inference,
    /// while the source revisions can still be checked.
    public func registerAskMeetingInputs(
        replyID: String, sources: [AskSourceRecord], previousReplies: [AskReply], memories: [String] = []
    ) async throws {
        let meetings = sources.filter { $0.kind == "meeting" }
        guard
            !meetings.isEmpty || !previousReplies.isEmpty || !memories.isEmpty
                || sources.contains(where: { $0.indexedCitation != nil })
        else { return }
        try await exclusive {
            let session = self.vaultExportSession
            try await self.write { db in
                try AskStore.requireMeetingInputs(replyID, db)
                guard
                    try Bool.fetchOne(
                        db,
                        sql: """
                            SELECT EXISTS(SELECT 1 FROM ask_reply WHERE id = ? AND state IN ('waiting', 'writing'))
                            """, arguments: [replyID]) == true
                else { throw StoreError.invalidChat }
                try AskRetrievalBindings.register(db, replyID: replyID, sources: sources, session: session)
                for source in meetings {
                    guard try !AskStore.checkedSource(db, source).excerptRemoved else { throw StoreError.conflict }
                    try db.execute(
                        sql: "INSERT OR IGNORE INTO ask_reply_meeting_input VALUES (?, ?, ?)",
                        arguments: [replyID, source.itemID, source.meetingGeneration ?? 0])
                }
                for memory in memories {
                    try db.execute(
                        sql: """
                            INSERT OR IGNORE INTO ask_reply_memory
                            SELECT ?, id FROM memory WHERE id = ? AND expired_at IS NULL
                            """, arguments: [replyID, memory])
                    guard db.changesCount == 1 else { throw StoreError.conflict }
                }
                for previous in previousReplies {
                    guard previous.state.isFinal, !previous.text.isEmpty,
                        try Bool.fetchOne(
                            db,
                            sql: """
                                SELECT EXISTS(SELECT 1 FROM ask_reply WHERE id = ? AND text = ? AND state = ?
                                    AND meeting_inputs_erased = 0)
                                """, arguments: [previous.id, previous.text, previous.state.rawValue]) == true
                    else { throw StoreError.conflict }
                    try AskStore.copyMeetingInputs(db, from: previous.id, to: replyID)
                    try AskStore.copyMemories(db, from: previous.id, to: replyID)
                    try AskRetrievalBindings.copyInputs(db, from: previous.id, to: replyID)
                }
            }
        }
    }

    /// The once-per-second flush of a streaming reply (D7): the text so far, state `writing`. A final reply is never
    /// changed here, and the search index is not touched until the reply finishes.
    public func updateReplyText(id: String, text: String) async throws {
        try await exclusive {
            try await self.write { db in
                try AskStore.requireMeetingInputs(id, db)
                try db.execute(
                    sql: """
                        UPDATE ask_reply SET text = ?, state = 'writing'
                        WHERE id = ? AND state IN ('waiting', 'writing')
                        """,
                    arguments: [text, id])
            }
        }
    }

    /// Ends a waiting or writing reply with its text, model, duration and cited sources in one transaction, and
    /// marks the chat's last activity. Fresh evidence counts can replace the counts shown while waiting.
    /// An already-final reply throws `invalidChat` without changing the chat.
    public func finishReply(
        id: String, state: AskReplyState, text: String, modelID: String?, durationMs: Int?,
        sources: [AskSourceRecord], failure: String? = nil, memoryRefusal: AskMemoryRefusal? = nil,
        evidence: AskEvidenceRecord? = nil, approvingSearchOnlyCommit: AskSearchOnlyCommit? = nil,
        taint: TaintLabel? = nil, at time: Date
    ) async throws {
        guard state.isFinal else { throw StoreError.invalidChat }
        if approvingSearchOnlyCommit != nil {
            guard state == .searchOnly, text.isEmpty, modelID == nil, durationMs == nil, failure == nil,
                memoryRefusal == nil
            else { throw StoreError.invalidChat }
        }
        let failureCode = AskLogLine.FailureReason.notEnoughMemory.rawValue
        let storedFailure = failure == failureCode ? memoryRefusal?.storedFailure ?? failure : failure
        let stamp = StoreTime.string(from: time)
        try await exclusive {
            let session = self.vaultExportSession
            let writeReply: @Sendable (Database) throws -> Void = { db in
                try AskStore.requireMeetingInputs(id, db)
                guard
                    let chat = try String.fetchOne(
                        db,
                        sql: """
                            SELECT ask_turn.conversation_id FROM ask_reply
                            JOIN ask_version ON ask_version.id = ask_reply.version_id
                            JOIN ask_turn ON ask_turn.id = ask_version.turn_id
                            WHERE ask_reply.id = ?
                            """,
                        arguments: [id])
                else { throw StoreError.invalidChat }
                let proposed: [AskSourceRecord]
                if state == .searchOnly {
                    proposed = try sources.map { try AskStore.checkedSource(db, $0) }
                    try AskRetrievalBindings.register(db, replyID: id, sources: proposed, session: session)
                } else {
                    proposed = sources
                }
                let committedSources = try AskRetrievalBindings.checkedSources(db, replyID: id, sources: proposed)
                try db.execute(
                    sql: """
                        UPDATE ask_reply
                        SET text = ?, state = ?, finished_at = ?, model_id = ?, duration_ms = ?, failure = ?,
                            taint = ?, evidence_kinds = COALESCE(?, evidence_kinds), evidence_passages = COALESCE(?, evidence_passages),
                            evidence_items = COALESCE(?, evidence_items), evidence_dates = COALESCE(?, evidence_dates)
                        WHERE id = ? AND state IN ('waiting', 'writing')
                        """,
                    arguments: [
                        text, state.rawValue, stamp, modelID, durationMs, storedFailure, taint?.rawValue,
                        evidence?.kinds.joined(separator: ","), evidence?.passages, evidence?.items,
                        evidence?.dates?.stored, id,
                    ]
                )
                guard db.changesCount == 1 else { throw StoreError.invalidChat }
                try db.execute(sql: "DELETE FROM ask_source WHERE reply_id = ?", arguments: [id])
                for source in committedSources {
                    try AskStore.insertSource(db, replyID: id, source)
                }
                try AskRetrievalBindings.pruneUncited(db, replyID: id)
                try db.execute(
                    sql: """
                        UPDATE ask_conversation SET updated_at = max(updated_at, ?),
                          last_model_id = COALESCE(?, last_model_id)
                        WHERE id = ?
                        """,
                    arguments: [stamp, state == .done ? modelID : nil, chat])
            }
            guard let approvingSearchOnlyCommit else { return try await self.write(writeReply) }
            try await self.writeWithoutStep { db in
                try db.beginTransaction()
                do {
                    try writeReply(db)
                    try approvingSearchOnlyCommit(db.commit)
                    guard !db.isInsideTransaction else { throw AskSearchOnlyCommitError.approvalRevoked }
                } catch {
                    if db.isInsideTransaction { try db.rollback() }
                    throw error
                }
            }
        }
    }

    /// At start: replies a quit cut off (`waiting` or `writing`) become `stopped` with the code `interrupted`, keeping
    /// their partial text. Returns how many. A step a quit left `running` is settled as `endStep` would: applied when
    /// its change committed, a waiting card again when it came from one, else removed (add-agent-tools D7).
    @discardableResult
    public func markInterruptedReplies(at time: Date) async throws -> Int {
        let stamp = StoreTime.string(from: time)
        return try await exclusive {
            try await self.write { db in
                try AskSteps.settle(db, where: "1", [])
                try db.execute(
                    sql: """
                        UPDATE ask_reply SET state = 'stopped', failure = 'interrupted', finished_at = ?
                        WHERE state IN ('waiting', 'writing')
                        """,
                    arguments: [stamp])
                return db.changesCount
            }
        }
    }

    // MARK: Reads

    /// Read the captions and their redaction generation together so a saved excerpt can be checked later. Nil for a
    /// conversation Always-on heard, which Ask never reads (add-always-on D8).
    public func askMeetingTranscript(id: String) async throws -> AskMeetingTranscript? {
        try await exclusive {
            try await self.read { db in
                guard
                    let meeting = try Row.fetchOne(
                        db,
                        sql: """
                            SELECT title, in_person, speaker_others, redaction_generation,
                              in_person = 1 OR calendar_series_key IS NOT NULL OR occurrence_date IS NOT NULL
                                AS outside
                            FROM meeting WHERE id = ? AND trashed_at IS NULL AND origin = 'meeting'
                            """, arguments: [id])
                else { return nil }
                let segments = try Self.storedMeetingSegments(db, id: id)
                let mixed = meeting["outside"] || segments.contains { $0.taint != .firstParty }
                return AskMeetingTranscript(
                    title: meeting["title"], inPerson: meeting["in_person"], speakerOthers: meeting["speaker_others"],
                    redactionGeneration: meeting["redaction_generation"],
                    segments: segments, taint: mixed ? .mixed : .firstParty)
            }
        }
    }

    /// Rows of `list_items` (add-agent-tools D5), newest first, outside Trash: notes (in one of `folderIDs` when
    /// given), meetings or dictations created within `range`. Each title carries its label: an imported note's title
    /// comes from its file, and a meeting's title from an invitation is mixed.
    public func askItemRows(
        kind: SearchScope, folderIDs: [String]? = nil, range: DateInterval? = nil, limit: Int
    ) async throws -> [AskItemRow] {
        guard kind != .chat, limit > 0, folderIDs?.isEmpty != true else { return [] }
        let folders = try folderIDs.map { String(decoding: try JSONEncoder().encode($0), as: UTF8.self) }
        let from = range.map { StoreTime.string(from: $0.start) } ?? ""
        let until = range.map { StoreTime.string(from: $0.end) } ?? "9999"
        return try await exclusive {
            try await self.read { db in
                switch kind {
                case .note:
                    let rows = try Row.fetchAll(
                        db,
                        sql: """
                            SELECT id, created_at, CASE WHEN title IS NULL OR trim(title) = '' THEN 'Note' ELSE title END
                              AS title
                            FROM note WHERE trashed_at IS NULL AND is_template = 0
                              AND (? IS NULL OR folder_id IN (SELECT value FROM json_each(?)))
                              AND created_at >= ? AND created_at < ?
                            ORDER BY created_at DESC, id DESC LIMIT ?
                            """, arguments: [folders, folders, from, until, limit])
                    return try rows.map { row in
                        let id: String = row["id"]
                        return AskItemRow(
                            kind: .note, id: id, title: row["title"], date: StoreTime.date(from: row["created_at"]),
                            label: try TaintRuns.title(db, noteID: id))
                    }
                case .meeting:
                    return try Row.fetchAll(
                        db,
                        sql: """
                            SELECT id, created_at, CASE WHEN title IS NULL OR trim(title) = '' THEN 'Meeting'
                              ELSE title END AS title,
                              calendar_series_key IS NOT NULL OR occurrence_date IS NOT NULL AS invited
                            FROM meeting WHERE trashed_at IS NULL AND origin = 'meeting'
                              AND created_at >= ? AND created_at < ?
                            ORDER BY created_at DESC, id DESC LIMIT ?
                            """, arguments: [from, until, limit]
                    ).map { row in
                        AskItemRow(
                            kind: .meeting, id: row["id"], title: row["title"],
                            date: StoreTime.date(from: row["created_at"]),
                            label: row["invited"] ? .mixed : .firstParty)
                    }
                case .dictation:
                    return try Row.fetchAll(
                        db,
                        sql: """
                            SELECT id, created_at FROM dictation
                            WHERE state != 'recording' AND trashed_at IS NULL AND created_at >= ? AND created_at < ?
                            ORDER BY created_at DESC, created_at_fraction DESC, id DESC LIMIT ?
                            """, arguments: [from, until, limit]
                    ).map { row in
                        AskItemRow(
                            kind: .dictation, id: row["id"], title: "Dictation",
                            date: StoreTime.date(from: row["created_at"]), label: .firstParty)
                    }
                // What Always-on heard stays out of Ask until Ask can cite a conversation (add-always-on D8).
                case .chat, .heard:
                    return []
                }
            }
        }
    }

    public func askNoteText(id: String) async throws -> AskNoteText? {
        try await exclusive {
            try await self.read { db in
                guard
                    let note = try Row.fetchOne(
                        db, sql: "SELECT body, current_version_id FROM note WHERE id = ?", arguments: [id])
                else { return nil }
                return AskNoteText(
                    body: note["body"], runs: try? TaintRuns.load(db, versionID: note["current_version_id"]),
                    titleTaint: try TaintRuns.title(db, noteID: id))
            }
        }
    }

    /// The whole chat tree, trashed or not; nil when no chat has the id.
    public func conversation(id: String) async throws -> AskThread? {
        try await exclusive {
            try await self.read { db in try AskStore.thread(db, id: id) }
        }
    }

    /// Each reply's evidence, duration, failure and sources in a chat, by version id.
    public func replyDetails(conversationID: String) async throws -> [String: AskReplyDetails] {
        try await exclusive {
            try await self.read { db in try AskStore.details(db, conversationID: conversationID) }
        }
    }

    /// Observe whether the sources held by a running reply still exist, including the initial snapshot.
    public func observeAskSources(_ sources: [AskSourceRecord]) throws -> AsyncThrowingStream<[AskSourceRecord], Error>
    {
        try observeLibrary { db in try sources.map { try AskStore.checkedSource(db, $0) } }
    }

    public func observeErasedAskMeetingReplies() throws -> AsyncThrowingStream<Set<String>, Error> {
        try observeLibrary { db in
            try String.fetchSet(db, sql: "SELECT id FROM ask_reply WHERE meeting_inputs_erased = 1")
        }
    }

    /// Read the thread and its source cards from the same snapshot, then follow committed changes.
    public func observeAskConversation(id: String) throws -> AsyncThrowingStream<AskConversationSnapshot?, Error> {
        try observeLibrary { db in
            guard let thread = try AskStore.thread(db, id: id) else { return nil }
            let blobs = try Row.fetchAll(
                db,
                sql: """
                    SELECT hash, kind, page_count, line_count, thumbnail
                    FROM ask_blob WHERE hash IN (
                        SELECT link.blob_hash FROM ask_version_attachment link
                        JOIN ask_version version ON version.id = link.version_id
                        JOIN ask_turn turn ON turn.id = version.turn_id
                        WHERE turn.conversation_id = ?
                    )
                    """,
                arguments: [id]
            ).map { row in
                (
                    row["hash"] as String,
                    AskAttachmentCardMetadata(
                        kind: row["kind"], pageCount: row["page_count"], lineCount: row["line_count"],
                        thumbnail: row["thumbnail"])
                )
            }
            return AskConversationSnapshot(
                thread: thread, replies: try AskStore.details(db, conversationID: id),
                blobs: Dictionary(uniqueKeysWithValues: blobs),
                memories: try MemoryStore.saved(db, conversationID: id),
                inDictations: Set(
                    try String.fetchAll(
                        db,
                        sql: """
                            SELECT ask_version.id FROM ask_turn JOIN ask_version ON ask_version.turn_id = ask_turn.id
                            JOIN agent_input_span ON version_id = ask_version.id AND source_kind = 'dictation'
                            JOIN dictation ON dictation.id = source_id
                            WHERE conversation_id = ?
                            """, arguments: [id])))
        }
    }

    func observeLibrary<Value: Equatable & Sendable>(
        _ fetch: @escaping @Sendable (Database) throws -> Value
    ) throws -> AsyncThrowingStream<Value, Error> {
        guard let pool, !closingPool else { throw StoreError.notOpen }
        let observations = libraryObservations
        return AsyncThrowingStream(bufferingPolicy: .bufferingNewest(1)) { sink in
            let observation = ValueObservation.tracking(fetch).removeDuplicates().start(
                in: pool, scheduling: .task,
                onError: { sink.finish(throwing: $0) },
                onChange: { sink.yield($0) })
            let id = observations.insert(observation) { sink.finish(throwing: StoreError.notOpen) }
            sink.onTermination = { _ in observations.remove(id) }
        }
    }

    /// Stops every store observation before the pool closes (issue #220), and ends each stream with `notOpen`.
    /// GRDB queues an observation's first reader request on the reader pool's serial queue, and a cancelled
    /// observation still opens a reader when that request runs. One more request on the same queue waits for every
    /// request before it, so after this returns no observation opens a reader or reaches the writer.
    func stopLibraryObservations() async {
        let started = libraryObservations.stopAll()
        guard let pool, started else { return }
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            pool.asyncRead { _ in done.resume() }
        }
    }

    /// Recall only sent user text from kept conversations. Prefer this chat before deduplicating messages.
    public func observeAskHistory(chatID: String?) throws -> AsyncThrowingStream<[AskHistory.Entry], Error> {
        try observeLibrary { db in
            let rows = try Row.fetchAll(
                db,
                sql: """
                    WITH messages AS (
                        SELECT version.id, version.text, version.sent_at, chat.id AS chat_id, version.rowid AS position,
                            CASE WHEN chat.id = ? THEN 0 ELSE 1 END AS priority
                        FROM ask_version version
                        JOIN ask_turn turn ON turn.id = version.turn_id
                        JOIN ask_conversation chat ON chat.id = turn.conversation_id
                        WHERE chat.trashed_at IS NULL AND version.text NOT IN ('', '\(MemoryEraser.forgotten)')
                    ), ranked AS (
                        SELECT *, ROW_NUMBER() OVER (
                            PARTITION BY text ORDER BY priority, sent_at DESC, position DESC
                        ) AS occurrence FROM messages
                    )
                    SELECT id, text, sent_at, chat_id FROM ranked WHERE occurrence = 1
                    ORDER BY priority, sent_at DESC, position DESC LIMIT ?
                    """,
                arguments: [chatID, AskHistory.limit])
            return try rows.map { row in
                let stamp: String = row["sent_at"]
                guard let sentAt = StoreTime.date(from: stamp) else { throw StoreError.invalidChat }
                return AskHistory.Entry(
                    text: row["text"], origins: try AskInputSpans.load(db, versionID: row["id"]),
                    chatID: row["chat_id"], sentAt: sentAt)
            }
        }
    }

    /// Chats outside Trash, most recent activity first.
    public func recentConversations(limit: Int) async throws -> [AskConversationRow] {
        try await allConversations(before: nil, limit: limit)
    }

    /// Chats outside Trash, most recent activity first, after the `before` row (keyset paging).
    public func allConversations(before: AskConversationRow?, limit: Int) async throws -> [AskConversationRow] {
        let cursor = before.map { (StoreTime.string(from: $0.updatedAt), $0.id) }
        return try await exclusive {
            try await self.read { db in
                var sql = AskStore.rowSelect + " WHERE trashed_at IS NULL"
                var arguments: [(any DatabaseValueConvertible)?] = []
                if let cursor {
                    sql += " AND (updated_at < ? OR (updated_at = ? AND id < ?))"
                    arguments += [cursor.0, cursor.0, cursor.1]
                }
                sql += " ORDER BY updated_at DESC, id DESC LIMIT ?"
                arguments.append(limit)
                return try Row.fetchAll(db, sql: sql, arguments: StatementArguments(arguments)).map(AskStore.row)
            }
        }
    }

    /// Stored attachment metadata, or nil when no content has that hash.
    public func blob(hash: String) async throws -> AskBlob? {
        try await exclusive {
            try await self.read { db in
                try Row.fetchOne(
                    db,
                    sql: """
                        SELECT hash, kind, uti, byte_count, extracted_text, page_count, line_count, thumbnail,
                          created_at
                        FROM ask_blob WHERE hash = ?
                        """,
                    arguments: [hash]
                ).map(AskStore.blob)
            }
        }
    }

    /// The attachment's content, decrypted into memory only (previews never write a plain copy).
    public func blobData(hash: String) async throws -> Data {
        try await exclusive {
            guard let audioKey = self.audioKey else { throw StoreError.notOpen }
            let row = try await self.read { db in
                try Row.fetchOne(
                    db, sql: "SELECT file_id, wrapped_file_key, byte_count FROM ask_blob WHERE hash = ?",
                    arguments: [hash]
                ).map { row -> (String, Data, Int) in (row["file_id"], row["wrapped_file_key"], row["byte_count"]) }
            }
            guard let (fileID, wrapped, byteCount) = row, let uuid = UUID(uuidString: fileID),
                uuid.uuidString.lowercased() == fileID
            else { throw StoreError.invalidAttachment }
            var fileKey = try Self.unwrap(wrapped, audioKey: audioKey)
            defer { fileKey.resetBytes(in: 0..<fileKey.count) }
            let bytes = try AskAttachmentCleanup.withDirectory(at: self.root) { directory in
                try AttachmentFile.read(
                    name: "\(fileID).haloatt", in: directory, fileKey: SymmetricKey(data: fileKey), expectedID: uuid,
                    expectedCount: byteCount)
            }
            guard let bytes else { throw StoreError.invalidAttachment }
            return bytes
        }
    }

    /// Bytes chats use on this Mac (D15): the text and thumbnails in their rows plus their attachment files.
    public func askStorageBytes() async throws -> Int64 {
        try await exclusive {
            let (rows, fileIDs) = try await self.read { db -> (Int64, [String]) in
                let rows =
                    try Int64.fetchOne(
                        db,
                        sql: """
                            SELECT
                              (SELECT COALESCE(SUM(length(CAST(title AS BLOB))), 0) FROM ask_conversation)
                              + (SELECT COALESCE(SUM(length(CAST(text AS BLOB)) + length(CAST(look_in AS BLOB))), 0)
                                 FROM ask_version)
                              + (SELECT COALESCE(SUM(length(CAST(text AS BLOB))), 0) FROM ask_reply)
                              + (SELECT COALESCE(SUM(length(CAST(COALESCE(excerpt, '') AS BLOB))
                                 + length(CAST(COALESCE(title, '') AS BLOB))), 0) FROM ask_source)
                              + (SELECT COALESCE(SUM(length(CAST(COALESCE(extracted_text, '') AS BLOB))
                                 + COALESCE(length(thumbnail), 0)), 0) FROM ask_blob)
                              + (SELECT COALESCE(SUM(length(CAST(name AS BLOB))), 0) FROM ask_version_attachment)
                            """) ?? 0
                return (rows, try String.fetchAll(db, sql: "SELECT file_id FROM ask_blob"))
            }
            var files: Int64 = 0
            for fileID in fileIDs {
                let url = try self.fileURL(AskStore.relativePath(fileID: fileID))
                let attributes = try? self.fileManager.attributesOfItem(atPath: url.path)
                files += (attributes?[.size] as? NSNumber)?.int64Value ?? 0
            }
            return rows + files
        }
    }

    // MARK: Search and retention

    /// Ask's evidence over other chats (D8, D14): the owner's own messages and chat titles, never Halo's replies.
    /// One hit per matching message, best first: the chat id, its title, the message's sent time, the excerpt and
    /// the message version id. Trashed chats and `excluding` are left out. A date-only range skips FTS and returns
    /// messages newest first, using the message's sent time rather than the chat's last activity.
    public func searchAskOwnWords(
        _ query: SearchQuery, excluding conversationID: String?, range: DateInterval? = nil, limit: Int
    ) async throws -> [SearchHit] {
        guard let plan = query.plan(for: .chat) else { return [] }
        let match = plan.match
        guard match != nil || (range != nil && query.positive == nil && query.negations.isEmpty && !query.isEmpty)
        else { return [] }
        let started = ContinuousClock.now
        var clauses = ["ask_conversation.trashed_at IS NULL"]
        var arguments: [(any DatabaseValueConvertible)?] = []
        if let match {
            clauses.append("ask_fts MATCH ?")
            arguments.append("{title your_words} : (\(match))")
        }
        if let conversationID {
            clauses.append("ask_conversation.id != ?")
            arguments.append(conversationID)
        }
        if let range {
            clauses.append("ask_version.sent_at >= ? AND ask_version.sent_at < ?")
            arguments += [StoreTime.string(from: range.start), StoreTime.string(from: range.end)]
        }
        for negation in plan.negations {
            clauses.append("ask_version.rowid NOT IN (SELECT rowid FROM ask_fts WHERE ask_fts MATCH ?)")
            arguments.append("{title your_words} : (\(negation))")
        }
        arguments.append(limit)
        let excerpt = match == nil ? "NULL" : "snippet(ask_fts, 1, char(57344), char(57345), '…', 12)"
        let rank = match == nil ? "NULL" : "bm25(ask_fts)"
        let fts = match == nil ? "" : "JOIN ask_fts ON ask_fts.rowid = ask_version.rowid"
        let sql = """
            SELECT ask_conversation.id AS id, ask_version.sent_at AS created_at, ask_conversation.title AS title,
              \(excerpt) AS excerpt, ask_version.id AS version_id, \(rank) AS rank
            FROM ask_version
            \(fts)
            JOIN ask_turn ON ask_turn.id = ask_version.turn_id
            JOIN ask_conversation ON ask_conversation.id = ask_turn.conversation_id
            WHERE \(clauses.joined(separator: " AND "))
            ORDER BY rank, ask_version.sent_at DESC, ask_version.id DESC
            LIMIT ?
            """
        let statement = LibrarySearch.Statement(sql: sql, arguments: StatementArguments(arguments))
        let hits = try await exclusive {
            do {
                return try await self.read { db in try LibrarySearch.hits(db, statement, kind: .chat) }
            } catch  where LibrarySearch.isQuerySyntaxError(error) {
                return []
            }
        }
        let elapsed = ContinuousClock.now - started
        let ms = Int(elapsed.components.seconds * 1000 + elapsed.components.attoseconds / 1_000_000_000_000_000)
        HaloLog.store.info("\(SearchLogLine(ms: ms, kinds: 1, hits: hits.count).text, privacy: .public)")
        return hits
    }

    /// The evidence path fetches only the matched owner-authored message, not the full thread or its replies.
    public func askOwnMessage(conversationID: String, versionID: String) async throws -> String? {
        try await exclusive {
            try await self.read { db in
                try String.fetchOne(
                    db,
                    sql: """
                        SELECT ask_version.text FROM ask_version
                        JOIN ask_turn ON ask_turn.id = ask_version.turn_id
                        JOIN ask_conversation ON ask_conversation.id = ask_turn.conversation_id
                        WHERE ask_version.id = ? AND ask_conversation.id = ? AND ask_conversation.trashed_at IS NULL
                        """, arguments: [versionID, conversationID])
            }
        }
    }

    /// Settings › Ask › Keep chats (D14): deletes every chat whose last activity is older than `keepDays` days, in
    /// Trash or not, without passing through Trash, then the content no chat references. Nil is Forever and deletes
    /// nothing. Returns how many chats were deleted.
    @discardableResult
    public func applyAskRetention(keepDays: Int?, at time: Date) async throws -> Int {
        try await expireChats(keepDays: keepDays, at: time).count
    }

    /// `applyAskRetention`, returning the deleted chats' ids so the windows can let go of them.
    public func expireChats(keepDays: Int?, at time: Date) async throws -> [String] {
        guard let keepDays else { return [] }
        let cutoff = StoreTime.string(from: time.addingTimeInterval(-Double(keepDays) * 86_400))
        let deleted = try await exclusive {
            let (ids, paths) = try await self.write { db -> ([String], [String]) in
                let ids = try String.fetchAll(
                    db, sql: "SELECT id FROM ask_conversation WHERE updated_at < ?", arguments: [cutoff])
                return (ids, try AskStore.purge(db, conversationIDs: ids, expiring: true))
            }
            if !ids.isEmpty || !paths.isEmpty { await self.finishCommittedAskPurge(paths) }
            return ids
        }
        HaloLog.store.notice("\(AskLogLine.retention(chats: deleted.count), privacy: .public)")
        return deleted
    }

    /// How many chats `applyAskRetention` would delete, for the shortening confirmation ("Delete 12 chats older than
    /// 90 days?").
    public func askRetentionPreview(keepDays: Int?, at time: Date) async throws -> Int {
        guard let keepDays else { return 0 }
        let cutoff = StoreTime.string(from: time.addingTimeInterval(-Double(keepDays) * 86_400))
        return try await exclusive {
            try await self.read { db in
                try Int.fetchOne(
                    db, sql: "SELECT COUNT(*) FROM ask_conversation WHERE updated_at < ?", arguments: [cutoff]) ?? 0
            }
        }
    }

    // MARK: Journal, Trash and delete

    /// Moves a chat to Trash in one `trashed-chat` change set. Everything it owns stays until it is purged.
    @discardableResult
    public func trashConversation(id: String, at time: Date) async throws -> String {
        let stamp = StoreTime.string(from: time)
        return try await exclusive {
            try await self.write { db in
                guard
                    let row = try Row.fetchOne(
                        db, sql: "SELECT trashed_at FROM ask_conversation WHERE id = ?", arguments: [id])
                else { throw StoreError.invalidChat }
                let existing: String? = row["trashed_at"]
                guard existing == nil else { throw StoreError.invalidJournal }
                try db.execute(
                    sql: "UPDATE ask_conversation SET trashed_at = ? WHERE id = ?", arguments: [stamp, id])
                return try AskJournal.record(
                    db, chatID: id, key: "trashed-chat", field: "trashed_at", before: nil, after: stamp,
                    createdAt: stamp)
            }
        }
    }

    /// Settings › Ask › Delete All Chats… (D14, TRASH FIRST): moves every chat outside Trash to Trash, each in its
    /// own `trashed-chat` change set, in one transaction. Returns the change sets, so one Undo puts every chat back
    /// and a chat erased since does not block the others.
    @discardableResult
    public func trashAllConversations(at time: Date) async throws -> [String] {
        let stamp = StoreTime.string(from: time)
        return try await exclusive {
            try await self.write { db in
                let ids = try String.fetchAll(
                    db, sql: "SELECT id FROM ask_conversation WHERE trashed_at IS NULL ORDER BY updated_at")
                return try ids.map { id in
                    try db.execute(
                        sql: "UPDATE ask_conversation SET trashed_at = ? WHERE id = ?", arguments: [stamp, id])
                    return try AskJournal.record(
                        db, chatID: id, key: "trashed-chat", field: "trashed_at", before: nil, after: stamp,
                        createdAt: stamp)
                }
            }
        }
    }

    /// Delete All Chats… with Erase Immediately chosen: deletes every chat, in Trash or not, and the content no chat
    /// references, without Undo. Returns how many chats were deleted.
    @discardableResult
    public func deleteAllConversationsNow() async throws -> Int {
        try await exclusive {
            let (count, paths) = try await self.write { db -> (Int, [String]) in
                let ids = try String.fetchAll(db, sql: "SELECT id FROM ask_conversation")
                return (ids.count, try AskStore.purge(db, conversationIDs: ids))
            }
            if count > 0 || !paths.isEmpty { await self.finishCommittedAskPurge(paths) }
            return count
        }
    }

    /// Puts a chat back from Trash in one `restored-chat` change set.
    @discardableResult
    public func restoreConversation(id: String, at time: Date) async throws -> String {
        let stamp = StoreTime.string(from: time)
        return try await exclusive {
            try await self.write { db in
                guard
                    let row = try Row.fetchOne(
                        db, sql: "SELECT trashed_at FROM ask_conversation WHERE id = ?", arguments: [id])
                else { throw StoreError.invalidChat }
                let existing: String? = row["trashed_at"]
                guard let existing else { throw StoreError.invalidJournal }
                try db.execute(sql: "UPDATE ask_conversation SET trashed_at = NULL WHERE id = ?", arguments: [id])
                return try AskJournal.record(
                    db, chatID: id, key: "restored-chat", field: "trashed_at", before: existing, after: nil,
                    createdAt: stamp)
            }
        }
    }

    /// Renames a chat in one `renamed-chat` change set. Nil, recording nothing, when the title does not change.
    /// Throws `invalidText` for a title that is empty after trimming.
    @discardableResult
    public func renameConversation(id: String, title: String, at time: Date) async throws -> String? {
        let stamp = StoreTime.string(from: time)
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw StoreError.invalidText }
        return try await exclusive {
            try await self.write { db in
                guard
                    let old = try String.fetchOne(
                        db, sql: "SELECT title FROM ask_conversation WHERE id = ?", arguments: [id])
                else { throw StoreError.invalidChat }
                if old == trimmed { return nil }
                try db.execute(sql: "UPDATE ask_conversation SET title = ? WHERE id = ?", arguments: [trimmed, id])
                return try AskJournal.record(
                    db, chatID: id, key: "renamed-chat", field: "title", before: old, after: trimmed,
                    createdAt: stamp)
            }
        }
    }

    /// Commits a non-undoable chat purge. Once committed, a cleanup failure does not turn it into a refusal.
    /// Unreferenced files are removed only after a full WAL truncate, or retried by retention and on open.
    public func deleteConversationNow(id: String, requiringTrash: Bool = false) async throws {
        guard includesAsk else { throw StoreError.invalidChat }
        try await exclusive {
            let paths = try await self.write { db in
                try AskStore.purge(db, conversationIDs: [id], requiringTrash: requiringTrash)
            }
            await self.finishCommittedAskPurge(paths)
        }
    }

    /// The WAL truncate and file removal after a committed chat purge. The chats are gone once the purge commits, so
    /// a failure here defers the files to the sweep (retention and the next open) instead of reporting a refusal.
    func finishCommittedAskPurge(_ paths: [String]) async {
        do {
            try beforeAskDeleteCheckpoint()
            try await requireFullTruncate()
            try removePurgedAskAttachments(paths)
        } catch {
            askDeleteCleanupPending = true
            let reason = (error as? StoreError)?.reason ?? "unknown"
            HaloLog.store.notice("ask delete cleanup deferred reason=\(reason, privacy: .public)")
        }
    }

    // MARK: Internals

    /// Writes the version's new attachment content to files, then runs `rows` (which inserts what the version hangs
    /// off and returns its ordinal), the version, the blob rows and the links in one transaction. Files written for a
    /// rolled-back transaction are removed. A sweep resolves an uncertain commit against current blob rows.
    private func writeVersion(
        _ version: AskVersion, drafts: [AskDraftAttachment], selected: Bool = true, startsReply: Bool,
        rows: @escaping @Sendable (Database) throws -> Int
    ) async throws {
        try AskInputSpans.check(version.origins, text: version.text)
        let (pending, lease) = try await writeNewBlobs(refs: version.attachments, drafts: drafts)
        defer { lease.map(AskAttachmentCleanup.release) }
        let created = StoreTime.string(from: version.sentAt)
        let replyID = startsReply ? Self.newID() : nil
        let commitAttempted = Mutex(false)
        do {
            let duplicates = try await write { db -> [String] in
                let ordinal = try rows(db)
                let duplicates = try AskStore.insertBlobs(db, pending, createdAt: created)
                try AskStore.fillBlobText(db, refs: version.attachments, drafts: drafts)
                try AskStore.insertVersion(db, version, ordinal: ordinal, selected: selected)
                try AskStore.insertLinks(db, versionID: version.id, refs: version.attachments)
                try AskInputSpans.insert(db, versionID: version.id, version.origins)
                if let replyID {
                    try db.execute(
                        sql: "INSERT INTO ask_reply (id, version_id, state, started_at) VALUES (?, ?, 'waiting', ?)",
                        arguments: [replyID, version.id, created])
                }
                // GRDB attempts COMMIT after this closure returns. Its outcome can be uncertain on an I/O error.
                if !pending.isEmpty { commitAttempted.withLock { $0 = true } }
                return duplicates
            }
            try? removePurgedAskAttachments(duplicates, parent: lease)
        } catch {
            if commitAttempted.withLock({ $0 }) {
                askDeleteCleanupPending = true
            } else {
                try? removePurgedAskAttachments(pending.map(\.relativePath), parent: lease)
            }
            throw error
        }
    }

    /// One encrypted file per hash the refs name that no stored content has yet. A hash with no draft throws.
    private func writeNewBlobs(refs: [AskAttachmentRef], drafts: [AskDraftAttachment]) async throws
        -> ([AskStore.PendingBlob], FileHandle?)
    {
        var hashes: [String] = []
        for ref in refs where !hashes.contains(ref.blobHash) { hashes.append(ref.blobHash) }
        if hashes.isEmpty { return ([], nil) }
        guard let audioKey else { throw StoreError.notOpen }
        let wanted = hashes
        let marks = Array(repeating: "?", count: wanted.count).joined(separator: ",")
        let stored = try await read { db in
            try String.fetchSet(
                db,
                sql: "SELECT hash FROM ask_blob WHERE hash IN (\(marks))",
                arguments: StatementArguments(wanted))
        }
        let newDrafts = try hashes.filter { !stored.contains($0) }.map { hash in
            guard let draft = drafts.first(where: { $0.hash == hash }) else { throw StoreError.invalidAttachment }
            return draft
        }
        if newDrafts.isEmpty { return ([], nil) }
        let lease = try await attachmentPublicationLease()
        var pending: [AskStore.PendingBlob] = []
        do {
            try AskAttachmentCleanup.writeBatch(
                parent: lease, completeProtection: Self.canApplyClassAOnDirectory,
                beforeSync: beforeAskAttachmentDirectorySync
            ) { directory in
                for draft in newDrafts {
                    let fileID = UUID()
                    let name = fileID.uuidString.lowercased()
                    let relative = AskStore.relativePath(fileID: name)
                    var keyData = try randomBytes(32)
                    defer { keyData.resetBytes(in: 0..<keyData.count) }
                    let source: AttachmentFile.Source =
                        switch draft.content {
                        case .data(let data): .data(data)
                        case .file(let url): .file(url, expectedCount: draft.byteCount)
                        }
                    let wrapped = try wrap(fileKey: keyData, audioKey: audioKey)
                    let written = try AttachmentFile.write(
                        from: source, name: "\(name).haloatt", in: directory, fileID: fileID,
                        fileKey: SymmetricKey(data: keyData), completeProtection: Self.canApplyClassA)
                    pending.append(.init(draft: draft, fileID: name, wrappedKey: wrapped, relativePath: relative))
                    guard written.count == draft.byteCount, written.hash == draft.hash else {
                        throw StoreError.invalidAttachment
                    }
                }
            }
        } catch {
            try? removePurgedAskAttachments(pending.map(\.relativePath), parent: lease)
            AskAttachmentCleanup.release(lease)
            throw error
        }
        return (pending, lease)
    }

    /// A store that holds the writer lease (`flock(LOCK_EX)` on the root, kept for the store's lifetime) is the
    /// library's only writer, and `exclusive` already orders its sends and sweeps. BSD locks on two open file
    /// descriptions conflict within one process too, so the shared and exclusive attachment locks would wait on, or be
    /// refused by, this store's own lease. Such a store publishes and sweeps through a plain root handle instead.
    func attachmentPublicationLease() async throws -> FileHandle {
        if holdsWriterLease { return try AskAttachmentCleanup.openRoot(at: root) }
        return try await AskAttachmentCleanup.publicationLease(at: root)
    }

    func attachmentSweepLease() throws -> FileHandle? {
        if holdsWriterLease { return try AskAttachmentCleanup.openRoot(at: root) }
        return try AskAttachmentCleanup.sweepLease(at: root)
    }

    /// Detach only Ask-owned files in the real directory. Purge callers commit row deletions and truncate the WAL first.
    func removePurgedAskAttachments(_ paths: [String], parent: FileHandle? = nil) throws {
        guard !paths.isEmpty else { return }
        let prefix = AskStore.directoryName + "/"
        let parent = try parent ?? AskAttachmentCleanup.openRoot(at: root)
        _ = try AskAttachmentCleanup.withDirectory(parent: parent) { directory in
            for path in paths {
                guard path.hasPrefix(prefix) else { throw StoreError.invalidPath }
                try AskAttachmentCleanup.remove(String(path.dropFirst(prefix.count)), in: directory)
            }
        }
    }

    /// Capture rowless Ask files before the checkpoint so a later purge cannot turn a live file into a candidate.
    func sweepAttachments() async throws {
        askDeleteCleanupPending = true
        guard let lease = try attachmentSweepLease() else { return }
        defer { AskAttachmentCleanup.release(lease) }
        let known = try await read { db in try String.fetchSet(db, sql: "SELECT file_id FROM ask_blob") }
        let candidates =
            try AskAttachmentCleanup.withDirectory(parent: lease) { directory in
                try AskAttachmentCleanup.candidates(in: directory, keeping: known)
            } ?? []
        if !candidates.isEmpty {
            try await requireFullTruncate()
            let swept =
                try AskAttachmentCleanup.withDirectory(parent: lease) { directory in
                    try candidates.reduce(into: 0) { count, candidate in
                        if try AskAttachmentCleanup.remove(candidate.name, in: directory, matching: candidate) {
                            count += 1
                        }
                    }
                } ?? 0
            if swept > 0 { HaloLog.store.notice("\(AskLogLine.attachmentsSwept(swept), privacy: .public)") }
        }
        askDeleteCleanupPending = false
    }
}

/// Clears the cited words a chat copied from a note that is purged (D14 derived data). Dictations and meetings are
/// cleared by the `v6-ask` delete triggers, so every delete path is covered.
struct AskExcerptHandler: DerivedDataHandler {
    let kind = "ask"

    func apply(event: DerivedDataEvent, noteID: String, db: Database) throws {
        guard event == .purge else { return }
        try db.execute(
            sql: """
                UPDATE ask_source SET excerpt = NULL, title = NULL, excerpt_removed = 1
                WHERE kind = 'note' AND item_id = ?
                """,
            arguments: [noteID])
    }
}

/// The chat change sets (D14): object kind `ask_conversation`, fields `title` and `trashed_at`.
enum AskJournal {
    static let objectKind = "ask_conversation"

    static func record(
        _ db: Database, chatID: String, key: String, field: String, before: String?, after: String?,
        createdAt: String
    ) throws -> String {
        try ChangeJournal.insertSet(
            db, refs: "[{\"kind\":\"\(objectKind)\",\"id\":\"\(chatID)\"}]", author: .owner, turnID: nil,
            messageKey: key, createdAt: createdAt,
            fields: [
                ChangeJournal.Field(
                    kind: objectKind, objectID: chatID, name: field, beforeValue: before, afterValue: after)
            ])
    }
}

/// Ask's statements, run inside a caller's transaction.
enum AskStore {
    static func requireMeetingInputs(_ replyID: String, _ db: Database) throws {
        if try Bool.fetchOne(
            db, sql: "SELECT meeting_inputs_erased FROM ask_reply WHERE id = ?",
            arguments: [replyID]) == true
        {
            throw AskMeetingInputError.erased
        }
    }

    static func copyMeetingInputs(_ db: Database, from original: String, to copy: String) throws {
        try db.execute(
            sql: """
                INSERT OR IGNORE INTO ask_reply_meeting_input
                SELECT ?, meeting_id, generation FROM ask_reply_meeting_input WHERE reply_id = ?
                """, arguments: [copy, original])
    }

    /// A reply that had another as its history read the same memories.
    static func copyMemories(_ db: Database, from original: String, to copy: String) throws {
        try db.execute(
            sql: "INSERT OR IGNORE INTO ask_reply_memory SELECT ?, version_id FROM ask_reply_memory WHERE reply_id = ?",
            arguments: [copy, original])
    }

    static let directoryName = "Attachments"

    static func blob(_ row: Row) -> AskBlob {
        let stamp: String = row["created_at"]
        return AskBlob(
            hash: row["hash"], kind: row["kind"], uti: row["uti"], byteCount: row["byte_count"],
            extractedText: row["extracted_text"], pageCount: row["page_count"], lineCount: row["line_count"],
            thumbnail: row["thumbnail"], createdAt: StoreTime.date(from: stamp) ?? .distantPast)
    }

    struct PendingBlob: Sendable {
        let draft: AskDraftAttachment
        let fileID: String
        let wrappedKey: Data
        let relativePath: String
    }

    static func relativePath(fileID: String) -> String { "\(directoryName)/\(fileID).haloatt" }

    static func activeConversation(_ db: Database, id: String) throws -> Bool {
        try Bool.fetchOne(
            db, sql: "SELECT EXISTS (SELECT 1 FROM ask_conversation WHERE id = ? AND trashed_at IS NULL)",
            arguments: [id]) ?? false
    }

    static func conversationID(_ db: Database, versionID: String) throws -> String? {
        try String.fetchOne(
            db,
            sql: """
                SELECT ask_turn.conversation_id FROM ask_version JOIN ask_turn ON ask_turn.id = ask_version.turn_id
                WHERE ask_version.id = ?
                """,
            arguments: [versionID])
    }

    static func touch(_ db: Database, conversationID: String, at time: Date) throws {
        try db.execute(
            sql: "UPDATE ask_conversation SET updated_at = max(updated_at, ?) WHERE id = ?",
            arguments: [StoreTime.string(from: time), conversationID])
    }

    static func insertTurn(
        _ db: Database, id: String, conversationID: String, parentVersionID: String?, createdAt: Date
    ) throws {
        try db.execute(
            sql: "INSERT INTO ask_turn (id, conversation_id, parent_version_id, created_at) VALUES (?, ?, ?, ?)",
            arguments: [id, conversationID, parentVersionID, StoreTime.string(from: createdAt)])
    }

    static func insertVersion(_ db: Database, _ version: AskVersion, ordinal: Int, selected: Bool) throws {
        let lookIn = String(decoding: try JSONEncoder().encode(version.lookIn), as: UTF8.self)
        try db.execute(
            sql: """
                INSERT INTO ask_version (id, turn_id, ordinal, text, sent_at, look_in, selected)
                VALUES (?, ?, ?, ?, ?, ?, ?)
                """,
            arguments: [
                version.id, version.turnID, ordinal, version.text, StoreTime.string(from: version.sentAt), lookIn,
                selected ? 1 : 0,
            ])
    }

    static func insertLinks(_ db: Database, versionID: String, refs: [AskAttachmentRef]) throws {
        for (ordinal, ref) in refs.enumerated() {
            try db.execute(
                sql: """
                    INSERT INTO ask_version_attachment (version_id, ordinal, blob_hash, name, own_writing)
                    VALUES (?, ?, ?, ?, ?)
                    """,
                arguments: [versionID, ordinal, ref.blobHash, ref.name, ref.ownWriting ? 1 : 0])
        }
    }

    /// Inserts the blob rows; returns the files of content another write stored first, to remove after the commit.
    static func insertBlobs(_ db: Database, _ blobs: [PendingBlob], createdAt: String) throws -> [String] {
        var duplicates: [String] = []
        for blob in blobs {
            let draft = blob.draft
            try db.execute(
                sql: """
                    INSERT OR IGNORE INTO ask_blob (
                      hash, file_id, wrapped_file_key, kind, uti, byte_count, extracted_text, page_count,
                      line_count, thumbnail, created_at
                    ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """,
                arguments: [
                    draft.hash, blob.fileID, blob.wrappedKey, draft.kind, draft.uti, draft.byteCount,
                    draft.extractedText, draft.pageCount, draft.lineCount, draft.thumbnail, createdAt,
                ])
            if db.changesCount == 0 { duplicates.append(blob.relativePath) }
        }
        return duplicates
    }

    /// The same bytes can arrive first as a file Halo could not read (no extension, or failed text recognition) and
    /// later as a readable card. Content stored without text takes the readable draft's.
    static func fillBlobText(_ db: Database, refs: [AskAttachmentRef], drafts: [AskDraftAttachment]) throws {
        let hashes = Set(refs.map(\.blobHash))
        for draft in drafts where hashes.contains(draft.hash) && draft.extractedText?.isEmpty == false {
            try db.execute(
                sql: """
                    UPDATE ask_blob SET kind = ?, uti = ?, extracted_text = ?, page_count = ?, line_count = ?,
                      thumbnail = COALESCE(?, thumbnail)
                    WHERE hash = ? AND COALESCE(extracted_text, '') = ''
                    """,
                arguments: [
                    draft.kind, draft.uti, draft.extractedText, draft.pageCount, draft.lineCount, draft.thumbnail,
                    draft.hash,
                ])
        }
    }

    static func checkedSource(_ db: Database, _ source: AskSourceRecord) throws -> AskSourceRecord {
        if let token = source.indexedCitation {
            if !source.excerptRemoved, let passage = try token.resolve(in: db),
                passage.sourceID == source.itemID, passage.kind.rawValue == source.kind, passage.text == source.excerpt
            {
                return source
            }
            return AskSourceRecord(
                number: source.number, kind: source.kind, itemID: source.itemID, excerptRemoved: true)
        }
        let query: String
        let expected: Int
        switch source.kind {
        case "dictation": (query, expected) = ("SELECT 1 FROM dictation WHERE id = ?", 1)
        case "note": (query, expected) = ("SELECT 1 FROM note WHERE id = ?", 1)
        case "meeting":
            (query, expected) = ("SELECT redaction_generation FROM meeting WHERE id = ?", source.meetingGeneration ?? 0)
        case "chat": (query, expected) = ("SELECT 1 FROM ask_conversation WHERE id = ?", 1)
        case "memory": (query, expected) = ("SELECT 1 FROM memory WHERE id = ?", 1)
        default: return source
        }
        // A purge or redaction may have run before this source had a row.
        if !source.excerptRemoved, try Int.fetchOne(db, sql: query, arguments: [source.itemID]) == expected {
            return source
        }
        return AskSourceRecord(number: source.number, kind: source.kind, itemID: source.itemID, excerptRemoved: true)
    }

    static func insertSource(_ db: Database, replyID: String, _ source: AskSourceRecord) throws {
        try db.execute(
            sql: """
                INSERT INTO ask_source (
                  reply_id, number, kind, item_id, span_start, span_end, excerpt, excerpt_removed, title, item_date,
                  meeting_generation
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """,
            arguments: [
                replyID, source.number, source.kind, source.itemID, source.spanStart, source.spanEnd, source.excerpt,
                source.excerptRemoved ? 1 : 0, source.title, source.itemDate.map(StoreTime.string(from:)),
                source.meetingGeneration,
            ])
    }

    static func source(_ row: Row) -> AskSourceRecord {
        let date: String? = row["item_date"]
        return AskSourceRecord(
            number: row["number"], kind: row["kind"], itemID: row["item_id"], spanStart: row["span_start"],
            spanEnd: row["span_end"], excerpt: row["excerpt"], excerptRemoved: (row["excerpt_removed"] as Int) == 1,
            title: row["title"], itemDate: date.flatMap(StoreTime.date(from:)),
            meetingGeneration: row["meeting_generation"])
    }

    /// Copies a reply and its sources with a new id. The branch has no run, so an active reply is copied as stopped.
    static func copyReply(_ db: Database, fromVersionID: String, toVersionID: String, branchedAt: String) throws {
        guard
            let replyID = try String.fetchOne(
                db, sql: "SELECT id FROM ask_reply WHERE version_id = ?", arguments: [fromVersionID])
        else { return }
        let copyID = LocalStore.newID()
        try db.execute(
            sql: """
                INSERT INTO ask_reply (
                  id, version_id, text, state, started_at, finished_at, model_id, duration_ms, evidence_kinds,
                  evidence_passages, evidence_items, evidence_dates, failure, meeting_inputs_erased, erased_for, taint)
                SELECT ?, ?, text,
                  CASE WHEN state IN ('waiting', 'writing') THEN 'stopped' ELSE state END,
                  started_at, CASE WHEN state IN ('waiting', 'writing') THEN ? ELSE finished_at END,
                  model_id, duration_ms, evidence_kinds, evidence_passages, evidence_items, evidence_dates,
                  CASE WHEN state IN ('waiting', 'writing') THEN NULL ELSE failure END,
                  meeting_inputs_erased, erased_for, taint
                FROM ask_reply WHERE id = ?
                """,
            arguments: [copyID, toVersionID, branchedAt, replyID])
        try db.execute(
            sql: """
                INSERT INTO ask_source (
                  reply_id, number, kind, item_id, span_start, span_end, excerpt, excerpt_removed, title, item_date,
                  meeting_generation)
                SELECT ?, number, kind, item_id, span_start, span_end, excerpt, excerpt_removed, title, item_date,
                  meeting_generation
                FROM ask_source WHERE reply_id = ?
                """,
            arguments: [copyID, replyID])
        try copyMeetingInputs(db, from: replyID, to: copyID)
        try copyMemories(db, from: replyID, to: copyID)
        try AskRetrievalBindings.copyInputs(db, from: replyID, to: copyID)
        try AskRetrievalBindings.copyCitations(db, from: replyID, to: copyID)
        try AskSteps.copy(db, from: replyID, to: copyID)
    }

    /// Deletes the chats (turns, versions, replies, sources and links cascade), then the content no link references
    /// any more (rule 4). Returns those files' relative paths: the caller unlinks them after the commit and a full
    /// WAL truncate, because the wrapped keys must be gone from the database first.
    /// Memory follows the chats as an erase, except one outside Trash that reached the end of its keeping time
    /// (`expiring`).
    static func purge(
        _ db: Database, conversationIDs: [String], requiringTrash: Bool = false, expiring: Bool = false
    ) throws -> [String] {
        let kept = try expiring ? conversationIDs.filter { try activeConversation(db, id: $0) } : []
        if !kept.isEmpty { try MemorySources.willRemove(db, .chats(conversationIDs), expiring: true) }
        let erased = conversationIDs.filter { !kept.contains($0) }
        if !erased.isEmpty { try MemorySources.willRemove(db, .chats(erased)) }
        let delete =
            requiringTrash
            ? "DELETE FROM ask_conversation WHERE id = ? AND trashed_at IS NOT NULL"
            : "DELETE FROM ask_conversation WHERE id = ?"
        for id in conversationIDs {
            // Turns and versions form one chain of cascades, and SQLite stops a delete at 1,000 nested ones (about
            // 500 turns). Unlinked turns are all deleted from the chat's own cascade instead.
            try db.execute(
                sql: "UPDATE ask_turn SET parent_version_id = NULL WHERE conversation_id = ?", arguments: [id])
            try db.execute(sql: delete, arguments: [id])
            guard db.changesCount == 1 else { throw StoreError.invalidChat }
            // Other chats can cite the owner's words in this chat. Keep the citation, not its copied content.
            try db.execute(
                sql: """
                    UPDATE ask_source
                    SET excerpt = NULL, title = NULL, span_start = NULL, span_end = NULL, item_date = NULL,
                        excerpt_removed = 1
                    WHERE kind = 'chat' AND item_id = ?
                    """, arguments: [id])
        }
        return try deleteUnusedFiles(db)
    }

    /// Deletes the content that no message links any more. Returns its files as `purge` does.
    static func deleteUnusedFiles(_ db: Database) throws -> [String] {
        let orphans = try String.fetchAll(
            db,
            sql: """
                SELECT file_id FROM ask_blob
                WHERE NOT EXISTS (SELECT 1 FROM ask_version_attachment WHERE blob_hash = ask_blob.hash)
                """)
        try db.execute(
            sql: """
                DELETE FROM ask_blob
                WHERE NOT EXISTS (SELECT 1 FROM ask_version_attachment WHERE blob_hash = ask_blob.hash)
                """)
        return orphans.map(relativePath(fileID:))
    }

    static let rowSelect = """
        SELECT id, title, created_at, updated_at, trashed_at, last_model_id,
          (SELECT ask_reply.state FROM ask_reply
            JOIN ask_version ON ask_version.id = ask_reply.version_id
            JOIN ask_turn ON ask_turn.id = ask_version.turn_id
            WHERE ask_turn.conversation_id = ask_conversation.id
            ORDER BY ask_reply.started_at DESC, ask_reply.rowid DESC LIMIT 1) AS latest_state
        FROM ask_conversation
        """

    /// One `rowSelect` row. `latestState` is the chat's most recently started reply's state.
    static func row(_ row: Row) throws -> AskConversationRow {
        let created: String = row["created_at"]
        let updated: String = row["updated_at"]
        let trashed: String? = row["trashed_at"]
        let state: String? = row["latest_state"]
        guard let createdAt = StoreTime.date(from: created), let updatedAt = StoreTime.date(from: updated) else {
            throw StoreError.invalidChat
        }
        return AskConversationRow(
            id: row["id"], title: row["title"], createdAt: createdAt, updatedAt: updatedAt,
            trashedAt: trashed.flatMap(StoreTime.date(from:)), lastModelID: row["last_model_id"],
            latestState: state.flatMap(AskReplyState.init(rawValue:)))
    }

    /// The chat as the pure tree, or nil when no chat has the id.
    static func thread(_ db: Database, id: String) throws -> AskThread? {
        guard
            let chat = try Row.fetchOne(
                db, sql: "SELECT title, created_at FROM ask_conversation WHERE id = ?", arguments: [id])
        else { return nil }
        let created: String = chat["created_at"]
        guard let createdAt = StoreTime.date(from: created) else { throw StoreError.invalidChat }
        var links: [String: [AskAttachmentRef]] = [:]
        for row in try Row.fetchAll(
            db,
            sql: """
                SELECT ask_version_attachment.version_id, blob_hash, name, own_writing
                FROM ask_version_attachment
                JOIN ask_version ON ask_version.id = ask_version_attachment.version_id
                JOIN ask_turn ON ask_turn.id = ask_version.turn_id
                WHERE ask_turn.conversation_id = ?
                ORDER BY ask_version_attachment.version_id, ask_version_attachment.ordinal
                """,
            arguments: [id])
        {
            let own: Int = row["own_writing"]
            links[row["version_id"], default: []].append(
                AskAttachmentRef(blobHash: row["blob_hash"], name: row["name"], ownWriting: own == 1))
        }
        let origins = try AskInputSpans.load(db, conversationID: id)
        var versions: [String: [AskVersion]] = [:]
        var selected: [String: String] = [:]
        let decoder = JSONDecoder()
        for row in try Row.fetchAll(
            db,
            sql: """
                SELECT ask_version.id, ask_version.turn_id, ordinal, ask_version.text, sent_at, look_in, selected,
                  ask_reply.id AS reply_id, ask_reply.text AS reply_text, state, started_at, finished_at, model_id
                FROM ask_version
                JOIN ask_turn ON ask_turn.id = ask_version.turn_id
                LEFT JOIN ask_reply ON ask_reply.version_id = ask_version.id
                WHERE ask_turn.conversation_id = ?
                ORDER BY ask_version.turn_id, ordinal
                """,
            arguments: [id])
        {
            let versionID: String = row["id"]
            let turnID: String = row["turn_id"]
            let sent: String = row["sent_at"]
            let lookIn: String = row["look_in"]
            guard let sentAt = StoreTime.date(from: sent),
                let scope = try? decoder.decode(AskScope.self, from: Data(lookIn.utf8))
            else { throw StoreError.invalidChat }
            var reply: AskReply?
            let replyID: String? = row["reply_id"]
            if let replyID {
                let state: String = row["state"]
                let started: String = row["started_at"]
                let finished: String? = row["finished_at"]
                guard let replyState = AskReplyState(rawValue: state), let startedAt = StoreTime.date(from: started)
                else { throw StoreError.invalidChat }
                reply = AskReply(
                    id: replyID, text: row["reply_text"], state: replyState, startedAt: startedAt,
                    finishedAt: finished.flatMap(StoreTime.date(from:)), modelID: row["model_id"])
            }
            versions[turnID, default: []].append(
                AskVersion(
                    id: versionID, turnID: turnID, ordinal: row["ordinal"], text: row["text"],
                    origins: origins[versionID] ?? [], sentAt: sentAt, lookIn: scope,
                    attachments: links[versionID] ?? [], reply: reply))
            let isSelected: Int = row["selected"]
            if isSelected == 1 { selected[turnID] = versionID }
        }
        var turns: [AskTurn] = []
        for row in try Row.fetchAll(
            db,
            sql: """
                SELECT id, parent_version_id, created_at FROM ask_turn
                WHERE conversation_id = ? ORDER BY created_at, rowid
                """,
            arguments: [id])
        {
            let turnID: String = row["id"]
            let stamp: String = row["created_at"]
            guard let own = versions[turnID], let first = own.first, let createdAt = StoreTime.date(from: stamp)
            else { throw StoreError.invalidChat }
            turns.append(
                AskTurn(
                    id: turnID, parentVersionID: row["parent_version_id"], createdAt: createdAt, versions: own,
                    selectedVersionID: selected[turnID] ?? first.id))
        }
        return AskThread(id: id, title: chat["title"], createdAt: createdAt, turns: turns)
    }

    static func details(_ db: Database, conversationID: String) throws -> [String: AskReplyDetails] {
        var sources: [String: [AskSourceRecord]] = [:]
        for row in try Row.fetchAll(
            db,
            sql: """
                SELECT ask_source.*, b.number AS retrieval_number FROM ask_source
                LEFT JOIN ask_retrieval_citation b ON b.reply_id = ask_source.reply_id AND b.number = ask_source.number
                JOIN ask_reply ON ask_reply.id = ask_source.reply_id
                JOIN ask_version ON ask_version.id = ask_reply.version_id
                JOIN ask_turn ON ask_turn.id = ask_version.turn_id
                WHERE ask_turn.conversation_id = ?
                ORDER BY ask_source.reply_id, ask_source.number
                """,
            arguments: [conversationID])
        {
            let replyID: String = row["reply_id"]
            var source = Self.source(row)
            if let number: Int = row["retrieval_number"] {
                source =
                    try AskRetrievalBindings.citation(db, replyID: replyID, number: number)?.source
                    ?? AskSourceRecord(
                        number: source.number, kind: source.kind, itemID: source.itemID, excerptRemoved: true)
            }
            sources[replyID, default: []].append(source)
        }
        var details: [String: AskReplyDetails] = [:]
        let steps = try AskSteps.records(
            db,
            replyIDs: String.fetchAll(
                db,
                sql: """
                    SELECT ask_step.reply_id FROM ask_step
                    JOIN ask_reply ON ask_reply.id = ask_step.reply_id
                    JOIN ask_version ON ask_version.id = ask_reply.version_id
                    JOIN ask_turn ON ask_turn.id = ask_version.turn_id
                    WHERE ask_turn.conversation_id = ? GROUP BY ask_step.reply_id
                    """, arguments: [conversationID]))
        for row in try Row.fetchAll(
            db,
            sql: """
                SELECT ask_reply.id, ask_reply.version_id, duration_ms, failure, evidence_kinds, evidence_passages,
                  evidence_items, evidence_dates, erased_for IS NOT NULL AS is_forgotten, taint, (
                    SELECT count(DISTINCT memory_id) FROM ask_reply_memory JOIN memory ON memory.id = ask_reply_memory.version_id
                    WHERE reply_id = ask_reply.id AND kind = 'preference') AS preferences
                FROM ask_reply
                JOIN ask_version ON ask_version.id = ask_reply.version_id
                JOIN ask_turn ON ask_turn.id = ask_version.turn_id
                WHERE ask_turn.conversation_id = ?
                """,
            arguments: [conversationID])
        {
            let replyID: String = row["id"]
            let versionID: String = row["version_id"]
            let kinds: String? = row["evidence_kinds"]
            let passages: Int? = row["evidence_passages"]
            let items: Int? = row["evidence_items"]
            let evidence = kinds.map { text in
                AskEvidenceRecord(
                    kinds: text.split(separator: ",").map(String.init), passages: passages ?? 0, items: items ?? 0,
                    dates: (row["evidence_dates"] as String?).flatMap(AskSearchedDates.init(stored:)))
            }
            let storedFailure: String? = row["failure"]
            let memoryRefusal = AskMemoryRefusal(storedFailure: storedFailure)
            details[versionID] = AskReplyDetails(
                replyID: replyID, versionID: versionID, durationMilliseconds: row["duration_ms"],
                failure: memoryRefusal == nil ? storedFailure : AskLogLine.FailureReason.notEnoughMemory.rawValue,
                memoryRefusal: memoryRefusal, evidence: evidence, sources: sources[replyID] ?? [],
                preferences: row["preferences"], isForgotten: row["is_forgotten"], steps: steps[replyID] ?? [],
                changes: try (steps[replyID] ?? []).filter { $0.state != .read }.map { try AskSteps.change(db, $0) },
                taint: (row["taint"] as String?).flatMap(TaintLabel.init(rawValue:)))
        }
        return details
    }
}

/// The Ask observations a store started, kept until their streams end so closing the store can stop them first.
final class StoreObservations: Sendable {
    private struct Live: Sendable {
        let cancellable: AnyDatabaseCancellable
        let end: @Sendable () -> Void
    }

    private struct State {
        var nextID = 0
        var live: [Int: Live] = [:]
        var startedSinceStop = false
    }

    private let state = Mutex(State())

    /// Keeps a started observation. `end` finishes its stream.
    func insert(_ cancellable: AnyDatabaseCancellable, end: @escaping @Sendable () -> Void) -> Int {
        state.withLock { state in
            state.nextID += 1
            state.live[state.nextID] = Live(cancellable: cancellable, end: end)
            state.startedSinceStop = true
            return state.nextID
        }
    }

    /// Cancels the observation of a stream that ended.
    func remove(_ id: Int) {
        state.withLock { $0.live.removeValue(forKey: id) }?.cancellable.cancel()
    }

    /// Cancels every kept observation and ends its stream. Returns whether any observation started since the last
    /// call, ended or not, because an ended one can still have its first reader request queued.
    func stopAll() -> Bool {
        let (live, started) = state.withLock { state in
            defer {
                state.live = [:]
                state.startedSinceStop = false
            }
            return (Array(state.live.values), state.startedSinceStop)
        }
        for observation in live {
            observation.cancellable.cancel()
            observation.end()
        }
        return started
    }
}
