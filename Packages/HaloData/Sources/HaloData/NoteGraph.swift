import Foundation
import GRDB
import HaloCore

/// The rows a note's body implies: aliases, properties and their types, and layer A edges with evidence
/// (add-notes-editor D4, D6, D9). Everything here runs inside the caller's write transaction.
enum NoteGraph {
    static func noteKey(_ noteID: String) -> String { "note:\(noteID)" }
    static func attachmentKey(_ id: String) -> String { "attachment:\(id)" }
    static func ghostKey(_ titleKey: String) -> String { "ghost:\(titleKey)" }

    /// Rewrites the note's index rows from `input` and sets `indexed_at` to the current version's time. Edges are
    /// recorded and expired at that time, so As of reads follow the versions.
    static func write(_ db: Database, noteID: String, input: NoteIndexInput, author: String) throws {
        guard
            let note = try Row.fetchOne(
                db,
                sql: """
                    SELECT note.created_at, note.current_version_id, note_version.created_at AS version_at
                    FROM note LEFT JOIN note_version ON note_version.id = note.current_version_id
                    WHERE note.id = ?
                    """,
                arguments: [noteID])
        else { throw StoreError.invalidJournal }
        let versionID: String? = note["current_version_id"]
        let versionAt: String? = note["version_at"]
        let createdAt: String = note["created_at"]
        let instant = versionAt ?? createdAt
        try ensureNode(db, key: noteKey(noteID), kind: "note", noteID: noteID, label: nil, at: instant)
        let aliasKeys = try writeAliases(db, noteID: noteID, aliases: input.aliases)
        try writeProperties(db, noteID: noteID, properties: input.properties)
        try writeTags(db, noteID: noteID, paths: input.tagPaths, at: instant)
        let titleKey = try String.fetchOne(db, sql: "SELECT title_key FROM note WHERE id = ?", arguments: [noteID])
        for key in [titleKey ?? ""] + aliasKeys where !key.isEmpty {
            try adoptGhost(db, key: key, noteID: noteID)
        }
        try writeEdges(
            db, noteID: noteID, links: input.links, versionID: versionID, instant: instant, author: author)
        try db.execute(
            sql: "UPDATE note SET indexed_at = ? WHERE id = ? AND indexed_at IS NOT ?",
            arguments: [instant, noteID, instant])
    }

    // MARK: Aliases and properties

    private static func writeAliases(_ db: Database, noteID: String, aliases: [String]) throws -> [String] {
        try db.execute(sql: "DELETE FROM note_alias WHERE note_id = ?", arguments: [noteID])
        var keys: [String] = []
        for alias in aliases {
            let key = TitleKey.make(alias)
            guard !key.isEmpty, !keys.contains(key) else { continue }
            keys.append(key)
            try db.execute(
                sql: "INSERT INTO note_alias (note_id, alias, alias_key) VALUES (?, ?, ?)",
                arguments: [noteID, alias, key])
        }
        return keys
    }

    /// The first value of a new name sets its type; a later value never changes it (D4).
    private static func writeProperties(_ db: Database, noteID: String, properties: [IndexedProperty]) throws {
        try db.execute(sql: "DELETE FROM note_property WHERE note_id = ?", arguments: [noteID])
        var seen: Set<String> = []
        for property in properties where !property.nameKey.isEmpty {
            guard seen.insert(property.nameKey).inserted else { continue }
            try db.cachedStatement(sql: "INSERT INTO note_property (note_id, name_key) VALUES (?, ?)")
                .execute(arguments: [noteID, property.nameKey])
            try db.cachedStatement(sql: "INSERT OR IGNORE INTO property_type (name_key, name, type) VALUES (?, ?, ?)")
                .execute(arguments: [property.nameKey, property.name, property.inferredType.rawValue])
        }
        try pruneProperties(db)
    }

