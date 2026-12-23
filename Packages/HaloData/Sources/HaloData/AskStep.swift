import Foundation
import GRDB
import HaloCore
import os

/// Where one tool call of an answer stands (add-agent-tools D8).
public enum AskStepState: String, Sendable, Equatable {
    /// A read tool ran. Show Work lists it.
    case read
    /// A card waits for the owner, with its arguments.
    case proposed
    /// A write is under way. The reply's lineage triggers do not end the reply meanwhile.
    case running
    /// The change is in the library, in the change sets of this step's turn.
    case applied
    case declined
    case failed
}

/// One row of `ask_step` with the undo state of its change sets.
public struct AskStepRecord: Equatable, Sendable, Identifiable {
    public let id: String
    public let replyID: String
    public let ordinal: Int
    /// The change sets' `turn_id`. A branched chat's copy keeps the original's, so one Undo serves both cards.
    public let turnID: String
    public let tool: String
    /// A connected tool's server. Nil for Halo's own tools.
    public let serverID: String?
    public let state: AskStepState
    public let itemKind: String?
    public let itemID: String?
    public let itemCount: Int
    /// The frozen call of a waiting card. Nil otherwise.
    public let arguments: String?
    public let createdAt: Date
    /// `available` while any of its change sets can be undone, `undone` once none can and one was undone. Nil when the
    /// step wrote nothing.
    public let undoState: UndoState?

    /// For the App's tests and fixtures; the store reads steps itself.
    public init(
        id: String, replyID: String, ordinal: Int, turnID: String, tool: String, serverID: String?,
        state: AskStepState, itemKind: String?, itemID: String?, itemCount: Int, arguments: String?, createdAt: Date,
        undoState: UndoState?
    ) {
        self.id = id
        self.replyID = replyID
        self.ordinal = ordinal
        self.turnID = turnID
        self.tool = tool
        self.serverID = serverID
        self.state = state
        self.itemKind = itemKind
        self.itemID = itemID
        self.itemCount = itemCount
        self.arguments = arguments
        self.createdAt = createdAt
        self.undoState = undoState
    }
}

/// One store call of one tool, marked as Halo's (add-agent-tools D7). The store reads it from the task-local value
/// that `LocalStore.recordingStep` sets, and only until that call returns.
public final class AskStepWrite: Sendable {
    public let id: String
    public let replyID: String
    public let tool: String
    /// `owner` only for people and memory, which show a change only when the owner made it (D7).
    public let author: ChangeAuthor
    private let closed = OSAllocatedUnfairLock(initialState: false)

    public init(
        id: String = UUID().uuidString.lowercased(), replyID: String, tool: String, author: ChangeAuthor = .agent
    ) {
        self.id = id
        self.replyID = replyID
        self.tool = tool
        self.author = author
    }

    var isClosed: Bool { closed.withLock { $0 } }

    fileprivate func close() { closed.withLock { $0 = true } }
}

extension LocalStore {
    /// Set only around one store call of one tool. `write` then marks the change sets that its transaction adds and
    /// applies the step in the same transaction. A task started inside inherits it, so the step closes when the call
    /// returns and a later write is not marked.
    @TaskLocal static var stepWrite: AskStepWrite?

    /// Runs `operation` with `step` as the mark of every write it makes, then closes the step for good. Call
    /// `beginStep` first: a write throws unless the step is `running` or `applied` and its reply is not erased.
    @discardableResult
    public nonisolated(nonsending) static func recordingStep<T>(
        _ step: AskStepWrite, _ operation: nonisolated(nonsending) () async throws -> T
    ) async throws -> T {
        guard !step.isClosed else { throw StoreError.invalidChat }
        defer { step.close() }
        return try await Self.$stepWrite.withValue(step, operation: operation)
    }

