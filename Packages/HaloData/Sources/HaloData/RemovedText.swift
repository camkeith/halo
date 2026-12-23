import Foundation
import GRDB
import os

/// Counts the commits that removed or hid text, so that no prompt state kept from before one is used after it
/// (speed-up-answers D6). It holds no id and no text.
///
/// One count serves the whole process: a library that is opened again must not start below what the model service has
/// already heard. Tests bring their own.
public final class RemovedText: Sendable {
    public static let shared = RemovedText()

    private struct State {
        var count = 0
        var listeners: [UUID: AsyncStream<Int>.Continuation] = [:]
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    public init() {}

    /// Read it before reading anything that goes into a prompt.
    public var count: Int { state.withLock { $0.count } }

    /// The count now and after every rise, so that the model service hears of each removal. A listener that is behind
    /// gets the newest count only.
    public var counts: AsyncStream<Int> {
        let (stream, listener) = AsyncStream<Int>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let id = UUID()
        listener.onTermination = { [weak self] _ in self?.state.withLock { $0.listeners[id] = nil } }
        state.withLock {
            $0.listeners[id] = listener
            listener.yield($0.count)
        }
        return stream
    }

    /// The store calls it for its own commits. What hides text from Ask without a commit calls it afterwards, when no
    /// new prompt can hold that text any more: Use memory turned off, and approved web results withdrawn.
    public func raise() {
        // Inside the lock, so that a listener never ends on an older count than another thread gave it.
        state.withLock {
            $0.count += 1
            for listener in $0.listeners.values { listener.yield($0.count) }
        }
    }

    /// The columns that decide for one table. `RemovedTextTests` fails for a column that no list names.
    struct Columns {
        /// Text a person wrote, said or received, also in a folded, packed or copied form.
        var words: [String]
        /// Columns whose change hides words or shows others in their place. A label column, which names whose words a
        /// line holds, is in both lists: every change of it counts, not only one that loses text.
        var hides: [String] = []
        /// A condition on the old row: while it does not hold, its words are a draft that nothing has read.
        var settled: String?
    }

    static let tables: [String: Columns] = [
        // What Ask reads.
        "note": Columns(words: ["title", "title_key", "body"], hides: ["trashed_at", "is_template"]),
        "section_blob": Columns(words: ["compressed"]),
        "retrieval_chunk": Columns(words: ["body"]),
        "attachment": Columns(words: ["name", "name_key"]),
        "folder": Columns(words: ["name", "name_key"]),
        "tag": Columns(words: ["path", "path_key"]),
        "dictation": Columns(
            words: [
                "raw_text", "cleaned_text", "corrected_text", "previous_text", "previous_cleaned_text",
                "previous_corrected_text", "app_name",
            ], hides: ["trashed_at", "ai_edit_undone", "corrected_text"]),
        "dictation_replacement": Columns(words: ["original", "replacement"]),
        "dictation_previous_replacement": Columns(words: ["original", "replacement"]),
        // The Others label and the in-person mark label the lines of each track ("Me" or "In the room").
        "meeting": Columns(
            words: ["title", "source_app", "speaker_others"],
            hides: ["trashed_at", "redaction_generation", "speaker_others", "in_person"]),
        "transcript_segment": Columns(words: ["text"], hides: ["speaker_id"]),
        // A speaker's name, or the person, the owner or the speaker it is joined into, labels the meeting's lines.
        "meeting_speaker": Columns(words: ["name"], hides: ["name", "person_id", "is_owner", "merged_into"]),
        // The person a speaker is linked to: the name labels that speaker's lines (add-meeting-speakers task 3.3a).
        // `personEdit` counts the edits that show another label and leave the name as it was.
        "entity": Columns(words: ["display_name"], hides: ["display_name"]),
        "meeting_summary": Columns(words: [], hides: ["is_current"]),
        // A dismissed line is no longer shown.
        "meeting_summary_line": Columns(
            words: ["heading", "text", "machine_text", "owner", "due_phrase"],
            hides: ["removed", "replaced_by", "status"]),
        "ask_conversation": Columns(words: ["title"], hides: ["trashed_at"]),
        "ask_version": Columns(words: ["text", "look_in"]),
        "ask_version_attachment": Columns(words: ["name"]),
        "ask_reply": Columns(
            words: ["text"], hides: ["meeting_inputs_erased", "erased_for"],
            settled: "OLD.state NOT IN ('waiting', 'writing')"),
        "ask_source": Columns(words: ["excerpt", "title"], hides: ["excerpt_removed"]),
        "ask_blob": Columns(words: ["extracted_text", "thumbnail"]),
        // Memory (add-agent-memory): an expired version and an earlier note version kept from Ask are not read.
        "memory": Columns(words: ["words"], hides: ["expired_at"]),
        "note_version": Columns(words: [], hides: ["kept_from_ask"]),
        // A waiting card's frozen call holds library text (add-agent-tools D8).
        "ask_step": Columns(words: ["arguments"]),
        // Connected tools (add-agent-tools D11): the words of a tool stand in the prompt that offers it. One that is
        // turned off, changed or no longer listed is not offered.
        "mcp_server": Columns(words: ["name", "address", "arguments"]),
        "mcp_tool": Columns(words: ["name", "description", "schema"], hides: ["choice", "changed", "absent"]),
        // What it does not read today. Counting costs at most a warm start.
        "change_field": Columns(words: ["object_id", "before_value", "after_value"]),
        "dictionary_entry": Columns(words: ["term", "folded"], hides: ["trashed_at"]),
        "dictionary_alias": Columns(words: ["text", "folded"], hides: ["trashed_at"]),
        "learn_candidate": Columns(words: ["wrong_folded", "wrong_text", "right_text"], hides: ["trashed_at"]),
        "vocabulary_tombstone": Columns(words: ["span_folded", "term_folded"], hides: ["trashed_at"]),
        "snippet": Columns(words: ["trigger_phrase", "folded", "expansion"], hides: ["trashed_at"]),
        "property_type": Columns(words: ["name", "name_key"]),
        "source": Columns(words: ["display_label"]),
        "source_asset": Columns(words: ["original_relative_name"]),
        "export_receipt": Columns(words: ["managed_identity", "relative_manifest"]),
        "entity_alias": Columns(words: ["spelling", "lookup_key"]),
        "entity_email": Columns(words: ["address", "lookup_key"]),
        "edge": Columns(words: ["literal", "dst_text", "dst_text_key", "valid_from_phrase", "valid_to_phrase"]),
        "edge_evidence": Columns(words: ["anchor"]),
        "graph_node": Columns(words: ["key", "label"]),
        "graph_alias_revision": Columns(words: ["spelling", "lookup_key"]),
        "graph_named_view": Columns(words: ["descriptor"]),
        "calendar_graph_occurrence": Columns(words: ["title"]),
        "calendar_graph_invitee": Columns(words: ["name"]),
        "calendar_graph_cursor": Columns(words: ["pending_page"]),
        "contacts_graph_name": Columns(words: ["name"]),
    ]

