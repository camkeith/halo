import Foundation
import GRDB
import HaloCore
import Testing

@testable import HaloData

@MainActor private final class Reports {
    var all: [MemoryForgetReport] = []
    nonisolated init() {}
}

/// Forget leaves no word behind (add-agent-memory D6, task 1.6).
@Suite struct MemoryForgetTests {
    // MARK: Nothing is left

    /// One token through every path that can hold it. The scan must find it before, and nothing after, also when the
    /// library is opened again.
    @Test func forgetLeavesNoWordsInEitherDatabase() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.openJournalFixture()
        let token = memoryToken()
        let words = "Jon leads \(token)"

        let session = UUID()
        try await beginJournal(store, id: session, at: askEpoch)
        try await appendInChunks(store, id: session, samples: sineSamples(32_000))
        try await store.finishDictationJournal(id: session, text: textFields("Remember that \(words)"))
        try await store.setDictationOutcome(id: session, .inserted, fieldGroupID: nil)
        let dictation = LocalStore.key(session)

        let sent = try await store.ask(toRemember: words, origin: .dictated, dictation: dictation)
        let chat = try await store.chat(of: sent.version)
        try await askAnswer(store, versionID: sent.version.id, text: "I will remember \(words).")
        let retried = AskVersion(
            turnID: sent.version.turnID, ordinal: 2, text: sent.version.text, sentAt: askEpoch, lookIn: askScope())
        try await store.addVersion(turnID: sent.version.turnID, version: retried, attachments: [], select: false)
        let copied = try await store.branchConversation(throughVersionID: sent.version.id, at: askEpoch)
        let copy = try #require(try await store.conversation(id: copied)?.selectedPath().first)
        _ = try await store.branchConversation(throughVersionID: copy.id, at: askEpoch)
        // Saved from the copy.
        let id = try await store.save(words, from: .asked(versionID: copy.id, range: sent.words))
        #expect(try await store.memories().first?.sources.map(\.kind) == [.ask, .dictation])

        let first = try await store.openVersion(id)
        let used = try await store.answer("\(words).", reading: [first], cites: words, after: sent.version)
        let later = try await store.answer("They also lead \(token) in May.", after: used.version)
        let silent = try await store.answer("That is Jon, since \(token).", reading: [first])
        let repeating = try await store.answer("As you wrote: jon  leads \(token.uppercased())")
        for corrected in ["Jon still leads \(token)", "Jon led \(token)"] {
            try await store.correctMemory(id: id, to: corrected, marks: typed(corrected), at: askEpoch)
        }
        try await store.endMemory(id: id, on: on("2026-12-30"), at: askEpoch)
        _ = try await store.renameConversation(id: chat, title: "About \(token)", at: askEpoch)
        _ = try await store.renameConversation(id: chat, title: "Plans", at: askEpoch)

        let before = try await remains(of: token, store, fixture)
        #expect(before.contains("page") && before.contains("journal page"), "the scan can see the words")
        let audio = regularFiles(under: fixture.support).filter { $0.pathExtension == "haloaudio" }
        #expect(audio.count == 1)

        let question = try await store.memoryForgetQuestion(id: id)
        #expect(question.dictationIDs == [dictation] && question.alsoIn.isEmpty)
        let reports = Reports()
        try await store.forget(id) { reports.all.append($0) }
        #expect(await reports.all.count == 2)

