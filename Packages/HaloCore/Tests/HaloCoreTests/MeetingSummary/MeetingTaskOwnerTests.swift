import Foundation
import Testing

@testable import HaloCore

/// Whose a task is after a request or "Jon will do it", as tables of short talks (add-meeting-speakers design, "The owner
/// rules"). Every sentence is a line of its own, as `MeetingSegmenter` cuts them. A row reads
/// "S3: Jon, could you ...? / Cameron: Okay. / Cameron: I'm on it.", and "?" is a line nobody could place. "nobody" is a task
/// kept without an owner, "dropped" one that is not kept.
@Suite struct MeetingTaskOwnerTests {
    struct Row: CustomTestStringConvertible, Sendable {
        let talk: String
        /// Whose "Draft the harbor budget" is.
        let budget: String
        /// Whose "Book the venue" is, where the talk has it.
        var venue: String?
        var testDescription: String { talk }

        init(_ talk: String, _ budget: String, venue: String? = nil) {
            (self.talk, self.budget, self.venue) = (talk, budget, venue)
        }
    }

    private static let voices: [String: String?] = [
        "Jon": "a", "S2": "b", "S3": "c", "Cameron": "d", "Me": "me", "?": nil,
    ]
    /// Jon and Cameron both say hello before every row, so Halo has heard a speaker of each name.
    private static let everyone: [MeetingSpeakerNames.Speaker] = [
        .init(id: "a", track: .others, ordinal: 1, name: "Jon Park"), .init(id: "b", track: .others, ordinal: 2),
        .init(id: "c", track: .others, ordinal: 3), .init(id: "d", track: .others, ordinal: 4, personName: "Cameron"),
    ]

    private static func turns(_ talk: String, _ speakers: [MeetingSpeakerNames.Speaker]) -> [MeetingSummaryTurn] {
        ("Cameron: Hello. / Jon: Good morning everyone. / " + talk).components(separatedBy: " / ").enumerated().map {
            index, line in
            let parts = line.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            let voice = voices[parts[0]]!
            return MeetingSummaryTurn(
                id: "s\(index + 1)", track: voice == "me" ? .me : .others, startMs: index * 5_000,
                endMs: index * 5_000 + 4_000, text: parts[1], speakerID: voice == "me" ? nil : voice,
                speakers: speakers, callLabel: nil, inPerson: false)
        }
    }

