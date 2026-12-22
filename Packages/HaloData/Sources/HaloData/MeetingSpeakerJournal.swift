import Foundation
import GRDB
import HaloCore

/// Speaker edits in the change journal (add-meeting-speakers D10), shaped like `MeetingSummaryJournal`. Unlike it, one
/// set can hold several speakers of one meeting: the Speakers sheet saves every changed name at once. The `v46`
/// triggers null the values and tombstone the sets when a speaker, a line or a person is deleted.
enum MeetingSpeakerJournal {
    static let speakerKind = "meetingSpeaker"
    static let lineKind = "meetingLine"

    /// What one journalled field stands for. Every value is an id, a flag or a typed name; a person's name is never
    /// copied here, so forgetting that person leaves nothing behind (`person` keeps `entity.id`, which the `v46`
    /// trigger looks for).
    enum Field: String {
        /// `meeting_speaker.name` (`speakerKind`).
        case name
        /// `meeting_speaker.person_id` (`speakerKind`).
        case person
        /// `meeting_speaker.is_owner` (`speakerKind`).
        case isMe
        /// `meeting_speaker.merged_into` (`speakerKind`).
        case mergedInto
        /// `transcript_segment.speaker_id` (`lineKind`).
        case speaker
        /// `transcript_segment.speaker_moved` (`lineKind`).
        case moved
    }

    /// One journalled change: the object it is about, its field and the values on either side.
    struct Edit {
        var kind: String
        var object: String
        var field: Field
        var before: String?
        var after: String?
    }

    // MARK: Names

    /// Writes each changed name and returns the change set, or nil when nothing changed. Every name goes through
    /// `MeetingSpeakerNames.storedName`, so an empty or invisible name, and one that reads exactly as "Me", "Others",
    /// "In the room" or "Speaker 2" in any width or case, clear it, whoever writes; a lookalike in another script is
    /// a name (D9). A speaker that no longer exists, because a Redo removed it after the sheet opened, is skipped and
    /// the other names are saved. Refuses a speaker of another meeting, a linked one, and one marked as the owner
    /// (`invalidJournal`). A link to a person who shows no name, such as one in Trash, leaves the field free: a
    /// name typed there replaces that link in the same set.
    static func name(
        _ db: Database, meeting: String, names: [String: String?], createdAt: String
    ) throws -> String? {
        var written: [Edit] = []
        for (id, typed) in names.sorted(by: { $0.key < $1.key }) {
            guard try Bool.fetchOne(db, sql: "SELECT 1 FROM meeting_speaker WHERE id=?", arguments: [id]) == true
            else { continue }
            let value = typed.flatMap(MeetingSpeakerNames.storedName)
            let row = try speakerRow(db, speaker: id, meeting: meeting)
            let person: String? = row["person_id"]
            guard (row["is_owner"] as Bool) == false,
                try person.map({ try LocalStore.shownPerson(db, entity: $0) == nil }) ?? true
            else { throw StoreError.invalidJournal }
            let current: String? = row["name"]
            guard current != value else { continue }
            if let person {
                written.append(Edit(kind: speakerKind, object: id, field: .person, before: person, after: nil))
            }
            written.append(Edit(kind: speakerKind, object: id, field: .name, before: current, after: value))
        }
        guard !written.isEmpty else { return nil }
        try write(db, written)
        return try insert(db, meeting: meeting, key: "meeting.nameSpeakers", createdAt: createdAt, edits: written)
    }

    // MARK: Corrections (slice 2)

    /// Links the speaker to a person, or clears the link when `person` is nil. `person` is the row's `entity.id`,
    /// already resolved through People's own merges by the store. A typed name and the owner's mark go in the same set,
    /// so one Undo puts them back. Refuses a speaker of another meeting and a meeting in Trash.
    static func link(
        _ db: Database, meeting: String, speaker: String, person: String?, createdAt: String
    ) throws -> String? {
        let row = try speakerRow(db, speaker: speaker, meeting: meeting)
        let current: String? = row["person_id"]
        let typed: String? = row["name"]
        guard current != person || (person != nil && typed != nil) else { return nil }
        var edits: [Edit] = []
        if person != nil, typed != nil {
            edits.append(Edit(kind: speakerKind, object: speaker, field: .name, before: typed, after: nil))
        }
        if person != nil, row["is_owner"] as Bool {
            edits.append(Edit(kind: speakerKind, object: speaker, field: .isMe, before: flag, after: nil))
        }
        edits.append(Edit(kind: speakerKind, object: speaker, field: .person, before: current, after: person))
        try write(db, edits)
        return try insert(db, meeting: meeting, key: "meeting.linkSpeaker", createdAt: createdAt, edits: edits)
    }

