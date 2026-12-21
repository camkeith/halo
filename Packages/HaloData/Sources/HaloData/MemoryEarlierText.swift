import Foundation
import GRDB

/// Text that an item said before and that the library still keeps (add-agent-memory D6): a note's earlier versions, what
/// a retry replaced in a dictation, old titles, and the old wording of a call's summary.
struct MemoryEarlierText {
    typealias Place = MemoryForgetQuestion.Place
    typealias Form = MemoryForgetQuestion.Earlier.Form

    private(set) var places: [Place] = []

    init() {}

    /// Only exact words are ever removed. What merely has the main words near each other is named.
    init(_ db: Database, _ mentions: MemoryMentions, beside plan: MemoryEraser.Plan) throws {
        try readNotes(db, mentions)
        try readTitles(db, mentions, plan)
        try readDictations(db, mentions, plan)
        try readSummaries(db, mentions)
    }

    private mutating func add(
        _ kind: MemorySource.Kind, _ row: Row, _ form: Form,
        _ add: (inout MemoryForgetQuestion.Earlier) -> Void = { _ in }
    ) {
        let id: String = row["item"]
        let place =
            places.firstIndex { $0.kind == kind && $0.id == id && $0.earlier?.form == form }
            ?? {
                places.append(Place(kind: kind, id: id, isInTrash: row["trashed"], earlier: .init(form: form)))
                return places.count - 1
            }()
        guard var earlier = places[place].earlier else { return }
        add(&earlier)
        places[place].earlier = earlier
    }

    private mutating func readNotes(_ db: Database, _ mentions: MemoryMentions) throws {
        // Versions share their unchanged pieces, so each is read once, and a whole version only when its pieces could
        // say it together.
        var pieces: [String: (words: Set<Int>, isCut: Bool)] = [:]
        let versions = try Row.fetchAll(
            db,
            sql: """
                SELECT note_version.id, note.id AS item, note.trashed_at IS NOT NULL AS trashed, note.title FROM note_version
                JOIN note ON note.id = note_id WHERE note_version.id IS NOT current_version_id
                ORDER BY note_version.created_at, note_version.id
                """)
        for version in versions {
            let id: String = version["id"]
            let title = MemoryPhrases.tokens(version["title"] ?? "")
            var words = mentions.wanted(in: title)
            var isCut = false
            var wasCut = false
            for hash in try String.fetchAll(
                db.cachedStatement(
                    sql: "SELECT section_hash FROM note_version_section WHERE version_id = ? ORDER BY ordinal"),
                arguments: [id])
            {
                if pieces[hash] == nil {
                    let text = try SectionManifest.pieceText(db, hash: hash)
                    pieces[hash] = (mentions.wanted(in: MemoryPhrases.tokens(text)), text.last?.isNewline != true)
                }
                guard let piece = pieces[hash] else { continue }
                words.formUnion(piece.words)
                // A long section is cut anywhere, also inside a word.
                isCut = isCut || wasCut
                wasCut = piece.isCut
            }
            guard isCut || mentions.canMatch(words) else { continue }
            let text = try SectionManifest.body(db, versionID: id)
            let body = MemoryPhrases.tokens(text)
            let isSaid = mentions.isSaid(in: body)
            if isSaid, mentions.isSaid(inNote: text) {
                let name = try NoteHistory.name(db, versionID: id)
                add(.note, version, .own) {
                    $0.versions.append(id)
                    if let name { $0.names.append(name) }
                }
            } else if isSaid || mentions.isNear(in: title + body) {
                add(.note, version, .near)
            }
        }
    }

