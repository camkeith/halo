import AppKit
import HaloCore
import HaloUI
import Testing

@testable import Halo
@testable import HaloData
@testable import HaloModels

@Suite struct AskRunnerTests {
    private let date = Date(timeIntervalSince1970: 1_798_194_600)

    @Test func askRequestsUseAgentRoleAndPersistOnlyCitedSources() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let item = try await fixture.store.insertDictation(
            rawText: "We promised Dev the deck.", cleanedText: nil, bundleID: nil, createdAt: date)
        let (chatID, versionID) = try await savedQuestion(in: fixture.store, text: "What did we promise Dev?")
        let service = Service()
        let runner = AskRunner(store: fixture.store, service: service, tier: .gigabytes16)
        try await runner.enqueue(chatID: chatID, versionID: versionID, model: model)
        await runner.waitForReply(in: chatID)

        let requests = await service.requests
        let request = try #require(requests.first)
        #expect(requests.count == 1)
        #expect(request.role == .agent)
        #expect(request.maxTokens == AskPrompt.replyTokens)
        #expect(request.messages.last?.content.contains("We promised Dev the deck.") == true)
        let thread = try await fixture.store.conversation(id: chatID)
        let reply = try #require(thread?.version(id: versionID)?.reply)
        #expect(reply.state == .done)
        #expect(reply.text == "The deck [1], not [9].")
        #expect(reply.modelID == model.id)
        let details = try await fixture.store.replyDetails(conversationID: chatID)[versionID]
        #expect(details?.evidence?.passages == 1)
        #expect(details?.sources.map(\.itemID) == [item])
    }

    @Test(.timeLimit(.minutes(1))) func deletingMeetingInputRetiresALivePreviewAndItsLateEvents() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let store = fixture.store
        let meeting = try await store.insertMeeting(title: "Planning", createdAt: date)
        try await store.replaceSegments(
            meetingID: meeting, track: .me,
            with: [.init(startMs: 0, endMs: 5_000, text: "We decided the pricing stays at ten dollars.")],
            engine: "test", ms: 1)
        let version = AskVersion(
            turnID: UUID().uuidString, ordinal: 1, text: "What did we decide about pricing?",
            sentAt: date, lookIn: .init(shipped: [.meetings]), attachments: [])
        let chat = try await store.createConversation(firstVersion: version, attachments: [], at: date)
        let service = Service(hold: true, finalText: "Late terminal text", withholdCancellation: true)
        let runner = AskRunner(store: store, service: service, tier: .essentials)
        try await runner.enqueue(chatID: chat, versionID: version.id, model: model)
        let streamed = try await eventually { await runner.preview(in: chat)?.text == "The deck [1], not [9]." }
        if !streamed { await service.completeAll() }
        try #require(streamed)
        let request = try #require(await service.requests.first)
        #expect(request.messages.last?.content.contains("pricing stays at ten dollars") == true)

        try await store.deleteMeetingNow(id: meeting)
        let cancelled = try await eventually { await service.cancellations == [request.id] }
        await service.emitLateText()
        let settledBeforeServiceReturned = try await eventually { await !runner.hasPendingReply(in: chat) }
        await service.completeAll()
        await runner.waitForReply(in: chat)

        #expect(cancelled && settledBeforeServiceReturned)
        #expect(await runner.preview(in: chat) == nil)
        let after = try #require(try await store.conversation(id: chat)?.version(id: version.id))
        #expect(after.text == version.text && after.reply?.state == .stopped && after.reply?.text == "")
    }

    @Test(.timeLimit(.minutes(1))) func indexedAskUsesSectionTimeAndClearsTheLiveAnswerAfterPurge() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let store = fixture.store
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: date).addingTimeInterval(12 * 3_600)
        let yesterday = try #require(calendar.date(byAdding: .day, value: -1, to: today))
        let earlier = try #require(calendar.date(byAdding: .day, value: -3, to: today))
        let note = try await store.createNote(title: "Plan", body: "# Setup\nBaseline", at: earlier)
        try await store.commitNote(
            id: note, title: "Plan", body: "# Setup\nBaseline\n\n# Change\nJuniper launched.",
            author: .owner, at: yesterday)
        let outside = try await store.createNote(title: "Other", body: "Baseline", at: yesterday)
        try await store.commitNote(
            id: outside, title: "Other", body: "Juniper futurequarry.", author: .owner, at: today)
        try await indexNotes(for: store)
        let version = AskVersion(
            turnID: UUID().uuidString, ordinal: 1, text: "Juniper yesterday", sentAt: today,
            lookIn: .init(shipped: [.notes]))
        let chat = try await store.createConversation(firstVersion: version, attachments: [], at: today)
        let service = Service(hold: true, finalText: "Late text", withholdCancellation: true)
        let runner = AskRunner(store: store, service: service, tier: .essentials)
        try await runner.enqueue(chatID: chat, versionID: version.id, model: model)
        let started = try await eventually { await runner.preview(in: chat)?.text == "The deck [1], not [9]." }
        if !started { await service.completeAll() }
        try #require(started)
        let request = try #require(await service.requests.first)
        #expect(request.messages.last?.content.contains("Juniper launched.") == true)
        #expect(request.messages.last?.content.contains("futurequarry") == false)
        let replyID = try #require(try await store.conversation(id: chat)?.version(id: version.id)?.reply?.id)
        #expect(try await store.askRetrievalCitation(replyID: replyID, number: 1)?.source.itemID == note)

        try await store.deleteNoteNow(id: note)
        let cancelled = try await eventually { await service.cancellations == [request.id] }
        await service.emitLateText()
        await service.completeAll()
        await runner.waitForReply(in: chat)
        #expect(cancelled)
        let reply = try #require(try await store.conversation(id: chat)?.version(id: version.id)?.reply)
        #expect(reply.state == .stopped && reply.text.isEmpty)
        #expect(try await store.askRetrievalCitation(replyID: replyID, number: 1) == nil)
    }

    @Test(.timeLimit(.minutes(1))) func indexedPassagesDroppedFromPromptDoNotBecomeReplyInputs() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let store = fixture.store
        let left = try await store.createNote(
            title: "Left", body: "Juniper glade " + String(repeating: "forest ", count: 72), at: date)
        let right = try await store.createNote(
            title: "Right", body: "Juniper park " + String(repeating: "forest ", count: 72), at: date)
        try await indexNotes(for: store)
        let version = AskVersion(
            turnID: UUID().uuidString, ordinal: 1, text: "Juniper", sentAt: date,
            lookIn: .init(shipped: [.notes]))
        let chat = try await store.createConversation(firstVersion: version, attachments: [], at: date)
        let service = Service()
        let runner = AskRunner(store: store, service: service, tier: .essentials)
        let small = AskRunner.Model(id: model.id, contextTokens: 1_450)
        try await runner.enqueue(chatID: chat, versionID: version.id, model: small)
        await runner.waitForReply(in: chat)
        let request = try #require(await service.requests.first)
        #expect(request.messages.last?.content.contains("<passage n=\"1\"") == true)
        #expect(request.messages.last?.content.contains("<passage n=\"2\"") == false)
        let replyID = try #require(try await store.conversation(id: chat)?.version(id: version.id)?.reply?.id)
        let cited = try #require(try await store.askRetrievalCitation(replyID: replyID, number: 1)?.source.itemID)
        let dropped = cited == left ? right : left
        try await store.deleteNoteNow(id: dropped)
        #expect(try await store.conversation(id: chat)?.version(id: version.id)?.reply?.state == .done)
        try await store.deleteNoteNow(id: cited)
        #expect(try await store.conversation(id: chat)?.version(id: version.id)?.reply?.text == "")
    }

    @Test func indexedSearchOnlySavesTheQuoteWithItsReply() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let store = fixture.store
        let note = try await store.createNote(title: "Plan", body: "Juniper launched.", at: date)
        try await indexNotes(for: store)
        let version = AskVersion(
            turnID: UUID().uuidString, ordinal: 1, text: "Juniper", sentAt: date, lookIn: .init(shipped: [.notes]))
        let chat = try await store.createConversation(firstVersion: version, attachments: [], at: date)
        let runner = AskRunner(store: store, service: Service(), tier: .essentials)
        try await runner.enqueue(chatID: chat, versionID: version.id, model: nil)
        await runner.waitForReply(in: chat)
        let reply = try #require(try await store.conversation(id: chat)?.version(id: version.id)?.reply)
        #expect(reply.state == .searchOnly)
        let citation = try #require(try await store.askRetrievalCitation(replyID: reply.id, number: 1))
        #expect(citation.source.itemID == note && citation.source.excerpt == "Juniper launched.")
    }

    /// add-agent-tools 1.15a: the model reads the passage without the characters nobody sees, and its source keeps the
    /// note's own words and offsets, so the citation selects the right ones.
    @Test func hiddenCharactersStayOutOfThePromptAndInTheSource() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let store = fixture.store
        let body = "In\u{AD}tro \u{202E}first.\n\n# Move\nThe Juniper movers come on Mon\u{200B}day\u{E0049} at nine."
        let note = try await store.createNote(title: "Pl\u{200B}an", body: body, at: date)
        try await indexNotes(for: store)
        let version = AskVersion(
            turnID: UUID().uuidString, ordinal: 1, text: "When do the Juniper mov\u{2060}ers come?", sentAt: date,
            lookIn: .init(shipped: [.notes]))
        let chat = try await store.createConversation(firstVersion: version, attachments: [], at: date)
        let service = Service()
        let runner = AskRunner(store: store, service: service, tier: .essentials)
        try await runner.enqueue(chatID: chat, versionID: version.id, model: model)
        await runner.waitForReply(in: chat)
        let messages = try #require(await service.requests.first).messages
        #expect(messages.last?.content.hasPrefix("When do the Juniper movers come?") == true)
        #expect(messages.last?.content.contains("The Juniper movers come on Monday at nine.") == true)
        #expect(!messages.contains { InvisibleText.contains($0.content) })
        let sources = try #require(try await store.replyDetails(conversationID: chat)[version.id]).sources
        let source = try #require(sources.first)
        #expect(sources.count == 1 && source.itemID == note)
        let start = try #require(source.spanStart)
        let end = try #require(source.spanEnd)
        let cited = (body as NSString).substring(with: NSRange(start..<end))
        #expect(cited.contains("The Juniper movers come on Mon\u{200B}day\u{E0049} at nine."))
        #expect(source.excerpt == cited)
    }

    @Test func historicalAskLabelsSavedEarlierVersionsAndKeepsThemOutOfCurrentSearch() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let store = fixture.store
        let earlier = date.addingTimeInterval(-86_400)
        let note = try await store.createNote(title: "Plan", body: "Send it by rail.", at: earlier)
        try await store.commitNote(id: note, title: "Plan", body: "Send it by air.", author: .owner, at: date)
        try await indexNotes(for: store)

        let service = Service()
        let runner = AskRunner(store: store, service: service, tier: .essentials)
        for (question, includeEarlier) in [("Rail", false), ("Rail, include earlier versions", true)] {
            let version = AskVersion(
                turnID: UUID().uuidString, ordinal: 1, text: question, sentAt: date, lookIn: .init(shipped: [.notes]))
            let chat = try await store.createConversation(firstVersion: version, attachments: [], at: date)
            try await runner.enqueue(chatID: chat, versionID: version.id, model: model)
            await runner.waitForReply(in: chat)

            let request = try #require(await service.requests.last)
            let prompt = try #require(request.messages.last?.content)
            #expect(prompt.contains("Send it by rail.") == includeEarlier)
            #expect(prompt.contains("Earlier version,") == includeEarlier)
            let details = try await store.replyDetails(conversationID: chat)[version.id]
            #expect(details?.sources.map(\.itemID) == (includeEarlier ? [note] : []))
            #expect(details?.sources.first?.earlierVersionDate == (includeEarlier ? earlier : nil))
            if includeEarlier {
                let reply = try #require(try await store.conversation(id: chat)?.version(id: version.id)?.reply)
                let updates = try await store.observeAskCitedLocation(replyID: reply.id, number: 1)
                var locations = updates.makeAsyncIterator()
                #expect(
                    try await locations.next()
                        == .note(
                            title: "Plan", date: earlier, text: "Send it by rail.", range: 0..<16))
            }
        }
    }

    @Test func asOfAskRejectsCurrentFallbackAndRespectsTheRevisionBoundary() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let store = fixture.store
        let earlier = date.addingTimeInterval(-86_400)
        let note = try await store.createNote(title: "Plan", body: "Juniper by rail.", at: earlier)
        try await store.commitNote(id: note, title: "Plan", body: "Juniper by air.", author: .owner, at: date)
        try await indexNotes(for: store)
        _ = try await store.createNote(title: "Unindexed", body: "Juniper unindexed.", at: earlier)

        let service = Service()
        let runner = AskRunner(store: store, service: service, tier: .essentials)
        let cutoff = date.addingTimeInterval(-0.001)
        let queries = [(cutoff, "rail", "air"), (date, "air", "rail")]
        for (instant, eligible, excluded) in queries {
            let timestamp = StoreTime.retrievalStamp(from: instant)
            let version = AskVersion(
                turnID: UUID().uuidString, ordinal: 1, text: "Juniper as of \(timestamp)", sentAt: date,
                lookIn: .init(shipped: [.notes]))
            let chat = try await store.createConversation(firstVersion: version, attachments: [], at: date)
            try await runner.enqueue(chatID: chat, versionID: version.id, model: model)
            await runner.waitForReply(in: chat)

            let request = try #require(await service.requests.last)
            let prompt = try #require(request.messages.last?.content)
            #expect(prompt.contains("Juniper by \(eligible)."))
            #expect(!prompt.contains("Juniper by \(excluded)."))
            #expect(!prompt.contains("Juniper unindexed."))
            let details = try await store.replyDetails(conversationID: chat)[version.id]
            #expect(details?.sources.map(\.itemID) == [note])
        }
    }

    @Test func asOfWithNoRoomForPassagesIsSearchOnly() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let store = fixture.store
        _ = try await store.createNote(
            title: "Plan", body: "Juniper by rail. " + String(repeating: "forest ", count: 80), at: date)
        try await indexNotes(for: store)
        let version = AskVersion(
            turnID: UUID().uuidString, ordinal: 1, text: "Juniper as of \(StoreTime.retrievalStamp(from: date))",
            sentAt: date, lookIn: .init(shipped: [.notes]))
        let chat = try await store.createConversation(firstVersion: version, attachments: [], at: date)
        let service = Service()
        let runner = AskRunner(store: store, service: service, tier: .essentials)
        try await runner.enqueue(chatID: chat, versionID: version.id, model: .init(id: model.id, contextTokens: 1_280))
        await runner.waitForReply(in: chat)
        let reply = try #require(try await store.conversation(id: chat)?.version(id: version.id)?.reply)
        let details = try await store.replyDetails(conversationID: chat)[version.id]
        #expect(details?.evidence?.passages == 1)
        #expect(reply.state == .searchOnly && reply.modelID == nil && details?.failure == nil)
        #expect(reply.text == "I couldn’t find indexed passages for that time in the selected notes and meetings.")
        #expect(await service.requests.isEmpty)
    }

    @Test(arguments: [false, true]) func oversizedMessageKeepsAttemptedModel(waiting: Bool) async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let text = String(repeating: "Juniper ", count: 500)
        let (chat, version) = try await savedQuestion(in: fixture.store, text: text)
        let service = Service()
        let runner = AskRunner(store: fixture.store, service: service, tier: .essentials)
        let wait: @Sendable () async throws -> Bool = {
            Issue.record("An oversized question should not wait for a model")
            return true
        }
        let small = AskRunner.Model(id: model.id, contextTokens: 1_450, waitUntilReady: waiting ? wait : nil)
        try await runner.enqueue(chatID: chat, versionID: version, model: small)
        await runner.waitForReply(in: chat)
        let reply = try #require(try await fixture.store.conversation(id: chat)?.version(id: version)?.reply)
        let details = try await fixture.store.replyDetails(conversationID: chat)[version]
        #expect(reply.state == .failed && reply.modelID == small.id)
        #expect(details?.failure == AskLogLine.FailureReason.tooLong.rawValue)
        #expect(await service.requests.isEmpty)
    }

    @Test func unresolvedAsOfAsksForADateWithoutInvokingTheModel() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let store = fixture.store
        let version = AskVersion(
            turnID: UUID().uuidString, ordinal: 1, text: "Juniper as of the recurring planning meeting",
            sentAt: date, lookIn: .init(shipped: [.notes]))
        let chat = try await store.createConversation(firstVersion: version, attachments: [], at: date)
        let service = Service()
        let runner = AskRunner(store: store, service: service, tier: .essentials)
        try await runner.enqueue(chatID: chat, versionID: version.id, model: model)
        await runner.waitForReply(in: chat)

        #expect(await service.requests.isEmpty)
        let reply = try #require(try await store.conversation(id: chat)?.version(id: version.id)?.reply)
        #expect(reply.state == .searchOnly)
        #expect(reply.text.contains("What date or time should I use?"))
    }

    private func indexNotes(for store: LocalStore) async throws {
        for _ in 0..<24 {
            if try await store.advanceRetrievalBackfill(mayProceed: { true }) == .idle { return }
        }
        Issue.record("Retrieval fixture did not drain")
    }

    @Test(.timeLimit(.minutes(1))) func closingTheStoreDropsUnsavedAnswersAndReopenRestartsTheObserver() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let store = fixture.store
        let runner = AskRunner(
            store: store, service: Service(), tier: .essentials,
            beforeSavingReply: { write in if write == .finish { throw StoreError.fileSystem } })
        for text in ["First question", "After reopening"] {
            let (chat, version) = try await savedQuestion(in: store, text: text)
            try await runner.enqueue(chatID: chat, versionID: version, model: model)
            await runner.waitForReply(in: chat)
            #expect(await runner.preview(in: chat)?.saveFailed == true)
            await store.close()
            try #require(try await eventually { await runner.preview(in: chat) == nil })
            try await store.open()
        }
    }

    /// One message with the same bytes as a file Halo can't read, a text file and a pasted card (add-ask-web-search,
    /// "Same bytes with different current card metadata"): each readable card brings its own words and name.
    @Test func eachCardSendsItsOwnTextWhenItsBytesAreStoredAlready() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let store = fixture.store
        let bytes = Data("orchard".utf8)
        let opaque = AskDraftAttachment(data: bytes, kind: "file")
        let first = AskDraftAttachment(data: bytes, kind: "text", extractedText: "orchard as text")
        let second = AskDraftAttachment(data: bytes, kind: "pasted", extractedText: "orchard as paste")
        let service = Service()
        let runner = AskRunner(store: store, service: service, tier: .gigabytes16)
        func send(_ cards: [(AskDraftAttachment, String)], after parent: (chat: String, version: String)?) async throws
            -> (chat: String, version: String)
        {
            let version = AskVersion(
                turnID: UUID().uuidString, ordinal: 1, text: "What about the orchard?", sentAt: date,
                lookIn: .init(shipped: [.dictations]),
                attachments: cards.map { .init(blobHash: $0.0.hash, name: $0.1) })
            let drafts = cards.map(\.0)
            let chat: String
            if let parent {
                chat = parent.chat
                try await store.appendTurn(
                    conversationID: chat, parentVersionID: parent.version, version: version, attachments: drafts)
            } else {
                chat = try await store.createConversation(firstVersion: version, attachments: drafts, at: date)
            }
            try await runner.enqueue(
                chatID: chat, versionID: version.id, model: model, excerpts: AskRunner.excerpts(drafts))
            await runner.waitForReply(in: chat)
            return (chat, version.id)
        }
        func lastPrompt() async -> String { await service.requests.last?.messages.last?.content ?? "" }

        let opening = try await send([(opaque, "notes")], after: nil)
        #expect(await !lastPrompt().contains("orchard as"))
        let next = try await send([(opaque, "notes"), (first, "notes.txt"), (second, "Pasted text")], after: opening)
        let prompt = await lastPrompt()
        #expect(prompt.contains("orchard as text"))
        #expect(prompt.contains("orchard as paste"))
        #expect(prompt.contains("notes.txt"))
        _ = try await send([(opaque, "notes")], after: next)
        #expect(await !lastPrompt().contains("orchard as"))
        #expect(try await store.blob(hash: opaque.hash)?.extractedText == "orchard as text")
    }

    @Test func webTransportReceivesOnlyTheApprovedQuery() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let service = Service(hold: true)
        let recorder = WebRecorder()
        let web = try webSearch(recordingWith: recorder)
        let review = try #require(web.review(query: "Public weather"))
        let approval = review.approve()
        let runner = AskRunner(store: fixture.store, service: service, tier: .essentials, webSearch: web)
        let date = self.date
        let store = fixture.store
        let sources = ["HISTORY-CANARY", "ATTACHMENT-CANARY", "QUESTION-CANARY", "LOCAL-LEDGER-CANARY"]
        let (chatID, previousID) = try await savedQuestion(in: store, text: sources[0])
        _ = try await store.insertDictation(
            rawText: "Private weather " + sources[2] + " " + sources[3], cleanedText: nil, bundleID: nil,
            createdAt: date)
        let attachment = AskDraftAttachment(data: Data(sources[1].utf8), kind: "text", extractedText: sources[1])
        let version = AskVersion(
            turnID: UUID().uuidString, ordinal: 1, text: "weather " + sources[2], sentAt: date,
            lookIn: .init(shipped: [.dictations]),
            attachments: [.init(blobHash: attachment.hash, name: "PRIVATE-FILENAME.txt")])
        try await store.appendTurn(
            conversationID: chatID, parentVersionID: previousID, version: version, attachments: [attachment])
        try await runner.enqueue(chatID: chatID, versionID: version.id, model: model, webApproval: approval)
        let modelStarted = try await eventually { await service.requests.count == 1 }
        if !modelStarted { await service.completeAll() }
        try #require(modelStarted)

        let captured = await recorder.requests
        #expect(captured.count == 1)
        let sent = captured.first
        #expect(sent?.destination == review.destination)
        #expect(sent?.http.url?.absoluteString == "https://search.example.invalid/query")
        #expect(sent?.http.httpMethod == "POST")
        #expect(sent?.http.httpShouldHandleCookies == false)
        #expect(sent?.http.allHTTPHeaderFields == ["Content-Type": "application/json"])
        #expect(sent?.http.httpBody == Data(#"{"query":"Public weather"}"#.utf8))
        let sourceURL = try #require(URL(string: "https://source.example.invalid/"))
        #expect(
            await runner.preview(in: chatID)?.webSources == [
                .init(title: "Public source", url: sourceURL, provider: "Fixture Search")
            ])
        let modelPrompt = await service.requests.first?.messages.map(\.content).joined(separator: "\n")
        for text in sources + ["PRIVATE-FILENAME.txt"] {
            #expect(modelPrompt?.contains(text) == true, "Missing local fixture: \(text)")
        }

        await runner.stop(chatID: chatID)
        let (otherChat, otherVersion) = try await savedQuestion(in: store, text: "Another local question")
        try await runner.enqueue(chatID: otherChat, versionID: otherVersion, model: nil, webApproval: approval)
        await runner.waitForReply(in: otherChat)
        #expect(await recorder.requests.count == 1)
    }

    @Test func refusedWebSearchStillFinishesTheLocalReply() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let recorder = WebRecorder()
        let egress = ModelEgressPolicy(isOffline: false)
        let web = try webSearch(recordingWith: recorder, egress: egress)
        #expect(web.review(query: String(repeating: "é", count: 33)) == nil)
        #expect(web.review(query: "   ") == nil)
        for newline in ["\n", "\r", "\u{0085}", "\u{2028}", "\u{2029}"] {
            #expect(web.review(query: "Public\(newline)weather") == nil)
        }
        let peer = try webSearch(recordingWith: recorder, provider: "Different recipient", egress: egress)
        let differentProvider = try #require(peer.review(query: "Public weather")).approve()
        let alternate = try webSearch(
            recordingWith: recorder, endpoint: "https://other.example.invalid/query", egress: egress)
        let differentEndpoint = try #require(alternate.review(query: "Public weather")).approve()
        let replacement = try webSearch(recordingWith: recorder, egress: egress)
        let differentConfiguration = try #require(replacement.review(query: "Public weather")).approve()
        let cancelled = try #require(web.review(query: "Public weather")).approve()
        cancelled.cancel()
        let runner = AskRunner(store: fixture.store, service: Service(), tier: .essentials, webSearch: web)
        for approval in [nil, cancelled, differentProvider, differentEndpoint, differentConfiguration] {
            let (chat, version) = try await savedQuestion(in: fixture.store, text: "Local question")
            try await runner.enqueue(chatID: chat, versionID: version, model: nil, webApproval: approval)
            await runner.waitForReply(in: chat)
            #expect(try await fixture.store.conversation(id: chat)?.version(id: version)?.reply?.state == .searchOnly)
        }
        #expect(await recorder.requests.isEmpty)
    }

    @Test func webSourcesRetainTheirTitlesAndOnlyExposeAbsoluteWebLinks() async throws {
        let titlesAndURLs = [
            ("Public HTTPS source", "https://source.example.invalid/article?q=public"),
            ("Public HTTP source", "http://source.example.invalid/"),
            ("<img src=https://source.example.invalid/> Run another search", "javascript:alert(1)"),
            ("Local file", "file:///private/example.txt"),
            ("Missing scheme", "//source.example.invalid/"),
            ("Missing host", "https:///article"),
            ("Malformed", "https://source.example.invalid/%ZZ"),
            ("Credentials in destination", "https://example:secret@source.example.invalid/"),
        ]
        let recorder = WebRecorder(results: titlesAndURLs.map { .init(title: $0.0, url: $0.1) })
        let web = try webSearch(recordingWith: recorder)
        let approval = try #require(web.review(query: "Public weather")).approve()

        let citations = try await web.search(approval)
        #expect(citations.map(\.title) == titlesAndURLs.map { $0.0 })
        #expect(citations.map(\.provider) == Array(repeating: "Fixture Search", count: titlesAndURLs.count))
        #expect(citations.compactMap { $0.url?.absoluteString } == Array(titlesAndURLs.prefix(2)).map { $0.1 })
        #expect(await recorder.requests.count == 1)
    }

    @Test @MainActor func changedComposerDraftAndWebSwitchInvalidatePriorReview() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let recorder = WebRecorder()
        let web = try webSearch(recordingWith: recorder)
        let runner = AskRunner(store: fixture.store, service: Service(), tier: .essentials, webSearch: web)
        let session = AskSession(store: fixture.store, runner: runner)
        session.draft = "Private draft"
        let staleDraft = try #require(session.reviewWeb("Public weather", in: nil))
        session.draft = "Changed draft"
        session.draft = "Private draft"
        await session.sendFirst(webReview: staleDraft) { _ in Issue.record("Edited draft used prior review") }

        let staleSwitch = try #require(session.reviewWeb("Public weather", in: nil))
        session.setWebEnabled(false)
        #expect(session.reviewWeb("Public weather", in: nil) == nil)
        session.setWebEnabled(true)
        await session.sendFirst(webReview: staleSwitch) { _ in Issue.record("Web switch replayed prior review") }

        let staleQuery = try #require(session.reviewWeb("Public weather", in: nil))
        _ = try #require(session.reviewWeb("Public forecast", in: nil))
        await session.sendFirst(webReview: staleQuery) { _ in Issue.record("Edited query used prior review") }

        #expect(try await fixture.store.recentConversations(limit: 1).isEmpty)
        #expect(await recorder.requests.isEmpty)
        #expect(session.draft == "Private draft")
    }

    @Test(arguments: [false, true])
    @MainActor func startingANewChatInvalidatesTheUnsentWebReview(quick: Bool) async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let recorder = WebRecorder()
        let web = try webSearch(recordingWith: recorder)
        let runner = AskRunner(store: fixture.store, service: Service(), tier: .essentials, webSearch: web)
        let session = AskSession(store: fixture.store, runner: runner)
        let panel =
            quick
            ? QuickAskController(
                session: session, visibleFrame: { CGRect(x: 0, y: 0, width: 430, height: 940) },
                dictationKey: { "Fn" }, present: { _ in }, openInHalo: { _, _ in false }) : nil
        defer { panel?.hide() }
        panel?.summon()
        session.draft = "Private question"
        let stale = try #require(session.reviewWeb("Public weather", in: nil))

        if let panel {
            try #require(panel.canNewChat)
            #expect(panel.chatID == nil)
            panel.newChat()
        } else {
            let library = LibraryWindowModel(
                store: fixture.store, registry: .shipping, defaults: LibraryTestStore.defaults())
            library.state.select(.section(.ask))
            AskOwnerView.startNewChat(session: session, library: library)
        }

        var staleChat: String?
        await session.sendFirst(webReview: stale) { staleChat = $0 }
        if let staleChat { await runner.waitForReply(in: staleChat) }
        #expect(staleChat == nil)
        #expect(await recorder.requests.isEmpty)
        #expect(try await fixture.store.recentConversations(limit: 1).isEmpty)
        try #require(session.draft == "Private question")

        let fresh = try #require(session.reviewWeb("Public weather", in: nil))
        var freshChat: String?
        await session.sendFirst(webReview: fresh) { freshChat = $0 }
        let id = try #require(freshChat)
        await runner.waitForReply(in: id)
        let requests = await recorder.requests
        #expect(requests.count == 1)
        #expect(requests.first?.http.httpBody == Data(#"{"query":"Public weather"}"#.utf8))
        #expect(try await fixture.store.conversation(id: id)?.selectedPath().first?.text == "Private question")
    }

    @Test @MainActor func offlineStartupAndRevokedApprovalsMakeNoProviderRequests() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let defaults = LibraryTestStore.defaults()
        defaults.set(true, forKey: "network.offline")
        let app = AppDelegate(networkDefaults: defaults)
        let settings = app.modelEgressSettings
        let recorder = WebRecorder()
        let web = try webSearch(recordingWith: recorder, egress: settings.policy)
        let runner = AskRunner(store: fixture.store, service: Service(), tier: .essentials, webSearch: web)
        let main = AskSession(store: fixture.store, runner: runner)
        let quick = AskSession(store: fixture.store, runner: runner)
        main.draft = "Local question while Offline"
        quick.draft = "Another private question"

        #expect(settings.isOffline)
        #expect(main.reviewWeb("Public weather", in: nil) == nil)
        #expect(quick.reviewWeb("Public weather", in: nil) == nil)
        #expect(web.review(query: "Public weather") == nil)
        var localChat: String?
        await main.sendFirst { localChat = $0 }
        let local = try #require(localChat)
        await runner.waitForReply(in: local)
        #expect(try await fixture.store.conversation(id: local)?.selectedPath().last?.reply?.state == .searchOnly)

        settings.setOffline(false)
        let queued = try #require(web.review(query: "Public weather"))
        let pendingReview = try #require(quick.reviewWeb("Public weather", in: nil))
        settings.setOffline(true)
        settings.setOffline(false)
        await #expect(throws: CancellationError.self) { try await web.search(queued.approve()) }
        await quick.sendFirst(webReview: pendingReview) { _ in Issue.record("Reopened Offline reused a prior review") }
        #expect(quick.draft == "Another private question")
        #expect(await recorder.requests.isEmpty)

        let review = try #require(web.review(query: "Public weather"))
        let fresh = review.approve()
        let sources = try await web.search(fresh)
        #expect(sources.count == 1)
        #expect(web.canPublish(fresh))
        await #expect(throws: CancellationError.self) { try await web.search(review.approve()) }
        settings.setOffline(true)
        #expect(!web.canPublish(fresh))
        settings.setOffline(false)
        #expect(!web.canPublish(fresh))
        #expect(await recorder.requests.count == 1)
    }

    @Test @MainActor func offlineReleasesAReplyBeforeTheProviderReturns() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let app = AppDelegate(networkDefaults: LibraryTestStore.defaults())
        let settings = app.modelEgressSettings
        let recorder = WebRecorder(hold: true)
        let web = try webSearch(recordingWith: recorder, egress: settings.policy)
        let runner = AskRunner(store: fixture.store, service: Service(), tier: .essentials, webSearch: web)
        let quick = AskSession(store: fixture.store, runner: runner)
        quick.draft = "Private question"
        let approval = try #require(quick.reviewWeb("Public weather", in: nil))
        var chat: String?
        await quick.sendFirst(webReview: approval) { chat = $0 }
        let id = try #require(chat)
        let started = try await eventually { await recorder.requests.count == 1 }

        settings.setOffline(true)
        let finished = try await eventually { await !runner.hasPendingReply(in: id) }
        if !started || !finished { await recorder.release() }
        try #require(started)
        try #require(finished)
        #expect(try await fixture.store.conversation(id: id)?.selectedPath().last?.reply?.state == .searchOnly)
        #expect(await recorder.returnedFromCancellation == false)
        settings.setOffline(false)
        await recorder.release()
        #expect(try await eventually { await recorder.returnedFromCancellation })
        #expect(await runner.preview(in: id)?.webSources.isEmpty ?? true)
        #expect(await recorder.requests.count == 1)
    }

    @Test func redirectedWebSearchKeepsItsOnlyRequestAtTheApprovedEndpoint() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let recorder = WebRecorder()
        let endpoint = try #require(URL(string: "https://search.example.invalid/query"))
        let redirect = try #require(URL(string: "https://unapproved.example.invalid/query"))
        let web = try #require(
            AskWebSearch(
                provider: "Fixture Search", endpoint: endpoint, maximumQueryBytes: 64,
                egress: ModelEgressPolicy(isOffline: false)
            ) { request in
                _ = await recorder.record(request)
                return .redirect(redirect)
            })
        let approval = try #require(web.review(query: "Public weather")).approve()
        let runner = AskRunner(store: fixture.store, service: Service(), tier: .essentials, webSearch: web)
        let (chat, version) = try await savedQuestion(in: fixture.store, text: "Private local question")
        try await runner.enqueue(chatID: chat, versionID: version, model: nil, webApproval: approval)
        await runner.waitForReply(in: chat)
        #expect(try await fixture.store.conversation(id: chat)?.version(id: version)?.reply?.state == .searchOnly)
        #expect(await recorder.requests.map { $0.http.url } == [endpoint])
    }

    @Test func providerFailureLeavesTheLocalReplyAvailableWithoutRetrying() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let recorder = WebRecorder()
        let endpoint = try #require(URL(string: "https://search.example.invalid/query"))
        let web = try #require(
            AskWebSearch(
                provider: "Fixture Search", endpoint: endpoint, maximumQueryBytes: 64,
                egress: ModelEgressPolicy(isOffline: false)
            ) { request in
                _ = await recorder.record(request)
                throw URLError(.timedOut)
            })
        let approval = try #require(web.review(query: "Public weather")).approve()
        let runner = AskRunner(store: fixture.store, service: Service(), tier: .essentials, webSearch: web)
        let (chat, version) = try await savedQuestion(in: fixture.store, text: "Local question")
        try await runner.enqueue(chatID: chat, versionID: version, model: nil, webApproval: approval)
        await runner.waitForReply(in: chat)
        #expect(await recorder.requests.count == 1)
        #expect(try await fixture.store.conversation(id: chat)?.version(id: version)?.reply?.state == .searchOnly)
    }

    @Test func turningWebOffReleasesTheLocalReplyWhileTheProviderIsStillWaiting() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let recorder = WebRecorder(hold: true)
        let web = try webSearch(recordingWith: recorder)
        let approval = try #require(web.review(query: "Public weather")).approve()
        let service = Service(hold: true)
        let runner = AskRunner(store: fixture.store, service: service, tier: .essentials, webSearch: web)
        let (chat, version) = try await savedQuestion(in: fixture.store, text: "Local question")
        try await runner.enqueue(chatID: chat, versionID: version, model: nil, webApproval: approval)
        let webStarted = try await eventually { await recorder.requests.count == 1 }
        await runner.cancelWebSearch(in: chat, versionID: version)
        let localFinished = try await eventually { await !runner.hasPendingReply(in: chat) }
        if !localFinished { await recorder.release() }
        try #require(localFinished)
        #expect(webStarted)
        #expect(try await fixture.store.conversation(id: chat)?.version(id: version)?.reply?.state == .searchOnly)

        let next = AskVersion(
            turnID: UUID().uuidString, ordinal: 1, text: "Next local question", sentAt: date,
            lookIn: .init(shipped: [.dictations]))
        try await fixture.store.appendTurn(
            conversationID: chat, parentVersionID: version, version: next, attachments: [])
        try await runner.enqueue(chatID: chat, versionID: next.id, model: model)
        #expect(try await eventually { await service.requests.count == 1 })
        await recorder.release()
        #expect(try await eventually { await recorder.returnedFromCancellation })
        #expect(await runner.preview(in: chat)?.versionID == next.id)
        #expect(await runner.preview(in: chat)?.webSources.isEmpty == true)
        #expect(await recorder.requests.count == 1)
        await runner.stop(chatID: chat)
    }

    private func webSearch(
        recordingWith recorder: WebRecorder, provider: String = "Fixture Search",
        endpoint: String = "https://search.example.invalid/query",
        egress: ModelEgressPolicy = ModelEgressPolicy(isOffline: false)
    ) throws -> AskWebSearch {
        let url = try #require(URL(string: endpoint))
        return try #require(
            AskWebSearch(provider: provider, endpoint: url, maximumQueryBytes: 64, egress: egress) { request in
                .results(await recorder.record(request))
            })
    }

    private actor WebRecorder {
        private(set) var requests: [AskWebSearch.Request] = []
        private(set) var returnedFromCancellation = false
        private let results: [AskWebSearch.Result]
        private var hold: Bool
        private var waiter: CheckedContinuation<Void, Never>?

        init(
            hold: Bool = false,
            results: [AskWebSearch.Result] = [.init(title: "Public source", url: "https://source.example.invalid/")]
        ) {
            self.hold = hold
            self.results = results
        }

        func record(_ request: AskWebSearch.Request) async -> [AskWebSearch.Result] {
            requests.append(request)
            if hold { await withCheckedContinuation { waiter = $0 } }
            returnedFromCancellation = Task.isCancelled
            return results
        }

        func release() {
            hold = false
            waiter?.resume()
            waiter = nil
        }
    }

    @Test @MainActor func failedTerminalWriteKeepsTheFullAnswerAndLetsTheChatRecover() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let store = fixture.store
        let (chatID, versionID) = try await savedQuestion(in: store, text: "What did we promise Dev?")
        let answer = "The complete answer, including its final sentence."
        let service = Service(hold: true, finalText: answer)
        let fault = ReplyWriteFault(failFinish: true)
        let runner = AskRunner(
            store: store, service: service, tier: .essentials, beforeSavingReply: { try await fault.check($0) })
        let session = AskSession(store: store, runner: runner)
        let watch = Task { await session.watchChat(chatID) }
        defer { watch.cancel() }
        try await runner.enqueue(chatID: chatID, versionID: versionID, model: model)
        let started = try await eventually { session.preview?.text == "The deck [1], not [9]." }
        if !started { await service.completeAll() }
        try #require(started)
        let followUp = AskVersion(
            turnID: UUID().uuidString, ordinal: 1, text: "Only queue these words", sentAt: date,
            lookIn: .init(shipped: [.dictations]))
        try await runner.queueMessage(in: chatID, version: followUp, attachments: [], model: nil)
        await service.completeAll()
        await runner.waitForReply(in: chatID)

        #expect(await fault.finishAttempts > 0)
        #expect(await !runner.isWriting())
        #expect(await runner.preview(in: chatID)?.text == answer)
        #expect(try await eventually { session.preview?.text == answer })
        #expect(try await store.conversation(id: chatID)?.version(id: versionID)?.reply?.state == .writing)
        #expect(try await store.conversation(id: chatID)?.version(id: followUp.id) == nil)
        #expect(try await eventually { session.refusedFollowUp?.message.version.id == followUp.id })
        session.draft = "An unrelated draft"
        #expect(!session.canSendFollowUp(in: chatID))

        _ = NSApplication.shared
        let content = AskThreadView(frame: NSRect(x: 0, y: 0, width: 780, height: 600))
        let window = NSWindow(contentRect: content.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = content
        defer { window.close() }
        let transcript = try #require(session.transcript)
        content.update(
            rows: AskViewInputs.rows(
                transcript, session: session, appearance: .init(), canChangeVersion: false, moveToTrash: nil,
                allowsFailedReplyRetry: true),
            appearance: .init())
        func saveItem(in view: NSView) -> NSMenuItem? {
            view.menu?.item(withTitle: "Save Reply") ?? view.subviews.lazy.compactMap { saveItem(in: $0) }.first
        }
        let quit = AskQuit(runner: runner, present: { _ in .alertFirstButtonReturn })
        var quitResult: Bool?
        #expect(quit.request { quitResult = $0 } == .terminateLater)
        #expect(try await eventually { quitResult != nil })
        #expect(quitResult == false)

        await fault.allowFinish()
        content.layoutSubtreeIfNeeded()
        try #require(try await eventually { saveItem(in: content) != nil })
        let save = try #require(saveItem(in: content))
        let action = try #require(save.action)
        #expect(NSApp.sendAction(action, to: save.target, from: save))
        #expect(try await eventually { session.preview == nil })
        let saved = try await store.conversation(id: chatID)
        #expect(saved?.version(id: versionID)?.reply?.state == .done)
        #expect(saved?.version(id: versionID)?.reply?.text == answer)
        #expect(saved?.version(id: followUp.id) == nil)
        #expect(await service.requests.count == 1)
        #expect(session.draft == "An unrelated draft")
        await runner.retryRefusedFollowUp(in: chatID, versionID: followUp.id)
        await runner.waitForReply(in: chatID)
        #expect(try await store.conversation(id: chatID)?.version(id: followUp.id)?.text == followUp.text)
    }

    @Test @MainActor func completedReplyPublishesWhileAppKitTracksInput() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let (chatID, versionID) = try await savedQuestion(in: fixture.store, text: "Synthetic question")
        let gate = AppendGate()
        var completed: [String] = []
        let runner = AskRunner(
            store: fixture.store, service: Service(finalText: "Completed answer"), tier: .essentials,
            beforeSavingReply: { if $0 == .finish { await gate.hold() } },
            replyCompleted: { chat, _ in completed.append(chat) })
        try await runner.enqueue(chatID: chatID, versionID: versionID, model: model)
        try #require(try await eventually { await gate.isHeld })
        Task.detached { await gate.release() }
        pumpRunLoop(in: .eventTracking, until: { !completed.isEmpty })
        #expect(completed == [chatID])
        #expect(try await eventually { await !runner.hasPendingReply(in: chatID) })
        #expect(try await fixture.store.conversation(id: chatID)?.version(id: versionID)?.reply?.state == .done)
    }

    /// Quit, logout and restart are not deferred once every reply is saved (add-ask D57).
    @Test @MainActor func quitTerminatesAtOnceWhenEveryReplyIsSaved() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let (chatID, versionID) = try await savedQuestion(in: fixture.store, text: "Synthetic question")
        let runner = AskRunner(store: fixture.store, service: Service(finalText: "Completed answer"), tier: .essentials)
        let quit = AskQuit(
            runner: runner,
            present: { _ in
                Issue.record("Idle Ask should not present a quit alert")
                return .alertFirstButtonReturn
            })
        var deferred: [Bool] = []
        #expect(quit.request { deferred.append($0) } == .terminateNow)
        try await runner.enqueue(chatID: chatID, versionID: versionID, model: model)
        await runner.waitForReply(in: chatID)
        #expect(try await eventually { !runner.hasWorkBeforeQuit() })
        #expect(quit.request { deferred.append($0) } == .terminateNow)
        #expect(deferred.isEmpty)
        #expect(try await fixture.store.conversation(id: chatID)?.version(id: versionID)?.reply?.state == .done)
    }

    @Test @MainActor func quitSavesACompletedReplyInTerminationMode() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let (chatID, versionID) = try await savedQuestion(in: fixture.store, text: "Synthetic question")
        let fault = ReplyWriteFault(failFinish: true)
        let runner = AskRunner(
            store: fixture.store, service: Service(finalText: "Completed answer"), tier: .essentials,
            beforeSavingReply: { try await fault.check($0) })
        try await runner.enqueue(chatID: chatID, versionID: versionID, model: model)
        await runner.waitForReply(in: chatID)
        try #require(await runner.preview(in: chatID)?.saveFailed == true)
        #expect(runner.hasWorkBeforeQuit())
        await fault.allowFinish()

        let quit = AskQuit(
            runner: runner,
            present: { _ in
                Issue.record("A completed reply should save without prompting")
                return .alertFirstButtonReturn
            })
        var result: Bool?
        #expect(quit.request { result = $0 } == .terminateLater)
        pumpRunLoop(in: .modalPanel, until: { result != nil })
        #expect(result == true)
        let stored = try await fixture.store.conversation(id: chatID)?.version(id: versionID)?.reply
        #expect(stored?.state == .done)
        #expect(stored?.text == "Completed answer")
    }

    @Test @MainActor func quitStopsAReplyWaitingForAModelInTerminationMode() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let (chatID, versionID) = try await savedQuestion(in: fixture.store, text: "Synthetic question")
        let (updates, readiness) = AsyncStream<Bool>.makeStream()
        defer { readiness.finish() }
        var observerStarted = false
        let pending = AskRunner.Model(id: model.id, contextTokens: model.contextTokens) { @MainActor in
            observerStarted = true
            for await ready in updates { return ready }
            return false
        }
        let service = Service()
        let runner = AskRunner(store: fixture.store, service: service, tier: .essentials)
        try await runner.enqueue(chatID: chatID, versionID: versionID, model: pending)
        try #require(try await eventually { observerStarted })

        let quit = AskQuit(
            runner: runner,
            present: { _ in
                Issue.record("A reply waiting for a model should stop without prompting")
                return .alertFirstButtonReturn
            })
        var result: Bool?
        #expect(quit.request { result = $0 } == .terminateLater)
        pumpRunLoop(in: .modalPanel, until: { result != nil })
        #expect(result == true)
        #expect(try await fixture.store.conversation(id: chatID)?.version(id: versionID)?.reply?.state == .stopped)
        #expect(await service.requests.isEmpty)
    }

    /// Service just the AppKit mode under test.
    @MainActor private func pumpRunLoop(in mode: RunLoop.Mode, until done: () -> Bool) {
        let timer = Timer(timeInterval: 0.025, repeats: true) { _ in }
        RunLoop.main.add(timer, forMode: mode)
        defer { timer.invalidate() }
        let deadline = ContinuousClock.now + waitLimit(.seconds(3))
        while !done(), ContinuousClock.now < deadline {
            RunLoop.main.run(mode: mode, before: Date(timeIntervalSinceNow: 0.025))
        }
    }

    @Test func aFailedFlushDoesNotEndPeriodicSaving() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let (chatID, versionID) = try await savedQuestion(in: fixture.store, text: "What did we promise Dev?")
        let service = Service(hold: true)
        let fault = ReplyWriteFault(failFirstFlush: true)
        let runner = AskRunner(
            store: fixture.store, service: service, tier: .essentials, beforeSavingReply: { try await fault.check($0) })
        try await runner.enqueue(chatID: chatID, versionID: versionID, model: model)
        let persistedWhileStreaming = try await eventually {
            let thread = try? await fixture.store.conversation(id: chatID)
            return thread?.version(id: versionID)?.reply?.text == "The deck [1], not [9]."
        }
        let flushAttempts = await fault.flushAttempts
        await service.completeAll()
        await runner.waitForReply(in: chatID)
        #expect(flushAttempts >= 2)
        #expect(persistedWhileStreaming)
    }

    private actor ReplyWriteFault {
        private var failFinish: Bool
        private let failFirstFlush: Bool
        private(set) var finishAttempts = 0
        private(set) var flushAttempts = 0

        init(failFinish: Bool = false, failFirstFlush: Bool = false) {
            self.failFinish = failFinish
            self.failFirstFlush = failFirstFlush
        }

        func check(_ write: AskRunner.ReplyWrite) throws {
            switch write {
            case .finish:
                finishAttempts += 1
                if failFinish { throw StoreError.fileSystem }
            case .flush:
                flushAttempts += 1
                if failFirstFlush && flushAttempts == 1 { throw StoreError.fileSystem }
            }
        }

        func allowFinish() { failFinish = false }
    }

    @Test func noModelPersistsSearchOnlyWithoutCallingTheService() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let item = try await fixture.store.insertDictation(
            rawText: "We promised Dev the deck.", cleanedText: nil, bundleID: nil, createdAt: date)
        let (chatID, versionID) = try await savedQuestion(in: fixture.store, text: "What did we promise Dev?")
        let service = Service()
        let runner = AskRunner(store: fixture.store, service: service, tier: .essentials)
        try await runner.enqueue(chatID: chatID, versionID: versionID, model: nil)
        await runner.waitForReply(in: chatID)

        #expect(await service.requests.isEmpty)
        let thread = try await fixture.store.conversation(id: chatID)
        let reply = try #require(thread?.version(id: versionID)?.reply)
        #expect(reply.state == .searchOnly)
        #expect(reply.text.isEmpty)
        #expect(reply.modelID == nil)
        let details = try await fixture.store.replyDetails(conversationID: chatID)[versionID]
        #expect(details?.sources.map(\.itemID) == [item])
    }

    @Test func differentModelDoesNotDisplaceAHeldReply() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let first = try await savedQuestion(in: fixture.store, text: "First question?")
        let next = try await savedQuestion(in: fixture.store, text: "Next question?")
        let service = Service(hold: true)
        let runner = AskRunner(store: fixture.store, service: service, tier: .gigabytes16)
        let replacement = AskRunner.Model(id: HardwareModelTiers.qwen9B, contextTokens: 16_384)
        try await runner.enqueue(chatID: first.0, versionID: first.1, model: model)
        let firstStarted = try await eventually { await service.requests.count == 1 }
        if firstStarted {
            try await runner.enqueue(chatID: next.0, versionID: next.1, model: replacement)
            #expect(try await eventually { await runner.queuePosition(in: next.0) == 1 })
            #expect(await service.requests.map(\.expectedModelID) == [model.id])
        }
        await service.completeAll()
        try #require(firstStarted)
        await runner.waitForReply(in: first.0)
        await runner.waitForReply(in: next.0)
        #expect(await service.requests.map(\.expectedModelID) == [model.id, replacement.id])
        #expect(await service.cancellations.isEmpty)
        let old = try await fixture.store.conversation(id: first.0)?.version(id: first.1)?.reply
        let new = try await fixture.store.conversation(id: next.0)?.version(id: next.1)?.reply
        #expect(old?.state == .done && old?.modelID == model.id)
        #expect(new?.state == .done && new?.modelID == replacement.id)
    }

    @Test func downloadingModelShowsEvidenceAndWaitsForItsOwnReadiness() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let item = try await fixture.store.insertDictation(
            rawText: "We promised Dev the deck.", cleanedText: nil, bundleID: nil, createdAt: date)
        let chat = try await savedQuestion(in: fixture.store, text: "What did we promise Dev?")
        let model = model
        let (updates, readiness) = AsyncStream<Bool>.makeStream()
        defer { readiness.finish() }
        let pending = AskRunner.Model(id: model.id, contextTokens: model.contextTokens) {
            await updates.first { _ in true } ?? false
        }
        let service = Service()
        let runner = AskRunner(store: fixture.store, service: service, tier: .gigabytes16)
        try await runner.enqueue(chatID: chat.0, versionID: chat.1, model: pending)
        let showsEvidence = try await eventually {
            let preview = await runner.preview(in: chat.0)
            return preview?.waitingForModelID == model.id && preview?.sources.map(\.itemID) == [item]
        }
        #expect(showsEvidence)
        #expect(await service.requests.isEmpty)
        let waiting = try await fixture.store.conversation(id: chat.0)?.version(id: chat.1)?.reply
        #expect(waiting?.state == .waiting)
        readiness.yield(true)
        await runner.waitForReply(in: chat.0)
        let finished = try await fixture.store.conversation(id: chat.0)?.version(id: chat.1)?.reply
        #expect(finished?.state == .done && finished?.id == waiting?.id)
        #expect(await service.requests.map(\.expectedModelID) == [model.id])
    }

    @Test(arguments: [false, true])
    func searchOnlyFinishesWhileAnotherChatWaitsForAModel(cancel: Bool) async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let store = fixture.store
        let deck = try await store.insertDictation(
            rawText: "We promised Dev the deck.", cleanedText: nil, bundleID: nil, createdAt: date)
        let venue = try await store.insertDictation(
            rawText: "We reserved the Cedar venue.", cleanedText: nil, bundleID: nil, createdAt: date)
        let waiting = try await savedQuestion(in: store, text: "What did we promise Dev?")
        let search = try await savedQuestion(in: store, text: "Where is the Cedar venue?")
        let (updates, readiness) = AsyncStream<Bool>.makeStream()
        defer { readiness.finish() }
        let pending = AskRunner.Model(id: model.id, contextTokens: model.contextTokens) {
            await updates.first { _ in true } ?? false
        }
        let service = Service()
        let runner = AskRunner(store: store, service: service, tier: .essentials)
        try await runner.enqueue(chatID: waiting.0, versionID: waiting.1, model: pending)
        try #require(
            try await eventually {
                let preview = await runner.preview(in: waiting.0)
                return preview?.waitingForModelID == pending.id && preview?.sources.map(\.itemID) == [deck]
            })
        let waitingDetails = try await store.replyDetails(conversationID: waiting.0)[waiting.1]
        #expect(waitingDetails?.evidence?.items == 1)

        try await runner.enqueue(chatID: search.0, versionID: search.1, model: nil)
        #expect(
            try await eventually {
                let details = try? await store.replyDetails(conversationID: search.0)[search.1]
                return details?.sources.map(\.itemID) == [venue]
            })
        let searchReply = try await store.conversation(id: search.0)?.version(id: search.1)?.reply
        #expect(searchReply?.state == .searchOnly)
        #expect(await service.requests.isEmpty)

        if cancel { await runner.stop(chatID: waiting.0) }
        readiness.yield(true)
        await runner.waitForReply(in: waiting.0)
        await runner.waitForReply(in: search.0)
        let reply = try await store.conversation(id: waiting.0)?.version(id: waiting.1)?.reply
        #expect(reply?.state == (cancel ? .stopped : .done))
        #expect(await service.requests.map(\.expectedModelID) == (cancel ? [] : [pending.id]))
        #expect(await service.cancellations.isEmpty)
    }

    @Test func readinessRechecksPurgedPassagesBeforeDispatchAndRenumbersTheSurvivor() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let store = fixture.store
        let removedQuote = "We promised Dev the obsolete prototype."
        let keptQuote = "We promised Dev the updated deck."
        let survivor = try await store.insertDictation(
            rawText: keptQuote, cleanedText: nil, bundleID: nil, createdAt: date.addingTimeInterval(-60))
        let removed = try await store.insertDictation(
            rawText: removedQuote, cleanedText: nil, bundleID: nil, createdAt: date)
        let (chatID, versionID) = try await savedQuestion(in: store, text: "What did we promise Dev?")
        let (updates, readiness) = AsyncStream<Bool>.makeStream()
        defer { readiness.finish() }
        let pending = AskRunner.Model(id: model.id, contextTokens: model.contextTokens) {
            await updates.first { _ in true } ?? false
        }
        let service = Service(finalText: "The updated deck [1], not [2].")
        let runner = AskRunner(store: store, service: service, tier: .gigabytes16)
        try await runner.enqueue(chatID: chatID, versionID: versionID, model: pending)
        try #require(
            try await eventually {
                let preview = await runner.preview(in: chatID)
                return preview?.waitingForModelID == pending.id && preview?.sources.count == 2
            })
        let initial = try #require(await runner.preview(in: chatID)?.sources)
        #expect(initial.first { $0.itemID == removed }?.number == 1)
        #expect(initial.first { $0.itemID == survivor }?.number == 2)
        #expect(await service.requests.isEmpty)

        try await store.deleteDictation(id: removed)
        // Do not wait for the asynchronous preview observation to catch up before releasing readiness.
        readiness.yield(true)
        await runner.waitForReply(in: chatID)

        let requests = await service.requests
        #expect(requests.count == 1)
        let prompt = try #require(requests.first?.messages.last?.content)
        #expect(!prompt.contains(removedQuote))
        #expect(prompt.contains(keptQuote))
        #expect(prompt.contains("<passage n=\"1\""))
        #expect(!prompt.contains("<passage n=\"2\""))
        let details = try #require(try await store.replyDetails(conversationID: chatID)[versionID])
        #expect(details.sources.map(\.itemID) == [survivor])
        #expect(details.sources.map(\.number) == [1])
        #expect(details.sources.map(\.excerpt) == [keptQuote])
        #expect(details.evidence?.passages == 1)
        #expect(details.evidence?.items == 1)
    }

    @Test func stopKeepsTheReplacedPreviewEvenIfTheServiceReturnsSuccess() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let (chatID, versionID) = try await savedQuestion(in: fixture.store, text: "What did we promise Dev?")
        let service = Service(hold: true, finalText: "This late answer must not win.")
        let runner = AskRunner(store: fixture.store, service: service, tier: .essentials)
        try await runner.enqueue(chatID: chatID, versionID: versionID, model: model)
        let ready = try await eventually { await runner.preview(in: chatID)?.text == "The deck [1], not [9]." }
        #expect(ready)
        #expect(
            try await eventually {
                let thread = try? await fixture.store.conversation(id: chatID)
                let reply = thread?.version(id: versionID)?.reply
                return reply?.state == .writing && reply?.text == "The deck [1], not [9]."
            })
        await runner.stop(chatID: chatID)
        await service.completeAll()
        await runner.waitForReply(in: chatID)

        let requests = await service.requests
        let id = try #require(requests.first?.id)
        #expect(await service.cancellations == [id])
        let thread = try await fixture.store.conversation(id: chatID)
        let reply = try #require(thread?.version(id: versionID)?.reply)
        #expect(reply.state == .stopped)
        #expect(reply.text == "The deck [1], not [9].")
    }

    @Test(arguments: [false, true])
    func stoppedReplySettlesBeforeServiceReturns(all: Bool) async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let (chatID, versionID) = try await savedQuestion(in: fixture.store, text: "First question")
        let service = Service(hold: true, finalText: "Late terminal text", withholdCancellation: true)
        let runner = AskRunner(store: fixture.store, service: service, tier: .essentials)
        try await runner.enqueue(chatID: chatID, versionID: versionID, model: model)
        let partial = "The deck [1], not [9]."
        try #require(try await eventually { await runner.preview(in: chatID)?.text == partial })
        let requestID = try #require(await service.requests.first?.id)

        let stop = Task {
            if all { await runner.stopAll() } else { await runner.stop(chatID: chatID) }
            await service.markStopReturned()
        }
        let cancellationSent = try await eventually { await service.cancellations == [requestID] }
        await service.emitLateText()
        let settledBeforeServiceReturned = try await eventually {
            let reply = try? await fixture.store.conversation(id: chatID)?.version(id: versionID)?.reply
            return reply?.state == .stopped && reply?.text == partial
        }
        let returnedBeforeService = await service.stopReturned
        await service.completeAll()
        await stop.value
        await runner.waitForReply(in: chatID)
        #expect(cancellationSent)
        #expect(settledBeforeServiceReturned)
        #expect(returnedBeforeService)
        #expect(await service.cancellations == [requestID])
        let reply = try await fixture.store.conversation(id: chatID)?.version(id: versionID)?.reply
        #expect(reply?.state == .stopped)
        #expect(reply?.text == partial)
    }

    @Test func twoChatsStreamAndTheThirdStartsWhenOneFinishes() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let first = try await savedQuestion(in: fixture.store, text: "First question")
        let second = try await savedQuestion(in: fixture.store, text: "Second question")
        let third = try await savedQuestion(in: fixture.store, text: "Third question")
        let service = Service(hold: true)
        let runner = AskRunner(store: fixture.store, service: service, tier: .gigabytes16)
        for (chat, version) in [first, second] {
            try await runner.enqueue(chatID: chat, versionID: version, model: model)
        }
        #expect(try await eventually { await service.requests.count == 2 })
        try await runner.enqueue(chatID: third.0, versionID: third.1, model: model)
        #expect(try await eventually { await runner.queuePosition(in: third.0) == 1 })
        await service.completeAll()
        #expect(try await eventually { await service.requests.count == 3 })
        for (chat, version) in [first, second, third] {
            await runner.waitForReply(in: chat)
            let thread = try await fixture.store.conversation(id: chat)
            #expect(thread?.version(id: version)?.reply?.state == .done)
        }
    }

    @Test func stopAllStopsEveryRunWithoutStartingQueuedReplies() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let first = try await savedQuestion(in: fixture.store, text: "First question")
        let second = try await savedQuestion(in: fixture.store, text: "Second question")
        let third = try await savedQuestion(in: fixture.store, text: "Third question")
        let service = Service(hold: true, finalText: "This late answer must not win.")
        let runner = AskRunner(store: fixture.store, service: service, tier: .gigabytes16)
        for (chat, version) in [first, second] {
            try await runner.enqueue(chatID: chat, versionID: version, model: model)
        }
        let partial = "The deck [1], not [9]."
        #expect(
            try await eventually {
                let firstPreview = await runner.preview(in: first.0)
                let secondPreview = await runner.preview(in: second.0)
                return firstPreview?.text == partial && secondPreview?.text == partial
            })
        try await runner.enqueue(chatID: third.0, versionID: third.1, model: model)
        #expect(try await eventually { await runner.queuePosition(in: third.0) == 1 })

        await runner.stopAll()
        for chat in [first.0, second.0, third.0] {
            #expect(await runner.preview(in: chat) == nil)
        }
        #expect(await runner.queuePosition(in: third.0) == nil)
        await service.completeAll()
        for chat in [first.0, second.0, third.0] {
            await runner.waitForReply(in: chat)
        }

        let requests = await service.requests
        let cancellations = await service.cancellations
        #expect(requests.count == 2)
        #expect(cancellations.count == 2)
        #expect(Set(cancellations) == Set(requests.map(\.id)))
        for (chat, version) in [first, second] {
            let thread = try await fixture.store.conversation(id: chat)
            let reply = try #require(thread?.version(id: version)?.reply)
            #expect(reply.state == .stopped)
            #expect(reply.text == partial)
        }
        let queued = try await fixture.store.conversation(id: third.0)
        #expect(queued?.version(id: third.1)?.reply?.state == .stopped)
    }

    enum FollowUpAction: CaseIterable {
        case finish, stop, sendNow, remove, stopAll

        var sends: Bool { self != .remove && self != .stopAll }
        var stops: Bool { self == .stop || self == .sendNow || self == .stopAll }
    }

    @Test(arguments: FollowUpAction.allCases)
    func queuedFollowUpSendsAtMostOnceAfterTheCurrentReply(_ action: FollowUpAction) async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let (chatID, versionID) = try await savedQuestion(in: fixture.store, text: "First question")
        let service = Service(hold: true)
        let runner = AskRunner(store: fixture.store, service: service, tier: .essentials)
        try await runner.enqueue(chatID: chatID, versionID: versionID, model: model)
        let partial = "The deck [1], not [9]."
        try #require(try await eventually { await runner.preview(in: chatID)?.text == partial })

        let draft = AskDraftAttachment(data: Data("Planning notes".utf8), kind: "text")
        let ref = AskAttachmentRef(blobHash: draft.hash, name: "Plan.txt")
        let scope = AskScope(shipped: [.dictations])
        let first = AskVersion(
            turnID: UUID().uuidString, ordinal: 1, text: "Follow-up", origins: [AskInputSpan(0..<9, .typed)],
            sentAt: date, lookIn: scope, attachments: [ref])
        let second = AskVersion(
            turnID: UUID().uuidString, ordinal: 1, text: "Another paragraph",
            origins: [AskInputSpan(8..<17, .outside)], sentAt: date, lookIn: scope)
        try await runner.queueMessage(in: chatID, version: first, attachments: [draft], model: model)
        try await runner.queueMessage(in: chatID, version: second, attachments: [], model: model)
        #expect(await runner.queuedMessage(in: chatID)?.version.text == "Follow-up\n\nAnother paragraph")
        #expect(
            await runner.queuedMessage(in: chatID)?.version.origins == [
                AskInputSpan(0..<9, .typed), AskInputSpan(19..<28, .outside),
            ])
        #expect(try await fixture.store.conversation(id: chatID)?.selectedPath().map(\.id) == [versionID])
        #expect(try await fixture.store.blob(hash: draft.hash) == nil)
        #expect(await service.requests.count == 1)

        switch action {
        case .finish: break
        case .stop: await runner.stop(chatID: chatID)
        case .sendNow: await runner.sendNow(in: chatID)
        case .remove: await runner.removeQueuedMessage(in: chatID)
        case .stopAll: await runner.stopAll()
        }
        await service.completeAll()
        if action.sends {
            try #require(try await eventually { await service.requests.count == 2 })
        }
        await runner.waitForReply(in: chatID)

        let requests = await service.requests
        #expect(requests.count == (action.sends ? 2 : 1))
        let firstRequest = try #require(requests.first)
        #expect(await service.cancellations == (action.stops ? [firstRequest.id] : []))
        #expect(await runner.queuedMessage(in: chatID) == nil)
        let thread = try #require(try await fixture.store.conversation(id: chatID))
        let original = try #require(thread.version(id: versionID)?.reply)
        #expect(original.state == (action.stops ? .stopped : .done))
        #expect(original.text == partial)
        if action.sends {
            #expect(thread.selectedPath().map(\.id) == [versionID, first.id])
            let followUp = try #require(thread.version(id: first.id))
            #expect(followUp.text == "Follow-up\n\nAnother paragraph")
            #expect(followUp.attachments == [ref])
            #expect(followUp.reply?.state == .done)
            #expect(try await fixture.store.blobData(hash: draft.hash) == Data("Planning notes".utf8))
        } else {
            #expect(thread.selectedPath().map(\.id) == [versionID])
            #expect(try await fixture.store.blob(hash: draft.hash) == nil)
            if action == .stopAll {
                let restored = await runner.takeRefusedFollowUp(in: chatID, versionID: first.id)
                #expect(restored?.message.version.text == "Follow-up\n\nAnother paragraph")
                #expect(restored?.message.attachments.map(\.hash) == [draft.hash])
            }
        }
    }

    @Test @MainActor func switchingVersionsStopsTheReplyWithoutSendingTheQueuedFile() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let store = fixture.store
        let (chatID, previousID) = try await savedQuestion(in: store, text: "First question")
        var thread = try #require(try await store.conversation(id: chatID))
        let fork = thread.retry(versionID: previousID, at: date)
        let active = try #require(fork)
        try await store.addVersion(turnID: active.turnID, version: active, attachments: [], select: true)
        let service = Service(hold: true)
        let runner = AskRunner(store: store, service: service, tier: .essentials)
        let session = AskSession(store: store, runner: runner)
        let watch = Task { await session.watchChat(chatID) }
        defer { watch.cancel() }
        try await runner.enqueue(chatID: chatID, versionID: active.id, model: model)
        let partial = "The deck [1], not [9]."
        try #require(
            try await eventually {
                session.transcript?.thread.selectedPath().last?.id == active.id && session.preview?.text == partial
            })

        let bytes = Data("Planning notes".utf8)
        let draft = AskDraftAttachment(data: bytes, kind: "text")
        let ref = AskAttachmentRef(blobHash: draft.hash, name: "Plan.txt")
        let followUp = AskVersion(
            turnID: UUID().uuidString, ordinal: 1, text: "Follow-up", origins: [AskInputSpan(0..<9, .typed)],
            sentAt: date, lookIn: active.lookIn, attachments: [ref])
        try await runner.queueMessage(
            in: chatID, version: followUp, attachments: [draft], model: model, afterVersionID: active.id)
        try #require(try await eventually { session.queuedMessage?.version.id == followUp.id })

        await session.stepVersion(active.id, by: -1)
        await service.completeAll()
        await runner.waitForReply(in: chatID)
        let switched = try #require(try await store.conversation(id: chatID))
        #expect(switched.selectedPath().map(\.id) == [previousID])
        #expect(switched.version(id: active.id)?.reply?.state == .stopped)
        #expect(switched.version(id: active.id)?.reply?.text == partial)
        #expect(switched.version(id: followUp.id) == nil)
        #expect(try await store.blob(hash: draft.hash) == nil)
        #expect(await service.requests.count == 1)
        try #require(try await eventually { session.refusedFollowUp?.message.version.id == followUp.id })
        #expect(session.draft.isEmpty)
        await session.restoreRefusedFollowUp(in: chatID, versionID: followUp.id)
        #expect(session.draft == followUp.text)
        #expect(session.draftOrigins == followUp.origins)
        #expect(session.draftFiles.map(\.file.reference) == [ref])
        let restored = try #require(session.draftFiles.first?.file.draft)
        if case .data(let restoredBytes) = restored.content {
            #expect(restoredBytes == bytes)
        } else {
            Issue.record("The restored attachment lost its in-memory bytes")
        }

        watch.cancel()
        await watch.value
        await store.close()
        let reopened = try await fixture.reopened()
        let durable = try await reopened.conversation(id: chatID)
        #expect(durable?.selectedPath().map(\.id) == [previousID])
        #expect(durable?.version(id: followUp.id) == nil)
        await reopened.close()
    }

    @Test(arguments: [false, true])
    func stopAllDuringFollowUpSaveKeepsExactlyOneCopy(committed: Bool) async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let store = fixture.store
        let (chatID, versionID) = try await savedQuestion(in: store, text: "First question")
        let (otherChat, otherVersion) = try await savedQuestion(in: store, text: "Waiting question")
        let service = Service(hold: true)
        let gate = AppendGate()
        let runner = AskRunner(store: store, service: service, tier: .essentials) { chat, parent, version, drafts in
            if !committed { await gate.hold() }
            try await store.appendTurn(
                conversationID: chat, parentVersionID: parent, version: version, attachments: drafts,
                startsReply: true)
            if committed { await gate.hold() }
        }
        try await runner.enqueue(chatID: chatID, versionID: versionID, model: model)
        try #require(try await eventually { await service.requests.count == 1 })
        try await runner.enqueue(chatID: otherChat, versionID: otherVersion, model: model)
        #expect(try await eventually { await runner.queuePosition(in: otherChat) == 1 })
        let draft = AskDraftAttachment(data: Data("Planning notes".utf8), kind: "text")
        let ref = AskAttachmentRef(blobHash: draft.hash, name: "Plan.txt")
        let followUp = AskVersion(
            turnID: UUID().uuidString, ordinal: 1, text: "Follow-up", sentAt: date,
            lookIn: .init(shipped: [.dictations]), attachments: [ref])
        try await runner.queueMessage(in: chatID, version: followUp, attachments: [draft], model: model)
        await service.completeAll()
        let saveHeld = try await eventually { await gate.isHeld }
        guard saveHeld else {
            await gate.release()
            Issue.record("Follow-up append never reached the gate")
            return
        }
        let stop = Task {
            await runner.stopAll()
            await service.markStopReturned()
        }
        let clearedAdmission = try await eventually { await runner.queuePosition(in: otherChat) == nil }
        #expect(clearedAdmission)
        #expect(await !service.stopReturned)
        let session = await AskSession(store: store, runner: runner, resolveModel: { model })
        await MainActor.run { session.draft = "A first question sent while Stop All drains" }
        await session.sendFirst { _ in }
        await gate.release()
        await stop.value
        await runner.waitForReply(in: otherChat)

        let path = try await store.conversation(id: chatID)?.selectedPath()
        #expect(await runner.queuedMessage(in: chatID) == nil)
        #expect(path?.map(\.id) == (committed ? [versionID, followUp.id] : [versionID]))
        #expect(path?.first?.reply?.state == .done)
        #expect(path?.last?.attachments == (committed ? [ref] : []))
        #expect((try await store.blob(hash: draft.hash) != nil) == committed)

        #expect(await service.requests.count == 1)
        #expect(try await store.conversation(id: otherChat)?.version(id: otherVersion)?.reply?.state == .stopped)
        let firstSend = try #require(await session.transcript?.thread)
        let savedFirst = try #require(try await store.conversation(id: firstSend.id)?.selectedPath().first)
        #expect(savedFirst.reply?.state == .stopped)
        await MainActor.run { session.draft = "" }
        let watch = Task { await session.watchChat(chatID) }
        defer { watch.cancel() }
        try #require(try await eventually { await session.transcript?.thread.id == chatID })
        if committed {
            #expect(await session.refusedFollowUp == nil)
            #expect(path?.last?.reply?.state == .stopped)
            #expect(try await store.blobData(hash: draft.hash) == Data("Planning notes".utf8))
            watch.cancel()
            await watch.value
            await store.close()
            let reopened = try await fixture.reopened()
            try await retryStoppedQuestion(followUp, in: chatID, store: reopened, service: service)
            await reopened.close()
            return
        }

        try #require(try await eventually { await session.refusedFollowUp?.message.version.id == followUp.id })
        let pending = try #require(await session.refusedFollowUp)
        #expect(pending.parentVersionID == versionID)
        #expect(!pending.canRetry(after: versionID))
        #expect(pending.message.version.text == followUp.text)
        #expect(pending.message.attachments.map(\.hash) == [draft.hash])
        await MainActor.run { session.draft = "New question" }
        await session.sendFollowUp(in: chatID)
        #expect(await session.draft == "New question")
        #expect(try await store.conversation(id: chatID)?.selectedPath().map(\.id) == [versionID])
        await MainActor.run { session.draft = "" }
        await session.restoreRefusedFollowUp(in: chatID, versionID: followUp.id)
        #expect(await session.draft == followUp.text)
        let restoredRefs = await MainActor.run { session.draftFiles.map(\.file.reference) }
        #expect(restoredRefs == [ref])
        #expect(try await store.blob(hash: draft.hash) == nil)
        watch.cancel()
        await watch.value
    }

    @MainActor private func retryStoppedQuestion(
        _ original: AskVersion, in chatID: String, store: LocalStore, service: Service
    ) async throws {
        let runner = AskRunner(store: store, service: service, tier: .essentials)
        #expect(try await runner.start() == 0)
        let session = AskSession(store: store, runner: runner)
        let watch = Task { await session.watchChat(chatID) }
        defer { watch.cancel() }
        try #require(try await eventually { session.transcript?.thread.selectedPath().last?.id == original.id })
        let transcript = try #require(session.transcript)
        _ = NSApplication.shared
        let content = AskThreadView(frame: NSRect(x: 0, y: 0, width: 780, height: 600))
        let window = NSWindow(contentRect: content.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = content
        defer { window.close() }
        content.update(
            rows: AskViewInputs.rows(
                transcript, session: session, appearance: .init(), canChangeVersion: true, moveToTrash: nil),
            appearance: .init())
        // The earlier answer has its own Retry. Look only at the final mounted reply.
        func menus(in view: NSView) -> [NSMenu] {
            (view.menu.map { [$0] } ?? []) + view.subviews.flatMap { menus(in: $0) }
        }
        func retryMenus() -> [NSMenu] {
            content.layoutSubtreeIfNeeded()
            return menus(in: content).filter { $0.item(withTitle: "Retry") != nil }
        }
        try #require(try await eventually { retryMenus().count == 2 })
        let menu = try #require(retryMenus().last)
        let retry = try #require(menu.item(withTitle: "Retry"))
        let action = try #require(retry.action)
        #expect(menu.items.filter { $0.title == "Retry" }.count == 1)
        #expect(NSApp.sendAction(action, to: retry.target, from: retry))
        try #require(
            try await eventually {
                session.transcript?.thread.selectedPath().last?.reply?.state == .searchOnly
            })
        await runner.waitForReply(in: chatID)
        let thread = try #require(try await store.conversation(id: chatID))
        let retried = try #require(thread.selectedPath().last)
        #expect(retried.id != original.id)
        #expect(thread.turns.first { $0.id == original.turnID }?.versions.map(\.id) == [original.id, retried.id])
        #expect(thread.version(id: original.id)?.reply?.state == .stopped)
        #expect(thread.version(id: original.id)?.attachments == original.attachments)
        #expect(retried.text == original.text)
        #expect(retried.lookIn == original.lookIn)
        #expect(retried.attachments == original.attachments)
        let hash = try #require(original.attachments.first?.blobHash)
        #expect(try await store.blobData(hash: hash) == Data("Planning notes".utf8))
        #expect(await service.requests.count == 1)
        watch.cancel()
        await watch.value
    }

    @Test(arguments: [false, true])
    func savedWaitingQuestionSurvivesStopAllOrRelaunch(relaunchBeforeAdmission: Bool) async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let service = Service()
        let runner = AskRunner(store: fixture.store, service: service, tier: .essentials)
        let epoch = try await runner.prepareAdmission()
        let version = AskVersion(
            turnID: UUID().uuidString, ordinal: 1, text: "Saved before admission", sentAt: date,
            lookIn: .init(shipped: [.dictations]))
        let chat = try await fixture.store.createConversation(
            firstVersion: version, attachments: [], at: date, startsReply: true)
        #expect(try await fixture.store.conversation(id: chat)?.version(id: version.id)?.reply?.state == .waiting)
        if !relaunchBeforeAdmission {
            await runner.stopAll()
            try await runner.enqueue(chatID: chat, versionID: version.id, model: model, epoch: epoch)
            await runner.waitForReply(in: chat)
        }
        await fixture.store.close()
        let reopened = try await fixture.reopened()
        let restarted = AskRunner(store: reopened, service: service, tier: .essentials)
        #expect(try await restarted.start() == (relaunchBeforeAdmission ? 1 : 0))
        let saved = try #require(try await reopened.conversation(id: chat)?.selectedPath().first)
        #expect(saved.id == version.id)
        #expect(saved.reply?.state == .stopped)
        #expect(await service.requests.isEmpty)
        await reopened.close()
    }

    private actor AppendGate {
        private var opened = false
        private var continuation: CheckedContinuation<Void, Never>?
        var isHeld: Bool { continuation != nil }

        func hold() async {
            guard !opened else { return }
            await withCheckedContinuation { continuation = $0 }
        }

        func release() {
            opened = true
            continuation?.resume()
            continuation = nil
        }
    }

    /// Typing a question loads the model; the request says nothing about the question (speed-up-answers D2).
    @Test func loadingEarlyAsksForNoTokensAndDropsEveryError() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let service = Service()
        let runner = AskRunner(store: fixture.store, service: service, tier: .essentials)
        await runner.loadEarly(model)
        let request = try #require(await service.requests.first)
        #expect(await service.requests.count == 1)
        #expect(request.role == .agent && request.maxTokens == 0 && request.expectedModelID == model.id)
        #expect(request.messages == [LLMMessage(role: .user, content: "Hello")])
        #expect(runner.hasWorkBeforeQuit() == false)

        await runner.loadEarly(.init(id: model.id, contextTokens: 8_192, waitUntilReady: { true }))
        #expect(await service.requests.count == 1)

        struct Refusing: AskStreamingService {
            func streamAsk(
                _ generation: LLMRequest, onEvent: @escaping @Sendable (LLMStreamEvent) -> Void
            ) async throws -> LLMResult { throw LLMServiceError.notEnoughMemory(neededBytes: 2, freeBytes: 1) }
            func cancel(requestID: UUID) async {}
        }
        let refused = AskRunner(store: fixture.store, service: Refusing(), tier: .essentials)
        await refused.loadEarly(model)
        #expect(refused.hasWorkBeforeQuit() == false)
    }

    /// The store counts no change of a reply that is still written, because no prompt can hold it. A branch holds its
    /// own finished copy (speed-up-answers D6). The runner stops every draft it finds when it starts, since no reply
    /// of its own is running then, so the draft is made after that recovery. A later start finds it cut off and stops
    /// it, and from then on it is a finished reply that a prompt may hold.
    @Test func aReplyStillBeingWrittenIsInNoPrompt() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let store = fixture.store
        func question(_ text: String) -> AskVersion {
            AskVersion(
                turnID: UUID().uuidString, ordinal: 1, text: text, sentAt: date,
                lookIn: .init(shipped: [.dictations]))
        }
        let service = Service()
        let runner = AskRunner(store: store, service: service, tier: .essentials)
        #expect(try await runner.start() == 0)
        let (chatID, first) = try await savedQuestion(in: store, text: "What did we promise?")
        let second = question("And when?")
        try await store.appendTurn(conversationID: chatID, parentVersionID: first, version: second, attachments: [])
        let reply = try await store.beginReply(versionID: first, at: date)
        try await store.updateReplyText(id: reply, text: "Half an answer")
        let branch = try await store.branchConversation(throughVersionID: first, at: date)
        let copied = try #require(try await store.conversation(id: branch)?.selectedPath().last)
        let third = question("And when?")
        try await store.appendTurn(
            conversationID: branch, parentVersionID: copied.id, version: third, attachments: [])

        for (chat, version) in [(chatID, second.id), (branch, third.id)] {
            try await runner.enqueue(chatID: chat, versionID: version, model: model)
            await runner.waitForReply(in: chat)
        }
        #expect(try await store.conversation(id: chatID)?.version(id: first)?.reply?.state == .writing)

        let restarted = AskRunner(store: store, service: service, tier: .essentials)
        #expect(try await restarted.start() == 1)
        let fourth = question("And where?")
        try await store.appendTurn(conversationID: chatID, parentVersionID: second.id, version: fourth, attachments: [])
        try await restarted.enqueue(chatID: chatID, versionID: fourth.id, model: model)
        await restarted.waitForReply(in: chatID)

        let requests = await service.requests
        try #require(requests.count == 3)
        for (request, holdsIt) in zip(requests, [false, true, true]) {
            #expect(request.messages.contains { $0.content.contains("What did we promise?") })
            #expect(request.messages.contains { $0.content.contains("Half an answer") } == holdsIt)
        }
    }

    @Test func startupRecoveryKeepsPartialTextAndMarksItInterrupted() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let (chatID, versionID) = try await savedQuestion(in: fixture.store, text: "What did we promise Dev?")
        let id = try await fixture.store.beginReply(versionID: versionID, at: date)
        try await fixture.store.updateReplyText(id: id, text: "The surviving words")
        let runner = AskRunner(store: fixture.store, service: Service(), tier: .essentials)
        #expect(try await runner.start() == 1)
        let thread = try await fixture.store.conversation(id: chatID)
        let reply = try #require(thread?.version(id: versionID)?.reply)
        #expect(reply.state == .stopped)
        #expect(reply.text == "The surviving words")
        let details = try await fixture.store.replyDetails(conversationID: chatID)[versionID]
        #expect(details?.failure == "interrupted")
    }

    private func eventually(
        isolation: isolated (any Actor)? = #isolation, _ predicate: () async -> Bool
    ) async throws -> Bool {
        let deadline = ContinuousClock.now + waitLimit(.seconds(3))
        while ContinuousClock.now < deadline {
            if await predicate() { return true }
            try await Task.sleep(for: .milliseconds(5))
        }
        return false
    }

    private var model: AskRunner.Model { .init(id: HardwareModelTiers.qwen4B, contextTokens: 8_192) }

    private func savedQuestion(in store: LocalStore, text: String) async throws -> (String, String) {
        let version = AskVersion(
            turnID: UUID().uuidString, ordinal: 1, text: text, sentAt: date, lookIn: .init(shipped: [.dictations]))
        let id = try await store.createConversation(firstVersion: version, attachments: [], at: date)
        return (id, version.id)
    }

    private actor Service: AskStreamingService {
        private(set) var requests: [LLMRequest] = []
        private(set) var cancellations: [UUID] = []
        private var hold: Bool
        private let finalText: String
        private let withholdCancellation: Bool
        private var waiters: [UUID: CheckedContinuation<Void, Never>] = [:]
        private var cancelWaiters: [CheckedContinuation<Void, Never>] = []
        private var emitLate: (@Sendable () -> Void)?
        private(set) var stopReturned = false

        init(hold: Bool = false, finalText: String = "The deck [1], not [9].", withholdCancellation: Bool = false) {
            self.hold = hold
            self.finalText = finalText
            self.withholdCancellation = withholdCancellation
        }

        func streamAsk(
            _ generation: LLMRequest, onEvent: @escaping @Sendable (LLMStreamEvent) -> Void
        ) async throws -> LLMResult {
            requests.append(generation)
            onEvent(.init(requestID: generation.id, sequence: 0, kind: .text("The first draft")))
            onEvent(.init(requestID: generation.id, sequence: 1, kind: .replaceText("The deck [1], not [9].")))
            if withholdCancellation {
                emitLate = { onEvent(.init(requestID: generation.id, sequence: 2, kind: .replaceText("Late event"))) }
            }
            if hold {
                await withCheckedContinuation { waiters[generation.id] = $0 }
            }
            return .init(
                text: finalText, finish: .stop,
                stats: .init(modelID: generation.expectedModelID ?? HardwareModelTiers.qwen4B))
        }

        func cancel(requestID: UUID) async {
            cancellations.append(requestID)
            if withholdCancellation, hold {
                await withCheckedContinuation { cancelWaiters.append($0) }
            }
            waiters.removeValue(forKey: requestID)?.resume()
        }

        func emitLateText() { emitLate?() }
        func markStopReturned() { stopReturned = true }

        func completeAll() {
            hold = false
            emitLate = nil
            for waiter in waiters.values { waiter.resume() }
            waiters.removeAll()
            for waiter in cancelWaiters { waiter.resume() }
            cancelWaiters.removeAll()
        }
    }
}