    /// Deletes `property_type` rows no note uses, and the journal rows that name them, so a removed or purged
    /// property name does not stay in the store.
    static func pruneProperties(_ db: Database) throws {
        let unused = try String.fetchAll(
            db,
            sql: """
                SELECT name_key FROM property_type
                WHERE NOT EXISTS (SELECT 1 FROM note_property WHERE note_property.name_key = property_type.name_key)
                """)
        guard !unused.isEmpty else { return }
        let marks = placeholders(unused.count)
        let arguments = StatementArguments(unused)
        try db.execute(sql: "DELETE FROM property_type WHERE name_key IN (\(marks))", arguments: arguments)
        try db.execute(
            sql: """
                UPDATE change_set SET undo_state = 'tombstone'
                WHERE id IN (
                  SELECT change_set_id FROM change_field
                  WHERE object_kind = 'property' AND object_id IN (\(marks))
                )
                """,
            arguments: arguments)
        try db.execute(
            sql: "DELETE FROM change_field WHERE object_kind = 'property' AND object_id IN (\(marks))",
            arguments: arguments)
    }

    // MARK: Tags

    /// Rebuilds the note's `note_tag` rows from its text (D13: the body is the source of truth), creating a `tag`
    /// row for a new path and pruning tags no note uses. A path Obsidian's rules reject is not indexed.
    private static func writeTags(_ db: Database, noteID: String, paths: [String], at instant: String) throws {
        var wanted: [String] = []
        for raw in paths {
            guard let path = try? Tags.validPath(raw) else { continue }
            let key = Tags.key(path)
            let id: String
            if let existing = try String.fetchOne(
                db.cachedStatement(sql: "SELECT id FROM tag WHERE path_key = ?"), arguments: [key])
            {
                id = existing
            } else {
                id = UUID().uuidString.lowercased()
                try db.execute(
                    sql: "INSERT INTO tag (id, path, path_key, created_at) VALUES (?, ?, ?, ?)",
                    arguments: [id, path, key, instant])
            }
            if !wanted.contains(id) { wanted.append(id) }
        }
        let current = try String.fetchAll(db, sql: "SELECT tag_id FROM note_tag WHERE note_id = ?", arguments: [noteID])
        for id in current where !wanted.contains(id) {
            try db.execute(sql: "DELETE FROM note_tag WHERE note_id = ? AND tag_id = ?", arguments: [noteID, id])
        }
        for id in wanted where !current.contains(id) {
            try db.execute(sql: "INSERT INTO note_tag (note_id, tag_id) VALUES (?, ?)", arguments: [noteID, id])
        }
        try pruneTags(db)
    }

    /// Deletes `tag` rows no note uses, trashed notes included, so a removed or purged tag path does not stay.
    static func pruneTags(_ db: Database) throws {
        try db.execute(
            sql: "DELETE FROM tag WHERE NOT EXISTS (SELECT 1 FROM note_tag WHERE note_tag.tag_id = tag.id)")
    }

    // MARK: Edges

    /// Other producers share layer A and may also use a note as an endpoint.
    static let authoredLink = """
        edge.layer = 'A' AND edge.src_key GLOB 'note:?*'
          AND (edge.type IN ('LINKS_TO', 'EMBEDS') OR edge.type GLOB 'PROPERTY:?*')
        """

    private struct Occurrence {
        var link: IndexedLink
        var taint: TaintLabel
    }

