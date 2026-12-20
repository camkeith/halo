import Foundation
import HaloCore
import Testing

@testable import HaloData

@Suite struct AskSearchTests {
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        return calendar
    }()

    private func query(_ text: String) -> SearchQuery {
        SearchQuery.parse(text, visibleKinds: [.chat, .dictation])
    }

    @Test func aPhraseOnlyInAFinishedReplyIsFoundByLibrarySearchNotByOwnWords() async throws {
        try await withAskStore { store, _ in
            let chat = try await askChat(store, text: "how did pricing go", answer: "the wombatreply was approved")
            let version = try #require(chat.selectedPath().first)
            let results = try await store.searchLibrary(query("wombatreply"), kinds: [.chat], calendar: calendar)
            let hit = try #require(results.groups.first?.hits.first)
            #expect(results.groups.map(\.kind) == [.chat])
            #expect(hit.id == chat.id)
            #expect(hit.versionID == version.id)
            #expect(hit.title == "how did pricing go")
            #expect(hit.excerpt?.contains("\u{E000}wombatreply\u{E001}") == true)
            let own = try await store.searchAskOwnWords(query("wombatreply"), excluding: nil, limit: 10)
            #expect(own.isEmpty)
            // The owner's words and the title are found by both.
            let mine = try await store.searchAskOwnWords(query("pricing"), excluding: nil, limit: 10)
            #expect(mine.map(\.id) == [chat.id])
            #expect(mine.first?.versionID == version.id)
            #expect(try await store.searchAskOwnWords(query("pricing"), excluding: chat.id, limit: 10).isEmpty)
        }
    }

    @Test func aStillWritingReplyIsNotIndexedYet() async throws {
        try await withAskStore { store, _ in
            let thread = AskThread.start(text: "question", lookIn: askScope(), at: askEpoch)
            let version = try #require(thread.selectedPath().first)
            try await store.createConversation(firstVersion: version, attachments: [], at: askEpoch)
            let reply = try await store.beginReply(versionID: version.id, at: askEpoch)
            try await store.updateReplyText(id: reply, text: "partial numbatword")
            let writing = try await store.searchLibrary(query("numbatword"), kinds: [.chat], calendar: calendar)
            #expect(writing.isEmpty)
            try await store.finishReply(
                id: reply, state: .stopped, text: "partial numbatword", modelID: nil, durationMs: nil, sources: [],
                at: askEpoch)
            let stopped = try await store.searchLibrary(query("numbatword"), kinds: [.chat], calendar: calendar)
            #expect(stopped.groups.first?.hits.count == 1)
        }
    }

    @Test(arguments: [AskReplyState.done, .stopped, .failed, .searchOnly])
    func finalReplyRejectsLateFinishWithoutChangingStoredAnswer(state: AskReplyState) async throws {
        try await withAskStore { store, _ in
            let thread = AskThread.start(text: "question", lookIn: askScope(), at: askEpoch)
            let version = try #require(thread.selectedPath().first)
            try await store.createConversation(id: thread.id, firstVersion: version, attachments: [], at: askEpoch)
            let reply = try await store.beginReply(versionID: version.id, at: askEpoch)
            try await store.updateReplyText(id: reply, text: "originalword so far")
            let dictation = try await store.insertDictation(
                rawText: "original", cleanedText: nil, bundleID: nil, createdAt: askEpoch)
            let source = AskSourceRecord(number: 1, kind: "dictation", itemID: dictation, excerpt: "original")
            let finishTime = askEpoch.addingTimeInterval(1)
            try await store.finishReply(
                id: reply, state: state, text: "originalword saved", modelID: "original-model", durationMs: 1_000,
                sources: [source], at: finishTime)
            let savedThread = try #require(try await store.conversation(id: thread.id))
            let savedDetails = try await store.replyDetails(conversationID: thread.id)
            let savedRows = try await store.recentConversations(limit: 1)
            #expect(savedDetails[version.id]?.sources == [source])

            await #expect(throws: StoreError.invalidChat) {
                try await store.finishReply(
                    id: reply, state: .done, text: "lateword replacement", modelID: "late-model", durationMs: 2_000,
                    sources: [], at: finishTime.addingTimeInterval(1))
            }

            #expect(try await store.conversation(id: thread.id) == savedThread)
            #expect(try await store.replyDetails(conversationID: thread.id) == savedDetails)
            #expect(try await store.recentConversations(limit: 1) == savedRows)
            let original = try await store.searchLibrary(query("originalword"), kinds: [.chat], calendar: calendar)
            #expect(original.groups.first?.hits.map(\.versionID) == [version.id])
            #expect(try await store.searchLibrary(query("lateword"), kinds: [.chat], calendar: calendar).isEmpty)
        }
    }

    @Test(arguments: [false, true])
    func guardedSearchFinishOnlyCommitsWithApproval(approved: Bool) async throws {
        try await withAskStore { store, fixture in
            let thread = AskThread.start(text: "localquestion", lookIn: askScope(), at: askEpoch)
            let version = try #require(thread.selectedPath().first)
            try await store.createConversation(id: thread.id, firstVersion: version, attachments: [], at: askEpoch)
            let reply = try await store.beginReply(versionID: version.id, at: askEpoch)
            let dictation = try await store.insertDictation(
                rawText: "local evidence", cleanedText: nil, bundleID: nil, createdAt: askEpoch)
            let source = AskSourceRecord(number: 1, kind: "dictation", itemID: dictation, excerpt: "local evidence")
            let evidence = AskEvidenceRecord(
                kinds: ["dictation"], passages: 1, items: 1,
                dates: AskSearchedDates(first: "2026-03-08", last: "2026-03-08", widened: true))
            let finishTime = askEpoch.addingTimeInterval(60)
            let before = try await store.recentConversations(limit: 1)

            do {
                try await store.finishReply(
                    id: reply, state: .searchOnly, text: "", modelID: nil, durationMs: nil, sources: [source],
                    evidence: evidence, approvingSearchOnlyCommit: { commit in if approved { try commit() } },
                    at: finishTime)
                #expect(approved)
            } catch AskSearchOnlyCommitError.approvalRevoked {
                #expect(!approved)
                #expect(try await store.recentConversations(limit: 1) == before)
                let pending = try await store.conversation(id: thread.id)?.selectedPath().first?.reply
                #expect(pending?.state.isFinal == false)
                let pendingResult = try await store.replyDetails(conversationID: thread.id)[version.id]
                #expect(pendingResult?.sources.isEmpty == true)
                #expect(pendingResult?.evidence == nil)
                try await store.finishReply(
                    id: reply, state: .done, text: "localfallback", modelID: "local-model", durationMs: 1_000,
                    sources: [source], evidence: evidence, at: finishTime)
            }

            let reopened = fixture.store()
            try await reopened.open()
            let saved = try #require(try await reopened.conversation(id: thread.id)?.selectedPath().first?.reply)
            #expect(saved.state == (approved ? .searchOnly : .done))
            #expect(saved.text == (approved ? "" : "localfallback"))
            let details = try await reopened.replyDetails(conversationID: thread.id)[version.id]
            #expect(details?.sources == [source])
            #expect(details?.evidence == evidence)
            let own = try await reopened.searchLibrary(query("localquestion"), kinds: [.chat], calendar: calendar)
            #expect(own.groups.first?.hits.map(\.id) == [thread.id])
            let local = try await reopened.searchLibrary(query("localfallback"), kinds: [.chat], calendar: calendar)
            #expect(local.isEmpty == approved)

            let branch = try await reopened.branchConversation(
                throughVersionID: version.id, at: finishTime.addingTimeInterval(1))
            let branched = try #require(try await reopened.conversation(id: branch)?.selectedPath().first)
            #expect(branched.id != version.id)
            #expect(branched.reply?.state == saved.state && branched.reply?.text == saved.text)
            #expect(try await reopened.replyDetails(conversationID: branch)[branched.id]?.sources == [source])
            await reopened.close()
        }
    }

    @Test func guardedSearchFinishRefusesProviderTextEvenWithApproval() async throws {
        try await withAskStore { store, _ in
            let thread = AskThread.start(text: "local question", lookIn: askScope(), at: askEpoch)
            let version = try #require(thread.selectedPath().first)
            try await store.createConversation(id: thread.id, firstVersion: version, attachments: [], at: askEpoch)
            let reply = try await store.beginReply(versionID: version.id, at: askEpoch)

            await #expect(throws: StoreError.invalidChat) {
                try await store.finishReply(
                    id: reply, state: .searchOnly, text: "providerword", modelID: nil, durationMs: nil, sources: [],
                    approvingSearchOnlyCommit: { try $0() }, at: askEpoch)
            }
            #expect(
                try await store.searchLibrary(query("providerword"), kinds: [.chat], calendar: calendar).isEmpty)
            let pending = try await store.conversation(id: thread.id)?.selectedPath().first?.reply
            #expect(pending?.state.isFinal == false)
            #expect(pending?.text.isEmpty == true)
        }
    }

    @Test func trashedChatsAreLeftOut() async throws {
        try await withAskStore { store, _ in
            let chat = try await askChat(store, text: "bilbyword question", answer: "bilbyword answer")
            try await store.trashConversation(id: chat.id, at: askEpoch)
            #expect(try await store.searchLibrary(query("bilbyword"), kinds: [.chat], calendar: calendar).isEmpty)
            #expect(try await store.searchAskOwnWords(query("bilbyword"), excluding: nil, limit: 5).isEmpty)
            #expect(try await store.search(.chat, query: "bilbyword").isEmpty)
            #expect(try await store.libraryRows(.chat).isEmpty)
        }
    }

    @Test func oneHitPerChatWithItsBestVersionAndFilters() async throws {
        try await withAskStore { store, _ in
            var chat = try await askChat(store, text: "dingoword once", answer: "dingoword dingoword dingoword")
            let first = try #require(chat.selectedPath().first)
            let followEdit = chat.append(text: "plain follow up", lookIn: askScope(), at: askEpoch)
            try await store.appendTurn(
                conversationID: chat.id, parentVersionID: first.id, version: followEdit, attachments: [])
            let later = try await askChat(
                store, text: "dingoword later", at: askEpoch.addingTimeInterval(3 * 86_400))
            let all = try await store.searchLibrary(query("dingoword"), kinds: [.chat], calendar: calendar)
            #expect(Set(all.groups.first?.hits.map(\.id) ?? []) == [chat.id, later.id])
            #expect(all.groups.first?.total == 2)
            let hit = try #require(all.groups.first?.hits.first { $0.id == chat.id })
            #expect(hit.versionID == first.id)
            let day = calendar.date(byAdding: .day, value: 2, to: askEpoch).map {
                $0.formatted(.iso8601.year().month().day())
            }
            let after = try await store.searchLibrary(
                query("dingoword after:\(try #require(day))"), kinds: [.chat], calendar: calendar)
            #expect(after.groups.first?.hits.map(\.id) == [later.id])
            let negated = try await store.searchLibrary(
                query("dingoword -later"), kinds: [.chat], calendar: calendar)
            #expect(negated.groups.first?.hits.map(\.id) == [chat.id])
            let typed = try await store.searchLibrary(
                query("type:chats dingoword"), kinds: [.chat, .dictation], calendar: calendar)
            #expect(typed.groups.map(\.kind) == [.chat])
            let filtersOnly = try await store.searchLibrary(
                query("after:\(try #require(day))"), kinds: [.chat], calendar: calendar)
            #expect(filtersOnly.groups.first?.hits.map(\.id) == [later.id])
            #expect(filtersOnly.groups.first?.hits.first?.versionID == nil)
            #expect(try await store.searchLibrary(query("has:audio"), kinds: [.chat], calendar: calendar).isEmpty)
        }
    }

    @Test func theSearchLogLineCarriesIntegersOnly() {
        let line = SearchLogLine(ms: 12, kinds: 1, hits: 3).text
        #expect(line.wholeMatch(of: /search ms=\d+ kinds=\d+ hits=\d+/) != nil)
    }
}
