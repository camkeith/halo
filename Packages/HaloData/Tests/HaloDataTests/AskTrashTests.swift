import Foundation
import GRDB
import HaloCore
import Testing

@testable import HaloData

@Suite struct AskTrashTests {
    @Test func trashUndoAndPutBackKeepTheChat() async throws {
        try await withAskStore { store, _ in
            let chat = try await askChat(store, text: "Pricing review")
            let trashed = try await store.trashConversation(id: chat.id, at: askEpoch.addingTimeInterval(10))
            #expect(try await store.changeMessage(id: trashed) == "Moved a chat to Trash \"Pricing review\"")
            #expect(ChangeMessage.undoName(forKey: "trashed-chat") == "Move Chat to Trash")
            let undo = try await store.undoChangeSet(id: trashed, at: askEpoch.addingTimeInterval(20))
            #expect(undo.state == .undone)
            #expect(try await store.trashRows().isEmpty)
            // Redo moves it back to Trash, dated by the redo.
            let redo = try await store.undoChangeSet(
                id: try #require(undo.recordedChangeSetID), at: askEpoch.addingTimeInterval(30))
            #expect(redo.state == .undone)
            let rows = try await store.trashRows()
            #expect(rows.map(\.kind) == [.chat])
            #expect(rows.first?.trashedAt == askEpoch.addingTimeInterval(30))

            let restored = try await store.restoreConversation(id: chat.id, at: askEpoch.addingTimeInterval(40))
            #expect(try await store.trashRows().isEmpty)
            #expect(try await store.recentConversations(limit: 5).map(\.id) == [chat.id])
            #expect(ChangeMessage.undoName(forKey: "restored-chat") == "Put Back Chat")
            try await store.undoChangeSet(id: restored, at: askEpoch.addingTimeInterval(50))
            #expect(try await store.trashRows().first?.trashedAt == askEpoch.addingTimeInterval(50))
            await #expect(throws: StoreError.invalidJournal) {
                try await store.trashConversation(id: chat.id, at: askEpoch)
            }
        }
    }

    @Test func deleteAllChatsMovesEveryChatToTrashWithUndo() async throws {
        try await withAskStore { store, _ in
            let first = try await askChat(store, text: "First chat")
            let second = try await askChat(store, text: "Second chat")
            let already = try await askChat(store, text: "Already trashed")
            try await store.trashConversation(id: already.id, at: askEpoch.addingTimeInterval(5))
            let sets = try await store.trashAllConversations(at: askEpoch.addingTimeInterval(10))
            #expect(sets.count == 2)
            #expect(try await store.recentConversations(limit: 5).isEmpty)
            #expect(Set(try await store.trashRows().map(\.id)) == [first.id, second.id, already.id])
            // Undo of the returned sets puts back exactly the chats this call moved, even after one was erased.
            try await store.deleteConversationNow(id: second.id)
            for id in sets { try await store.undoChangeSet(id: id, at: askEpoch.addingTimeInterval(20)) }
            #expect(try await store.recentConversations(limit: 5).map(\.id) == [first.id])
            #expect(try await store.trashRows().map(\.id) == [already.id])
            #expect(try await store.trashAllConversations(at: askEpoch.addingTimeInterval(30)).count == 1)
        }
    }

    /// SQLite allows 1,000 nested cascades, and a chat's turns and versions nest two per turn.
    @Test func chatWithHundredsOfTurnsIsErasedAndDoesNotBlockRetention() async throws {
        try await withAskStore { store, _ in
            func longChat(_ text: String) async throws -> String {
                let chat = try await askChat(store, text: text)
                let root = try #require(chat.selectedPath().first)
                try await store.withWrite { db in
                    var parent = root.id
                    for index in 0..<600 {
                        let turn = UUID().uuidString
                        let version = UUID().uuidString
                        try AskStore.insertTurn(
                            db, id: turn, conversationID: chat.id, parentVersionID: parent, createdAt: askEpoch)
                        try AskStore.insertVersion(
                            db,
                            AskVersion(
                                id: version, turnID: turn, ordinal: 1, text: "Turn \(index)", sentAt: askEpoch,
                                lookIn: askScope()), ordinal: 1, selected: true)
                        parent = version
                    }
                }
                return chat.id
            }
            let erased = try await longChat("Erase me")
            try await store.deleteConversationNow(id: erased)
            #expect(try await askCount(store, "ask_turn") == 0)
            #expect(try await askCount(store, "ask_version") == 0)

            // A due chat and an expired dictation go in the same retention transaction.
            let due = try await longChat("Due in Trash")
            let dictation = try await store.insertDictation(
                rawText: "Expired words", cleanedText: nil, bundleID: nil, createdAt: askEpoch)
            try await store.trashConversation(id: due, at: askEpoch)
            try await store.runRetention(at: askEpoch.addingTimeInterval(31 * 86_400))
            #expect(try await askCount(store, "ask_conversation") == 0)
            #expect(try await store.search(.dictation, query: "Expired").contains(dictation) == false)
            #expect(try await askCount(store, "dictation") == 0)
        }
    }