    static func writeEdges(
        _ db: Database, noteID: String, links: [IndexedLink], versionID: String?, instant: String, author: String
    ) throws {
        let source = noteKey(noteID)
        let runs = try TaintRuns.load(db, versionID: versionID)
        let imported = links.isEmpty ? [:] : try VaultImportProvenance.decisions(db, versionID: versionID)
        var resolved: [String: String] = [:]
        var order: [String] = []
        var desired: [String: (destination: String, type: String, first: IndexedLink, all: [Occurrence])] = [:]
        for link in links where !link.targetKey.isEmpty {
            let embed = link.kind == .embed
            let cacheKey = (embed ? "embed\u{0}" : "") + link.targetKey
            let destination: String
            let range = NSRange(location: link.start, length: link.end - link.start)
            if let decision = imported[range] {
                // A reviewed unresolved link never falls back to a title, alias, ghost or attachment name.
                if let id = decision.targetAttachmentID {
                    destination = attachmentKey(id)
                    try ensureNode(db, key: destination, kind: "attachment", noteID: nil, label: nil, at: instant)
                } else if let target = decision.targetNoteID {
                    destination = noteKey(target)
                } else {
                    continue
                }
            } else if let known = resolved[cacheKey] {
                destination = known
            } else {
                destination =
                    try (embed ? resolveAttachment(db, key: link.targetKey, at: instant) : nil)
                    ?? resolve(db, key: link.targetKey, text: link.targetText, at: instant)
                resolved[cacheKey] = destination
            }
            let id = destination + "\u{0}" + link.edgeType
            let occurrence = Occurrence(link: link, taint: taint(start: link.start, end: link.end, runs: runs))
            if desired[id] == nil {
                order.append(id)
                desired[id] = (destination, link.edgeType, link, [occurrence])
            } else {
                desired[id]?.all.append(occurrence)
            }
        }
        let live = try Row.fetchAll(
            db,
            sql: "SELECT id, dst_key, type FROM edge WHERE src_key = ? AND \(authoredLink) AND expired_at IS NULL",
            arguments: [source])
        var liveIDs: [String: String] = [:]
        for row in live {
            let edgeID: String = row["id"]
            let destination: String? = row["dst_key"]
            let type: String = row["type"]
            let id = (destination ?? "") + "\u{0}" + type
            if desired[id] == nil || liveIDs[id] != nil {
                try db.execute(sql: "UPDATE edge SET expired_at = ? WHERE id = ?", arguments: [instant, edgeID])
            } else {
                liveIDs[id] = edgeID
            }
        }
        if let versionID {
            // A reindex of the same version replaces its evidence instead of adding a second copy.
            try db.execute(
                sql: """
                    DELETE FROM edge_evidence
                    WHERE episode_kind = 'note_version' AND episode_id = ?
                      AND edge_id IN (SELECT id FROM edge WHERE src_key = ? AND \(authoredLink))
                    """,
                arguments: [versionID, source])
        }
        // One prepared statement for every occurrence: a long note has thousands (task 13.4's busy window).
        let insertEvidence = try db.cachedStatement(
            sql: """
                INSERT INTO edge_evidence (
                  id, edge_id, episode_kind, episode_id, span_start, span_end, anchor, observed_at, taint
                ) VALUES (?, ?, 'note_version', ?, ?, ?, ?, ?, ?)
                """)
        for id in order {
            guard let edge = desired[id] else { continue }
            let edgeID: String
            if let existing = liveIDs[id] {
                edgeID = existing
            } else {
                edgeID = LocalStore.newID()
                try db.execute(
                    sql: """
                        INSERT INTO edge (
                          id, src_key, dst_key, dst_text, dst_text_key, type, layer, recorded_at, status, author
                        ) VALUES (?, ?, ?, ?, ?, ?, 'A', ?, 'accepted', ?)
                        """,
                    arguments: [
                        edgeID, source, edge.destination, edge.first.targetText, edge.first.targetKey, edge.type,
                        instant, author,
                    ])
            }
            guard let versionID else { continue }
            for occurrence in edge.all {
                try insertEvidence.execute(arguments: [
                    LocalStore.newID(), edgeID, versionID, occurrence.link.start, occurrence.link.end,
                    occurrence.link.anchor, instant, occurrence.taint.rawValue,
                ])
            }
        }
        try deleteOrphanGhosts(db)
    }

    /// Title of a note not in Trash, then an alias of one (oldest note first), then a trashed note's title, then a
    /// ghost labelled with the text as first written (D9).
    static func resolve(_ db: Database, key: String, text: String, at instant: String) throws -> String {
        let queries = [
            "SELECT id FROM note WHERE title_key = ? AND trashed_at IS NULL ORDER BY created_at, id LIMIT 1",
            """
            SELECT note.id FROM note_alias JOIN note ON note.id = note_alias.note_id
            WHERE note_alias.alias_key = ? AND note.trashed_at IS NULL
            ORDER BY note.created_at, note.id LIMIT 1
            """,
            "SELECT id FROM note WHERE title_key = ? ORDER BY created_at, id LIMIT 1",
        ]
        for sql in queries {
            if let id = try String.fetchOne(db.cachedStatement(sql: sql), arguments: [key]) {
                try ensureNode(db, key: noteKey(id), kind: "note", noteID: id, label: nil, at: instant)
                return noteKey(id)
            }
        }
        let ghost = ghostKey(key)
        try ensureNode(db, key: ghost, kind: "ghost", noteID: nil, label: text, at: instant)
        return ghost
    }

