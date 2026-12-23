import Foundation
import GRDB
import HaloCore

/// What a change card says beyond the text of one note (add-agent-tools D14): the names come live from the library and
/// from the step's change sets, so no word is stored twice.
public struct AskChangeDetails: Equatable, Sendable {
    /// One item that the card changes or changed. `name` is its current name, nil once it is gone for good.
    public struct Item: Equatable, Sendable {
        public var kind: String
        public var name: String?

        public init(kind: String, name: String?) {
            self.kind = kind
            self.name = name
        }
    }

    /// The call of a waiting card, nil once the owner answered it.
    public var proposal: AgentProposal?
    public var items: [Item] = []
    /// A rename: the name before, and the name after or wanted.
    public var renamedFrom: String?
    public var renamedTo: String?
    /// A move: the folder the notes went or would go to, empty once it is gone. Nil takes them out of their folders.
    public var folder: String?
    public var addedTags: [String] = []
    public var removedTags: [String] = []
    /// The fields of an action item that changed. An empty owner or day was cleared.
    public var action: AgentChange.ActionFields?
    /// A person or company: the name, another name, and where a person works.
    public var person: String?
    public var isCompany = false
    public var otherName: String?
    public var company: String?
    /// A dictionary word with what dictation heard, or a snippet's trigger.
    public var word: String?
    public var heardAs: String?
    public var snippet: String?

    public init() {}
}

extension LocalStore {
    /// The journal's last position. A waiting card keeps it, so a later change of its items closes the card (D6).
    public func journalPosition() async throws -> Int {
        try await exclusive {
            try await self.read { db in try Int.fetchOne(db, sql: "SELECT COALESCE(MAX(seq), 0) FROM change_set") ?? 0 }
        }
    }

    /// Whether an item of a waiting card is gone, in Trash, or changed since `position` by anything but the other
    /// changes of the same answer, which the card was made beside.
    public func askItemsChanged(_ items: [AgentItem], since position: Int, stepID: String) async throws -> Bool {
        try await exclusive {
            try await self.read { db in
                try items.contains { item in
                    guard let live = try AskCards.live(db, item), !live.isTrashed, let kind = AskCards.objectKind(item)
                    else { return true }
                    return try Bool.fetchOne(
                        db,
                        sql: """
                            SELECT EXISTS (
                              SELECT 1 FROM change_set JOIN change_field ON change_field.change_set_id = change_set.id
                              WHERE change_set.seq > ? AND change_field.object_kind = ? AND change_field.object_id = ?
                                AND (change_set.turn_id IS NULL OR change_set.turn_id NOT IN (
                                  SELECT turn_id FROM ask_step
                                  WHERE reply_id = (SELECT reply_id FROM ask_step WHERE id = ?))))
                            """,
                        arguments: [position, kind, live.rowID, stepID]) ?? true
                }
            }
        }
    }

    /// Closes a card for good and drops its call: Not Now on one that waits (`declined`), or a Do It that found its item
    /// changed (`failed`, from `running`). Throws `conflict` when the card is not there any more.
    public func closeCard(id: String, as state: AskStepState) async throws {
        guard state == .declined || state == .failed else { throw StoreError.invalidChat }
        let from = state == .declined ? AskStepState.proposed : .running
        try await exclusive {
            try await self.write { db in
                try db.execute(
                    sql: """
                        UPDATE ask_step SET state = ?, arguments = NULL
                        WHERE id = ? AND state = ? AND arguments IS NOT NULL
                        """, arguments: [state.rawValue, id, from.rawValue])
                guard db.changesCount == 1 else { throw StoreError.conflict }
            }
        }
    }

    /// One step, or nil when its chat is gone.
    public func askStep(id: String) async throws -> AskStepRecord? {
        try await exclusive {
            try await self.read { db in
                guard
                    let reply = try String.fetchOne(
                        db, sql: "SELECT reply_id FROM ask_step WHERE id = ?", arguments: [id])
                else { return nil }
                return try AskSteps.records(db, replyIDs: [reply])[reply]?.first { $0.id == id }
            }
        }
    }