    /// Undo of a rename brings the old title back, and so does Undo of a speaker's name or of the call audio's name. A
    /// chat is named by its first message, and one that holds the request loses its old titles with it.
    private mutating func readTitles(_ db: Database, _ mentions: MemoryMentions, _ plan: MemoryEraser.Plan) throws {
        for field in try Row.fetchAll(
            db,
            sql: """
                SELECT change_field.id, owner.source, owner.field, owner.item, trashed_at IS NOT NULL AS trashed,
                  owner.now, before_value, after_value
                FROM change_field JOIN (
                  SELECT 'note' AS kind, 'title' AS field, 'note' AS source, id, id AS item, title AS now, trashed_at
                  FROM note
                  UNION ALL SELECT 'meeting', 'title', 'meeting', id, id, title, trashed_at FROM meeting
                  UNION ALL SELECT 'meeting', 'speaker_others', 'meeting', id, id, speaker_others, trashed_at FROM meeting
                  UNION ALL SELECT 'meetingSpeaker', 'name', 'meeting', meeting_speaker.id, meeting.id,
                    meeting_speaker.name, meeting.trashed_at
                  FROM meeting_speaker JOIN meeting ON meeting.id = meeting_speaker.meeting_id
                  UNION ALL SELECT 'ask_conversation', 'title', 'ask', ask_conversation.id, ask_version.id, title,
                    trashed_at
                  FROM ask_conversation JOIN ask_version ON ask_version.rowid = (
                    SELECT min(message.rowid) FROM ask_turn JOIN ask_version AS message ON message.turn_id = ask_turn.id
                    WHERE conversation_id = ask_conversation.id)
                  WHERE ask_conversation.id NOT IN (
                    SELECT conversation_id FROM ask_turn JOIN ask_version ON ask_version.turn_id = ask_turn.id
                    WHERE ask_version.id IN (SELECT value FROM json_each(?)))
                ) AS owner ON owner.kind = object_kind AND owner.id = object_id AND owner.field = field_name
                """, arguments: [try MemoryEraser.list(plan.requests)])
        {
            let now: String? = field["now"]
            let old = [field["before_value"] as String?, field["after_value"]].filter { $0 != now }
            let kind = MemorySource.Kind(rawValue: field["source"]) ?? .ask
            let isTitle = field["field"] as String == "title"
            if old.contains(where: mentions.isSaid) {
                add(kind, field, .own) {
                    if isTitle { $0.titles.append(field["id"]) } else { $0.speakerNames.append(field["id"]) }
                }
            } else if old.contains(where: mentions.isNear) {
                add(kind, field, .near)
            }
        }
        // Since the first separation clears it, only an Undo of that clear leaves a name nobody sees. Erase clears it,
        // so its journal rows that say it now go too.
        for meeting in try Row.fetchAll(
            db,
            sql: """
                SELECT id AS item, trashed_at IS NOT NULL AS trashed, speaker_others FROM meeting
                WHERE speaker_others IS NOT NULL AND EXISTS (
                  SELECT 1 FROM transcript_segment
                  WHERE meeting_id = meeting.id AND track = 'others' AND speaker_id IS NOT NULL)
                """)
        where mentions.isSaid(in: meeting["speaker_others"] as String?) {
            let fields = try Row.fetchAll(
                db,
                sql: """
                    SELECT id, before_value, after_value FROM change_field
                    WHERE object_kind = 'meeting' AND object_id = ? AND field_name = 'speaker_others'
                    """, arguments: [meeting["item"] as String]
            ).filter { mentions.isSaid(in: $0["before_value"] as String?) || mentions.isSaid(in: $0["after_value"]) }
            add(.meeting, meeting, .own) { earlier in
                earlier.hiddenCallLabel = true
                for field in fields where !earlier.speakerNames.contains(field["id"]) {
                    earlier.callLabelFields.append(field["id"])
                }
            }
        }
    }

    private mutating func readDictations(_ db: Database, _ mentions: MemoryMentions, _ plan: MemoryEraser.Plan) throws {
        for dictation in try Row.fetchAll(
            db,
            sql: """
                SELECT id AS item, trashed_at IS NOT NULL AS trashed, previous_text, previous_cleaned_text,
                  previous_corrected_text FROM dictation
                WHERE previous_text IS NOT NULL AND id NOT IN (SELECT value FROM json_each(?))
                """, arguments: [try MemoryEraser.list(plan.dictations)])
        {
            let texts: [String?] = [
                dictation["previous_text"], dictation["previous_cleaned_text"], dictation["previous_corrected_text"],
            ]
            if texts.contains(where: mentions.isSaid) {
                add(.dictation, dictation, .own) { $0.hasTranscript = true }
            } else if texts.contains(where: mentions.isNear) {
                add(.dictation, dictation, .near)
            }
        }
    }