    /// An embed names an attachment (D12) before a note: attachment names are unique library-wide by `TitleKey`.
    private static func resolveAttachment(_ db: Database, key: String, at instant: String) throws -> String? {
        guard let id = try String.fetchOne(db, sql: "SELECT id FROM attachment WHERE name_key = ?", arguments: [key])
        else { return nil }
        try ensureNode(db, key: attachmentKey(id), kind: "attachment", noteID: nil, label: nil, at: instant)
        return attachmentKey(id)
    }

    /// A new attachment takes over the ghost of its name, so an embed written before the file arrived resolves.
    static func adoptAttachment(_ db: Database, id: String, nameKey: String, at instant: String) throws {
        let ghost = ghostKey(nameKey)
        let embeds = try Bool.fetchOne(
            db,
            sql: "SELECT EXISTS (SELECT 1 FROM edge WHERE dst_key = ? AND type = 'EMBEDS' AND \(authoredLink))",
            arguments: [ghost])
        guard embeds == true else { return }
        let node = attachmentKey(id)
        try ensureNode(db, key: node, kind: "attachment", noteID: nil, label: nil, at: instant)
        try db.execute(
            sql: "UPDATE edge SET dst_key = ? WHERE dst_key = ? AND type = 'EMBEDS' AND \(authoredLink)",
            arguments: [node, ghost])
        try mergeLiveDuplicates(db, destination: node)
        try deleteOrphanGhosts(db)
    }

    private static func ensureNode(
        _ db: Database, key: String, kind: String, noteID: String?, label: String?, at instant: String
    ) throws {
        try db.cachedStatement(
            sql: "INSERT OR IGNORE INTO graph_node (key, kind, note_id, label, created_at) VALUES (?, ?, ?, ?, ?)"
        ).execute(arguments: [key, kind, noteID, label, instant])
    }

    /// Adopt authored links only. Other producers may still reference the ghost. A live edge that now repeats
    /// another live edge of its source gives that edge its evidence and goes.
    private static func adoptGhost(_ db: Database, key: String, noteID: String) throws {
        let ghost = ghostKey(key)
        guard
            try Bool.fetchOne(db, sql: "SELECT EXISTS (SELECT 1 FROM graph_node WHERE key = ?)", arguments: [ghost])
                == true
        else { return }
        let target = noteKey(noteID)
        try db.execute(
            sql: "UPDATE edge SET dst_key = ? WHERE dst_key = ? AND \(authoredLink)", arguments: [target, ghost])
        // writeEdges removes the ghost after all adoptions, if no producer still references it.
        try mergeLiveDuplicates(db, destination: target)
    }

    private static func mergeLiveDuplicates(_ db: Database, destination: String) throws {
        let rows = try Row.fetchAll(
            db,
            sql: """
                SELECT id, src_key, type FROM edge
                WHERE dst_key = ? AND \(authoredLink) AND expired_at IS NULL
                ORDER BY recorded_at, id
                """,
            arguments: [destination])
        var kept: [String: String] = [:]
        for row in rows {
            let id: String = row["id"]
            let source: String = row["src_key"]
            let type: String = row["type"]
            let pair = source + "\u{0}" + type
            if let keeper = kept[pair] {
                try db.execute(sql: "UPDATE edge_evidence SET edge_id = ? WHERE edge_id = ?", arguments: [keeper, id])
                try db.execute(sql: "DELETE FROM edge WHERE id = ?", arguments: [id])
            } else {
                kept[pair] = id
            }
        }
    }

    static func deleteOrphanGhosts(_ db: Database) throws {
        try db.execute(
            sql: """
                DELETE FROM graph_node
                WHERE kind = 'ghost' AND key GLOB 'ghost:*'
                  AND NOT EXISTS (SELECT 1 FROM edge WHERE edge.dst_key = graph_node.key)
                  AND NOT EXISTS (SELECT 1 FROM edge WHERE edge.src_key = graph_node.key)
                """)
    }

