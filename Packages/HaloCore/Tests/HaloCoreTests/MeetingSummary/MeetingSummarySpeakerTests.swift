import Foundation
import Testing

@testable import HaloCore

/// Summaries of a meeting whose people were told apart (add-meeting-speakers slice 3, tasks 3.1 and 3.2).
@Suite struct MeetingSummarySpeakerTests {
    typealias Speaker = MeetingSpeakerNames.Speaker
    /// The speaker's id, or nil for a line nobody could place; "me" is the owner's own side of a call.
    typealias Talk = [(String?, String)]

    private static let jon = Speaker(id: "a", track: .others, ordinal: 1, name: "Jon Park")
    private static let two = Speaker(id: "b", track: .others, ordinal: 2)
    private static let three = Speaker(id: "c", track: .others, ordinal: 3)
    private static let cameron = Speaker(id: "d", track: .others, ordinal: 4, personName: "Cameron")

    private func turns(
        _ talk: Talk, _ speakers: [Speaker], inPerson: Bool = false, callLabel: String? = nil
    ) -> [MeetingSummaryTurn] {
        talk.enumerated().map { index, line in
            MeetingSummaryTurn(
                id: "s\(index + 1)", track: inPerson || line.0 == "me" ? .me : .others, startMs: index * 5_000,
                endMs: index * 5_000 + 4_000, text: line.1, speakerID: line.0 == "me" ? nil : line.0,
                speakers: speakers, callLabel: callLabel, inPerson: inPerson)
        }
    }

    /// The people of a call as those of a room.
    private func inTheRoom(_ speakers: [Speaker]) -> [Speaker] {
        speakers.map { speaker in
            var speaker = speaker
            speaker.track = .me
            return speaker
        }
    }

    private func check(_ turns: [MeetingSummaryTurn]) -> MeetingSummaryCheck {
        MeetingSummaryCheck(
            turns: turns, startedAt: .distantPast, isEnglish: true, calendar: .init(identifier: .gregorian))
    }

