import Foundation
import GRDB
import HaloCore
import Testing

@testable import HaloData

/// `open_item` reads a whole item without the index, so its current chunks become inputs of the reply
/// (add-agent-tools D8).
@Suite struct AskOpenedItemTests {
    private func indexed(_ store: LocalStore) async throws {
        while try await store.advanceRetrievalBackfill(mayProceed: { true }) != .idle {}
    }

    @Test(.timeLimit(.minutes(2))) func deleteNowOfAnOpenedNoteErasesTheAnswer() async throws {
        try await withAskStore { store, _ in
            let note = try await store.createNote(title: "Plan", body: "openedharrier text", at: askEpoch)
            try await indexed(store)
            let reply = try await runningReply(store).reply
            #expect(try await store.registerAskOpenedItem(replyID: reply, kind: "note", itemID: note))
            try await store.updateReplyText(id: reply, text: "Partial")
            try await store.finishReply(
                id: reply, state: .done, text: "It says text.", modelID: nil, durationMs: 1, sources: [], at: askEpoch)
            #expect(try await replyState(store, reply).erased == false)
            try await store.deleteNoteNow(id: note)
            let erased = try await replyState(store, reply)
            #expect(erased.text == "" && erased.erased)
        }
    }

    /// While the answer runs, a change of the opened note ends it, as for a passage found by search, unless a step of
    /// it runs.
    @Test(.timeLimit(.minutes(2))) func anEditOfAnOpenedNoteEndsARunningAnswer() async throws {
        try await withAskStore { store, _ in
            let note = try await store.createNote(title: "Plan", body: "openedmerlin text", at: askEpoch)
            try await indexed(store)
            let reply = try await runningReply(store).reply
            #expect(try await store.registerAskOpenedItem(replyID: reply, kind: "note", itemID: note))
            try await store.updateReplyText(id: reply, text: "Partial")
            try await store.commitNote(id: note, title: "Plan", body: "changed", author: .owner, at: askEpoch + 60)
            #expect(try await replyState(store, reply).erased)
        }
    }

    @Test(.timeLimit(.minutes(2))) func aNoteNotIndexedYetRecordsNothing() async throws {
        try await withAskStore { store, _ in
            let note = try await store.createNote(title: "Plan", body: "openedkite", at: askEpoch)
            let reply = try await runningReply(store).reply
            #expect(try await store.registerAskOpenedItem(replyID: reply, kind: "note", itemID: note) == false)
            try await indexed(store)
            #expect(try await store.registerAskOpenedItem(replyID: reply, kind: "note", itemID: note))
            // An edit closes the old chunks; until the index catches up there is nothing current to record.
            try await store.commitNote(
                id: note, title: "Plan", body: "openedkite more", author: .owner, at: askEpoch + 1)
            let other = try await runningReply(store, "Again").reply
            #expect(try await store.registerAskOpenedItem(replyID: other, kind: "note", itemID: note) == false)
        }
    }

    @Test(.timeLimit(.minutes(2))) func trashOfAnOpenedMeetingErasesTheAnswer() async throws {
        try await withAskStore { store, _ in
            let meeting = try await finishedMeeting(store, at: askEpoch, state: .processing)
            try await store.replaceSegments(
                meetingID: meeting, track: .others,
                with: [MeetingSegmentDraft(startMs: 0, endMs: 900, text: "openedosprey agreed")],
                engine: "parakeetUltra", ms: 10)
            try await store.setMeetingState(id: meeting, .done)
            try await indexed(store)
            let reply = try await runningReply(store).reply
            #expect(try await store.registerAskOpenedItem(replyID: reply, kind: "meeting", itemID: meeting))
            try await store.finishReply(
                id: reply, state: .done, text: "They agreed.", modelID: nil, durationMs: 1, sources: [], at: askEpoch)
            try await store.trashMeeting(id: meeting, at: askEpoch + 60)
            #expect(try await replyState(store, reply).erased)
        }
    }

    @Test func onlyALiveRunningReplyRecords() async throws {
        try await withAskStore { store, _ in
            let note = try await store.createNote(title: "Plan", body: "openedtern", at: askEpoch)
            try await indexed(store)
            let chat = try await askChat(store, text: "Done already")
            let finished = try #require(try await store.conversation(id: chat.id)?.selectedPath().first?.reply?.id)
            await #expect(throws: StoreError.invalidChat) {
                try await store.registerAskOpenedItem(replyID: finished, kind: "note", itemID: note)
            }
            let reply = try await runningReply(store).reply
            try await erase(store, reply)
            await #expect(throws: (any Error).self) {
                try await store.registerAskOpenedItem(replyID: reply, kind: "note", itemID: note)
            }
            await #expect(throws: StoreError.invalidChat) {
                try await store.registerAskOpenedItem(replyID: reply, kind: "dictation", itemID: note)
            }
        }
    }
}

/// Rows of `list_items` (add-agent-tools D5).
@Suite struct AskItemRowsTests {
    @Test func notesFollowFolderTimeAndTrash() async throws {
        try await withAskStore { store, _ in
            try await store.createFolder(name: "Work", parentID: nil, at: askEpoch)
            let folder = try #require(try await store.folders().first).id
            let old = try await store.createNote(title: "Old", folderID: folder, at: askEpoch - 86_400 * 10)
            let filed = try await store.createNote(title: "Filed", folderID: folder, at: askEpoch)
            let loose = try await store.createNote(title: "", at: askEpoch + 1)
            let gone = try await store.createNote(title: "Gone", folderID: folder, at: askEpoch + 2)
            try await store.trashNote(id: gone, at: askEpoch + 3)
            try await store.createNote(title: "Template", isTemplate: true, at: askEpoch + 4)
            let all = try await store.askItemRows(kind: .note, limit: 10)
            #expect(all.map(\.id) == [loose, filed, old])
            #expect(all.first?.title == "Note" && all.allSatisfy { $0.label == .firstParty })
            #expect(try await store.askItemRows(kind: .note, folderIDs: [folder], limit: 10).map(\.id) == [filed, old])
            let week = DateInterval(start: askEpoch - 86_400, duration: 86_400 * 2)
            #expect(
                try await store.askItemRows(kind: .note, folderIDs: [folder], range: week, limit: 10).map(\.id) == [
                    filed
                ])
            #expect(try await store.askItemRows(kind: .note, limit: 1).map(\.id) == [loose])
            #expect(try await store.askItemRows(kind: .chat, limit: 10).isEmpty)
            #expect(try await store.askItemRows(kind: .note, folderIDs: [], limit: 10).isEmpty)
            #expect(try await store.askItemRows(kind: .note, folderIDs: ["none", folder], limit: 10).count == 2)
        }
    }

    @Test func aMeetingTitleFromAnInvitationIsMixed() async throws {
        try await withAskStore { store, _ in
            let typed = try await store.insertMeeting(title: "Standup", createdAt: askEpoch)
            let invited = try await store.insertMeeting(title: "Board review", createdAt: askEpoch + 1)
            try await store.withWrite { db in
                try db.execute(
                    sql: "UPDATE meeting SET calendar_series_key = 'series' WHERE id = ?", arguments: [invited])
            }
            let rows = try await store.askItemRows(kind: .meeting, limit: 10)
            #expect(rows.map(\.id) == [invited, typed])
            #expect(rows.map(\.label) == [.mixed, .firstParty])
        }
    }
}