    /// Writes the step as `running` in a transaction of its own, before any editor is saved: from then on an edit of
    /// what the reply read does not end it. A `proposed` step turns `running` only once, so a second Do It throws
    /// `conflict`. Throws `invalidChat` when the reply is gone or erased.
    public func beginStep(
        _ step: AskStepWrite, itemKind: String? = nil, itemID: String? = nil, itemCount: Int = 1, at time: Date
    ) async throws {
        let stamp = StoreTime.string(from: time)
        try await exclusive {
            try await self.write { db in
                try AskSteps.requireLiveReply(db, step.replyID)
                if let state = try String.fetchOne(
                    db, sql: "SELECT state FROM ask_step WHERE id = ? AND reply_id = ?",
                    arguments: [step.id, step.replyID])
                {
                    guard state == AskStepState.proposed.rawValue else { throw StoreError.conflict }
                    try db.execute(
                        sql: "UPDATE ask_step SET state = 'running' WHERE id = ? AND state = 'proposed'",
                        arguments: [step.id])
                    guard db.changesCount == 1 else { throw StoreError.conflict }
                    return
                }
                try AskSteps.insert(
                    db, step, state: .running, itemKind: itemKind, itemID: itemID, itemCount: itemCount,
                    arguments: nil, serverID: nil, createdAt: stamp)
            }
        }
    }

    /// Ends a step after its writes: a `running` step that wrote nothing goes back to `proposed` when it still holds
    /// arguments, and is removed otherwise. Returns the state it ends in, nil when it was removed or never existed.
    @discardableResult
    public func endStep(id: String) async throws -> AskStepState? {
        try await exclusive {
            try await self.write { db in try AskSteps.settle(db, where: "id = ?", [id]) }
        }
    }

    /// A step that changes nothing: a read for Show Work, a waiting card, a refused or failed call. Only `proposed`
    /// keeps `arguments`. Throws `invalidChat` when the reply is gone or erased.
    public func saveStep(
        _ step: AskStepWrite, state: AskStepState, itemKind: String? = nil, itemID: String? = nil,
        itemCount: Int = 1, arguments: String? = nil, serverID: String? = nil, at time: Date
    ) async throws {
        guard [.read, .proposed, .declined, .failed].contains(state), state == .proposed || arguments == nil
        else { throw StoreError.invalidChat }
        let stamp = StoreTime.string(from: time)
        try await exclusive {
            try await self.write { db in
                try AskSteps.requireLiveReply(db, step.replyID)
                try AskSteps.insert(
                    db, step, state: state, itemKind: itemKind, itemID: itemID, itemCount: itemCount,
                    arguments: arguments, serverID: serverID, createdAt: stamp)
            }
        }
    }

    /// The steps of one reply, in order.
    public func steps(replyID: String) async throws -> [AskStepRecord] {
        try await exclusive {
            try await self.read { db in try AskSteps.records(db, replyIDs: [replyID])[replyID] ?? [] }
        }
    }

    /// The change cards of one reply (add-agent-tools D14): each step that is not a read, with its note as it is now
    /// and the text before and after the step's own change sets. A purged note or version gives nil, never an error.
    public func askChanges(replyID: String) async throws -> [AskChangeRecord] {
        try await exclusive {
            try await self.read { db in
                try (AskSteps.records(db, replyIDs: [replyID])[replyID] ?? []).filter { $0.state != .read }.map {
                    step in
                    try AskSteps.change(db, step)
                }
            }
        }
    }
}

/// A step of an answer as its change card shows it.
public struct AskChangeRecord: Equatable, Sendable, Identifiable {
    public let step: AskStepRecord
    /// The note's title now, or nil when it is gone for good.
    public let title: String?
    public let folder: String?
    public let isTrashed: Bool
    /// The text before the step's first change and after its last. Nil when the step wrote no text or the version is
    /// gone. A waiting card has the text it would replace and the text it would write.
    public let before: String?
    public let after: String?
    /// The owner changed the note after the step: an Undo keeps their edits.
    public let editedSince: Bool
    /// Forget kept a version of the step out of Ask (`note_version.kept_from_ask`): `before` and `after` are nil, and
    /// the card says the change was forgotten instead of showing its words (add-agent-tools D14).
    public let forgotten: Bool
    /// The names of what the change touches, and what it does to them.
    public let details: AskChangeDetails

