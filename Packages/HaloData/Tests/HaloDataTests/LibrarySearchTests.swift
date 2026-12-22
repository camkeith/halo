import Foundation
import GRDB
import Testing

@testable import HaloData

@Suite struct LibrarySearchTests {
    static let all: Set<SearchScope> = [.note, .meeting, .dictation]
    static let shipping: Set<SearchScope> = [.dictation]

    let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York") ?? .gmt
        return calendar
    }()

    /// Noon local time on a day of December 2026.
    private func december(_ day: Int, hour: Int = 12) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour)) ?? .distantPast
    }

    private func search(
        _ store: LocalStore, _ text: String, visible: Set<SearchScope> = all, kinds: Set<SearchScope>? = nil,
        range: DateInterval? = nil
    ) async throws -> SearchResults {
        let query = SearchQuery.parse(text, visibleKinds: visible)
        return try await store.searchLibrary(query, kinds: kinds ?? visible, range: range, calendar: calendar)
    }

    private func ids(_ results: SearchResults) -> Set<String> {
        Set(results.groups.flatMap(\.hits).map(\.id))
    }

    /// add-always-on 2.5: conversations are a kind of their own. `type:conversation` finds them, `type:meeting` and a
    /// search that never names them do not, and a build that hides them neither finds nor names them.
    @Test func conversationsAreFoundOnlyAsConversations() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let meeting = try await finishedMeeting(store, at: december(3), title: "Greengage supplier")
        let heard = try await finishedHeard(store, at: december(4), words: "greengage jam")
        let named = try await finishedHeard(store, at: december(5))
        _ = try await store.renameMeeting(id: named, title: "Greengage talk", at: december(5))
        let trashed = try await finishedHeard(store, at: december(6), words: "greengage tart")
        try await store.trashMeeting(id: trashed, at: december(6))

        let later = Self.all.union([.heard, .chat])
        for text in ["greengage", "type:meeting greengage", "type:meeting", "has:audio", "file:greengage"] {
            #expect(ids(try await search(store, text)) == [meeting], "\(text)")
        }
        #expect(ids(try await search(store, "type:meeting greengage", visible: later)) == [meeting])
        #expect(ids(try await search(store, "greengage", visible: later)) == [meeting, heard, named])
        for text in ["type:conversation", "type:conversations greengage", "type:Conversation has:audio"] {
            #expect(ids(try await search(store, text, visible: later)) == [heard, named], "\(text)")
        }
        #expect(ids(try await search(store, "-type:conversation greengage", visible: later)) == [meeting])
        #expect(ids(try await search(store, "file:greengage type:conversation", visible: later)) == [named])
        #expect(ids(try await search(store, "content:greengage type:conversation", visible: later)).isEmpty)
        #expect(ids(try await search(store, "type:conversation -jam", visible: later)) == [named])
        #expect(ids(try await search(store, "type:conversation before:2026-12-05", visible: later)) == [heard])
        #expect(try await store.search(.heard, query: "greengage").sorted() == [heard, named].sorted())
        #expect(try await store.search(.meeting, query: "greengage") == [meeting])

        let found = try await search(store, "type:conversation greengage", visible: later)
        #expect(found.groups.map(\.kind) == [.heard] && found.groups.first?.total == 2)
        #expect(found.groups.first?.hits.map(\.title) == ["Greengage talk", "Conversation"])
        #expect(found.groups.first?.hits.last?.excerpt?.contains("jam") == true)
        let mixed = try await search(store, "greengage", visible: later)
        #expect(mixed.groups.map(\.kind) == [.meeting, .heard])

        // The build that hides them says nothing about them, and the store's own name for them is not a value.
        let hidden = try await search(store, "type:conversation")
        #expect(hidden.isEmpty && hidden.problems == ["type: takes note, meeting or dictation."])
        #expect(
            SearchQuery.parse("type:heard", visibleKinds: later).problems == [
                "type: takes note, meeting, dictation, conversation or chat."
            ])
        #expect(!SearchQuery.hints(visibleKinds: Self.all).joined().contains("conversation"))
        #expect(SearchQuery.hints(visibleKinds: [.heard, .chat]).contains("type:conversation"))
        #expect(SearchQuery.hints(visibleKinds: [.heard]).contains("has:audio"))
        await store.close()
    }

    /// Meetings match by title or by what was said, a `file:` query by title alone, and a trashed meeting never
    /// (add-meeting-capture task 10.6).
    @Test func meetingsMatchTheirSpokenWords() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let spoken = try await store.createMeeting(
            createdAt: december(2), title: "Weekly sync", sourceApp: nil, inPerson: false, language: "en",
            calendarSeriesKey: nil, occurrenceDate: nil)
        try await store.insertLiveSegments(
            meetingID: spoken, track: .others,
            segments: [MeetingSegmentDraft(startMs: 0, endMs: 1_800, text: "the quarterly invoice is late")],
            onSpeakers: false)
        try await store.setMeetingState(id: spoken, .done, endedAt: december(2), durationMs: 60_000)
        let titled = try await store.createMeeting(
            createdAt: december(3), title: "Invoice review", sourceApp: nil, inPerson: false, language: "en",
            calendarSeriesKey: nil, occurrenceDate: nil)
        try await store.setMeetingState(id: titled, .done, endedAt: december(3), durationMs: 60_000)

        #expect(ids(try await search(store, "invoice", kinds: [.meeting])) == [spoken, titled])
        let hit = try #require(
            try await search(store, "quarterly", kinds: [.meeting]).groups.flatMap(\.hits).first)
        #expect(hit.id == spoken)
        #expect(hit.excerpt?.contains("quarterly") == true)
        #expect(ids(try await search(store, "file:invoice", kinds: [.meeting])) == [titled])

        try await store.trashMeeting(id: spoken, at: december(4))
        #expect(ids(try await search(store, "invoice", kinds: [.meeting])) == [titled])
        #expect(try await store.libraryRows(.meeting).map(\.id) == [titled])
    }

    @Test func plainWords() async throws {
        let (fixture, store) = try await seededStore()
        defer { fixture.remove() }
        let both = try await store.insertDictation(
            rawText: "the pricing tiers changed", cleanedText: nil, bundleID: nil, createdAt: december(1))
        _ = try await store.insertDictation(
            rawText: "pricing only", cleanedText: nil, bundleID: nil, createdAt: december(1))
        let note = try await store.insertNote(title: "Plan", body: "tiers and pricing", createdAt: december(2))
        let results = try await search(store, "pricing tiers")
        #expect(ids(results) == [both, note])
        #expect(results.groups.map(\.kind) == [.note, .dictation])
        #expect(results.problems.isEmpty)
    }

    @Test func phraseAndOr() async throws {
        let (fixture, store) = try await seededStore()
        defer { fixture.remove() }
        let phrase = try await store.insertDictation(
            rawText: "the launch plan is ready", cleanedText: nil, bundleID: nil, createdAt: december(1))
        _ = try await store.insertDictation(
            rawText: "plan the launch", cleanedText: nil, bundleID: nil, createdAt: december(1))
        let roadmap = try await store.insertMeeting(title: "Roadmap review", createdAt: december(2))
        #expect(ids(try await search(store, "\"launch plan\" OR roadmap")) == [phrase, roadmap])
    }

    @Test func negation() async throws {
        let (fixture, store) = try await seededStore()
        defer { fixture.remove() }
        let final = try await store.insertDictation(
            rawText: "budget final", cleanedText: nil, bundleID: nil, createdAt: december(1))
        _ = try await store.insertDictation(
            rawText: "budget draft", cleanedText: nil, bundleID: nil, createdAt: december(1))
        #expect(ids(try await search(store, "budget -draft")) == [final])
    }

    @Test func loneNegation() async throws {
        let (fixture, store) = try await seededStore()
        defer { fixture.remove() }
        let final = try await store.insertDictation(
            rawText: "budget final", cleanedText: nil, bundleID: nil, createdAt: december(3))
        let draft = try await store.insertDictation(
            rawText: "budget draft", cleanedText: nil, bundleID: nil, createdAt: december(4))
        let results = try await search(store, "-draft", kinds: [.dictation])
        let group = try #require(results.groups.first)
        #expect(results.groups.count == 1)
        #expect(group.total == Seed.small.dictations + 1)
        #expect(group.hits.count == 200)
        #expect(group.hits.first?.id == final)
        #expect(!group.hits.contains { $0.id == draft })
        #expect(group.hits.allSatisfy { $0.excerpt == nil })
        #expect(group.hits.map(\.createdAt) == group.hits.map(\.createdAt).sorted(by: >))
    }

    @Test func filterInAGroup() async throws {
        let (fixture, store) = try await seededStore()
        defer { fixture.remove() }
        let budget = try await store.insertDictation(
            rawText: "budget numbers", cleanedText: nil, bundleID: nil, createdAt: december(1))
        let text = try await store.insertDictation(
            rawText: "the tag work list", cleanedText: nil, bundleID: nil, createdAt: december(1))
        let tagged = try await store.insertNote(title: "Tagged", body: "nothing here", createdAt: december(1))
        try await indexTag(store, noteID: tagged, path: "work")
        let results = try await search(store, "(tag:work OR budget)")
        #expect(ids(results) == [budget, text])
        #expect(results.problems == ["Filters work outside parentheses and OR."])
    }

    @Test func unknownType() async throws {
        let (fixture, store) = try await seededStore()
        defer { fixture.remove() }
        let results = try await search(store, "type:email")
        #expect(results.isEmpty)
        #expect(results.problems == ["type: takes note, meeting or dictation."])
        #expect(try await search(store, "type:email", visible: Self.shipping).problems == ["type: takes dictation."])
    }

    @Test func tagInTheShippingBuild() async throws {
        let (fixture, store) = try await seededStore()
        defer { fixture.remove() }
        let budget = try await store.insertDictation(
            rawText: "budget review", cleanedText: nil, bundleID: nil, createdAt: december(1))
        let results = try await search(store, "budget tag:work", visible: Self.shipping)
        #expect(ids(results) == [budget])
        #expect(results.problems == ["Ignored tag:, which only applies to notes."])
    }

    @Test func hiddenType() async throws {
        let (fixture, store) = try await seededStore()
        defer { fixture.remove() }
        _ = try await store.insertNote(title: "Hidden", body: "a note", createdAt: december(1))
        let results = try await search(store, "type:note", visible: Self.shipping)
        #expect(results.isEmpty)
        #expect(results.problems == ["type: takes dictation."])
    }

    @Test func syntaxCharacters() async throws {
        let (fixture, store) = try await seededStore()
        defer { fixture.remove() }
        let dictation = try await store.insertDictation(
            rawText: "near a b and c", cleanedText: nil, bundleID: nil, createdAt: december(1))
        let results = try await search(store, "NEAR( a* ^b \"c")
        #expect(ids(results).contains(dictation))
        #expect(!results.problems.contains(SearchResults.unreadableProblem))
    }

    @Test func notAField() async throws {
        let (fixture, store) = try await seededStore()
        defer { fixture.remove() }
        let time = try await store.insertDictation(
            rawText: "call at 12:30 today", cleanedText: nil, bundleID: nil, createdAt: december(1))
        let results = try await search(store, "12:30")
        #expect(ids(results) == [time])
        #expect(results.problems.isEmpty)
    }

    @Test func prefixWhileTyping() async throws {
        let (fixture, store) = try await seededStore()
        defer { fixture.remove() }
        let note = try await store.insertNote(title: "Report", body: "the quarterly numbers", createdAt: december(1))
        #expect(ids(try await search(store, "quart")) == [note])
    }

    @Test func filtersOnly() async throws {
        let (fixture, store) = try await seededStore()
        defer { fixture.remove() }
        _ = try await store.insertDictation(
            rawText: "late november", cleanedText: nil, bundleID: nil, createdAt: december(1, hour: 0) - 60)
        let first = try await store.insertDictation(
            rawText: "first of december", cleanedText: nil, bundleID: nil, createdAt: december(1, hour: 0))
        let second = try await store.insertNote(title: "Second", body: "body", createdAt: december(2))
        let results = try await search(store, "after:2026-12-01")
        #expect(results.groups.flatMap(\.hits).map(\.id) == [second, first])
        #expect(results.groups.flatMap(\.hits).allSatisfy { $0.excerpt == nil })
        #expect(results.problems.isEmpty)
    }

    @Test func dateRange() async throws {
        let (fixture, store) = try await seededStore()
        defer { fixture.remove() }
        _ = try await store.insertDictation(
            rawText: "on the thirtieth", cleanedText: nil, bundleID: nil,
            createdAt: december(1, hour: 0) - 3_600)
        let first = try await store.insertDictation(
            rawText: "on the first", cleanedText: nil, bundleID: nil, createdAt: december(1, hour: 23))
        _ = try await store.insertDictation(
            rawText: "on the second", cleanedText: nil, bundleID: nil, createdAt: december(2, hour: 0))
        #expect(ids(try await search(store, "after:2026-12-01 before:2026-12-02")) == [first])
    }

    @Test func underscoreIsLiteral() async throws {
        let (fixture, store) = try await seededStore()
        defer { fixture.remove() }
        let underscore = try await store.insertNote(title: "One", body: "x", createdAt: december(1))
        let other = try await store.insertNote(title: "Two", body: "x", createdAt: december(1))
        try await indexTag(store, noteID: underscore, path: "a_b/x")
        try await indexTag(store, noteID: other, path: "axb/x")
        #expect(ids(try await search(store, "tag:a_b")) == [underscore])
    }

    @Test func nestedTag() async throws {
        let (fixture, store) = try await seededStore()
        defer { fixture.remove() }
        let note = try await store.insertNote(title: "Halo", body: "x", createdAt: december(1))
        try await indexTag(store, noteID: note, path: "project/halo")
        #expect(ids(try await search(store, "tag:Project")) == [note])
        #expect(ids(try await search(store, "tag:project/HALO")) == [note])
        #expect(ids(try await search(store, "tag:proj")).isEmpty)
        #expect(!ids(try await search(store, "-tag:project", kinds: [.note])).contains(note))
    }

    @Test func folderPath() async throws {
        let (fixture, store) = try await seededStore()
        defer { fixture.remove() }
        try await store.createFolder(name: "Work", parentID: nil, at: december(1))
        let work = try #require(try await store.folders().first { $0.name == "Work" }?.id)
        try await store.createFolder(name: "Clients", parentID: work, at: december(1))
        let clients = try #require(try await store.folders().first { $0.name == "Clients" }?.id)
        let inClients = try await store.insertNote(title: "Client", body: "x", createdAt: december(1))
        let inWork = try await store.insertNote(title: "Work", body: "x", createdAt: december(1))
        try await store.fileNotes(ids: [inClients], folderID: clients, at: december(1))
        try await store.fileNotes(ids: [inWork], folderID: work, at: december(1))
        #expect(ids(try await search(store, "path:work/clients")) == [inClients])
        #expect(ids(try await search(store, "path:Work")) == [inClients, inWork])
        let excluded = ids(try await search(store, "-path:work/clients", kinds: [.note]))
        #expect(excluded.contains(inWork))
        #expect(!excluded.contains(inClients))
    }

    @Test func audio() async throws {
        let (fixture, store) = try await seededStore()
        defer { fixture.remove() }
        let recorded = try await store.insertDictation(
            rawText: "with audio", cleanedText: nil, bundleID: nil, createdAt: december(1))
        _ = try await store.insertDictation(
            rawText: "without audio", cleanedText: nil, bundleID: nil, createdAt: december(1))
        _ = try await store.writeRecording(
            subject: .dictation, subjectID: recorded, samples: [0.1, 0.2, 0.3], createdAt: december(1))
        #expect(ids(try await search(store, "has:audio")) == [recorded])
    }

    @Test func fieldsMatchTheirColumns() async throws {
        let (fixture, store) = try await seededStore()
        defer { fixture.remove() }
        let titled = try await store.insertNote(title: "Launch", body: "body", createdAt: december(1))
        let bodied = try await store.insertNote(title: "Other", body: "launch day", createdAt: december(1))
        let meeting = try await store.insertMeeting(title: "Launch sync", createdAt: december(1))
        let dictation = try await store.insertDictation(
            rawText: "raw", cleanedText: "launch cleaned", bundleID: nil, createdAt: december(1))
        #expect(ids(try await search(store, "file:launch")) == [titled, meeting])
        #expect(ids(try await search(store, "content:launch")) == [bodied, dictation])
    }

    /// `content:` covers the corrected text, as a plain search does: it is the text the dictation shows (QA F5).
    @Test func contentMatchesTheCorrectedText() async throws {
        let (fixture, store) = try await seededStore()
        defer { fixture.remove() }
        let dictation = try await store.insertDictation(
            rawText: "call safeer", cleanedText: nil, bundleID: nil, createdAt: december(1))
        try await store.setCorrectedText(id: dictation, text: "Call Szaphir.")
        #expect(ids(try await search(store, "szaphir")) == [dictation])
        #expect(ids(try await search(store, "content:szaphir")) == [dictation])
    }

    @Test func excerptMarksTheMatch() async throws {
        let (fixture, store) = try await seededStore()
        defer { fixture.remove() }
        _ = try await store.insertNote(title: "Deck", body: "the pricing tiers changed", createdAt: december(1))
        let results = try await search(store, "pricing")
        let excerpt = try #require(results.groups.first?.hits.first?.excerpt)
        #expect(excerpt.contains("\u{E000}pricing\u{E001}"))
    }

    /// add-small-requests, sweep 1 and 18: an excerpt fills two lines of the widest row.
    @Test func excerptHoldsFortyWords() async throws {
        let (fixture, store) = try await seededStore()
        defer { fixture.remove() }
        let words = (0..<120).map { $0 == 60 ? "pricing" : "word\($0)" }.joined(separator: " ")
        _ = try await store.insertNote(title: "Deck", body: words, createdAt: december(1))
        let results = try await search(store, "pricing")
        let excerpt = try #require(results.groups.first?.hits.first?.excerpt)
        #expect(excerpt.split(separator: " ").count == 40)
    }

    @Test func dictationTitleIsThePreview() async throws {
        let (fixture, store) = try await seededStore()
        defer { fixture.remove() }
        let id = try await store.insertDictation(
            rawText: "Spoken pricing notes", cleanedText: "Send the pricing deck\nsecond line", bundleID: nil,
            createdAt: december(1))
        func title() async throws -> String? {
            let results = try await search(store, "pricing", kinds: [.dictation])
            return results.groups.flatMap(\.hits).first { $0.id == id }?.title
        }
        #expect(try await title() == "Send the pricing deck")
        try await store.setAIEditUndone(id: id, true)
        #expect(try await title() == "Spoken pricing notes")
        try await store.setCorrectedText(id: id, text: "\n  Updated deck\r\nSecond line")
        #expect(try await title() == "Updated deck")
        try await store.setCorrectedText(id: id, text: "\t\n")
        #expect(try await title() == "Dictation")
    }

    @Test func trashedNote() async throws {
        let (fixture, store) = try await seededStore()
        defer { fixture.remove() }
        let kept = try await store.insertNote(title: "Kept", body: "pricing", createdAt: december(1))
        let trashed = try await store.insertNote(title: "Gone", body: "pricing", createdAt: december(1))
        try await store.trashNote(id: trashed, at: december(2))
        #expect(ids(try await search(store, "pricing")) == [kept])
        #expect(!ids(try await search(store, "after:2026-11-01", kinds: [.note])).contains(trashed))
    }

    @Test func cap() async throws {
        let (fixture, store) = try await seededStore()
        defer { fixture.remove() }
        try await store.withWrite { db in
            for index in 0..<250 {
                try db.execute(
                    sql: """
                        INSERT INTO dictation (id, created_at, expires_at, raw_text) VALUES (?, ?, ?, ?)
                        """,
                    arguments: [
                        "cap-\(index)",
                        StoreTime.string(from: Date(timeIntervalSince1970: 1_796_000_000 + Double(index))),
                        "2030-01-01T00:00:00Z", "capword \(index)",
                    ])
            }
        }
        let group = try #require(try await search(store, "capword").groups.first)
        #expect(group.hits.count == 200)
        #expect(group.total == 250)
    }

    @Test func lensRange() async throws {
        let (fixture, store) = try await seededStore()
        defer { fixture.remove() }
        _ = try await store.insertDictation(
            rawText: "pricing early", cleanedText: nil, bundleID: nil, createdAt: december(1, hour: 0) - 3_600)
        let inside = try await store.insertDictation(
            rawText: "pricing inside", cleanedText: nil, bundleID: nil, createdAt: december(1))
        let start = december(1, hour: 0)
        let end = try #require(calendar.date(byAdding: .day, value: 1, to: start))
        let range = DateInterval(start: start, end: end)
        #expect(ids(try await search(store, "pricing", range: range)) == [inside])
    }

    @Test func storeClosed() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        await #expect(throws: StoreError.notOpen) {
            try await store.searchLibrary(
                SearchQuery.parse("pricing", visibleKinds: Self.all), kinds: Self.all, calendar: calendar)
        }
    }

    @Test func emptyQueryRunsNoStatement() async throws {
        let (fixture, store) = try await seededStore()
        defer { fixture.remove() }
        let before = await store.searchStatementCount
        let results = try await search(store, "person:ana")
        #expect(results.isEmpty)
        #expect(results.problems == ["person: isn’t a filter. Search for the name, or open People."])
        #expect(await store.searchStatementCount == before)
    }

    @Test func burstOfKeystrokes() async throws {
        let (fixture, store) = try await seededStore()
        defer { fixture.remove() }
        _ = try await store.insertDictation(
            rawText: "burst word", cleanedText: nil, bundleID: nil, createdAt: december(1))
        let gate = DispatchSemaphore(value: 0)
        let (entered, signal) = AsyncStream<Void>.makeStream()
        let writer = Task {
            try await store.withWrite { _ in
                signal.yield()
                gate.wait()
            }
        }
        var iterator = entered.makeAsyncIterator()
        _ = await iterator.next()
        let before = await store.searchStatementCount
        var tasks: [Task<SearchResults, any Error>] = []
        for length in 1...10 {
            tasks.last?.cancel()
            let query = SearchQuery.parse(String("burst word".prefix(length)), visibleKinds: Self.all)
            let calendar = calendar
            tasks.append(
                Task { try await store.searchLibrary(query, kinds: [.dictation], calendar: calendar) })
        }
        gate.signal()
        try await writer.value
        var results: [SearchResults] = []
        for task in tasks { results.append(try await task.value) }
        #expect(results.dropLast().allSatisfy { $0.isCancelled })
        #expect(results.last?.isCancelled == false)
        #expect(results.last?.groups.first?.hits.count == 1)
        #expect(await store.searchStatementCount - before == 1)
    }

    @Test func fuzz() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        _ = try await store.insertDictation(
            rawText: "near a b and c audio", cleanedText: "x note", bundleID: nil, createdAt: december(1))
        _ = try await store.insertNote(title: "a b", body: "near x", createdAt: december(1))
        _ = try await store.insertMeeting(title: "near c", createdAt: december(1))
        var generator = SeededGenerator(seed: 42)
        for index in 0..<10_000 {
            let text = fuzzString(using: &generator)
            let visible = index.isMultiple(of: 2) ? Self.all : Self.shipping
            let results = try await search(store, text, visible: visible)
            #expect(!results.problems.contains(SearchResults.unreadableProblem), "\(text)")
        }
    }
}