    /// The label of a span: first-party when every unit is, third-party when every unit is, otherwise mixed.
    static func taint(start: Int, end: Int, runs: [TaintRun]) -> TaintLabel {
        guard end > start else { return .firstParty }
        var labels: Set<TaintLabel> = []
        var covered = 0
        for run in runs where run.end > start && run.start < end {
            labels.insert(run.label)
            covered += min(run.end, end) - max(run.start, start)
        }
        if covered < end - start { labels.insert(.firstParty) }
        if labels.count == 1, let only = labels.first { return only }
        return labels.isEmpty ? .firstParty : .mixed
    }

    // MARK: History and purge

    /// Drops evidence whose version is gone, then expired edges left with no evidence, then ghosts left with no
    /// edge. `noteID` limits it to that note's edges; nil covers the library (after thinning).
    static func dropStaleEvidence(_ db: Database, noteID: String?) throws {
        let touched = try noteID.map { try referencedAttachments(db, noteID: $0) }
        let edgeScope = noteID == nil ? "" : "AND src_key = :source"
        let arguments: StatementArguments = noteID.map { ["source": noteKey($0)] } ?? [:]
        try db.execute(
            sql: """
                DELETE FROM edge_evidence
                WHERE episode_kind = 'note_version'
                  AND NOT EXISTS (SELECT 1 FROM note_version WHERE note_version.id = edge_evidence.episode_id)
                  AND edge_id IN (SELECT id FROM edge WHERE \(authoredLink) \(edgeScope))
                """,
            arguments: arguments)
        try db.execute(
            sql: """
                DELETE FROM edge
                WHERE \(authoredLink) AND expired_at IS NOT NULL
                  AND NOT EXISTS (SELECT 1 FROM edge_evidence WHERE edge_evidence.edge_id = edge.id)
                  \(edgeScope)
                """,
            arguments: arguments)
        try deleteOrphanGhosts(db)
        try deleteUnusedAttachments(db, noteID: noteID)
        if let touched { try deleteUnusedAttachments(db, ids: touched) }
    }

    /// Deletes the attachment rows (of one note, or of every note) that no live `EMBEDS` edge and no remaining
    /// evidence references (D9, D12), with their nodes. The files go after commit and the TRUNCATE checkpoint
    /// (`LocalStore.sweepAttachmentFiles`). Returns how many rows went.
    @discardableResult
    static func deleteUnusedAttachments(_ db: Database, noteID: String?) throws -> Int {
        let ids = try String.fetchAll(
            db,
            sql: """
                SELECT attachment.id FROM attachment
                WHERE (?1 IS NULL OR attachment.note_id = ?1)
                  AND NOT EXISTS (
                    SELECT 1 FROM edge
                    WHERE edge.dst_key = 'attachment:' || attachment.id
                      AND (
                        edge.expired_at IS NULL
                        OR EXISTS (SELECT 1 FROM edge_evidence WHERE edge_evidence.edge_id = edge.id)
                      )
                  )
                """,
            arguments: [noteID])
        var deleted = 0
        for id in ids where try !hasSidecar(db, id: id) {
            try deleteAttachmentRow(db, id: id)
            deleted += 1
        }
        return deleted
    }

    static func hasSidecar(_ db: Database, id: String) throws -> Bool {
        guard try db.tableExists("source_attachment") else { return false }
        return try Bool.fetchOne(
            db, sql: "SELECT EXISTS (SELECT 1 FROM source_attachment WHERE attachment_id = ? AND sidecar = 1)",
            arguments: [id]) == true
    }

    static func referencedAttachments(_ db: Database, noteID: String) throws -> Set<String> {
        try String.fetchSet(
            db,
            sql: """
                SELECT a.id FROM edge e JOIN attachment a ON e.dst_key = 'attachment:' || a.id
                WHERE e.src_key = ?
                """, arguments: [noteKey(noteID)])
    }

