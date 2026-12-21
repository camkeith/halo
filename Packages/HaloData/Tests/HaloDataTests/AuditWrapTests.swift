import Foundation
import GRDB
import HaloCore
import Testing

@testable import HaloData

@Suite struct AuditWrapTests {
    /// A card of Ask that ends inside the fact, in a note whose lines are wrapped (as a pasted email is).
    @Test(arguments: [" ", "\n"], [false, true]) func aCutCardInAWrappedNote(breakChar: String, editsFirst: Bool)
        async throws
    {
        try await withAskStore { store, _ in
            let fact = "My brother was arrested in Lisbon"
            let id = try await store.save(fact, from: .typed(typed(fact)))
            let body =
                "We met the crew at noon and then we heard that my brother\(breakChar)was arrested in Lisbon on the way home and nobody knew"
            let note = try await store.createNote(title: "Week", body: body, at: askEpoch)
            let cards = [
                "We met the crew at noon and then we heard that my brother\(breakChar)was arrested",
                "was arrested in Lisbon on the way home and nobody knew",
            ]
            for card in cards { _ = try await store.auditCite("note", note, excerpt: card, title: "Week") }
            if editsFirst {
                try await store.commitNote(
                    id: note, title: "Week", body: "Other", author: .owner, at: askEpoch.addingTimeInterval(86_400))
            }
            let question = try await store.memoryForgetQuestion(id: id)
            try await store.forgetMemory(question, choices: Set(MemoryForgetChoice.allCases))
            let left = try await store.withDatabase { db in
                try String.fetchAll(db, sql: "SELECT excerpt FROM ask_source WHERE excerpt IS NOT NULL")
            }
            print(
                "W break \(breakChar == "\n" ? "newline" : "space"), edited first \(editsFirst): cards left \(left.map { $0.replacingOccurrences(of: "\n", with: "/") })"
            )
            #expect(left.isEmpty, "a card cut inside the fact keeps part of it")
        }
    }
}

extension LocalStore {
    /// A finished reply with one source card (memory-audit-run's helper).
    fileprivate func auditCite(_ kind: String, _ item: String, excerpt: String, title: String?) async throws -> String {
        let version = AskVersion(
            turnID: UUID().uuidString, ordinal: 1, text: "Who runs it?", sentAt: askEpoch, lookIn: askScope())
        try await createConversation(firstVersion: version, attachments: [], at: askEpoch)
        let reply = try await beginReply(versionID: version.id, at: askEpoch)
        try await registerAskMeetingInputs(replyID: reply, sources: [], previousReplies: [], memories: [])
        try await finishReply(
            id: reply, state: .done, text: "It is them.", modelID: nil, durationMs: 1,
            sources: [AskSourceRecord(number: 1, kind: kind, itemID: item, excerpt: excerpt, title: title)],
            at: askEpoch)
        return reply
    }
}
