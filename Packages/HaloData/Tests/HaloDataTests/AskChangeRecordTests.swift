import Foundation
import HaloCore
import Testing

@testable import HaloData

/// What a change card shows of a step (add-agent-tools D14).
@Suite struct AskChangeRecordTests {
    private func created(_ store: LocalStore, _ reply: String, folder: String? = nil) async throws -> (String, String) {
        let step = AskStepWrite(replyID: reply, tool: "create_note")
        try await store.beginStep(step, at: askEpoch)
        let note = try await LocalStore.recordingStep(step) {
            try await store.createNote(
                title: "Harbor plan", body: "Dock first\nThen lights", folderID: folder, author: .agent,
                at: askEpoch + 10)
        }
        try await store.endStep(id: step.id)
        return (step.id, note)
    }

    @Test func aCreatedNoteShowsItsWholeTextAndFolder() async throws {
        try await withAskStore { store, _ in
            try await store.createFolder(name: "Harbor work", parentID: nil, at: askEpoch)
            let folder = try #require(try await store.folders().first { $0.name == "Harbor work" }).id
            let reply = try await runningReply(store).reply
            let (step, _) = try await created(store, reply, folder: folder)
            let card = try #require(try await store.askChanges(replyID: reply).first)
            #expect(card.id == step && card.step.state == .applied && card.step.undoState == .available)
            #expect(card.title == "Harbor plan" && card.folder == "Harbor work" && !card.isTrashed)
            #expect(card.before == "" && card.after == "Dock first\nThen lights" && !card.editedSince)
        }
    }

    @Test func anAdditionShowsBeforeAndAfterAndLiveTitle() async throws {
        try await withAskStore { store, _ in
            let note = try await store.createNote(title: "Plan", body: "One", at: askEpoch)
            let reply = try await runningReply(store).reply
            let step = AskStepWrite(replyID: reply, tool: "add_to_note")
            try await store.beginStep(step, itemKind: "note", itemID: note, at: askEpoch)
            try await LocalStore.recordingStep(step) { try await add(store, "Two", to: note) }
            try await store.endStep(id: step.id)
            try await store.commitNote(
                id: note, title: "Renamed", body: "One\nTwo\nMine", author: .owner, at: askEpoch + 60)
            let card = try #require(try await store.askChanges(replyID: reply).first)
            #expect(card.before == "One" && card.after == "One\nTwo")
            #expect(card.title == "Renamed" && card.folder == nil && card.editedSince)
        }
    }

    @Test func undoIsNotAnEditOfTheOwnerAndTrashShows() async throws {
        try await withAskStore { store, _ in
            let reply = try await runningReply(store).reply
            let (step, note) = try await created(store, reply)
            _ = try await store.undoStep(id: step, at: askEpoch + 60)
            let card = try #require(try await store.askChanges(replyID: reply).first)
            #expect(card.step.undoState == .undone && !card.editedSince)
            #expect(card.isTrashed && card.title == "Harbor plan")
            #expect(try await store.noteRecord(id: note)?.isTrashed == true)
        }
    }

    @Test func aPurgedNoteLeavesTheCardWithoutText() async throws {
        try await withAskStore { store, _ in
            let reply = try await runningReply(store).reply
            let (step, note) = try await created(store, reply)
            try await store.finishReply(
                id: reply, state: .done, text: "Made it.", modelID: nil, durationMs: 1, sources: [], at: askEpoch)
            try await store.deleteNoteNow(id: note)
            let cards = try await store.askChanges(replyID: reply)
            #expect(cards.map(\.id) == [step])
            #expect(cards.first?.title == nil && cards.first?.after == nil && cards.first?.before == nil)
        }
    }

    @Test func readsAndOtherRepliesAreLeftOut() async throws {
        try await withAskStore { store, _ in
            let reply = try await runningReply(store).reply
            try await store.saveStep(AskStepWrite(replyID: reply, tool: "search_library"), state: .read, at: askEpoch)
            try await store.saveStep(
                AskStepWrite(replyID: reply, tool: "create_note"), state: .failed, at: askEpoch)
            let cards = try await store.askChanges(replyID: reply)
            #expect(cards.map(\.step.state) == [.failed])
            #expect(cards.first?.title == nil && cards.first?.after == nil)
            #expect(try await store.askChanges(replyID: "nobody").isEmpty)
        }
    }

    /// The chat's details carry the cards, so an open chat sees a rename of the note.
    @Test func theChatDetailsFollowTheNote() async throws {
        try await withAskStore { store, _ in
            let (chat, version, reply) = try await runningReply(store)
            let (_, note) = try await created(store, reply)
            #expect(try await store.replyDetails(conversationID: chat)[version]?.changes.first?.title == "Harbor plan")
            try await store.commitNote(
                id: note, title: "Harbor", body: "Dock first\nThen lights", author: .owner, at: askEpoch + 60)
            let card = try #require(try await store.replyDetails(conversationID: chat)[version]?.changes.first)
            #expect(card.title == "Harbor" && card.editedSince)
        }
    }
}