    /// Marks the speaker as the owner, or takes the mark off. A meeting has one owner, so a mark on another speaker
    /// moves here in the same set, as does one on a speaker that is joined into another and no longer shows. A typed
    /// name or a link goes in the same set. Only the microphone in a meeting in person can hold the owner among others
    /// (D5), so a mark on any other track is refused; taking one off never is.
    static func setIsMe(
        _ db: Database, meeting: String, speaker: String, _ isMe: Bool, createdAt: String
    ) throws -> String? {
        let row = try speakerRow(db, speaker: speaker, meeting: meeting)
        guard (row["is_owner"] as Bool) != isMe else { return nil }
        guard !isMe || (row["in_person"] as Bool && (row["track"] as String) == MeetingTrack.me.rawValue) else {
            throw StoreError.invalidJournal
        }
        var edits: [Edit] = []
        if isMe {
            let marked = try String.fetchAll(
                db, sql: "SELECT id FROM meeting_speaker WHERE meeting_id=? AND is_owner=1 ORDER BY id",
                arguments: [meeting])
            edits += marked.map { Edit(kind: speakerKind, object: $0, field: .isMe, before: flag, after: nil) }
            if let typed = row["name"] as String? {
                edits.append(Edit(kind: speakerKind, object: speaker, field: .name, before: typed, after: nil))
            }
            if let person = row["person_id"] as String? {
                edits.append(Edit(kind: speakerKind, object: speaker, field: .person, before: person, after: nil))
            }
        }
        edits.append(
            Edit(
                kind: speakerKind, object: speaker, field: .isMe, before: isMe ? nil : flag,
                after: isMe ? flag : nil))
        try write(db, edits)
        return try insert(db, meeting: meeting, key: "meeting.speakerIsMe", createdAt: createdAt, edits: edits)
    }

    /// Joins `speaker` into `target`, or separates it again when `target` is nil. The lines keep their own speaker, so
    /// one field is all Undo has to put back (D7). Both must be of the same meeting and track. A target that is itself
    /// joined is followed to the end of its chain, so no loop can form, and a chain that comes back to `speaker` is
    /// refused.
    static func merge(
        _ db: Database, meeting: String, speaker: String, into target: String?, createdAt: String
    ) throws -> String? {
        let row = try speakerRow(db, speaker: speaker, meeting: meeting)
        var wanted: String?
        if let target {
            let other = try speakerRow(db, speaker: target, meeting: meeting)
            guard target != speaker, (other["track"] as String) == (row["track"] as String) else {
                throw StoreError.invalidJournal
            }
            wanted = try end(db, of: target, meeting: meeting)
            guard wanted != speaker else { throw StoreError.invalidJournal }
        }
        let current: String? = row["merged_into"]
        guard current != wanted else { return nil }
        let edits = [Edit(kind: speakerKind, object: speaker, field: .mergedInto, before: current, after: wanted)]
        try write(db, edits)
        return try insert(
            db, meeting: meeting, key: wanted == nil ? "meeting.separateSpeaker" : "meeting.joinSpeakers",
            createdAt: createdAt, edits: edits)
    }

