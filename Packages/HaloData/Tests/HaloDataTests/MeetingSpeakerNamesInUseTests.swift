import CryptoKit
import Foundation
import GRDB
import HaloCore
import Testing

@testable import HaloData

/// A speaker's name in summaries and Ask (add-meeting-speakers slice 3, tasks 3.1 and 3.3).
@Suite struct MeetingSpeakerNamesInUseTests {
    let start = Date(timeIntervalSince1970: 1_800_000_000)

    /// A finished call: the owner speaks first, then one line per speaker, the last line placed with nobody.
    private func call(_ store: LocalStore) async throws -> (id: String, speakers: [String]) {
        let id = try await finishedMeeting(store, at: start, seconds: 8, state: .processing)
        try await store.replaceSegments(
            meetingID: id, track: .me, with: [.init(startMs: 0, endMs: 900, text: "What about the harbor budget?")],
            engine: "ultra", ms: 1)
        try await store.replaceSegments(
            meetingID: id, track: .others,
            with: [
                .init(startMs: 1_000, endMs: 1_900, text: "The budget is ten dollars.", speaker: 0),
                .init(startMs: 2_000, endMs: 2_900, text: "The budget needs a second look.", speaker: 1),
                .init(startMs: 3_000, endMs: 3_900, text: "The budget moves to Friday.", speaker: 1),
                .init(startMs: 4_000, endMs: 4_900, text: "Bye."),
            ], engine: "ultra", ms: 1)
        try await store.setMeetingState(id: id, .done)
        return (id, try await store.meetingSpeakers(id: id).map(\.id))
    }

    private func drain(_ store: LocalStore) async throws {
        for _ in 0..<32 {
            if try await store.advanceRetrievalBackfill(mayProceed: { true }) == .idle { return }
        }
        Issue.record("Retrieval fixture did not drain")
    }

    private func draft(_ input: MeetingSummaryInput) -> MeetingSummaryDraft {
        MeetingSummaryDraft(
            template: "general", modelID: "test-model", milliseconds: 1, droppedLines: 0,
            lines: [.init(kind: .topic, heading: "Budget", text: "Ten dollars", segmentIDs: [input.segments[1].id])])
    }

