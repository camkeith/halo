import Foundation
import GRDB
import HaloCore
import Testing

@testable import HaloData

/// Marks of origin in the store (add-agent-memory D4, task 1.4).
@Suite struct MemoryOriginTests {
    private let spans = [
        AskInputSpan(0..<9, .typed), AskInputSpan(9..<14, .dictated, dictationID: "d"), AskInputSpan(14..<20, .outside),
    ]
    private let text = "Remember these words"

    @Test(arguments: [false, true]) func everyWayToSendKeepsItsMarks(startsReply: Bool) async throws {
        try await withAskStore { store, _ in
            let first = message(text, spans)
            let chat = try await store.createConversation(
                firstVersion: first, attachments: [], at: askEpoch, startsReply: startsReply)
            func kept(_ id: String) async throws -> [AskInputSpan]? {
                try await store.conversation(id: chat)?.version(id: id)?.origins
            }
            #expect(try await kept(first.id) == spans)
            let edit = AskVersion(
                turnID: first.turnID, ordinal: 2, text: text, origins: [spans[0]], sentAt: askEpoch, lookIn: askScope())
            try await store.addVersion(
                turnID: first.turnID, version: edit, attachments: [], select: true, startsReply: startsReply)
            #expect(try await kept(edit.id) == [spans[0]])
            let next = message(text, [spans[2]])
            try await store.appendTurn(
                conversationID: chat, parentVersionID: edit.id, version: next, attachments: [],
                startsReply: startsReply)
            #expect(try await kept(next.id) == [spans[2]])
            var history = try await store.observeAskHistory(chatID: chat).makeAsyncIterator()
            let newest = try #require(try await history.next()?.first)
            #expect(newest.text == text && newest.origins == [spans[2]], "Up brings them back")
        }
    }

    @Test func aMessageWithoutMarksIsUnknown() async throws {
        try await withAskStore { store, _ in
            let version = message(text)
            let chat = try await store.createConversation(firstVersion: version, attachments: [], at: askEpoch)
            #expect(try await store.conversation(id: chat)?.version(id: version.id)?.origins == [])
        }
    }

    @Test func marksThatDoNotFitStoreNothing() async throws {
        try await withAskStore { store, _ in
            for bad in [
                [AskInputSpan(0..<21, .typed)], [AskInputSpan(5..<5, .typed)],
                [AskInputSpan(0..<9, .typed), AskInputSpan(8..<12, .typed)],
                [AskInputSpan(9..<12, .typed), AskInputSpan(0..<9, .typed)], [AskInputSpan(-1..<4, .typed)],
            ] {
                await #expect(throws: StoreError.invalidText) {
                    try await store.createConversation(
                        firstVersion: message(text, bad), attachments: [], at: askEpoch)
                }
            }
            let chats = try await askCount(store, "ask_conversation")
            #expect(chats == 0)
        }
    }

    @Test func aBranchOfABranchKeepsMarksAndNamesTheFirstMessage() async throws {
        try await withAskStore { store, _ in
            let first = message(text, spans)
            try await store.createConversation(
                firstVersion: first, attachments: [], at: askEpoch, startsReply: true)
            var last = first.id
            for _ in 0..<2 {
                let chat = try await store.branchConversation(throughVersionID: last, at: askEpoch)
                let copy = try #require(try await store.conversation(id: chat)?.selectedPath().first)
                #expect(copy.origins == spans)
                last = copy.id
                let copied = last
                let root = try await store.withDatabase { db in
                    try String.fetchOne(
                        db, sql: "SELECT copied_from FROM ask_version WHERE id = ?", arguments: [copied])
                }
                #expect(root == first.id)
            }
        }
    }

    private func message(_ text: String, _ origins: [AskInputSpan] = []) -> AskVersion {
        AskVersion(
            turnID: UUID().uuidString, ordinal: 1, text: text, origins: origins, sentAt: askEpoch, lookIn: askScope())
    }
}
