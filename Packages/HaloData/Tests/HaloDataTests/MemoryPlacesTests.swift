import Foundation
import GRDB
import HaloCore
import Testing

@testable import HaloData

/// What Forget names and takes outside the memory itself: earlier text, files, cards and answers (add-agent-memory D6).
@Suite struct MemoryPlacesTests {
    // MARK: Earlier text

    /// Ask answers from a note's earlier version, also when the memory came from that note. Kept, the version stays in the
    /// note's history and Ask no longer reads it.
    @Test(arguments: [true, false]) func anEarlierVersionOfANote(removes: Bool) async throws {
        try await withAskStore { store, fixture in
            let token = memoryToken()
            let words = "Jon leads \(token)"
            let note = try await store.createNote(title: "Plan", body: "Crew\n\n\(words).", at: askEpoch)
            let id = try await store.save(words, from: .taken(MemoryItem(.note, id: note)))
            try await index(store)
            var request = RetrievalLexicalQuery(
                query: .init(terms: [.init(text: token)]), notes: .all, meetings: false)
            let passage = try #require(try await store.retrievalLexicalPage(request).passages.first)
            let reader = try await store.answer("It is them.")
            let asked = AskVersion(
                turnID: UUID().uuidString, ordinal: 1, text: "Who?", sentAt: askEpoch, lookIn: askScope())
            try await store.createConversation(firstVersion: asked, attachments: [], at: askEpoch)
            let cited = try await store.beginReply(versionID: asked.id, at: askEpoch)
            try await store.registerAskRetrievalInputs(replyID: cited, citations: [1: passage.citation])
            try await store.finishReply(
                id: cited, state: .done, text: "The note says who.", modelID: nil, durationMs: 1, sources: [],
                at: askEpoch)
            for (day, body) in ["Nobody yet", "Still nobody"].enumerated() {
                try await store.commitNote(
                    id: note, title: "Plan", body: body, author: .owner,
                    at: askEpoch.addingTimeInterval(Double(day + 1) * 86_400))
            }
            try await index(store)
            request.history = .includeEarlier
            #expect(try await store.retrievalLexicalPage(request).passages.count == 1)
            let question = try await store.memoryForgetQuestion(id: id)
            #expect(question.alsoIn.map(\.id) == [note] && question.alsoIn.allSatisfy(\.isEarlier))
            #expect(try await store.memoryPlaces(id: id).isEmpty, "the note does not say it now")
            #expect(question.answers([.dictations]) == 0)
            #expect(question.answers([.dictations, .ownEarlier]) == 1, "it read that version")
            try await store.forgetMemory(question, eraseDictation: true, removeEarlier: removes)
            #expect(try await store.replyText(reader.replyID) == "It is them.")
            #expect(try await store.replyText(cited) == (removes ? "" : "The note says who."))
            #expect(try await remains(of: token, store, fixture).isEmpty == removes)
            let left = try await store.retrievalLexicalPage(request).passages
            #expect(left.isEmpty, "Ask answers from a forgotten fact in no case")
            #expect(try await store.noteVersions(id: note).count == (removes ? 2 : 3))
        }
    }

    /// The current text stays, and so does an earlier version without the words. A long section is cut anywhere, so the
    /// sentence can be in two pieces.
    @Test func onlyTheVersionsThatSayItGo() async throws {
        try await withAskStore { store, fixture in
            let token = memoryToken()
            let words = "Jon leads \(token)"
            let id = try await store.save(words, from: .typed(typed(words)))
            var notes: [String] = []
            for length in stride(from: 2_040, through: 2_060, by: 4) {
                let long = String(repeating: "x", count: length) + " \(words) " + String(repeating: "y ", count: 4_000)
                let note = try await store.createNote(title: "Plan \(length)", body: "First text", at: askEpoch)
                for (day, body) in [long, "Crew. \(words)"].enumerated() {
                    try await store.commitNote(
                        id: note, title: "Plan \(length)", body: body, author: .owner,
                        at: askEpoch.addingTimeInterval(Double(day + 1) * 86_400))
                }
                notes.append(note)
            }
            let question = try await store.memoryForgetQuestion(id: id)
            #expect(question.alsoIn.count == 2 * notes.count, "each says it now and said it before")
            #expect(Set(question.alsoIn.filter(\.isEarlier).map(\.id)) == Set(notes))
            try await store.forgetMemory(question, eraseDictation: true, removeEarlier: true)
            for note in notes {
                let versions = try await store.noteVersions(id: note).map(\.versionID)
                var texts: [String] = []
                for version in versions { texts.append(try await store.noteVersionText(versionID: version) ?? "") }
                #expect(Set(texts) == ["First text", "Crew. \(words)"])
            }
            #expect(try await !remains(of: token, store, fixture).isEmpty, "the owner's current text is the owner's")
        }
    }

    /// The title before a rename, which Undo could bring back.
    @Test(arguments: ["note", "meeting", "ask_conversation"]) func anEarlierTitle(table: String) async throws {
        try await withAskStore { store, fixture in
            let token = memoryToken()
            let words = "Jon leads \(token)"
            let id = try await store.save(words, from: .typed(typed(words)))
            let later = askEpoch.addingTimeInterval(60)
            let item: String
            var named = ""
            switch table {
            case "note":
                item = try await store.createNote(title: words, body: "Crew", at: askEpoch)
                named = item
                try await store.commitNote(id: item, title: "Plan", body: "Crew", author: .owner, at: later)
            case "meeting":
                item = try await finishedMeeting(store, at: askEpoch, title: words, state: .done)
                named = item
                try await store.renameMeeting(id: item, title: "Plan", at: later)
            default:
                let message = AskVersion(
                    turnID: UUID().uuidString, ordinal: 1, text: "Who?", sentAt: askEpoch, lookIn: askScope())
                item = try await store.createConversation(firstVersion: message, attachments: [], at: askEpoch)
                named = message.id
                try await store.renameConversation(id: item, title: words, at: askEpoch)
                try await store.renameConversation(id: item, title: "Plan", at: later)
            }
            let question = try await store.memoryForgetQuestion(id: id)
            #expect(question.alsoIn.map(\.id) == [named] && question.alsoIn.allSatisfy(\.isEarlier))
            try await store.forgetMemory(question, eraseDictation: true, removeEarlier: true)
            #expect(try await remains(of: token, store, fixture) == [])
            let title = try await store.withDatabase { db in
                try String.fetchOne(db, sql: "SELECT title FROM \(table) WHERE id = ?", arguments: [item])
            }
            #expect(title == "Plan")
        }
    }

