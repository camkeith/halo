import Foundation
import HaloCore
import Testing

@testable import HaloData

/// What the Memory section reads and asks beside the store's own rules (add-agent-memory D3, D6, D7, task 1.10).
@Suite struct MemoryScreenTests {
    @Test func theListFollowsEveryChange() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let id = try await store.tell("I live in Boston")
        var lists = try await store.observeMemories().makeAsyncIterator()
        #expect(try await lists.next()?.versions.map(\.words) == ["I live in Boston"])

        let note = try await store.createNote(title: "Harbor", body: "Harbor has two docks.", at: askEpoch)
        let taken = try await store.save("Harbor has two docks", from: .taken(MemoryItem(.note, id: note)))
        var list = try #require(try await lists.next())
        while list.versions.count < 2 { list = try #require(try await lists.next()) }
        #expect(list.changedNotes.isEmpty)

        // Other words in the note leave the fact alone; losing its words marks it.
        for (body, isChanged) in [
            ("Harbor has two docks. And a crane.", false), ("Harbor has three docks.", true),
            ("**Harbor** has [two docks](https://example.com).", false),
        ] {
            let record = try #require(try await store.noteRecord(id: note))
            _ = try await store.saveNote(
                id: note, base: NoteBase(versionID: record.versionID, title: record.title), body: body, runs: nil,
                at: askEpoch)
            list = try await first(store.observeMemories())
            let version = try #require(list.versions.first { $0.memoryID == taken })
            #expect(list.changedNotes == (isChanged ? [version.id] : []), "\(body)")
        }

        try await store.trashNote(id: note, at: askEpoch)
        list = try await first(store.observeMemories())
        #expect(list.versions.first { $0.memoryID == taken }?.isUsable == false)

        try await store.endMemory(id: id, on: on("2026-11-29"), at: askEpoch)
        list = try await first(store.observeMemories())
        #expect(list.versions.first { $0.memoryID == id }?.until != nil, "ended ones stay in the list")
    }

    private func first(_ stream: AsyncThrowingStream<MemoryList, Error>) async throws -> MemoryList {
        for try await list in stream { return list }
        throw StoreError.notOpen
    }