    /// The chat of a reply, or nil once it is gone.
    public func askChatID(ofReply id: String) async throws -> String? {
        try await exclusive {
            try await self.read { db in
                try String.fetchOne(
                    db,
                    sql: """
                        SELECT ask_turn.conversation_id FROM ask_reply
                        JOIN ask_version ON ask_version.id = ask_reply.version_id
                        JOIN ask_turn ON ask_turn.id = ask_version.turn_id WHERE ask_reply.id = ?
                        """, arguments: [id])
            }
        }
    }

    /// Everything the step's change sets name, so an Undo holds each open note it touches and refreshes what shows it.
    public func askStepItems(id: String) async throws -> [AgentItem] {
        try await exclusive {
            try await self.read { db in
                guard
                    let turn = try String.fetchOne(
                        db, sql: "SELECT turn_id FROM ask_step WHERE id = ?", arguments: [id])
                else { return [] }
                return try AskCards.objects(db, turn: turn).map { AgentItem(kind: $0.kind, id: $0.id) }
            }
        }
    }

    /// The sources of a reply that still resolve (D8): a step of the reply may have moved one to Trash, or out of the
    /// chosen folder. The answer is saved without them, and their numbers stay as plain text.
    public func askSourcesStillFound(replyID: String, sources: [AskSourceRecord]) async throws -> [AskSourceRecord] {
        try await exclusive {
            try await self.read { db in
                let bound = try Int.fetchSet(
                    db, sql: "SELECT number FROM ask_retrieval_citation WHERE reply_id = ?", arguments: [replyID])
                return try sources.filter { source in
                    if bound.contains(source.number) {
                        return try AskRetrievalBindings.citation(db, replyID: replyID, number: source.number) != nil
                    }
                    return try AskCards.live(db, AgentItem(kind: source.kind, id: source.itemID))?.isTrashed != true
                }
            }
        }
    }
}

/// Live names and the journal's objects for change cards.
enum AskCards {
    /// The most items a card names; one call takes at most this many (D6).
    static let nameLimit = 50
    private static let excerptLength = 60

    struct Live {
        /// The id the journal uses, which for a person is not the graph's node key.
        var rowID: String
        var name: String
        var isTrashed: Bool
    }

    /// The journal's kind of an item.
    static func objectKind(_ item: AgentItem) -> String? {
        switch item.kind {
        case "note", "meeting", "dictation", "folder": item.kind
        case "chat": AskJournal.objectKind
        case "action": MeetingSummaryJournal.lineKind
        case "person": GraphIdentityJournal.objectKind
        default: nil
        }
    }

