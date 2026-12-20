import Foundation
import GRDB
import HaloCore
import Testing

@testable import HaloData

/// What Forget does with earlier text, cards, running answers and Undo, each through the store calls a person can reach
/// (add-agent-memory D6).
@Suite struct MemoryForgetFaultTests {
    // MARK: Summaries

    /// A suggestion that gave way to a dismissed action stays hidden when Forget removes that action.
    @Test func aHiddenCopyStaysHidden() async throws {
        try await withAskStore { store, _ in
            let words = "Jon leads Harbor"
            let id = try await store.save(words, from: .typed(typed(words)))
            let call = try await store.call("It is them")
            try await summarize(store, call, [words], minute: 0)
            let action = try #require(try await store.meetingSummary(meetingID: call)?.lines.first)
            _ = try await store.editMeetingSummaryLine(
                id: action.id, .status(.dismissed), at: askEpoch.addingTimeInterval(60))
            // The new summary writes the same action again, which gives way to the dismissed one.
            try await summarize(store, call, ["Jon leads the Harbor", "The docks"], minute: 2)
            let shown = try await store.meetingSummary(meetingID: call)?.lines.map(\.text)
            #expect(shown == ["The docks"])
            let question = try await store.memoryForgetQuestion(id: id)
            try await store.forgetMemory(question, choices: question.startingChoices)
            #expect(try await store.meetingSummary(meetingID: call)?.lines.map(\.text) == shown)
        }
    }

    /// Two lines whose first sentences went have nothing in common because of it, so going back to the earlier summary
    /// hides neither.
    @Test func forgottenSentencesStayApart() async throws {
        try await withAskStore { store, _ in
            let words = "Jon leads Harbor"
            let id = try await store.save(words, from: .typed(typed(words)))
            let call = try await store.call("It is them")
            try await summarize(store, call, [words], minute: 0)
            let crane = try #require(try await store.meetingSummary(meetingID: call)?.lines.first)
            _ = try await store.editMeetingSummaryLine(
                id: crane.id, .text("Order the crane"), at: askEpoch.addingTimeInterval(60))
            _ = try await store.editMeetingSummaryLine(
                id: crane.id, .status(.suggested), at: askEpoch.addingTimeInterval(120))
            let newer = try #require(try await summarize(store, call, [words], minute: 3))
            let fence = try #require(try await store.meetingSummary(meetingID: call)?.lines.first)
            _ = try await store.editMeetingSummaryLine(
                id: fence.id, .text("Paint the fence"), at: askEpoch.addingTimeInterval(240))
            let question = try await store.memoryForgetQuestion(id: id)
            try await store.forgetMemory(question, choices: [.haloEarlier, .ownEarlier])
            _ = try await store.undoChangeSet(id: newer, at: askEpoch.addingTimeInterval(300))
            let shown = try await store.meetingSummary(meetingID: call)?.lines.map(\.text) ?? []
            #expect(Set(shown) == ["Order the crane", "Paint the fence"])
        }
    }

