import Foundation
import Testing

@testable import HaloData

@Suite struct LibraryRowsTests {
    /// A dictation still journaling has no text, so the library neither lists nor finds it until it finishes.
    @Test func aRecordingDictationIsNotListedOrFound() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let session = UUID()
        try await beginJournal(store, id: session)
        let id = LocalStore.key(session)
        let everything = SearchQuery.parse("type:dictation", visibleKinds: [.dictation])
        #expect(try await store.libraryRows(.dictation).isEmpty)
        #expect(
            try await store.searchLibrary(everything, kinds: [.dictation], calendar: .current).groups.isEmpty)

        try await store.finishDictationJournal(id: session, text: textFields("ship it today"))
        #expect(try await store.libraryRows(.dictation).map(\.id) == [id])
        let found = try await store.searchLibrary(everything, kinds: [.dictation], calendar: .current)
        #expect(found.groups.flatMap(\.hits).map(\.id) == [id])
    }

    @Test func listsNothingWhenEmpty() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        #expect(try await store.libraryRows(.dictation).isEmpty)
        #expect(try await store.libraryRows(.meeting).isEmpty)
        #expect(try await store.libraryRows(.note).isEmpty)
    }

    /// A meeting row carries its source app, duration, state and in-person flag, never its transcript.
    @Test func aMeetingRowCarriesItsSourceDurationAndState() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let call = try await store.createMeeting(
            createdAt: Date(timeIntervalSince1970: 1_700_000_000), title: nil, sourceApp: "Zoom", inPerson: false,
            language: "en", calendarSeriesKey: nil, occurrenceDate: nil)
        try await store.setMeetingState(id: call, .processing, endedAt: Date(), durationMs: 2_520_000)
        let room = try await store.createMeeting(
            createdAt: Date(timeIntervalSince1970: 1_700_000_300), title: "Standup", sourceApp: nil, inPerson: true,
            language: "en", calendarSeriesKey: nil, occurrenceDate: nil)
        let rows = try await store.libraryRows(.meeting)
        #expect(rows.map(\.id) == [room, call])
        #expect(rows.map(\.title) == ["Standup", "Meeting"])
        #expect(rows.map(\.appName) == [nil, "Zoom"])
        #expect(rows.map(\.audioMilliseconds) == [nil, 2_520_000])
        #expect(rows.map(\.meetingState) == [.recording, .processing])
        #expect(rows.map(\.inPerson) == [true, false])
    }

    @Test func listsOneRow() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let later = Date(timeIntervalSince1970: 1_700_000_300)
        let earlier = Date(timeIntervalSince1970: 1_700_000_000)

        let meeting = try await store.insertMeeting(title: "Standup", createdAt: later)
        let meetings = try await store.libraryRows(.meeting)
        #expect(meetings.count == 1)
        #expect(meetings[0].id == meeting)
        #expect(meetings[0].title == "Standup")
        #expect(meetings[0].createdAt == later)

        let note = try await store.insertNote(title: "Shopping", body: "milk", createdAt: later)
        let notes = try await store.libraryRows(.note)
        #expect(notes.count == 1)
        #expect(notes[0].id == note)
        #expect(notes[0].title == "Shopping")
        #expect(notes[0].createdAt == later)

        let blankMeeting = try await store.insertMeeting(title: "   ", createdAt: earlier)
        let orderedMeetings = try await store.libraryRows(.meeting)
        #expect(orderedMeetings.map(\.id) == [meeting, blankMeeting])
        #expect(orderedMeetings.map(\.title) == ["Standup", "Meeting"])
        #expect(orderedMeetings.map(\.createdAt) == [later, earlier])

        let blankNote = try await store.insertNote(
            title: "", body: "body that stays out of the title", createdAt: earlier)
        let orderedNotes = try await store.libraryRows(.note)
        #expect(orderedNotes.map(\.id) == [note, blankNote])
        #expect(orderedNotes.map(\.title) == ["Shopping", "Note"])
        #expect(!orderedNotes[1].title.contains("body that stays out of the title"))

        let untitled = try await store.insertNote(title: nil, body: "also kept", createdAt: earlier)
        #expect(try await store.libraryRows(.note).contains { $0.id == untitled && $0.title == "Note" })

        try await store.trashNote(id: note, at: later)
        let remaining = try await store.libraryRows(.note)
        #expect(!remaining.contains { $0.id == note })
        #expect(remaining.contains { $0.id == blankNote })
    }

    @Test func dictationTitleOmitsTheTranscript() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let secret = "spoken words that must not appear in the row"
        let cleaned = "cleaned words that must not appear in the row"
        let when = Date(timeIntervalSince1970: 1_700_000_000)
        let id = try await store.insertDictation(
            rawText: secret, cleanedText: cleaned, bundleID: "example.app", createdAt: when)
        let rows = try await store.libraryRows(.dictation)
        #expect(rows.count == 1)
        #expect(rows[0].id == id)
        #expect(rows[0].createdAt == when)
        #expect(rows[0].title == "Dictation")
        #expect(!rows[0].title.contains(secret))
        #expect(!rows[0].title.contains(cleaned))
    }

    @Test func dictationPreviewsAreFirstLines() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let when = Date(timeIntervalSince1970: 1_700_000_000)
        let send = try await store.insertDictation(
            rawText: "send it", cleanedText: "Send the pricing deck", bundleID: nil, createdAt: when)
        let call = try await store.insertDictation(
            rawText: "call", cleanedText: "Call Ana about the launch", bundleID: nil, createdAt: when)
        let rawOnly = try await store.insertDictation(
            rawText: "  only the raw words  ", cleanedText: nil, bundleID: nil, createdAt: when)
        let long = try await store.insertDictation(
            rawText: "raw", cleanedText: String(repeating: "a", count: 300) + "\nsecond", bundleID: nil,
            createdAt: when)
        let lines = try await store.insertDictation(
            rawText: "raw", cleanedText: "\n  First line here \r\nSecond line\nThird", bundleID: nil, createdAt: when)

        let previews = try await store.dictationPreviews(ids: [send, call, rawOnly, long, lines, "missing"])
        #expect(previews[send] == "Send the pricing deck")
        #expect(previews[call] == "Call Ana about the launch")
        #expect(previews[send] != previews[call])
        #expect(previews[rawOnly] == "only the raw words")
        #expect(previews[long] == String(repeating: "a", count: 120))
        #expect(previews[lines] == "First line here")
        #expect(previews["missing"] == nil)
        #expect(try await store.dictationPreviews(ids: []).isEmpty)

        let texts = try await store.dictationTexts(ids: [send, rawOnly])
        #expect(texts[send] == "Send the pricing deck")
        #expect(texts[rawOnly] == "  only the raw words  ")
    }

    @Test func copyAvailabilityUsesTheWholePayloadBeforeFormattingThePreview() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let raw = " \r\n" + String(repeating: "a", count: 130) + "\nsecond line  "
        let cases: [(raw: String, cleaned: String?, preview: String, payload: String)] = [
            ("", nil, "Dictation", ""),
            (" \t\r\n", "\t", "Dictation", ""),
            (raw, "\n\t ", String(repeating: "a", count: 120), raw),
            ("Dictation", nil, "Dictation", "Dictation"),
            ("old", "  Audio only\n", "Audio only", "  Audio only\n"),
        ]
        var ids: [String] = []
        for entry in cases {
            ids.append(
                try await store.insertDictation(
                    rawText: entry.raw, cleanedText: entry.cleaned, bundleID: nil, createdAt: Date()))
        }
        let rows = try await store.dictationPreviewRows(ids: ids)
        let previews = try await store.dictationPreviews(ids: ids)
        let texts = try await store.dictationTexts(ids: ids)
        for (id, entry) in zip(ids, cases) {
            #expect(rows[id]?.hasCopyText == !entry.payload.isEmpty)
            #expect(rows[id]?.text == entry.preview)
            #expect(previews[id] == entry.preview)
            #expect(texts[id] == entry.payload)
        }
    }

    @Test func libraryRowsSelectsNoTranscriptColumn() throws {
        let source = try String(
            contentsOf: repoRoot().appending(path: "Packages/HaloData/Sources/HaloData/LocalStore.swift"),
            encoding: .utf8)
        let start = try #require(source.range(of: "private func libraryRowsNow"))
        let end = try #require(source.range(of: "private func ", range: start.upperBound..<source.endIndex))
        let body = source[start.upperBound..<end.lowerBound]
        #expect(!body.contains("raw_text"))
        #expect(!body.contains("cleaned_text"))
    }
}
