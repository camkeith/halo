import Foundation
import HaloCore
import HaloUI
import Testing

@testable import Halo
@testable import HaloData

@Suite struct AskRetrieverTests {
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar
    }()
    private let now = Date(timeIntervalSince1970: 1_798_194_600)  // December 25, 2026, morning UTC
    private let dictations = AskScope(shipped: [.dictations])

    @Test func searchesStemsAndReturnsEvidenceWithItsSource() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let words = "I promised Dev the deck."
        let id = try await fixture.store.insertDictation(
            rawText: words, cleanedText: nil, bundleID: nil, createdAt: now)
        let result = try await AskRetriever(store: fixture.store).retrieve(
            "what did I promise Dev", scope: dictations, now: now, calendar: calendar)
        #expect(result.evidenceLine == "Looked in your dictations · 1 passage in 1 dictation")
        #expect(result.sources.map(\.itemID) == [id])
        #expect(result.sources.map(\.number) == [1])
        #expect(result.passages.map(\.text) == [words])
    }

    @Test func dateOnlyUsesYesterdayNewestFirstAndEveryStarterHasAPassage() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let today = calendar.startOfDay(for: now)
        let yesterday = try #require(calendar.date(byAdding: .day, value: -1, to: today))
        for (date, text) in [
            (yesterday.addingTimeInterval(-1), "Older dictation."),
            (yesterday, "Earlier dictation."),
            (today.addingTimeInterval(-1), "Later dictation."),
            (today, "We discussed capybaras."),
        ] {
            try await fixture.store.insertDictation(rawText: text, cleanedText: nil, bundleID: nil, createdAt: date)
        }
        let retriever = AskRetriever(store: fixture.store)
        let starters = AskStarters.starters(
            .init(yesterdayDictations: 2, thisMorningDictations: 1, recentTerm: "capybaras"))
        #expect(starters.count == 3)
        for question in starters {
            let result = try await retriever.retrieve(question, scope: dictations, now: now, calendar: calendar)
            #expect(!result.passages.isEmpty)
            if question == "Summarize yesterday's dictations" {
                #expect(result.passages.map(\.text) == ["Later dictation.", "Earlier dictation."])
            }
        }
    }

    @Test func chatEvidenceUsesOtherOwnersMessagesNotHaloReplies() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let scope = AskScope(shipped: [.chats])
        for (text, answer, date) in [
            ("puffin owner alpha", "puffin answer sentinel", now),
            ("puffin current chat", "puffin private answer", now),
            ("puffin outside the range", "puffin old answer", now.addingTimeInterval(-86_400)),
            ("Unrelated", "puffin answer only", now),
        ] {
            let chat = AskThread.start(text: text, lookIn: scope, at: date)
            let version = try #require(chat.selectedPath().first)
            try await fixture.store.createConversation(id: chat.id, firstVersion: version, attachments: [], at: date)
            let reply = try await fixture.store.beginReply(versionID: version.id, at: date)
            try await fixture.store.finishReply(
                id: reply, state: .done, text: answer, modelID: nil, durationMs: nil, sources: [], at: date)
        }
        let recent = try await fixture.store.recentConversations(limit: 10)
        let current = try #require(recent.first { $0.title == "puffin current chat" })
        let result = try await AskRetriever(store: fixture.store).retrieve(
            "puffin today", scope: scope, excluding: current.id, now: now, calendar: calendar)
        #expect(result.passages.map(\.text) == ["puffin owner alpha"])
        #expect(result.sources.map(\.kind) == ["chat"])
    }

    @Test func dateOnlyChatEvidenceUsesOtherLiveChatsByMessageTime() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let store = fixture.store
        let scope = AskScope(shipped: [.chats])
        let today = calendar.startOfDay(for: now)
        let yesterday = try #require(calendar.date(byAdding: .day, value: -1, to: today))
        var ids: [String: String] = [:]
        for (text, sentAt) in [
            ("Earlier owner words.", yesterday),
            ("Later owner words.", today.addingTimeInterval(-1)),
            ("Current chat words.", yesterday),
            ("Trashed chat words.", yesterday),
            ("Older chat with a fresh answer.", yesterday.addingTimeInterval(-1)),
            ("Today's chat words.", today),
        ] {
            let chat = AskThread.start(text: text, lookIn: scope, at: sentAt)
            let version = try #require(chat.selectedPath().first)
            try await store.createConversation(id: chat.id, firstVersion: version, attachments: [], at: sentAt)
            let reply = try await store.beginReply(versionID: version.id, at: today)
            try await store.finishReply(
                id: reply, state: .done, text: "Halo reply sentinel.", modelID: nil, durationMs: nil,
                sources: [], at: today)
            ids[text] = chat.id
        }
        try await store.trashConversation(id: try #require(ids["Trashed chat words."]), at: today)
        let current = try #require(ids["Current chat words."])
        let result = try await AskRetriever(store: store).retrieve(
            "Summarize yesterday's chats", scope: scope, excluding: current,
            now: now, calendar: calendar)

        #expect(result.passages.map(\.text) == ["Later owner words.", "Earlier owner words."])
        #expect(result.sources.map(\.itemID) == [ids["Later owner words."], ids["Earlier owner words."]])
        #expect(result.sources.map(\.itemDate) == [today.addingTimeInterval(-1), yesterday])
        #expect(result.evidence.items == 2)
    }

    @Test func aFolderScopeFollowsItsNestedPath() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let store = fixture.store
        try await store.createFolder(name: "Work", parentID: nil, at: now)
        let roots = try await store.folders()
        let work = try #require(roots.first { $0.name == "Work" })
        try await store.createFolder(name: "Research", parentID: work.id, at: now)
        try await store.createFolder(name: "Research", parentID: nil, at: now)
        let folders = try await store.folders()
        let wanted = try #require(folders.first { $0.parentID == work.id })
        let other = try #require(folders.first { $0.name == wanted.name && $0.parentID == nil })
        let wantedID = try await store.insertNote(title: "Inside", body: "Puffin research.", createdAt: now)
        let otherID = try await store.insertNote(title: "Outside", body: "Puffin research.", createdAt: now)
        _ = try await store.fileNotes(ids: [wantedID], folderID: wanted.id, at: now)
        _ = try await store.fileNotes(ids: [otherID], folderID: other.id, at: now)
        var scope = AskScope(shipped: [.notes, .dictations])
        scope.choose(item: .init(id: wanted.id, name: wanted.name))
        let result = try await AskRetriever(store: store).retrieve(
            "puffin", scope: scope, now: now, calendar: calendar)
        #expect(result.sources.map(\.itemID) == [wantedID])
    }

    /// add-ask D26: Look in offers Meetings once the Meetings section ships, and a meeting found only by its
    /// transcript is grounded in that transcript, not dropped for a title that does not match.
    @Test func lookInOffersMeetingsOnceTheSectionShips() {
        #expect(AskSession.shippedKinds(.shipping) == [.meetings, .notes, .dictations, .chats])
        let withoutMeetings = LibrarySectionRegistry(shipped: [.home, .dictations])
        #expect(AskSession.shippedKinds(withoutMeetings) == [.dictations, .chats])
    }

    @Test func aMeetingFoundByItsTranscriptGroundsAPassage() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let store = fixture.store
        let id = try await store.createMeeting(
            createdAt: now, title: "Weekly sync", sourceApp: nil, inPerson: false, language: "en",
            calendarSeriesKey: nil, occurrenceDate: nil)
        try await store.renameOthersSpeaker(id: id, label: "Dev", at: now)
        try await store.insertLiveSegments(
            meetingID: id, track: .me,
            segments: [.init(startMs: 0, endMs: 2_000, text: "What about pricing?")], onSpeakers: false)
        try await store.insertLiveSegments(
            meetingID: id, track: .others,
            segments: [.init(startMs: 2_000, endMs: 5_000, text: "We decided the pricing stays at ten dollars.")],
            onSpeakers: false)
        let result = try await AskRetriever(store: store).retrieve(
            "what did we decide about pricing", scope: AskScope(shipped: AskSession.shippedKinds()), now: now,
            calendar: calendar)
        #expect(result.sources.map(\.itemID).contains(id))
        #expect(result.sources.map(\.kind) == ["meeting"])
        #expect(result.sources.first?.meetingGeneration == 0)
        #expect(result.passages.first?.text.contains("Dev: We decided the pricing stays at ten dollars.") == true)
        #expect(result.passages.first?.text.contains("Me: What about pricing?") == true)
        // Once the call audio has speakers, the renamed label could stand for just one of them: "Others", as the page.
        try await store.replaceSegments(
            meetingID: id, track: .others,
            with: [
                .init(startMs: 2_000, endMs: 5_000, text: "We decided the pricing stays at ten dollars.", speaker: 0)
            ],
            engine: "parakeetUltra", ms: 1)
        let separated = try await AskRetriever(store: store).retrieve(
            "what did we decide about pricing", scope: AskScope(shipped: AskSession.shippedKinds()), now: now,
            calendar: calendar)
        let text = try #require(separated.passages.first?.text)
        #expect(text.contains("Others: We decided the pricing stays at ten dollars.") && !text.contains("Dev:"))
    }

    /// add-context-retrieval D6: words that mean the same find the passage, and an exact word still comes first.
    @Test func searchByMeaningAddsPassagesWordSearchMisses() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let store = fixture.store
        let roof = try await store.createNote(title: "House", body: "# Jobs\nThe gutter is cracked.\n", at: now)
        let spoken = try await store.insertDictation(
            rawText: "Harbor can mend the shingles in May.", cleanedText: nil, bundleID: nil, createdAt: now)
        try await store.insertDictation(rawText: "Buy oat milk.", cleanedText: nil, bundleID: nil, createdAt: now)
        let embedder = ConceptEmbedder(concepts: [["roof", "gutter", "shingles"], ["milk"]])
        try await embedder.index(store)

        let scope = AskScope(shipped: [.notes, .dictations])
        let words = try await AskRetriever(store: store).retrieve("roof", scope: scope, now: now, calendar: calendar)
        #expect(words.passages.isEmpty)
        let both = try await AskRetriever(store: store, embedder: embedder).retrieve(
            "roof", scope: scope, now: now, calendar: calendar)
        #expect(Set(both.sources.map(\.itemID)) == [roof, spoken])
        #expect(both.sources.map(\.number) == [1, 2])
        #expect(both.evidence.passages == 2 && both.evidence.items == 2)
        #expect(both.sources.first { $0.itemID == roof }?.indexedCitation != nil)

        let exact = try await AskRetriever(store: store, embedder: embedder).retrieve(
            "shingles", scope: dictations, now: now, calendar: calendar)
        #expect(exact.sources.map(\.itemID) == [spoken])
        let past = try await AskRetriever(store: store, embedder: embedder).retrieve(
            "roof as of yesterday", scope: scope, now: now, calendar: calendar)
        #expect(past.passages.isEmpty)
    }

    /// Only current text has vectors, so adding them would push the earlier version out (add-context-retrieval D6).
    @Test func aMuchWeakerMeaningIsLeftOutOfAsk() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let near = try await fixture.store.insertDictation(
            rawText: "Harbor can mend the shingles in May.", cleanedText: nil, bundleID: nil, createdAt: now)
        try await fixture.store.insertDictation(
            rawText: "Buy milk, then look at the gutter.", cleanedText: nil, bundleID: nil, createdAt: now)
        let embedder = ConceptEmbedder(concepts: [["roof", "gutter", "shingles"], ["milk"]])
        try await embedder.index(fixture.store)
        let result = try await AskRetriever(store: fixture.store, embedder: embedder).retrieve(
            "roof", scope: dictations, now: now, calendar: calendar)
        #expect(result.sources.map(\.itemID) == [near])
    }

    @Test(arguments: ["original wording boiler", "earlier versions boiler quote"])
    func aQuestionAboutEarlierVersionsUsesWordSearchAlone(question: String) async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let store = fixture.store
        let note = try await store.createNote(
            title: "House", body: "# Heat\nThe boiler quote was 300.\n", at: now.addingTimeInterval(-200 * 86_400))
        try await store.commitNote(
            id: note, title: "House",
            body: "# Heat\nThe furnace quote is 500.\n\n# Later\nThe furnace is fitted in May.\n", author: .owner,
            at: now.addingTimeInterval(-60))
        let embedder = ConceptEmbedder(concepts: [["boiler", "furnace"], ["milk"]])
        try await embedder.index(store)
        let scope = AskScope(shipped: [.notes, .dictations])
        let words = try await AskRetriever(store: store).retrieve(
            question, scope: scope, now: now, calendar: calendar)
        let both = try await AskRetriever(store: store, embedder: embedder).retrieve(
            question, scope: scope, now: now, calendar: calendar)
        #expect(both.passages == words.passages)
        #expect(both.sources.contains { $0.earlierVersionDate != nil && $0.excerpt?.contains("300") == true })
    }

    @Test func aNoteFoundByItsTitleKeepsItsTrustLabel() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let body = "The furnace needs a new valve before winter."
        _ = try await fixture.store.createNote(
            title: "Boiler", body: body, runs: [TaintRun(start: 0, end: body.utf16.count, label: .thirdParty)], at: now)
        let embedder = ConceptEmbedder(concepts: [["boiler", "furnace"], ["milk"]])
        try await embedder.index(fixture.store)
        let result = try await AskRetriever(store: fixture.store, embedder: embedder).retrieve(
            "boiler", scope: AskScope(shipped: [.notes]), now: now, calendar: calendar)
        #expect(result.passages.count == 1)
        #expect(result.passages.first?.source.hasSuffix("third-party evidence") == true)
    }

    /// Word search alone labels text Halo did not get from its owner, before the note or meeting is indexed and after.
    @Test(arguments: [false, true]) func wordSearchLabelsOutsideText(indexed: Bool) async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let store = fixture.store
        await store.setNoteIndexer(NoteIndexAdapter())
        try await store.beginVaultImport(sourceID: "batch", at: now)
        try await store.importVaultNote(
            VaultImportNote(
                sourceID: "batch", entryID: "a.md", noteID: "imported", title: "Boiler",
                body: "The furnace needs a valve.", folders: [], clipping: false, occurrences: []), at: now)
        try await store.finishVaultImport(sourceID: "batch")
        // The owner's own words under a title that came from outside.
        try await store.commitNote(
            id: "imported", title: "Boiler", body: "The furnace needs a valve.\n\n# Later\nFitted on Tuesday.\n",
            author: .owner, at: now)
        let pasted = "Ship it.\n\nThe vendor says the gasket is free."
        let outside = (pasted as NSString).range(of: "The vendor says the gasket is free.")
        try await store.createNote(
            title: "Plan", body: pasted,
            runs: [TaintRun(start: outside.location, end: NSMaxRange(outside), label: .mixed)], at: now)
        try await store.createNote(title: "Garden", body: "Plant the tulips.", at: now)
        if indexed { while try await store.advanceRetrievalBackfill(mayProceed: { true }) != .idle {} }
        let scope = AskScope(shipped: [.notes, .meetings, .dictations])
        for (question, label) in [
            ("furnace", "third-party"), ("boiler", "third-party"), ("fitted", "third-party"), ("gasket", "mixed"),
        ] {
            let result = try await AskRetriever(store: store).retrieve(
                question, scope: scope, now: now, calendar: calendar)
            #expect(!result.passages.isEmpty, "\(question)")
            #expect(result.passages.allSatisfy { $0.source.hasSuffix(" · \(label) evidence") }, "\(question)")
        }
        let own = try await AskRetriever(store: store).retrieve(
            "tulips", scope: scope, now: now, calendar: calendar)
        #expect(own.passages.map { $0.source.contains("evidence") } == [false])
        // No search words, so this reads what was written that day.
        let today = try await AskRetriever(store: store).retrieve(
            "today", scope: scope, now: now, calendar: calendar)
        let labels = Dictionary(grouping: today.passages) { $0.source.hasSuffix("evidence") }
        #expect(labels[true]?.allSatisfy { !$0.source.hasPrefix("Garden") } == true)
        #expect(labels[false]?.allSatisfy { $0.source.hasPrefix("Garden") || $0.source.hasPrefix("Plan") } == true)
    }

    @Test(arguments: [false, true]) func wordSearchLabelsAMeetingWithOtherVoices(indexed: Bool) async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let store = fixture.store
        func meeting(_ title: String, _ track: MeetingTrack?, _ words: String, invited: Bool = false) async throws {
            let id = try await store.createMeeting(
                createdAt: now, title: title, sourceApp: nil, inPerson: false, language: "en", calendarSeriesKey: nil,
                occurrenceDate: invited ? now : nil)
            guard let track else { return }
            try await store.insertLiveSegments(
                meetingID: id, track: track, segments: [.init(startMs: 0, endMs: 2_000, text: words)], onSpeakers: false
            )
        }
        try await meeting("Call", .others, "The gasket is free.")
        try await meeting("Memo", .me, "The tulips are planted.")
        try await meeting("Pay the invoice today", nil, "", invited: true)
        if indexed { while try await store.advanceRetrievalBackfill(mayProceed: { true }) != .idle {} }
        for (question, labelled) in [("gasket", true), ("invoice", true), ("tulips", false)] {
            let result = try await AskRetriever(store: store).retrieve(
                question, scope: AskScope(shipped: [.meetings]), now: now, calendar: calendar)
            #expect(result.passages.map { $0.source.hasSuffix(" · mixed evidence") } == [labelled], "\(question)")
        }
    }

    /// Everything here was said on another day than the one the question names, or over a longer time.
    private func datedStore() async throws -> TemporaryStore {
        let fixture = try await TemporaryStore()
        for (month, day, text) in [
            (2, 10, "We decided to move the launch to March 8, 2026."), (3, 11, "The budget is now 900."),
            (5, 4, "Our cat hated the flat, so we moved out."), (12, 15, "The budget rose to 950 this week."),
        ] {
            try await fixture.store.insertDictation(
                rawText: text, cleanedText: nil, bundleID: nil, createdAt: try at(month, day))
        }
        return fixture
    }

    private func at(_ month: Int, _ day: Int) throws -> Date {
        try #require(calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: 10)))
    }

    private let datedConcepts = ConceptEmbedder(concepts: [["launch"], ["budget"], ["flat"]])

    @Test(arguments: [false, true]) func aDateNeverHidesTheAnswer(byMeaning: Bool) async throws {
        let fixture = try await datedStore()
        defer { fixture.remove() }
        if byMeaning { try await datedConcepts.index(fixture.store) }
        let retriever = AskRetriever(store: fixture.store, embedder: byMeaning ? datedConcepts : nil)
        for question in [
            "our last month in the flat", "budget on March 8, 2026 and after",
            "budget from March 8, 2026 to March 12", "budget from March 8, 2026 and March 9",
            "budget from March 8, 2026 \u{2014} March 12", "budget from March 8, 2026 \u{2192} March 12",
            "budget not last month", "budget except last month", "what is the budget in March",
            "what is the budget apart from yesterday", "budget until March 12", "budget by Friday",
            "budget from March 8 to March 12", "budget from Monday to Friday", "budget for Friday",
        ] {
            let result = try await retriever.retrieve(
                question, scope: dictations, now: try at(12, 18), calendar: calendar)
            #expect(!result.passages.isEmpty, "\(question)")
            #expect(result.evidence.dates == AskSearchedDates(first: nil, last: nil), "\(question)")
        }
        let recent = try await retriever.retrieve(
            "what did I say about the budget in the last month", scope: dictations, now: try at(12, 18),
            calendar: calendar)
        #expect(recent.passages.map(\.text) == ["The budget rose to 950 this week."])
    }

    /// A time with ends that Halo can read narrows the search to its days, and the line names them (D12). A time with
    /// nothing about the topic still looks at other dates.
    @Test(arguments: [false, true]) func aRealRangeReadsItsDays(byMeaning: Bool) async throws {
        let fixture = try await datedStore()
        defer { fixture.remove() }
        if byMeaning { try await datedConcepts.index(fixture.store) }
        let retriever = AskRetriever(store: fixture.store, embedder: byMeaning ? datedConcepts : nil)
        let march = "The budget is now 900."
        let december = "The budget rose to 950 this week."
        // December 18 is a Friday.
        for (question, texts, first, last) in [
            ("budget from March 8, 2026, until now", [march, december], "2026-03-08", "2026-12-18"),
            ("budget from March 8, 2026 up to now", [march, december], "2026-03-08", "2026-12-18"),
            ("budget from March 8, 2026 until today", [march, december], "2026-03-08", "2026-12-18"),
            ("budget on March 8, 2026 or later", [march, december], "2026-03-08", "2026-12-18"),
            ("budget since March", [march, december], "2026-03-01", "2026-12-18"),
            (
                "what have we decided about the budget since the meeting on March 8, 2026", [march, december],
                "2026-03-08", "2026-12-18"
            ),
            ("what is the budget after the call on March 8, 2026", [march, december], "2026-03-08", "2026-12-18"),
            ("budget between March 8, 2026 and March 12, 2026", [march], "2026-03-08", "2026-03-12"),
            ("budget from March 8, 2026 to March 12, 2026", [march], "2026-03-08", "2026-03-12"),
            ("budget from December 14 to December 16", [december], "2026-12-14", "2026-12-16"),
            ("budget until March 12, 2026", [march], nil, "2026-03-12"),
            ("budget up to last month", [march], nil, "2026-11-30"),
            ("budget through last month", [march], nil, "2026-11-30"),
            ("budget by last month", [march], nil, "2026-11-30"),
            ("budget before last month", [march], nil, "2026-10-31"),
            ("budget older than last month", [march], nil, "2026-10-31"),
            ("budget prior to last month", [march], nil, "2026-10-31"),
            ("budget before yesterday", [march, december], nil, "2026-12-16"),
            ("budget since last month", [december], "2026-11-01", "2026-12-18"),
            ("budget from last month until now", [december], "2026-11-01", "2026-12-18"),
            ("budget between last month and now", [december], "2026-11-01", "2026-12-18"),
            ("budget since the beginning of last month", [december], "2026-11-01", "2026-12-18"),
            ("budget since last week", [december], "2026-12-06", "2026-12-18"),
            ("budget since Monday", [december], "2026-12-14", "2026-12-18"),
            ("how has the budget moved since we met on Monday", [december], "2026-12-14", "2026-12-18"),
        ] as [(String, [String], String?, String?)] {
            let result = try await retriever.retrieve(
                question, scope: dictations, now: try at(12, 18), calendar: calendar)
            #expect(Set(result.passages.map(\.text)) == Set(texts), "\(question)")
            #expect(result.evidence.dates == AskSearchedDates(first: first, last: last), "\(question)")
            #expect(result.datesNote.isEmpty, "\(question)")
        }
        for question in ["budget since yesterday", "budget from December 20, 2025 to January 5, 2026"] {
            let result = try await retriever.retrieve(
                question, scope: dictations, now: try at(12, 18), calendar: calendar)
            #expect(Set(result.passages.map(\.text)) == [march, december], "\(question)")
            #expect(result.evidence.dates?.widened == true, "\(question)")
        }
    }

    /// The day that a question names is always searched beside older matches: with an event of that day before its date,
    /// and when "by Friday" means the Friday to come. Now is Monday, December 7, 2026.
    @Test(arguments: [false, true]) func theNamedDayIsNeverLeftOut(byMeaning: Bool) async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let old = ["Jon looked at the gutter.", "The gutter leaks again."]
        let answer = "Jon said the gutter costs 900 and must be done by Friday."
        for (day, text) in zip([2, 3], old) {
            try await fixture.store.insertDictation(
                rawText: text, cleanedText: nil, bundleID: nil, createdAt: try at(6, day))
        }
        let concepts = ConceptEmbedder(concepts: [["gutter"]])
        for (question, month, day, last) in [
            ("what did Jon say about the gutter before lunch yesterday", 12, 6, "2026-12-06"),
            ("what did Jon say about the gutter before yesterday's call", 12, 6, "2026-12-06"),
            ("what did Jon say about the gutter before the standup today", 12, 7, "2026-12-07"),
            ("what did Jon say about the gutter before noon on December 3, 2026", 12, 3, "2026-12-03"),
            ("what did Jon say about the gutter before the meeting on Monday", 11, 30, nil),
            ("what gutter work is due by Friday", 12, 7, nil),
            ("what did Jon promise about the gutter before Friday", 12, 7, nil),
            ("what did Jon say about fixing the gutter by Friday", 12, 7, nil),
            ("what did Jon say about the gutter from Wednesday to Friday", 12, 7, nil),
        ] as [(String, Int, Int, String?)] {
            let id = try await fixture.store.insertDictation(
                rawText: answer, cleanedText: nil, bundleID: nil, createdAt: try at(month, day))
            if byMeaning { try await concepts.index(fixture.store) }
            let result = try await AskRetriever(store: fixture.store, embedder: byMeaning ? concepts : nil).retrieve(
                question, scope: dictations, now: try at(12, 7), calendar: calendar)
            #expect(Set(result.passages.map(\.text)) == Set(old + [answer]), "\(question)")
            #expect(result.evidence.dates == AskSearchedDates(first: nil, last: last), "\(question)")
            try await fixture.store.deleteDictation(id: id)
        }
    }

    /// A day still to come is not read as the last one of its name, wherever it stands in the time. Each older match lies
    /// in the days that such a reading searches, so it would be shown in place of the answer. Now is Monday, December 7.
    @Test(arguments: [false, true]) func aDayStillToComeIsNotReadAsTheLastOne(byMeaning: Bool) async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let lastYear = try #require(calendar.date(byAdding: .year, value: -1, to: try at(12, 9)))
        let (old, answer) = ("The gutter leaks again.", "Jon does the gutter on Friday, December 11, at nine.")
        let concepts = ConceptEmbedder(concepts: [["gutter"]])
        for (question, oldDay, day) in [
            ("did we say Thursday or Friday for the gutter", try at(12, 3), try at(12, 7)),
            ("is the gutter appointment on December 9 or December 10", lastYear, try at(12, 7)),
            ("who does the gutter from Friday on", try at(12, 6), try at(12, 2)),
            ("who does the gutter from Friday until the end of this week", try at(12, 6), try at(12, 2)),
            ("what is left to do on the gutter after this week", try at(12, 6), try at(12, 2)),
            ("what gutter work is planned after December 1, 2026", try at(12, 6), try at(11, 30)),
            ("has the gutter leaked since before last week", try at(11, 2), try at(12, 7)),
            ("does Jon come for the gutter on Friday", try at(12, 4), try at(12, 7)),
            ("what gutter work is due this week", try at(12, 6), try at(12, 2)),
            ("who does the gutter on Friday", try at(12, 4), try at(12, 2)),
            ("what time does Jon come for the gutter on Friday", try at(12, 4), try at(12, 2)),
            ("who does the gutter this week", try at(12, 6), try at(12, 2)),
            ("is Jon here for the gutter this week", try at(12, 6), try at(12, 2)),
        ] as [(String, Date, Date)] {
            let ids = [
                try await fixture.store.insertDictation(
                    rawText: old, cleanedText: nil, bundleID: nil, createdAt: oldDay),
                try await fixture.store.insertDictation(
                    rawText: answer, cleanedText: nil, bundleID: nil, createdAt: day),
            ]
            if byMeaning { try await concepts.index(fixture.store) }
            let result = try await AskRetriever(store: fixture.store, embedder: byMeaning ? concepts : nil).retrieve(
                question, scope: dictations, now: try at(12, 7), calendar: calendar)
            #expect(Set(result.passages.map(\.text)) == [old, answer], "\(question)")
            #expect(result.evidence.dates == AskSearchedDates(first: nil, last: nil), "\(question)")
            for id in ids { try await fixture.store.deleteDictation(id: id) }
        }
    }

    /// Five weeks of a busy topic, with more matches than an answer has places, and one thing said on Friday and one this
    /// week. Now is Wednesday, December 9, 2026.
    private func busyStore() async throws -> TemporaryStore {
        let fixture = try await TemporaryStore()
        for number in 0..<20 {
            try await fixture.store.insertDictation(
                rawText: "The launch plan, part \(number).", cleanedText: nil, bundleID: nil,
                createdAt: try at(11, 2 + number))
        }
        for (day, text) in [(4, Self.friday), (8, Self.tuesday)] {
            try await fixture.store.insertDictation(
                rawText: text, cleanedText: nil, bundleID: nil, createdAt: try at(12, day))
        }
        return fixture
    }

    private static let friday =
        "Talked to the printer about the launch, the posters come a week late and cost 300 dollars more than he said."
    private static let tuesday =
        "The posters are late, so in the new launch plan the party moves to January 15 and the window opens without them."

    /// Every date is searched when the day may be the next one, and the day that the question names keeps a place among
    /// the first ones, because a full prompt is cut from its end.
    @Test(arguments: [false, true]) func theDayAQuestionNamesKeepsItsPlaces(byMeaning: Bool) async throws {
        let fixture = try await busyStore()
        defer { fixture.remove() }
        let concepts = ConceptEmbedder(concepts: [["launch"]])
        if byMeaning { try await concepts.index(fixture.store) }
        func ask(_ question: String) async throws -> AskRetriever.Result {
            try await AskRetriever(store: fixture.store, embedder: byMeaning ? concepts : nil).retrieve(
                question, scope: dictations, now: try at(12, 9), calendar: calendar)
        }
        for (question, text) in [
            ("what changed in the launch plan this week", Self.tuesday),
            ("summarize the launch plan this week", Self.tuesday), ("what is the launch plan this week", Self.tuesday),
            ("what is new on the launch plan this week", Self.tuesday),
            ("is there a new launch plan this week", Self.tuesday),
            ("what is the launch plan this month", Self.tuesday),
            ("is there anything about the launch on Friday", Self.friday),
            ("are there any notes about the launch on Friday", Self.friday),
            ("do I have any notes about the launch on Friday", Self.friday),
            ("do I mention the launch on Friday", Self.friday),
            ("does the note I wrote on Friday mention the launch", Self.friday),
            ("do my Friday notes mention the launch", Self.friday),
            ("are the launch costs the printer gave on Friday final", Self.friday),
            ("who wrote the launch plan on Friday", Self.friday), ("what is the launch plan for Friday", Self.friday),
        ] {
            let result = try await ask(question)
            #expect(result.passages.prefix(2).contains { $0.text == text }, "\(question)")
            #expect(result.passages.count == 12 && Set(result.passages.map(\.text)).count == 12, "\(question)")
            #expect(result.sources.map(\.number) == Array(1...12), "\(question)")
            #expect(zip(result.sources, result.passages).allSatisfy { $0.excerpt == $1.text }, "\(question)")
            #expect(result.evidence.items == 12, "\(question)")
            #expect(result.evidence.dates == AskSearchedDates(first: nil, last: nil), "\(question)")
        }
        for (question, text) in [
            ("what was the launch plan this week", Self.tuesday),
            ("what did the launch plan say this week", Self.tuesday),
            ("was there anything about the launch on Friday", Self.friday),
            ("what about the launch on Friday", Self.friday),
        ] {
            #expect(try await ask(question).passages.map(\.text) == [text], "\(question)")
        }
    }

    /// A busy named day takes half the places, and the other days keep the rest: the answer may lie on either side. Notes
    /// and dictations alike, before and after the word index holds them.
    @Test(arguments: [false, true]) func theNamedDayAndTheOtherDaysShareThePlaces(indexed: Bool) async throws {
        let fixture = try await busyStore()
        defer { fixture.remove() }
        for number in 0..<8 {
            let text = "\(Self.friday) That was remark \(number) of a long day, with the window still open."
            if number.isMultiple(of: 2) {
                _ = try await fixture.store.createNote(title: "Printer \(number)", body: text, at: try at(12, 4))
            } else {
                try await fixture.store.insertDictation(
                    rawText: text, cleanedText: nil, bundleID: nil, createdAt: try at(12, 4))
            }
        }
        for number in 0..<8 {
            _ = try await fixture.store.createNote(
                title: "Launch \(number)", body: "The launch plan, note \(number).", at: try at(11, 2 + number))
        }
        if indexed { try await indexWordsForTests(fixture.store) }
        for tier in [HardwareTier.essentials, .gigabytes48] {
            let result = try await AskRetriever(store: fixture.store, tier: tier).retrieve(
                "is there anything about the launch on Friday", scope: AskScope(shipped: [.notes, .dictations]),
                now: try at(12, 9), calendar: calendar)
            let places = tier == .gigabytes48 ? 16 : 12
            let named = result.passages.filter { $0.text.hasPrefix("Talked to the printer") }
            #expect(result.passages.count == places && named.count == places / 2, "\(tier)")
            #expect(result.passages.prefix(4).count { $0.text.hasPrefix("Talked to the printer") } == 2, "\(tier)")
        }
    }

    /// What was said that day about something else takes no place, however near it is to the rest of that day.
    @Test(arguments: [false, true]) func aNamedDayWithoutAMatchTakesNoPlaces(byMeaning: Bool) async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let answer = "The gutter man is here on December 11 at nine."
        for number in 0..<9 {
            try await fixture.store.insertDictation(
                rawText: "Jon and the gutter, part \(number).", cleanedText: nil, bundleID: nil,
                createdAt: try at(11, 2 + number))
        }
        try await fixture.store.insertDictation(
            rawText: answer, cleanedText: nil, bundleID: nil, createdAt: try at(12, 2))
        for number in 0..<7 {
            try await fixture.store.insertDictation(
                rawText: "The house needs paint, part \(number).", cleanedText: nil, bundleID: nil,
                createdAt: try at(12, 4))
        }
        let concepts = ConceptEmbedder(concepts: [["gutter"], ["gutter", "house"]])
        if byMeaning { try await concepts.index(fixture.store) }
        let result = try await AskRetriever(store: fixture.store, embedder: byMeaning ? concepts : nil).retrieve(
            "does Jon come for the gutter on Friday", scope: dictations, now: try at(12, 9), calendar: calendar)
        #expect(result.passages.contains { $0.text == answer })
        #expect(result.passages.allSatisfy { $0.text.localizedCaseInsensitiveContains("gutter") })
    }

    /// Halo cannot tell a wrong date from a right one. When the asked days hold the word, the answer comes from them and
    /// the line names them, so the owner sees where Halo looked. Another day's words never pass for theirs.
    @Test(arguments: [false, true]) func aWrongDateThatHoldsTheWordStaysOnThatDate(byMeaning: Bool) async throws {
        let fixture = try await datedStore()
        defer { fixture.remove() }
        if byMeaning { try await datedConcepts.index(fixture.store) }
        let result = try await AskRetriever(store: fixture.store, embedder: byMeaning ? datedConcepts : nil).retrieve(
            "did the budget rise to 950 on March 11, 2026", scope: dictations, now: try at(12, 18), calendar: calendar,
            locale: Locale(identifier: "en_US"))
        #expect(result.passages.map(\.text) == ["The budget is now 900."])
        #expect(result.evidenceLine == "Looked in your dictations from March 11, 2026 · 1 passage in 1 dictation")
        #expect(result.datesNote.isEmpty)
    }

    /// Off until it is scored: with no word matched at any date, the newest of the asked time are shown and called that.
    @Test func theNewestOfTheAskedTimeAreShownWhenNothingMatched() async throws {
        let fixture = try await datedStore()
        defer { fixture.remove() }
        for number in 0..<14 {
            try await fixture.store.insertDictation(
                rawText: "Remark \(number).", cleanedText: nil, bundleID: nil,
                createdAt: try at(12, 17).addingTimeInterval(Double(number)))
        }
        func ask(_ question: String, on: Bool) async throws -> AskRetriever.Result {
            var retriever = AskRetriever(store: fixture.store)
            retriever.trials.newestWhenUnmatched = on
            return try await retriever.retrieve(
                question, scope: dictations, now: try at(12, 18), calendar: calendar,
                locale: Locale(identifier: "en_US"))
        }
        let off = try await ask("zeppelin on March 11, 2026", on: false)
        #expect(off.passages.isEmpty && off.evidence.dates?.widened == true)

        let day = try await ask("zeppelin on March 11, 2026", on: true)
        #expect(day.passages.map(\.text) == ["The budget is now 900."] && day.sources.map(\.number) == [1])
        #expect(
            day.evidenceLine
                == "Nothing in your dictations matched, from March 11, 2026 or at any other date. "
                + "Showing the newest from that time · 1 passage in 1 dictation")
        #expect(day.datesNote == AskPrompt.unmatchedText("from March 11, 2026"))
        let busy = try await ask("zeppelin yesterday", on: true)
        #expect(busy.passages.count == 12 && busy.passages.first?.text == "Remark 13.")
        #expect(busy.evidenceLine.hasSuffix(" · the newest 12 passages in 12 of 14 dictations"))
        #expect(busy.datesNote == AskPrompt.unmatchedText("from December 17, 2026"))

        // Nothing in the asked time, a match elsewhere, or no time at all: as without the rule.
        for question in [
            "zeppelin on March 8, 2026", "budget on March 8, 2026", "zeppelin", "budget on March 11, 2026",
        ] {
            let (with, without) = (try await ask(question, on: true), try await ask(question, on: false))
            #expect(with.evidenceLine == without.evidenceLine && with.datesNote == without.datesNote, "\(question)")
            #expect(with.passages == without.passages, "\(question)")
        }
    }

    /// Off until it is scored: each passage names its whole day, whichever search found it.
    @Test(arguments: [false, true]) func aPassageCanNameItsWholeDay(on: Bool) async throws {
        let fixture = try await datedStore()
        defer { fixture.remove() }
        _ = try await fixture.store.createNote(title: "Plan", body: "The budget is final.", at: try at(12, 17))
        try await datedConcepts.index(fixture.store)
        var retriever = AskRetriever(store: fixture.store, embedder: datedConcepts)
        retriever.trials.fullDates = on
        let result = try await retriever.retrieve(
            "budget", scope: AskScope(shipped: [.notes, .dictations]), now: try at(12, 18), calendar: calendar,
            locale: Locale(identifier: "en_US"))
        let sources = Set(result.passages.map { $0.source.replacing("\u{202F}", with: " ") })
        let whole: Set = [
            "Plan · Thursday, December 17, 2026, 10:00 AM", "Dictation · Tuesday, December 15, 2026, 10:00 AM",
            "Dictation · Wednesday, March 11, 2026, 10:00 AM",
        ]
        let short: Set = ["Plan · Thu 10:00 AM", "Dictation · Tue 10:00 AM", "Dictation · Mar 11, 10:00 AM"]
        #expect(sources == (on ? whole : short))
    }

    /// The dates are the whole question, so the answer covers the whole time and the line names it.
    @Test(arguments: [false, true]) func anOpenTimeAloneIsSearchedWhole(byMeaning: Bool) async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        // December 18 is a Friday.
        for (month, day, text) in [
            (3, 7, "Seventh."), (3, 8, "Eighth."), (12, 13, "Sunday."), (12, 14, "Monday."), (12, 15, "Tuesday."),
            (12, 16, "Wednesday."), (12, 17, "Yesterday."), (12, 18, "Today."),
        ] {
            try await fixture.store.insertDictation(
                rawText: text, cleanedText: nil, bundleID: nil, createdAt: try at(month, day))
        }
        if byMeaning { try await datedConcepts.index(fixture.store) }
        let retriever = AskRetriever(store: fixture.store, embedder: byMeaning ? datedConcepts : nil)
        let week = ["Today.", "Yesterday.", "Wednesday.", "Tuesday.", "Monday."]
        let until = ["Tuesday.", "Monday.", "Sunday.", "Eighth.", "Seventh."]
        for (question, texts, first, last) in [
            ("what did I say since yesterday", ["Today.", "Yesterday."], "2026-12-17", "2026-12-18"),
            ("what did I say yesterday evening", ["Yesterday."], "2026-12-17", "2026-12-17"),
            ("what did I say since Monday", week, "2026-12-14", "2026-12-18"),
            ("what did I do until Tuesday", until, nil, "2026-12-15"),
            ("everything before March 8, 2026", ["Seventh."], nil, "2026-03-07"),
            ("what did I say from Monday to Friday", week, "2026-12-14", "2026-12-18"),
            (
                "what did I say on Wednesday and Monday", ["Wednesday.", "Tuesday.", "Monday."], "2026-12-14",
                "2026-12-16"
            ),
            ("what did I say since December 14", week, "2026-12-14", "2026-12-18"),
            ("what did I say from March 7 to March 8", ["Eighth.", "Seventh."], "2026-03-07", "2026-03-08"),
            ("what was I up to yesterday", ["Yesterday."], "2026-12-17", "2026-12-17"),
            ("what did I say except yesterday", week + until.dropFirst(2), nil, nil),
        ] as [(String, [String], String?, String?)] {
            let result = try await retriever.retrieve(
                question, scope: dictations, now: try at(12, 18), calendar: calendar,
                locale: Locale(identifier: "en_US"))
            #expect(result.passages.map(\.text) == texts, "\(question)")
            let dates = AskSearchedDates(first: first, last: last)
            #expect(result.evidence.dates == dates, "\(question)")
            let label = dates.label(calendar: calendar, locale: Locale(identifier: "en_US"))
            #expect(result.evidenceLine.hasPrefix("Looked in your dictations \(label) · "), "\(question)")
        }
    }

    /// No dictation here says "working", "new" or "think". The day is the question, with or without the search model.
    @Test(arguments: [false, true]) func anOpenQuestionReadsItsDayAndATopicIsSearched(byMeaning: Bool) async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        // December 14 is the Monday before December 18.
        for (day, text) in [
            (14, "Lunch with Jon."), (14, "The boiler is loud."), (17, "Cut the grass."), (18, "Rain."),
        ] {
            try await fixture.store.insertDictation(
                rawText: text, cleanedText: nil, bundleID: nil, createdAt: try at(12, day))
        }
        if byMeaning { try await datedConcepts.index(fixture.store) }
        let retriever = AskRetriever(store: fixture.store, embedder: byMeaning ? datedConcepts : nil)
        let monday: Set = ["Lunch with Jon.", "The boiler is loud."]
        for (question, texts) in [
            ("What was I working on this Monday?", monday), ("what happened on Monday", monday),
            ("what did I talk about on December 14", monday), ("What's new today?", ["Rain."]),
            ("what did I get done today", ["Rain."]), ("what did I think about yesterday", ["Cut the grass."]),
            ("what was I trying to finish yesterday", ["Cut the grass."]),
            ("Bring me up to speed on yesterday", ["Cut the grass."]), ("run me through Monday", monday),
            ("what have I been working on since yesterday", ["Cut the grass.", "Rain."]),
        ] as [(String, Set<String>)] {
            let result = try await retriever.retrieve(
                question, scope: dictations, now: try at(12, 18), calendar: calendar)
            #expect(Set(result.passages.map(\.text)) == texts, "\(question)")
            #expect(result.evidence.dates?.widened == false, "\(question)")
        }
        for question in ["What have I been working on lately?", "what did I talk about recently", "What's new?"] {
            let result = try await retriever.retrieve(
                question, scope: dictations, now: try at(12, 18), calendar: calendar)
            #expect(Set(result.passages.map(\.text)) == monday.union(["Cut the grass.", "Rain."]), "\(question)")
            #expect(result.evidence.dates == AskSearchedDates(first: nil, last: nil), "\(question)")
        }
        // The stand-in for the search model finds these unrelated words alike, so topics are checked by word alone.
        if byMeaning { return }
        let boiler = try await retriever.retrieve(
            "what did I think about the boiler on Monday", scope: dictations, now: try at(12, 18), calendar: calendar)
        #expect(boiler.passages.map(\.text) == ["The boiler is loud."])
        // A topic that finds nothing is not answered with the rest of its day.
        for question in [
            "what did I say about work yesterday", "did I finish the zeppelin yesterday",
            "what did I say about the zeppelin lately", "help",
        ] {
            let result = try await retriever.retrieve(
                question, scope: dictations, now: try at(12, 18), calendar: calendar)
            #expect(result.passages.isEmpty, "\(question)")
            #expect(result.evidenceLine.hasPrefix("Nothing in your dictations matched"), "\(question)")
        }
        // A plan for today was often made before today.
        try await fixture.store.insertDictation(
            rawText: "The plan is to call the bank and finish the deck.", cleanedText: nil, bundleID: nil,
            createdAt: try at(12, 17))
        for question in ["what's the plan for today", "what did I plan for today", "what do I have to finish today"] {
            let result = try await retriever.retrieve(
                question, scope: dictations, now: try at(12, 18), calendar: calendar)
            #expect(result.passages.map(\.text) == ["The plan is to call the bank and finish the deck."], "\(question)")
            #expect(result.evidence.dates?.widened == true, "\(question)")
        }
    }

    @Test(arguments: [false, true]) func aDatedSearchThatFindsNothingLooksAtOtherDates(byMeaning: Bool) async throws {
        let fixture = try await datedStore()
        defer { fixture.remove() }
        if byMeaning { try await datedConcepts.index(fixture.store) }
        let retriever = AskRetriever(store: fixture.store, embedder: byMeaning ? datedConcepts : nil)
        func ask(_ question: String) async throws -> AskRetriever.Result {
            try await retriever.retrieve(
                question, scope: dictations, now: try at(12, 18), calendar: calendar,
                locale: Locale(identifier: "en_US"))
        }
        let launch = try await ask("what did we decide about the launch on March 8, 2026")
        #expect(launch.passages.map(\.text) == ["We decided to move the launch to March 8, 2026."])
        #expect(
            launch.evidenceLine
                == "Nothing in your dictations from March 8, 2026 matched. Looked at other dates · "
                + "1 passage in 1 dictation")
        #expect(launch.datesNote.contains("Nothing from March 8, 2026 matched"))

        let month = try await ask("budget last month")
        #expect(month.passages.count == 2 && month.evidence.dates?.widened == true)
        let silent = try await ask("what did I dictate on March 8, 2026")
        #expect(silent.passages.isEmpty && silent.datesNote.isEmpty)
        #expect(silent.evidenceLine == "Nothing in your dictations from March 8, 2026 matched.")
        let missing = try await ask("zeppelin on March 8, 2026")
        #expect(missing.passages.isEmpty && missing.datesNote.isEmpty)
        #expect(missing.evidenceLine == "Nothing in your dictations matched, from March 8, 2026 or at any other date.")
    }

    /// A busy time holds more than a prompt does. The line says so, and notes keep their places.
    @Test func aBusyTimeSaysThatOnlyTheNewestWasRead() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        for number in 0..<12 {
            try await fixture.store.insertDictation(
                rawText: "Remark \(number).", cleanedText: nil, bundleID: nil,
                createdAt: try at(12, 17).addingTimeInterval(Double(number)))
        }
        _ = try await fixture.store.createNote(title: "Plan", body: "Paint the fence.", at: try at(12, 16))
        let retriever = AskRetriever(store: fixture.store)
        func ask(_ question: String, _ scope: AskScope) async throws -> AskRetriever.Result {
            try await retriever.retrieve(
                question, scope: scope, now: try at(12, 18), calendar: calendar, locale: Locale(identifier: "en_US"))
        }
        let all = try await ask("what did I say since yesterday", dictations)
        #expect(all.passages.count == 12 && all.evidence.dates?.newestOnly == false && all.datesNote.isEmpty)
        let cut = try await ask("what did I say since Monday", AskScope(shipped: [.notes, .dictations]))
        #expect(cut.passages.count == 12 && cut.evidence.dates?.newestOnly == true)
        #expect(cut.passages.contains { $0.text.contains("Paint the fence.") })
        #expect(cut.passages.contains { $0.text == "Remark 11." } && !cut.passages.contains { $0.text == "Remark 0." })
        // The note waits for the word index, so Halo cannot count yet.
        #expect(cut.evidenceLine.hasSuffix(" · the newest 12 passages in 12 items, not everything"))
        #expect(cut.datesNote == AskPrompt.newestOnlyText)
        let new = try await ask("What's new?", AskScope(shipped: [.notes, .dictations]))
        #expect(new.evidenceLine.hasSuffix(" · the newest 12 passages in 12 items, not everything"))
        #expect(new.datesNote == AskPrompt.newestOnlyText)
        #expect(new.passages.contains { $0.text.contains("Paint the fence.") })
        try await indexWordsForTests(fixture.store)
        let counted = try await ask("what did I say since Monday", AskScope(shipped: [.notes, .dictations]))
        #expect(counted.evidence.dates?.total == 13)
        #expect(counted.evidenceLine.hasSuffix(" · the newest 12 passages in 12 of 13 items"))
        #expect(counted.evidence.dates.flatMap { AskSearchedDates(stored: $0.stored) } == counted.evidence.dates)
    }

    /// Reading every date has neither words nor a first day, and still reads the owner's messages in other chats.
    @Test(arguments: ["What's new?", "what did I say except yesterday"])
    func aQuestionThatReadsEveryDateReadsOtherChats(question: String) async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let scope = AskScope(shipped: [.dictations, .chats])
        var ids: [String: String] = [:]
        for (text, day) in [("Older chat words.", 3), ("Trashed chat words.", 16), ("Current chat words.", 18)] {
            let sentAt = try at(12, day)
            let chat = AskThread.start(text: text, lookIn: scope, at: sentAt)
            let version = try #require(chat.selectedPath().first)
            try await fixture.store.createConversation(
                id: chat.id, firstVersion: version, attachments: [], at: sentAt)
            ids[text] = chat.id
        }
        try await fixture.store.trashConversation(id: try #require(ids["Trashed chat words."]), at: try at(12, 17))
        try await fixture.store.insertDictation(
            rawText: "Rain.", cleanedText: nil, bundleID: nil, createdAt: try at(12, 17))
        let current = try #require(ids["Current chat words."])
        let result = try await AskRetriever(store: fixture.store).retrieve(
            question, scope: scope, excluding: current, now: try at(12, 18), calendar: calendar)
        #expect(Set(result.passages.map(\.text)) == ["Older chat words.", "Rain."])
        #expect(result.evidence.dates == AskSearchedDates(first: nil, last: nil))
    }

    /// Something always lies a little near in meaning. It must not pass for the answer when another day has it, and it
    /// may be the answer, so the model gets both.
    @Test func aWeakMatchInsideTheDatesDoesNotHideTheAnswer() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        for (month, day, text) in [(12, 8, "Lunch with the neighbours."), (11, 3, "The splitter is old.")] {
            try await fixture.store.insertDictation(
                rawText: text, cleanedText: nil, bundleID: nil, createdAt: try at(month, day))
        }
        // "internet" means the same as "splitter" and shares one of three meanings with "lunch".
        let embedder = ConceptEmbedder(
            concepts: [["internet", "splitter", "lunch"], ["internet", "splitter"], ["internet", "splitter"]])
        try await embedder.index(fixture.store)
        let retriever = AskRetriever(store: fixture.store, embedder: embedder)
        func ask(_ question: String) async throws -> AskRetriever.Result {
            try await retriever.retrieve(
                question, scope: dictations, now: try at(12, 18), calendar: calendar,
                locale: Locale(identifier: "en_US"))
        }
        let weak = try await ask("internet last week")
        #expect(weak.passages.map(\.text) == ["Lunch with the neighbours.", "The splitter is old."])
        #expect(weak.sources.map(\.number) == [1, 2])
        #expect(weak.passages[0].source.contains("Dec 8") && weak.passages[1].source.contains("Nov 3"))
        let dates = try #require(weak.evidence.dates)
        #expect(!dates.widened && AskSearchedDates(stored: dates.stored) == dates)
        let label = dates.label(calendar: calendar, locale: Locale(identifier: "en_US"))
        #expect(
            weak.evidenceLine
                == "Only weak matches in your dictations \(label). Included other dates · 2 passages in 2 dictations")
        #expect(weak.datesNote.contains("\(label) match only weakly"))
        #expect(!weak.datesNote.contains("Nothing"))

        // Many weak matches leave a place for the close one.
        for number in 0..<14 {
            try await fixture.store.insertDictation(
                rawText: "Lunch number \(number).", cleanedText: nil, bundleID: nil, createdAt: try at(12, 9))
        }
        try await embedder.index(fixture.store)
        let crowded = try await ask("internet last week")
        #expect(crowded.passages.count == 12 && crowded.passages.last?.text == "The splitter is old.")
        #expect(crowded.passages.dropLast().allSatisfy { $0.text.hasPrefix("Lunch") })
        let right = try await ask("internet on November 3, 2026")
        #expect(right.passages.map(\.text) == ["The splitter is old."])
        #expect(right.evidence.dates?.widened == false)
    }

    @Test(arguments: [false, true]) func aPlainDateStaysNarrow(byMeaning: Bool) async throws {
        let fixture = try await datedStore()
        defer { fixture.remove() }
        for (month, day, text) in [
            (3, 8, "Budget on the eighth."), (12, 17, "Budget a day ago."), (12, 8, "Budget a week ago."),
        ] {
            try await fixture.store.insertDictation(
                rawText: text, cleanedText: nil, bundleID: nil, createdAt: try at(month, day))
        }
        if byMeaning { try await datedConcepts.index(fixture.store) }
        let retriever = AskRetriever(store: fixture.store, embedder: byMeaning ? datedConcepts : nil)
        for (question, text) in [
            ("budget on March 8, 2026", "Budget on the eighth."),
            ("budget on Sunday, March 8, 2026", "Budget on the eighth."),
            ("budget yesterday", "Budget a day ago."), ("budget last week", "Budget a week ago."),
        ] {
            let result = try await retriever.retrieve(
                question, scope: dictations, now: try at(12, 18), calendar: calendar)
            #expect(result.passages.map(\.text) == [text], "\(question)")
            #expect(result.evidence.dates?.widened == false, "\(question)")
            #expect(result.datesNote.isEmpty)
        }
    }

    @Test func aSlowOrFailingModelLeavesWordSearchAsItWas() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        try await fixture.store.insertDictation(
            rawText: "The puffin report is late.", cleanedText: nil, bundleID: nil, createdAt: now)
        for delay in [Duration.zero, .seconds(60)] {
            let embedder = ConceptEmbedder(concepts: [["puffin"]], delay: delay, fails: delay == .zero)
            let result = try await AskRetriever(store: fixture.store, embedder: embedder).retrieve(
                "puffin", scope: dictations, now: now, calendar: calendar)
            #expect(result.passages.map(\.text) == ["The puffin report is late."])
        }
    }

    @Test func attachmentChunksShareOneBudgetAndPreferMatches() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let result = try await AskRetriever(store: fixture.store).retrieve(
            "puffin", scope: dictations,
            attachments: [
                .init(name: "First", text: "Unrelated text."),
                .init(name: "Second", ownWriting: true, text: "Puffin text."),
            ], attachmentBudget: 15, now: now, calendar: calendar)
        #expect(result.attachments == [.init(name: "Second", ownWriting: true, text: "Puffin text.")])
        #expect(result.evidence.passages == 0)
    }
}

@Suite(.enabled(if: ProcessInfo.processInfo.environment["HALO_PERF_TESTS"] == "1"))
struct AskRetrieverPerformanceTests {
    @Test func retrievalP95IsUnder150Milliseconds() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let now = Date.now
        let scope = AskScope(shipped: [.dictations])
        for index in 0..<10_000 {
            try await fixture.store.insertDictation(
                rawText: "We promised project\(index % 50) a deck and an updated schedule.", cleanedText: nil,
                bundleID: nil, createdAt: now.addingTimeInterval(Double(-index)))
        }
        let retriever = AskRetriever(store: fixture.store)
        var samples: [Duration] = []
        for index in 0..<50 {
            let start = ContinuousClock.now
            let result = try await retriever.retrieve(
                "What about project\(index)?", scope: scope, now: now, calendar: .current)
            samples.append(ContinuousClock.now - start)
            #expect(!result.passages.isEmpty)
        }
        #expect(samples.sorted()[47] < .milliseconds(150))
    }
}