    public var id: String { step.id }

    /// For the App's tests and fixtures; the store builds cards itself.
    public init(
        step: AskStepRecord, title: String?, folder: String?, isTrashed: Bool, before: String?, after: String?,
        editedSince: Bool, forgotten: Bool = false, details: AskChangeDetails = .init()
    ) {
        self.step = step
        self.title = title
        self.folder = folder
        self.isTrashed = isTrashed
        self.before = before
        self.after = after
        self.editedSince = editedSince
        self.forgotten = forgotten
        self.details = details
    }
}

enum AskSteps {
    static func change(_ db: Database, _ step: AskStepRecord) throws -> AskChangeRecord {
        let details = try AskCards.details(db, step)
        guard step.itemKind == "note", let noteID = step.itemID else {
            let live = try step.itemKind.flatMap { kind in
                try step.itemID.flatMap { try AskCards.live(db, AgentItem(kind: kind, id: $0)) }
            }
            let waiting = waitingText(details)
            return AskChangeRecord(
                step: step, title: live?.name, folder: nil, isTrashed: live?.isTrashed ?? false,
                before: waiting?.before, after: waiting?.after, editedSince: false, details: details)
        }
        let note = try Row.fetchOne(
            db,
            sql: """
                SELECT note.title, note.trashed_at IS NOT NULL AS trashed, folder.name AS folder
                FROM note LEFT JOIN folder ON folder.id = note.folder_id WHERE note.id = ?
                """, arguments: [noteID])
        let fields = try Row.fetchAll(
            db,
            sql: """
                SELECT field.before_version_id, field.after_version_id, change_set.seq
                FROM change_field AS field JOIN change_set ON change_set.id = field.change_set_id
                WHERE change_set.turn_id = ? AND field.object_kind = 'note' AND field.object_id = ?
                  AND field.field_name = 'body'
                ORDER BY change_set.seq
                """, arguments: [step.turnID, noteID])
        if case .edit(_, let find, let replace)? = details.proposal?.change {
            return try waitingEdit(db, step, note: note, noteID: noteID, find: find, replace: replace, details: details)
        }
        // The lines of one note say nothing of a rename, a move or a change of several notes.
        let showsText =
            switch AgentToolName(rawValue: step.tool) {
            case .createNote, .addToNote, .editNote: true
            case .tagNotes: details.items.count == 1
            default: false
            }
        func body(_ version: String?) -> String? {
            version.flatMap { try? SectionManifest.body(db, versionID: $0) }
        }
        // A version Forget kept out of Ask is not Ask's to show again, in the card's Changes either.
        let versions = fields.flatMap { row -> [String?] in [row["before_version_id"], row["after_version_id"]] }
            .compactMap { $0 }
        let forgotten =
            try Bool.fetchOne(
                db,
                sql: """
                    SELECT EXISTS(SELECT 1 FROM note_version
                      WHERE id IN (SELECT value FROM json_each(?)) AND kept_from_ask = 1)
                    """, arguments: [try MemoryEraser.list(versions)]) ?? false
        let before: String?
        if let first = fields.first {
            let version: String? = first["before_version_id"]
            // A created note has no text before it.
            before = version == nil ? "" : body(version)
        } else {
            before = nil
        }
        let last = fields.last.map { $0["seq"] as Int } ?? Int.max
        let editedSince =
            try Bool.fetchOne(
                db,
                sql: """
                    SELECT EXISTS(
                      SELECT 1 FROM change_set JOIN change_field ON change_field.change_set_id = change_set.id
                      WHERE change_set.seq > ? AND change_set.author = 'owner' AND change_field.object_kind = 'note'
                        AND change_field.object_id = ? AND change_field.field_name IN ('body', 'title')
                        AND change_set.message_key != 'undone')
                    """, arguments: [last, noteID]) ?? false
        return AskChangeRecord(
            step: step, title: note.map { ($0["title"] as String?) ?? "" }, folder: note?["folder"],
            isTrashed: note?["trashed"] ?? false, before: forgotten || !showsText ? nil : before,
            after: forgotten || !showsText ? nil : body(fields.last?["after_version_id"]), editedSince: editedSince,
            forgotten: forgotten, details: details)
    }