    /// Moves lines to a speaker, or to a new one of their track (`target` nil), and marks them as moved so a Redo
    /// applies the move again (D8). Every line must belong to `meeting` and to one track. Returns the change set and
    /// the speaker the lines now belong to, or nil when every line was already there.
    static func moveLines(
        _ db: Database, meeting: String, segmentIDs: [String], to target: String?, createdAt: String
    ) throws -> (changeSet: String, speaker: String)? {
        guard !segmentIDs.isEmpty else { return nil }
        var lines: [(id: String, speaker: String?, moved: Bool, track: String)] = []
        for id in Set(segmentIDs).sorted() {
            guard
                let row = try Row.fetchOne(
                    db,
                    sql: """
                        SELECT s.id,s.track,s.speaker_id,s.speaker_moved FROM transcript_segment s
                        JOIN meeting m ON m.id=s.meeting_id
                        WHERE s.id=? AND s.meeting_id=? AND m.trashed_at IS NULL AND s.pass='final'
                        """, arguments: [id, meeting])
            else { throw StoreError.invalidJournal }
            lines.append((row["id"], row["speaker_id"], (row["speaker_moved"] as Bool?) ?? false, row["track"]))
        }
        guard let track = lines.first?.track, lines.allSatisfy({ $0.track == track }) else {
            throw StoreError.invalidJournal
        }
        let speaker: String
        if let target {
            let row = try speakerRow(db, speaker: target, meeting: meeting)
            guard (row["track"] as String) == track else { throw StoreError.invalidJournal }
            speaker = try end(db, of: target, meeting: meeting)
            guard lines.contains(where: { $0.speaker != speaker || !$0.moved }) else { return nil }
        } else {
            speaker = try newSpeaker(db, meeting: meeting, track: track)
        }
        var edits: [Edit] = []
        for line in lines {
            if line.speaker != speaker {
                edits.append(
                    Edit(kind: lineKind, object: line.id, field: .speaker, before: line.speaker, after: speaker))
            }
            if !line.moved {
                edits.append(Edit(kind: lineKind, object: line.id, field: .moved, before: nil, after: flag))
            }
        }
        guard !edits.isEmpty else { return nil }
        try write(db, edits)
        let set = try insert(
            db, meeting: meeting, key: "meeting.moveSpeakerLines", createdAt: createdAt, edits: edits)
        return (set, speaker)
    }

    /// A new speaker of the track, numbered after the highest `ordinal` it has (D7). A speaker an Undo of a move left
    /// without lines, name or joins is taken again, so Redo, or a second New Speaker, does not skip a number.
    private static func newSpeaker(_ db: Database, meeting: String, track: String) throws -> String {
        let empty = try String.fetchOne(
            db,
            sql: """
                SELECT m.id FROM meeting_speaker m WHERE m.meeting_id=? AND m.track=? AND m.name IS NULL
                  AND m.person_id IS NULL AND m.is_owner=0 AND m.merged_into IS NULL
                  AND NOT EXISTS (SELECT 1 FROM transcript_segment s WHERE s.speaker_id=m.id)
                  AND NOT EXISTS (SELECT 1 FROM meeting_speaker j WHERE j.merged_into=m.id)
                ORDER BY m.ordinal,m.id LIMIT 1
                """, arguments: [meeting, track])
        if let empty { return empty }
        let id = LocalStore.newID()
        try db.execute(
            sql: """
                INSERT INTO meeting_speaker (id, meeting_id, track, ordinal) VALUES (
                  ?, ?, ?, (SELECT COALESCE(MAX(ordinal),0)+1 FROM meeting_speaker WHERE meeting_id=? AND track=?))
                """, arguments: [id, meeting, track, meeting, track])
        return id
    }

    /// The speaker a join chain ends at, following `merged_into` inside the meeting; a chain that loops stops where it
    /// started, which the callers refuse.
    private static func end(_ db: Database, of speaker: String, meeting: String) throws -> String {
        var current = speaker
        var seen: Set<String> = [speaker]
        while let next = try String.fetchOne(
            db, sql: "SELECT merged_into FROM meeting_speaker WHERE id=? AND meeting_id=?",
            arguments: [current, meeting]), seen.insert(next).inserted
        {
            current = next
        }
        return current
    }

    // MARK: Undo

    static func isSpeakerSet(_ db: Database, changeSetID: String) throws -> Bool {
        let kind = try String.fetchOne(
            db, sql: "SELECT object_kind FROM change_field WHERE change_set_id=? LIMIT 1", arguments: [changeSetID])
        return kind == speakerKind || kind == lineKind
    }