    /// Every line keeps Halo's own sentence beside the owner's, and the journal keeps each sentence in between. A line of
    /// an earlier summary, and one that was removed, dismissed or replaced, is in no window and still keeps its text.
    /// A hidden line is the owner's as soon as they ever wrote in it, because removing it takes all its wording. In a line
    /// that still shows, Halo's own first sentence is Halo's: without it only the Undo back to it goes.
    private mutating func readSummaries(_ db: Database, _ mentions: MemoryMentions) throws {
        let edits = Dictionary(
            grouping: try Row.fetchAll(
                db,
                sql: """
                    SELECT id, object_id, before_value, after_value FROM change_field
                    WHERE object_kind = 'summaryLine' AND field_name = 'text'
                    """), by: { $0["object_id"] as String })
        for line in try Row.fetchAll(
            db,
            sql: """
                SELECT l.id, meeting.id AS item, meeting.trashed_at IS NOT NULL AS trashed, heading, text, machine_text,
                  \(MemoryMentions.shownLineSQL) AS is_shown
                FROM meeting_summary_line AS l JOIN meeting_summary ON meeting_summary.id = summary_id
                JOIN meeting ON meeting.id = meeting_id ORDER BY meeting_summary.created_at, position, l.id
                """)
        {
            let id: String = line["id"]
            let text: String = line["text"]
            let written: String = line["machine_text"]
            let heading: String = line["heading"] ?? ""
            let isShown: Bool = line["is_shown"]
            let hidden = isShown ? nil : "\(heading) \(text)"
            let values = (edits[id] ?? []).flatMap { edit in
                ["before_value", "after_value"].compactMap { column in
                    (edit[column] as String?).map { (edit: edit["id"] as String, column: column, text: $0) }
                }
            }
            let form: Form = text == written && values.allSatisfy { $0.text == written } ? .halo : .own
            var old = [hidden]
            if mentions.isSaid(in: hidden) {
                add(.meeting, line, form) { $0.lines.append(id) }
            }
            if text != written, written != MemoryEraser.forgotten {
                old.append(written)
                if mentions.isSaid(in: written) {
                    add(.meeting, line, isShown ? .halo : form) { $0.originals.append(id) }
                }
            }
            for value in values where value.text != text {
                old.append(value.text)
                guard mentions.isSaid(in: value.text) else { continue }
                add(.meeting, line, isShown && value.text == written ? .halo : form) {
                    $0.edits.append(.init(id: value.edit, column: value.column, line: id))
                }
            }
            if !old.contains(where: mentions.isSaid), old.contains(where: mentions.isNear) {
                add(.meeting, line, .near)
            }
        }
    }

    // MARK: What goes

    func places(_ form: Form) -> [Place] { places.filter { $0.earlier?.form == form } }

    private var versions: [String] { places(.own).flatMap { $0.earlier?.versions ?? [] } }

    /// The pictures and files that only the versions to delete show.
    func attachments(_ db: Database) throws -> [MemoryForgetQuestion.Attachment] {
        guard !versions.isEmpty else { return [] }
        return try Row.fetchAll(
            db,
            sql: """
                WITH gone(id) AS (SELECT value FROM json_each(?))
                SELECT DISTINCT attachment.id, attachment.name, content_type LIKE 'image/%' AS is_picture FROM attachment
                JOIN edge ON edge.dst_key = 'attachment:' || attachment.id
                JOIN edge_evidence ON edge_id = edge.id
                  AND episode_kind = 'note_version' AND episode_id IN (SELECT id FROM gone)
                WHERE NOT EXISTS (
                  SELECT 1 FROM edge AS other WHERE other.dst_key = edge.dst_key AND (other.expired_at IS NULL OR EXISTS (
                    SELECT 1 FROM edge_evidence AS kept WHERE kept.edge_id = other.id
                      AND NOT (kept.episode_kind = 'note_version' AND kept.episode_id IN (SELECT id FROM gone)))))
                ORDER BY attachment.name
                """, arguments: [try MemoryEraser.list(versions)]
        ).map { .init(id: $0["id"], name: $0["name"], isPicture: $0["is_picture"]) }
    }

    /// The answers that read one of the versions to delete, and with `running` only those still being written.
    func answers(_ db: Database, running: Bool = false) throws -> Set<String> {
        try String.fetchSet(
            db,
            sql: """
                SELECT ask_reply.id FROM retrieval_chunk
                JOIN ask_reply_retrieval_input ON chunk_id = retrieval_chunk.id
                JOIN ask_reply ON ask_reply.id = reply_id
                WHERE meeting_inputs_erased = 0 AND kind = 'note'
                  AND CASE WHEN state IN ('waiting', 'writing') THEN note_id IN (SELECT value FROM json_each(?))
                    ELSE NOT ? AND revision IN (SELECT value FROM json_each(?)) END
                """,
            arguments: [
                try MemoryEraser.list(places(.own).filter { $0.kind == .note }.map(\.id)), running,
                try MemoryEraser.list(versions),
            ])
    }

    /// Kept versions stay in the note's history, and Ask no longer reads them. The mark says nothing about the words.
    func keepFromAsk(_ db: Database) throws {
        try db.execute(
            sql: "UPDATE note_version SET kept_from_ask = 1 WHERE id IN (SELECT value FROM json_each(?))",
            arguments: [try MemoryEraser.list(versions)])
    }

