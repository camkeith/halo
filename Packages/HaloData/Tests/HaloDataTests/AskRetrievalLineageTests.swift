import Foundation
import GRDB
import HaloCore
import Testing

@testable import HaloData

@Suite struct AskRetrievalLineageTests {
    @Test(.timeLimit(.minutes(1)))
    func removedHistoryErasesCitedUncitedInheritedAndBranchedAnswers() async throws {
        try await withAskStore { store, fixture in
            let marker = "lineagejuniper"
            let note = try await store.createNote(title: "Plan", body: marker, at: askEpoch)
            try await index(store)
            let request = RetrievalLexicalQuery(
                query: .init(terms: [.init(text: marker)]), notes: .all, meetings: false)
            let passage = try #require(try await store.retrievalLexicalPage(request).passages.first)
            let (direct, directID) = try await waiting(store, "Question with citation")
            try await store.registerAskRetrievalInputs(replyID: directID, citations: [1: passage.citation])
            try await store.registerAskRetrievalInputs(replyID: directID, citations: [1: passage.citation])
            let (_, unrelatedID) = try await waiting(store, "Independent question")
            #expect(try await store.askRetrievalCitation(replyID: unrelatedID, number: 1) == nil)
            let otherSource = AskSourceRecord(number: 1, kind: "note", itemID: "other item")
            await #expect(throws: StoreError.conflict) {
                try await finish(store, directID, marker, sources: [otherSource])
            }
            let editedSource = AskSourceRecord(number: 1, kind: "note", itemID: note, excerpt: "caller text")
            try await finish(store, directID, marker, sources: [editedSource])
            let directQuote = try #require(try await store.askRetrievalCitation(replyID: directID, number: 1))
            #expect(directQuote.source.excerpt == marker)
            #expect(directQuote.version == passage.version && directQuote.spanOffsets == [0])
            #expect(try await store.askRetrievalCitation(replyID: directID, number: 2) == nil)

            let (uncited, uncitedID) = try await waiting(store, "Question without citation")
            try await store.registerAskRetrievalInputs(replyID: uncitedID, citations: [1: passage.citation])
            try await finish(store, uncitedID, marker)
            #expect(try await store.askRetrievalCitation(replyID: uncitedID, number: 1) == nil)
            let directVersion = try #require(try await store.conversation(id: direct)?.selectedPath().first)
            let branch = try await store.branchConversation(throughVersionID: directVersion.id, at: askEpoch)
            let branchReply = try #require(try await store.conversation(id: branch)?.selectedPath().first?.reply)
            #expect(
                try await store.askRetrievalCitation(replyID: branchReply.id, number: 1)?.version == passage.version)
            let uncitedReply = try #require(try await store.conversation(id: uncited)?.selectedPath().first?.reply)
            let (followup, followupID) = try await waiting(store, "Inherited question")
            try await store.registerAskMeetingInputs(
                replyID: followupID, sources: [], previousReplies: [uncitedReply])
            try await finish(store, followupID, marker)
            try await finish(store, unrelatedID, "Unrelated")

            let next = askEpoch.addingTimeInterval(60)
            try await store.commitNote(id: note, title: "Plan", body: "replacement", author: .owner, at: next)
            #expect(try await store.askRetrievalCitation(replyID: directID, number: 1)?.version == passage.version)
            var erasures = try await store.observeErasedAskMeetingReplies().makeAsyncIterator()
            #expect(try await erasures.next() == [])
            try await store.removeNoteHistory(id: note)
            #expect(try await erasures.next() == [directID, uncitedID, branchReply.id, followupID])
            await store.close()