    /// Reverts one available set. A field that moved on since the set is kept, and so is one that can no longer go
    /// back beside what changed since (`fits`): sets can be undone out of order from another window.
    static func undo(_ db: Database, changeSetID: String, createdAt: String) throws -> UndoResult {
        let rows = try Row.fetchAll(
            db,
            sql: """
                SELECT object_kind,object_id,field_name,before_value,after_value FROM change_field
                WHERE change_set_id=? ORDER BY id
                """, arguments: [changeSetID])
        guard let first = rows.first else { throw StoreError.invalidJournal }
        let meeting = try owner(db, kind: first["object_kind"], object: first["object_id"])
        var applied: [Edit] = []
        var kept: [String] = []
        for row in rows {
            let object: String = row["object_id"]
            let kind: String = row["object_kind"]
            let before: String? = row["before_value"]
            let after: String? = row["after_value"]
            guard let field = Field(rawValue: row["field_name"]), field.kind == kind,
                try owner(db, kind: kind, object: object) == meeting
            else { throw StoreError.invalidJournal }
            if try current(db, kind: kind, object: object, field: field) == after {
                applied.append(Edit(kind: kind, object: object, field: field, before: after, after: before))
            } else if !kept.contains(object) {
                kept.append(object)
            }
        }
        for edit in applied where try !fits(db, edit, among: applied, meeting: meeting) {
            applied.removeAll { $0.object == edit.object && $0.field.names == edit.field.names }
            if !kept.contains(edit.object) { kept.append(edit.object) }
        }
        try write(db, applied)
        // One field row always links a speaker or a line, so a later delete tombstones this set too.
        var recorded = applied
        if recorded.isEmpty {
            recorded = [
                Edit(
                    kind: first["object_kind"], object: first["object_id"],
                    field: Field(rawValue: first["field_name"]) ?? .name, before: nil, after: nil)
            ]
        }
        let set = try insert(
            db, meeting: meeting, key: "meeting.speakersUndone", createdAt: createdAt, edits: recorded)
        try db.execute(sql: "UPDATE change_set SET undo_state='undone' WHERE id=?", arguments: [changeSetID])
        return UndoResult(changeSetID: changeSetID, state: .undone, keptFields: kept, recordedChangeSetID: set)
    }

    /// Whether the row can hold what an undo puts back: a speaker has one of a name, a person and the Me mark, a
    /// meeting has one Me, and a line or a join needs a speaker that is still there and does not lead back to itself.
    private static func fits(_ db: Database, _ edit: Edit, among edits: [Edit], meeting: String) throws -> Bool {
        guard let after = edit.after else { return true }
        switch edit.field {
        case .name, .person, .isMe:
            let held = try [Field.name, .person, .isMe].filter { field in
                if let other = edits.first(where: { $0.object == edit.object && $0.field == field }) {
                    return other.after != nil
                }
                return try current(db, kind: speakerKind, object: edit.object, field: field) != nil
            }
            guard held.count == 1 else { return false }
            guard edit.field == .isMe else { return true }
            let marked = try String.fetchAll(
                db, sql: "SELECT id FROM meeting_speaker WHERE meeting_id=? AND is_owner=1", arguments: [meeting])
            return marked.allSatisfy { id in
                edits.contains { $0.object == id && $0.field == .isMe && $0.after == nil }
            }
        case .mergedInto:
            return try owner(db, speaker: after) == meeting && end(db, of: after, meeting: meeting) != edit.object
        case .speaker:
            return try owner(db, speaker: after) == meeting
        case .moved:
            return true
        }
    }

    // MARK: Rows

    /// The flag a true `is_owner` or `speaker_moved` is journalled as.
    private static let flag = "1"

    private static func owner(_ db: Database, kind: String, object: String) throws -> String {
        let table = kind == speakerKind ? "meeting_speaker" : "transcript_segment"
        guard kind == speakerKind || kind == lineKind,
            let meeting = try String.fetchOne(
                db,
                sql: """
                    SELECT s.meeting_id FROM \(table) s JOIN meeting m ON m.id=s.meeting_id
                    WHERE s.id=? AND m.trashed_at IS NULL
                    """, arguments: [object])
        else { throw StoreError.invalidJournal }
        return meeting
    }

    /// The meeting of a speaker, or nil once it is gone.
    private static func owner(_ db: Database, speaker: String) throws -> String? {
        try String.fetchOne(db, sql: "SELECT meeting_id FROM meeting_speaker WHERE id=?", arguments: [speaker])
    }

