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

    private func line(
        _ kind: String, _ text: String, _ refs: [Int], owner: String? = nil, heading: String = "Plan"
    ) throws -> MeetingSummaryReply {
        let extra = kind == "action" ? "\"owner\":\(owner.map { "\"\($0)\"" } ?? "null"),\"due\":null," : ""
        let heading = kind == "topic" ? "\"heading\":\"\(heading)\"," : ""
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

    private static let everyone = [jon, two, three, cameron]

    /// Jon is asked by name and another voice says yes, one without a name or one nobody could place: the task is not
    /// Jon Park's, and nobody can say whose it is.
    @Test(arguments: ["b", nil] as [String?])
    func aTaskAnotherVoiceTakesIsNotGivenToThePersonAsked(_ voice: String?) throws {
        let drafted = turns(
            [
                ("a", "Good morning everyone."), ("d", "Jon, could you draft the harbor budget?"),
                (voice, "Sure, I'll draft it tonight."), ("a", "Thanks, that helps a lot."),
            ], Self.everyone)
        let booked = turns(
            [
                ("a", "Good morning everyone."), ("me", "Jon, can you book the harbor venue?"),
                (voice, "I'll book the harbor venue."), ("a", "Great."),
            ], Self.everyone)
        let short = turns(
            [
                ("a", "Good morning everyone."), ("d", "Jon, could you draft the harbor budget?"),
                (voice, "Sure, no problem."),
            ], Self.everyone)
        for refs in [[2, 3], [2], [3]] {
            #expect(try owner(of: "Draft the harbor budget", refs, in: drafted) == "nobody", "\(refs)")
            #expect(try owner(of: "Book the harbor venue", refs, in: booked) == "nobody", "\(refs)")
        }
        #expect(try owner(of: "Draft the harbor budget", [2, 3], in: short) == "nobody")
        #expect(try owner(of: "Draft the harbor budget", [2, 3], in: drafted, proposed: "Jon Park") == "nobody")
        // No sentence says so either.
        for said in [drafted, short] {
            for name in ["Jon", "Jon Park"] {
                let claim = try line("topic", "\(name) will draft the harbor budget.", [2, 3])
                #expect(check(said).lines(claim).kept.isEmpty, "\(name)")
            }
        }
    }

    /// The same request, taken by somebody whose name is known: it is theirs, and "Jon" does not stand for them.
    @Test func aTaskAnotherNamedPersonTakesIsTheirs() throws {
        let said = turns(
            [
                ("a", "Good morning everyone."), ("b", "Jon, could you draft the harbor budget?"),
                ("d", "Sure, I'll draft it tonight."),
            ], Self.everyone)
        #expect(try owner(of: "Draft the harbor budget", [2, 3], in: said) == "Cameron")
        func isKept(_ text: String) throws -> Bool {
            !check(said).lines(try line("topic", text, [2, 3])).kept.isEmpty
        }
        #expect(try isKept("Cameron will draft the harbor budget."))
        #expect(try !isKept("Jon will draft the harbor budget."), "Cameron took it")
    }

    /// A long meeting is checked in parts: a speaker heard only in an earlier one is still there.
    @Test func aSpeakerHeardOnlyBeforeThisPartIsStillThere() async throws {
        let crates: Talk = (1...8).map {
            ("a", "Topic number \($0) covers shipping crates to harbor station \($0) without delay.")
        }
        let asked: Talk = [
            ("d", "Jon, could you draft the harbor budget?"), ("b", "Sure, I'll draft it tonight."),
            ("me", "Jon will order the lunch boxes."),
        ]
        let rest: Talk = (1...5).map { ("d", "The gate at station \($0) opens early.") }
        let said = turns(crates + asked + rest, Self.everyone)
        // The first reply cannot be read, so each half of the meeting is asked about alone.
        let output = try await MeetingSummaryWriter { messages, _ in
            let prompt = messages.last?.content ?? ""
            let text =
                if messages.first?.content == MeetingSummaryPrompt.reviewSystem {
                    (1...4).map { "{\"note\":\($0),\"ok\":true}" }.joined(separator: "\n")
                } else if prompt.contains("[16]") {
                    "not json"
                } else if prompt.contains("[1] Cameron: Jon, could you") {
                    """
                    {"kind":"action","text":"Draft the harbor budget","owner":"Jon","due":null,"refs":[1,2]}
                    {"kind":"action","text":"Order the lunch boxes","owner":"Jon","due":null,"refs":[3]}
                    """
                } else {
                    "{\"kind\":\"overview\",\"text\":\"Shipping crates to harbor station\",\"refs\":[1]}"
                }
            return LLMResult(text: text, finish: .stop, stats: LLMStats(modelID: "m"))
        }.write(
            .init(
                turns: said, title: nil, startedAt: .distantPast, language: "en",
                calendar: .init(identifier: .gregorian)), template: .general)
        let tasks = output.lines.filter { $0.kind == .action }
        #expect(tasks.map(\.text) == ["Draft the harbor budget", "Order the lunch boxes"])
        #expect(tasks.map(\.owner) == [nil, "Jon Park"])
    }

    /// People on one track are told apart where an answer, a doubt or an "it" depends on who speaks.
    @Test func peopleOfOneTrackAnswerEachOther() throws {
        let offered = turns(
            [("a", "I could draft the harbor budget."), ("d", "Yes, that would be great.")], Self.everyone)
        #expect(try owner(of: "Draft the harbor budget", [1, 2], in: offered) == "Jon Park")
        let doubted = turns(
            [("d", "Jon will draft the harbor budget."), ("b", "I'm not sure.")], Self.everyone)
        #expect(try owner(of: "Draft the harbor budget", [1, 2], in: doubted) == "nobody")
        // Somebody else spoke in between, so "it" may be something newer.
        let between = turns(
            [
                ("d", "The harbor budget is late."), ("b", "The weather is lovely today."),
                ("a", "I'll draft it tonight."),
            ], Self.everyone)
        #expect(try owner(of: "Draft the harbor budget", [1, 3], in: between) == "nobody")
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
        // Jon Park speaks of another Jon.
        let other = turns([("a", "Jon will draft the harbor budget."), ("d", "Good.")], [Self.jon, Self.cameron])
        #expect(try owner(of: "Draft the harbor budget", [1], in: other) == "Jon")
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

    /// Nobody says "Speaker 2" aloud, so only that speaker's own words show what they did, and a name that nobody said
    /// needs that person's own line.
    @Test func aLabelStandsForItsOwnLinesOnly() throws {
        let said = turns(
            [
                ("b", "The crates at the harbor gate are late."),
                ("a", "The speaker ordered the crates at the harbor gate."),
                ("b", "I counted the harbor permits."), ("c", "The harbor permits are heavy."),
                ("a", "I signed it."),
            ], Self.everyone)
        func isKept(_ text: String, _ refs: [Int], heading: String = "Plan") throws -> Bool {
            !check(said).lines(try line("topic", text, refs, heading: heading)).kept.isEmpty
        }
        #expect(try !isKept("Speaker 2 ordered the crates at the harbor gate.", [1]), "Jon spoke of a speaker")
        #expect(try isKept("The harbor permits were counted by Speaker 2.", [3]))
        #expect(try !isKept("The harbor permits were counted by Speaker 3.", [3, 4]), "Speaker 2 counted them")
        #expect(try isKept("Jon Park signed it.", [5]), "his own line does not say his name")
        #expect(try isKept("Jon Park signed it.", [5], heading: "Jon signed"))
    }

    /// In a language whose promises Halo cannot read, the cited line is the only proof of who spoke.
    @Test func aLabelNeedsItsOwnLineInEveryLanguage() throws {
        let said = turns(
            [("a", "I found more time for the harbor permits."), ("b", "The gate is late.")], [Self.jon, Self.two])
        let check = MeetingSummaryCheck(
            turns: said, startedAt: .distantPast, isEnglish: false, calendar: .init(identifier: .gregorian))
        let text = "found more time for the harbor permits."
        #expect(check.lines(try line("topic", "Speaker 2 \(text)", [1])).kept.isEmpty)
        #expect(check.lines(try line("topic", "Jon Park \(text)", [1])).kept.count == 1)
    }

    /// A number in somebody's name is no number that was said.
    @Test func aNumberInANameProvesNothing() throws {
        let room = Speaker(id: "a", track: .others, ordinal: 1, name: "Room 5")
        let said = turns([("a", "I ordered more chairs."), ("b", "Good.")], [room, Self.two])
        #expect(said[0].speaker == "Room 5")
        #expect(check(said).lines(try line("topic", "Room 5 ordered 5 chairs.", [1])).kept.isEmpty)
    }

    /// "My assistant", said by another voice right after Jon's name, is not Jon's assistant.
    @Test func whatAnotherVoiceCallsTheirsIsNotThePersonsAsked() throws {
        func isKept(_ voice: String?, _ speakers: [Speaker]) throws -> Bool {
            let said = turns(
                [
                    ("me", "Jon, who prints the harbor badges?"),
                    (voice, "My assistant prints the harbor badges every spring."), ("a", "Good morning."),
                ], speakers)
            return !check(said).lines(try line("topic", "Jon's assistant prints the harbor badges.", [2])).kept.isEmpty
        }
        #expect(try isKept("a", Self.everyone), "Jon said it")
        #expect(try !isKept("b", Self.everyone))
        #expect(try !isKept(nil, Self.everyone))
        #expect(try !isKept("d", Self.everyone))
        // Nobody here is called Jon: the voice without a name may be his.
        #expect(try isKept("b", [Self.two, Self.cameron]))
        #expect(try !isKept("d", [Self.two, Self.cameron]))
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
