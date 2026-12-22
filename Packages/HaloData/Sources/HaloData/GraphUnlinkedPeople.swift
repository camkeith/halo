import Foundation
import GRDB
import HaloCore

/// One place in a note that names someone the owner knows without linking to them.
public struct GraphUnlinkedPerson: Equatable, Sendable {
    public let owner: GraphOwnerIdentity
    /// Compare this version before writing: the range counts UTF-16 units of its body.
    public let versionID: String
    public let range: Range<Int>
    public let text: String
}

public struct GraphUnlinkedPeople: Equatable, Sendable {
    /// In the order of the text.
    public let people: [GraphUnlinkedPerson]
    /// The background pass has not finished this version, so more may follow.
    public let isPending: Bool
}

extension LocalStore {
    /// People and companies the current version of a note names. It reads what the background pass already matched, so
    /// code, links, HTML and front matter are left out the same way, and a one-word name counts only when the owner
    /// confirmed it. A shared name is a question for the Inbox, not a candidate.
    public func graphUnlinkedPeopleCandidates(noteID: String, scope: GraphEvidenceScope) async throws
        -> GraphUnlinkedPeople
    {
        guard scope.ownerIdentities, scope.notes.contains(noteID) else {
            return GraphUnlinkedPeople(people: [], isPending: false)
        }
        try Task.checkCancellation()
        let generation = try await vaultExportGeneration()
        let result = try await read { db in try GraphUnlinkedPeople.read(db, noteID: noteID) }
        try Task.checkCancellation()
        guard try await vaultExportGeneration() == generation else { throw StoreError.conflict }
        return result
    }
}

extension GraphUnlinkedPeople {
    fileprivate static func read(_ db: Database, noteID: String) throws -> Self {
        guard
            let version = try String.fetchOne(
                db, sql: "SELECT current_version_id FROM note WHERE id=? AND trashed_at IS NULL AND is_template=0",
                arguments: [noteID])
        else { return Self(people: [], isPending: false) }
        let isPending =
            try Bool.fetchOne(
                db,
                sql: """
                    SELECT EXISTS(SELECT 1 FROM graph_work WHERE kind='note' AND source_id=?1)
                      OR EXISTS(SELECT 1 FROM graph_note_seed WHERE after_id<?1)
                    """, arguments: [noteID]) == true
        let rows = try Row.fetchAll(
            db,
            sql: """
                SELECT DISTINCT e.node_key,m.start_utf16,m.end_utf16,ev.quote_hash
                FROM graph_membership m JOIN mention t ON t.member_id=m.id AND t.resolved=1
                JOIN entity e ON e.id=t.entity_id JOIN graph_edge_lineage g ON g.lineage_id=t.lineage_id
                JOIN edge_evidence ev ON ev.id=g.evidence_id
                WHERE m.kind='note' AND m.source_id=? AND m.revision=? ORDER BY m.start_utf16,m.end_utf16,e.node_key
                """, arguments: [noteID, version])
        guard !rows.isEmpty else { return Self(people: [], isPending: isPending) }
        // The save that writes a link and the pass that reads names run apart, so a passage can hold both.
        let linked = try Row.fetchAll(
            db,
            sql: """
                SELECT ev.span_start,ev.span_end FROM edge_evidence ev JOIN edge ON edge.id=ev.edge_id
                WHERE ev.episode_kind='note_version' AND ev.episode_id=? AND ev.span_start IS NOT NULL
                  AND ev.span_end>ev.span_start AND \(NoteGraph.authoredLink)
                """, arguments: [version]
        ).map { ($0["span_start"] as Int)..<($0["span_end"] as Int) }
        let key = NoteGraph.noteKey(noteID)
        let body = try SectionManifest.body(db, versionID: version)
        let roster = try GraphMentionRoster.load(db) { !Task.isCancelled }
        let answers = try GraphNameAnswers.load(db, source: key)
        let people = rows.compactMap { row -> GraphUnlinkedPerson? in
            let range: Range<Int> = row["start_utf16"]..<row["end_utf16"]
            guard let indices = Range(NSRange(range), in: body), let owner = roster.owners[row["node_key"]],
                !linked.contains(where: { $0.overlaps(range) })
            else { return nil }
            let text = String(body[indices])
            // The words may have been given to someone else since they were matched.
            guard GraphMentionRoster.quoteHash(text) == row["quote_hash"] as String?,
                roster.resolve(text, answers: answers, source: key) == .owner(owner.id)
            else { return nil }
            return GraphUnlinkedPerson(owner: owner, versionID: version, range: range, text: text)
        }
        return Self(people: people, isPending: isPending)
    }
}
