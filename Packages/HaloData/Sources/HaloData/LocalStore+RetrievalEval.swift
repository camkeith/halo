import Foundation
import GRDB
import HaloCore

/// One of the owner's questions about their own library, with the items that answer it (add-context-retrieval O2).
public struct RetrievalEvalQuestion: Equatable, Sendable {
    public struct Evidence: Hashable, Sendable {
        /// A note, a meeting or a dictation.
        public let kind: SearchScope
        public let id: String

        public init(kind: SearchScope, id: String) {
            self.kind = kind
            self.id = id
        }
    }

    public let id: String
    public let prompt: String
    public let evidence: Set<Evidence>
}

public enum RetrievalEvalVariant: String, CaseIterable, Sendable { case words, hybrid }

extension LocalStore {
    /// Keeps a question in the encrypted library. Evidence that is gone or in Trash is refused.
    @discardableResult
    public func addRetrievalQuestion(
        _ prompt: String, evidence: Set<RetrievalEvalQuestion.Evidence>, at time: Date
    ) async throws -> String {
        let prompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty, !evidence.isEmpty else { throw StoreError.invalidQuery }
        let id = UUID().uuidString
        try await exclusive {
            try await self.write { db in
                try db.execute(
                    sql: "INSERT INTO retrieval_eval_question VALUES (?, ?, ?)",
                    arguments: [id, prompt, StoreTime.string(from: time)])
                for item in evidence {
                    guard let source = RetrievalEval.sources[item.kind],
                        try Bool.fetchOne(
                            db, sql: "SELECT 1 FROM \(source.table) WHERE id = ? AND \(source.live)",
                            arguments: [item.id])
                            == true
                    else { throw StoreError.invalidQuery }
                    try db.execute(
                        sql: "INSERT INTO retrieval_eval_evidence (question_id, \(source.table)_id) VALUES (?, ?)",
                        arguments: [id, item.id])
                }
            }
        }
        return id
    }

    /// The questions that can be asked now, oldest first, and how many cannot because evidence of theirs is in Trash.
    public func retrievalQuestions() async throws -> (ready: [RetrievalEvalQuestion], waiting: Int) {
        try await read { db in
            let rows = try Row.fetchAll(
                db, sql: "SELECT id, prompt FROM retrieval_eval_question ORDER BY created_at, id")
            var ready: [RetrievalEvalQuestion] = []
            for row in rows {
                let id: String = row["id"]
                var evidence: Set<RetrievalEvalQuestion.Evidence> = []
                var isLive = true
                for (kind, source) in RetrievalEval.sources {
                    for item in try Row.fetchAll(
                        db,
                        sql: """
                            SELECT item.id, (\(source.live)) AS is_live FROM retrieval_eval_evidence
                            JOIN \(source.table) AS item ON item.id = \(source.table)_id WHERE question_id = ?
                            """, arguments: [id])
                    {
                        evidence.insert(.init(kind: kind, id: item["id"]))
                        if item["is_live"] as Int != 1 { isLive = false }
                    }
                }
                if isLive { ready.append(.init(id: id, prompt: row["prompt"], evidence: evidence)) }
            }
            return (ready, rows.count - ready.count)
        }
    }

    /// Keeps where each question's first right passage stood. A question that was erased during the run is left out.
    public func saveRetrievalResults(
        run: String, variant: RetrievalEvalVariant, ranks: [String: Int?], at time: Date
    ) async throws {
        try await exclusive {
            try await self.write { db in
                for (question, rank) in ranks {
                    try db.execute(
                        sql: """
                            INSERT INTO retrieval_eval_result (run_id, question_id, variant, rank, ran_at)
                            SELECT ?, id, ?, ?, ? FROM retrieval_eval_question WHERE id = ?
                            """, arguments: [run, variant.rawValue, rank, StoreTime.string(from: time), question])
                }
            }
        }
    }

    /// The kept places of one run, by question.
    public func retrievalResults(run: String, variant: RetrievalEvalVariant) async throws -> [String: Int?] {
        try await read { db in
            try Dictionary(
                uniqueKeysWithValues: Row.fetchAll(
                    db, sql: "SELECT question_id, rank FROM retrieval_eval_result WHERE run_id = ? AND variant = ?",
                    arguments: [run, variant.rawValue]
                ).map { ($0["question_id"], $0["rank"]) })
        }
    }
}

enum RetrievalEval {
    /// Where each kind of evidence is, and when Ask may read it.
    static let sources: [SearchScope: (table: String, live: String)] = [
        .note: ("note", "trashed_at IS NULL AND is_template = 0"),
        .meeting: ("meeting", "trashed_at IS NULL AND state = 'done'"),
        .dictation: ("dictation", "trashed_at IS NULL AND state = 'done'"),
    ]

    /// Forget erases a question that says a forgotten memory, or comes close to it.
    static func forget(_ db: Database, words: [String]) throws {
        guard !words.isEmpty else { return }
        let mentions = MemoryMentions(words)
        for row in try Row.fetchAll(db, sql: "SELECT id, prompt FROM retrieval_eval_question")
        where mentions.matches(row["prompt"]) {
            try db.execute(sql: "DELETE FROM retrieval_eval_question WHERE id = ?", arguments: [row["id"] as String])
        }
    }
}

/// Removing a note's history can remove what a question asks about, so its questions go too. A purge takes them with the
/// note's row.
struct RetrievalEvalDerivedData: DerivedDataHandler {
    let kind = "retrieval-eval"

    func apply(event: DerivedDataEvent, noteID: String, db: Database) throws {
        try db.execute(
            sql: """
                DELETE FROM retrieval_eval_question
                WHERE id IN (SELECT question_id FROM retrieval_eval_evidence WHERE note_id = ?)
                """, arguments: [noteID])
    }
}
