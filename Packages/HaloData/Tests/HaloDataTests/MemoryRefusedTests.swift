import Foundation
import GRDB
import HaloCore
import Synchronization
import Testing

@testable import HaloData

/// What the store refuses to remember, and Delete on a message that Halo refused (add-agent-memory D2, D4). The word
/// lists are tested in HaloCore.
@Suite struct MemoryRefusedTests {
    @Test func aRefusedSentenceIsNotSavedFromAnywhere() async throws {
        try await withAskStore { store, _ in
            let words = "my PIN is 4821"
            await #expect(throws: MemoryError.refused(.secret)) {
                try await store.saveMemory(
                    words, kind: .fact, from: .typed([AskInputSpan(0..<words.utf16.count, .typed)]), confirmed: true,
                    at: askEpoch)
            }
            let memories = try await askCount(store, "memory")
            #expect(memories == 0)
        }
    }

    /// Somebody else's health is never refused for good (1.10f): it waits for Save on the card, and then it is kept.
    @Test func healthOfSomebodyElseWaitsForSave() async throws {
        try await withAskStore { store, _ in
            let asked = try await store.ask(toRemember: "Jon has diabetes")
            let origin = MemoryOrigin.asked(versionID: asked.version.id, range: asked.words)
            await #expect(throws: MemoryError.needsSave) {
                try await store.saveMemory(
                    "Jon has diabetes", kind: .fact, from: origin, confirmed: false, at: askEpoch)
            }
            #expect(try await askCount(store, "memory") == 0)
            let saved = try await store.saveMemory(
                "Jon has diabetes", kind: .fact, from: origin, confirmed: true, at: askEpoch)
            guard case .saved = saved else {
                Issue.record("not saved")
                return
            }
        }
    }

    /// Own health needs Save, also in the exact form. In words the owner did not type it is somebody's health, and asks too.
    @Test func ownHealthNeedsSaveAndOwnWords() async throws {
        try await withAskStore { store, _ in
            let words = "I'm allergic to penicillin"
            let asked = try await store.ask(toRemember: words)
            let origin = MemoryOrigin.asked(versionID: asked.version.id, range: asked.words)
            await #expect(throws: MemoryError.needsSave) {
                try await store.saveMemory(words, kind: .fact, from: origin, confirmed: false, at: askEpoch)
            }
            let pasted = try await store.ask(toRemember: words, origin: .outside)
            let fromPaste = MemoryOrigin.asked(versionID: pasted.version.id, range: pasted.words)
            await #expect(throws: MemoryError.needsSave) {
                try await store.saveMemory(words, kind: .fact, from: fromPaste, confirmed: false, at: askEpoch)
            }
            let saved = try await store.saveMemory(words, kind: .fact, from: origin, confirmed: true, at: askEpoch)
            guard case .saved = saved else {
                Issue.record("not saved")
                return
            }
            let version = try #require(try await store.memories().first)
            await #expect(throws: MemoryError.refused(.secret)) {
                try await store.correctMemory(
                    version: version.id, to: "my password is tulip", marks: [AskInputSpan(0..<20, .typed)], at: askEpoch
                )
            }
            try await store.correctMemory(
                version: version.id, to: "I'm allergic to nuts", marks: [AskInputSpan(0..<20, .outside)], at: askEpoch)
            #expect(try await store.memories().map(\.taint) == [.thirdParty], "the pasted words keep their label")
        }
    }

    @Test func deleteErasesTheMessageItsCopiesItsAnswersAndItsDictation() async throws {
        try await withAskStore { store, _ in
            let dictation = try await store.insertDictation(
                rawText: "remember that my PIN is 4821", cleanedText: nil, bundleID: nil, createdAt: askEpoch)
            let asked = try await store.ask(toRemember: "my PIN is 4821", origin: .dictated, dictation: dictation)
            let kept = try await store.ask(toRemember: "Jon leads Harbor")
            try await store.saveMemory(
                "Jon leads Harbor", kind: .fact, from: .asked(versionID: kept.version.id, range: kept.words),
                confirmed: false, at: askEpoch)
            let reply = try await store.beginReply(versionID: asked.version.id, at: askEpoch)
            try await store.finishReply(
                id: reply, state: .done, text: "Not remembered. It is still in this chat.", modelID: nil,
                durationMs: nil, sources: [], at: askEpoch)
            let branch = try await store.branchConversation(throughVersionID: asked.version.id, at: askEpoch)
            let reported = Mutex<MemoryForgetReport?>(nil)
            #expect(
                try await store.eraseRefusedMessage(versionID: asked.version.id) { report in
                    reported.withLock { $0 = report }
                })
            #expect(reported.withLock { $0 }?.dictationIDs == [dictation])
            #expect(reported.withLock { $0 }?.chatIDs.contains(branch) == true)
            #expect(try await store.dictation(id: dictation) == nil)
            let left = try await store.withDatabase { db in
                try Int.fetchOne(
                    db, sql: "SELECT count(*) FROM ask_version WHERE instr(text, '4821') > 0")
            }
            #expect(left == 0)
            let copy = try #require(try await store.conversation(id: branch)?.selectedPath().first)
            #expect(copy.text == "[forgotten]" && copy.reply?.text == "" && copy.origins.isEmpty)
            #expect(try await store.memories().map(\.words) == ["Jon leads Harbor"])
            await #expect(throws: MemoryError.notFound) {
                try await store.eraseRefusedMessage(versionID: "gone")
            }
        }
    }

    /// The first message was remembered and its edit was refused: Delete leaves the message the memory came from.
    @Test func deleteLeavesAnEditThatAMemoryCameFrom() async throws {
        try await withAskStore { store, _ in
            let first = try await store.ask(toRemember: "Jon leads Harbor")
            try await store.saveMemory(
                "Jon leads Harbor", kind: .fact, from: .asked(versionID: first.version.id, range: first.words),
                confirmed: false, at: askEpoch)
            let text = "Remember that my PIN is 4821"
            let edit = AskVersion(
                turnID: first.version.turnID, ordinal: 2, text: text,
                origins: [AskInputSpan(0..<text.utf16.count, .typed)], sentAt: askEpoch, lookIn: askScope())
            try await store.addVersion(turnID: first.version.turnID, version: edit, attachments: [], select: true)
            try await store.eraseRefusedMessage(versionID: edit.id)
            let chat = try await store.chat(of: first.version)
            let turn = try #require(try await store.conversation(id: chat)?.turns.first)
            #expect(turn.versions.map(\.text) == ["Remember that Jon leads Harbor", "[forgotten]"])
        }
    }
}