    private static func owner(of task: String, citing words: String, in turns: [MeetingSummaryTurn]) throws -> String {
        let check = MeetingSummaryCheck(
            turns: turns, startedAt: .distantPast, isEnglish: true, calendar: .init(identifier: .gregorian))
        let ref = try #require(turns.firstIndex { $0.text.contains(words) }) + 1
        let reply = try #require(
            MeetingSummaryReply(
                "{\"kind\":\"action\",\"text\":\"\(task)\",\"owner\":null,\"due\":null,\"refs\":[\(ref)]}"))
        return check.lines(reply).kept.first.map { $0.owner ?? "nobody" } ?? "dropped"
    }

    private func check(_ row: Row, _ speakers: [MeetingSpeakerNames.Speaker] = everyone) throws {
        let turns = Self.turns(row.talk, speakers)
        #expect(try Self.owner(of: "Draft the harbor budget", citing: "harbor budget", in: turns) == row.budget)
        if let venue = row.venue {
            #expect(try Self.owner(of: "Book the venue", citing: "book the venue", in: turns) == venue)
        }
    }

    private static let ask = "S3: Jon, could you draft the harbor budget?"

    // MARK: The answer belongs to the nearest request

    @Test(arguments: [
        Row("\(ask) / S3: Cameron, please book the venue. / Cameron: Sure.", "Jon Park", venue: "Cameron"),
        Row("\(ask) / S3: Cameron, please book the venue. / Cameron: Sure. / Jon: Okay.", "Jon Park", venue: "Cameron"),
        Row(
            "\(ask) / S3: Cameron, please book the venue. / Cameron: Sure. / Jon: Will do.", "Jon Park",
            venue: "Cameron"),
        Row(
            "\(ask) / S3: Cameron, please book the venue. / Cameron: Okay. / Jon: Will do.", "Jon Park",
            venue: "Cameron"),
        Row("\(ask) / S3: Cameron, please book the venue. / Cameron: Will do.", "Jon Park", venue: "Cameron"),
        Row("\(ask) / S3: Cameron, please book the venue. / Cameron: I'm on it.", "Jon Park", venue: "Cameron"),
        Row(
            "\(ask) / S3: Cameron, please book the venue. / Cameron: Sure. / Cameron: I'm on it.", "Jon Park",
            venue: "Cameron"),
        Row(
            "\(ask) / S3: Cameron, please book the venue. / Cameron: Sure, I'll book it.", "Jon Park", venue: "Cameron"),
        Row("\(ask) / S3: Cameron, please book the venue. / Cameron: Okay, I'll do it.", "Jon Park", venue: "Cameron"),
        Row("\(ask) / S3: And Cameron, please book the venue. / Cameron: Yes, will do.", "Jon Park", venue: "Cameron"),
        Row(
            "\(ask) / S3: Cameron, you should book the venue. / Cameron: Sure, no problem.", "Jon Park",
            venue: "Cameron"),
        Row("\(ask) / S3: Cameron, could you book the venue? / Cameron: Sure.", "Jon Park", venue: "Cameron"),
        Row("\(ask) / S3: Cameron will book the venue. / Cameron: Yes.", "Jon Park", venue: "Cameron"),
        Row(
            "Me: Jon, could you draft the harbor budget? / Me: Cameron, please book the venue. / Cameron: Sure.",
            "Jon Park", venue: "Cameron"),
        Row(
            "S3: Jon will draft the harbor budget. / S3: Cameron, please book the venue. / Cameron: I'm on it.",
            "Jon Park", venue: "Cameron"),
        Row("\(ask) / S3: Somebody has to book the venue. / Me: I'm on it.", "Jon Park", venue: "Me"),
        // Whichever was asked first: Cameron answers for his own.
        Row("S3: Cameron, please book the venue. / \(ask) / Cameron: I'm on it.", "Jon Park", venue: "Cameron"),
        Row("S3: Cameron, please book the venue. / \(ask) / Cameron: Sure.", "Jon Park", venue: "Cameron"),
        Row("\(ask) / S3: Cameron, please book the venue. / Jon: I'll do it.", "Jon Park", venue: "Cameron"),
        Row("\(ask) / S3: Cameron, please book the venue. / Jon: Sorry, I can't.", "dropped", venue: "Cameron"),
        // A voice without a name answers the last one too.
        Row("\(ask) / S3: Cameron, please book the venue. / S2: I'm on it.", "Jon Park", venue: "nobody"),
        // Both in one sentence.
        Row(
            "S3: Jon, could you draft the harbor budget and Cameron, could you book the venue? / Cameron: Sure.",
            "Jon Park", venue: "Cameron"),
        Row(
            "S3: Jon, could you draft the harbor budget and Cameron, could you book the venue? / S2: I'm on it.",
            "Jon Park", venue: "nobody"),
        // A promise that names the work needs no request.
        Row(
            "\(ask) / S3: Cameron, please book the venue. / Cameron: Sure. / Cameron: I'll draft the harbor budget too.",
            "Cameron", venue: "Cameron"),
        // Nobody was named, so one yes answers for the last.
        Row(
            "S3: Could you draft the harbor budget? / S3: Could you book the venue? / Cameron: Sure.", "nobody",
            venue: "Cameron"),
        Row("S3: Could you draft the harbor budget? / S3: Please send it by Friday. / Cameron: Sure.", "Cameron"),
    ])
    func anAnswerBelongsToOneRequest(row: Row) throws { try check(row) }

    /// The one who asked goes on with something that is no request.
    @Test(arguments: [
        Row("\(ask) / S3: I'll book the venue. / Me: Sure.", "Jon Park", venue: "nobody"),
        Row("\(ask) / S3: I'll book the venue. / Cameron: Sure, no problem.", "Jon Park", venue: "nobody"),
        Row("\(ask) / S3: Let's move the meeting to Friday. / Me: Yes.", "Jon Park"),
        Row("\(ask) / S3: Let's move the meeting to Friday. / Cameron: Sure.", "Jon Park"),
        Row("\(ask) / S3: Is the venue booked? / Cameron: Yes, since Monday.", "Jon Park"),
        // "It" may be the venue.
        Row("\(ask) / S3: Is the venue booked? / Cameron: I'm on it.", "nobody"),
        Row("\(ask) / S3: We also need a venue. / Cameron: I'm on it.", "nobody"),
        // A yes to what was said of the work.
        Row("\(ask) / S3: Finance keeps asking for it. / Cameron: Yes.", "nobody"),
        Row("\(ask) / S3: Finance keeps asking for it. / Cameron: Absolutely.", "nobody"),
        Row("\(ask) / S3: That would help a lot. / Cameron: Definitely.", "nobody"),
        Row("\(ask) / S3: Finance keeps asking for it. / Cameron: Yes. / Jon: Sure.", "Jon Park"),
        Row("\(ask) / S3: Finance keeps asking for it. / Cameron: Yes. / Jon: I'll draft it tonight.", "Jon Park"),
        Row("\(ask) / S3: It is for finance. / Cameron: I'm on it.", "Cameron"),
        Row(
            "\(ask) / S3: It is for finance. / S3: They want it by Friday. / S3: It is urgent. / Cameron: I'm on it.",
            "Cameron"),
        Row("\(ask) / S3: It is for finance. / Jon: Sorry, I can't.", "dropped"),
        Row("\(ask) / S3: And please send it to finance. / Cameron: I'm on it.", "nobody"),
        Row("\(ask) / S3: And please send it to finance. / Cameron: Sure.", "Jon Park"),
        Row("\(ask) / S3: And please send it to finance. / Jon: Sure.", "Jon Park"),
        Row("\(ask) / Cameron: I'm on it. / S3: Thanks, Cameron.", "Cameron"),
        Row("\(ask) / Cameron: I'm on it. / S3: No, Jon should do it.", "nobody"),
        Row("\(ask) / Cameron: I'm on it. / S3: Never mind, we don't need it.", "dropped"),
        Row("\(ask) / S3: No rush. / Jon: Sure.", "Jon Park"),
        Row("\(ask) / S3: No rush. / Jon: Sorry, I can't.", "dropped"),
        Row("\(ask) / S3: Is the venue booked? / Jon: No, not yet.", "Jon Park"),
        Row("\(ask) / S3: It is for finance. / S3: Actually, never mind. / Jon: Okay.", "dropped"),
        Row("Cameron: Jon, could you draft the harbor budget? / Cameron: Actually, leave it with me.", "Cameron"),
        Row("Cameron: Jon, could you draft the harbor budget? / Cameron: Actually, I'll draft it.", "Cameron"),
        Row("Cameron: Jon, could you draft the harbor budget? / Cameron: Jon can't, so I'm on it.", "Cameron"),
        Row("Cameron: Jon, could you draft the harbor budget? / Cameron: Jon can't, he's away.", "nobody"),
        Row("Cameron: Jon, could you draft the harbor budget? / Cameron: Jon, don't worry about finance.", "Jon Park"),
        Row("Cameron: Jon will draft the harbor budget. / Cameron: I'm on it with him.", "Jon Park"),
        Row("Cameron: I could draft the harbor budget. / Jon: Okay, I can do that.", "Jon Park"),
    ])
    func theOneWhoAskedMayGoOn(row: Row) throws { try check(row) }

    // MARK: Agreeing takes nothing

    /// The owner of the Mac is asked by a name Halo does not know, and so is a voice without a name.
    @Test(arguments: [
        ("Yes, please.", "Cameron"), ("Yes, that would help a lot.", "Cameron"), ("Good idea.", "Cameron"),
        ("Yes, Cameron knows the numbers.", "Cameron"), ("Yes, the budget is overdue.", "nobody"),
        ("Yeah, finance keeps asking.", "nobody"), ("Sure.", "nobody"), ("Absolutely.", "nobody"),
        ("I'm on it.", "Jon Park"), ("Okay, I'll draft it tonight.", "Jon Park"),
    ])
    func aNamedVoiceOnlyAgrees(reaction: String, owner: String) throws {
        let speakers = Array(Self.everyone.prefix(3))
        let ask = "S3: Cameron, could you draft the harbor budget?"
        try check(.init("\(ask) / Jon: \(reaction)", owner), speakers)
        if owner == "Cameron" { try check(.init("\(ask) / Jon: \(reaction) / Me: Okay, will do.", owner), speakers) }
        // Asked by that name, the owner and a voice without a name may be Cameron.
        try check(.init("\(ask) / Me: Sure.", "Me"), speakers)
        try check(.init("\(ask) / S2: Sure.", "Cameron"), speakers)
        try check(.init("\(ask) / Me: Okay. / Me: I'm on it.", "Me"), speakers)
    }

    @Test(arguments: [
        Row("\(ask) / Cameron: Sure.", "nobody"),
        Row("\(ask) / Cameron: Okay.", "nobody"),
        Row("\(ask) / Me: Sure, no problem.", "nobody"),
        Row("\(ask) / Cameron: Sure. / Jon: Will do.", "Jon Park"),
        Row("\(ask) / Cameron: Yes. / Cameron: Please.", "Jon Park"),
        Row("\(ask) / Cameron: Yes. / Cameron: That would help a lot.", "Jon Park"),
        Row("\(ask) / Cameron: Great. / Jon: Sure.", "Jon Park"),
        Row("\(ask) / Cameron: Sounds good.", "Jon Park"),
        Row("\(ask) / Cameron: Okay. / Cameron: Next topic.", "Jon Park"),
        Row("\(ask) / Cameron: Okay, I need the numbers first.", "nobody"),
        Row("S3: Jon will draft the harbor budget. / Cameron: Sure.", "Jon Park"),
        Row("S3: Could you draft the harbor budget? / Cameron: Yes, please.", "nobody"),
        Row("S3: Could you draft the harbor budget? / Cameron: Okay, we'll do it.", "Cameron"),
        Row(
            "S3: Could you draft the harbor budget? / S3: It is for finance. / S3: They want it. / Cameron: Sure.",
            "Cameron"),
        // Without a name, a yes that comes four lines later is too far away.
        Row(
            "S3: Could you draft the harbor budget? / S3: It is for finance. / S3: They want it. / S3: It is urgent. / Cameron: Sure.",
            "nobody"),
        // Two people are asked, so the name before "could you" is not the owner.
        Row("S3: Jon and Cameron, could you draft the harbor budget?", "nobody"),
        Row("S3: Jon, Cameron, could you draft the harbor budget?", "nobody"),
        Row("S3: Jon and Cameron, could you draft the harbor budget? / Cameron: I'm on it.", "Cameron"),
        Row("S3: Jon Park, could you draft the harbor budget? / Cameron: Good idea.", "Jon Park"),
    ])
    func aMereYesMovesNothing(row: Row) throws { try check(row) }

    // MARK: Clear words take it

    /// Whoever takes the task says so in two lines or three.
    @Test(arguments: [
        ["Okay.", "I'm on it."], ["Great.", "Leave it with me."], ["Right.", "Consider it done."],
        ["Hmm.", "I'm on it."],
        ["Jon is away this week.", "Leave it with me."], ["Don't worry.", "I'm on it."], ["Okay.", "Will do."],
        ["Okay.", "Great.", "I'm on it."], ["Okay.", "I'll draft it tonight."], ["Okay.", "I'll draft tonight."],
        ["Sure.", "No problem.", "I'll take care of it."],
    ])
    func anAnswerMayRunOverSeveralLines(lines: [String]) throws {
        for given in [Self.ask, "S3: Jon will draft the harbor budget."] {
            for (voice, owner) in [("Cameron", "Cameron"), ("Me", "Me"), ("Jon", "Jon Park"), ("S2", "nobody")] {
                let talk = ([given] + lines.map { "\(voice): \($0)" }).joined(separator: " / ")
                // "Jon is away" is no word of Jon's.
                if voice == "Jon", lines[0].contains("Jon") { continue }
                try check(.init(talk, owner))
            }
        }
    }

    /// The words that take work were said of something else, for somebody else, or are not the speaker's own.
    @Test(arguments: [
        Row("\(ask) / Cameron: The gate is late. / Cameron: I'm on it.", "nobody"),
        Row("\(ask) / Cameron: Next is the invitation. / Cameron: I'll draft it tonight.", "nobody"),
        Row("\(ask) / Cameron: I'll help him draft it.", "nobody"),
        Row("\(ask) / Cameron: I'll remind him to draft it.", "nobody"),
        Row("\(ask) / Cameron: Okay, I'll remind Jon to draft the harbor budget.", "nobody"),
        Row("\(ask) / Cameron: Jon said leave it with me.", "nobody"),
        Row("\(ask) / Cameron: He always says consider it done.", "nobody"),
        Row("\(ask) / Cameron: Will do you a favor and wait.", "nobody"),
        Row("\(ask) / Cameron: I'll draft the agenda for the budget meeting.", "nobody"),
        Row("\(ask) / Cameron: I'll draft the budget for the kitchen.", "nobody"),
        Row("\(ask) / Cameron: I'm on it. / Cameron: Sorry, I can't this week.", "nobody"),
        Row("\(ask) / Jon: Okay. / Jon: Sorry, I can't.", "nobody"),
        Row("\(ask) / Jon: Hmm. / Jon: Sorry, I can't.", "dropped"),
        Row("\(ask) / Cameron: If they ask, I'm on it.", "nobody"),
        Row("\(ask) / Cameron: I'm on it?", "nobody"),
        Row("\(ask) / Cameron: I'll draft it, okay?", "Cameron"),
        // A line nobody could place may be the asker's.
        Row("\(ask) / ?: It is for finance. / Cameron: I'm on it.", "nobody"),
        Row("?: Jon, could you draft the harbor budget? / ?: It is for finance. / Cameron: I'm on it.", "nobody"),
        Row("\(ask) / ?: It is for finance. / Jon: I'm on it.", "Jon Park"),
        Row("\(ask) / ?: It is for finance. / Cameron: Sounds good.", "Jon Park"),
        Row("Cameron: I'll remind him to draft the harbor budget.", "nobody"),
        Row("Cameron: I'll remind Jon to draft the harbor budget.", "nobody"),
        Row("\(ask) / Jon: The gate is late. / Jon: I'm on it.", "Jon Park"),
        // Only the very next turn takes it from Jon.
        Row("\(ask) / S2: Good idea. / Cameron: I'm on it.", "nobody"),
        Row("\(ask) / S2: Good idea. / Cameron: Sure.", "Jon Park"),
        Row("\(ask) / S2: Good idea. / Cameron: I'll draft the harbor budget.", "Cameron"),
        Row("\(ask) / Jon: Sorry, I can't. / Cameron: I'm on it.", "Cameron"),
        Row("\(ask) / Jon: Sorry, I can't. / Cameron: Okay. / Cameron: Leave it with me.", "Cameron"),
        Row("\(ask) / Jon: Sorry, I can't. / Cameron: Okay.", "dropped"),
        Row("\(ask) / Jon: I'm buried this week. / Cameron: Leave it with me.", "Cameron"),
    ])
    func whatOnlySoundsLikeTakingIt(row: Row) throws { try check(row) }

    // MARK: Whom an answer is for

    /// After an answer that is no yes and no plain no, "I'm on it" may mean what that answer spoke of.
    @Test(arguments: [
        ("I still need the gate code.", "nobody"), ("My laptop is broken.", "nobody"),
        ("We also need a venue.", "nobody"), ("I need the numbers from finance first.", "nobody"),
        ("I need the budget numbers first.", "nobody"), ("I don't have the numbers yet.", "nobody"),
        ("I can't find the numbers.", "nobody"),
        ("Sorry, I can't.", "Cameron"), ("Sorry, I can't, I'm swamped.", "Cameron"),
        ("I'm afraid I can't this week.", "Cameron"), ("I'm away on Friday.", "Cameron"),
        ("I'd rather not, the last one took a month.", "Cameron"),
    ])
    func theNextVoiceMayMeanSomethingElse(answer: String, owner: String) throws {
        for given in [Self.ask, "S3: Jon will draft the harbor budget."] {
            for claim in ["I'm on it.", "Leave it with me.", "I'll do it."] {
                try check(.init("\(given) / Jon: \(answer) / Cameron: \(claim)", owner))
                try check(.init("\(given) / Jon: \(answer) / Me: \(claim)", owner == "Cameron" ? "Me" : owner))
            }
            try check(.init("\(given) / Jon: \(answer) / Cameron: I'll draft the harbor budget.", "Cameron"))
        }
    }

    private static let open = "S3: Could you draft the harbor budget?"

    /// A request without a name, and then one that names Cameron: his yes is for that one.
    @Test(arguments: [
        "Cameron, could you review it?", "And Cameron, can you send it to finance?",
        "Cameron, can you print it afterwards?", "Cameron, can you help draft it?", "Jon, could you review it?",
        "Is the venue booked?", "We also need a venue.", "I'll review it when it's done.",
    ])
    func aYesIsForTheNearestRequest(next: String) throws {
        for request in [Self.open, "S3: Please draft the harbor budget."] {
            for answer in ["Sure.", "Will do.", "I'm on it.", "I'll do it.", "Sure, I'll review it."] {
                try check(.init("\(request) / S3: \(next) / Cameron: \(answer)", "nobody"))
            }
            try check(.init("\(request) / S3: \(next) / Cameron: I'll draft the harbor budget.", "Cameron"))
        }
    }

    @Test(arguments: [
        Row("S3: Could you draft the harbor budget and Cameron, could you review it? / Cameron: Sure.", "nobody"),
        Row("S3: Could you draft the harbor budget, Cameron, could you review it? / Cameron: Sure.", "nobody"),
        Row("S3: Please draft the harbor budget, and Cameron, can you review it? / Cameron: Will do.", "nobody"),
        Row("S3: Could you draft the harbor budget? Cameron, could you review it? / Cameron: Sure.", "nobody"),
        Row("S3: Could you draft the harbor budget? Cameron, could you? / Cameron: Sure.", "Cameron"),
        Row("S3: Could you draft the harbor budget, Cameron? / Cameron: Sure.", "Cameron"),
        Row("S3: Jon, could you draft the harbor budget, or Cameron?", "nobody"),
        Row("S3: Jon, could you draft the harbor budget, or Cameron? / Cameron: Sure.", "Cameron"),
        Row("S3: Cameron, ask Jon to draft the harbor budget. / Cameron: I'm on it.", "nobody"),
        // "You" is the one spoken to just before.
        Row("S3: Thanks, Jon. / \(open) / Cameron: Sure.", "nobody"),
        Row("S3: Thanks, Jon. / \(open) / Jon: Sure.", "Jon Park"),
        Row("S3: Jon, the numbers are late. Could you draft the harbor budget? / Cameron: Sure.", "nobody"),
        Row("\(open) / S3: Cameron? / Cameron: Sure.", "Cameron"),
        Row("\(open) / S3: Cameron? / Jon: Sure.", "nobody"),
        Row("\(ask) / S3: And Jon, can you send it to finance? / Cameron: Will do.", "nobody"),
        Row("\(ask) / S3: And Jon, can you send it to finance? / Jon: Will do.", "Jon Park"),
        Row("\(ask) / S3: I'll review it when it's done. / Cameron: I can do that.", "nobody"),
        Row("\(ask) / Cameron: Jon, please book the venue. / Cameron: I'm on it.", "nobody"),
    ])
    func twoRequestsInABreath(row: Row) throws { try check(row) }

    /// Nobody was named, so only a yes with nothing of its own, "I'm on it" or a promise of this work makes an owner.
    @Test(arguments: [
        "I can send you the numbers.", "I'll book the venue.", "I'll ask Jon to do it.", "Okay, next topic.",
        "Right, the budget is overdue.", "Yes, that is a good idea.", "I'll review it when it's done.",
        "Sure, I'll review it.", "Right, Jon knows the numbers.", "I will be out on Friday.", "Okay, you do it.",
        "Sure, you can.", "Okay, do it.", "Okay, Jon can do it.", "Yes, we should.", "Yes, we need it.",
        "Okay, who can do it?", "Okay, thanks.", "Yes, he will.", "Sounds good.", "Right.", "That works for me.",
        "I'll help.", "Sure, I'll help draft it.",
    ])
    func whoeverOnlyTalksOwnsNothing(answer: String) throws {
        try check(.init("\(Self.open) / Cameron: \(answer)", "nobody"))
        #expect(
            try ["nobody", "Jon Park"].contains(
                Self.owner(
                    of: "Draft the harbor budget", citing: "harbor budget",
                    in: Self.turns("\(Self.open) / Cameron: \(answer) / Jon: I'm on it.", Self.everyone))))
        try check(.init("\(Self.open) / Cameron: Okay. / Cameron: \(answer)", "nobody"))
    }

    @Test(arguments: [
        "Sure.", "Okay.", "Yes.", "Okay, by Friday.", "Sure, tomorrow morning.", "No problem.", "I can.", "Will do.",
        "Yes, I can do that.", "I'm on it.", "Happy to.", "I'll draft it tonight.", "Yep, I'll send it on Monday.",
        "Yes, I can pull that together tonight.",
    ])
    func aClearYesTakesIt(answer: String) throws {
        for (voice, owner) in [("Cameron", "Cameron"), ("Jon", "Jon Park"), ("Me", "Me"), ("S2", "nobody")] {
            try check(.init("\(Self.open) / \(voice): \(answer)", owner))
            try check(.init("\(Self.open) / S3: It is for finance. / \(voice): \(answer)", owner))
        }
    }

    /// One "Sure" is weak: "I'm on it" from the next voice casts doubt on it.
    @Test(arguments: [
        Row("\(open) / Cameron: Sure. / Jon: I'm on it.", "nobody"),
        Row("\(open) / Cameron: Sure. / S3: Jon, could you? / Jon: Sure.", "nobody"),
        Row(
            "\(open) / Cameron: Sure. / S3: Thanks, Cameron. / S3: Jon, please book the venue. / Jon: Will do.",
            "Cameron"),
        Row("\(open) / Cameron: Sorry, I can't. / S3: Jon? / Jon: Sure.", "Jon Park"),
        Row("\(open) / Cameron: Jon, could you? / Jon: Sure.", "Jon Park"),
        Row("S3: Somebody has to draft the harbor budget. / Cameron: Jon, could you? / Jon: Sure.", "Jon Park"),
        Row("S3: Somebody has to draft the harbor budget. / Cameron: Jon, could you? / Cameron: Or S2?", "nobody"),
        Row("S3: Somebody has to draft the harbor budget. / Cameron: Jon could. / Jon: Sure.", "nobody"),
    ])
    func whatFollowsAYes(row: Row) throws { try check(row) }

    // MARK: Somebody else is named

    /// The asker takes the name back, or thinks of somebody else: the task is Jon's no more, and Cameron's only when he
    /// says so. `isAsked` is a real question to Cameron, which a plain "Sure" answers.
    @Test(arguments: [
        ("Sorry, I mean Cameron.", true), ("I meant Cameron.", true), ("Cameron, could you?", true),
        ("Could Cameron do it?", true), ("Can Cameron take it?", true), ("Sorry, Cameron.", false),
        ("No, Cameron.", false), ("No, wait, Cameron.", false), ("Wait, Cameron.", false), ("Or Cameron?", false),
        ("Actually, Cameron.", false), ("Maybe Cameron can.", false), ("Not Jon, Cameron.", false),
        ("What about Cameron?", false), ("Let Cameron do it.", false), ("Cameron is on it.", false),
        ("I think Cameron should.", false),
    ])
    func aCorrectedNameIsNoOwner(correction: String, isAsked: Bool) throws {
        for given in [Self.ask, "S3: Jon will draft the harbor budget."] {
            for voice in ["S3", "S2", "Jon"] {
                let talk = "\(given) / \(voice): \(correction)"
                try check(.init(talk, "nobody"))
                try check(.init("\(talk) / Cameron: Sure.", isAsked ? "Cameron" : "nobody"))
                try check(.init("\(talk) / Cameron: I'm on it.", "Cameron"))
                try check(.init("\(talk) / Cameron: The gate is late.", "nobody"))
                try check(.init("\(talk) / S2: Sure.", "nobody"))
            }
            try check(.init("\(given) / S3: \(correction) / Jon: Sure.", "nobody"))
            try check(.init("\(given) / S3: \(correction) / Jon: I'm on it.", "Jon Park"))
        }
    }

    @Test(arguments: [
        // A name with something else to say is no correction.
        Row("\(ask) / S3: Thanks, Cameron. / Cameron: Sure.", "Jon Park"),
        Row("\(ask) / S3: What do you think, Cameron? / Cameron: Sure.", "Jon Park"),
        Row("\(ask) / S3: Cameron, is that okay with you? / Cameron: Sure.", "Jon Park"),
        Row("\(ask) / S3: Cameron knows the numbers. / Cameron: Yes.", "Jon Park"),
        Row("\(ask) / S3: Not Cameron. / Jon: Sure.", "Jon Park"),
        // The next topic.
        Row("\(ask) / S3: Okay, Cameron. / Cameron: The gate is late.", "Jon Park"),
        Row("\(ask) / S3: Cameron? / Cameron: Sure.", "nobody"),
        Row("\(ask) / Jon: Sure. / S3: And you, Cameron? / Cameron: Sure.", "Jon Park"),
        Row("\(ask) / Jon: Sure. / S3: Actually, Cameron should do it. / Cameron: Sure.", "nobody"),
        Row("\(ask) / S2: Good idea. / S3: Cameron, could you? / Cameron: Sure.", "nobody"),
        Row("\(ask) / Jon: Sorry, I can't. / S3: Cameron, could you? / Cameron: Sure.", "Cameron"),
        Row("\(ask) / S2: Cameron should do it.", "nobody"),
        Row("\(ask) / S3: Cameron should do it. / Jon: I'm on it.", "Jon Park"),
        // Jon speaks of a third person, or asks back.
        Row("\(ask) / Jon: Ask Cameron.", "nobody"), Row("\(ask) / Jon: That's Cameron's job.", "nobody"),
        Row("\(ask) / Jon: Cameron has the numbers.", "nobody"),
        Row("\(ask) / Jon: Sure, Cameron has the numbers.", "Jon Park"),
        Row("\(ask) / Jon: Can you?", "nobody"), Row("\(ask) / Jon: Could you do it? / S3: Sure.", "nobody"),
        Row("Me: Jon, could you draft the harbor budget? / Jon: Can you? / Me: Sure.", "Me"),
        Row("Cameron: Jon, could you draft the harbor budget? / Jon: Yes, Cameron.", "Jon Park"),
        // Somebody else knows that he is away.
        Row("\(ask) / Cameron: Jon is away this week.", "nobody"),
        Row("\(ask) / Cameron: Jon has the numbers.", "Jon Park"),
    ])
    func anotherNameCastsDoubt(row: Row) throws { try check(row) }

    // MARK: What comes later

    @Test(arguments: [
        Row("\(ask) / Jon: When do you need it? / S3: Friday. / Jon: Sorry, I can't.", "nobody"),
        Row("\(ask) / Jon: When do you need it? / S3: Friday. / Jon: Sure.", "Jon Park"),
        Row("\(ask) / Jon: When do you need it? / S3: Friday. / Cameron: I'm on it.", "nobody"),
        Row("\(ask) / Jon: Sure. / S3: Thanks. / Jon: Actually, sorry, I can't.", "nobody"),
        Row("\(ask) / Jon: Sure. / S3: Could you join on Friday? / Jon: Sorry, I can't.", "Jon Park"),
        Row("\(ask) / S3: And Jon, can you send it to finance? / Jon: Sorry, I can't.", "nobody"),
        Row("\(ask) / Jon: I'll draft it tonight. / Jon: Sorry, I can't.", "nobody"),
        Row("\(ask) / Jon: Sure. / Cameron: No, leave it with me.", "nobody"),
        Row("\(ask) / Cameron: The gate is late. / Cameron: I'll draft it. / Jon: No problem.", "nobody"),
        // Help is not the task.
        Row("\(ask) / S3: Cameron, can you help draft it? / Cameron: Sure.", "Jon Park"),
        Row("\(ask) / S3: Cameron, can you help him? / Cameron: I'm on it.", "Jon Park"),
        Row("\(ask) / Cameron: I can help draft the harbor budget.", "nobody"),
    ])
    func anOwnerMayStepBack(row: Row) throws { try check(row) }

    /// A call whose people were not told apart: "?" is any of the others, and only Me is one person.
    @Test(arguments: [
        Row("?: Could you draft the harbor budget? / Me: Sure.", "Me"),
        Row("?: Could you draft the harbor budget? / ?: Could you book the venue? / Me: Sure.", "nobody", venue: "Me"),
        Row("?: Could you draft the harbor budget? / Me: Okay. / Me: Sorry, I can't.", "nobody"),
        Row("?: Could you draft the harbor budget? / Me: Sure. / Me: I don't think it takes long.", "Me"),
        Row("?: Jon, could you draft the harbor budget? / Me: Okay. / Me: I'm on it.", "Me"),
        Row("Me: Jon, could you draft the harbor budget? / ?: Sure.", "Jon"),
        Row("Me: Jon, could you draft the harbor budget? / Me: It is for finance. / ?: Sorry, I can't.", "dropped"),
        // "I'm on it" means the venue, the code or the laptop.
        Row("?: Jon will draft the harbor budget. / ?: We also need a venue. / Me: I'm on it.", "nobody"),
        Row("?: Jon, could you draft the harbor budget? / ?: I need the gate code too. / Me: I'm on it.", "nobody"),
        Row("?: Jon will draft the harbor budget. / ?: My laptop is broken. / Me: Leave it with me.", "nobody"),
        Row("?: Jon, could you draft the harbor budget? / ?: Sorry, I can't. / Me: I'm on it.", "Me"),
        Row("?: Jon, could you draft the harbor budget? / ?: I'm buried this week. / Me: I'm on it.", "Me"),
        // Two people are given work in a row.
        Row(
            "?: Jon, could you draft the harbor budget? / ?: Cameron, please book the venue. / ?: Sure.", "Jon",
            venue: "Cameron"),
        Row("?: Could you draft the harbor budget? / ?: Cameron, could you review it? / Me: Sure.", "nobody"),
        Row("?: Could you draft the harbor budget? / ?: Is the venue booked? / Me: Yes.", "nobody"),
        Row("?: Could you draft the harbor budget? / Me: Yeah, I can get you something by Thursday.", "Me"),
        Row("?: Jon, could you draft the harbor budget? / ?: Sorry, I mean Cameron. / ?: Sure.", "Cameron"),
        Row("?: Jon, could you draft the harbor budget? / ?: Or Cameron? / Me: The gate is late.", "nobody"),
        Row("Me: Jon, could you draft the harbor budget? / ?: Could you do it? / Me: Sure.", "Me"),
        Row("?: Somebody has to draft the harbor budget. / ?: Jon, can you? / ?: Sure.", "Jon"),
    ])
    func withoutSpeakersTheSameRulesHold(row: Row) throws { try check(row, []) }

    /// In a room whose people were not told apart every line is the owner's, so "I'm on it" may be anybody's.
    @Test func aRoomIsNotOnePerson() throws {
        func owner(_ lines: [String]) throws -> String {
            let turns = lines.enumerated().map { index, text in
                MeetingSummaryTurn(
                    id: "s\(index + 1)", track: .me, startMs: index * 5_000, endMs: index * 5_000 + 4_000, text: text)
            }
            return try Self.owner(of: "Draft the harbor budget", citing: "harbor budget", in: turns)
        }
        for answer in [["I'm on it."], ["Sure."], ["Okay.", "Leave it with me."]] {
            #expect(try owner(["Jon, could you draft the harbor budget?"] + answer) == "Jon", "\(answer)")
            #expect(try owner(["Jon will draft the harbor budget."] + answer) == "Jon", "\(answer)")
        }
        #expect(try owner(["Could you draft the harbor budget?", "I'm on it."]) == "nobody")
    }
}