    static func rehomeAttachments(_ db: Database, noteID: String, excluding doomed: Set<String>) throws {
        var rows = try Row.fetchAll(
            db,
            sql: """
                SELECT a.id, n.id AS survivor FROM attachment a
                JOIN edge e ON e.dst_key = 'attachment:' || a.id
                JOIN graph_node g ON g.key = e.src_key JOIN note n ON n.id = g.note_id
                WHERE a.note_id = ?
                  AND (e.expired_at IS NULL OR EXISTS (
                    SELECT 1 FROM edge_evidence ev JOIN note_version v ON v.id = ev.episode_id
                    WHERE ev.edge_id = e.id AND ev.episode_kind = 'note_version' AND v.note_id = n.id
                  ))
                ORDER BY a.id, n.id
                """, arguments: [noteID])
        if try db.tableExists("source_attachment") {
            rows += try Row.fetchAll(
                db,
                sql: """
                    SELECT a.id, s.note_id AS survivor FROM attachment a
                    JOIN source_attachment s ON s.attachment_id = a.id
                    WHERE a.note_id = ? AND s.sidecar = 1 ORDER BY a.id, s.note_id
                    """, arguments: [noteID])
        }
        var transferred = Set<String>()
        for row in rows {
            let id: String = row["id"]
            let survivor: String = row["survivor"]
            guard !doomed.contains(survivor), transferred.insert(id).inserted else { continue }
            try db.execute(sql: "UPDATE attachment SET note_id = ? WHERE id = ?", arguments: [survivor, id])
        }
    }

    static func deleteUnusedAttachments(_ db: Database, ids: Set<String>) throws {
        for id in ids.sorted() {
            let unused = try Bool.fetchOne(
                db,
                sql: """
                    SELECT EXISTS (SELECT 1 FROM attachment WHERE id = ?) AND NOT EXISTS (
                      SELECT 1 FROM edge WHERE dst_key = ?
                        AND (expired_at IS NULL OR EXISTS (SELECT 1 FROM edge_evidence WHERE edge_id = edge.id))
                    )
                    """, arguments: [id, attachmentKey(id)])
            if unused == true, try !hasSidecar(db, id: id) { try deleteAttachmentRow(db, id: id) }
        }
    }

    /// The attachment row and its node. Edges still pointing at it become ghosts of their link text.
    static func deleteAttachmentRow(_ db: Database, id: String) throws {
        try orphan(db, node: attachmentKey(id))
        try db.execute(sql: "DELETE FROM attachment WHERE id = ?", arguments: [id])
    }

    /// Removes the note's outgoing edges, points incoming edges at ghosts built from their stored link text, and
    /// drops the note's aliases, properties, tag memberships, attachments and node, pruning what no note uses any
    /// more. Runs before the note row is deleted.
    static func purge(_ db: Database, noteID: String) throws {
        let node = noteKey(noteID)
        try db.execute(
            sql:
                "DELETE FROM edge_evidence WHERE edge_id IN (SELECT id FROM edge WHERE src_key = ? AND \(authoredLink))",
            arguments: [node])
        try db.execute(sql: "DELETE FROM edge WHERE src_key = ? AND \(authoredLink)", arguments: [node])
        for id in try String.fetchAll(db, sql: "SELECT id FROM attachment WHERE note_id = ?", arguments: [noteID]) {
            try deleteAttachmentRow(db, id: id)
        }
        try orphan(db, node: node)
        try db.execute(sql: "DELETE FROM note_alias WHERE note_id = ?", arguments: [noteID])
        try db.execute(sql: "DELETE FROM note_property WHERE note_id = ?", arguments: [noteID])
        try pruneProperties(db)
        // The note's memberships go first; its row's delete would cascade them only after this handler.
        try db.execute(sql: "DELETE FROM note_tag WHERE note_id = ?", arguments: [noteID])
        try pruneTags(db)
    }

    /// Points authored links at a ghost built from their stored link text, then deletes the node.
    private static func orphan(_ db: Database, node: String) throws {
        try GraphLifecycle.removeNoteEndpoint(db, key: node)
        let incoming = try Row.fetchAll(
            db,
            sql: """
                SELECT id, dst_text, dst_text_key, recorded_at FROM edge WHERE dst_key = ? AND \(authoredLink)
                """, arguments: [node])
        for row in incoming {
            let id: String = row["id"]
            let text: String = row["dst_text"] ?? ""
            let key: String = row["dst_text_key"] ?? TitleKey.make(text)
            let recordedAt: String = row["recorded_at"]
            let ghost = ghostKey(key)
            try ensureNode(db, key: ghost, kind: "ghost", noteID: nil, label: text, at: recordedAt)
            try db.execute(sql: "UPDATE edge SET dst_key = ? WHERE id = ?", arguments: [ghost, id])
        }
        try db.execute(sql: "DELETE FROM graph_node WHERE key = ?", arguments: [node])
        try deleteOrphanGhosts(db)
    }