            let reopened = fixture.store()
            try await reopened.open()
            for chat in [direct, uncited, branch, followup] {
                let version = try #require(try await reopened.conversation(id: chat)?.selectedPath().first)
                #expect(version.reply?.text == "" && version.reply?.state == .stopped)
            }
            let removed = try await reopened.replyDetails(conversationID: direct)[directVersion.id]?.sources.first
            #expect(removed?.excerptRemoved == true && removed?.excerpt == nil)
            #expect(try await reopened.askRetrievalCitation(replyID: directID, number: 1) == nil)
            #expect(try await askCount(reopened, "ask_reply_retrieval_input") == 0)
            #expect(try await askCount(reopened, "ask_retrieval_citation") == 0)
            #expect(
                try await reopened.withDatabase { db in
                    try Int.fetchOne(db, sql: "SELECT count(*) FROM ask_fts WHERE ask_fts MATCH ?", arguments: [marker])
                } == 0)
            #expect(!contains(Data(marker.utf8), in: try await decryptedPages(reopened)))
            await reopened.close()
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func movedNotesInvalidateAnActiveAnswerAndHideSettledCitationsUntilRestored() async throws {
        try await withAskStore { store, _ in
            try await store.createFolder(name: "Work", parentID: nil, at: askEpoch)
            let folder = try #require(try await store.folders().first).id
            let note = try await store.createNote(title: "Plan", body: "Juniper", folderID: folder, at: askEpoch)
            try await index(store)
            let request = RetrievalLexicalQuery(
                query: .init(terms: [.init(text: "Juniper")]), notes: .folders([folder]), meetings: false)
            let passage = try #require(try await store.retrievalLexicalPage(request).passages.first)
            let (saved, settled) = try await waiting(store, "Settled answer")
            try await store.registerAskRetrievalInputs(replyID: settled, citations: [1: passage.citation])
            let bound = try #require(try await store.askRetrievalCitation(replyID: settled, number: 1))
            try await finish(store, settled, "Juniper", sources: [bound.source])
            let (_, active) = try await waiting(store, "Active answer")
            try await store.registerAskRetrievalInputs(replyID: active, citations: [1: passage.citation])
            try await store.updateReplyText(id: active, text: "partial answer")
            try await store.fileNotes(ids: [note], folderID: nil, at: askEpoch)
            #expect(try await store.askRetrievalCitation(replyID: settled, number: 1) == nil)
            let details = try await store.replyDetails(conversationID: saved)
            #expect(details.values.first?.sources.first?.excerptRemoved == true)
            await #expect(throws: AskMeetingInputError.erased) {
                try await store.updateReplyText(id: active, text: "late answer")
            }
            let (_, late) = try await waiting(store, "Stale input")
            await #expect(throws: StoreError.conflict) {
                try await store.registerAskRetrievalInputs(replyID: late, citations: [1: passage.citation])
            }
            try await store.fileNotes(ids: [note], folderID: folder, at: askEpoch)
            #expect(try await store.askRetrievalCitation(replyID: settled, number: 1)?.source.excerpt == "Juniper")
            #expect(try await store.askRetrievalCitation(replyID: active, number: 1) == nil)
        }
    }

    @Test func clippedMeetingCitationSurvivesReopenAndIsErasedOnRetranscription() async throws {
        try await withAskStore { store, fixture in
            let meeting = try await finishedMeeting(store, at: askEpoch)
            let first = "out of scope"
            try await store.replaceSegments(
                meetingID: meeting, track: .others,
                with: [
                    .init(startMs: 0, endMs: 100, text: first), .init(startMs: 100, endMs: 200, text: "kept segment"),
                ],
                engine: "test", ms: 1)
            try await index(store)
            let range = DateInterval(start: askEpoch.addingTimeInterval(0.1), end: askEpoch.addingTimeInterval(0.2))
            let request = RetrievalLexicalQuery(query: .init(terms: [], range: range), notes: .none, meetings: true)
            let passage = try #require(try await store.retrievalLexicalPage(request).passages.first)
            let (chat, replyID) = try await waiting(store, "What was said?")
            try await store.registerAskRetrievalInputs(replyID: replyID, citations: [1: passage.citation])
            let bound = try #require(try await store.askRetrievalCitation(replyID: replyID, number: 1))
            #expect(bound.source.excerpt == "kept segment")
            #expect(bound.spanOffsets == [first.utf16.count + 1])
            try await finish(store, replyID, "kept segment", sources: [bound.source])
            await store.close()

            let reopened = fixture.store()
            try await reopened.open()
            #expect(try await reopened.askRetrievalCitation(replyID: replyID, number: 1)?.source == bound.source)
            let segment = try #require(
                try await reopened.meetingSegments(id: meeting).first { $0.text == "kept segment" })
            var locations = try await reopened.observeAskCitedLocation(replyID: replyID, number: 1).makeAsyncIterator()
            #expect(try await locations.next() == .some(.meeting(id: meeting, segmentID: segment.id)))
            try await reopened.replaceSegments(
                meetingID: meeting, track: .others, with: [.init(startMs: 100, endMs: 200, text: "new transcript")],
                engine: "test", ms: 1)
            #expect(try await reopened.askRetrievalCitation(replyID: replyID, number: 1) == nil)
            #expect(try await locations.next() == .some(nil))
            #expect(try await reopened.conversation(id: chat)?.selectedPath().first?.reply?.text == "")
            await reopened.close()
        }
    }

    @Test func forgettingAnImportedNoteAlsoErasesItsQuotedAndGeneratedText() async throws {
        try await withAskStore { store, fixture in
            let marker = "vaultlineageprinter"
            await store.setNoteIndexer(FakeNoteIndexer())
            try await store.beginVaultImport(sourceID: "batch", at: askEpoch)
            try await store.importVaultNote(
                VaultImportNote(
                    sourceID: "batch", entryID: "doc.md", noteID: "doc", title: "Imported", body: marker,
                    folders: [], clipping: false, occurrences: []), at: askEpoch)
            try await store.finishVaultImport(sourceID: "batch")
            try await index(store)
            let request = RetrievalLexicalQuery(
                query: .init(terms: [.init(text: marker)]), notes: .all, meetings: false)
            let passage = try #require(try await store.retrievalLexicalPage(request).passages.first)
            #expect(passage.taint == .thirdParty)
            let (chat, replyID) = try await waiting(store, "What did the import say?")
            try await store.registerAskRetrievalInputs(replyID: replyID, citations: [1: passage.citation])
            let bound = try #require(try await store.askRetrievalCitation(replyID: replyID, number: 1))
            try await finish(store, replyID, marker, sources: [bound.source])
            let preview = try #require(try await store.vaultForgetPreview(sourceID: "batch"))
            #expect(
                try await store.forgetVaultSource(confirming: preview)
                    == .forgotten(noteIDs: ["doc"], cleanupPending: false))
            await store.close()

            let reopened = fixture.store()
            try await reopened.open()
            #expect(try await reopened.askRetrievalCitation(replyID: replyID, number: 1) == nil)
            #expect(try await reopened.conversation(id: chat)?.selectedPath().first?.reply?.text == "")
            #expect(!contains(Data(marker.utf8), in: try await decryptedPages(reopened)))
            await reopened.close()
        }
    }

    private func waiting(_ store: LocalStore, _ prompt: String) async throws -> (String, String) {
        let thread = AskThread.start(text: prompt, lookIn: askScope(), at: askEpoch)
        let version = try #require(thread.selectedPath().first)
        try await store.createConversation(id: thread.id, firstVersion: version, attachments: [], at: askEpoch)
        return (thread.id, try await store.beginReply(versionID: version.id, at: askEpoch))
    }

    private func finish(
        _ store: LocalStore, _ id: String, _ text: String, sources: [AskSourceRecord] = []
    ) async throws {
        try await store.finishReply(
            id: id, state: .done, text: text, modelID: nil, durationMs: 1, sources: sources, at: askEpoch)
    }

    private func index(_ store: LocalStore) async throws {
        for _ in 0..<16 {
            if try await store.advanceRetrievalBackfill(mayProceed: { true }) == .idle { return }
        }
        Issue.record("Retrieval fixture did not drain")
    }
}