    @Test(arguments: [
        ("I live in Boston", "I live in Lisbon", true),
        ("Cameron leads the Harbor project", "Jon leads the Harbor project", true),
        ("My favorite color is blue", "My favorite color is green", true),
        ("Jon leads the Harbor project", "Jon likes tea", false),
        ("I live in Boston", "The dentist is on Mill Road", false),
        ("I drink tea", "Jon likes tea with milk", false),
    ])
    func aNewMemoryFindsTheOneItMayReplace(_ old: String, _ new: String, _ isClose: Bool) async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let first = try await store.tell(old)
        let second = try await store.tell(new)
        #expect(try await store.closestMemory(to: second)?.memoryID == (isClose ? first : nil))
        // One that ended is not there to replace.
        try await store.endMemory(id: first, on: on("2026-11-29"), at: askEpoch)
        #expect(try await store.closestMemory(to: second) == nil)
    }

    @Test func aWishAndAFactDoNotReplaceEachOther() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        try await store.tell("I like short answers")
        let wish = try await store.save(
            "I like long answers", kind: .preference, from: .typed(typed("I like long answers")))
        #expect(try await store.closestMemory(to: wish) == nil)
    }

    @Test func aMessageNamesItsChat() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let sent = try await store.ask(toRemember: "I live in Boston")
        let chat = try await store.chat(of: sent.version)
        let found = try await store.memoryChats(of: [sent.version.id, "none"])
        #expect(found.keys.sorted() == [sent.version.id])
        #expect(found[sent.version.id]?.id == chat)
        #expect(found[sent.version.id]?.title == "Remember that I live in Boston")
    }

    /// Forget All is Forget for every memory, in one transaction, with the same question.
    @Test func forgetAllLeavesNoMemory() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.openJournalFixture()
        await #expect(throws: MemoryError.notFound) { try await store.memoryForgetQuestion(id: nil) }
        let token = memoryToken()
        let words = "Jon leads \(token)"
        let dictation = try await store.journaledDictation("Remember that \(words)")
        let told = try await store.tell(words, dictation: dictation)
        let ended = try await store.tell("I lived at \(token)")
        try await store.endMemory(id: ended, on: on("2026-11-29"), at: askEpoch)
        let reply = try await store.answer("\(words).", reading: [try await store.openVersion(told)]).replyID

        let question = try await store.memoryForgetQuestion(id: nil)
        #expect(question.answers == 1 && question.dictationIDs == [dictation])
        #expect(question.alsoIn.isEmpty && question.similar.isEmpty)

        // A memory that the question did not count stops it.
        let late = try await store.tell("I live in Boston")
        await #expect(throws: MemoryError.changed) {
            try await store.forgetMemory(question, eraseDictation: true)
        }
        try await store.forget(late)
        #expect(try await store.forgetMemory(question, eraseDictation: true))
        #expect(try await store.memories(includingPast: true).isEmpty)
        #expect(try await store.replyText(reply)?.contains(token) != true)
        #expect(try await remains(of: token, store, fixture).isEmpty)
    }

    /// A cited version is found by its own id, also after a correction, until it is forgotten.
    @Test func aCitedVersionIsFoundUntilItIsForgotten() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let id = try await store.tell("Jon sits on floor 2")
        let cited = try await store.openVersion(id)
        try await store.correctMemory(
            id: id, to: "Jon sits on floor 3", marks: typed("Jon sits on floor 3"), at: askEpoch)
        #expect(try await store.memory(version: cited)?.words == "Jon sits on floor 2")
        #expect(try await store.memory(version: cited)?.memoryID == id)
        try await store.forget(id)
        #expect(try await store.memory(version: cited) == nil)
    }

    /// Delete All Dictations and Delete All Chats count what each would take, and nothing of the other.
    @Test func deletingAllOfAKindCountsItsMemories() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        #expect(try await store.memoryLoss(fromAll: .dictation).memories.isEmpty)
        let first = try await store.insertDictation(
            rawText: "Harbor has two docks.", cleanedText: nil, bundleID: nil, createdAt: askEpoch)
        let trashed = try await store.insertDictation(
            rawText: "Harbor opens at six.", cleanedText: nil, bundleID: nil, createdAt: askEpoch)
        let ids = [
            try await store.save("Harbor has two docks", from: .taken(MemoryItem(.dictation, id: first))),
            try await store.save("Harbor opens at six", from: .taken(MemoryItem(.dictation, id: trashed))),
        ]
        try await store.tell("I live in Boston")
        _ = try await store.trashDictations(ids: [trashed], at: askEpoch)
        #expect(try await store.memoryLoss(fromAll: .dictation).memories.map(\.memoryID).sorted() == ids.sorted())
        #expect(try await store.memoryLoss(fromAll: .ask).memories.isEmpty, "the owner's own words stay")
    }

    @Test func keepCanBeUndoneWhileTheItemIsThere() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let note = try await store.createNote(title: "Harbor", body: "Harbor has two docks.", at: askEpoch)
        let id = try await store.save("Harbor has two docks", from: .taken(MemoryItem(.note, id: note)))
        try await store.keepMemories(ids: [id], at: askEpoch)
        #expect(try await store.memoryLoss(from: [.notes([note])]).memories.isEmpty)
        try await store.unkeepMemories(ids: [id])
        #expect(try await store.memoryLoss(from: [.notes([note])]).memories.map(\.memoryID) == [id])

        try await store.keepMemories(ids: [id], at: askEpoch)
        try await store.deleteNoteNow(id: note)
        await #expect(throws: MemoryError.changed) { try await store.unkeepMemories(ids: [id]) }
        #expect(try await store.memories().map(\.memoryID) == [id])
    }

    /// Replace or Keep Both is chosen once, also for the next window, and an Undo of a later edit does not forget it.
    @Test func theAnswerAboutACloseMemoryIsKept() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let asked = try await store.ask(toRemember: "Jon sits on floor 3")
        let saved = try await store.saveMemory(
            "Jon sits on floor 3", kind: .fact, from: .asked(versionID: asked.version.id, range: asked.words),
            confirmed: false, at: askEpoch)
        guard case .saved(let id, _) = saved else { throw MemoryError.notFound }
        let chat = try await store.chat(of: asked.version)
        func isAnswered() async throws -> Bool? {
            try await store.withDatabase {
                try MemoryStore.saved($0, conversationID: chat)[asked.version.id]?.hasAnsweredReplace
            }
        }
        #expect(try await isAnswered() == false)
        try await store.answerReplace(id: id)
        #expect(try await isAnswered() == true)
        let words = "Jon sits on floor 4"
        let version = try await store.openVersion(id)
        let edit = try await store.correctMemory(version: version, to: words, marks: typed(words), at: askEpoch)
        #expect(try await store.undoChangeSet(id: edit, at: askEpoch).state == .undone)
        #expect(try await isAnswered() == true)
    }

    /// An open page reads again when another item starts to say the memory, and when an item goes to Trash.
    @Test func thePlacesOfAMemoryAreFollowed() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        var changes = try await store.observeMemoryPlaces().makeAsyncIterator()
        var last = try #require(try await changes.next())
        func expectsNews(_ change: () async throws -> Void) async throws {
            try await change()
            let next = try #require(try await changes.next())
            #expect(next != last)
            last = next
        }
        var note = ""
        try await expectsNews {
            note = try await store.createNote(title: "Harbor", body: "Harbor has two docks.", at: askEpoch)
        }
        try await expectsNews { try await store.trashNote(id: note, at: askEpoch) }
        try await expectsNews { _ = try await store.ask(toRemember: "Harbor has two docks") }
        try await expectsNews {
            _ = try await store.insertDictation(
                rawText: "Harbor has two docks.", cleanedText: nil, bundleID: nil, createdAt: askEpoch)
        }
    }

    /// The text of a note that did not change is never read again, and a changed one is read once for all its facts.
    @Test func onlyAChangedNoteIsReadAgain() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let note = try await store.createNote(
            title: "Harbor", body: "Harbor has two docks. Harbor opens at six.", at: askEpoch)
        let docks = try await store.save("Harbor has two docks", from: .taken(MemoryItem(.note, id: note)))
        try await store.save("Harbor opens at six", from: .taken(MemoryItem(.note, id: note)))
        func read() async throws -> (changed: Set<String>, count: Int) {
            try await store.withDatabase { db in
                var count = 0
                let versions = try MemoryStore.versions(db, where: "expired_at IS NULL")
                let changed = try MemoryStore.changedNotes(db, versions) {
                    count += 1
                    return MemoryStore.plain($0)
                }
                return (changed, count)
            }
        }
        var result = try await read()
        #expect(result.changed.isEmpty && result.count == 0)
        let record = try #require(try await store.noteRecord(id: note))
        _ = try await store.saveNote(
            id: note, base: NoteBase(versionID: record.versionID, title: record.title),
            body: "Harbor has three docks. Harbor opens at six.", runs: nil, at: askEpoch)
        result = try await read()
        #expect(try await result.changed == [store.openVersion(docks)] && result.count == 1)
    }

    /// How often a stream spoke.
    private actor Count {
        private(set) var value = 0
        func add() { value += 1 }

        func reaches(_ goal: Int, at location: SourceLocation = #_sourceLocation) async throws {
            let deadline = ContinuousClock.now + .seconds(10)
            while value < goal, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
            #expect(value == goal, sourceLocation: location)
        }
    }

    /// Each way that words are erased is said once, and a deletion that takes no memory is not (D6).
    @Test func everyErasureIsHeard() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let heard = Count()
        let erasures = try await store.observeErasedWords()
        let reading = Task { for try await _ in erasures { await heard.add() } }
        defer { reading.cancel() }

        let plain = try await store.createNote(title: "Harbor", body: "Harbor opens at six.", at: askEpoch)
        try await store.deleteNoteNow(id: plain)
        let id = try await store.tell("Jon sits on floor 2")
        let corrected = try await store.openVersion(id)
        try await store.correctMemory(
            id: id, to: "Jon sits on floor 3", marks: typed("Jon sits on floor 3"), at: askEpoch)
        try await store.forget(id, version: corrected)
        try await heard.reaches(1)
        try await store.forget(id)
        try await heard.reaches(2)

        let note = try await store.createNote(title: "Harbor", body: "Harbor has two docks.", at: askEpoch)
        try await store.save("Harbor has two docks", from: .taken(MemoryItem(.note, id: note)))
        try await store.deleteNoteNow(id: note)
        try await heard.reaches(3)
        let refused = try await store.ask(toRemember: "Jon has diabetes")
        _ = try await store.eraseRefusedMessage(versionID: refused.version.id)
        try await heard.reaches(4)
    }

    /// A corrected version is in no list, so only the erasure tells an open page that it is gone.
    @Test func anOpenPageHearsOfARemovedVersion() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let id = try await store.save("Jon sits on floor 2", from: .typed(typed("Jon sits on floor 2")))
        let corrected = try await store.openVersion(id)
        try await store.correctMemory(
            id: id, to: "Jon sits on floor 3", marks: typed("Jon sits on floor 3"), at: askEpoch)
        let heard = Count()
        let places = try await store.observeMemoryPlaces()
        let reading = Task { for try await _ in places { await heard.add() } }
        defer { reading.cancel() }
        try await heard.reaches(1)
        // The first reading can be repeated while the observation starts.
        try await Task.sleep(for: .milliseconds(300))
        let before = await heard.value
        try await store.forget(id, version: corrected)
        try await heard.reaches(before + 1)
    }

    /// Delete on a refused message takes the dictation that spoke it, and what came only from there.
    @Test func aRefusedMessageCountsWhatItsDictationTakes() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let dictation = try await store.insertDictation(
            rawText: "Remember that Jon has diabetes. Harbor has two docks.", cleanedText: nil, bundleID: nil,
            createdAt: askEpoch)
        let refused = try await store.ask(toRemember: "Jon has diabetes", origin: .dictated, dictation: dictation)
        let version = refused.version.id
        #expect(try await store.memoryLoss(fromRefusedMessage: version).memories.isEmpty)
        let id = try await store.save("Harbor has two docks", from: .taken(MemoryItem(.dictation, id: dictation)))
        #expect(try await store.memoryLoss(fromRefusedMessage: version).memories.map(\.memoryID) == [id])
        _ = try await store.eraseRefusedMessage(versionID: version)
        #expect(try await store.memories().isEmpty)
    }
}