    /// What Do It would write where the card's sentence has no room for it: the text of a snippet, and the new text of an
    /// action item beside the one it has now. Without it the owner would approve words they cannot see (D6).
    private static func waitingText(_ details: AskChangeDetails) -> (before: String, after: String)? {
        switch details.proposal?.change {
        case .snippet(_, let text)?: ("", text)
        case .actionItem(_, _, let fields)?: fields.text.map { (details.items.first?.name ?? "", $0) }
        default: nil
        }
    }

    /// A waiting edit shows its lines on the note as it is now. When the passage is not there once any more, or Forget
    /// kept the note's text out of Ask, there are none; Do It then finds the change.
    private static func waitingEdit(
        _ db: Database, _ step: AskStepRecord, note: Row?, noteID: String, find: String, replace: String,
        details: AskChangeDetails
    ) throws -> AskChangeRecord {
        let current = try Row.fetchOne(
            db,
            sql: """
                SELECT note.body, COALESCE(version.kept_from_ask, 0) AS kept
                FROM note LEFT JOIN note_version AS version ON version.id = note.current_version_id WHERE note.id = ?
                """, arguments: [noteID])
        let forgotten: Bool = current?["kept"] ?? false
        let before: String? = forgotten ? nil : current?["body"]
        let edited = before.flatMap { try? AgentNoteText.replacing(find, with: replace, in: $0).body }
        return AskChangeRecord(
            step: step, title: note.map { ($0["title"] as String?) ?? "" }, folder: note?["folder"],
            isTrashed: note?["trashed"] ?? false, before: edited == nil ? nil : before, after: edited,
            editedSince: false, forgotten: forgotten, details: details)
    }

    static let columns = """
        id, reply_id, ordinal, turn_id, tool, server_id, state, item_kind, item_id, item_count, arguments, created_at
        """

    /// What a marked write remembers between its two halves.
    struct Mark {
        let step: AskStepWrite
        let turnID: String
        let before: Int
        let prior: String
    }

    static func requireLiveReply(_ db: Database, _ replyID: String) throws {
        let live = try Bool.fetchOne(
            db,
            sql: """
                SELECT meeting_inputs_erased = 0 AND erased_for IS NULL FROM ask_reply WHERE id = ?
                """, arguments: [replyID])
        guard live == true else { throw StoreError.invalidChat }
    }

    static func insert(
        _ db: Database, _ step: AskStepWrite, state: AskStepState, itemKind: String?, itemID: String?,
        itemCount: Int, arguments: String?, serverID: String?, createdAt: String
    ) throws {
        guard itemCount >= 0 else { throw StoreError.invalidChat }
        // An id that another reply's step holds is a conflict, not a constraint failure.
        guard
            try Bool.fetchOne(db, sql: "SELECT EXISTS (SELECT 1 FROM ask_step WHERE id = ?)", arguments: [step.id])
                == false
        else { throw StoreError.conflict }
        try db.execute(
            sql: """
                INSERT INTO ask_step (\(columns))
                SELECT ?, ?, COALESCE(MAX(ordinal), 0) + 1, ?, ?, ?, ?, ?, ?, ?, ?, ?
                FROM ask_step WHERE reply_id = ?
                """,
            arguments: [
                step.id, step.replyID, step.id, step.tool, serverID, state.rawValue, itemKind, itemID, itemCount,
                arguments, createdAt, step.replyID,
            ])
    }