    @Test func eraseAllChatsDeletesEveryChatAndItsFiles() async throws {
        try await withAskStore { store, fixture in
            let draft = askDraft("Erase me")
            _ = try await askChat(store, text: "With a file", drafts: [(draft, "erase.txt")])
            let trashed = try await askChat(store, text: "In Trash")
            try await store.trashConversation(id: trashed.id, at: askEpoch.addingTimeInterval(5))
            #expect(!attachmentFiles(fixture).isEmpty)
            #expect(try await store.deleteAllConversationsNow() == 2)
            #expect(try await store.recentConversations(limit: 5).isEmpty)
            #expect(try await store.trashRows().isEmpty)
            #expect(attachmentFiles(fixture).isEmpty)
        }
    }

    @Test func trashedChatRefusesNewTurnsVersionsAndRepliesUntilRestored() async throws {
        try await withAskStore { store, fixture in
            let seeded = AskThread.start(text: "Original question", lookIn: askScope(), at: askEpoch)
            let id = try await store.createConversation(
                firstVersion: try #require(seeded.selectedPath().first), attachments: [], at: askEpoch)
            let chat = try #require(try await store.conversation(id: id))
            let original = try #require(chat.selectedPath().first)
            let draft = askDraft("new card")
            let ref = AskAttachmentRef(blobHash: draft.hash, name: "New.txt")
            let next = AskVersion(
                turnID: UUID().uuidString, ordinal: 1, text: "Follow-up", sentAt: askEpoch,
                lookIn: original.lookIn, attachments: [ref])
            var edited = chat
            let retry = edited.retry(versionID: original.id, at: askEpoch)
            let fork = try #require(retry)
            try await store.trashConversation(id: chat.id, at: askEpoch)

            await #expect(throws: StoreError.invalidChat) {
                try await store.appendTurn(
                    conversationID: chat.id, parentVersionID: original.id, version: next, attachments: [draft],
                    startsReply: true)
            }
            await #expect(throws: StoreError.invalidChat) {
                try await store.addVersion(
                    turnID: original.turnID, version: fork, attachments: [], select: true, startsReply: true)
            }
            await #expect(throws: StoreError.invalidChat) {
                try await store.beginReply(versionID: original.id, at: askEpoch)
            }
            #expect(try await store.conversation(id: chat.id) == chat)
            #expect(attachmentFiles(fixture).isEmpty)