@Suite struct SearchLogLineTests {
    @Test func carriesOnlyIntegers() throws {
        let line = SearchLogLine(ms: 12, kinds: 3, hits: 40).text
        #expect(line == "search ms=12 kinds=3 hits=40")
        #expect(try /^search ms=[0-9]+ kinds=[0-9]+ hits=[0-9]+$/.wholeMatch(in: line) != nil)
    }
}

/// The size of a seeded library. Fillers use a fixed vocabulary that no scenario word belongs to.
struct Seed {
    static let small = Seed(notes: 400, dictations: 400, meetings: 200, tags: 0, folders: 0)

    let notes: Int
    let dictations: Int
    let meetings: Int
    let tags: Int
    let folders: Int

    static let vocabulary = [
        "alpha", "bravo", "charlie", "delta", "echo", "foxtrot", "golf", "hotel", "india", "juliet", "kilo", "lima",
        "mike", "november", "oscar", "papa", "quebec", "romeo", "sierra", "tango", "uniform", "victor", "whiskey",
        "xray", "yankee", "zulu",
    ]

    static func text(_ index: Int) -> String {
        (0..<8).map { vocabulary[(index * 3 + $0 * 7) % vocabulary.count] }.joined(separator: " ")
    }
}

/// An open store holding `seed` filler items, written in one transaction, dated hourly from 2026-10-01.
func seededStore(_ seed: Seed = .small) async throws -> (StoreFixture, LocalStore) {
    let fixture = StoreFixture()
    let store = fixture.store()
    try await store.open()
    try await store.withWrite { db in
        let base = Date(timeIntervalSince1970: 1_790_812_800)
        func stamp(_ index: Int) -> String { StoreTime.string(from: base.addingTimeInterval(Double(index) * 3_600)) }
        for index in 0..<seed.folders {
            try db.execute(
                sql: "INSERT INTO folder (id, parent_id, name, name_key, created_at) VALUES (?, ?, ?, ?, ?)",
                arguments: [
                    "folder-\(index)", index < 5 ? nil : "folder-\(index % 5)", "Folder \(index)",
                    "folder \(index)", stamp(0),
                ])
        }
        for index in 0..<seed.tags {
            let path = index < 10 ? "topic\(index)" : "topic\(index % 10)/sub\(index)"
            try db.execute(
                sql: "INSERT INTO tag (id, path, path_key, created_at) VALUES (?, ?, ?, ?)",
                arguments: ["tag-\(index)", path, path, stamp(0)])
        }
        for index in 0..<seed.notes {
            try db.execute(
                sql: "INSERT INTO note (id, created_at, title, body, folder_id) VALUES (?, ?, ?, ?, ?)",
                arguments: [
                    "note-\(index)", stamp(index), Seed.vocabulary[index % Seed.vocabulary.count], Seed.text(index),
                    seed.folders > 0 ? "folder-\(index % seed.folders)" : nil,
                ])
            if seed.tags > 0 {
                try db.execute(
                    sql: "INSERT INTO note_tag (note_id, tag_id) VALUES (?, ?)",
                    arguments: ["note-\(index)", "tag-\(index % seed.tags)"])
            }
        }
        for index in 0..<seed.dictations {
            try db.execute(
                sql:
                    "INSERT INTO dictation (id, created_at, expires_at, raw_text, cleaned_text) VALUES (?, ?, ?, ?, ?)",
                arguments: [
                    "dictation-\(index)", stamp(index), "2030-01-01T00:00:00Z", Seed.text(index + 1),
                    index.isMultiple(of: 2) ? Seed.text(index + 2) : nil,
                ])
        }
        for index in 0..<seed.meetings {
            try db.execute(
                sql: "INSERT INTO meeting (id, created_at, title) VALUES (?, ?, ?)",
                arguments: ["meeting-\(index)", stamp(index), Seed.text(index + 3)])
        }
    }
    return (fixture, store)
}