    /// The first half of a marked write, in its transaction: the reply must be live and the step `running` or
    /// `applied`; it is `running` while the write's own triggers run. Nil when no open step is set.
    static func open(_ db: Database, _ step: AskStepWrite?) throws -> Mark? {
        guard let step, !step.isClosed else { return nil }
        try requireLiveReply(db, step.replyID)
        guard
            let row = try Row.fetchOne(
                db, sql: "SELECT turn_id, state FROM ask_step WHERE id = ? AND reply_id = ?",
                arguments: [step.id, step.replyID])
        else { throw StoreError.invalidChat }
        let prior: String = row["state"]
        guard prior == AskStepState.running.rawValue || prior == AskStepState.applied.rawValue else {
            throw StoreError.conflict
        }
        try db.execute(sql: "UPDATE ask_step SET state = 'running' WHERE id = ?", arguments: [step.id])
        let before = try Int.fetchOne(db, sql: "SELECT COALESCE(MAX(seq), 0) FROM change_set") ?? 0
        return Mark(step: step, turnID: row["turn_id"], before: before, prior: prior)
    }

    /// The second half: marks the change sets the write added as the step's, and applies the step. A write that added
    /// none leaves the step as it was. A step that a trigger of the write declined makes the whole write fail, and so
    /// does a note's text or title that the write of Halo's step recorded as the owner's: it would keep first-party
    /// labels. A move and Trash write no text, and their writers know only the owner.
    /// The step's item comes only from sets of its own turn, and never from a property, whose id is a name of the
    /// owner's and not a row.
    ///
    /// What keeps other writes out is the one transaction: `open`, the write and `close` run inside one `write`, so
    /// every set after `mark.before` is this write's own; another task's write (the owner's typing) commits before or
    /// after it. The `turn_id` filter below only restates that, since the loop above marks every such set.
    static func close(_ db: Database, _ mark: Mark) throws {
        let sets = try Row.fetchAll(
            db, sql: "SELECT id, created_at, author FROM change_set WHERE seq > ? ORDER BY seq",
            arguments: [mark.before])
        guard !sets.isEmpty else {
            try db.execute(
                sql: "UPDATE ask_step SET state = ? WHERE id = ? AND state = 'running'",
                arguments: [mark.prior, mark.step.id])
            guard db.changesCount == 1 else { throw StoreError.conflict }
            return
        }
        if mark.step.author == .agent,
            try Bool.fetchOne(
                db,
                sql: """
                    SELECT EXISTS (
                      SELECT 1 FROM change_set JOIN change_field ON change_field.change_set_id = change_set.id
                      WHERE change_set.seq > ? AND change_set.author = 'owner' AND change_field.object_kind = 'note'
                        AND change_field.field_name IN ('body', 'title'))
                    """, arguments: [mark.before]) == true
        {
            throw StoreError.invalidJournal
        }
        for set in sets {
            let created: String = set["created_at"]
            let pin: String? = mark.step.author == .agent ? try ChangeJournal.pinUntil(created) : nil
            try db.execute(
                sql: """
                    UPDATE change_set SET turn_id = ?, author = ?, pin_until = COALESCE(?, pin_until) WHERE id = ?
                    """,
                arguments: [mark.turnID, mark.step.author.rawValue, pin, set["id"] as String])
        }
        try db.execute(
            sql: """
                UPDATE ask_step SET state = 'applied', arguments = NULL,
                  item_kind = COALESCE(item_kind, (
                    SELECT object_kind FROM change_field JOIN change_set ON change_set.id = change_field.change_set_id
                    WHERE change_set.seq > ?1 AND change_set.turn_id = ?3 AND object_kind != 'property'
                    ORDER BY object_kind = 'note' DESC, change_set.seq LIMIT 1)),
                  item_id = COALESCE(item_id, (
                    SELECT object_id FROM change_field JOIN change_set ON change_set.id = change_field.change_set_id
                    WHERE change_set.seq > ?1 AND change_set.turn_id = ?3 AND object_kind != 'property'
                    ORDER BY object_kind = 'note' DESC, change_set.seq LIMIT 1))
                WHERE id = ?2 AND state = 'running'
                """,
            arguments: [mark.before, mark.step.id, mark.turnID])
        guard db.changesCount == 1 else { throw StoreError.conflict }
    }

