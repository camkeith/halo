import Foundation
import GRDB

/// Who is named together in one note version or one meeting. A projection of the mentions beside it, written in the
/// transaction of a note's mentions and after a meeting's last block, and safe to rebuild. It ranks nothing and no state
/// is read from it (add-knowledge-graph D1, O2).
enum GraphCooccurrence {
    /// At most 190 pairs for one episode. A reader can tell a cut episode from a whole one: it has more people and
    /// companies in `mention` than this.
    static let entityLimit = 20

    private struct Named {
        let entity: String
        let mention: String
        let member: String
        var count: Int
    }

    /// Pairs the people and companies this episode names now, the most often named first.
    static func rebuild(
        _ db: Database, source: GraphEvidenceLocation.Source, roster: GraphMentionRoster, answers: GraphNameAnswers
    ) throws {
        let kind: String
        let episode: String
        let revision: String
        switch source {
        case .note(let id, let version, _): (kind, episode, revision) = ("note", id, version)
        case .meeting(let id, let number, _, _): (kind, episode, revision) = ("meeting", id, String(number))
        case .owner, .calendar: throw StoreError.invalidText
        }
        if kind == "meeting" {
            // Only the current transcript can be cited. Older note versions still can.
            try db.execute(
                sql: "DELETE FROM cooccur_event WHERE kind='meeting' AND episode=? AND revision<>?",
                arguments: [episode, revision])
        }
        let named = try salient(
            db, kind: kind, episode: episode, revision: revision, roster: roster, answers: answers)
        var wanted: [String: (Named, Named)] = [:]
        for (index, left) in named.enumerated() {
            for right in named.dropFirst(index + 1) {
                let pair = left.entity < right.entity ? (left, right) : (right, left)
                wanted["\(pair.0.entity) \(pair.1.entity)"] = pair
            }
        }
        for row in try Row.fetchAll(
            db, sql: "SELECT lhs,rhs FROM cooccur_event WHERE kind=? AND episode=? AND revision=?",
            arguments: [kind, episode, revision])
        {
            let lhs: String = row["lhs"]
            let rhs: String = row["rhs"]
            // A pair that still holds keeps its row and its two mentions.
            if wanted.removeValue(forKey: "\(lhs) \(rhs)") != nil { continue }
            try db.execute(
                sql: "DELETE FROM cooccur_event WHERE kind=? AND episode=? AND revision=? AND lhs=? AND rhs=?",
                arguments: [kind, episode, revision, lhs, rhs])
        }
        for (left, right) in wanted.values {
            try db.execute(
                sql: """
                    INSERT INTO cooccur_event(kind,episode,revision,lhs,rhs,lhs_mention,rhs_mention,lhs_member,rhs_member)
                    VALUES (?,?,?,?,?,?,?,?,?)
                    """,
                arguments: [
                    kind, episode, revision, left.entity, right.entity, left.mention, right.mention, left.member,
                    right.member,
                ])
        }
    }

    /// The membership's revision is part of a pair's key, so its pairs go before it moves to a new transcript.
    static func release(_ db: Database, member: String) throws {
        try db.execute(
            sql: """
                DELETE FROM cooccur_event WHERE lhs_mention IN (SELECT id FROM mention WHERE member_id=?1)
                  OR rhs_mention IN (SELECT id FROM mention WHERE member_id=?1)
                """, arguments: [member])
    }

    /// Mentions whose words still mean the person they were linked to: a name that was taken back, merged away or
    /// answered otherwise pairs nobody. Each one keeps its first place in the episode.
    private static func salient(
        _ db: Database, kind: String, episode: String, revision: String, roster: GraphMentionRoster,
        answers: GraphNameAnswers
    ) throws -> [Named] {
        let rows = try Row.fetchCursor(
            db,
            sql: """
                SELECT t.id,t.member_id,t.entity_id,e.node_key,m.block_id,m.start_utf16,m.end_utf16,ev.quote_hash
                FROM graph_membership m JOIN mention t ON t.member_id=m.id AND t.resolved=1
                JOIN entity e ON e.id=t.entity_id
                JOIN graph_edge_lineage g ON g.lineage_id=t.lineage_id JOIN edge_evidence ev ON ev.id=g.evidence_id
                WHERE m.kind=? AND m.source_id=? AND m.revision=? ORDER BY m.block_id,m.start_utf16,t.id
                """, arguments: [kind, episode, revision])
        var body: String?
        var valid: [String: Bool] = [:]
        var named: [String: Named] = [:]
        while let row = try rows.next() {
            let node: String = row["node_key"]
            guard roster.owners[node] != nil else { continue }
            // The same words name the same person everywhere in one episode, so each spelling is read once.
            let spelling = "\(node) \(row["quote_hash"] as String? ?? "")"
            if valid[spelling] == nil {
                let text: String?
                if let block: String = row["block_id"] {
                    text = try String.fetchOne(
                        db, sql: "SELECT text FROM transcript_segment WHERE id=? AND meeting_id=?",
                        arguments: [block, episode])
                } else {
                    if body == nil { body = try SectionManifest.body(db, versionID: revision) }
                    text = body
                }
                let range = NSRange(row["start_utf16"] as Int..<(row["end_utf16"] as Int))
                let words = text.flatMap { text in Range(range, in: text).map { String(text[$0]) } }
                valid[spelling] =
                    words.map { roster.resolve($0, answers: answers, source: "\(kind):\(episode)") == .owner(node) }
                    ?? false
            }
            guard valid[spelling] == true else { continue }
            let entity: String = row["entity_id"]
            named[
                entity, default: Named(entity: entity, mention: row["id"], member: row["member_id"], count: 0)
            ].count += 1
        }
        return Array(
            named.values.sorted { $0.count == $1.count ? $0.entity < $1.entity : $0.count > $1.count }
                .prefix(entityLimit))
    }
}