    @Test func aSummaryReadsWhoSaidEachLine() async throws {
        try await withIndexedStore { store, _ in
            let meeting = try await call(store)
            let jon = try await store.createGraphIdentity(kind: .person, displayName: "Jon", at: start).identity
            try await store.linkMeetingSpeaker(
                meetingID: meeting.id, speakerID: meeting.speakers[0], person: jon.id, at: start)
            let turns = try #require(try await store.meetingSummaryInput(id: meeting.id)).turns
            #expect(turns.map(\.speakerLabel) == ["Me", "Jon", "Speaker 2", "Speaker 2", "Others"])
            #expect(turns.map(\.speaker) == [nil, "Jon", nil, nil, nil])
            #expect(
                turns.map(\.speakerID) == [nil, meeting.speakers[0], meeting.speakers[1], meeting.speakers[1], nil])
            #expect(turns.map(\.isMe) == [true, false, false, false, false])
        }
    }

    /// Every correction makes a summary being written conflict and a stored one stale; its Undo makes it current again.
    @Test func aCorrectionOffersANewSummary() async throws {
        try await withIndexedStore { store, _ in
            let meeting = try await call(store)
            let (id, speakers) = meeting
            let jon = try await store.createGraphIdentity(kind: .person, displayName: "Jon", at: start).identity
            let input = try #require(try await store.meetingSummaryInput(id: id))
            try await store.saveMeetingSummary(draft(input), for: input, at: start)
            let last = try #require(input.segments.last).id
            func isStale() async throws -> Bool? { try await store.meetingSummary(meetingID: id)?.isStale }
            #expect(try await isStale() == false)
            let corrections: [(String, () async throws -> String?)] = [
                (
                    "name",
                    { try await store.nameMeetingSpeakers(meetingID: id, names: [speakers[0]: "Jon"], at: start) }
                ),
                (
                    "link",
                    {
                        try await store.linkMeetingSpeaker(
                            meetingID: id, speakerID: speakers[0], person: jon.id, at: start)
                    }
                ),
                (
                    "join",
                    {
                        try await store.mergeMeetingSpeaker(
                            meetingID: id, speakerID: speakers[1], into: speakers[0], at: start)
                    }
                ),
                (
                    "move",
                    {
                        try await store.moveMeetingLines(
                            meetingID: id, segmentIDs: [last], to: .speaker(speakers[0]), at: start)?.changeSet
                    }
                ),
            ]
            for (name, correct) in corrections {
                let set = try #require(try await correct(), "\(name)")
                #expect(try await isStale() == true, "\(name)")
                await #expect(throws: StoreError.conflict, "\(name)") {
                    try await store.saveMeetingSummary(draft(input), for: input, at: start)
                }
                _ = try await store.undoChangeSet(set)
                #expect(try await isStale() == false, "\(name)")
            }
            // A person renamed in People changes the name in the transcript too.
            try await store.linkMeetingSpeaker(meetingID: id, speakerID: speakers[0], person: jon.id, at: start)
            let linked = try #require(try await store.meetingSummaryInput(id: id))
            try await store.saveMeetingSummary(draft(linked), for: linked, at: start)
            _ = try await store.renameGraphIdentity(
                id: jon.id, expectedRevision: jon.revision, to: "Cameron", at: start)
            #expect(try await isStale() == true)
        }
    }

    /// Two people with one name are two people: a line that moves between them reads the same and has another owner.
    @Test func aMoveBetweenTwoPeopleWithOneNameOffersANewSummary() async throws {
        try await withIndexedStore { store, _ in
            let (id, speakers) = try await call(store)
            try await store.nameMeetingSpeakers(
                meetingID: id, names: [speakers[0]: "Jon", speakers[1]: "Jon"], at: start)
            let input = try #require(try await store.meetingSummaryInput(id: id))
            try await store.saveMeetingSummary(draft(input), for: input, at: start)
            let line = try #require(input.segments.first { $0.speakerID == speakers[1] }).id
            _ = try await store.moveMeetingLines(
                meetingID: id, segmentIDs: [line], to: .speaker(speakers[0]), at: start)
            let moved = try #require(try await store.meetingSummaryInput(id: id))
            #expect(moved.turns.map(\.speakerLabel) == input.turns.map(\.speakerLabel))
            #expect(try await store.meetingSummary(meetingID: id)?.isStale == true)
        }
    }

    /// Summaries written before Halo could tell people apart must not all turn stale: without speakers the key is the
    /// one it always was, written out here as it was then.
    @Test func withoutSpeakersTheKeyStaysAsItWas() async throws {
        try await withIndexedStore { store, _ in
            let id = try await finishedMeeting(store, at: start, seconds: 2, state: .processing)
            try await store.replaceSegments(
                meetingID: id, track: .others, with: [.init(startMs: 0, endMs: 900, text: "Good morning.")],
                engine: "ultra", ms: 1)
            try await store.setMeetingState(id: id, .done)
            _ = try await store.renameOthersSpeaker(id: id, label: "Jon", at: start)
            let input = try #require(try await store.meetingSummaryInput(id: id))
            var hash = SHA256()
            for text in ["Jon"] + input.segments.flatMap({ [$0.id, $0.text, $0.taint.rawValue] }) {
                hash.update(data: Data("\(text.utf8.count):".utf8))
                hash.update(data: Data(text.utf8))
            }
            #expect(input.transcriptKey == hash.finalize().map { String(format: "%02x", $0) }.joined())
            #expect(input.turns.map(\.speaker) == ["Jon"] && input.turns.map(\.speakerID) == [nil])
        }
    }

    // MARK: Ask

    @Test func askReadsTheTranscriptAsThePageLabelsIt() async throws {
        try await withIndexedStore { store, _ in
            let (id, speakers) = try await call(store)
            func text() async throws -> String? { try await store.askMeetingTranscript(id: id)?.labelledText }
            #expect(
                try await text() == """
                    Me: What about the harbor budget?
                    Speaker 1: The budget is ten dollars.
                    Speaker 2: The budget needs a second look. The budget moves to Friday.
                    Others: Bye.
                    """)
            try await store.nameMeetingSpeakers(meetingID: id, names: [speakers[0]: "Jon"], at: start)
            #expect(try await text()?.contains("\nJon: The budget is ten dollars.\nSpeaker 2: ") == true)
            // A joined speaker has one label, and its lines one turn.
            try await store.mergeMeetingSpeaker(
                meetingID: id, speakerID: speakers[1], into: speakers[0], at: start)
            #expect(
                try await text() == """
                    Me: What about the harbor budget?
                    Jon: The budget is ten dollars. The budget needs a second look. The budget moves to Friday.
                    Others: Bye.
                    """)
        }
    }

    /// Search over the index finds words alone; the passage a model reads still says who said them, with the names of
    /// now, and a citation quotes only the words.
    @Test func anIndexedPassageSaysWhoSaidIt() async throws {
        try await withIndexedStore { store, _ in
            let (id, speakers) = try await call(store)
            try await drain(store)
            let query = RetrievalLexicalQuery(
                query: .init(terms: [.init(text: "budget")]), notes: .none, meetings: true)
            func passage() async throws -> RetrievalPassage {
                try #require(
                    try await store.retrievalLexicalPage(query).passages.first { $0.text.contains("ten dollars") })
            }
            let words = "The budget is ten dollars. The budget needs a second look. The budget moves to Friday. Bye."
            var found = try await passage()
            #expect(found.text == words)
            #expect(
                found.labelledText == """
                    Speaker 1: The budget is ten dollars.
                    Speaker 2: The budget needs a second look. The budget moves to Friday.
                    Others: Bye.
                    """)
            // Named after it was indexed, with nothing indexed again.
            try await store.nameMeetingSpeakers(meetingID: id, names: [speakers[0]: "Jon"], at: start)
            found = try await passage()
            #expect(found.labelledText.hasPrefix("Jon: The budget is ten dollars.\nSpeaker 2: "))
            #expect(found.askSource(number: 1).excerpt == words)
            // A part of it keeps the label of the turn it starts in.
            let start = ("The budget is ten dollars. The " as NSString).length
            let part = try #require(found.excerpt(in: start..<(start + 27)))
            #expect(part.labelledText == "Speaker 2: budget needs a second look.")
            #expect(part.text == "budget needs a second look.")
            // A name has no limit, a label in a passage does.
            try await store.nameMeetingSpeakers(
                meetingID: id, names: [speakers[0]: String(repeating: "Jon ", count: 40) + "Park"], at: self.start)
            let long = try #require(try await passage().labelledText.split(separator: ":").first)
            #expect(long.count == 60 && long.hasPrefix("Jon Jon "))
        }
    }

    @Test func aPassageOfAMeetingWithoutSpeakersStaysItsWords() async throws {
        try await withIndexedStore { store, _ in
            let id = try await finishedMeeting(store, at: start, seconds: 2, state: .processing)
            try await store.replaceSegments(
                meetingID: id, track: .others, with: [.init(startMs: 0, endMs: 900, text: "The budget is ten.")],
                engine: "ultra", ms: 1)
            try await store.setMeetingState(id: id, .done)
            _ = try await store.renameOthersSpeaker(id: id, label: "Jon", at: start)
            #expect(try await store.askMeetingTranscript(id: id)?.labelledText == "Jon: The budget is ten.")
            try await drain(store)
            let query = RetrievalLexicalQuery(
                query: .init(terms: [.init(text: "budget")]), notes: .none, meetings: true)
            let passage = try #require(try await store.retrievalLexicalPage(query).passages.first)
            #expect(passage.labelledText == passage.text)
        }
    }
}