    /// Settles `running` steps that are not inside a write: with change sets they are `applied`, with arguments a
    /// waiting card again, else removed. Returns the state of the last one it saw.
    @discardableResult
    static func settle(_ db: Database, where condition: String, _ arguments: StatementArguments) throws
        -> AskStepState?
    {
        try db.execute(
            sql: """
                UPDATE ask_step SET state = 'applied', arguments = NULL WHERE \(condition) AND state = 'running'
                  AND EXISTS (SELECT 1 FROM change_set WHERE change_set.turn_id = ask_step.turn_id)
                """, arguments: arguments)
        try db.execute(
            sql: """
                UPDATE ask_step SET state = 'proposed'
                WHERE \(condition) AND state = 'running' AND arguments IS NOT NULL
                """,
            arguments: arguments)
        try db.execute(sql: "DELETE FROM ask_step WHERE \(condition) AND state = 'running'", arguments: arguments)
        return try String.fetchAll(db, sql: "SELECT state FROM ask_step WHERE \(condition)", arguments: arguments)
            .last.flatMap(AskStepState.init(rawValue:))
    }

    /// The steps of these replies by reply, in order, each with the undo state of its turn.
    static func records(_ db: Database, replyIDs: [String]) throws -> [String: [AskStepRecord]] {
        guard !replyIDs.isEmpty else { return [:] }
        let marks = Array(repeating: "?", count: replyIDs.count).joined(separator: ", ")
        var result: [String: [AskStepRecord]] = [:]
        for row in try Row.fetchAll(
            db,
            sql: """
                SELECT \(columns), (
                  SELECT group_concat(DISTINCT undo_state) FROM change_set WHERE change_set.turn_id = ask_step.turn_id
                ) AS undo_states
                FROM ask_step WHERE reply_id IN (\(marks)) ORDER BY reply_id, ordinal
                """, arguments: StatementArguments(replyIDs))
        {
            result[row["reply_id"], default: []].append(try record(row))
        }
        return result
    }

    static func record(_ row: Row) throws -> AskStepRecord {
        let stamp: String = row["created_at"]
        let rawState: String = row["state"]
        guard let state = AskStepState(rawValue: rawState), let createdAt = StoreTime.date(from: stamp) else {
            throw StoreError.invalidChat
        }
        let undoStates = Set(
            ((row["undo_states"] as String?) ?? "").split(separator: ",").compactMap {
                UndoState(rawValue: String($0))
            })
        let undo = [UndoState.available, .undone, .expired].first(where: undoStates.contains) ?? undoStates.first
        return AskStepRecord(
            id: row["id"], replyID: row["reply_id"], ordinal: row["ordinal"], turnID: row["turn_id"],
            tool: row["tool"], serverID: row["server_id"], state: state, itemKind: row["item_kind"],
            itemID: row["item_id"], itemCount: row["item_count"], arguments: row["arguments"], createdAt: createdAt,
            undoState: undo)
    }

    /// A branched chat's copy (D8): new ids, the same turn, a waiting card as `declined` without its words, never a
    /// `running` row.
    static func copy(_ db: Database, from original: String, to copy: String) throws {
        for row in try Row.fetchAll(
            db, sql: "SELECT id FROM ask_step WHERE reply_id = ? AND state <> 'running' ORDER BY ordinal",
            arguments: [original])
        {
            try db.execute(
                sql: """
                    INSERT INTO ask_step (\(columns))
                    SELECT ?, ?, ordinal, turn_id, tool, server_id,
                      CASE WHEN state = 'proposed' THEN 'declined' ELSE state END,
                      item_kind, item_id, item_count, NULL, created_at
                    FROM ask_step WHERE id = ?
                    """, arguments: [LocalStore.newID(), copy, row["id"] as String])
        }
    }
}