    /// Trash, Restore, a merge and the Undo of each add a revision to a record in People and write its name again. The
    /// lines of a speaker linked to it read another label from then on. The first revision only adds the record.
    private static let personEdit = """
        CREATE TEMP TRIGGER removed_person_edit AFTER INSERT ON main.graph_identity_revision
        WHEN EXISTS (SELECT 1 FROM main.graph_identity_revision r
            WHERE r.entity_id = NEW.entity_id AND r.change_id <> NEW.change_id)
        BEGIN SELECT \(signal)(); END
        """

    private static let signal = "halo_text_removed"

    /// Watches every write of this connection. The triggers are temporary: they see the old and the new value, rows
    /// that a foreign key or another trigger removes, and tables without a rowid, and the schema on disk stays as it
    /// is. SQLite runs none of them for a row that `OR REPLACE` removes, so the store must not use it.
    func watch(_ db: Database) throws {
        let commit = Commit(self)
        db.add(
            function: DatabaseFunction(Self.signal, argumentCount: 0) { _ in
                commit.note()
                return nil
            })
        // The commit hook raises the count: earlier, a request could take the new count and still read the old text.
        db.add(transactionObserver: commit, extent: .databaseLifetime)
        for (table, columns) in Self.tables where try db.tableExists(table) {
            try db.execute(sql: Self.triggers(table: table, columns))
        }
        if try db.tableExists("graph_identity_revision") { try db.execute(sql: Self.personEdit) }
    }

    private static func triggers(table: String, _ columns: Columns) -> String {
        let action = "BEGIN SELECT \(signal)(); END;"
        var sql = ""
        if !columns.words.isEmpty {
            let filled = columns.words.map { "coalesce(OLD.\($0), '') <> ''" }.joined(separator: " OR ")
            sql +=
                "CREATE TEMP TRIGGER removed_\(table)_delete AFTER DELETE ON main.\(table) WHEN \(filled) \(action)\n"
        }
        // Text that only grew lost nothing, as in a reply that is being written. White space at its end is no text.
        let changed =
            columns.words.map { column in
                let old = "rtrim(OLD.\(column), char(32, 9, 10, 13))"
                let lost = "coalesce(\(old), '') <> '' AND substr(NEW.\(column), 1, length(\(old))) IS NOT \(old)"
                return "(\(columns.settled.map { "\($0) AND " } ?? "")\(lost))"
            } + columns.hides.map { "OLD.\($0) IS NOT NEW.\($0)" }
        let names = Set(columns.words + columns.hides).sorted().joined(separator: ", ")
        return sql + """
            CREATE TEMP TRIGGER removed_\(table)_update AFTER UPDATE OF \(names) ON main.\(table)
            WHEN \(changed.joined(separator: " OR ")) \(action)
            """
    }

    /// What the open transaction has done. Only the writer's queue uses it.
    private final class Commit: TransactionObserver, @unchecked Sendable {
        private let removed: RemovedText
        private var isNoted = false

        init(_ removed: RemovedText) {
            self.removed = removed
        }

        func note() { isNoted = true }

        func observes(eventsOfKind eventKind: DatabaseEventKind) -> Bool { false }
        func databaseDidChange(with event: DatabaseEvent) {}

        func databaseDidCommit(_ db: Database) {
            if isNoted { removed.raise() }
            isNoted = false
        }

        func databaseDidRollback(_ db: Database) { isNoted = false }
    }
}
