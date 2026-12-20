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

    @Test(.timeLimit(.minutes(1))) func meetingRedactionInvalidatesSavedAndInFlightExcerptGenerations() async throws {
        try await withAskStore { store, fixture in
            let meeting = try await store.insertMeeting(title: "Planning", createdAt: askEpoch)
            let secret = "redactablecuprite"
            try await store.replaceSegments(
                meetingID: meeting, track: .me,
                with: [
                    .init(startMs: 20, endMs: 40, text: secret),
                    .init(startMs: 40, endMs: 80, text: "Later"),
                ], engine: "test", ms: 1)
            let before = try #require(try await store.askMeetingTranscript(id: meeting))
            let selected = try #require(before.segments.first)
            let old = AskSourceRecord(
                number: 1, kind: "meeting", itemID: meeting, spanStart: 0, spanEnd: secret.count,
                excerpt: secret, title: before.title, itemDate: askEpoch, meetingGeneration: before.redactionGeneration)
            var legacy = old
            legacy.number = 2
            legacy.meetingGeneration = nil
            let other = try await store.insertMeeting(title: "Separate", createdAt: askEpoch)
            let kept = AskSourceRecord(number: 3, kind: "meeting", itemID: other, excerpt: "Unrelated")

            func newReply(_ text: String) async throws -> (AskThread, String) {
                let thread = AskThread.start(text: text, lookIn: askScope(), at: askEpoch)
                let version = try #require(thread.selectedPath().first)
                try await store.createConversation(id: thread.id, firstVersion: version, attachments: [], at: askEpoch)
                let reply = try await store.beginReply(versionID: version.id, at: askEpoch)
                return (thread, reply)
            }
            let (saved, savedReply) = try await newReply("Saved question")
            try await store.finishReply(
                id: savedReply, state: .done, text: "Done", modelID: nil, durationMs: 1,
                sources: [old, legacy, kept], at: askEpoch)
            let version = try #require(saved.selectedPath().first)
            let branch = try await store.branchConversation(throughVersionID: version.id, at: askEpoch)
            let branched = try #require(try await store.conversation(id: branch))
            #expect(try await sources(store, branched).first?.meetingGeneration == before.redactionGeneration)
            let (stale, staleReply) = try await newReply("In flight")
            var watched = try await store.observeAskSources([old, legacy, kept]).makeAsyncIterator()
            #expect(try await watched.next() == [old, legacy, kept])

            try await store.redactMeetingSegment(meetingID: meeting, segmentID: selected.id)
            let removed = try #require(try await watched.next())
            #expect(removed.map(\.excerptRemoved) == [true, true, false])
            try await store.finishReply(
                id: staleReply, state: .done, text: "Done", modelID: nil, durationMs: 1,
                sources: [old, legacy, kept], at: askEpoch)
            let after = try #require(try await store.askMeetingTranscript(id: meeting))
            #expect(
                after.segments.map(\.text) == ["Later"] && after.redactionGeneration == before.redactionGeneration + 1)
            let current = AskSourceRecord(
                number: 1, kind: "meeting", itemID: meeting,
                excerpt: "Later", meetingGeneration: after.redactionGeneration)
            let (fresh, freshReply) = try await newReply("Fresh question")
            try await store.finishReply(
                id: freshReply, state: .done, text: "Done", modelID: nil, durationMs: 1,
                sources: [current], at: askEpoch)

            await store.close()
            let reopened = fixture.store()
            try await reopened.open()
            for chat in [saved, branched, stale] {
                let entries = try await sources(reopened, chat)
                #expect(entries.map(\.excerptRemoved) == [true, true, false])
                #expect(
                    entries.prefix(2).allSatisfy {
                        $0.excerpt == nil && $0.title == nil && $0.itemDate == nil && $0.spanStart == nil
                            && $0.spanEnd == nil
                    })
                #expect(entries.last == kept)
            }
            #expect(try await sources(reopened, fresh) == [current])
            #expect(!contains(Data(secret.utf8), in: try await decryptedPages(reopened)))
            try await reopened.redactMeetingSegment(
                meetingID: meeting, segmentID: try #require(after.segments.first).id)
            #expect(try await sources(reopened, fresh).first?.excerptRemoved == true)
            var previousGeneration = try await reopened.observeAskSources([current, kept]).makeAsyncIterator()
            #expect(try await previousGeneration.next()?.map(\.excerptRemoved) == [true, false])
            await reopened.close()
        }
    }

    @Test func migrationRetiresExcerptsFromMeetingsAlreadyRedactedAtV16() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let old = LocalStore(root: fixture.root, keys: fixture.keys, migrationTarget: "v16-meeting-redaction")
        try await old.open()
        let meeting = try await old.insertMeeting(title: "Planning", createdAt: askEpoch)
        let other = try await old.insertMeeting(title: "Separate", createdAt: askEpoch)
        let secret = "historicalcuprite"
        try await old.replaceSegments(
            meetingID: meeting, track: .me, with: [.init(startMs: 20, endMs: 40, text: secret)],
            engine: "test", ms: 1)
        let thread = AskThread.start(text: "Saved before upgrade", lookIn: askScope(), at: askEpoch)
        let version = try #require(thread.selectedPath().first)
        try await old.createConversation(id: thread.id, firstVersion: version, attachments: [], at: askEpoch)
        let reply = try await old.beginReply(versionID: version.id, at: askEpoch)
        try await old.withWrite { db in
            try db.execute(
                sql: "UPDATE ask_reply SET state = 'done', text = ? WHERE id = ?",
                arguments: [secret, reply])
            try db.execute(
                sql: """
                    INSERT INTO ask_source (reply_id, number, kind, item_id, excerpt, span_start, span_end)
                    VALUES (?, 1, 'meeting', ?, ?, 0, 20), (?, 2, 'meeting', ?, 'Unrelated', 0, 9)
                    """, arguments: [reply, meeting, secret, reply, other])
        }
        let selected = try #require(try await old.meetingSegments(id: meeting).first)
        try await old.redactMeetingSegment(meetingID: meeting, segmentID: selected.id)
        await old.close()

        let upgraded = fixture.store()
        try await upgraded.open()
        let entries = try await sources(upgraded, thread)
        #expect(entries.map(\.excerptRemoved) == [true, false])
        #expect(entries.first?.excerpt == nil && entries.first?.spanStart == nil && entries.first?.spanEnd == nil)
        #expect(entries.last?.excerpt == "Unrelated")
        #expect(try await upgraded.conversation(id: thread.id)?.selectedPath().first?.reply?.text == "")
        let branch = try await upgraded.branchConversation(throughVersionID: version.id, at: askEpoch)
        #expect(!contains(Data(secret.utf8), in: try await decryptedPages(upgraded)))
        await upgraded.close()

        let reopened = fixture.store()
        try await reopened.open()
        let branched = try #require(try await reopened.conversation(id: branch))
        #expect(try await sources(reopened, thread) == entries)
        #expect(try await sources(reopened, branched) == entries)
        await reopened.close()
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
