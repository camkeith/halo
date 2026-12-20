import Foundation
import GRDB
import HaloCore
import Testing

@testable import HaloData

/// A fact never outlives its last evidence, and the owner's own words do not need any (add-agent-memory D6, task 1.6).
@Suite struct MemorySourceTests {
    enum Item: String, CaseIterable, Sendable { case note, meeting, dictation, chat }
    enum Deletion: CaseIterable, Sendable { case immediately, trash, trashWindow, all }

    private let words = "Harbor has two docks"

    /// Takes a fact from a new item. Pasted words in a message are the chat's, not the owner's.
    private func take(_ kind: Item, _ store: LocalStore, _ words: String) async throws -> (memory: String, item: String)
    {
        let item: String
        switch kind {
        case .note: item = try await store.createNote(title: memoryToken(), body: words, at: askEpoch)
        case .meeting: item = try await store.call(words)
        case .dictation:
            item = try await store.insertDictation(
                rawText: words, cleanedText: nil, bundleID: nil, createdAt: askEpoch)
        case .chat:
            let sent = try await store.ask(toRemember: words, origin: .outside)
            let memory = try await store.save(words, from: .asked(versionID: sent.version.id, range: sent.words))
            return (memory, try await store.chat(of: sent.version))
        }
        let place = MemoryItem(try #require(MemoryItem.Kind(rawValue: kind.rawValue)), id: item)
        return (try await store.save(words, from: .taken(place)), item)
    }

    private func trash(_ kind: Item, _ id: String, _ store: LocalStore, at time: Date = askEpoch) async throws {
        switch kind {
        case .note: try await store.trashNote(id: id, at: time)
        case .meeting: try await store.trashMeeting(id: id, at: time)
        case .dictation: _ = try await store.trashDictations(ids: [id], at: time)
        case .chat: try await store.trashConversation(id: id, at: time)
        }
    }

    private func erase(_ kind: Item, _ id: String, _ store: LocalStore, by deletion: Deletion = .immediately)
        async throws
    {
        switch (deletion, kind) {
        case (.immediately, .note), (.all, .note): try await store.deleteNoteNow(id: id)
        case (.immediately, .meeting), (.all, .meeting): try await store.deleteMeetingNow(id: id)
        case (.immediately, .dictation): try await store.deleteDictation(id: id)
        case (.all, .dictation): _ = try await store.deleteAllDictations()
        case (.immediately, .chat): try await store.deleteConversationNow(id: id)
        case (.all, .chat): _ = try await store.deleteAllConversationsNow()
        case (.trash, _):
            try await trash(kind, id, store)
            _ = try await store.emptyTrash()
        case (.trashWindow, _):
            try await trash(kind, id, store)
            try await store.runRetention(at: askEpoch.addingTimeInterval(31 * 86_400))
        }
    }

    private func removal(_ kind: Item, _ id: String) -> MemoryRemoval {
        switch kind {
        case .note: .notes([id])
        case .meeting: .meetings([id])
        case .dictation: .dictations([id])
        case .chat: .chats([id])
        }
    }

    // MARK: Erased

    @Test(arguments: Item.allCases, Deletion.allCases)
    func aFactGoesWithItsOnlySource(kind: Item, deletion: Deletion) async throws {
        try await withAskStore { store, fixture in
            let token = memoryToken()
            let (id, item) = try await take(kind, store, "Harbor has \(token)")
            // An edit does not cut it loose from its source.
            let edited = "Harbor has two \(token)"
            try await store.correctMemory(id: id, to: edited, marks: typed(edited), at: askEpoch)
            let version = try await store.openVersion(id)
            let used = try await store.answer("Two of them, says \(token).", reading: [version], cites: edited)
            let told = try await store.tell("Jon leads Harbor")

            let loss = try await store.memoryLoss(from: [removal(kind, item)])
            #expect(Set(loss.memories.map(\.memoryID)) == [id] && loss.memories.count == 2 && loss.answers == 1)
            // The chat of a told fact goes with Delete All Chats, and the fact stays.
            try await erase(kind, item, store, by: deletion)
            #expect(try await store.memories().map(\.memoryID) == [told])
            #expect(try await store.memoryHistory(id: id).isEmpty)
            if kind != .chat || deletion != .all { #expect(try await store.replyText(used.replyID) == "") }
            #expect(try await remains(of: token, store, fixture) == [])
        }
    }

    @Test(arguments: Item.allCases) func theOwnersOwnWordsStay(kind: Item) async throws {
        try await withAskStore { store, _ in
            let dictation = try await store.insertDictation(
                rawText: words, cleanedText: nil, bundleID: nil, createdAt: askEpoch)
            let sent = try await store.ask(toRemember: words, origin: .dictated, dictation: dictation)
            let id = try await store.save(words, from: .asked(versionID: sent.version.id, range: sent.words))
            for item in [(Item.dictation, dictation), (.chat, try await store.chat(of: sent.version))] {
                #expect(try await store.memoryLoss(from: [removal(item.0, item.1)]).memories.isEmpty)
                try await erase(item.0, item.1, store)
            }
            let left = try #require(try await store.memories().first)
            #expect(left.memoryID == id && left.made == .told && left.sources.isEmpty && left.isUsable)
        }
    }

    @Test func aFactStaysUntilTheLastOfItsSourcesGoes() async throws {
        try await withAskStore { store, _ in
            let (id, note) = try await take(.note, store, words)
            let (same, call) = try await take(.meeting, store, words)
            // A call is less trusted than the note, so it cannot hold the note's fact.
            #expect(same == id)
            #expect(try await store.memories().first?.sources.map(\.id) == [note])
            let (_, second) = try await take(.note, store, words)
            #expect(try await store.memoryLoss(from: [.notes([note])]).memories.isEmpty)
            #expect(try await store.memoryLoss(from: [.notes([note]), .notes([second])]).memories.count == 1)
            try await store.deleteNoteNow(id: note)
            #expect(try await store.memories().first?.sources.map(\.id) == [second])
            try await store.deleteNoteNow(id: second)
            #expect(try await store.memories().isEmpty)
            #expect(try await store.meeting(id: call) != nil)
        }
    }

    @Test func anUndoneNoteStaysWhileAMemoryCameFromIt() async throws {
        try await withAskStore { store, _ in
            let (id, note) = try await take(.note, store, words)
            #expect(try await store.deleteUnrememberedNote(id: note) == false)
            #expect(try await store.noteRecord(id: note) != nil)
            #expect(try await store.memories().map(\.memoryID) == [id])
            let plain = try await store.createNote(title: "Plain", body: words, at: askEpoch)
            #expect(try await store.deleteUnrememberedNote(id: plain))
            #expect(try await store.noteRecord(id: plain) == nil)
        }
    }

    @Test func keepHoldsTheFactForGood() async throws {
        try await withAskStore { store, _ in
            let (id, call) = try await take(.meeting, store, words)
            let version = try await store.openVersion(id)
            let used = try await store.answer("Two.", reading: [version])
            try await store.endMemory(id: id, on: on("2026-11-29"), at: askEpoch)
            try await store.keepMemories(ids: [id], at: askEpoch)
            try await store.keepMemories(ids: [id], at: askEpoch)
            #expect(try await store.memoryLoss(from: [.meetings([call])]).memories.isEmpty)
            try await store.deleteMeetingNow(id: call)
            let left = try await store.memoryHistory(id: id)
            #expect(left.count == 2 && left.allSatisfy { $0.sources.map(\.kind) == [.kept] })
            #expect(left.allSatisfy { $0.made == .taken && $0.taint == .mixed && $0.isUsable })
            #expect(try await store.replyText(used.replyID) == "Two.")
            try await store.forget(id)
            #expect(try await store.memoryHistory(id: id).isEmpty)
        }
    }

    @Test func aForgottenImportTakesItsFacts() async throws {
        try await withAskStore { store, _ in
            await store.setNoteIndexer(FakeNoteIndexer())
            try await store.beginVaultImport(sourceID: "batch", at: askEpoch)
            try await store.importVaultNote(
                VaultImportNote(
                    sourceID: "batch", entryID: "doc", noteID: "doc", title: "Doc", body: words, folders: [],
                    clipping: false, occurrences: []), at: askEpoch)
            try await store.finishVaultImport(sourceID: "batch")
            try await store.save(words, from: .taken(MemoryItem(.note, id: "doc")))
            let preview = try #require(try await store.vaultForgetPreview(sourceID: "batch"))
            _ = try await store.forgetVaultSource(confirming: preview)
            #expect(try await store.memories().isEmpty)
        }
    }

    // MARK: Trash, expiry, redaction and thinning

    @Test(arguments: Item.allCases) func trashOnlyGreysAFact(kind: Item) async throws {
        try await withAskStore { store, _ in
            let (id, item) = try await take(kind, store, words)
            try await trash(kind, item, store)
            var memory = try #require(try await store.memories().first)
            #expect(memory.memoryID == id && !memory.isUsable && memory.sources.first?.isInTrash == true)
            switch kind {
            case .note: try await store.restoreNote(id: item, at: askEpoch)
            case .meeting: _ = try await store.restoreMeeting(id: item, at: askEpoch)
            case .dictation: _ = try await store.restoreDictations(ids: [item], at: askEpoch)
            case .chat: try await store.restoreConversation(id: item, at: askEpoch)
            }
            memory = try #require(try await store.memories().first)
            #expect(memory.isUsable)
        }
    }

    /// The owner chose how long dictations and chats are kept, not how long a fact is.
    @Test func aWindowThatEndsLeavesTheFact() async throws {
        try await withAskStore { store, _ in
            let later = askEpoch.addingTimeInterval(40 * 86_400)
            let dictation = try await store.insertDictation(
                rawText: words, cleanedText: nil, bundleID: nil, createdAt: askEpoch)
            let first = try await store.save(words, from: .taken(MemoryItem(.dictation, id: dictation)))
            let (second, _) = try await take(.chat, store, "Harbor has three cranes")
            try await store.runRetention(at: later)
            #expect(try await store.dictation(id: dictation) == nil)
            #expect(try await store.applyAskRetention(keepDays: 30, at: later) == 1)
            let left = try await store.memories()
            #expect(Set(left.map(\.memoryID)) == [first, second] && left.allSatisfy(\.isUsable))
            for id in [first, second] { try await store.forget(id) }
            #expect(try await store.memories().isEmpty)
        }
    }

    /// A source that reached the end of its keeping time proves nothing any more, so the fact goes with the last one that
    /// does (review M4).
    @Test func anExpiredSourceDoesNotHoldAFact() async throws {
        try await withAskStore { store, _ in
            let dictation = try await store.insertDictation(
                rawText: words, cleanedText: nil, bundleID: nil, createdAt: askEpoch)
            let (id, note) = try await take(.note, store, words)
            try await store.save(words, from: .taken(MemoryItem(.dictation, id: dictation)))
            #expect(try await store.memories().first?.sources.map(\.isMissing) == [false, false])
            #expect(try await store.memoryLoss(from: [.notes([note])]).memories.isEmpty, "the dictation still says it")
            try await store.runRetention(at: askEpoch.addingTimeInterval(40 * 86_400))
            #expect(try await store.memories().first?.sources.map(\.isMissing) == [false, true])
            #expect(try await store.memories().first?.isUsable == true)
            try await store.trashNote(id: note, at: askEpoch)
            #expect(try await store.memories().first?.isUsable == false)
            #expect(try await store.memoryLoss(from: [.notes([note])]).memories.map(\.memoryID) == [id])
            try await store.deleteNoteNow(id: note)
            #expect(try await store.memoryHistory(id: id).isEmpty)
        }
    }

    /// Undo of an edit cannot bring back the version that went with its source.
    @Test func undoDoesNotReviveAFactWhoseSourceIsErased() async throws {
        try await withAskStore { store, _ in
            let (id, one) = try await take(.note, store, words)
            let next = "Harbor has three docks"
            let edit = try await store.correctMemory(id: id, to: next, marks: typed(next), at: askEpoch)
            let (_, two) = try await take(.note, store, next)
            try await store.deleteNoteNow(id: one)
            #expect(try await store.memoryHistory(id: id).map(\.words) == [next])
            _ = try await store.undoChangeSet(id: edit, at: askEpoch)
            #expect(try await store.memories().map(\.words) == [next])
            try await store.deleteNoteNow(id: two)
            #expect(try await store.memoryHistory(id: id).isEmpty)
        }
    }

    /// The library cannot follow a dictation that is still in the journal.
    @Test(arguments: [true, false]) func aFactFromARecentDictationWaitsForIt(isSettled: Bool) async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.openJournalFixture()
        let dictation = try await store.journaledDictation(words, settled: isSettled)
        let origin = MemoryOrigin.taken(MemoryItem(.dictation, id: dictation))
        if isSettled {
            try await store.save(words, from: origin)
            #expect(try await store.memories().first?.sources.map(\.isMissing) == [false])
        } else {
            await #expect(throws: MemoryError.stillSaving) { try await store.save(words, from: origin) }
        }
        await store.close()
    }

    @Test func aRedactedPassageTakesOnlyItsFacts() async throws {
        try await withAskStore { store, _ in
            let call = try await finishedMeeting(store, at: askEpoch, seconds: 3, state: .processing)
            try await store.replaceSegments(
                meetingID: call, track: .others, with: [MeetingSegmentDraft(startMs: 0, endMs: 900, text: words)],
                engine: "parakeetUltra", ms: 10)
            try await store.replaceSegments(
                meetingID: call, track: .me,
                with: [MeetingSegmentDraft(startMs: 1_500, endMs: 2_400, text: "Harbor opens in May")],
                engine: "parakeetUltra", ms: 10)
            try await store.setMeetingState(id: call, .done)
            let blocks = try await store.withDatabase {
                try String.fetchAll($0, sql: "SELECT id FROM transcript_block ORDER BY start_ms")
            }
            try #require(blocks.count == 2)
            try await store.save(words, from: .taken(MemoryItem(.meeting, id: call, blockID: blocks[0])))
            let kept = try await store.save(
                "Harbor opens in May", from: .taken(MemoryItem(.meeting, id: call, blockID: blocks[1])))
            try await store.save("Harbor is busy", from: .taken(MemoryItem(.meeting, id: call)))
            let segment = try await store.withDatabase {
                try String.fetchOne($0, sql: "SELECT id FROM transcript_segment WHERE start_ms = 0")
            }
            let removal = MemoryRemoval.redaction(meetingID: call, segmentID: try #require(segment))
            #expect(try await store.memoryLoss(from: [removal]).memories.count == 2, "an unknown place counts")
            try await store.redactMeetingSegment(meetingID: call, segmentID: try #require(segment))
            #expect(try await store.memories().map(\.memoryID) == [kept])
        }
    }

    @Test func historyThinningDropsOnlyThePlace() async throws {
        try await withAskStore { store, _ in
            let note = try await store.createNote(title: "Plan", body: words, at: askEpoch)
            try await store.save(
                words, from: .taken(MemoryItem(.note, id: note, range: 0..<words.utf16.count)))
            try await store.commitNote(
                id: note, title: "Plan", body: "Harbor has three docks", author: .owner,
                at: askEpoch.addingTimeInterval(60))
            #expect(try await store.memories().first?.sources.first?.range != nil)
            try await store.removeNoteHistory(id: note)
            let source = try #require(try await store.memories().first?.sources.first)
            #expect(source.id == note && source.revision == nil && source.range == nil)
        }
    }

    /// Deleting the chat that a told fact was said in also works when the fact was edited.
    @Test func undoOfAnEditSurvivesALostMessage() async throws {
        try await withAskStore { store, _ in
            let sent = try await store.ask(toRemember: words)
            let id = try await store.save(words, from: .asked(versionID: sent.version.id, range: sent.words))
            let edit = try await store.correctMemory(id: id, to: "Two docks", marks: typed("Two docks"), at: askEpoch)
            try await store.deleteConversationNow(id: try await store.chat(of: sent.version))
            #expect(try await store.undoChangeSet(id: edit, at: askEpoch).keptFields.isEmpty)
            #expect(try await store.memories().map(\.words) == [words])
        }
    }
}