/// What the card under a reply reads, and the start that a sentence names (add-agent-memory D3, D4).
@Suite struct MemoryCardTests {
    @Test func aMessageKnowsItsMemoryUntilItIsGone() async throws {
        try await withAskStore { store, _ in
            let asked = try await store.ask(toRemember: "Jon leads Harbor")
            let id = asked.version.id
            let chat = try await store.chat(of: asked.version)
            func saved(_ chat: String) async throws -> [String: AskSavedMemory] {
                var updates = try await store.observeAskConversation(id: chat).makeAsyncIterator()
                return try #require(try await updates.next()??.memories)
            }
            #expect(try await saved(chat).isEmpty)
            let result = try await store.saveMemory(
                "Jon leads Harbor", kind: .fact, from: .asked(versionID: id, range: asked.words), confirmed: false,
                at: askEpoch)
            guard case .saved(let memory, let change) = result else {
                Issue.record("not saved")
                return
            }
            #expect(try await saved(chat) == [id: AskSavedMemory(memoryID: memory, kind: .fact, undo: change)])
            // A copy of the chat shows the same memory. The same words again are one memory, which they cannot undo.
            let branch = try await store.branchConversation(throughVersionID: id, at: askEpoch)
            let copy = try #require(try await store.conversation(id: branch)?.selectedPath().first?.id)
            #expect(try await saved(branch) == [copy: AskSavedMemory(memoryID: memory, kind: .fact, undo: nil)])
            let again = try await store.ask(toRemember: "Jon leads Harbor")
            try await store.saveMemory(
                "Jon leads Harbor", kind: .fact, from: .asked(versionID: again.version.id, range: again.words),
                confirmed: false, at: askEpoch)
            let second = try await saved(try await store.chat(of: again.version))
            #expect(second[again.version.id] == AskSavedMemory(memoryID: memory, kind: .fact, undo: nil))
            // A corrected memory is still this one, and Undo is over.
            try await store.correctMemory(
                id: memory, to: "Jon runs Harbor", marks: typed("Jon runs Harbor"), at: askEpoch)
            #expect(try await saved(chat)[id] == AskSavedMemory(memoryID: memory, kind: .fact, undo: nil))
            let question = try await store.memoryForgetQuestion(id: memory)
            try await store.forgetMemory(question, eraseDictation: false)
            #expect(try await saved(chat).isEmpty)
        }
    }

    @Test func undoTakesItOutOfTheCard() async throws {
        try await withAskStore { store, _ in
            let asked = try await store.ask(toRemember: "Jon leads Harbor")
            let result = try await store.saveMemory(
                "Jon leads Harbor", kind: .fact, from: .asked(versionID: asked.version.id, range: asked.words),
                confirmed: false, at: askEpoch)
            guard case .saved(_, let change) = result else { return }
            #expect(try await store.undoChangeSet(id: change, at: askEpoch).state == .undone)
            let chat = try await store.chat(of: asked.version)
            var updates = try await store.observeAskConversation(id: chat).makeAsyncIterator()
            #expect(try await updates.next()??.memories.isEmpty == true)
        }
    }

    @Test(
        arguments: [
            ("Jon has worked at Harbor since March 3", "2026-03-03", "day"),
            ("Jon has worked at Harbor since March 3, 2025.", "2025-03-03", "day"),
            ("Jon has worked at Harbor since December 24", "2025-12-24", "day"),
            ("I have lived in Porto since June", "2026-06-01", "month"),
            ("I have lived in Porto since 2019", "2019-01-01", "year"),
            ("I have run since yesterday", "2026-12-18", "day"),
            ("I have run since last week", nil, nil), ("I have run since college", nil, nil),
            ("I have run since 2031", nil, nil), ("I have run since 0203", nil, nil),
            ("I have run since March 3, 203", nil, nil), ("Since March 3 Jon leads Harbor", nil, nil),
            ("Jon leads Harbor", nil, nil),
        ] as [(String, String?, String?)])
    func aStartIsReadOnlyWhenTheWordsName(words: String, day: String?, precision: String?) throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "en_US")
        let zone = try #require(TimeZone(identifier: "UTC"))
        let date = MemoryDate.said(in: words, now: noon("2026-12-19"), in: zone, calendar: calendar)
        #expect(date?.day == day && date?.precision.rawValue == precision)
    }

    @Test func theStoreStartsAFactWhereTheOwnerSaid() async throws {
        try await withAskStore { store, _ in
            let words = "Jon has worked at Harbor since 2001"
            let asked = try await store.ask(toRemember: words)
            try await store.saveMemory(
                words, kind: .fact, from: .asked(versionID: asked.version.id, range: asked.words), confirmed: false,
                at: askEpoch)
            let from = try #require(try await store.memories().first?.from)
            #expect(from.day == "2001-01-01" && from.precision == .year)
        }
    }
}