    /// What each item says now stays. An Undo that would need the removed text is gone.
    func remove(_ db: Database, _ form: Form) throws {
        let places = places(form)
        let earlier = places.compactMap(\.earlier)
        try removeVersions(db, places)
        let dictations: StatementArguments = [
            try MemoryEraser.list(places.filter { $0.earlier?.hasTranscript == true }.map(\.id))
        ]
        let listed = "SELECT value FROM json_each(?)"
        try db.execute(
            sql: "DELETE FROM dictation_previous_replacement WHERE dictation_id IN (\(listed))", arguments: dictations)
        try db.execute(
            sql: """
                UPDATE dictation SET previous_text = NULL, previous_cleaned_text = NULL, previous_corrected_text = NULL,
                  previous_engine = NULL, previous_decode_ms = NULL, previous_cleanup_model = NULL,
                  previous_cleanup_ms = NULL, previous_ai_edit_undone = 0, previous_speech_ms = NULL,
                  previous_word_count = NULL
                WHERE id IN (\(listed))
                """, arguments: dictations)
        try forgetValues(
            db, earlier.flatMap { $0.titles + $0.speakerNames + $0.callLabelFields }, ["before_value", "after_value"])
        let stamp = StoreTime.string(from: Date())
        for place in places where place.earlier?.hiddenCallLabel == true {
            guard
                let set = try MeetingJournal.set(
                    db, meetingID: place.id, field: "speaker_others", value: nil, messageKey: "meeting.forgetCallName",
                    createdAt: stamp)
            else { continue }
            try forgetValues(
                db, String.fetchAll(db, sql: "SELECT id FROM change_field WHERE change_set_id = ?", arguments: [set]),
                ["before_value", "after_value"])
        }
        for column in ["before_value", "after_value"] {
            try forgetValues(db, earlier.flatMap(\.edits).filter { $0.column == column }.map(\.id), [column])
        }
        // A mark and not the owner's words, which would read as Halo's from then on and go with Halo's in a later Forget.
        let originals = earlier.flatMap(\.originals)
        try db.execute(
            sql: "UPDATE meeting_summary_line SET machine_text = ? WHERE id IN (\(listed))",
            arguments: [MemoryEraser.forgotten, try MemoryEraser.list(originals)])
        let lines: StatementArguments = [try MemoryEraser.list(earlier.flatMap(\.lines))]
        let summaries = try String.fetchAll(
            db, sql: "SELECT DISTINCT summary_id FROM meeting_summary_line WHERE id IN (\(listed))", arguments: lines)
        // A copy that gave way to one of them would show again.
        try db.execute(
            sql: "UPDATE meeting_summary_line SET removed = 1 WHERE replaced_by IN (\(listed))", arguments: lines)
        try db.execute(sql: "DELETE FROM meeting_summary_line WHERE id IN (\(listed))", arguments: lines)
        try db.execute(
            sql: """
                DELETE FROM meeting_summary WHERE is_current = 0 AND id IN (\(listed))
                  AND NOT EXISTS (SELECT 1 FROM meeting_summary_line WHERE summary_id = meeting_summary.id)
                """, arguments: [try MemoryEraser.list(summaries)])
    }

    private func removeVersions(_ db: Database, _ places: [Place]) throws {
        let places = places.filter { $0.earlier?.versions.isEmpty == false }
        guard !places.isEmpty else { return }
        let rows: StatementArguments = [try MemoryEraser.list(places.flatMap { $0.earlier?.versions ?? [] })]
        let listed = "SELECT value FROM json_each(?)"
        try GraphLifecycle.removeNoteVersions(db, matching: listed, arguments: rows)
        let versions = try String.fetchAll(
            db, sql: "DELETE FROM note_version WHERE id IN (\(listed)) RETURNING id", arguments: rows)
        // The index drops them at its next run. Their words go now.
        try db.execute(
            sql: "DELETE FROM retrieval_chunk WHERE kind = 'note' AND revision IN (\(listed))", arguments: rows)
        try ChangeJournal.tombstoneRemovedVersions(db, versionIDs: versions)
        for place in places { try NoteGraph.dropStaleEvidence(db, noteID: place.id) }
        try MemorySources.dropPlaces(db)
    }

    private func forgetValues(_ db: Database, _ fields: [String], _ columns: [String]) throws {
        guard !fields.isEmpty else { return }
        let rows: StatementArguments = [try MemoryEraser.list(fields)]
        try db.execute(
            sql: """
                UPDATE change_set SET undo_state = 'tombstone', pin_until = NULL WHERE id IN (
                  SELECT change_set_id FROM change_field WHERE id IN (SELECT value FROM json_each(?)))
                """, arguments: rows)
        try db.execute(
            sql: """
                UPDATE change_field SET \(columns.map { "\($0) = NULL" }.joined(separator: ", "))
                WHERE id IN (SELECT value FROM json_each(?))
                """, arguments: rows)
    }
}