    /// A line that becomes earlier text of Halo's while the question is open was not asked about, so Forget refuses.
    @Test func halosEarlierTextChangedMeanwhile() async throws {
        try await withAskStore { store, _ in
            let words = "Jon leads Harbor"
            let id = try await store.save(words, from: .typed(typed(words)))
            let call = try await store.call("It is them")
            try await summarize(store, call, [words], minute: 0)
            try await summarize(store, call, [words, "The docks"], minute: 1)
            let question = try await store.memoryForgetQuestion(id: id)
            #expect(question.startingChoices == [.haloEarlier])
            try await summarize(store, call, ["The docks"], minute: 2)
            await #expect(throws: MemoryError.changed) {
                try await store.forgetMemory(question, choices: question.startingChoices)
            }
            #expect(try await store.memories().count == 1)
            let lines = try await store.withDatabase { db in
                try Int.fetchOne(
                    db, sql: "SELECT COUNT(*) FROM meeting_summary_line WHERE text = ?", arguments: [words])
            }
            #expect(lines == 2)
        }
    }

    // MARK: Cards

    /// A card cut inside the fact is emptied when it tells the fact and Halo cannot check it: a call keeps no text for
    /// that, and a dictation transcribed twice since no longer holds the excerpt. A cut card that does not tell it stays.
    @Test(arguments: ["meeting", "dictation"]) func aCutCardOfALostItem(kind: String) async throws {
        try await withAskStore { store, _ in
            let fact = "My brother was arrested in Lisbon"
            let id = try await store.save(fact, from: .typed(typed(fact)))
            let excerpts = ["we said that my brother was arrested", "so we will call my brother"]
            let item: String
            if kind == "meeting" {
                item = try await store.call("Docks")
            } else {
                item = try await store.insertDictation(
                    rawText: "Then \(excerpts[0]), \(excerpts[1]).", cleanedText: nil, bundleID: nil,
                    createdAt: askEpoch)
            }
            try await cite(store, kind: kind, item: item, excerpts: excerpts)
            if kind == "dictation" {
                // Only the last replaced transcript is kept.
                try await store.retryDictation(id: item, fields: textFields("Other"))
                try await store.retryDictation(id: item, fields: textFields("Docks"))
            }
            try await store.forget(id)
            let left = try await store.withDatabase { db in
                try String.fetchAll(db, sql: "SELECT excerpt FROM ask_source WHERE excerpt IS NOT NULL")
            }
            #expect(left == [excerpts[1]])
        }
    }

    // MARK: Answers

    /// An answer still being written from a note whose earlier version says it stops, also when the earlier text stays.
    @Test func aRunningAnswerFromAnEarlierVersionStops() async throws {
        try await withAskStore { store, _ in
            let token = memoryToken()
            let words = "Jon leads \(token)"
            let id = try await store.save(words, from: .typed(typed(words)))
            let note = try await store.createNote(title: "Plan", body: "Crew\n\n\(words).", at: askEpoch)
            try await store.commitNote(
                id: note, title: "Plan", body: "Nobody", author: .owner, at: askEpoch.addingTimeInterval(86_400))
            try await indexAll(store)
            var request = RetrievalLexicalQuery(query: .init(terms: [.init(text: token)]), notes: .all, meetings: false)
            request.history = .includeEarlier
            let passage = try #require(try await store.retrievalLexicalPage(request).passages.first)
            let asked = AskVersion(
                turnID: UUID().uuidString, ordinal: 1, text: "Who?", sentAt: askEpoch, lookIn: askScope())
            try await store.createConversation(firstVersion: asked, attachments: [], at: askEpoch)
            let running = try await store.beginReply(versionID: asked.id, at: askEpoch)
            try await store.registerAskRetrievalInputs(replyID: running, citations: [1: passage.citation])
            try await store.updateReplyText(id: running, text: "The note says")
            let question = try await store.memoryForgetQuestion(id: id)
            #expect(question.answers([]) == 1)
            try await store.forgetMemory(question, eraseDictation: true, removeEarlier: false)
            #expect(try await store.replyText(running) == "")
            let state = try await store.withDatabase { db in
                try String.fetchOne(db, sql: "SELECT state FROM ask_reply WHERE id = ?", arguments: [running])
            }
            #expect(state == "stopped")
        }
    }

    // MARK: Earlier versions of notes

    /// A stored section is cut anywhere, also inside a word. An earlier version whose words run across that cut is
    /// still found and removed.
    @Test func wordsAcrossACutSection() async throws {
        try await withAskStore { store, fixture in
            let token = memoryToken()
            let words = "Jon leads \(token)"
            let id = try await store.save(words, from: .typed(typed(words)))
            // Plain ASCII is cut at 8,192 bytes, here after the first letter of the token.
            let long = String(repeating: "x", count: 8_180) + " \(words) " + String(repeating: "y ", count: 2_000)
            let note = try await store.createNote(title: "Plan", body: long, at: askEpoch)
            try await store.commitNote(
                id: note, title: "Plan", body: "Nobody", author: .owner, at: askEpoch.addingTimeInterval(86_400))
            let question = try await store.memoryForgetQuestion(id: id)
            let earlier = question.alsoIn.filter(\.isEarlier)
            #expect(earlier.map(\.id) == [note] && earlier.map(\.earlier?.form) == [.own])
            try await store.forgetMemory(question, eraseDictation: true, removeEarlier: true)
            #expect(try await store.noteVersions(id: note).count == 1)
            #expect(try await remains(of: token, store, fixture) == [])
        }
    }

    /// A picture that the question said goes with an earlier version, and that the note shows again meanwhile, makes
    /// Forget refuse.
    @Test func aPictureChangedMeanwhile() async throws {
        try await withAskStore { store, _ in
            await store.setNoteIndexer(FakeNoteIndexer())
            let words = "Jon leads Harbor"
            let id = try await store.save(words, from: .typed(typed(words)))
            let note = try await store.createNote(title: "Plan", at: askEpoch)
            let picture = try await store.addAttachment(
                noteID: note, name: "only.png", contentType: "image/png", data: Data("only".utf8),
                taint: .thirdParty, at: askEpoch)
            for (day, body) in ["\(words) ![[\(picture)]]", "Now"].enumerated() {
                try await store.commitNote(
                    id: note, title: "Plan", body: body, author: .owner,
                    at: askEpoch.addingTimeInterval(Double(day + 1) * 86_400))
            }
            let question = try await store.memoryForgetQuestion(id: id)
            #expect(question.attachments.map(\.name) == ["only.png"])
            try await store.commitNote(
                id: note, title: "Plan", body: "Again ![[\(picture)]]", author: .owner,
                at: askEpoch.addingTimeInterval(3 * 86_400))
            let versions = try await store.noteVersions(id: note).count
            await #expect(throws: MemoryError.changed) {
                try await store.forgetMemory(question, eraseDictation: true, removeEarlier: true)
            }
            #expect(try await store.noteVersions(id: note).count == versions)
            #expect(try await store.memories().count == 1)
        }
    }

    // MARK: Messages

    /// Renaming the chat that holds the request while the question is open changes what Forget does to its titles, so
    /// Forget refuses.
    @Test func aRenamedChatMeanwhile() async throws {
        try await withAskStore { store, _ in
            let words = "Jon leads Harbor"
            let sent = try await store.ask(toRemember: words)
            let id = try await store.save(words, from: .asked(versionID: sent.version.id, range: sent.words))
            let chat = try await store.chat(of: sent.version)
            let question = try await store.memoryForgetQuestion(id: id)
            _ = try await store.renameConversation(id: chat, title: "Plan", at: askEpoch.addingTimeInterval(60))
            await #expect(throws: MemoryError.changed) {
                try await store.forgetMemory(question, choices: question.startingChoices)
            }
            #expect(try await store.memories().count == 1)
            #expect(try await store.messageText(sent.version.id) == "Remember that \(words)")
        }
    }

    // MARK: Undo

    /// Undo of a rename whose old title went with Forget is no longer offered, and the title stays.
    @Test func noUndoBringsBackAnOldTitle() async throws {
        try await withAskStore { store, _ in
            let words = "Jon leads Harbor"
            let id = try await store.save(words, from: .typed(typed(words)))
            let call = try await finishedMeeting(store, at: askEpoch, title: words, state: .done)
            let rename = try #require(
                try await store.renameMeeting(id: call, title: "Plan", at: askEpoch.addingTimeInterval(60)))
            let question = try await store.memoryForgetQuestion(id: id)
            try await store.forgetMemory(question, eraseDictation: true, removeEarlier: true)
            let undo = try await store.undoChangeSet(id: rename, at: askEpoch.addingTimeInterval(120))
            #expect(undo.state == .tombstone)
            let title = try await store.withDatabase { db in
                try String.fetchOne(db, sql: "SELECT title FROM meeting WHERE id = ?", arguments: [call])
            }
            #expect(title == "Plan")
        }
    }

    /// Undo of a summary edit whose old wording went with Forget is no longer offered, and the line keeps its words.
    @Test func noUndoBringsBackAnEditedLine() async throws {
        try await withAskStore { store, _ in
            let words = "Jon leads Harbor"
            let id = try await store.save(words, from: .typed(typed(words)))
            let call = try await store.call("It is them")
            try await summarize(store, call, ["The harbor", "The docks"], minute: 0)
            let line = try #require(
                try await store.meetingSummary(meetingID: call)?.lines.first { $0.text == "The harbor" })
            _ = try await store.editMeetingSummaryLine(id: line.id, .text(words), at: askEpoch.addingTimeInterval(60))
            let edit = try #require(
                try await store.editMeetingSummaryLine(id: line.id, .text("Two"), at: askEpoch.addingTimeInterval(120)))
            let question = try await store.memoryForgetQuestion(id: id)
            try await store.forgetMemory(question, choices: [.ownEarlier])
            let undo = try await store.undoChangeSet(id: edit, at: askEpoch.addingTimeInterval(180))
            #expect(undo.state == .tombstone)
            let shown = try await store.meetingSummary(meetingID: call)?.lines.map(\.text)
            #expect(shown == ["Two", "The docks"])
        }
    }

    /// Undo of a note edit whose earlier body went with Forget is no longer offered, and the note keeps its text.
    @Test func noUndoBringsBackARemovedBody() async throws {
        try await withAskStore { store, fixture in
            let token = memoryToken()
            let words = "Jon leads \(token)"
            let id = try await store.save(words, from: .typed(typed(words)))
            let note = try await store.createNote(title: "Plan", body: "Crew. \(words).", at: askEpoch)
            let edit = try await store.commitNote(
                id: note, title: "Plan", body: "Nobody", author: .owner, at: askEpoch.addingTimeInterval(86_400))
            let question = try await store.memoryForgetQuestion(id: id)
            try await store.forgetMemory(question, eraseDictation: true, removeEarlier: true)
            let undo = try await store.undoChangeSet(id: edit, at: askEpoch.addingTimeInterval(2 * 86_400))
            #expect(undo.state == .tombstone)
            let body = try await store.withDatabase { db in
                try String.fetchOne(db, sql: "SELECT body FROM note WHERE id = ?", arguments: [note])
            }
            #expect(body == "Nobody")
            #expect(try await remains(of: token, store, fixture) == [])
        }
    }
}