        func check(_ store: LocalStore) async throws {
            #expect(try await remains(of: token, store, fixture) == [])
            #expect(try await store.memories(includingPast: true).isEmpty)
            for table in ["memory", "memory_source", "ask_reply_memory", "agent_input_span", "dictation", "recording"] {
                #expect(try await askCount(store, table) == 0, "\(table)")
            }
            for reply in [used, later, silent, repeating] {
                #expect(try await store.replyText(reply.replyID) == "")
            }
            #expect(regularFiles(under: fixture.support).allSatisfy { $0.pathExtension != "haloaudio" })
            let sets = try await store.withDatabase { db in
                try String.fetchSet(
                    db,
                    sql: """
                        SELECT undo_state FROM change_set WHERE id IN (
                          SELECT change_set_id FROM change_field WHERE object_kind = 'memory' OR field_name = 'title')
                        """)
            }
            #expect(sets == ["tombstone"])
        }
        try await check(store)
        await store.close()
        let reopened = fixture.store()
        try await reopened.openJournalFixture()
        try await check(reopened)
        await reopened.close()
    }

    /// The vector of the spoken request holds its meaning, so its bytes go as well.
    @Test func forgetErasesTheDictationsVectorAndSearchEntries() async throws {
        try await withAskStore { store, _ in
            let words = "Jon leads \(memoryToken())"
            let token = String(words.dropFirst("Jon leads ".count))
            let dictation = try await store.insertDictation(
                rawText: words, cleanedText: nil, bundleID: nil, createdAt: askEpoch)
            let id = try await store.tell(words, dictation: dictation)
            try await indexEverything(store, FakePassageEmbedder())
            let vectors = try await store.withDatabase {
                try Data.fetchAll($0, sql: "SELECT embedding FROM semantic_passage")
            }
            let indexed = try await decryptedPages(store)
            try #require(vectors.count == 1)
            #expect(contains(vectors[0], in: indexed))
            #expect(try await store.search(.dictation, query: token) == [dictation])
            #expect(try await store.search(.chat, query: token).count == 1)
            try await store.forget(id)
            let pages = try await decryptedPages(store)
            #expect(!contains(vectors[0], in: pages) && !contains(Data(token.utf8), in: pages))
            #expect(try await store.search(.dictation, query: token).isEmpty)
            #expect(try await store.search(.chat, query: token).isEmpty)
        }
    }

    /// Stopped after any step, nothing reads the memory, and the next open erases the rest.
    @Test(arguments: 1...4) func aStoppedForgetFinishesAtTheNextOpen(step: Int) async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.openJournalFixture()
        let token = memoryToken()
        let session = UUID()
        try await beginJournal(store, id: session, at: askEpoch)
        try await appendInChunks(store, id: session, samples: sineSamples(16_000))
        try await store.finishDictationJournal(id: session, text: textFields("Remember that Jon leads \(token)"))
        try await store.setDictationOutcome(id: session, .inserted, fieldGroupID: nil)
        let id = try await store.tell("Jon leads \(token)", dictation: LocalStore.key(session))
        let version = try await store.openVersion(id)
        let used = try await store.answer("Jon, of \(token).", reading: [version])

        await store.stopForget(after: step)
        let reports = Reports()
        await #expect(throws: StoreError.diskFull) { try await store.forget(id) { reports.all.append($0) } }
        #expect(await reports.all.count == (step < 3 ? 1 : 2))
        #expect(try await store.memories(includingPast: true).isEmpty)
        #expect(try await store.memoryHistory(id: id).isEmpty)
        await #expect(throws: MemoryError.notFound) {
            try await store.endMemory(id: id, on: on("2026-12-30"), at: askEpoch)
        }
        await #expect(throws: (any Error).self) { try await store.answer("Jon.", reading: [version]) }
        await store.close()

        let reopened = fixture.store()
        try await reopened.openJournalFixture()
        #expect(try await remains(of: token, reopened, fixture) == [])
        #expect(try await askCount(reopened, "memory") == 0)
        #expect(try await askCount(reopened, "meeting_purge_pending") == 0)
        #expect(try await reopened.replyText(used.replyID) == "")
        #expect(regularFiles(under: fixture.support).allSatisfy { $0.pathExtension != "haloaudio" })
        await reopened.close()
    }

    /// A dictation that the journal cannot hand over yet still holds the words, so Forget does not say it is done.
    @Test func forgetWaitsForAnUnsettledDictation() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.openJournalFixture()
        let token = memoryToken()
        let session = UUID()
        try await beginJournal(store, id: session, at: askEpoch)
        try await appendInChunks(store, id: session, samples: sineSamples(16_000))
        try await store.finishDictationJournal(id: session, text: textFields("Remember that Jon leads \(token)"))
        let id = try await store.tell("Jon leads \(token)", dictation: LocalStore.key(session))
        await #expect(throws: StoreError.conflict) {
            try await store.forgetMemory(id: id, eraseDictation: true, expectedAnswers: 0)
        }
        #expect(try await store.memories().isEmpty)
        await store.close()
        let reopened = fixture.store()
        try await reopened.openJournalFixture()
        #expect(try await remains(of: token, reopened, fixture) == [])
        #expect(try await askCount(reopened, "memory") == 0)
        await reopened.close()
    }

    /// Words without spaces, without letters, and with the search index's own signs.
    @Test(arguments: [
        "\u{7D04}\u{7FF0}\u{9818}\u{5C0E}\u{6D77}\u{6E2F}", "\u{1F44D}\u{1F44D}", "\"Harbor\" OR NEAR(docks) * ^",
    ])
    func wordsTheIndexCannotSplitAreStillFound(words: String) async throws {
        try await withAskStore { store, _ in
            let id = try await store.save(words, from: .typed(typed(words)))
            let repeating = try await store.answer("\u{300C}\(words)\u{300D}\u{3002}")
            let unrelated = try await store.answer("Nothing.")
            let note = try await store.createNote(title: "Crew", body: "\u{300C}\(words)\u{300D}", at: askEpoch)
            let question = try await store.memoryForgetQuestion(id: id)
            #expect(question.answers == 1 && question.alsoIn.map(\.id) == [note])
            try await store.forget(id)
            #expect(try await store.replyText(repeating.replyID) == "")
            #expect(try await store.replyText(unrelated.replyID) == "Nothing.")
        }
    }

    /// Two memories from one message: the other one stays, and can still be changed and undone.
    @Test func anotherMemoryFromTheSameMessageStays() async throws {
        try await withAskStore { store, _ in
            let sent = try await store.ask(toRemember: "Jon leads Harbor and Cameron leads Pier")
            let first = try await store.save(
                "Jon leads Harbor", from: .asked(versionID: sent.version.id, range: 14..<30))
            let second = try await store.save(
                "Cameron leads Pier", from: .asked(versionID: sent.version.id, range: 35..<53))
            try await store.forget(first)
            let words = "Cameron led Pier"
            let edit = try await store.correctMemory(id: second, to: words, marks: typed(words), at: askEpoch)
            #expect(try await store.undoChangeSet(id: edit, at: askEpoch).keptFields.isEmpty)
            #expect(try await store.memories().map(\.words) == ["Cameron leads Pier"])
        }
    }

    // MARK: Which answers go

    @Test func aFactClearsEveryAnswerThatReadItAndWhatFollowed() async throws {
        try await withAskStore { store, _ in
            let id = try await store.tell("Jon leads Harbor")
            let version = try await store.openVersion(id)
            let before = try await store.answer("Nothing yet.")
            let used = try await store.answer("It is Jon.", reading: [version], after: before.version)
            let later = try await store.answer("Since May.", after: used.version)
            let copied = try await store.branchConversation(throughVersionID: later.version.id, at: askEpoch)
            let unrelated = try await store.answer("The boiler is old.")
            #expect(try await store.memoryForgetQuestion(id: id).answers == 4)
            try await store.forget(id)
            #expect(try await store.replyText(before.replyID) == "Nothing yet.")
            #expect(try await store.replyText(unrelated.replyID) == "The boiler is old.")
            let copy = try #require(try await store.conversation(id: copied)).selectedPath()
            #expect(copy.map { $0.reply?.text } == ["Nothing yet.", "", ""])
            #expect(copy.map(\.text) == Array(repeating: "Who leads it?", count: 3), "the owner's questions stay")
            let why = try await store.withDatabase {
                try String.fetchAll(
                    $0, sql: "SELECT erased_for FROM ask_reply WHERE meeting_inputs_erased = 1 AND state = 'stopped'")
            }
            #expect(why == Array(repeating: "memory", count: 4))
        }
    }

    /// An answer in a chat that only carried the first answer as history read the memory too.
    @Test func aReplyInheritsWhatItsHistoryRead() async throws {
        try await withAskStore { store, _ in
            let version = try await store.openVersion(try await store.tell("Jon leads Harbor"))
            let used = try await store.answer("It is Jon.", reading: [version])
            let reply = try #require(
                try await store.conversation(id: store.chat(of: used.version))?.selectedPath().first?.reply)
            let next = try await store.answer("Yes.")
            let running = try await store.ask(toRemember: "x").version
            let id = try await store.beginReply(versionID: running.id, at: askEpoch)
            try await store.registerAskMeetingInputs(replyID: id, sources: [], previousReplies: [reply])
            let readers = try await store.withDatabase {
                try String.fetchSet($0, sql: "SELECT reply_id FROM ask_reply_memory")
            }
            #expect(readers == [used.replyID, id] && !readers.contains(next.replyID))
        }
    }

    @Test func aPreferenceClearsOnlyAnswersThatRepeatIt() async throws {
        try await withAskStore { store, _ in
            let words = "I like short answers"
            let sent = try await store.ask(toRemember: words)
            let id = try await store.save(
                words, kind: .preference, from: .asked(versionID: sent.version.id, range: sent.words))
            let version = try await store.openVersion(id)
            var replies: [String] = []
            for number in 0..<300 {
                replies.append(try await store.answer("Short \(number).", reading: [version]).replyID)
            }
            let quoting = try await store.answer("You said: I like short answers!", reading: [version])
            #expect(try await store.memoryForgetQuestion(id: id).answers == 1)
            try await store.forget(id)
            #expect(try await store.replyText(quoting.replyID) == "")
            #expect(try await store.replyText(replies[0]) == "Short 0.")
            #expect(try await store.messageText(sent.version.id) == "[forgotten]")
        }
    }

    @Test func aFactThatBecameAPreferenceKeepsTheFactRule() async throws {
        try await withAskStore { store, _ in
            let id = try await store.tell("I like short answers")
            let used = try await store.answer("Fine.", reading: [try await store.openVersion(id)])
            try await store.setMemoryKind(id: id, .preference, at: askEpoch)
            try await store.forget(id)
            #expect(try await store.replyText(used.replyID) == "")
        }
    }

    /// An answer in another chat can have quoted the request as its source, with other words of its own.
    @Test func anAnswerThatCitesTheRequestGoes() async throws {
        try await withAskStore { store, _ in
            let sent = try await store.ask(toRemember: "Jon leads Harbor")
            let chat = try await store.chat(of: sent.version)
            let id = try await store.save(
                "Jon leads Harbor", from: .asked(versionID: sent.version.id, range: sent.words))
            let question = try await askChat(store, text: "Who runs it?", answer: "placeholder")
            let other = AskVersion(
                turnID: UUID().uuidString, ordinal: 1, text: "And now?", sentAt: askEpoch, lookIn: askScope())
            try await store.appendTurn(
                conversationID: question.id, parentVersionID: question.selectedPath()[0].id, version: other,
                attachments: [])
            let reply = try await store.beginReply(versionID: other.id, at: askEpoch)
            try await store.finishReply(
                id: reply, state: .done, text: "Their friend does.", modelID: nil, durationMs: 1,
                sources: [
                    AskSourceRecord(
                        number: 1, kind: "chat", itemID: chat, excerpt: "Remember that Jon leads Harbor",
                        title: "Remember that Jon leads Harbor")
                ], at: askEpoch)
            try await store.forget(id)
            #expect(try await store.replyText(reply) == "")
            #expect(try await store.conversation(id: question.id)?.selectedPath().first?.reply?.text == "placeholder")
            let cleared = try await store.withDatabase {
                try Bool.fetchOne(
                    $0, sql: "SELECT excerpt IS NULL AND title IS NULL AND excerpt_removed = 1 FROM ask_source")
            }
            #expect(cleared == true)
        }
    }

    @Test func aRunningAnswerCannotBeFinished() async throws {
        try await withAskStore { store, _ in
            let id = try await store.tell("Jon leads Harbor")
            let question = try await store.ask(toRemember: "Who", origin: nil).version
            let reply = try await store.beginReply(versionID: question.id, at: askEpoch)
            try await store.registerAskMeetingInputs(
                replyID: reply, sources: [], previousReplies: [], memories: [try await store.openVersion(id)])
            try await store.updateReplyText(id: reply, text: "It is")
            try await store.forget(id)
            await #expect(throws: AskMeetingInputError.erased) {
                try await store.updateReplyText(id: reply, text: "It is Jon")
            }
            var erased = try await store.observeErasedAskMeetingReplies().makeAsyncIterator()
            let seen = try await erased.next()
            #expect(seen?.contains(reply) == true)
        }
    }

    @Test func haloAsksAgainWhenAnAnswerArrivedMeanwhile() async throws {
        try await withAskStore { store, _ in
            let id = try await store.tell("Jon leads Harbor")
            let version = try await store.openVersion(id)
            let shown = try await store.memoryForgetQuestion(id: id).answers
            try await store.answer("It is Jon.", reading: [version])
            await #expect(throws: MemoryError.answersChanged(1)) {
                try await store.forgetMemory(id: id, eraseDictation: true, expectedAnswers: shown)
            }
            #expect(try await store.memories().count == 1, "nothing was written")
            await #expect(throws: MemoryError.notFound) {
                try await store.forgetMemory(id: "missing", eraseDictation: true, expectedAnswers: 0)
            }
        }
    }

    // MARK: Messages, titles and the dictation

    @Test func theRequestGoesFromEveryCopyAndItsTitleBecomesADate() async throws {
        try await withAskStore { store, _ in
            let sent = try await store.ask(toRemember: "Jon leads Harbor")
            let chat = try await store.chat(of: sent.version)
            let edited = AskVersion(
                turnID: sent.version.turnID, ordinal: 2, text: "Remember that Jon leads Harbor now", sentAt: askEpoch,
                lookIn: askScope())
            try await store.addVersion(turnID: sent.version.turnID, version: edited, attachments: [], select: true)
            let copied = try await store.branchConversation(throughVersionID: edited.id, at: askEpoch)
            let copy = try #require(try await store.conversation(id: copied)?.selectedPath().first)
            let id = try await store.save(
                "Jon leads Harbor", from: .asked(versionID: sent.version.id, range: sent.words))
            try await store.forget(id)
            for message in [sent.version.id, edited.id, copy.id] {
                #expect(try await store.messageText(message) == "[forgotten]")
            }
            let titles = try await store.allConversations(before: nil, limit: 10).map(\.title)
            #expect(titles.count == 2 && titles.allSatisfy { !$0.contains("Jon") && $0.contains("20") }, "\(titles)")
            var history = try await store.observeAskHistory(chatID: chat).makeAsyncIterator()
            let recalled = try await history.next()
            #expect(recalled?.isEmpty == true)
        }
    }

    @Test(arguments: [true, false]) func aDeletedChatLeavesTheOtherCopyReachable(deletesTheCopy: Bool) async throws {
        try await withAskStore { store, _ in
            let sent = try await store.ask(toRemember: "Jon leads Harbor")
            let original = try await store.chat(of: sent.version)
            let copied = try await store.branchConversation(throughVersionID: sent.version.id, at: askEpoch)
            let copy = try #require(try await store.conversation(id: copied)?.selectedPath().first)
            let saved = deletesTheCopy ? copy.id : sent.version.id
            let id = try await store.save("Jon leads Harbor", from: .asked(versionID: saved, range: sent.words))
            try await store.deleteConversationNow(id: deletesTheCopy ? copied : original)
            let left = deletesTheCopy ? sent.version.id : copy.id
            #expect(try await store.memories().first?.sources.map(\.id) == [left])
            try await store.forget(id)
            #expect(try await store.messageText(left) == "[forgotten]")
        }
    }

    @Test func anExpiredChatLeavesItsCopyReachable() async throws {
        try await withAskStore { store, _ in
            let sent = try await store.ask(toRemember: "Jon leads Harbor")
            let id = try await store.save(
                "Jon leads Harbor", from: .asked(versionID: sent.version.id, range: sent.words))
            let later = askEpoch.addingTimeInterval(40 * 86_400)
            let copied = try await store.branchConversation(throughVersionID: sent.version.id, at: later)
            #expect(try await store.applyAskRetention(keepDays: 30, at: later) == 1)
            let copy = try #require(try await store.conversation(id: copied)?.selectedPath().first)
            #expect(try await store.memories().first?.sources.map(\.id) == [copy.id])
            #expect(try await store.applyAskRetention(keepDays: 30, at: later.addingTimeInterval(40 * 86_400)) == 1)
            let words = "Jon leads Harbor now"
            try await store.changeMemory(id: id, to: words, marks: typed(words), on: nil, at: later)
            try await store.endMemory(id: id, on: on("2027-12-30"), at: later)
            #expect(try await store.memories(includingPast: true).count == 2)
        }
    }

    @Test func theOwnerCanKeepTheDictation() async throws {
        try await withAskStore { store, _ in
            let dictation = try await store.insertDictation(
                rawText: "Remember that Jon leads Harbor and buy milk", cleanedText: nil, bundleID: nil,
                createdAt: askEpoch)
            let id = try await store.tell("Jon leads Harbor", dictation: dictation)
            let question = try await store.memoryForgetQuestion(id: id)
            #expect(question.dictationIDs == [dictation])
            let reports = Reports()
            try await store.forget(id, eraseDictation: false) { reports.all.append($0) }
            #expect(try await store.dictation(id: dictation) != nil)
            let all = await reports.all
            guard case .started(let heard, let chats)? = all.first else { return #expect(Bool(false)) }
            #expect(heard == [dictation] && chats.count == 1, "Last Transcript in RAM goes either way")
            guard case .erased(let erased, _)? = all.last else { return #expect(Bool(false)) }
            #expect(erased.isEmpty)
        }
    }

    /// Two rows with the same words: ending them wrote them again.
    @Test func removeThisVersionTakesEveryRowWithItsWordsOnly() async throws {
        try await withAskStore { store, _ in
            let id = try await store.tell("Cameron leads Harbor", since: on("2026-08-01"), at: noon("2026-08-01"))
            let words = "Jon leads Harbor"
            let old = try await store.openVersion(id)
            let read = try await store.answer("It is Cameron.", reading: [old])
            let change = try await store.changeMemory(
                id: id, to: words, marks: typed(words), on: on("2026-11-02"), at: noon("2026-11-12"))
            let now = try await store.openVersion(id)
            let current = try await store.answer("It is Jon.", reading: [now])
            await #expect(throws: MemoryError.notFound) { try await store.forget(id, version: now) }
            try await store.forget(id, version: old)
            #expect(try await store.memoryHistory(id: id).map(\.words) == [words])
            #expect(try await store.replyText(read.replyID) == "")
            #expect(try await store.replyText(current.replyID) == "It is Jon.")
            #expect(try await store.undoChangeSet(id: change, at: askEpoch).state == .tombstone)
        }
    }

    @Test func undoCannotBringAForgottenMemoryBack() async throws {
        try await withAskStore { store, _ in
            let sent = try await store.ask(toRemember: "Jon leads Harbor")
            guard
                case .saved(let id, let set) = try await store.saveMemory(
                    "Jon leads Harbor", kind: .fact, from: .asked(versionID: sent.version.id, range: sent.words),
                    confirmed: false, at: askEpoch)
            else { return }
            let chat = try await store.chat(of: sent.version)
            let rename = try #require(try await store.renameConversation(id: chat, title: "Crew", at: askEpoch))
            try await store.forget(id)
            #expect(try await store.undoChangeSet(id: set, at: askEpoch).state == .tombstone)
            #expect(try await store.undoChangeSet(id: rename, at: askEpoch).state == .tombstone)
            #expect(try await store.memories().isEmpty)
        }
    }

    // MARK: What else says it

    @Test func theQuestionNamesWhatStillSaysIt() async throws {
        try await withAskStore { store, _ in
            let id = try await store.tell("Jon leads the Harbor project")
            let note = try await store.createNote(
                title: "Crew", body: "The Harbor project is in good hands: Jon leads it.", at: askEpoch)
            _ = try await store.createNote(title: "Other", body: "Harbor has two docks.", at: askEpoch)
            let dictation = try await store.insertDictation(
                rawText: "jon leads the harbor project", cleanedText: nil, bundleID: nil, createdAt: askEpoch)
            let call = try await store.call("So Jon leads the Harbor project now")
            let other = try await askChat(store, text: "Is it true that Jon leads the Harbor project?")
            let trashed = try await store.createNote(title: "Old", body: "Jon leads the Harbor project", at: askEpoch)
            try await store.trashNote(id: trashed, at: askEpoch)
            let similar = try await store.tell("Jon leads the Harbor project with Cameron")
            let question = try await store.memoryForgetQuestion(id: id)
            let places = Set(question.alsoIn.map { "\($0.kind.rawValue) \($0.id)" })
            let similarRequest = try await store.memories().first { $0.memoryID == similar }?.sources.first?.id
            let message = try #require(other.selectedPath().first?.id)
            #expect(
                places == [
                    "note \(note)", "dictation \(dictation)", "meeting \(call)", "ask \(message)",
                    "ask \(similarRequest ?? "")",
                ])
            #expect(question.similar.map(\.memoryID) == [similar])
        }
    }
}
