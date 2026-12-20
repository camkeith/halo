import Foundation
import GRDB
import HaloCore
import Testing

@testable import HaloData

/// Audit only: builds a populated v44 library with the v44 code, at `AUDIT_V44_DIR`, and keeps it with its keys.
@Suite struct AuditV44Seed {
    @Test(.timeLimit(.minutes(3))) func seedAPopulatedV44Library() async throws {
        guard let dir = ProcessInfo.processInfo.environment["AUDIT_V44_DIR"] else { return }
        let support = URL(filePath: dir, directoryHint: .isDirectory)
        let root = StoreLocation.root(applicationSupport: support, bundleIdentifier: "io.github.camkeith.halo.dev")
        let keys = MemoryKeyStore()
        let store = LocalStore(root: root, keys: keys)
        try await store.open()
        #expect(try await store.migrationIdentifiers().last == "v44-agent-memory")
        let note = try await store.createNote(title: "Plan", body: "auditwren one", at: askEpoch)
        try await store.commitNote(id: note, title: "Plan", body: "auditwren two", author: .owner, at: askEpoch + 10)
        let other = try await store.createNote(title: "Other", body: "auditlark", at: askEpoch)
        try await store.trashNote(id: other, at: askEpoch + 20)
        try await store.createFolder(name: "Work", parentID: nil, at: askEpoch)
        let meeting = try await store.call("auditrook said yes")
        _ = try await store.insertDictation(rawText: "auditfinch", cleanedText: nil, bundleID: nil, createdAt: askEpoch)
        let fact = try await store.tell("Cameron leads Pier")
        _ = try await store.answer("Cameron does.", reading: [try await store.openVersion(fact)])
        _ = try await askChat(store, text: "Plain question")

        while try await store.advanceRetrievalBackfill(mayProceed: { true }) != .idle {}
        func reading(_ word: String, meetings: Bool) async throws -> String {
            let request = RetrievalLexicalQuery(
                query: .init(terms: [.init(text: word)]), notes: .all, meetings: meetings)
            let passage = try requireValue(try await store.retrievalLexicalPage(request).passages.first)
            let thread = AskThread.start(text: "Question \(word)", lookIn: askScope(), at: askEpoch)
            let version = try requireValue(thread.selectedPath().first)
            try await store.createConversation(id: thread.id, firstVersion: version, attachments: [], at: askEpoch)
            let reply = try await store.beginReply(versionID: version.id, at: askEpoch)
            try await store.registerAskRetrievalInputs(replyID: reply, citations: [1: passage.citation])
            try await store.updateReplyText(id: reply, text: "Partial")
            return reply
        }
        let settled = try await reading("auditwren", meetings: false)
        let bound = try requireValue(try await store.askRetrievalCitation(replyID: settled, number: 1))
        try await store.finishReply(
            id: settled, state: .done, text: "It says two.", modelID: nil, durationMs: 1, sources: [bound.source],
            at: askEpoch)
        let running = try await reading("auditrook", meetings: true)
        try await store.registerAskMeetingInputs(
            replyID: running,
            sources: [
                AskSourceRecord(number: 2, kind: "meeting", itemID: meeting, excerpt: "auditrook", meetingGeneration: 0)
            ], previousReplies: [])
        let counts = try await store.withDatabase { db in
            try Int.fetchOne(db, sql: "SELECT count(*) FROM ask_reply_retrieval_input") ?? 0
        }
        #expect(counts == 2)
        await store.close()
        // A full open with the v44 code runs its own upkeep (history thinning), so the next open only migrates.
        let again = LocalStore(root: root, keys: keys)
        try await again.open()
        await again.close()
        let saved: [String: String] = [
            "database": try requireValue(await keys.databaseKey()).base64EncodedString(),
            "audio": try requireValue(await keys.audioKey()).base64EncodedString(),
            "recovery": (await keys.recoverySecret())?.base64EncodedString() ?? "",
            "note": note, "meeting": meeting, "settled": settled, "running": running,
        ]
        try JSONEncoder().encode(saved).write(to: support.appending(path: "audit-seed.json"))
    }
}