    // MARK: Reads

    /// Layer A links of the note at `instant` (nil is now), one row per occurrence in the latest evidence at or
    /// before that instant. Backlinks leave out sources in Trash; outgoing links keep every target, ghosts included.
    static func links(_ db: Database, noteID: String, asOf instant: String?, incoming: Bool) throws -> [NoteLinkRow] {
        let node = noteKey(noteID)
        let at = instant ?? StoreTime.forever
        let live =
            instant == nil
            ? "edge.expired_at IS NULL"
            : "edge.recorded_at <= :at AND (edge.expired_at IS NULL OR edge.expired_at > :at)"
        let match = incoming ? "edge.dst_key = :node" : "edge.src_key = :node"
        let other = incoming ? "edge.src_key" : "edge.dst_key"
        let rows = try Row.fetchAll(
            db,
            sql: """
                SELECT edge.id, edge.src_key, edge.dst_key, edge.dst_text, edge.type, other.id AS other_id,
                  other.title AS other_title, other.trashed_at AS other_trashed
                FROM edge
                LEFT JOIN graph_node ON graph_node.key = \(other)
                LEFT JOIN note AS other ON other.id = graph_node.note_id
                WHERE \(match) AND \(authoredLink) AND \(live)
                ORDER BY edge.recorded_at, edge.id
                """,
            arguments: ["node": node, "at": at])
        var result: [NoteLinkRow] = []
        for row in rows {
            let edgeID: String = row["id"]
            let sourceKey: String = row["src_key"]
            let destinationKey: String? = row["dst_key"]
            let otherID: String? = row["other_id"]
            let otherTrashed: String? = row["other_trashed"]
            if incoming, otherID == nil || otherTrashed != nil { continue }
            let sourceID = String(sourceKey.dropFirst("note:".count))
            let targetID = destinationKey.flatMap { $0.hasPrefix("note:") ? String($0.dropFirst(5)) : nil }
            let base = NoteLinkRow(
                sourceNoteID: sourceID, targetNoteID: targetID, targetText: row["dst_text"] ?? "", type: row["type"],
                anchor: nil, spanStart: nil, spanEnd: nil, title: row["other_title"],
                targetIsAttachment: destinationKey?.hasPrefix("attachment:") == true)
            let evidence = try Row.fetchAll(
                db,
                sql: """
                    SELECT span_start, span_end, anchor FROM edge_evidence
                    WHERE edge_id = :edge AND episode_id = (
                      SELECT episode_id FROM edge_evidence
                      WHERE edge_id = :edge AND observed_at <= :at
                      ORDER BY observed_at DESC, rowid DESC LIMIT 1
                    )
                    ORDER BY span_start, rowid
                    """,
                arguments: ["edge": edgeID, "at": at])
            if evidence.isEmpty {
                result.append(base)
                continue
            }
            for occurrence in evidence {
                var row = base
                row.spanStart = occurrence["span_start"]
                row.spanEnd = occurrence["span_end"]
                row.anchor = occurrence["anchor"]
                result.append(row)
            }
        }
        // Outgoing links read in source order; backlinks keep the order their edges were recorded.
        if !incoming {
            let indexed = result.enumerated().sorted { lhs, rhs in
                (lhs.element.spanStart ?? Int.max, lhs.offset) < (rhs.element.spanStart ?? Int.max, rhs.offset)
            }
            return indexed.map(\.element)
        }
        return result
    }

    static func placeholders(_ count: Int) -> String {
        Array(repeating: "?", count: count).joined(separator: ", ")
    }
}

/// Keeps the graph true when a note is purged or loses history (D9). Registered at open after the journal handler.
struct GraphDerivedData: DerivedDataHandler {
    let kind = "graph"

    func apply(event: DerivedDataEvent, noteID: String, db: Database) throws {
        switch event {
        case .purge:
            try NoteGraph.purge(db, noteID: noteID)
        case .removeHistory:
            try NoteGraph.dropStaleEvidence(db, noteID: noteID)
        }
    }
}