    /// A speaker's name and the call audio's name are words the owner typed. The question names a call that says the
    /// memory there now, and the name before a rename, which Undo could bring back, is the owner's earlier text: it goes
    /// when they choose that, and the name the call shows now stays.
    @Test(arguments: ["speaker", "callAudio"]) func aSpeakerName(place: String) async throws {
        try await withAskStore { store, fixture in
            let token = memoryToken()
            let words = "Jon leads \(token)"
            let id = try await store.save(words, from: .typed(typed(words)))
            let call = try await finishedMeeting(
                store, at: askEpoch, seconds: 4, state: .processing, audioExpiresAt: askEpoch.addingTimeInterval(86_400)
            )
            try await store.replaceSegments(
                meetingID: call, track: .others,
                with: [
                    // The call audio's name shows, and can be renamed, only while the call has no speakers.
                    MeetingSegmentDraft(
                        startMs: 0, endMs: 900, text: "Harbor opens in May", speaker: place == "speaker" ? 0 : nil),
                    MeetingSegmentDraft(
                        startMs: 1_500, endMs: 2_400, text: "Docks are full", speaker: place == "speaker" ? 1 : nil),
                ], engine: "parakeetUltra", ms: 1)
            try await store.setMeetingState(id: call, .done)
            let speaker = try await store.meetingSpeakers(id: call).first?.id ?? ""
            #expect(speaker.isEmpty == (place != "speaker"))
            func name(_ text: String) async throws -> String? {
                place == "speaker"
                    ? try await store.nameMeetingSpeakers(meetingID: call, names: [speaker: text], at: askEpoch)
                    : try await store.renameOthersSpeaker(id: call, label: text, at: askEpoch)
            }
            func shown() async throws -> String? {
                place == "speaker"
                    ? try await store.meetingSpeakers(id: call).first { $0.id == speaker }?.name
                    : try await store.meeting(id: call)?.speakerOthers
            }
            try #require(try await name(words) != nil)
            let now = try await store.memoryForgetQuestion(id: id)
            #expect(now.alsoIn.map(\.id) == [call] && !now.alsoIn.contains(where: \.isEarlier))
            let rename = try #require(try await name("Ana"))
            let question = try await store.memoryForgetQuestion(id: id)
            #expect(question.alsoIn.map(\.id) == [call] && question.alsoIn.allSatisfy(\.isEarlier))
            #expect(question.alsoIn.first?.earlier?.speakerNames.isEmpty == false)
            #expect(question.alsoIn.first?.earlier?.titles.isEmpty == true)
            try await store.forgetMemory(question, eraseDictation: true, removeEarlier: true)
            #expect(try await remains(of: token, store, fixture) == [])
            #expect(try await shown() == "Ana")
            let state = try await store.withDatabase { db in
                try String.fetchOne(db, sql: "SELECT undo_state FROM change_set WHERE id = ?", arguments: [rename])
            }
            #expect(state == "tombstone", "Undo of the rename would bring the words back")
        }
    }

    /// Restore Previous Transcript would bring the words back, in any of its texts.
    @Test(arguments: ["raw", "cleaned", "corrected"]) func aReplacedTranscript(place: String) async throws {
        try await withAskStore { store, fixture in
            let token = memoryToken()
            let words = "Jon leads \(token)"
            let id = try await store.save(words, from: .typed(typed(words)))
            let dictation = try await store.insertDictation(
                rawText: place == "raw" ? words : "Raw", cleanedText: place == "cleaned" ? words : nil, bundleID: nil,
                createdAt: askEpoch)
            if place == "corrected" { try await store.setCorrectedText(id: dictation, text: words) }
            try await store.retryDictation(id: dictation, fields: textFields("Other"))
            let question = try await store.memoryForgetQuestion(id: id)
            #expect(question.alsoIn.map(\.id) == [dictation] && question.alsoIn.allSatisfy(\.isEarlier))
            try await store.forgetMemory(question, eraseDictation: true, removeEarlier: true)
            #expect(try await remains(of: token, store, fixture) == [])
            #expect(try await store.restorePreviousTranscript(id: dictation) == false)
            #expect(try await store.dictation(id: dictation)?.rawText == "Other")
        }
    }

