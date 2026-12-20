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
        try await store.endMemory(id: id, on: on("2026-11-29"), at: askEpoch)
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
        #expect(await reports.all.map(\.dictationIDs) == [[dictation]])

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

    /// A Forget that stops before its one commit forgets nothing, and says so by throwing (review M1).
    @Test func aForgetThatStopsBeforeItsCommitChangesNothing() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.openJournalFixture()
        let words = "Jon leads Harbor"
        let dictation = try await store.journaledDictation("Remember that \(words)")
        let id = try await store.tell(words, dictation: dictation)
        let used = try await store.answer("It is Jon.", reading: [try await store.openVersion(id)])
        _ = try await store.memoryForgetQuestion(id: id)  // moves the dictation into the library
        let memories = try await store.memories()
        await store.stopForget(at: .prepared)
        let reports = Reports()
        await #expect(throws: StoreError.diskFull) { try await store.forget(id) { reports.all.append($0) } }
        #expect(await reports.all.isEmpty)
        for attempt in 1...2 {
            #expect(try await store.memories() == memories)
            #expect(try await store.replyText(used.replyID) == "It is Jon.")
            #expect(try await store.dictation(id: dictation) != nil)
            if attempt == 1 {
                // The erase itself fails in the middle: all of it is taken back.
                await store.setForgetStep(nil)
                try await store.write {
                    try $0.execute(
                        sql: """
                            CREATE TRIGGER stuck BEFORE DELETE ON dictation BEGIN SELECT RAISE(ABORT,'stuck'); END
                            """)
                }
                await #expect(throws: (any Error).self) { try await store.forget(id) }
            }
        }
        await store.close()
        let reopened = fixture.store()
        try await reopened.openJournalFixture()
        #expect(try await reopened.memories() == memories)
        await reopened.close()
    }

    /// The files as they are right after a step, without a clean close: whole before the commit, and nothing after it.
    @Test(arguments: ForgetStep.allCases) func aCrashDuringForgetLeavesNoHalf(step: ForgetStep) async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.openJournalFixture()
        let token = memoryToken()
        let dictation = try await store.journaledDictation("Remember that Jon leads \(token)")
        let id = try await store.tell("Jon leads \(token)", dictation: dictation)
        let used = try await store.answer("Jon, of \(token).", reading: [try await store.openVersion(id)])
        let crashed = fixture.support.appendingPathExtension("crash")
        defer { try? FileManager.default.removeItem(at: crashed) }
        let support = fixture.support
        await store.setForgetStep { if $0 == step { try FileManager.default.copyItem(at: support, to: crashed) } }
        #expect(try await store.forget(id))
        await store.close()

        let root = StoreLocation.root(applicationSupport: crashed, bundleIdentifier: "io.github.camkeith.halo.dev")
        let after = LocalStore(root: root, keys: fixture.keys)
        try await after.openJournalFixture()
        let left = try await askCount(after, "memory")
        let files = regularFiles(under: crashed).filter { $0.pathExtension == "haloaudio" }
        if step == .prepared {
            #expect(left == 1 && files.count == 1)
            #expect(try await after.replyText(used.replyID) == "Jon, of \(token).")
        } else {
            #expect(left == 0 && files.isEmpty)
            #expect(try await textHit(after, token: token) == nil)
            #expect(!contains(Data(token.utf8), in: try await decryptedPages(after)))
            #expect(try await askCount(after, "meeting_purge_pending") == 0)
        }
        await after.close()
    }

    /// The words are gone for every reader as soon as it commits, also when the log cannot be cleaned yet. The next
    /// open cleans it.
    @Test func aFailedCleanupShowsNothingAndIsRepeated() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.openJournalFixture()
        let token = memoryToken()
        let dictation = try await store.journaledDictation("Remember that Jon leads \(token)")
        let id = try await store.tell("Jon leads \(token)", dictation: dictation)
        let used = try await store.answer("It is \(token).", reading: [try await store.openVersion(id)])
        await store.stopForget(at: .committed)
        #expect(try await store.forget(id) == false, "not clean yet")
        #expect(try await store.search(.chat, query: token).isEmpty)
        #expect(try await store.search(.dictation, query: token).isEmpty)
        #expect(try await store.replyText(used.replyID) == "")
        #expect(try await store.allConversations(before: nil, limit: 9).allSatisfy { !$0.title.contains(token) })
        let own = try await store.searchAskOwnWords(
            SearchQuery.parse(token, visibleKinds: [.chat]), excluding: nil, limit: 5)
        #expect(own.isEmpty)
        #expect(try await store.dictation(id: dictation) == nil)
        #expect(try await store.memories(includingPast: true).isEmpty)
        #expect(regularFiles(under: fixture.support).contains { $0.pathExtension == "haloaudio" }, "kept for the log")
        await store.close()
        let reopened = fixture.store()
        try await reopened.openJournalFixture()
        #expect(try await remains(of: token, reopened, fixture) == [])
        #expect(regularFiles(under: fixture.support).allSatisfy { $0.pathExtension != "haloaudio" })
        await reopened.close()
    }

    /// The audio file cannot be removed. Its key is gone, so the library opens and tries again.
    @Test func aLockedAudioFileDoesNotLockTheLibrary() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.openJournalFixture()
        let dictation = try await store.journaledDictation("Remember that Jon leads Harbor")
        let id = try await store.tell("Jon leads Harbor", dictation: dictation)
        _ = try await store.memoryForgetQuestion(id: id)
        let audio = try #require(regularFiles(under: fixture.support).first { $0.pathExtension == "haloaudio" })
        #expect(chflags(audio.path, UInt32(UF_IMMUTABLE)) == 0)
        defer { _ = chflags(audio.path, 0) }
        #expect(try await store.forget(id) == false)
        #expect(try await store.memories().isEmpty)
        await store.close()
        let again = fixture.store()
        try await again.openJournalFixture()
        await again.close()
        #expect(chflags(audio.path, 0) == 0)
        let last = fixture.store()
        try await last.openJournalFixture()
        #expect(!FileManager.default.fileExists(atPath: audio.path))
        await last.close()
    }

    /// Every statement of the erase fails in turn, and each time every row of every table is as it was.
    @Test func anyFailedStatementChangesNothing() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.openJournalFixture()
        func rows() async throws -> [String: [String]] {
            try await store.withDatabase { db in
                let tables = try String.fetchAll(
                    db, sql: "SELECT name FROM sqlite_master WHERE type = 'table' AND sql NOT LIKE 'CREATE VIRTUAL%'")
                return try tables.reduce(into: [:]) {
                    $0[$1] = try Row.fetchAll(db, sql: "SELECT * FROM \"\($1)\"").map(\.description).sorted()
                }
            }
        }
        let words = "Jon leads Harbor"
        let dictation = try await store.journaledDictation("Remember that \(words)")
        let id = try await store.tell(words, dictation: dictation)
        _ = try await store.memoryForgetQuestion(id: id)
        try await store.save("The crane is broken", from: .taken(MemoryItem(.dictation, id: dictation)))
        try await store.answer("Jon.", reading: [try await store.openVersion(id)], cites: words)
        let question = try await store.memoryForgetQuestion(id: id)
        let before = try await rows()
        for (event, table) in [
            ("UPDATE", "ask_reply"), ("UPDATE", "ask_source"), ("UPDATE", "ask_conversation"),
            ("UPDATE", "ask_version"), ("DELETE", "agent_input_span"), ("UPDATE", "change_set"), ("DELETE", "memory"),
            ("DELETE", "memory_source"), ("INSERT", "meeting_purge_pending"), ("DELETE", "dictation"),
            ("DELETE", "recording"),
        ] {
            try await store.write {
                try $0.execute(
                    sql: "CREATE TRIGGER stuck BEFORE \(event) ON \(table) BEGIN SELECT RAISE(ABORT, 'stuck'); END")
            }
            await #expect(throws: DatabaseError.self, "\(event) \(table)") {
                try await store.forgetMemory(question, eraseDictation: true)
            }
            try await store.write { try $0.execute(sql: "DROP TRIGGER stuck") }
            #expect(try await rows() == before, "\(event) \(table)")
        }
        #expect(try await store.forgetMemory(question, eraseDictation: true))
        await store.close()
    }

    /// A recent dictation whose audio file is gone, the memory's own or any other, stops neither the question nor the
    /// Forget, now and at the next open (second look s02, s13).
    @Test(arguments: [true, false]) func aMissingAudioFileStopsNoForget(isItsOwn: Bool) async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.openJournalFixture()
        let token = memoryToken()
        let words = "Jon leads \(token)"
        let dictation = try await store.journaledDictation(isItsOwn ? "Remember that \(words)" : "Buy milk")
        let id = try await store.tell(words, dictation: isItsOwn ? dictation : nil)
        for file in regularFiles(under: fixture.support) where file.path.contains("PendingDictationAudio") {
            try FileManager.default.removeItem(at: file)
        }
        let question = try await store.memoryForgetQuestion(id: id)
        #expect(question.dictationIDs == (isItsOwn ? [dictation] : []) && question.savingDictationIDs.isEmpty)
        #expect(try await store.forgetMemory(question, eraseDictation: true))
        #expect(try await remains(of: token, store, fixture) == [])
        await store.close()
        let reopened = fixture.store()
        try await reopened.openJournalFixture()
        #expect(try await reopened.memories().isEmpty)
        #expect(try await remains(of: token, reopened, fixture) == [])
        let kept = try await reopened.withDatabase { try String.fetchAll($0, sql: "SELECT id FROM dictation") }
        #expect(kept == (isItsOwn ? [] : [dictation]))
        await reopened.close()
    }

    /// A dictation that the journal cannot hand over yet still holds the words, so nothing is forgotten until it can.
    @Test func forgetRefusesAnUnsettledDictation() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.openJournalFixture()
        let token = memoryToken()
        let dictation = try await store.journaledDictation("Remember that Jon leads \(token)", settled: false)
        let id = try await store.tell("Jon leads \(token)", dictation: dictation)
        let question = try await store.memoryForgetQuestion(id: id)
        #expect(question.dictationIDs == [dictation], "the owner can choose to keep it")
        #expect(question.savingDictationIDs == [dictation])
        // Asking again or a retention pass does not help.
        try await store.runRetention(at: askEpoch)
        await #expect(throws: MemoryError.stillSaving) { try await store.forgetMemory(question, eraseDictation: true) }
        await #expect(throws: MemoryError.stillSaving) { try await store.forget(id) }
        #expect(try await store.memories().count == 1)
        #expect(try await store.search(.chat, query: token).count == 1)
        let other = try await store.tell("Cameron leads Pier", dictation: dictation)
        #expect(try await store.forget(other, eraseDictation: false), "without the box it works")
        await store.close()
        let reopened = fixture.store()
        try await reopened.openJournalFixture()
        #expect(try await reopened.memories().count == 1, "it has to be asked again")
        #expect(try await reopened.memoryForgetQuestion(id: id).savingDictationIDs == [])
        #expect(try await reopened.forget(id))
        #expect(try await remains(of: token, reopened, fixture) == [])
        await reopened.close()
    }

    /// Words without spaces, and with signs that the search index drops or reads as its own.
    @Test(arguments: [
        "\u{7D04}\u{7FF0}\u{9818}\u{5C0E}\u{6D77}\u{6E2F}", "C\u{1F44D}\u{1F44D}", "\"Harbor\" OR NEAR(docks) * ^",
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

    /// Search operators, private-use signs and Halo's own mark: none of them stops a Forget or the next open.
    @Test(arguments: [
        "AND", "a \"b\" c", "NOT (x) OR y*", "it's -5% {halo_words : x}", "c++ + f#: 3^2",
        "\u{DC}n\u{EF}c\u{F6}d\u{E9} \u{DF} \u{130}stanbul", "a\nb\tc",
        "\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467} family trip", "\u{0E2A}\u{0E27}\u{0E31}\u{0E2A}\u{0E14}\u{0E35}",
        "\u{E000}x\u{E001} y", "[forgotten]",
    ])
    func oddWordsAreForgottenToo(words: String) async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let id = try await store.save(words, from: .typed(typed(words)))
        let reply = try await store.answer("So: \(words)")
        #expect(try await store.forget(id))
        #expect(try await store.replyText(reply.replyID) == "")
        await store.close()
        let reopened = fixture.store()
        try await reopened.open()
        #expect(try await askCount(reopened, "memory") == 0)
        await reopened.close()
    }

    /// An answer that repeats a wish is finished while the question is open: asked once more, and then it goes.
    @Test func anAnswerThatEndsMeanwhileIsCounted() async throws {
        try await withAskStore { store, _ in
            let words = "Answer in short words"
            let id = try await store.save(words, kind: .preference, from: .typed(typed(words)))
            let version = AskVersion(
                turnID: UUID().uuidString, ordinal: 1, text: "Why?", sentAt: askEpoch, lookIn: askScope())
            try await store.createConversation(firstVersion: version, attachments: [], at: askEpoch)
            let reply = try await store.beginReply(versionID: version.id, at: askEpoch)
            let question = try await store.memoryForgetQuestion(id: id)
            try await store.finishReply(
                id: reply, state: .done, text: "You said: answer in short words.", modelID: nil, durationMs: 1,
                sources: [], at: askEpoch)
            await #expect(throws: MemoryError.changed) {
                try await store.forgetMemory(question, eraseDictation: true)
            }
            #expect(try await store.forget(id))
            #expect(try await store.replyText(reply) == "")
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
            let details = try await store.replyDetails(conversationID: copied)
            #expect(copy.map { details[$0.id]?.isForgotten } == [false, true, true])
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

    /// The dictation is the request too, so an answer that cites it goes, in whatever words and also when the owner keeps
    /// the dictation (review M3).
    @Test(arguments: [true, false]) func anAnswerThatCitesTheSpokenRequestGoes(erases: Bool) async throws {
        try await withAskStore { store, fixture in
            let token = memoryToken()
            let words = "Jon leads \(token)"
            let dictation = try await store.insertDictation(
                rawText: "Remember that \(words)", cleanedText: nil, bundleID: nil, createdAt: askEpoch)
            let other = try await store.insertDictation(
                rawText: "The crane is broken", cleanedText: nil, bundleID: nil, createdAt: askEpoch)
            let id = try await store.tell(words, dictation: dictation)
            var replies: [String] = []
            for (text, item) in [("\(token) is led by Jon.", dictation), ("It is broken.", other)] {
                let version = AskVersion(
                    turnID: UUID().uuidString, ordinal: 1, text: "Who?", sentAt: askEpoch, lookIn: askScope())
                try await store.createConversation(firstVersion: version, attachments: [], at: askEpoch)
                let reply = try await store.beginReply(versionID: version.id, at: askEpoch)
                try await store.finishReply(
                    id: reply, state: .done, text: text, modelID: nil, durationMs: 1,
                    sources: [AskSourceRecord(number: 1, kind: "dictation", itemID: item, excerpt: text, title: text)],
                    at: askEpoch)
                replies.append(reply)
                replies.append(try await store.answer("So they do.", after: version).replyID)
            }
            #expect(try await store.memoryForgetQuestion(id: id).answers == 2)
            try await store.forget(id, eraseDictation: erases)
            var left: [String?] = []
            for reply in replies { left.append(try await store.replyText(reply)) }
            #expect(left == ["", "", "It is broken.", "So they do."], "and what followed it")
            #expect(try await store.search(.chat, query: token).isEmpty)
            if erases { #expect(try await remains(of: token, store, fixture) == []) }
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
            let shown = try await store.memoryForgetQuestion(id: id)
            try await store.answer("It is Jon.", reading: [version])
            for erases in [true, false] {
                await #expect(throws: MemoryError.changed) {
                    try await store.forgetMemory(shown, eraseDictation: erases)
                }
            }
            #expect(try await store.memories().count == 1, "nothing was written")
            await #expect(throws: MemoryError.notFound) { try await store.memoryForgetQuestion(id: "missing") }
            let now = try await store.memoryForgetQuestion(id: id)
            try await store.forgetMemory(now, eraseDictation: true)
            await #expect(throws: MemoryError.notFound) { try await store.forgetMemory(now, eraseDictation: true) }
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

    /// A linked copy is erased in Trash too.
    @Test func theRequestGoesFromACopyInTrash() async throws {
        try await withAskStore { store, fixture in
            let token = memoryToken()
            let words = "Jon leads \(token)"
            let sent = try await store.ask(toRemember: words)
            try await askAnswer(store, versionID: sent.version.id, text: "Noted.")
            let copy = try await store.branchConversation(throughVersionID: sent.version.id, at: askEpoch)
            let id = try await store.save(words, from: .asked(versionID: sent.version.id, range: sent.words))
            _ = try await store.trashConversation(id: copy, at: askEpoch)
            try await store.forget(id)
            #expect(try await remains(of: token, store, fixture) == [])
        }
    }

    /// The request starts with a line that many chats start with, and one chat was called like the words by its owner
    /// (second look N2). Only a chat that holds the request loses its title.
    @Test func anUnrelatedChatKeepsItsTitle() async throws {
        try await withAskStore { store, _ in
            func chat(_ text: String, called name: String? = nil) async throws -> (id: String, version: AskVersion) {
                let version = AskVersion(
                    turnID: UUID().uuidString, ordinal: 1, text: text, origins: typed(text), sentAt: askEpoch,
                    lookIn: askScope())
                try await store.createConversation(firstVersion: version, attachments: [], at: askEpoch)
                let id = try await store.chat(of: version)
                if let name { _ = try await store.renameConversation(id: id, title: name, at: askEpoch) }
                return (id, version)
            }
            let words = "Jon leads Harbor"
            let start = "Remember this:\n"
            let asked = try await chat(start + words)
            let copy = try await store.branchConversation(throughVersionID: asked.version.id, at: askEpoch)
            let milk = try await chat(start + "Buy milk", called: "Shopping")
            let rename = try #require(
                try await store.renameConversation(id: milk.id, title: "Remember this:", at: askEpoch))
            let named = try await chat("Is the crane broken?", called: words)
            let id = try await store.save(
                words,
                from: .asked(
                    versionID: asked.version.id, range: start.utf16.count..<(start + words).utf16.count))
            let question = try await store.memoryForgetQuestion(id: id)
            #expect(question.alsoIn.map(\.id) == [named.version.id], "a title that says it is named")
            try await store.forget(id)
            let titles = try await store.allConversations(before: nil, limit: 9).reduce(into: [:]) {
                $0[$1.id] = $1.title
            }
            #expect(titles[milk.id] == "Remember this:")
            #expect(titles[named.id] == words)
            for id in [asked.id, copy] { #expect(titles[id]?.contains("20") == true) }
            _ = try await store.undoChangeSet(id: rename, at: askEpoch)
            let first = try await store.allConversations(before: nil, limit: 9).first { $0.id == milk.id }
            #expect(first?.title == "Shopping", "its rename can still be undone")
        }
    }

    /// A card in another chat keeps the title the cited chat had then, whatever the card quotes and however the chat is
    /// called now (review M2).
    @Test(arguments: ["as Halo made it", "renamed before", "the chat is deleted"])
    func anOldTitleGoesFromEveryCard(chatWas: String) async throws {
        try await withAskStore { store, fixture in
            let token = memoryToken()
            let words = "Jon leads \(token)"
            let sent = try await store.ask(toRemember: words)
            let chat = try await store.chat(of: sent.version)
            let id = try await store.save(words, from: .typed(typed(words)))
            if chatWas != "the chat is deleted" {
                try await store.save(words, from: .asked(versionID: sent.version.id, range: sent.words))
            }
            let title = try #require(try await store.allConversations(before: nil, limit: 5).first?.title)
            #expect(title.contains(token))
            let other = try await store.answer("The crane is broken.")
            try await store.write { db in
                try db.execute(
                    sql: """
                        INSERT INTO ask_source (reply_id, number, kind, item_id, excerpt, title)
                        VALUES (?, 1, 'chat', ?, 'Is the crane broken?', ?)
                        """, arguments: [other.replyID, chat, title])
            }
            if chatWas == "renamed before" {
                _ = try await store.renameConversation(id: chat, title: "Plans", at: askEpoch)
            } else if chatWas == "the chat is deleted" {
                try await store.deleteConversationNow(id: chat)
            }
            try await store.forget(id)
            #expect(try await remains(of: token, store, fixture) == [])
            #expect(try await store.replyText(other.replyID) == "The crane is broken.", "only its title held the words")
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
            try await store.endMemory(id: id, on: on("2027-01-05"), at: later)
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
            let report = try #require(await reports.all.first)
            #expect(report.dictationIDs == [dictation], "Last Transcript in RAM goes either way")
            #expect(!report.erasesDictations && report.chatIDs.count == 1)
        }
    }

    /// Erasing the dictation takes what only it said or taught, so the question counts that too, and Forget checks it
    /// again (review M5).
    @Test(arguments: [true, false]) func theQuestionCountsWhatGoesWithTheDictation(erases: Bool) async throws {
        try await withAskStore { store, _ in
            let dictation = try await store.insertDictation(
                rawText: "Remember that Jon leads Harbor. The crane at pear seven is broken.", cleanedText: nil,
                bundleID: nil, createdAt: askEpoch)
            let id = try await store.tell("Jon leads Harbor", dictation: dictation)
            let crane = try await store.save("The crane is broken", from: .taken(MemoryItem(.dictation, id: dictation)))
            let told = try await store.tell("The crane is red", dictation: dictation)
            let both = try await store.save("Pier seven is open", from: .taken(MemoryItem(.dictation, id: dictation)))
            let note = try await store.createNote(title: "Piers", body: "Pier seven is open", at: askEpoch)
            try await store.save("Pier seven is open", from: .taken(MemoryItem(.note, id: note)))
            let broken = try await store.answer("It is broken.", reading: [try await store.openVersion(crane)])
            let jon = try await store.answer("It is Jon.", reading: [try await store.openVersion(id)])
            let early = try await store.memoryForgetQuestion(id: id)

            _ = try await store.learn(
                pairs: [LearnedPair(wrong: "pear seven", right: "Pier Seven")], via: .correction,
                from: .dictation(dictation))
            _ = try await store.addWord(term: "Hull")
            _ = try await store.learn(
                pairs: [LearnedPair(wrong: "hall", right: "Hull")], via: .correction, from: .dictation(dictation))
            let question = try await store.memoryForgetQuestion(id: id)
            #expect(question.answers == 1 && question.withDictations.answers == 2)
            #expect(question.withDictations.memories.map(\.memoryID) == [crane])
            #expect(question.withDictations.learnedWords == ["Pier Seven", "hall"], "the owner added Hull")

            if erases {
                await #expect(throws: MemoryError.changed) { try await store.forgetMemory(early, eraseDictation: true) }
                #expect(try await store.memories().count == 4)
            }
            let reports = Reports()
            // Without the box, what only the box takes does not matter.
            try await store.forgetMemory(erases ? question : early, eraseDictation: erases) { reports.all.append($0) }
            #expect(Set(try await store.memories().map(\.memoryID)) == (erases ? [told, both] : [crane, told, both]))
            #expect(try await store.replyText(jon.replyID) == "")
            #expect(try await store.replyText(broken.replyID) == (erases ? "" : "It is broken."))
            let chats = [try await store.chat(of: jon.version), try await store.chat(of: broken.version)]
            let reported = try #require(await reports.all.first?.chatIDs)
            #expect(chats.map(reported.contains) == [true, erases])
            let words = Set(try await store.dictionaryEntries().map(\.term))
            #expect(words == (erases ? ["Hull"] : ["Hull", "Pier Seven"]))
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

    /// Putting one of these back after Forget would bring the words back, so the question marks them (second look N3).
    @Test func theQuestionNamesWhatIsInTrash() async throws {
        try await withAskStore { store, _ in
            let words = "Jon leads Harbor"
            let id = try await store.save(words, from: .typed(typed(words)))
            let sent = try await store.ask(toRemember: words)
            _ = try await store.trashConversation(id: try await store.chat(of: sent.version), at: askEpoch)
            let named = try await store.answer("No.", question: "Is the crane broken?")
            let chat = try await store.chat(of: named.version)
            _ = try await store.renameConversation(id: chat, title: words, at: askEpoch)
            _ = try await store.trashConversation(id: chat, at: askEpoch)
            let note = try await store.createNote(title: "Plan", body: words, at: askEpoch)
            try await store.trashNote(id: note, at: askEpoch)
            let dictation = try await store.insertDictation(
                rawText: words, cleanedText: nil, bundleID: nil, createdAt: askEpoch)
            _ = try await store.trashDictations(ids: [dictation], at: askEpoch)
            let call = try await store.call(words)
            _ = try await store.trashMeeting(id: call, at: askEpoch)
            let places = try await store.memoryForgetQuestion(id: id).alsoIn
            #expect(Set(places.map(\.id)) == [sent.version.id, named.version.id, note, dictation, call])
            #expect(places.count == 5 && places.allSatisfy(\.isInTrash))
        }
    }

    /// What was sent or spoken to make a memory is not searched beside it, also when its words were corrected since, and
    /// also without its chat. Only Undo of the save and Forget make it an ordinary text again.
    @Test(arguments: ["Remember that Jon leads Harbor", "Jon leads Harbor"])
    func theRequestOfACorrectedMemoryIsNotSearched(spoken: String) async throws {
        try await withAskStore { store, _ in
            func dictated() async throws -> String {
                try await store.insertDictation(
                    rawText: spoken, cleanedText: nil, bundleID: nil, createdAt: askEpoch)
            }
            let dictation = try await dictated()
            let sent = try await store.ask(toRemember: "Jon leads Harbor", origin: .dictated, dictation: dictation)
            func hidden(_ ids: [String]) async throws -> [Bool] {
                let messages = try await store.memoryMessages()
                return ids.map(messages.isRequest)
            }
            let both = [sent.version.id, dictation]
            #expect(try await hidden(both) == [false, false])
            guard
                case .saved(let id, let save) = try await store.saveMemory(
                    "Jon leads Harbor", kind: .fact, from: .asked(versionID: sent.version.id, range: sent.words),
                    confirmed: false, at: askEpoch)
            else { throw MemoryError.notFound }
            #expect(try await hidden(both) == [true, true])

            let words = "Cameron leads Harbor"
            let correction = try await store.correctMemory(id: id, to: words, marks: typed(words), at: askEpoch)
            #expect(try await hidden(both) == [true, true], "the wrong words answer nothing")
            _ = try await store.undoChangeSet(id: correction, at: askEpoch)
            #expect(try await hidden(both) == [true, true])
            _ = try await store.undoChangeSet(id: save, at: askEpoch)
            #expect(try await hidden(both) == [false, false], "no memory is left beside them")

            // Corrected again, then Trash and Put Back, then the chat deleted for good.
            let again = try await store.save(
                "Jon leads Harbor", from: .asked(versionID: sent.version.id, range: sent.words))
            try await store.correctMemory(id: again, to: words, marks: typed(words), at: askEpoch)
            let chat = try await store.chat(of: sent.version)
            _ = try await store.trashConversation(id: chat, at: askEpoch)
            _ = try await store.restoreConversation(id: chat, at: askEpoch)
            _ = try await store.trashDictations(ids: [dictation], at: askEpoch)
            _ = try await store.restoreDictations(ids: [dictation], at: askEpoch)
            #expect(try await hidden(both) == [true, true], "put back, and the memory is still there")
            _ = try await store.trashConversation(id: chat, at: askEpoch)
            try await store.deleteConversationNow(id: chat)
            #expect(try await hidden([dictation]) == [true], "its chat is gone and the memory is not")
            try await store.forget(again, eraseDictation: false)
            #expect(try await hidden([dictation]) == [false], "the owner kept the dictation, as the question said")
        }
    }

    /// A wish is forgotten while an answer that read it is written. The answer may repeat it only at its end, so it stops.
    @Test func anAnswerBeingWrittenCannotBringAForgottenWishBack() async throws {
        try await withAskStore { store, fixture in
            let token = memoryToken()
            let words = "Answer in \(token) words"
            let wish = try await store.save(words, kind: .preference, from: .typed(typed(words)))
            let read = try await store.openVersion(wish)
            let done = try await store.answer("Cameron does.", reading: [read])
            var running: [String] = []
            for text in ["", "You asked me to"] {
                let version = AskVersion(
                    turnID: UUID().uuidString, ordinal: 1, text: "Who?", sentAt: askEpoch, lookIn: askScope())
                try await store.createConversation(firstVersion: version, attachments: [], at: askEpoch)
                let reply = try await store.beginReply(versionID: version.id, at: askEpoch)
                try await store.registerAskMeetingInputs(
                    replyID: reply, sources: [], previousReplies: [], memories: [read])
                if !text.isEmpty { try await store.updateReplyText(id: reply, text: text) }
                running.append(reply)
            }
            #expect(try await store.memoryForgetQuestion(id: wish).answers == 2)
            try await store.forget(wish)
            for reply in running {
                await #expect(throws: (any Error).self) {
                    try await store.finishReply(
                        id: reply, state: .done, text: "You asked me to answer in \(token) words.", modelID: nil,
                        durationMs: 1, sources: [], at: askEpoch)
                }
                #expect(try await store.replyText(reply) == "")
            }
            #expect(try await store.replyText(done.replyID) == "Cameron does.", "style alone clears no answer")
            #expect(try await remains(of: token, store, fixture) == [])
        }
    }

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
            let places = Set(question.alsoIn.map { "\($0.kind.rawValue) \($0.id)\($0.isInTrash ? " in Trash" : "")" })
            let similarRequest = try await store.memories().first { $0.memoryID == similar }?.sources.first?.id
            let message = try #require(other.selectedPath().first?.id)
            #expect(
                places == [
                    "note \(note)", "dictation \(dictation)", "meeting \(call)", "ask \(message)",
                    "ask \(similarRequest ?? "")", "note \(trashed) in Trash",
                ])
            #expect(question.similar.map(\.memoryID) == [similar])
        }
    }

    /// A summary can say it in words that the transcript does not have.
    @Test func theQuestionNamesACallWhoseSummarySaysIt() async throws {
        try await withAskStore { store, _ in
            let id = try await store.tell("Jon leads the Harbor project")
            let call = try await finishedMeeting(store, at: askEpoch, seconds: 2)
            try await store.replaceSegments(
                meetingID: call, track: .others, with: [MeetingSegmentDraft(startMs: 0, endMs: 900, text: "It is Jon")],
                engine: "ultra", ms: 1, redactionGeneration: 0)
            #expect(try await store.memoryForgetQuestion(id: id).alsoIn.isEmpty)
            let input = try #require(try await store.meetingSummaryInput(id: call))
            try await store.saveMeetingSummary(
                MeetingSummaryDraft(
                    template: "general", modelID: "test", milliseconds: 1, droppedLines: 0,
                    lines: [
                        .init(
                            kind: .decision, text: "The Harbor project: Jon leads it",
                            segmentIDs: input.segments.map(\.id))
                    ]), for: input, at: askEpoch)
            let places = try await store.memoryForgetQuestion(id: id).alsoIn
            #expect(places.map(\.id) == [call] && places.map(\.kind) == [.meeting])
        }
    }
}
