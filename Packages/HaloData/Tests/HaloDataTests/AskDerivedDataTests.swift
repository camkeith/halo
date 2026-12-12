import Foundation
import GRDB
import HaloCore
import Testing

@testable import HaloData

@Suite struct AskDerivedDataTests {
    /// A finished chat whose reply cites `items` as sources 1, 2, ...
    private func citingChat(_ store: LocalStore, items: [(kind: String, id: String)]) async throws -> AskThread {
        let thread = AskThread.start(text: "what did I say", lookIn: askScope(), at: askEpoch)
        let version = try #require(thread.selectedPath().first)
        try await store.createConversation(id: thread.id, firstVersion: version, attachments: [], at: askEpoch)
        let reply = try await store.beginReply(versionID: version.id, at: askEpoch)
        let sources = items.enumerated().map { index, item in
            AskSourceRecord(
                number: index + 1, kind: item.kind, itemID: item.id, spanStart: 0, spanEnd: 5,
                excerpt: "cited words \(index)", title: "Source \(index)", itemDate: askEpoch)
        }
        try await store.finishReply(
            id: reply, state: .done, text: "You said it [1].", modelID: nil, durationMs: 5, sources: sources,
            at: askEpoch)
        return thread
    }

    private func sources(_ store: LocalStore, _ thread: AskThread) async throws -> [AskSourceRecord] {
        let version = try #require(thread.selectedPath().first)
        return try #require(try await store.replyDetails(conversationID: thread.id)[version.id]).sources
    }

    @Test func deletingACitedDictationRemovesItsExcerpt() async throws {
        try await withAskStore { store, _ in
            let dictation = try await store.insertDictation(
                rawText: "cited words", cleanedText: nil, bundleID: nil, createdAt: askEpoch)
            let other = try await store.insertDictation(
                rawText: "other words", cleanedText: nil, bundleID: nil, createdAt: askEpoch)
            let chat = try await citingChat(store, items: [("dictation", dictation), ("dictation", other)])
            #expect(try await sources(store, chat).map(\.excerptRemoved) == [false, false])

            try await store.deleteDictation(id: dictation)
            let after = try await sources(store, chat)
            #expect(after[0].excerpt == nil)
            #expect(after[0].title == nil)
            #expect(after[0].excerptRemoved)
            #expect(after[1].excerpt == "cited words 1")
            #expect(after[1].excerptRemoved == false)
            let stored = try await store.withDatabase { db in
                try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM ask_source WHERE excerpt = 'cited words 0'")
            }
            #expect(stored == 0)
            // The reply, written by Halo, stays.
            let reply = try await store.conversation(id: chat.id)?.selectedPath().first?.reply?.text
            #expect(reply == "You said it [1].")
        }
    }

    enum ChatPurge: CaseIterable {
        case deleteNow, emptyTrash, retention
    }

    @Test(arguments: ChatPurge.allCases)
    func purgingACitedChatRemovesSavedAndInFlightExcerpts(_ purge: ChatPurge) async throws {
        try await withAskStore { store, fixture in
            let old = askEpoch.addingTimeInterval(-31 * 86_400)
            let cited = try await askChat(store, text: "old chat", at: old)
            let neighbor = try await askChat(store, text: "neighboring chat")
            let items = [("chat", cited.id), ("chat", neighbor.id)]
            let dependent = try await citingChat(store, items: items)
            let original = try await sources(store, dependent)
            try #require(original.count == 2)
            #expect(original.allSatisfy { !$0.excerptRemoved && $0.excerpt != nil })

            let pending = AskThread.start(text: "another question", lookIn: askScope(), at: askEpoch)
            let version = try #require(pending.selectedPath().first)
            try await store.createConversation(id: pending.id, firstVersion: version, attachments: [], at: askEpoch)
            let reply = try await store.beginReply(versionID: version.id, at: askEpoch)
            switch purge {
            case .deleteNow:
                try await store.deleteConversationNow(id: cited.id)
            case .emptyTrash:
                try await store.trashConversation(id: cited.id, at: askEpoch)
                #expect(try await sources(store, dependent) == original)
                try await store.emptyTrash()
            case .retention:
                #expect(try await store.applyAskRetention(keepDays: 30, at: askEpoch) == 1)
            }
            #expect(try await store.conversation(id: cited.id) == nil)

            let removed = AskSourceRecord(number: 1, kind: "chat", itemID: cited.id, excerptRemoved: true)
            let expected = [removed, original[1]]
            var rechecked = try await store.observeAskSources(original).makeAsyncIterator()
            #expect(try await rechecked.next() == expected)
            try await store.finishReply(
                id: reply, state: .done, text: "A reply [1, 2].", modelID: nil, durationMs: 5, sources: original,
                at: askEpoch)

            await store.close()
            let reopened = fixture.store()
            try await reopened.open()
            #expect(try await sources(reopened, dependent) == expected)
            #expect(try await sources(reopened, pending) == expected)
            let savedAnswer = try await reopened.conversation(id: dependent.id)?.selectedPath().first?.reply?.text
            #expect(savedAnswer == "You said it [1].")
            await reopened.close()
        }
    }