    @Test func anEarlierSummaryOfACall() async throws {
        try await withAskStore { store, fixture in
            let token = memoryToken()
            let words = "Jon leads \(token)"
            let id = try await store.save(words, from: .typed(typed(words)))
            let call = try await store.call("It is them")
            var sets: [String?] = []
            for text in [words, "The docks"] {
                let input = try #require(try await store.meetingSummaryInput(id: call))
                let set = try await store.saveMeetingSummary(
                    MeetingSummaryDraft(
                        template: "general", modelID: "test", milliseconds: 1, droppedLines: 0,
                        lines: [.init(kind: .decision, text: text, segmentIDs: input.segments.map(\.id))]),
                    for: input, at: askEpoch)
                sets.append(set)
            }
            let question = try await store.memoryForgetQuestion(id: id)
            #expect(question.alsoIn.map(\.id) == [call] && question.alsoIn.allSatisfy(\.isEarlier))
            try await store.forgetMemory(question, eraseDictation: true)
            #expect(try await remains(of: token, store, fixture) == [])
            _ = try? await store.undoChangeSet(id: try #require(sets[1]), at: askEpoch)
            #expect(try await store.meetingSummary(meetingID: call)?.lines.map(\.text) == ["The docks"])
        }
    }

    /// The current summary keeps Halo's first words beside the owner's, every sentence in between for Undo, and the lines
    /// that nobody sees (B1 of the audit of fc4ee1bd4). Whatever the owner ever wrote in needs their tick, except Halo's
    /// first sentence of a line that still shows.
    @Test(arguments: [
        "once", "twice", "own words", "back", "own between", "own removed", "removed", "dismissed", "replaced",
    ])
    func anEarlierLineOfTheCurrentSummary(how: String) async throws {
        try await withAskStore { store, fixture in
            let token = memoryToken()
            let words = "Jon leads \(token)"
            let id = try await store.save(words, from: .typed(typed(words)))
            let call = try await store.call("It is them")
            let input = try #require(try await store.meetingSummaryInput(id: call))
            let wrote = how.hasPrefix("own ") && how != "own removed" ? "The harbor" : words
            _ = try await store.saveMeetingSummary(
                MeetingSummaryDraft(
                    template: "general", modelID: "test", milliseconds: 1, droppedLines: 0,
                    lines: [wrote, "The docks"].map {
                        .init(kind: .action, text: $0, segmentIDs: input.segments.map(\.id))
                    }), for: input, at: askEpoch)
            let line = try #require(try await store.meetingSummary(meetingID: call)?.lines.first { $0.text == wrote })
            let edits: [MeetingSummaryEdit] =
                switch how {
                case "once": [.text("One")]
                case "twice": [.text("One"), .text("Two")]
                case "own words": [.text(words), .text("Two")]
                case "back": [.text("One"), .text(words), .text("Two")]
                case "own between": [.text(words), .text("The harbor"), .remove]
                case "own removed": [.text("One"), .text(words), .remove]
                case "removed": [.remove]
                case "replaced": []
                default: [.status(.dismissed)]
                }
            var sets: [String] = []
            for (minute, edit) in edits.enumerated() {
                let time = askEpoch.addingTimeInterval(Double(minute + 1) * 60)
                if let set = try await store.editMeetingSummaryLine(id: line.id, edit, at: time) { sets.append(set) }
            }
            if how == "replaced" {
                try await store.write { db in
                    try db.execute(
                        sql: """
                            UPDATE meeting_summary_line SET replaced_by = (
                              SELECT id FROM meeting_summary_line WHERE text = 'The docks') WHERE id = ?
                            """, arguments: [line.id])
                }
            }
            let shown = try await store.meetingSummary(meetingID: call)?.lines.map(\.text)
            let question = try await store.memoryForgetQuestion(id: id)
            let form: MemoryForgetQuestion.Earlier.Form =
                ["own words", "own between", "own removed"].contains(how) ? .own : .halo
            // In "back" the owner typed Halo's sentence again, so it is the same sentence.
            #expect(question.alsoIn.map(\.earlier?.form) == [form] && question.alsoIn.map(\.id) == [call])
            #expect(question.alsoIn.first?.earlier?.lineCount == 1)
            #expect(question.startingChoices == (form == .halo ? [.haloEarlier] : []))
            try await store.forgetMemory(question, choices: question.startingChoices)
            #expect(try await remains(of: token, store, fixture).isEmpty == (form == .halo))
            #expect(try await store.meetingSummary(meetingID: call)?.lines.map(\.text) == shown, "the window stays")
            if form == .own {
                let again = try await store.save(words, from: .typed(typed(words)))
                let question = try await store.memoryForgetQuestion(id: again)
                try await store.forgetMemory(question, choices: [.ownEarlier])
                #expect(try await remains(of: token, store, fixture) == [])
            }
            for set in sets.reversed() { _ = try? await store.undoChangeSet(id: set, at: askEpoch) }
            let left = try await store.meetingSummary(meetingID: call)?.lines.map(\.text) ?? []
            #expect(!left.contains { $0.contains(token) } && left.contains("The docks"))
            if sets.isEmpty || how == "once" { #expect(left == shown) }
        }
    }

    /// The owner's sentence stays the owner's after Halo's first one went, also when a later summary hides it.
    @Test func aRewrittenLineNeverBecomesHalos() async throws {
        try await withAskStore { store, _ in
            let words = "Jon leads Harbor"
            let own = "Cameron leads Harbor"
            let id = try await store.save(words, from: .typed(typed(words)))
            let next = try await store.save(own, from: .typed(typed(own)))
            let call = try await store.call("It is them")
            func summarize(_ lines: [String], minute: Double) async throws {
                let input = try #require(try await store.meetingSummaryInput(id: call))
                _ = try await store.saveMeetingSummary(
                    MeetingSummaryDraft(
                        template: "general", modelID: "test", milliseconds: 1, droppedLines: 0,
                        lines: lines.map { .init(kind: .decision, text: $0, segmentIDs: input.segments.map(\.id)) }),
                    for: input, at: askEpoch.addingTimeInterval(minute * 60))
            }
            try await summarize([words, "The docks"], minute: 0)
            let line = try #require(try await store.meetingSummary(meetingID: call)?.lines.first { $0.text == words })
            _ = try await store.editMeetingSummaryLine(id: line.id, .text(own), at: askEpoch.addingTimeInterval(60))

            let question = try await store.memoryForgetQuestion(id: id)
            #expect(question.startingChoices == [.haloEarlier])
            try await store.forgetMemory(question, choices: question.startingChoices)
            let shown = try #require(try await store.meetingSummary(meetingID: call)?.lines.first { $0.id == line.id })
            #expect(shown.text == own && shown.isReworded)

            try await summarize(["The docks"], minute: 2)
            let later = try await store.memoryForgetQuestion(id: next)
            #expect(later.alsoIn.compactMap(\.earlier?.form) == [.own] && later.startingChoices == [])
            try await store.forgetMemory(later, choices: later.startingChoices)
            let left = try await store.withDatabase { db in
                try String.fetchSet(db, sql: "SELECT text FROM meeting_summary_line")
            }
            #expect(left.contains(own))
        }
    }

    /// Two actions that lost Halo's first sentence have nothing in common because of it: going back to the earlier summary
    /// hides no suggestion there.
    @Test func aForgottenSentenceMatchesNothing() async throws {
        try await withAskStore { store, _ in
            let call = try await store.call("It is them")
            var sets: [String?] = []
            for (minute, text) in ["Order the crane", "Paint the fence"].enumerated() {
                let input = try #require(try await store.meetingSummaryInput(id: call))
                let set = try await store.saveMeetingSummary(
                    MeetingSummaryDraft(
                        template: "general", modelID: "test", milliseconds: 1, droppedLines: 0,
                        lines: [.init(kind: .action, text: text, segmentIDs: input.segments.map(\.id))]),
                    for: input, at: askEpoch.addingTimeInterval(Double(minute) * 60))
                sets.append(set)
            }
            let fence = try #require(try await store.meetingSummary(meetingID: call)?.lines.first)
            _ = try await store.editMeetingSummaryLine(
                id: fence.id, .status(.open), at: askEpoch.addingTimeInterval(120))
            // As a Forget leaves them.
            try await store.write { db in
                try db.execute(sql: "UPDATE meeting_summary_line SET machine_text = '[forgotten]'")
            }
            _ = try await store.undoChangeSet(id: try #require(sets[1]), at: askEpoch.addingTimeInterval(180))
            let shown = try await store.meetingSummary(meetingID: call)?.lines.map(\.text) ?? []
            #expect(Set(shown) == ["Order the crane", "Paint the fence"])
        }
    }

    /// Only the lines of an old summary that say it go, and not when they only come close.
    @Test func theRestOfAnOldSummaryStays() async throws {
        try await withAskStore { store, _ in
            let words = "Jon leads Harbor"
            let id = try await store.save(words, from: .typed(typed(words)))
            let call = try await store.call("It is them")
            for lines in [["The budget is 40", words, "Jon thinks Harbor leads the market"], ["The docks"]] {
                let input = try #require(try await store.meetingSummaryInput(id: call))
                _ = try await store.saveMeetingSummary(
                    MeetingSummaryDraft(
                        template: "general", modelID: "test", milliseconds: 1, droppedLines: 0,
                        lines: lines.map { .init(kind: .decision, text: $0, segmentIDs: input.segments.map(\.id)) }),
                    for: input, at: askEpoch)
            }
            let question = try await store.memoryForgetQuestion(id: id)
            #expect(Set(question.alsoIn.map(\.earlier?.form)) == [.halo, .near])
            try await store.forgetMemory(question, choices: Set(MemoryForgetChoice.allCases))
            let left = try await store.withDatabase { db in
                try String.fetchSet(db, sql: "SELECT text FROM meeting_summary_line")
            }
            #expect(left == ["The budget is 40", "Jon thinks Harbor leads the market", "The docks"])
        }
    }

    /// Deleting an earlier version takes everything in it, so nothing goes unless the owner ticks it, and the question
    /// counts exactly what would (B2 of the audit of fc4ee1bd4).
    @Test(arguments: [true, false]) func theNoteStillSaysIt(ticks: Bool) async throws {
        try await withAskStore { store, _ in
            let words = "Jon leads Harbor"
            let id = try await store.save(words, from: .typed(typed(words)))
            let note = try await store.createNote(title: "Plan", body: "\(words).\n\nDraft 0", at: askEpoch)
            _ = try await store.nameNoteVersion(id: note, name: "Keep this", at: askEpoch)
            for day in 1...6 {
                let said = day == 3 ? "Harbor is what Jon leads" : words
                try await store.commitNote(
                    id: note, title: "Plan", body: "\(said).\n\nDraft \(day)", author: .owner,
                    at: askEpoch.addingTimeInterval(Double(day) * 86_400))
            }
            let before = try await store.noteVersions(id: note).count
            let question = try await store.memoryForgetQuestion(id: id)
            #expect(!question.startingChoices.contains(.ownEarlier))
            let own = try #require(question.alsoIn.compactMap(\.earlier).first { $0.form == .own })
            #expect(own.names == ["Keep this"] && own.versions.count == 5)
            #expect(question.alsoIn.filter { !$0.isEarlier }.map(\.id) == [note], "it still says it")
            #expect(question.alsoIn.count { $0.earlier?.form == .near } == 1)
            try await store.forgetMemory(
                question, choices: ticks ? Set(MemoryForgetChoice.allCases) : question.startingChoices)
            let left = try await store.noteVersions(id: note)
            #expect(left.count == before - (ticks ? own.versions.count : 0))
            var texts: [String] = []
            for version in left { texts.append(try await store.noteVersionText(versionID: version.versionID) ?? "") }
            #expect(texts.contains("Harbor is what Jon leads.\n\nDraft 3"), "words near each other are never removed")
            #expect(texts.contains("\(words).\n\nDraft 6"))
            #expect(left.contains { $0.name == "Keep this" } == !ticks)
        }
    }

    /// Words on both sides of a heading, or in the title and the text, are two statements: named, never removed.
    @Test(arguments: [
        ("Plan", "Jon leads\n# Harbor\nDocks\n"), ("Plan", "# Harbor\nThe docks\n# Crew\nJon leads it\n"),
        ("Harbor", "Jon leads it"),
    ])
    func wordsInTwoPlacesOfAnEarlierVersion(title: String, body: String) async throws {
        try await withAskStore { store, _ in
            let words = "Jon leads Harbor"
            let id = try await store.save(words, from: .typed(typed(words)))
            let now = try await store.createNote(title: title, body: body, at: askEpoch)
            let past = try await store.createNote(title: "\(title) 2", body: body, at: askEpoch)
            try await store.commitNote(
                id: past, title: "\(title) 2", body: "Other", author: .owner, at: askEpoch.addingTimeInterval(60))
            let question = try await store.memoryForgetQuestion(id: id)
            #expect(question.alsoIn.filter { !$0.isEarlier }.map(\.id) == [now])
            let earlier = question.alsoIn.filter(\.isEarlier)
            #expect(earlier.map(\.id) == [past] && earlier.map(\.earlier?.form) == [.near])
            try await store.forgetMemory(question, choices: Set(MemoryForgetChoice.allCases))
            #expect(try await store.noteVersions(id: past).count == 2)
        }
    }

    /// The end of an excerpt has no mark, and can be inside a word.
    @Test func theCutEndOfACard() {
        let phrases = MemoryPhrases([
            "Jon leads Harbor", "The docks open", "The crew meets in the north hall on Fridays",
        ])
        for text in [
            "Jon leads Har…", "So Jon leads", "…leads Harbor, they said", "eads harbor",
            "we know the crew meets in the n",
            "leads Har",
        ] { #expect(phrases.isCutOff(in: text), "\(text)") }
        for text in [
            "Harbor is what Jon leads the", "Jon", "Docks", "the crew", "", "Leads are for Jon", "hall on Fridays",
            "look at the d", "s open",
        ] {
            #expect(!phrases.isCutOff(in: text), "\(text)")
        }
    }

    /// Without knowing that it was cut, a card must hold a word that tells the fact.
    @Test func aCutCardTellsTheFact() {
        for (words, kept, emptied) in [
            ("My sister is Mia", "Say hello to my sister", "sister is Mi"),
            ("Jon leads Harbor", "The docks", "The list that Jon leads"),
            // A name or a number does not make the rest harmless.
            ("My brother was arrested in Lisbon", "Call my brother", "so my brother was arrested"),
            ("I skip my tablets since June 2023", "That is my", "and I skip my tablets since"),
            ("My boss is suing Jon", "He is my boss", "my boss is suing"),
            ("Our gate code is 12", "That one is our", "our gate code"),
        ] {
            let phrases = MemoryPhrases([words])
            #expect(phrases.isCutOff(in: emptied, telling: true), "\(emptied)")
            #expect(!phrases.isCutOff(in: kept, telling: true), "\(kept)")
        }
        // Nothing in it is rarer than the rest.
        #expect(MemoryPhrases(["My mother is early"]).isCutOff(in: "So my mother is", telling: true))
    }

    /// Nobody knows whether a card of a call was cut.
    @Test func aCutCardOfACallLosesThePrivatePart() async throws {
        try await withAskStore { store, _ in
            let id = try await store.save(
                "My brother was arrested in Lisbon", from: .typed(typed("My brother was arrested in Lisbon")))
            let call = try await store.call("Docks")
            let version = AskVersion(
                turnID: UUID().uuidString, ordinal: 1, text: "Who?", sentAt: askEpoch, lookIn: askScope())
            try await store.createConversation(firstVersion: version, attachments: [], at: askEpoch)
            let reply = try await store.beginReply(versionID: version.id, at: askEpoch)
            let excerpts = ["we said that my brother was arrested", "so we will call my brother"]
            try await store.finishReply(
                id: reply, state: .done, text: "Them.", modelID: nil, durationMs: 1,
                sources: excerpts.enumerated().map {
                    AskSourceRecord(
                        number: $0.offset + 1, kind: "meeting", itemID: call, excerpt: $0.element, title: "Plan")
                }, at: askEpoch)
            try await store.forget(id)
            let left = try await store.withDatabase { db in
                try String.fetchAll(db, sql: "SELECT excerpt FROM ask_source WHERE excerpt IS NOT NULL")
            }
            #expect(left == [excerpts[1]])
        }
    }

    /// A card whose item still shows it is emptied only when the words go on across its start or end, word by word as
    /// `isSaid` reads them, also across a line break.
    @Test(arguments: ["note", "dictation", "chat"], [true, false])
    func aCardIsCutOnlyInsideTheWords(kind: String, isEdited: Bool) async throws {
        try await withAskStore { store, _ in
            let id = try await store.save("Jon leads Harbor", from: .typed(typed("Jon leads Harbor")))
            let texts = ["Here is the list that Jon leads. Mia is far.", "We know that Jon leads\nHarbor well."]
            for (number, text) in texts.enumerated() {
                let item: String
                switch kind {
                case "note":
                    item = try await store.createNote(title: "Plan \(number)", body: text, at: askEpoch)
                    if isEdited {
                        try await store.commitNote(
                            id: item, title: "Plan \(number)", body: "Other", author: .owner,
                            at: askEpoch.addingTimeInterval(60))
                    }
                case "dictation":
                    item = try await store.insertDictation(
                        rawText: text, cleanedText: nil, bundleID: nil, createdAt: askEpoch)
                    if isEdited { try await store.retryDictation(id: item, fields: textFields("Other")) }
                default: item = try await askChat(store, text: text, drafts: []).id
                }
                let version = AskVersion(
                    turnID: UUID().uuidString, ordinal: 1, text: "Who?", sentAt: askEpoch, lookIn: askScope())
                try await store.createConversation(firstVersion: version, attachments: [], at: askEpoch)
                let reply = try await store.beginReply(versionID: version.id, at: askEpoch)
                try await store.finishReply(
                    id: reply, state: .done, text: "Them.", modelID: nil, durationMs: 1,
                    sources: [
                        AskSourceRecord(
                            number: 1, kind: kind, itemID: item,
                            excerpt: number == 0 ? "the list that Jon leads" : "that Jon leads",
                            title: "Plan")
                    ], at: askEpoch)
            }
            try await store.forget(id)
            let left = try await store.withDatabase { db in
                try String.fetchAll(db, sql: "SELECT excerpt FROM ask_source WHERE excerpt IS NOT NULL")
            }
            #expect(left == ["the list that Jon leads"])
        }
    }

    /// The dictation starts ticked only when it says nothing but the request, in what was heard as well as in what cleanup
    /// left, and when nothing else goes with it.
    @Test(
        arguments: [
            ("Remember that Jon leads Harbor.", nil, true), ("Please remember that jon leads harbor", nil, true),
            ("remember that jon leads harbor", "Remember that Jon leads Harbor.", true),
            ("Remember that Jon leads Harbor. The docks open at 9.", nil, false),
            ("Remember that Jon leads Harbor. The docks open at 9.", "Remember that Jon leads Harbor.", false),
            ("The docks open at 9, remember Jon leads Harbor", nil, false),
            ("Remember that Jon leads Harbor and the docks", nil, false),
        ] as [(String, String?, Bool)])
    func aDictationWithMoreInItStartsUnticked(heard: String, cleaned: String?, isOnlyRequest: Bool) async throws {
        try await withAskStore { store, _ in
            let dictation = try await store.insertDictation(
                rawText: heard, cleanedText: cleaned, bundleID: nil, createdAt: askEpoch)
            let id = try await store.tell("Jon leads Harbor", dictation: dictation)
            let question = try await store.memoryForgetQuestion(id: id)
            #expect(
                question.dictationIDs == [dictation] && question.startingChoices.contains(.dictations) == isOnlyRequest)
            try await store.save("Harbor leads", from: .taken(MemoryItem(.dictation, id: dictation)))
            #expect(try await !store.memoryForgetQuestion(id: id).startingChoices.contains(.dictations))
        }
    }

    /// The same with a text that the owner corrected, and with the transcript that a retry replaced (the third audit's
    /// `theDictationBox`). One that says more since the question was asked is not erased.
    @Test(arguments: ["corrected", "retried"]) func anOlderTextOfTheDictationCounts(how: String) async throws {
        try await withAskStore { store, _ in
            let words = "Jon leads Harbor"
            let dictation = try await store.insertDictation(
                rawText: "The budget is forty. Remember that \(words).", cleanedText: nil, bundleID: nil,
                createdAt: askEpoch)
            if how == "corrected" {
                try await store.setCorrectedText(id: dictation, text: "Remember that \(words).")
            } else {
                try await store.retryDictation(id: dictation, fields: textFields("Remember that \(words)"))
            }
            let id = try await store.tell(words, dictation: dictation)
            let question = try await store.memoryForgetQuestion(id: id)
            #expect(question.dictationIDs == [dictation] && !question.dictationsAreOnlyRequests)
            #expect(!question.startingChoices.contains(.dictations))

            let other = "The docks open"
            let plain = try await store.insertDictation(
                rawText: "Remember that \(other)", cleanedText: nil, bundleID: nil, createdAt: askEpoch)
            let ticked = try await store.memoryForgetQuestion(id: store.tell(other, dictation: plain))
            #expect(ticked.startingChoices == [.dictations])
            try await store.retryDictation(id: plain, fields: textFields("Remember that \(other) at nine"))
            await #expect(throws: MemoryError.changed) {
                try await store.forgetMemory(ticked, choices: ticked.startingChoices)
            }
        }
    }

    /// A picture that only a deleted version shows goes with it, so the question counts it. One that the note still shows
    /// is not named.
    @Test(arguments: [true, false]) func aPictureOfAnEarlierVersion(ticks: Bool) async throws {
        try await withAskStore { store, _ in
            await store.setNoteIndexer(FakeNoteIndexer())
            let words = "Jon leads Harbor"
            let id = try await store.save(words, from: .typed(typed(words)))
            let note = try await store.createNote(title: "Plan", at: askEpoch)
            var names: [String] = []
            for (name, type) in [("only.png", "image/png"), ("list.pdf", "application/pdf"), ("kept.png", "image/png")]
            {
                names.append(
                    try await store.addAttachment(
                        noteID: note, name: name, contentType: type, data: Data(name.utf8), taint: .thirdParty,
                        at: askEpoch))
            }
            let shown = names.map { "![[\($0)]]" }
            for (day, body) in ["\(words) \(shown.joined(separator: " "))", "Now \(shown[2])"].enumerated() {
                try await store.commitNote(
                    id: note, title: "Plan", body: body, author: .owner,
                    at: askEpoch.addingTimeInterval(Double(day + 1) * 86_400))
            }
            let question = try await store.memoryForgetQuestion(id: id)
            #expect(question.attachments.map(\.name) == ["list.pdf", "only.png"])
            #expect(question.attachments.map(\.isPicture) == [false, true])
            let files = regularFiles(under: await store.attachmentsURL).count
            #expect(files == 3)
            #expect(try await store.forgetMemory(question, eraseDictation: true, removeEarlier: ticks))
            #expect(regularFiles(under: await store.attachmentsURL).count == files - (ticks ? 2 : 0))
            #expect((try await store.attachmentData(name: names[0]) == nil) == ticks)
            #expect(try await store.attachmentData(name: names[2]) != nil)
        }
    }

    /// Earlier text that appears while the question is open is asked about, and one that the owner keeps is not.
    @Test(arguments: [true, false]) func earlierTextChangedMeanwhile(removes: Bool) async throws {
        try await withAskStore { store, _ in
            let words = "Jon leads Harbor"
            let id = try await store.save(words, from: .typed(typed(words)))
            let note = try await store.createNote(title: "Plan", body: words, at: askEpoch)
            let question = try await store.memoryForgetQuestion(id: id)
            #expect(question.alsoIn.filter(\.isEarlier).isEmpty)
            try await store.commitNote(
                id: note, title: "Plan", body: "Nobody", author: .owner, at: askEpoch.addingTimeInterval(60))
            guard removes else {
                try await store.forgetMemory(question, eraseDictation: true, removeEarlier: false)
                return
            }
            await #expect(throws: MemoryError.changed) {
                try await store.forgetMemory(question, eraseDictation: true, removeEarlier: true)
            }
            #expect(try await store.memories().count == 1)
            #expect(try await store.noteVersions(id: note).count == 2)
        }
    }

    /// Another memory said it before it changed, ended or was corrected. A question about the past can still read it.
    @Test(arguments: ["changed", "ended", "corrected", "current"])
    func anotherMemoryThatSaidIt(how: String) async throws {
        try await withAskStore { store, _ in
            let words = "Jon leads Harbor"
            let first = try await store.save(words, from: .typed(typed(words)), since: on("2025-01-01"))
            let next = "Cameron leads Harbor"
            switch how {
            case "changed":
                try await store.changeMemory(
                    id: first, to: next, marks: typed(next), on: on("2025-06-01"), at: askEpoch)
            case "ended": try await store.endMemory(id: first, on: on("2025-06-01"), at: askEpoch)
            case "corrected": try await store.correctMemory(id: first, to: next, marks: typed(next), at: askEpoch)
            default:
                let longer = "Jon leads Harbor in May"
                try await store.correctMemory(id: first, to: longer, marks: typed(longer), at: askEpoch)
            }
            let again = try await store.save(words, from: .typed(typed(words)))
            let similar = try await store.memoryForgetQuestion(id: again).similar
            #expect(similar.map(\.memoryID) == [first] && again != first)
            #expect(similar.map(\.isOpen) == [how == "current"])
            if how != "current" {
                let version = try #require(similar.first)
                #expect(version.words == words)
                try await store.forget(first, version: version.id)
                #expect(try await store.memoryForgetQuestion(id: again).similar.isEmpty)
            }
        }
    }

    // MARK: Names and files

    /// A call's title and the text of a file in another message are in no word index.
    @Test func aCallTitleAndAnotherFile() async throws {
        try await withAskStore { store, _ in
            let words = "Jon leads Harbor"
            let id = try await store.tell(words)
            let call = try await finishedMeeting(store, at: askEpoch, title: words, state: .done)
            let inside = try await askChat(store, text: "Read this", drafts: [(askDraft("So \(words)."), "a.txt")])
            let named = try await askChat(store, text: "And this", drafts: [(askDraft("Docks"), "\(words).txt")])
            let places = try await store.memoryForgetQuestion(id: id).alsoIn
            let messages = [inside, named].compactMap { $0.selectedPath().first?.id }
            #expect(Set(places.map(\.id)) == Set(messages + [call]) && places.count == 3)
        }
    }

    /// The files of the request go with it unless the owner keeps them. The same file in another message stays.
    @Test(arguments: [true, false], [true, false])
    func theFilesOfTheRequest(deletes: Bool, isShared: Bool) async throws {
        try await withAskStore { store, fixture in
            let token = memoryToken()
            let words = "Jon leads \(token)"
            let text = "Remember that \(words)"
            let drafts = [askDraft("Crew"), askDraft("Docks")]
            let request = AskVersion(
                turnID: UUID().uuidString, ordinal: 1, text: text, origins: typed(text), sentAt: askEpoch,
                lookIn: askScope(), attachments: [askRef(drafts[0], "\(token).txt"), askRef(drafts[1], "b.txt")])
            try await store.createConversation(firstVersion: request, attachments: drafts, at: askEpoch)
            let other = isShared ? try await askChat(store, text: "Read", drafts: [(drafts[1], "b.txt")]) : nil
            let id = try await store.save(
                words, from: .asked(versionID: request.id, range: "Remember that ".utf16.count..<text.utf16.count))
            _ = try await store.branchConversation(throughVersionID: request.id, at: askEpoch)
            let question = try await store.memoryForgetQuestion(id: id)
            #expect(question.files.map(\.name) == ["b.txt", "\(token).txt"])
            #expect(question.filesAreOnlyHere == !isShared && question.files.allSatisfy { !$0.isPasted })
            #expect(!question.startingChoices.contains(.files), "Halo cannot know whether the owner still has the file")
            #expect(try await store.forgetMemory(question, eraseDictation: true, deleteFiles: deletes))
            #expect(attachmentFiles(fixture).count == (deletes ? (isShared ? 1 : 0) : 2))
            #expect(try await askCount(store, "ask_blob") == attachmentFiles(fixture).count)
            #expect(try await remains(of: token, store, fixture).isEmpty == deletes)
            if let other {
                #expect(try await store.conversation(id: other.id)?.selectedPath().first?.attachments.count == 1)
            }
        }
    }

    /// Delete on a refused message takes the whole message.
    @Test func theFilesOfARefusedMessageGo() async throws {
        try await withAskStore { store, fixture in
            let draft = askDraft("Crew")
            let text = "Remember that my PIN is 4821"
            let refused = AskVersion(
                turnID: UUID().uuidString, ordinal: 1, text: text, origins: typed(text), sentAt: askEpoch,
                lookIn: askScope(), attachments: [askRef(draft, "pin.txt")])
            try await store.createConversation(firstVersion: refused, attachments: [draft], at: askEpoch)
            #expect(attachmentFiles(fixture).count == 1)
            #expect(try await store.eraseRefusedMessage(versionID: refused.id))
            #expect(attachmentFiles(fixture).isEmpty)
            #expect(try await askCount(store, "ask_version_attachment") == 0)
        }
    }

    /// Its sentence of now only comes close. The question names both, and the earlier one can be removed alone.
    @Test func anotherMemoryThatSaidItAndNowComesClose() async throws {
        try await withAskStore { store, _ in
            let (words, next) = ("Jon leads Harbor", "Harbor is what Jon leads")
            let first = try await store.save(words, from: .typed(typed(words)))
            try await store.correctMemory(id: first, to: next, marks: typed(next), at: askEpoch)
            let again = try await store.save(words, from: .typed(typed(words)))
            let similar = try await store.memoryForgetQuestion(id: again).similar
            #expect(similar.map(\.words) == [next, words] && similar.map(\.isOpen) == [true, false])
            #expect(Set(similar.map(\.memoryID)) == [first])
            try await store.forget(first, version: try #require(similar.last).id)
            #expect(try await store.memoryForgetQuestion(id: again).similar.map(\.words) == [next])
        }
    }

    /// Floor 4 is not close to floor 2, in a memory, in a note and in its earlier text. The memory that said floor 2
    /// before is named with that sentence. A number told as a word is close, also beside another number.
    @Test func aNumberMustBeTheSame() async throws {
        try await withAskStore { store, _ in
            let (words, next) = ("Jon sits on floor 2", "Jon sits on floor 4")
            let first = try await store.save(words, from: .typed(typed(words)))
            try await store.correctMemory(id: first, to: next, marks: typed(next), at: askEpoch)
            let again = try await store.save(words, from: .typed(typed(words)))
            let close = try await store.createNote(title: "Desks", body: "Floor 2 is where Jon sits.", at: askEpoch)
            let other = try await store.createNote(title: "Plan", body: "Floor 4 is where Jon sits.", at: askEpoch)
            try await store.commitNote(
                id: other, title: "Plan", body: "Docks", author: .owner, at: askEpoch.addingTimeInterval(60))
            func told(_ words: String) async throws -> String {
                try await store.insertDictation(rawText: words, cleanedText: nil, bundleID: nil, createdAt: askEpoch)
            }
            let spoken = try await told("At 10 I saw that Jon sits on floor two")
            let both = try await told("Cameron has floor 4 and Jon sits on floor two")
            _ = try await told("Jon sits on floor 4")
            let question = try await store.memoryForgetQuestion(id: again)
            #expect(question.similar.map(\.words) == [words] && question.similar.map(\.memoryID) == [first])
            #expect(Set(question.alsoIn.map(\.id)) == [close, spoken, both])
        }
    }

    /// "January 15th" is January 15 and "1,200" is 1200, in both directions, and another number is not close.
    @Test(arguments: [
        ("The launch is on January 15", "On January 15th we have the launch", "On January 16th we have the launch"),
        ("The launch is on January 15th", "On January 15 we have the launch", "On January 16 we have the launch"),
        (
            "The venue holds 1200 people", "For 1,200 people the venue holds enough chairs",
            "For 1,300 people the venue holds enough chairs"
        ),
        (
            "The venue holds 1,200 people", "For 1200 people the venue holds enough chairs",
            "For 1300 people the venue holds enough chairs"
        ),
        ("The budget is 1,200", "It says 1200 for the budget", "It says 1300 for the budget"),
    ])
    func aNumberCanBeWrittenInTwoWays(words: String, same: String, other: String) async throws {
        try await withAskStore { store, _ in
            let id = try await store.save(words, from: .typed(typed(words)))
            let note = try await store.createNote(title: "Same", body: same, at: askEpoch)
            _ = try await store.createNote(title: "Other", body: other, at: askEpoch)
            let dictation = try await store.insertDictation(
                rawText: same, cleanedText: nil, bundleID: nil, createdAt: askEpoch)
            _ = try await store.insertDictation(
                rawText: other, cleanedText: nil, bundleID: nil, createdAt: askEpoch)
            #expect(try await Set(store.memoryForgetQuestion(id: id).alsoIn.map(\.id)) == [note, dictation])
        }
    }

    /// The question said that Halo keeps the file because another message has it. Without that message it would be gone.
    @Test func aFileThatIsNowOnlyHereIsAskedAgain() async throws {
        try await withAskStore { store, fixture in
            let words = "Jon leads Harbor"
            let text = "Remember that \(words)"
            let draft = askDraft("Crew")
            let request = AskVersion(
                turnID: UUID().uuidString, ordinal: 1, text: text, origins: typed(text), sentAt: askEpoch,
                lookIn: askScope(), attachments: [askRef(draft, "a.txt")])
            try await store.createConversation(firstVersion: request, attachments: [draft], at: askEpoch)
            let other = try await askChat(store, text: "Read", drafts: [(draft, "a.txt")])
            let id = try await store.save(
                words, from: .asked(versionID: request.id, range: "Remember that ".utf16.count..<text.utf16.count))
            let question = try await store.memoryForgetQuestion(id: id)
            #expect(!question.filesAreOnlyHere)
            try await store.deleteConversationNow(id: other.id)
            await #expect(throws: MemoryError.changed) {
                try await store.forgetMemory(question, eraseDictation: true, deleteFiles: true)
            }
            #expect(attachmentFiles(fixture).count == 1)
        }
    }

    // MARK: Cards and answers

    /// A card keeps its own copy, which can be the last one: here the item says something else by now.
    @Test(arguments: ["dictation", "note", "meeting", "chat"], [true, false])
    func noCardKeepsTheWords(kind: String, reads: Bool) async throws {
        try await withAskStore { store, fixture in
            let token = memoryToken()
            let words = "Jon leads \(token)"
            let id = try await store.save(words, from: .typed(typed(words)))
            let version = try await store.openVersion(id)
            let item: String
            switch kind {
            case "dictation":
                item = try await store.insertDictation(
                    rawText: "Docks", cleanedText: nil, bundleID: nil, createdAt: askEpoch)
            case "note": item = try await store.createNote(title: "Docks", body: "Docks", at: askEpoch)
            case "meeting": item = try await store.call("Docks")
            default: item = try await askChat(store, text: "Docks", drafts: []).id
            }
            let answer = AskVersion(
                turnID: UUID().uuidString, ordinal: 1, text: "Who runs it?", sentAt: askEpoch, lookIn: askScope())
            try await store.createConversation(firstVersion: answer, attachments: [], at: askEpoch)
            let reply = try await store.beginReply(versionID: answer.id, at: askEpoch)
            try await store.registerAskMeetingInputs(
                replyID: reply, sources: [], previousReplies: [], memories: reads ? [version] : [])
            try await store.finishReply(
                id: reply, state: .done, text: "It is them.", modelID: nil, durationMs: 1,
                sources: [
                    AskSourceRecord(number: 1, kind: kind, itemID: item, excerpt: "So \(words).", title: "Plan"),
                    AskSourceRecord(number: 2, kind: kind, itemID: item, excerpt: "Docks", title: words),
                    AskSourceRecord(number: 3, kind: kind, itemID: item, excerpt: "The docks", title: "Docks"),
                ], at: askEpoch)
            #expect(try await !remains(of: token, store, fixture).isEmpty)
            try await store.forget(id)
            #expect(try await remains(of: token, store, fixture) == [])
            let cards = try await store.withDatabase { db in
                try String.fetchAll(
                    db,
                    sql: """
                        SELECT coalesce(excerpt, 'none') || excerpt_removed FROM ask_source WHERE reply_id = ?
                        ORDER BY number
                        """, arguments: [reply])
            }
            // A card of a chat takes the chat's title of now, so it keeps its other words.
            #expect(cards == ["none1", kind == "chat" ? "Docks0" : "none1", "The docks0"])
        }
    }

    /// The same words in another writing, and a running answer is compared in the same way.
    @Test(arguments: [
        (
            "Jon\u{306F}\u{6771}\u{4EAC} office\u{3092}\u{62C5}\u{5F53}",
            "\u{4E86}\u{89E3}\u{FF1A}Jon\u{306F}\u{6771}\u{4EAC}office\u{3092}\u{62C5}\u{5F53}\u{3057}\u{307E}\u{3059}",
            true
        ),
        (
            "\u{77ED}\u{304F} \u{7B54}\u{3048}\u{3066}",
            "\u{77ED}\u{304F}\u{7B54}\u{3048}\u{3066}\u{304F}\u{3060}\u{3055}\u{3044}", true
        ),
        (
            "\u{D55C}\u{AD6D}\u{C5B4}\u{B85C} \u{B2F5}\u{D574} \u{C8FC}\u{C138}\u{C694}",
            "\u{D55C}\u{AD6D}\u{C5B4}\u{B85C} \u{B2F5}\u{D574} \u{C8FC}\u{C138}\u{C694}\u{B77C}\u{ACE0}", true
        ),
        ("Stra\u{DF}e 12 is home", "STRASSE 12 is home", true), ("Strasse 12 is home", "Stra\u{DF}e 12 is home", true),
        ("Jon's caf\u{E9} is open", "Jon\u{2019}s cafe is open", true),
        ("Jon leads Harbor", "Jon **leads**\n_Harbor_", true),
        ("Jon leads Harbor-7", "jon leads harbor 7", true),
        ("Jon leads Harbor", "Jon leads \u{FF28}arbor\u{3067}\u{3059}", true),
        ("Jon leads Harbor", "Jon leads Harbors", false), ("Jon leads Harbor", "Jon now leads Harbor", false),
    ]) func anAnswerElsewhereThatRepeatsIt(words: String, text: String, isSame: Bool) async throws {
        try await withAskStore { store, _ in
            let id = try await store.save(words, from: .typed(typed(words)))
            let done = try await store.answer(text)
            let version = AskVersion(
                turnID: UUID().uuidString, ordinal: 1, text: "Why?", sentAt: askEpoch, lookIn: askScope())
            try await store.createConversation(firstVersion: version, attachments: [], at: askEpoch)
            let running = try await store.beginReply(versionID: version.id, at: askEpoch)
            try await store.updateReplyText(id: running, text: text)
            #expect(try await store.memoryForgetQuestion(id: id).answers == (isSame ? 2 : 0))
            try await store.forget(id)
            for reply in [done.replyID, running] {
                #expect(try await store.replyText(reply) == (isSame ? "" : text))
            }
        }
    }

    private func index(_ store: LocalStore) async throws {
        for _ in 0..<16 {
            if try await store.advanceRetrievalBackfill(mayProceed: { true }) == .idle { return }
        }
        Issue.record("the index did not finish")
    }
}