    /// The item as the library has it now, or nil when it is gone for good.
    static func live(_ db: Database, _ item: AgentItem) throws -> Live? {
        let sql: String
        switch item.kind {
        case "note": sql = "SELECT id, title AS name, trashed_at IS NOT NULL AS trashed FROM note WHERE id = ?"
        case "meeting": sql = "SELECT id, title AS name, trashed_at IS NOT NULL AS trashed FROM meeting WHERE id = ?"
        case "chat":
            sql = "SELECT id, title AS name, trashed_at IS NOT NULL AS trashed FROM ask_conversation WHERE id = ?"
        case "folder": sql = "SELECT id, name, 0 AS trashed FROM folder WHERE id = ?"
        case "dictation":
            sql = """
                SELECT id, COALESCE(corrected_text, cleaned_text, raw_text) AS name,
                  trashed_at IS NOT NULL AS trashed FROM dictation WHERE id = ?
                """
        // A line of an older summary is gone too: no list and no page shows it.
        case "action":
            sql = """
                SELECT line.id, line.text AS name,
                  line.removed = 1 OR line.replaced_by IS NOT NULL OR meeting_summary.is_current = 0
                    OR meeting.trashed_at IS NOT NULL AS trashed
                FROM meeting_summary_line AS line JOIN meeting_summary ON meeting_summary.id = line.summary_id
                JOIN meeting ON meeting.id = meeting_summary.meeting_id WHERE line.id = ?
                """
        case "person": sql = "SELECT id, display_name AS name, 0 AS trashed FROM entity WHERE node_key = ?"
        // The item of a step that made a person or a company, by its row (`AskSteps.close`).
        case GraphIdentityJournal.objectKind:
            sql = "SELECT id, display_name AS name, 0 AS trashed FROM entity WHERE id = ?"
        default: return nil
        }
        guard let row = try Row.fetchOne(db, sql: sql, arguments: [item.id]) else { return nil }
        let name = ((row["name"] as String?) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return Live(
            rowID: row["id"], name: item.kind == "dictation" ? excerpt(name) : name, isTrashed: row["trashed"])
    }

    /// The first line of a dictation, which has no title of its own.
    static func excerpt(_ text: String) -> String {
        let line = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        return line.count > excerptLength
            ? line.prefix(excerptLength).trimmingCharacters(in: .whitespaces) + "…" : line
    }

    /// The items of a turn's change sets in the order they were changed, with the kinds that `AgentItem` uses. Objects
    /// without a row of their own, such as a property's name or a tag, are left out.
    static func objects(_ db: Database, turn: String) throws -> [(kind: String, id: String)] {
        try Row.fetchAll(
            db,
            sql: """
                SELECT change_field.object_kind AS kind, change_field.object_id AS id, MIN(change_set.seq) AS first
                FROM change_field JOIN change_set ON change_set.id = change_field.change_set_id
                WHERE change_set.turn_id = ? GROUP BY change_field.object_kind, change_field.object_id
                ORDER BY first, MIN(change_field.rowid)
                """, arguments: [turn]
        ).compactMap { row in
            let id: String = row["id"]
            switch row["kind"] as String {
            case let kind where ["note", "meeting", "dictation", "folder"].contains(kind): return (kind, id)
            case AskJournal.objectKind: return ("chat", id)
            case MeetingSummaryJournal.lineKind: return ("action", id)
            case GraphIdentityJournal.objectKind: return ("person", "entity:" + id)
            default: return nil
            }
        }
    }

    static func details(_ db: Database, _ step: AskStepRecord) throws -> AskChangeDetails {
        var details = AskChangeDetails()
        switch step.state {
        case .proposed, .running:
            details.proposal = AgentProposal(arguments: step.arguments)
            if let change = details.proposal?.change { try fill(&details, from: change, db) }
        case .applied: try fill(&details, applied: step, db)
        case .read, .declined, .failed:
            // The call is gone with its words; the item is still named when it exists.
            if let kind = step.itemKind, let id = step.itemID, step.itemCount == 1 {
                details.items = [try item(db, AgentItem(kind: kind, id: id))]
            }
        }
        return details
    }

    private static func item(_ db: Database, _ item: AgentItem) throws -> AskChangeDetails.Item {
        .init(kind: item.kind, name: try live(db, item)?.name)
    }

    private static func folder(_ db: Database, _ id: String?) throws -> String? {
        try id.map { try live(db, AgentItem(kind: "folder", id: $0))?.name ?? "" }
    }

    private static func fill(_ details: inout AskChangeDetails, from change: AgentChange, _ db: Database) throws {
        details.items = try change.items.prefix(nameLimit).map { try item(db, $0) }
        switch change {
        case .edit, .trash: break
        case .renameNote(_, let name), .renameFolder(_, let name):
            (details.renamedFrom, details.renamedTo) = (details.items.first?.name, name)
        case .move(_, .existing(let id)): details.folder = try folder(db, id)
        case .move(_, .new(let name)): details.folder = name
        case .move(_, nil): break
        case .tag(_, let add, let remove): (details.addedTags, details.removedTags) = (add, remove)
        case .actionItem(_, _, let fields): details.action = fields
        case .person(let name, let other, let company):
            (details.person, details.otherName, details.company) = (name, other, company)
        case .company(let name, let other):
            (details.person, details.otherName, details.isCompany) = (name, other, true)
        case .word(let word, let heard): (details.word, details.heardAs) = (word, heard)
        case .snippet(let trigger, _): details.snippet = trigger
        }
    }

    private static func fill(_ details: inout AskChangeDetails, applied step: AskStepRecord, _ db: Database) throws {
        guard let tool = AgentToolName(rawValue: step.tool) else { return }
        /// The step's stored values in the order they were written.
        func fields(_ kind: String, _ name: String) throws -> [Row] {
            try Row.fetchAll(
                db,
                sql: """
                    SELECT change_field.object_id AS id, before_value, after_value
                    FROM change_field JOIN change_set ON change_set.id = change_field.change_set_id
                    WHERE change_set.turn_id = ? AND object_kind = ? AND field_name = ?
                    ORDER BY change_set.seq, change_field.rowid
                    """, arguments: [step.turnID, kind, name])
        }
        func stored(_ kind: PersonalizationKind, _ key: String) throws -> String? {
            try fields(kind.rawValue, "row").lazy.compactMap { row in
                try json(row["after_value"], key)
            }.first
        }
        let changed = try objects(db, turn: step.turnID).prefix(nameLimit).map { AgentItem(kind: $0.kind, id: $0.id) }
        switch tool {
        case .searchLibrary, .openItem, .listItems, .createNote, .addToNote, .findMemories, .offerToRemember: return
        case .editNote:
            details.items = try changed.filter { $0.kind == "note" }.map { try item(db, $0) }
        case .rename:
            guard let kind = step.itemKind, let id = step.itemID else { return }
            details.items = [try item(db, AgentItem(kind: kind, id: id))]
            let names = try fields(kind, kind == "folder" ? "name" : "title").filter { $0["id"] as String == id }
            (details.renamedFrom, details.renamedTo) = (names.first?["before_value"], names.last?["after_value"])
        case .moveNotes:
            details.items = try changed.filter { $0.kind == "note" }.map { try item(db, $0) }
            details.folder = try folder(db, fields("note", "folder").last?["after_value"])
        case .tagNotes:
            details.items = try changed.filter { $0.kind == "note" }.map { try item(db, $0) }
            for row in try Row.fetchAll(
                db,
                sql: """
                    SELECT change_set.message_key AS message, tag.path FROM change_set
                    JOIN json_each(change_set.message_refs, '$.objects') AS ref
                    JOIN tag ON tag.id = json_extract(ref.value, '$.id')
                    WHERE change_set.turn_id = ? AND json_extract(ref.value, '$.kind') = 'tag' ORDER BY change_set.seq
                    """, arguments: [step.turnID])
            {
                if row["message"] as String == "untagged-notes" {
                    details.removedTags.append(row["path"])
                } else {
                    details.addedTags.append(row["path"])
                }
            }
        case .moveToTrash:
            details.items = try changed.map { try item(db, $0) }
        case .changeActionItem:
            details.items = try changed.filter { $0.kind == "action" }.map { try item(db, $0) }
            func last(_ field: String) throws -> String? {
                try fields(MeetingSummaryJournal.lineKind, field).last.map { ($0["after_value"] as String?) ?? "" }
            }
            details.action = .init(
                text: try last("text"), owner: try last("owner"), dueDay: try last("due_day"),
                status: try last("status"))
        case .savePerson:
            func entity(_ column: String, _ value: String?) throws -> Row? {
                try value.flatMap {
                    try Row.fetchOne(
                        db, sql: "SELECT id, kind, display_name FROM entity WHERE \(column) = ?", arguments: [$0])
                }
            }
            let link = try fields(GraphRelationshipJournal.objectKind, "state").last?["after_value"] as String?
            let relationship = try link.flatMap { try jsonObject($0)["relationship"] as? [String: Any] }
            let alias = try fields(GraphAliasJournal.objectKind, "alias").last
            details.otherName = try alias.flatMap { try json($0["after_value"], "spelling") }
            details.company = try entity("node_key", relationship?["companyID"] as? String)?["display_name"]
            let owner =
                try entity("node_key", relationship?["personID"] as? String)
                ?? entity(
                    "id",
                    alias.flatMap {
                        try String.fetchOne(
                            db, sql: "SELECT entity_id FROM graph_alias_revision WHERE alias_id = ? LIMIT 1",
                            arguments: [$0["id"] as String])
                    }) ?? entity("id", fields(GraphIdentityJournal.objectKind, "state").first?["id"])
            details.person = owner?["display_name"]
            details.isCompany = owner?["kind"] == GraphOwnerIdentity.Kind.company.rawValue
        case .saveWord:
            details.snippet = try stored(.snippet, "trigger_phrase")
            details.heardAs = try stored(.dictionaryAlias, "text")
            details.word = try stored(.dictionaryEntry, "term")
            if details.word == nil, let entry = try stored(.dictionaryAlias, "entry_id") {
                details.word = try String.fetchOne(
                    db, sql: "SELECT term FROM dictionary_entry WHERE id = ?", arguments: [entry])
            }
        }
    }

    private static func jsonObject(_ text: String) throws -> [String: Any] {
        (try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]) ?? [:]
    }

    private static func json(_ text: String?, _ key: String) throws -> String? {
        try text.flatMap { try jsonObject($0)[key] as? String }
    }
}
