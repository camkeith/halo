import Foundation
import HaloCore
import Testing

@testable import HaloData

@Suite struct AskRetentionTests {
    private let day: TimeInterval = 86_400

    @Test func foreverKeepsEveryChat() async throws {
        try await withAskStore { store, _ in
            try await askChat(store, text: "ancient", at: askEpoch)
            let now = askEpoch.addingTimeInterval(5_000 * day)
            #expect(try await store.askRetentionPreview(keepDays: nil, at: now) == 0)
            #expect(try await store.applyAskRetention(keepDays: nil, at: now) == 0)
            #expect(try await store.recentConversations(limit: 5).count == 1)
        }
    }

    @Test func chatsPastTheWindowAreDeletedWithoutTrash() async throws {
        try await withAskStore { store, fixture in
            let shared = askDraft("shared")
            let solo = askDraft("solo")
            let old = try await askChat(store, text: "old", drafts: [(shared, "s.txt"), (solo, "o.txt")], at: askEpoch)
            let trashedOld = try await askChat(store, text: "old trashed", at: askEpoch)
            try await store.trashConversation(id: trashedOld.id, at: askEpoch.addingTimeInterval(day))
            // Created long ago, but active recently: its last activity keeps it.
            var active = try await askChat(store, text: "active", drafts: [(shared, "s.txt")], at: askEpoch)
            let first = try #require(active.selectedPath().first)
            let follow = active.append(
                text: "still here", lookIn: askScope(), at: askEpoch.addingTimeInterval(80 * day))
            try await store.appendTurn(
                conversationID: active.id, parentVersionID: first.id, version: follow, attachments: [])
            let now = askEpoch.addingTimeInterval(100 * day)

            #expect(try await store.askRetentionPreview(keepDays: 90, at: now) == 2)
            #expect(try await store.recentConversations(limit: 5).count == 2)
            #expect(try await store.applyAskRetention(keepDays: 90, at: now) == 2)
            #expect(try await store.conversation(id: old.id) == nil)
            #expect(try await store.conversation(id: trashedOld.id) == nil)
            #expect(try await store.trashRows().isEmpty)
            active = try #require(try await store.conversation(id: active.id))
            #expect(active.selectedPath().count == 2)
            #expect(try await store.blob(hash: solo.hash) == nil)
            #expect(try await store.blobData(hash: shared.hash) == Data("shared".utf8))
            #expect(attachmentFiles(fixture).count == 1)
            #expect(try await store.askRetentionPreview(keepDays: 90, at: now) == 0)
            #expect(try await store.applyAskRetention(keepDays: 10, at: now) == 1)
        }
    }

    @Test func theRetentionLineCarriesACountOnly() {
        #expect(AskLogLine.retention(chats: 12) == "ask retention chats=12")
    }
}