    private func line(_ kind: String, _ text: String, _ refs: [Int], owner: String? = nil) throws -> MeetingSummaryReply
    {
        let extra = kind == "action" ? "\"owner\":\(owner.map { "\"\($0)\"" } ?? "null"),\"due\":null," : ""
        let heading = kind == "topic" ? "\"heading\":\"Plan\"," : ""
        return try #require(
            MeetingSummaryReply("{\"kind\":\"\(kind)\",\(heading)\"text\":\"\(text)\",\(extra)\"refs\":\(refs)}"))
    }

    /// The task as kept: nil when it was dropped, "nobody" without an owner.
    private func owner(
        of task: String, _ refs: [Int], in turns: [MeetingSummaryTurn], proposed: String? = nil
    ) throws -> String? {
        let kept = check(turns).lines(try line("action", task, refs, owner: proposed)).kept
        return kept.first.map { $0.owner ?? "nobody" }
    }

    // MARK: Whose task it is

    @Test func eachPersonOnTheCallOwnsTheirOwnPromise() throws {
        let said = turns(
            [
                ("a", "I'll send the pricing plan to finance."), ("d", "Good. I'll book the harbor venue."),
                ("me", "And I'll write the invitation."),
            ], [Self.jon, Self.cameron])
        #expect(try owner(of: "Send the pricing plan to finance", [1], in: said) == "Jon Park")
        #expect(try owner(of: "Book the harbor venue", [2], in: said) == "Cameron")
        #expect(try owner(of: "Write the invitation", [3], in: said) == "Me")
    }

    @Test func anUnnamedSpeakerOwnsNothing() throws {
        let asked = turns(
            [("a", "Could you draft the harbor budget for finance?"), ("b", "Sure, I'll draft it.")],
            [Self.jon, Self.two])
        #expect(try owner(of: "Draft the harbor budget for finance", [1, 2], in: asked) == "nobody")
        // An owner the model made up from the label is not taken either, in the field or in the words.
        #expect(
            try owner(of: "Draft the harbor budget for finance", [1, 2], in: asked, proposed: "Speaker 2") == "nobody")
        let kept = check(asked).lines(try line("action", "Speaker 2 to draft the harbor budget", [1, 2])).kept
        #expect(kept.map(\.text) == ["Draft the harbor budget"] && kept.first?.owner == nil)
    }

    /// Two unnamed speakers are two people: one asks, the other takes it on.
    @Test func twoUnnamedSpeakersAreTwoPeople() throws {
        let talk: Talk = [("b", "Could you draft the harbor budget for finance?"), ("c", "Sure, I'll draft it.")]
        let said = turns(talk, [Self.two, Self.three])
        #expect(try owner(of: "Draft the harbor budget for finance", [1, 2], in: said) == "nobody")
        let found = MeetingCommitments(turns: said).commitment(to: .init("Draft the harbor budget"), near: [0])
        #expect(found?.party == .others(id: "c", name: nil))
        // One person who goes on talking answers nobody.
        let alone = turns([("b", talk[0].1), ("b", "Sure, that would help.")], [Self.two, Self.three])
        #expect(
            MeetingCommitments(turns: alone).commitment(to: .init("Draft the harbor budget"), near: [0])?.answer == nil)
    }

    @Test func aRequestAndItsAnswerNameOnePerson() throws {
        // Asked by first name, taken by the speaker with that name: the owner is their whole name.
        let taken = turns(
            [("d", "Jon, could you draft the harbor budget?"), ("a", "Yes, I'll draft it tonight.")],
            [Self.jon, Self.cameron])
        #expect(try owner(of: "Draft the harbor budget", [1, 2], in: taken) == "Jon Park")
        // Not answered, it still names the one speaker called Jon.
        let open = turns([("d", "Jon will draft the harbor budget.")], [Self.jon, Self.cameron])
        #expect(try owner(of: "Draft the harbor budget", [1], in: taken + open) == "Jon Park")
        // Somebody whose voice has no name yet answers to the name that was used.
        let unnamed = turns(
            [("d", "Jon, could you draft the harbor budget?"), ("b", "Yes, I'll draft it tonight.")],
            [Self.two, Self.cameron])
        #expect(try owner(of: "Draft the harbor budget", [1, 2], in: unnamed) == "Jon")
    }

    @Test func twoPeopleWithOneFirstNameStayApart() throws {
        let rivera = Speaker(id: "r", track: .others, ordinal: 5, name: "Jon Rivera")
        let said = turns(
            [
                ("a", "I'll send the pricing plan to finance."), ("r", "I'll book the harbor venue."),
                ("me", "Jon will order the lunch boxes."),
            ], [Self.jon, rivera])
        #expect(try owner(of: "Send the pricing plan to finance", [1], in: said) == "Jon Park")
        #expect(try owner(of: "Book the harbor venue", [2], in: said) == "Jon Rivera")
        #expect(try owner(of: "Order the lunch boxes", [3], in: said) == "Jon", "nobody can say which one")
    }

    /// The microphone hears everyone in a room, so its track is not the owner's own voice once they were told apart.
    @Test func inARoomAPromiseBelongsToWhoeverSpeaks() throws {
        var me = Self.two
        me.isOwner = true
        let speakers = inTheRoom([Self.jon, me, Self.three])
        let said = turns(
            [
                ("a", "I'll send the pricing plan to finance."), ("b", "I'll book the harbor venue."),
                ("c", "I'll order the lunch boxes."), (nil, "I'll print the badges."),
            ], speakers, inPerson: true)
        #expect(said.map(\.speakerLabel) == ["Jon Park", "Me", "Speaker 3", "In the room"])
        #expect(said.map(\.isMe) == [false, true, false, false])
        #expect(try owner(of: "Send the pricing plan to finance", [1], in: said) == "Jon Park")
        #expect(try owner(of: "Book the harbor venue", [2], in: said) == "Me")
        #expect(try owner(of: "Order the lunch boxes", [3], in: said) == "nobody")
        #expect(try owner(of: "Print the badges", [4], in: said) == "nobody")
        // One person asks and another answers, on the one track of a room.
        let asked = turns(
            [("a", "Could you book the harbor venue?"), ("b", "Sure, I'll book it.")], speakers, inPerson: true)
        #expect(try owner(of: "Book the harbor venue", [1, 2], in: asked) == "Me")
    }

    // MARK: Sentences about people

    @Test func aSentenceNamesAPersonOnlyFromTheirOwnWords() throws {
        let said = turns(
            [
                ("a", "I found more time for the harbor permits."), ("b", "We lost two crates at the harbor gate."),
                ("a", "I'll call the harbor office."), ("b", "Jon Park, I'll order the lunch boxes."),
            ], [Self.jon, Self.two])
        func isKept(_ text: String, _ refs: [Int]) throws -> Bool {
            !check(said).lines(try line("topic", text, refs)).kept.isEmpty
        }
        #expect(try isKept("Jon Park found more time for the harbor permits.", [1]))
        #expect(try isKept("Speaker 2 lost two crates at the harbor gate.", [2]))
        #expect(try !isKept("Speaker 2 found more time for the harbor permits.", [1]), "Jon said that")
        #expect(try !isKept("Jon Park lost two crates at the harbor gate.", [2]))
        #expect(try !isKept("Speaker 9 lost two crates at the harbor gate.", [2]), "nobody here is Speaker 9")
        #expect(try !isKept("Speaker 2 will call the harbor office.", [3]))
        #expect(try isKept("Jon Park will call the harbor office.", [3]))
        #expect(try isKept("Speaker 2 will order the lunch boxes.", [4]))
        #expect(try !isKept("Jon Park will order the lunch boxes.", [4]), "Speaker 2 promised that")
        let commitments = MeetingCommitments(turns: said)
        #expect(commitments.promisesWork("Speaker 2 will call the harbor office."))
        #expect(!commitments.promisesWork("The gate will open late."))
    }

    // MARK: What the model reads

    @Test func thePromptCallsEveryoneAsTheTranscriptDoes() throws {
        let said = turns(
            [("a", "Good morning."), ("b", "Hello."), ("me", "Hi both."), (nil, "Shall we?")], [Self.jon, Self.two])
        let messages = MeetingSummaryPrompt.messages(turns: said, title: nil, template: .general, part: nil)
        #expect(
            messages[1].content.hasSuffix(
                "[1] Jon Park: Good morning.\n[2] Speaker 2: Hello.\n[3] Me: Hi both.\n[4] Others: Shall we?"))
        #expect(messages[0].content.contains("never \"Speaker\" with a number"))
        let review = MeetingSummaryPrompt.reviewMessages([
            .init(line: .init(kind: .topic, heading: "Start", text: "A greeting", segmentIDs: ["s2"]), turns: said)
        ])
        #expect(review[1].content.contains("- Jon Park: Good morning.\n> Speaker 2: Hello.\n- Me: Hi both."))
    }

    /// Every line repeats its label, so a very long name is cut, and what it takes counts for the size of a part.
    @Test func aLongNameDoesNotFloodThePrompt() {
        let long = Speaker(
            id: "a", track: .others, ordinal: 1, name: String(repeating: "Jon ", count: 500) + "\u{2028}Park")
        let said = turns(Array(repeating: ("a", "Short words here."), count: 600), [long])
        #expect(said[0].promptLabel.count == 60)
        let prompt = MeetingSummaryPrompt.transcript(said)
        #expect(prompt.split(separator: "\n").count == 600)
        let parts = MeetingSummaryWriter.parts(said)
        #expect(parts.count > 2, "\(parts.count)")
        #expect(
            parts.allSatisfy {
                MeetingSummaryPrompt.transcript($0).count < MeetingSummaryWriter.partCharacters * 5 / 4
            })
    }

    // MARK: Without speakers nothing changes

    @Test func aMeetingWithoutSpeakersReadsAsBefore() {
        let talk: Talk = [("me", "I'll send it."), (nil, "Thanks.")]
        let plain = [
            MeetingSummaryTurn(id: "s1", track: .me, startMs: 0, endMs: 4_000, text: "I'll send it."),
            MeetingSummaryTurn(id: "s2", track: .others, startMs: 5_000, endMs: 9_000, text: "Thanks."),
        ]
        #expect(turns(talk, []) == plain)
        #expect(
            plain.map(\.speakerLabel) == ["Me", "Others"] && plain.map(\.party) == [.me, .others(id: nil, name: nil)])
        #expect(
            MeetingSummaryPrompt.messages(turns: plain, title: nil, template: .general, part: nil)[0].content
                == MeetingSummaryPrompt.system)
        #expect(!MeetingSummaryPrompt.system.contains("Speaker"))
        // The renamed call audio is a name; one speaker found and not named reads as the track does.
        #expect(turns(talk, [], callLabel: " Jon ").map(\.speaker) == [nil, "Jon"])
        #expect(turns(talk, [], callLabel: " ") == plain)
        #expect(turns([("me", "I'll send it."), ("b", "Thanks.")], [Self.two]) == plain)
        // A room whose people were not told apart: its lines count as the owner's, as before.
        let room = turns([(nil, "I'll send it.")], [], inPerson: true)
        #expect(room.map(\.speakerLabel) == ["Me"] && room.map(\.isMe) == [true])
    }

    @Test func aJoinedSpeakerIsOnePerson() {
        var joined = Self.two
        joined.mergedInto = "a"
        let said = turns([("a", "One."), ("b", "Two.")], [Self.jon, joined])
        #expect(said.map(\.speakerID) == ["a", "a"] && said.map(\.speaker) == ["Jon Park", "Jon Park"])
        #expect(said[0].party == said[1].party)
    }
}