    @Test func anExpiredDictationAndADeletedMeetingRemoveTheirExcerpts() async throws {
        try await withAskStore { store, _ in
            let dictation = try await store.insertDictation(
                rawText: "short lived", cleanedText: nil, bundleID: nil, createdAt: askEpoch)
            let meeting = try await store.insertMeeting(title: "Standup", createdAt: askEpoch)
            let chat = try await citingChat(store, items: [("dictation", dictation), ("meeting", meeting)])
            try await store.runRetention(at: askEpoch.addingTimeInterval(31 * 86_400))
            try await store.withWrite { db in
                try db.execute(sql: "DELETE FROM meeting WHERE id = ?", arguments: [meeting])
            }
            #expect(try await sources(store, chat).map(\.excerptRemoved) == [true, true])
        }
    }

    @Test func aPurgedNoteClearsItsExcerptAndRemovingHistoryDoesNot() async throws {
        try await withAskStore { store, _ in
            let note = try await store.insertNote(title: "Plan", body: "cited words", createdAt: askEpoch)
            try await store.commitNote(
                id: note, title: "Plan", body: "cited words, edited", author: .owner, at: askEpoch)
            let chat = try await citingChat(store, items: [("note", note)])
            try await store.removeNoteHistory(id: note)
            #expect(try await sources(store, chat).first?.excerptRemoved == false)
            try await store.deleteNoteNow(id: note)
            let source = try #require(try await sources(store, chat).first)
            #expect(source.excerptRemoved)
            #expect(source.excerpt == nil)
        }
    }

    @Test(.timeLimit(.minutes(1))) func finishingAReplyCannotRestoreSourcesPurgedDuringInference() async throws {
        try await withAskStore { store, _ in
            let dictation = try await store.insertDictation(
                rawText: "short lived", cleanedText: nil, bundleID: nil, createdAt: askEpoch)
            let meeting = try await store.insertMeeting(title: "Standup", createdAt: askEpoch)
            let note = try await store.insertNote(title: "Plan", body: "cited words", createdAt: askEpoch)
            let survivor = try await store.insertDictation(
                rawText: "other words", cleanedText: nil, bundleID: nil, createdAt: askEpoch)
            let thread = AskThread.start(text: "what did I say", lookIn: askScope(), at: askEpoch)
            let version = try #require(thread.selectedPath().first)
            try await store.createConversation(id: thread.id, firstVersion: version, attachments: [], at: askEpoch)
            let reply = try await store.beginReply(versionID: version.id, at: askEpoch)
            try await store.updateReplyText(id: reply, text: "Partial")
            let items = [("dictation", dictation), ("meeting", meeting), ("note", note), ("dictation", survivor)]
            let inFlight = items.enumerated().map { index, item in
                AskSourceRecord(
                    number: index + 1, kind: item.0, itemID: item.1, spanStart: 0, spanEnd: 5,
                    excerpt: "cited words \(index)", title: "Source \(index)", itemDate: askEpoch)
            }
            var live = try await store.observeAskSources(inFlight).makeAsyncIterator()
            #expect(try await live.next() == inFlight)
            try await store.deleteDictation(id: dictation)
            let updated = try #require(try await live.next())
            #expect(updated.first?.excerptRemoved == true)
            #expect(updated.first?.excerpt == nil)
            #expect(updated.first?.title == nil)
            #expect(Array(updated.dropFirst()) == Array(inFlight.dropFirst()))
            try await store.deleteNoteNow(id: note)
            try await store.withWrite { db in
                try db.execute(sql: "DELETE FROM meeting WHERE id = ?", arguments: [meeting])
            }

            try await store.finishReply(
                id: reply, state: .done, text: "You said it [1, 2, 3, 4].", modelID: nil, durationMs: 5,
                sources: inFlight, at: askEpoch)
            let saved = try await sources(store, thread)
            #expect(saved.map(\.itemID) == inFlight.map(\.itemID))
            #expect(saved.map(\.number) == [1, 2, 3, 4])
            #expect(saved.prefix(3).allSatisfy { $0.excerptRemoved && $0.excerpt == nil && $0.title == nil })
            #expect(saved.last == inFlight.last)

            var snapshots = try await store.observeAskConversation(id: thread.id).makeAsyncIterator()
            let before = try #require(try await snapshots.next() ?? nil)
            #expect(before.replies[version.id]?.sources == saved)
            try await store.deleteDictation(id: survivor)
            let after = try #require(try await snapshots.next() ?? nil)
            #expect(after.thread == before.thread)
            let revised = try #require(after.replies[version.id]?.sources)
            #expect(revised.last?.excerptRemoved == true)
            #expect(revised.last?.excerpt == nil)
            #expect(Array(revised.dropLast()) == Array(saved.dropLast()))
        }
    }
}