/// Saves a summary of `lines` as actions, `minute` minutes after the epoch. Returns the set that Undo reverts.
@discardableResult
private func summarize(_ store: LocalStore, _ call: String, _ lines: [String], minute: Double) async throws -> String? {
    let input = try requireValue(try await store.meetingSummaryInput(id: call))
    return try await store.saveMeetingSummary(
        MeetingSummaryDraft(
            template: "general", modelID: "test", milliseconds: 1, droppedLines: 0,
            lines: lines.map { .init(kind: .action, text: $0, segmentIDs: input.segments.map(\.id)) }),
        for: input, at: askEpoch.addingTimeInterval(minute * 60))
}

/// A finished answer whose cards quote `excerpts` of one item.
private func cite(_ store: LocalStore, kind: String, item: String, excerpts: [String]) async throws {
    let version = AskVersion(
        turnID: UUID().uuidString, ordinal: 1, text: "Who?", sentAt: askEpoch, lookIn: askScope())
    try await store.createConversation(firstVersion: version, attachments: [], at: askEpoch)
    let reply = try await store.beginReply(versionID: version.id, at: askEpoch)
    try await store.finishReply(
        id: reply, state: .done, text: "Them.", modelID: nil, durationMs: 1,
        sources: excerpts.enumerated().map {
            AskSourceRecord(number: $0.offset + 1, kind: kind, itemID: item, excerpt: $0.element, title: "Plan")
        }, at: askEpoch)
}

private func indexAll(_ store: LocalStore) async throws {
    for _ in 0..<16 {
        if try await store.advanceRetrievalBackfill(mayProceed: { true }) == .idle { return }
    }
    Issue.record("the index did not finish")
}