    private static func speakerRow(_ db: Database, speaker: String, meeting: String) throws -> Row {
        guard
            let row = try Row.fetchOne(
                db,
                sql: """
                    SELECT s.track,s.name,s.person_id,s.is_owner,s.merged_into,m.in_person FROM meeting_speaker s
                    JOIN meeting m ON m.id=s.meeting_id
                    WHERE s.id=? AND s.meeting_id=? AND m.trashed_at IS NULL
                    """, arguments: [speaker, meeting])
        else { throw StoreError.invalidJournal }
        return row
    }

    private static func current(_ db: Database, kind: String, object: String, field: Field) throws -> String? {
        let table = kind == speakerKind ? "meeting_speaker" : "transcript_segment"
        guard
            let row = try Row.fetchOne(db, sql: "SELECT \(field.column) FROM \(table) WHERE id=?", arguments: [object])
        else { throw StoreError.invalidJournal }
        if field.isFlag { return (row[field.column] as Bool?) == true ? flag : nil }
        return row[field.column]
    }

    /// Applies the edits, clearing fields before setting any: `meeting_speaker`'s checks allow only one of a name, a
    /// person and the owner mark at a time, so an undo that puts a name back has to take the link off first.
    private static func write(_ db: Database, _ edits: [Edit]) throws {
        for edit in edits.filter({ $0.after == nil }) + edits.filter({ $0.after != nil }) {
            let table = edit.kind == speakerKind ? "meeting_speaker" : "transcript_segment"
            let value: (any DatabaseValueConvertible)? =
                edit.field.isFlag ? (edit.after == nil ? 0 : 1) : edit.after
            try db.execute(
                sql: "UPDATE \(table) SET \(edit.field.column)=? WHERE id=?", arguments: [value, edit.object])
            guard db.changesCount == 1 else { throw StoreError.invalidJournal }
            guard edit.kind == speakerKind, edit.field.names else { continue }
            // Only the owner names a speaker here, so a name, a link or the Me mark is theirs, and losing all three
            // leaves none.
            try db.execute(
                sql: """
                    UPDATE meeting_speaker SET named_by = CASE
                      WHEN name IS NOT NULL OR person_id IS NOT NULL OR is_owner=1 THEN ? ELSE NULL END
                    WHERE id=?
                    """, arguments: [MeetingSpeakerNamer.owner.rawValue, edit.object])
        }
    }

    private static func insert(
        _ db: Database, meeting: String, key: String, createdAt: String, edits: [Edit]
    ) throws -> String {
        let set = LocalStore.newID()
        try db.execute(
            sql: """
                INSERT INTO change_set(id,seq,created_at,author,turn_id,message_key,message_refs,undo_state,pin_until)
                VALUES (?,(SELECT COALESCE(MAX(seq),0)+1 FROM change_set),?,'owner',NULL,?,?,'available',NULL)
                """, arguments: [set, createdAt, key, "[{\"kind\":\"meeting\",\"id\":\"\(meeting)\"}]"])
        for edit in edits {
            try db.execute(
                sql: """
                    INSERT INTO change_field(id,change_set_id,object_kind,object_id,field_name,before_value,after_value)
                    VALUES (?,?,?,?,?,?,?)
                    """,
                arguments: [
                    LocalStore.newID(), set, edit.kind, edit.object, edit.field.rawValue, edit.before, edit.after,
                ])
        }
        return set
    }
}

extension MeetingSpeakerJournal.Field {
    /// The column the field stands for.
    var column: String {
        switch self {
        case .name: "name"
        case .person: "person_id"
        case .isMe: "is_owner"
        case .mergedInto: "merged_into"
        case .speaker: "speaker_id"
        case .moved: "speaker_moved"
        }
    }

    /// Stored as 0 or 1 and journalled as "1" or nothing.
    var isFlag: Bool { self == .isMe || self == .moved }

    /// Setting it names the speaker, so `named_by` follows it.
    var names: Bool { self == .name || self == .person || self == .isMe }

    /// Which object kind the field belongs to.
    var kind: String {
        switch self {
        case .speaker, .moved: MeetingSpeakerJournal.lineKind
        default: MeetingSpeakerJournal.speakerKind
        }
    }
}
