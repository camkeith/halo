import Foundation
import GRDB
import HaloCore
import Testing

@testable import HaloData

@Suite struct AskMeetingLineageTests {
    @Test(.timeLimit(.minutes(1)), arguments: [false, true])
    func removingAMeetingInvalidatesUncitedInheritedBranchedAndStreamingReplies(purge: Bool) async throws {
        try await withAskStore { store, fixture in
            let marker = "uncitedcuprite"
            let meeting = try await store.insertMeeting(title: "Planning", createdAt: askEpoch)
            try await store.replaceSegments(
                meetingID: meeting, track: .me,
                with: [.init(startMs: 100, endMs: 200, text: marker)], engine: "test", ms: 1)
            let segment = try #require(try await store.meetingSegments(id: meeting).first)
            let input = AskSourceRecord(
                number: 1, kind: "meeting", itemID: meeting, excerpt: marker, meetingGeneration: 0)
            let (direct, directReplyID) = try await waitingReply(store, prompt: "Original question")
            try await store.registerAskMeetingInputs(replyID: directReplyID, sources: [input], previousReplies: [])
            try await finish(store, id: directReplyID, text: marker)
            let directVersion = try #require(try await store.conversation(id: direct)?.selectedPath().first)
            let directReply = try #require(directVersion.reply)
            let branch = try await store.branchConversation(throughVersionID: directVersion.id, at: askEpoch)

            let (inherited, inheritedReplyID) = try await waitingReply(store, prompt: "Follow-up question")
            try await store.registerAskMeetingInputs(
                replyID: inheritedReplyID, sources: [], previousReplies: [directReply])
            try await finish(store, id: inheritedReplyID, text: "Repeated \(marker)")
            let (active, activeReplyID) = try await waitingReply(store, prompt: "In flight")
            let branchReply = try #require(try await store.conversation(id: branch)?.selectedPath().first?.reply)
            try await store.registerAskMeetingInputs(
                replyID: activeReplyID, sources: [], previousReplies: [branchReply])
            try await store.updateReplyText(id: activeReplyID, text: "Partial \(marker)")
            let other = try await askChat(store, text: "Independent question", answer: "Unrelated")
            var changes = try await store.observeErasedAskMeetingReplies().makeAsyncIterator()
            #expect(try await changes.next()?.isEmpty == true)

            if purge {
                try await store.deleteMeetingNow(id: meeting)
            } else {
                try await store.redactMeetingSegment(meetingID: meeting, segmentID: segment.id)
            }
            #expect(try await changes.next() == Set([directReplyID, branchReply.id, inheritedReplyID, activeReplyID]))
            await #expect(throws: AskMeetingInputError.erased) {
                try await store.updateReplyText(id: activeReplyID, text: marker)
            }
            await #expect(throws: AskMeetingInputError.erased) {
                try await finish(store, id: activeReplyID, text: marker)
            }
            let (_, staleID) = try await waitingReply(store, prompt: "Stale attempt")
            await #expect(throws: StoreError.conflict) {
                try await store.registerAskMeetingInputs(replyID: staleID, sources: [input], previousReplies: [])
            }
            await #expect(throws: StoreError.conflict) {
                try await store.registerAskMeetingInputs(replyID: staleID, sources: [], previousReplies: [directReply])
            }
            await store.close()
            let reopened = fixture.store()
            try await reopened.open()
            for (chat, prompt) in [
                (direct, "Original question"), (inherited, "Follow-up question"),
                (branch, "Original question"), (active, "In flight"),
            ] {
                let version = try #require(try await reopened.conversation(id: chat)?.selectedPath().first)
                #expect(version.text == prompt && version.reply?.text == "" && version.reply?.state == .stopped)
            }
            #expect(try await reopened.conversation(id: other.id) == other)
            let hits = try await reopened.withDatabase { db in
                try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM ask_fts WHERE ask_fts MATCH ?", arguments: [marker])
            }
            #expect(hits == 0)
            #expect(!contains(Data(marker.utf8), in: try await decryptedPages(reopened)))
            await reopened.close()
        }
    }

    @Test func directCitedWritesRemainBoundAndOlderWritersCannotRestoreErasedText() async throws {
        try await withAskStore { store, fixture in
            let meeting = try await store.insertMeeting(title: "Planning", createdAt: askEpoch)
            let source = AskSourceRecord(
                number: 1, kind: "meeting", itemID: meeting, excerpt: "secret", meetingGeneration: 0)
            let (before, first) = try await waitingReply(store, prompt: "Before erasure")
            try await store.finishReply(
                id: first, state: .done, text: "citedcuprite", modelID: nil, durationMs: 1,
                sources: [source], at: askEpoch)
            try await store.deleteMeetingNow(id: meeting)
            let (after, late) = try await waitingReply(store, prompt: "After erasure")
            try await store.finishReply(
                id: late, state: .done, text: "latecuprite", modelID: nil, durationMs: 1,
                sources: [source], at: askEpoch)
            await #expect(throws: DatabaseError.self) {
                try await store.withWrite { db in
                    try db.execute(
                        sql: "UPDATE ask_reply SET text = 'restoredcuprite' WHERE id = ?", arguments: [first])
                }
            }
            await store.close()
            let reopened = fixture.store()
            try await reopened.open()
            for chat in [before, after] {
                let version = try #require(try await reopened.conversation(id: chat)?.selectedPath().first)
                #expect(version.reply?.text == "" && version.reply?.state == .stopped)
                let details = try await reopened.replyDetails(conversationID: chat)[version.id]
                #expect(details?.sources.first?.excerptRemoved == true && details?.sources.first?.excerpt == nil)
            }
            await reopened.close()
        }
    }

    private func waitingReply(_ store: LocalStore, prompt: String) async throws -> (String, String) {
        let thread = AskThread.start(text: prompt, lookIn: askScope(), at: askEpoch)
        let version = try #require(thread.selectedPath().first)
        try await store.createConversation(id: thread.id, firstVersion: version, attachments: [], at: askEpoch)
        let reply = try await store.beginReply(versionID: version.id, at: askEpoch)
        return (thread.id, reply)
    }

    private func finish(_ store: LocalStore, id: String, text: String) async throws {
        try await store.finishReply(
            id: id, state: .done, text: text, modelID: nil, durationMs: 1, sources: [], at: askEpoch)
    }
}
