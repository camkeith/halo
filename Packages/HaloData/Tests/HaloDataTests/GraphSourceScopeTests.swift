import Foundation
import HaloCore
import Testing

@testable import HaloData

@Suite struct GraphSourceScopeTests {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar
    }

    private func date(_ day: Int) throws -> Date {
        try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: day)))
    }

    @Test func sourceIDsContinuePastTheLibrarySearchLimit() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        try await store.withWrite { db in
            for index in 0..<259 {
                try db.execute(
                    sql: """
                        INSERT INTO note (id, created_at, title, body, trashed_at, is_template)
                        VALUES (?, '2026-12-01T00:00:00Z', ?, 'cedar', ?, ?)
                        """,
                    arguments: [
                        "note-\(index)", "Cedar \(index)", index == 257 ? "2026-12-02T00:00:00Z" : nil, index == 258,
                    ])
            }
        }
        let expected = Set((0..<257).map { "note-\($0)" })
        let query = SearchQuery.parse("cedar", visibleKinds: [.note])
        let toolbar = try await store.searchLibrary(query, kinds: [.note], calendar: calendar)
        let group = try #require(toolbar.groups.first)
        #expect(group.total == expected.count)
        #expect(group.hits.count == 200)

        let result = try await store.graphSourceScope(
            query: "cedar", tagPaths: [], includeNotes: true, includeMeetings: false,
            ownerIdentities: true, calendar: calendar)
        #expect(result.scope == GraphEvidenceScope(notes: .only(expected), meetings: .only([]), ownerIdentities: true))
        #expect(try await store.vaultExportGeneration() == result.generation)
    }

    @Test(.timeLimit(.minutes(1))) func tagDescendantsAndExplicitDatesIntersectAndRefresh() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let matching = try await store.insertNote(title: "Larch first", body: "Agenda", createdAt: date(1))
        let missingTag = try await store.insertNote(title: "Larch second", body: "Agenda", createdAt: date(1))
        let boundary = try await store.insertNote(title: "Larch third", body: "Agenda", createdAt: date(2))
        for note in [matching, missingTag, boundary] {
            try await indexTag(store, noteID: note, path: "project/halo")
        }
        try await indexTag(store, noteID: matching, path: "nearterm")
        try await indexTag(store, noteID: boundary, path: "nearterm")
        let query = "type:note file:larch after:2026-12-01 before:2026-12-02"
        let tags: Set<String> = ["Project", "NearTerm"]
        let before = try await store.graphSourceScope(
            query: query, tagPaths: tags, includeNotes: true, includeMeetings: true,
            ownerIdentities: false, calendar: calendar)
        #expect(before.scope == GraphEvidenceScope(notes: .only([matching]), meetings: .only([])))
        var updates = try await store.observeGraphTimelineChanges().makeAsyncIterator()
        let initial = try #require(try await updates.next())
        try await indexTag(store, noteID: missingTag, path: "nearterm")
        let changed = try #require(try await updates.next())
        #expect(initial != changed)
        let after = try await store.graphSourceScope(
            query: query, tagPaths: tags, includeNotes: true, includeMeetings: true,
            ownerIdentities: false, calendar: calendar)
        #expect(after.scope.notes == .only([matching, missingTag]))
        #expect(after.generation != before.generation)
    }

    @Test func onlyFinishedMeetingsAndFinalTranscriptTextMatch() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let instant = try date(1)
        let title = try await store.insertMeeting(title: "Sycamore title", createdAt: instant)
        let transcript = try await store.insertMeeting(title: "Final transcript", createdAt: instant)
        let liveOnly = try await store.insertMeeting(title: "Live transcript", createdAt: instant)
        let processing = try await store.insertMeeting(title: "Sycamore processing", createdAt: instant)
        let trashed = try await store.insertMeeting(title: "Sycamore trashed", createdAt: instant)
        for id in [title, transcript, liveOnly, trashed] { try await store.setMeetingState(id: id, .done) }
        try await store.setMeetingState(id: processing, .processing)
        _ = try await store.trashMeeting(id: trashed, at: instant)
        let draft = MeetingSegmentDraft(startMs: 0, endMs: 100, text: "sycamore")
        try await store.insertLiveSegments(meetingID: liveOnly, track: .others, segments: [draft], onSpeakers: false)
        let remaining = MeetingSegmentDraft(startMs: 10_000, endMs: 10_500, text: "birch remains")
        try await store.replaceSegments(
            meetingID: transcript, track: .others, with: [draft, remaining], engine: "test", ms: 1)
        let result = try await store.graphSourceScope(
            query: "sycamore", tagPaths: [], includeNotes: false, includeMeetings: true,
            ownerIdentities: false, calendar: calendar)
        #expect(result.scope == GraphEvidenceScope(notes: .only([]), meetings: .only([title, transcript])))

        let removed = try #require(try await store.meetingSegments(id: transcript).first { $0.startMs == 0 })
        try await store.redactMeetingSegment(meetingID: transcript, segmentID: removed.id)
        let redacted = try await store.graphSourceScope(
            query: "sycamore", tagPaths: [], includeNotes: false, includeMeetings: true,
            ownerIdentities: false, calendar: calendar)
        #expect(redacted.scope.meetings == .only([title]))
        #expect(redacted.generation != result.generation)
        let preserved = try await store.graphSourceScope(
            query: "birch", tagPaths: [], includeNotes: false, includeMeetings: true,
            ownerIdentities: false, calendar: calendar)
        #expect(preserved.scope.meetings == .only([transcript]))
    }

    @Test func unrestrictedScopeHonorsKindsAndInvalidQueriesFailClosed() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let result = try await store.graphSourceScope(
            query: " \n", tagPaths: [], includeNotes: false, includeMeetings: true,
            ownerIdentities: false, calendar: calendar)
        #expect(result.scope == GraphEvidenceScope(notes: .only([]), meetings: .all))
        let syntax = "type:dictation"
        let problems = SearchQuery.parse(syntax, visibleKinds: [.note, .meeting]).problems
        #expect(!problems.isEmpty)
        await #expect(throws: GraphSourceScopeError.invalidQuery(problems)) {
            try await store.graphSourceScope(
                query: syntax, tagPaths: [], includeNotes: true, includeMeetings: true,
                ownerIdentities: false, calendar: calendar)
        }
        let punctuation = try await store.graphSourceScope(
            query: "...", tagPaths: [], includeNotes: true, includeMeetings: true,
            ownerIdentities: false, calendar: calendar)
        #expect(punctuation.scope == GraphEvidenceScope(notes: .only([]), meetings: .only([])))
    }

    @Test func cancelledRequestReturnsNoScope() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let calendar = self.calendar
        let request = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await store.graphSourceScope(
                query: "cedar", tagPaths: [], includeNotes: true, includeMeetings: true,
                ownerIdentities: false, calendar: calendar)
        }
        await #expect(throws: CancellationError.self) { try await request.value }
    }
}