            try await store.restoreConversation(id: chat.id, at: askEpoch)
            try await store.beginReply(versionID: original.id, at: askEpoch)
            try await store.appendTurn(
                conversationID: chat.id, parentVersionID: original.id, version: next, attachments: [draft],
                startsReply: true)
            #expect(try await store.conversation(id: chat.id)?.selectedPath().map(\.id) == [original.id, next.id])
            #expect(try await store.blobData(hash: draft.hash) == Data("new card".utf8))
        }
    }

    @Test func trashRowsListNotesAndChatsNewestFirst() async throws {
        try await withAskStore { store, _ in
            let note = try await store.insertNote(title: "Groceries", body: "milk", createdAt: askEpoch)
            let chat = try await askChat(store, text: "What did I promise Dev?")
            try await store.trashNote(id: note, at: askEpoch.addingTimeInterval(10))
            try await store.trashConversation(id: chat.id, at: askEpoch.addingTimeInterval(20))
            let rows = try await store.trashRows()
            #expect(rows.map(\.id) == [chat.id, note])
            #expect(rows.map(\.kind) == [.chat, .note])
            #expect(rows.map(\.title) == ["What did I promise Dev?", "Groceries"])
            #expect(rows[0].eraseAt == askEpoch.addingTimeInterval(20 + 30 * 86_400))
        }
    }

    @Test func thePurgeAfterThirtyDaysRemovesTheChatAndItsOrphanedContent() async throws {
        try await withAskStore { store, fixture in
            let shared = askDraft("shared contents")
            let own = askDraft("own contents")
            let gone = try await askChat(store, text: "gone", drafts: [(shared, "a.txt"), (own, "b.txt")])
            let kept = try await askChat(store, text: "kept", drafts: [(shared, "a.txt")])
            try await store.trashConversation(id: gone.id, at: askEpoch)
            #expect(attachmentFiles(fixture).count == 2)

            try await store.runRetention(at: askEpoch.addingTimeInterval(29 * 86_400))
            #expect(try await store.trashRows().count == 1)

            try await store.runRetention(at: askEpoch.addingTimeInterval(30 * 86_400))
            #expect(try await store.trashRows().isEmpty)
            #expect(try await store.conversation(id: gone.id) == nil)
            #expect(try await store.blob(hash: own.hash) == nil)
            #expect(try await store.blobData(hash: shared.hash) == Data("shared contents".utf8))
            #expect(attachmentFiles(fixture).count == 1)
            #expect(try await store.conversation(id: kept.id) != nil)
            for table in ["ask_turn", "ask_version", "ask_reply", "ask_version_attachment", "ask_fts"] {
                #expect(try await askCount(store, table) == 1, "\(table)")
            }
            let counts = try await store.walTruncateCounts()
            #expect(counts.walFrameCount == 0)
        }
    }

    @Test func emptyTrashAndDeleteNowPurgeChatsAndTombstoneTheirSets() async throws {
        try await withAskStore { store, fixture in
            let file = askDraft("bytes")
            let first = try await askChat(store, text: "first", drafts: [(file, "f.txt")])
            let second = try await askChat(store, text: "second")
            let renamed = try #require(
                try await store.renameConversation(id: first.id, title: "Secret plan", at: askEpoch))
            let trashed = try await store.trashConversation(id: first.id, at: askEpoch)
            try await store.emptyTrash()
            #expect(try await store.conversation(id: first.id) == nil)
            #expect(attachmentFiles(fixture).isEmpty)
            for id in [trashed, renamed] {
                let undo = try await store.undoChangeSet(id: id, at: askEpoch)
                #expect(undo.state == .tombstone)
                #expect(undo.unavailableReason == "This change can't be undone because a chat in it was erased.")
                #expect(undo.recordedChangeSetID == nil)
            }
            let values = try await store.withDatabase { db in
                try String.fetchAll(
                    db,
                    sql: """
                        SELECT COALESCE(before_value, '') || COALESCE(after_value, '') FROM change_field
                        WHERE object_kind = 'ask_conversation'
                        """)
            }
            #expect(values.allSatisfy { !$0.contains("Secret plan") })

            try await store.deleteConversationNow(id: second.id)
            #expect(try await store.recentConversations(limit: 5).isEmpty)
            await #expect(throws: StoreError.invalidChat) { try await store.deleteConversationNow(id: second.id) }
        }
    }

    @Test func committedDeleteDefersUnlinkWhenCheckpointFails() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = LocalStore(
            root: fixture.root, keys: fixture.keys, migrationTarget: nil, includesAsk: true,
            beforeAskDeleteCheckpoint: { throw StoreError.checkpointIncomplete })
        try await store.open()
        let shared = askDraft("shared contents")
        let unique = askDraft("unique contents")
        let chat = try await askChat(store, text: "Erase me", drafts: [(shared, "Shared.txt"), (unique, "Unique.txt")])
        let survivor = try await askChat(store, text: "Keep me", drafts: [(shared, "Shared.txt")])
        let filesBefore = attachmentFiles(fixture)
        try #require(filesBefore.count == 2)

        await #expect(throws: Never.self) { try await store.deleteConversationNow(id: chat.id) }
        #expect(try await store.conversation(id: chat.id) == nil)
        #expect(try await store.blob(hash: unique.hash) == nil)
        #expect(attachmentFiles(fixture) == filesBefore)

        try await store.runRetention(at: askEpoch)
        #expect(attachmentFiles(fixture).count == 1)
        #expect(try await store.conversation(id: survivor.id) == survivor)
        #expect(try await store.blobData(hash: shared.hash) == Data("shared contents".utf8))
        await #expect(throws: StoreError.invalidChat) { try await store.deleteConversationNow(id: chat.id) }
        await store.close()
    }

    enum BulkPurge: CaseIterable { case deleteAll, keepChats, emptyTrash }

    /// Delete All Chats, Keep chats and Empty Trash commit their purge first. A checkpoint failure after that commit is
    /// deferred to the sweep, as for one chat, and is not reported as a refusal.
    @Test(arguments: BulkPurge.allCases)
    func committedBulkPurgeDefersCleanupWhenCheckpointFails(_ purge: BulkPurge) async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = LocalStore(
            root: fixture.root, keys: fixture.keys, migrationTarget: nil, includesAsk: true,
            beforeAskDeleteCheckpoint: { throw StoreError.checkpointIncomplete })
        try await store.open()
        let draft = askDraft("erased contents")
        let chat = try await askChat(store, text: "Erase me", drafts: [(draft, "Erase.txt")])
        let filesBefore = attachmentFiles(fixture)
        try #require(filesBefore.count == 1)

        switch purge {
        case .deleteAll:
            #expect(try await store.deleteAllConversationsNow() == 1)
        case .keepChats:
            #expect(try await store.applyAskRetention(keepDays: 1, at: askEpoch.addingTimeInterval(3 * 86_400)) == 1)
        case .emptyTrash:
            try await store.trashConversation(id: chat.id, at: askEpoch)
            try await store.emptyTrash()
        }
        #expect(try await store.conversation(id: chat.id) == nil)
        #expect(try await store.blob(hash: draft.hash) == nil)
        #expect(attachmentFiles(fixture) == filesBefore)
        #expect(await store.askDeleteCleanupPending)

        try await store.runRetention(at: askEpoch)
        #expect(attachmentFiles(fixture).isEmpty)
        #expect(!(await store.askDeleteCleanupPending))
        await store.close()
    }

    /// With a note in Trash too, the note's checked truncate still throws after the purge commits, but the erased
    /// chats are reported before it and their files wait for the sweep (add-ask D54, D58).
    @Test @MainActor func emptyTrashWithNotesReportsErasedChatsWhenCheckpointFails() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = LocalStore(
            root: fixture.root, keys: fixture.keys, migrationTarget: nil, includesAsk: true,
            beforeAskDeleteCheckpoint: { throw StoreError.checkpointIncomplete })
        try await store.open()
        let draft = askDraft("erased contents")
        let chat = try await askChat(store, text: "Erase me", drafts: [(draft, "Erase.txt")])
        try await store.trashConversation(id: chat.id, at: askEpoch)
        let note = try await store.insertNote(title: "Trashed note", body: "note body", createdAt: askEpoch)
        try await store.trashNote(id: note, at: askEpoch)
        let filesBefore = attachmentFiles(fixture)
        try #require(filesBefore.count == 1)

        let reported = ReportedChats()
        await #expect(throws: StoreError.checkpointIncomplete) {
            try await store.emptyTrash { reported.ids = $0 }
        }
        #expect(reported.ids == [chat.id])
        #expect(try await store.conversation(id: chat.id) == nil)
        #expect(try await store.noteBody(id: note) == nil)
        #expect(attachmentFiles(fixture) == filesBefore)
        #expect(await store.askDeleteCleanupPending)

        try await store.runRetention(at: askEpoch)
        #expect(attachmentFiles(fixture).isEmpty)
        #expect(!(await store.askDeleteCleanupPending))
        await store.close()
    }

    /// Retention purges a chat after 30 days in Trash and then cannot truncate the WAL. The next sweep of the same
    /// run of Halo finishes the job; it does not wait for the next launch.
    @Test func theNextRetentionRemovesFilesOfAPurgeWhoseCheckpointFailed() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let peer = fixture.store()
        try await peer.open()
        let chat = try await askChat(store, text: "Erase me", drafts: [(askDraft("erased"), "Erase.txt")])
        try await store.trashConversation(id: chat.id, at: askEpoch)
        let (snapshot, ready) = AsyncStream<Void>.makeStream()
        let release = DispatchSemaphore(value: 0)
        let reading = Task {
            defer { ready.finish() }
            try await peer.withDatabase { db in
                _ = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM ask_conversation")
                ready.finish()
                guard release.wait(timeout: .now() + 15) == .success else { throw StoreError.fileSystem }
            }
        }
        defer { release.signal() }
        for await _ in snapshot {}
        let due = askEpoch.addingTimeInterval(31 * 86_400)
        await #expect(throws: StoreError.checkpointIncomplete) { try await store.runRetention(at: due) }
        // The chat and the file's key are deleted. Only the encrypted file waits.
        #expect(try await askCount(store, "ask_conversation") == 0)
        #expect(try await askCount(store, "ask_blob") == 0)
        #expect(attachmentFiles(fixture).count == 1)
        release.signal()
        try await reading.value
        try await store.runRetention(at: due)
        #expect(attachmentFiles(fixture).isEmpty)
        #expect(!(await store.askDeleteCleanupPending))
        await peer.close()
        await store.close()
    }

    /// Empty Trash fails on a later step. The chats it erased leave no file that only the next launch would remove.
    @Test func emptyTrashThatFailsOnWordsLeavesNoForgottenFile() async throws {
        try await withAskStore { store, fixture in
            let chat = try await askChat(store, text: "Erase me", drafts: [(askDraft("erased"), "Erase.txt")])
            try await store.trashConversation(id: chat.id, at: askEpoch)
            _ = try await store.addWord(term: "Siobhan")
            _ = try await store.deleteAllWords()
            try await store.write { db in
                try db.execute(
                    sql: """
                        CREATE TRIGGER keep_words BEFORE DELETE ON dictionary_entry BEGIN
                          SELECT RAISE(ABORT, 'refused');
                        END
                        """)
            }
            await #expect(throws: DatabaseError.self) { try await store.emptyTrash() }
            try await store.runRetention(at: askEpoch)
            let chats = try await askCount(store, "ask_conversation")
            #expect(attachmentFiles(fixture).count == chats)
        }
    }

    @MainActor final class ReportedChats {
        var ids: [String] = []
    }

    @Test func renameIsJournaledAndReindexed() async throws {
        try await withAskStore { store, _ in
            let chat = try await askChat(store, text: "first title")
            #expect(try await store.renameConversation(id: chat.id, title: "first title", at: askEpoch) == nil)
            await #expect(throws: StoreError.invalidText) {
                try await store.renameConversation(id: chat.id, title: "   ", at: askEpoch)
            }
            let set = try #require(
                try await store.renameConversation(id: chat.id, title: "  Quokkarename  ", at: askEpoch))
            #expect(try await store.conversation(id: chat.id)?.title == "Quokkarename")
            #expect(try await store.search(.chat, query: "quokkarename") == [chat.id])
            #expect(try await store.changeMessage(id: set) == "Renamed a chat \"Quokkarename\"")
            #expect(ChangeMessage.undoName(forKey: "renamed-chat") == "Rename Chat")
            let undo = try await store.undoChangeSet(id: set, at: askEpoch)
            #expect(undo.keptFields.isEmpty)
            #expect(try await store.conversation(id: chat.id)?.title == "first title")
            #expect(try await store.search(.chat, query: "quokkarename").isEmpty)
            #expect(
                try await store.changeMessage(id: try #require(undo.recordedChangeSetID))
                    == "Undid a chat change \"first title\"")
        }
    }

    @Test func undoingABranchMovesTheNewChatToTrash() async throws {
        try await withAskStore { store, _ in
            let chat = try await askChat(store, text: "branch me")
            let version = try #require(chat.selectedPath().first)
            let branch = try await store.branchConversation(throughVersionID: version.id, at: askEpoch)
            let set = try await store.withDatabase { db in
                try String.fetchOne(db, sql: "SELECT id FROM change_set WHERE message_key = 'branched-chat'")
            }
            let id = try #require(set)
            #expect(ChangeMessage.undoName(forKey: "branched-chat") == "Branch into New Chat")
            try await store.undoChangeSet(id: id, at: askEpoch.addingTimeInterval(5))
            let rows = try await store.trashRows()
            #expect(rows.map(\.id) == [branch])
            #expect(rows.first?.trashedAt == askEpoch.addingTimeInterval(5))
            #expect(try await store.recentConversations(limit: 5).map(\.id) == [chat.id])
        }
    }
}
