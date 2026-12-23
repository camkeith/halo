import Foundation
import Testing

@testable import HaloCore

/// Whose a task is, as tables of short talks: every scenario of the four audits of add-meeting-speakers (design, "The owner
/// rule"). The answer is the right person or nobody, never a wrong one. Every sentence is a line of its own, as
/// `MeetingSegmenter` cuts them. A row reads "S3: Jon, could you ...? / Cameron: Okay. / Cameron: I'm on it.", and "?" is a
/// line nobody could place. "nobody" is a task kept without an owner, "dropped" one that is not kept.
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
                endMs: index * 5_000 + 4_000, text: parts[1],
                speakerID: voice == "me" || speakers.isEmpty ? nil : voice,
                speakers: speakers, callLabel: nil, inPerson: false)
        }
    }

    /// The model may cite the request, the answer or both.
    private static func owners(of task: String, citing words: String, in turns: [MeetingSummaryTurn]) throws -> [String]
    {
        let ref = try #require(turns.firstIndex { $0.text.contains(words) }) + 1
        return try [[ref], [ref, min(ref + 1, turns.count)]].map { try owner(of: task, citing: $0, in: turns) }
    }

    private static func owner(of task: String, citing refs: [Int], in turns: [MeetingSummaryTurn]) throws -> String {
        let check = MeetingSummaryCheck(
            turns: turns, startedAt: .distantPast, isEnglish: true, calendar: .init(identifier: .gregorian))
        let reply = try #require(
            MeetingSummaryReply(
                "{\"kind\":\"action\",\"text\":\"\(task)\",\"owner\":null,\"due\":null,\"refs\":\(refs)}"))
        return check.lines(reply).kept.first.map { $0.owner ?? "nobody" } ?? "dropped"
    }

    private func check(_ row: Row, _ speakers: [MeetingSpeakerNames.Speaker] = everyone) throws {
        let turns = Self.turns(row.talk, speakers)
        #expect(
            try Self.owners(of: "Draft the harbor budget", citing: "harbor budget", in: turns)
                == [row.budget, row.budget], "\(row.talk)")
        if let venue = row.venue {
            #expect(
                try Self.owners(of: "Book the venue", citing: "book the venue", in: turns) == [venue, venue],
                "\(row.talk)")
        }
    }

    private static let ask = "S3: Jon, could you draft the harbor budget?"
    private static let will = "S3: Jon will draft the harbor budget."
    private static let open = "S3: Could you draft the harbor budget?"

    // MARK: The rule

    /// The task keeps the person it names when they are the next to speak and say yes.
    @Test(arguments: [
        "Sure.", "Okay.", "Will do.", "I'm on it.", "Leave it with me.", "Consider it done.",
        "Okay, I'll draft it tonight.",
        "Okay, I'll do it.", "Okay, I can do that.", "Right, I'll draft it.", "Great, I'll draft it tonight.",
        "Fine, I'll draft the harbor budget tonight.", "Perfect, I will draft it.", "Oh, I'll draft it.",
        "Well, I can draft the harbor budget.", "Sounds good, I'll take care of it.",
    ])
    func theNextVoiceIsTheirsAndSaysYes(answer: String) throws {
        for request in [Self.ask, Self.will] {
            try check(.init("\(request) / Jon: \(answer)", "Jon Park"))
            try check(.init("\(request) / S3: It is for finance. / Jon: \(answer)", "Jon Park"))
            // Audits 1 and 2: whatever anybody else says, it is not Jon's, and it never becomes theirs.
            for voice in ["Cameron", "Me", "S2", "?"] {
                try check(.init("\(request) / \(voice): \(answer)", "nobody"))
                try check(.init("\(request) / \(voice): Okay. / \(voice): \(answer)", "nobody"))
                try check(.init("\(request) / \(voice): \(answer) / Jon: Okay.", "nobody"))
            }
        }
        // Audit 6: nobody was named, so nobody's answer makes an owner.
        for voice in ["Cameron", "Jon", "S2", "?"] {
            try check(.init("\(Self.open) / \(voice): \(answer)", "nobody"))
        }
    }

    /// Whoever says "I'll draft it" of themself has it.
    @Test(arguments: [
        Row("Cameron: I'll draft the harbor budget.", "Cameron"),
        Row("Me: I'll draft the harbor budget.", "Me"),
        Row("S2: I'll draft the harbor budget.", "nobody"),
        Row("Cameron: The harbor budget is late. / Cameron: I'll take care of it.", "Cameron"),
        Row("\(ask) / S2: Good idea. / Jon: I'll draft the harbor budget tonight.", "Jon Park"),
        Row("\(ask) / Jon: Sure. / Jon: I'll do it tonight.", "Jon Park"),
        Row("Cameron: I'll draft the harbor budget. / Cameron: Sorry, I can't.", "nobody"),
        // Somebody else does it, or nobody said what "it" is.
        Row("Cameron: I'll remind him to draft the harbor budget.", "nobody"),
        Row("Cameron: I'll remind Jon to draft the harbor budget.", "nobody"),
        Row("Cameron: I'll help draft the harbor budget.", "nobody"),
        Row("S2: The harbor budget is late. / S2: We need a venue. / Cameron: I'll do it.", "nobody"),
        Row("Cameron: I'll draft the harbor budget. / S3: Thanks. / Jon: I'll draft the harbor budget.", "nobody"),
        // A part of the work asked for without a name: what Me says still counts, as in 0.0.2.
        Row("\(open) / Me: Sure.", "Me"), Row("\(open) / Me: I'm on it.", "Me"),
        Row("S3: Somebody has to draft the harbor budget. / Me: I'm on it.", "Me"),
        Row("S3: Somebody has to draft the harbor budget. / Cameron: I'm on it.", "nobody"),
        Row("\(open) / Cameron: Sure. / Me: Okay.", "nobody"),
        // A no drops the task.
        Row("\(ask) / Jon: Sorry, I can't.", "dropped"), Row("\(ask) / Jon: I'm buried this week.", "dropped"),
        Row("\(will) / Jon: Sorry, I can't.", "dropped"), Row("\(will) / Jon: I'm buried this week.", "nobody"),
        Row("\(ask) / S3: Actually, never mind. / Jon: Okay.", "dropped"),
        // The one who asked takes it back, and the line after an unplaced one may be anybody's.
        Row("Cameron: Jon, could you draft the harbor budget? / Cameron: I'm on it. / Jon: Okay.", "nobody"),
        Row("?: Jon, could you draft the harbor budget? / ?: It is for finance. / Jon: Sure.", "nobody"),
        Row("\(open) / Cameron: Sorry, I can't.", "nobody"), Row("\(open) / Me: Sorry, I can't.", "dropped"),
    ])
    func whoSpeaksOfThemselves(row: Row) throws { try check(row) }

    /// The model may cite the promise alone. The request before it still says whom the task was asked of.
    @Test(arguments: [
        (
            "Draft the harbor budget",
            "\(ask) / S3: It is for finance. / S3: They want it. / S3: It is urgent. / S3: Friday."
        ),
        (
            "Draft the harbor budget",
            "S3: Jon, could you draft the budget? / S3: It is for finance. / S3: They want it."
        ),
        ("Draft the harbor budget for the spring fair", "S3: Jon, could you draft the budget?"),
        (
            "Draft the harbor budget for the spring fair",
            "S3: Could you draft the budget? / S3: It is for finance. / S3: They want it. / S3: It is urgent."
        ),
    ])
    func aPromiseAnswersAnEarlierRequest(task: String, request: String) throws {
        for voice in ["Cameron", "S2"] {
            let turns = Self.turns(
                "\(request) / \(voice): Sure, I'll draft the harbor budget for the spring fair tonight.", Self.everyone)
            #expect(try Self.owner(of: task, citing: [turns.count], in: turns) == "nobody", "\(voice)")
        }
    }

    /// Halo knows S2's voice from Jon's, so the name in "Jon, could you?" is not theirs.
    @Test func aVoiceWithoutANameIsNotThePersonAsked() throws {
        let turns = Self.turns("S3: Jon, could you do that? / S2: Sure, I'll draft the harbor budget.", Self.everyone)
        #expect(try Self.owner(of: "Draft the harbor budget", citing: [turns.count], in: turns) == "nobody")
    }

    // MARK: The audits

    /// Audit 1: a voice without a name, or one nobody could place, takes what Jon was asked.
    @Test(arguments: [
        Row("Cameron: Jon, could you draft the harbor budget? / S2: Sure, I'll draft it tonight.", "nobody"),
        Row("Cameron: Jon, could you draft the harbor budget? / ?: Sure, I'll draft it tonight.", "nobody"),
        Row("Me: Jon, can you draft the harbor budget? / S3: I'll draft the harbor budget.", "nobody"),
        Row("Cameron: Jon, could you draft the harbor budget? / Jon: Sorry, I can't. / S2: I'll draft it.", "nobody"),
        Row("\(ask) / S2: Totally.", "nobody"),
    ])
    func auditOne(row: Row) throws { try check(row) }

    /// Audit 3: one yes for two tasks, somebody who only agrees, and an answer of two lines.
    @Test(arguments: [
        Row("\(ask) / S3: Cameron, please book the venue. / Cameron: Sure.", "nobody", venue: "Cameron"),
        Row("\(ask) / S3: Cameron, please book the venue. / Cameron: Will do.", "nobody", venue: "Cameron"),
        Row("\(ask) / S3: Cameron, please book the venue. / Cameron: Sure, no problem.", "nobody", venue: "Cameron"),
        Row("\(ask) / S3: Cameron, please book the venue. / Cameron: Sure, I'll book it.", "nobody", venue: "Cameron"),
        Row(
            "\(ask) / S3: Cameron, please book the venue. / Cameron: Sure. / Jon: Will do.", "nobody", venue: "Cameron"),
        Row("\(ask) / S3: Cameron, could you book the venue? / Cameron: Sure.", "nobody", venue: "Cameron"),
        Row("\(ask) / S3: Cameron will book the venue. / Cameron: Yes.", "nobody", venue: "Cameron"),
        Row("\(ask) / S3: Somebody has to book the venue. / Me: I'm on it.", "nobody", venue: "Me"),
        Row("\(ask) / S3: I'll book the venue. / Me: Sure.", "nobody", venue: "nobody"),
        Row("\(ask) / S3: Let's move the meeting to Friday. / Me: Yes.", "nobody"),
        Row("\(ask) / S3: Finance keeps asking for it. / Cameron: Absolutely.", "nobody"),
        Row("\(ask) / S3: Is the venue booked? / Cameron: Yes, since Monday.", "nobody"),
        Row("\(ask) / S3: Is the venue booked? / Jon: No, not yet.", "nobody"),
        Row(
            "S3: Jon, could you draft the harbor budget and Cameron, could you book the venue? / Cameron: Sure.",
            "nobody", venue: "Cameron"),
        Row("\(ask) / Cameron: Yes, please.", "nobody"), Row("\(ask) / Cameron: Yes, that would help a lot.", "nobody"),
        Row("\(ask) / Cameron: Yes, the budget is overdue.", "nobody"),
        Row("\(ask) / Cameron: Yeah, finance keeps asking.", "nobody"),
        Row("\(ask) / Cameron: Yes, Jon knows the numbers.", "nobody"),
        Row("\(ask) / Cameron: Great. / Cameron: Leave it with me.", "nobody"),
        Row("\(ask) / Cameron: Right. / Cameron: Consider it done.", "nobody"),
        Row("\(ask) / Cameron: Jon is away this week. / Cameron: Leave it with me.", "nobody"),
        Row("\(will) / Cameron: Okay. / Cameron: I'm on it.", "nobody"),
        Row("\(will) / Me: Okay. / Me: I'll draft it tonight.", "nobody"),
        Row("\(will) / Cameron: I'll send it to finance.", "nobody"),
        Row("\(ask) / S3: It is for finance. / Jon: Sorry, I can't.", "nobody"),
        Row("\(ask) / Jon: Okay. / Jon: Sorry, I can't.", "nobody"),
        Row("\(ask) / Jon: Sorry, I can't. / Cameron: I'm on it.", "dropped"),
        Row("\(ask) / Cameron: I'll remind him to draft it.", "nobody"),
    ])
    func auditThree(row: Row) throws { try check(row) }

    /// Audit 3 again: the owner of the Mac is asked by a name Halo does not know, and somebody else agrees.
    @Test(arguments: [
        "Yes, please.", "Yes, that would help a lot.", "Yes, the budget is overdue.", "Yeah, finance keeps asking.",
        "Yes, Cameron knows the numbers.", "Sure.",
    ])
    func aNameNobodyHas(reaction: String) throws {
        let speakers = Array(Self.everyone.prefix(3))
        let ask = "S3: Cameron, could you draft the harbor budget?"
        for rest in ["Jon: \(reaction)", "Jon: \(reaction) / Me: Okay, will do.", "S2: \(reaction)", "Me: \(reaction)"]
        {
            try check(.init("\(ask) / \(rest)", "nobody"), speakers)
        }
    }

    /// Audit 6: "I'm on it" about something else, a yes to the next request, any answer to a request without a name, and a
    /// name that is taken back.
    @Test(arguments: [
        Row("\(ask) / Jon: I still need the gate code. / Cameron: I'm on it.", "dropped"),
        Row("\(ask) / Jon: My laptop is broken. / Cameron: Leave it with me.", "dropped"),
        Row("\(will) / Jon: My laptop is broken. / Cameron: Leave it with me.", "nobody"),
        Row("\(ask) / Jon: I need the numbers from finance first. / Cameron: I'll do it.", "nobody"),
        Row("\(ask) / Jon: I don't have the numbers yet. / Cameron: I'm on it.", "dropped"),
        Row("\(ask) / Jon: We also need a venue. / Me: I'm on it.", "dropped"),
        Row("\(will) / Jon: We also need a venue. / Me: I'm on it.", "nobody"),
        Row("\(will) / Jon: I still need the gate code. / Cameron: I'm on it.", "nobody"),
        Row("\(open) / S3: Cameron, could you review it? / Cameron: Sure.", "nobody"),
        Row("\(open) / S3: Cameron, could you review it? / Cameron: Sure, I'll review it.", "nobody"),
        Row("\(open) / S3: Cameron, could you review it? / Cameron: I'll do it.", "nobody"),
        Row("\(open) / S3: And Cameron, can you send it to finance? / Cameron: Will do.", "nobody"),
        Row("S3: Please draft the harbor budget. / S3: Cameron, could you review it? / Cameron: Sure.", "nobody"),
        Row("S3: Could you draft the harbor budget and Cameron, could you review it? / Cameron: Sure.", "nobody"),
        Row("\(open) / S3: Cameron, please book the venue. / Cameron: Sure.", "nobody", venue: "Cameron"),
        Row("\(open) / Cameron: I can send you the numbers.", "nobody"),
        Row("\(open) / Cameron: I can send you the numbers. / Jon: I'm on it.", "nobody"),
        Row("\(open) / Cameron: I'll book the venue.", "nobody"),
        Row("\(open) / Cameron: I'll review it when it's done.", "nobody"),
        Row("\(open) / Cameron: I'll ask Jon to do it.", "nobody"),
        Row("\(open) / Cameron: Okay, next topic.", "nobody"),
        Row("\(open) / Cameron: Right, the budget is overdue.", "nobody"),
        Row("\(open) / Cameron: Right, Jon knows the numbers.", "nobody"),
        Row("\(open) / Cameron: Yes, that is a good idea.", "nobody"),
        Row("\(open) / Cameron: I will be out on Friday.", "nobody"),
        Row("\(ask) / S3: Sorry, I mean Cameron. / Cameron: Sure.", "nobody"),
        Row("\(ask) / S3: Sorry, Cameron. / Cameron: Sure.", "nobody"),
        Row("\(ask) / S3: No, Cameron. / Cameron: Sure.", "nobody"),
        Row("\(ask) / S3: No, wait, Cameron. / Cameron: Sure.", "nobody"),
        Row("\(ask) / S3: Or Cameron? / Cameron: Sure.", "nobody"),
        Row("\(will) / S3: Sorry, I mean Cameron. / Cameron: Sure.", "nobody"),
        // What it listed for after the merge.
        Row("\(ask) / Jon: Cameron, could you? / Cameron: Sure.", "nobody"),
        Row("\(ask) / Jon: Could Cameron do it? / Cameron: Sure.", "nobody"),
        Row("\(ask) / Jon: Can Cameron take it? / Cameron: Sure.", "nobody"),
        Row("\(ask) / Jon: When do you need it? / S3: Friday. / Jon: Sorry, I can't.", "nobody"),
        Row("\(ask) / S2: Good idea. / Cameron: I'm on it.", "nobody"),
        Row("\(ask) / S2: Good idea. / Cameron: Leave it with me.", "nobody"),
        Row("\(ask) / S3: Cameron, can you help draft it? / Cameron: Sure.", "nobody"),
        Row("S3: Somebody has to draft the harbor budget. / Cameron: Jon, could you? / Jon: Sure.", "nobody"),
        Row("\(ask) / Cameron: I'm on it. / Jon: No, I've got it.", "nobody"),
    ])
    func auditSix(row: Row) throws { try check(row) }

    // MARK: Two tasks at once

    /// A talk, the task in it, words of the line the model cites, and whose the task is.
    struct Split: CustomTestStringConvertible, Sendable {
        let talk: String
        let task: String
        let citing: String
        let owner: String
        var testDescription: String { "\(talk) [\(task)]" }

        static func florist(_ talk: String, _ owner: String) -> Split {
            Split(talk: talk, task: "Call the florist", citing: "florist", owner: owner)
        }
        static func report(_ talk: String, _ owner: String) -> Split {
            Split(talk: talk, task: "Send the harbor report", citing: "harbor report", owner: owner)
        }
        static func march(_ talk: String, _ owner: String) -> Split {
            Split(talk: talk, task: "Review the March budget", citing: "March budget", owner: owner)
        }
    }

    private func check(_ row: Split) throws {
        let turns = Self.turns(row.talk, Self.everyone)
        #expect(
            try Self.owners(of: row.task, citing: row.citing, in: turns) == [row.owner, row.owner], "\(row.talk)")
    }

    /// Audit 6, second round: who hands out one task and keeps another has only the one they keep.
    @Test(arguments: [
        Split.florist(
            "Cameron: Can you call the florist? / Cameron: I'll take care of the cake. / Jon: Sure.", "nobody"),
        .florist(
            "Cameron: Can you call the florist? / Cameron: I'll take care of everything else. / Jon: Sure.", "nobody"),
        .florist("Cameron: Could you call the florist and I'll take care of the cake? / Jon: Sure.", "nobody"),
        .florist("Cameron: Please call the florist. / Cameron: I'll take care of the cake. / Jon: Okay.", "nobody"),
        .florist("Cameron: Jon can call the florist. / Cameron: I'll take care of the cake.", "nobody"),
        .florist("Cameron: Jon can call the florist, I'll take care of the cake.", "nobody"),
        .florist("Cameron: I think Jon should call the florist. / Cameron: I'll take care of the rest.", "nobody"),
        .florist("Cameron: Somebody has to call the florist. / Cameron: I'll take care of the cake.", "nobody"),
        .florist("Cameron: Can you call the florist? / Cameron: I can deal with the cake. / Jon: Sure.", "nobody"),
        .florist("Cameron: Can you call the florist? / Cameron: I'll call the baker. / Jon: Sure.", "nobody"),
        .florist("Cameron: Can you call the florist? / Cameron: I'll take care of it. / Jon: Sure.", "nobody"),
        .florist("Me: Can you call the florist? / Me: I'll take care of the cake. / Jon: Sure.", "nobody"),
        .florist("Me: Jon can call the florist. / Me: I'll take care of the cake.", "nobody"),
        .report("Cameron: Can you send the harbor report? / Cameron: I'll send the garden one. / Jon: Sure.", "nobody"),
        .report("Cameron: Jon can send the harbor report. / Cameron: I'll send the garden report.", "nobody"),
        .report("Cameron: The harbor report is due. / Cameron: I'll send the garden report.", "nobody"),
        .march(
            "Cameron: Can you review the March budget? / Cameron: I'll review the April budget. / Jon: Okay.", "nobody"),
        .march("Cameron: Jon can review the March budget. / Cameron: I'll review the budget for April.", "nobody"),
        // Another person is asked for the other work, or answers with it.
        .florist("S3: The florist is waiting. / S3: Jon, could you take care of the cake? / Jon: Sure.", "nobody"),
        .florist("S3: Jon, could you call the florist? / Jon: I'll take care of the cake.", "nobody"),
        .florist("S3: Jon, could you call the florist? / Jon: Sure, I'll call the baker.", "nobody"),
        .florist("S3: Jon, could you call the florist? / Jon: I can send you the number.", "nobody"),
        .florist("S3: Jon, could you call the florist? / Jon: I'll take the other one.", "nobody"),
        .florist("S3: Can you call the florist? / Me: I'll take care of the cake.", "nobody"),
        // "It" is what was spoken of last.
        .florist(
            "Cameron: The florist is waiting. / Cameron: We also need a cake. / Cameron: I'll take care of it.",
            "nobody"),
        .florist("Cameron: The florist is waiting. We also need a cake. I'll take care of it.", "nobody"),
        .report("Cameron: The harbor report is due. / Cameron: We need a memo too. / Cameron: I'll send it.", "nobody"),
    ])
    func otherWorkIsNotThisWork(row: Split) throws { try check(row) }

    /// The one who keeps other work takes nothing from whoever has this one.
    @Test(arguments: [
        Split.florist(
            "Cameron: Jon, could you call the florist? / Cameron: I'll take care of the cake. / Jon: Sure.", "Jon Park"),
        .florist("Jon: I'll call the florist. / Cameron: I'll take care of the cake.", "Jon Park"),
        .florist("Jon: I'll call the florist. / Jon: I'll take care of the cake.", "Jon Park"),
        .florist(
            "S3: Jon, could you call the florist? / Jon: Sure. / Jon: I'll take care of the cake too.", "Jon Park"),
        .florist("S3: Jon, could you call the florist? / Jon: Sure. I'll take care of the cake too.", "Jon Park"),
        .florist("S3: Jon, could you call the florist? / Jon: Sure, I'll book the venue too.", "Jon Park"),
        .florist("Cameron: Somebody has to call the florist. / Cameron: I'll take care of it.", "Cameron"),
        .florist("Cameron: I'll call the florist.", "Cameron"),
        .florist("Cameron: The florist is waiting. / Cameron: I'll call them tomorrow.", "Cameron"),
        .florist("Cameron: I'll call the baker and the florist.", "Cameron"),
        .florist("Cameron: I'll call the florist and the other shops.", "Cameron"),
        .report("Cameron: The harbor report is due. / Cameron: I'll send it to finance.", "Cameron"),
        .report(
            "Cameron: The harbor report is due. / Cameron: It is for finance. / Cameron: I'll take care of it.",
            "Cameron"),
        .report("Cameron: The harbor report is due. / Cameron: I'll send Jon the report.", "Cameron"),
        .report("Cameron: I'll send the garden and the harbor report.", "Cameron"),
        .march("Cameron: I'll review the March budget by Friday.", "Cameron"),
        .march("Cameron: The March budget is late. / Cameron: I'll review the budget tomorrow.", "Cameron"),
        .florist("Me: The florist is waiting. / Me: I'll take care of it.", "Me"),
    ])
    func theirOwnWorkStaysTheirs(row: Split) throws { try check(row) }

    /// Audit 6, third round: both tasks in one sentence, the kept one first.
    @Test(
        arguments: [
            .florist(
                "Cameron: I'll call the baker and you call the florist. / Jon: Okay.", "nobody"),
            .florist(
                "Cameron: I'll call the baker, you call the florist. / Jon: Okay.", "nobody"),
            .florist(
                "Cameron: I'll call the baker and you can call the florist. / Jon: Okay.", "nobody"),
            .florist(
                "Cameron: I'll call the baker and Jon can call the florist. / Jon: Okay.", "nobody"),
            .florist(
                "Cameron: I'll call the baker while Jon calls the florist. / Jon: Okay.", "nobody"),
            .florist(
                "Cameron: I'll call the baker and somebody else calls the florist. / Jon: Okay.", "nobody"),
            .florist(
                "Cameron: I'll take the cake and you take the florist. / Jon: Okay.", "nobody"),
            .florist(
                "Cameron: I'll take the cake, Jon takes the florist. / Jon: Okay.", "nobody"),
            .florist(
                "Cameron: I'll handle the cake, the florist is yours. / Jon: Okay.", "nobody"),
            .florist(
                "Cameron: I'll call the baker and leave the florist to you. / Jon: Okay.", "nobody"),
            .florist(
                "Cameron: I'll call the baker, not the florist. / Jon: Okay.", "nobody"),
            .report(
                "Cameron: I'll send the garden report and you send the harbor report. / Jon: Sure.", "nobody"),
            .report(
                "Cameron: I'll send the garden report and Jon can send the harbor report. / Jon: Sure.", "nobody"),
            .report(
                "Cameron: I'll take the garden report, the harbor report I'll leave to Jon. / Jon: Okay.", "nobody"),
            .report(
                "Cameron: I'll send the garden report instead of the harbor report. / Jon: Okay.", "nobody"),
            .report(
                "Cameron: I'll send the garden report as soon as you send the harbor report. / Jon: Okay.", "nobody"),
            .report(
                "Cameron: I'll do the numbers for the harbor report. / Cameron: You send it on Friday. / Jon: Sure.",
                "nobody"),
            .march(
                "Cameron: I'll review the April budget and you review the March budget. / Jon: Sure.", "nobody"),
        ] as [Split])
    func oneSentenceHandsOutTheOther(row: Split) throws { try check(row) }

    @Test(
        arguments: [
            .florist(
                "Cameron: I'll call the florist and you call the baker. / Jon: Okay.", "Cameron"),
            .florist(
                "Cameron: I'll take care of the cake and the florist. / Jon: Okay.", "Cameron"),
            .florist(
                "Cameron: I'll call the baker and the florist, and you book the venue. / Jon: Okay.", "Cameron"),
            .report(
                "Cameron: I'll call the baker and then send Jon the harbor report. / Jon: Okay.", "Cameron"),
            .report(
                "Cameron: I'll send you the harbor report tomorrow. / Jon: Okay.", "Cameron"),
            .march(
                "Cameron: I'll review the April budget and the March budget. / Jon: Sure.", "Cameron"),
        ] as [Split])
    func oneSentenceKeepsBoth(row: Split) throws { try check(row) }

    /// A bare yes counts for the request alone: not once the one who asked went on to a question, a name or a correction.
    @Test(arguments: [
        Row("\(ask) / S3: Or should Cameron do it? / Jon: Yes.", "nobody"),
        Row("S3: Jon, could you draft the harbor budget? Or should Cameron do it? / Jon: Yes.", "nobody"),
        Row("S3: Jon, could you draft the harbor budget or should Cameron do it? / Jon: Yes.", "nobody"),
        Row("\(ask) / S3: Is the venue booked? / Jon: Yes.", "nobody"),
        Row("\(ask) / S3: Or are you too busy? / Jon: Yes, I'm swamped.", "nobody"),
        Row("\(will) / S3: Is the venue booked? / Jon: Yes.", "nobody"),
        Row("\(ask) / S3: Sorry, I mean Cameron. / Jon: Okay.", "nobody"),
        Row("\(ask) / S3: No, wait, Cameron. / Jon: Okay.", "nobody"),
        Row("\(will) / S3: Actually, Cameron wants to. / Jon: Okay.", "nobody"),
        Row("\(ask) / S3: Or finance does it. / Jon: Okay.", "nobody"),
        Row("\(ask) / S3: Not you, sorry. / Jon: Okay.", "nobody"),
        Row("\(ask) / S3: I'd rather do it myself. / Jon: Okay.", "nobody"),
        // The answer names the work.
        Row("\(ask) / S3: Is Friday okay? / Jon: Yes, I'll draft the harbor budget.", "Jon Park"),
        Row("\(ask) / S3: It is for finance. / Jon: Okay.", "Jon Park"),
        Row("\(ask) / S3: Thanks, Jon. / Jon: Sure.", "Jon Park"),
        Row("\(ask) / S3: No rush. / Jon: Sure.", "Jon Park"),
    ])
    func aYesToSomethingNewer(row: Row) throws { try check(row) }

    /// A yes that leaves the work to somebody else, and one that is taken back.
    @Test(arguments: [
        Row("\(ask) / Jon: Sure, Cameron can do it.", "nobody"), Row("\(ask) / Jon: Yeah, ask Cameron.", "nobody"),
        Row("\(ask) / Jon: Sure, I'll give it to Cameron.", "nobody"),
        Row("\(ask) / Jon: Okay, I'll pass it to finance.", "nobody"), Row("\(ask) / Jon: Sure, he can.", "nobody"),
        Row("\(ask) / Jon: Okay, I'll find somebody.", "nobody"), Row("\(ask) / Jon: Yes, we should.", "nobody"),
        Row("\(ask) / Jon: Okay, you do it.", "nobody"), Row("\(ask) / Jon: Yeah, maybe.", "nobody"),
        Row("\(ask) / Jon: Okay, let me think about it.", "nobody"),
        Row("\(ask) / Jon: I'll ask Cameron.", "nobody"),
        Row("\(ask) / Jon: Sure. / Jon: Cameron can do it.", "nobody"),
        Row("\(ask) / Jon: Sure, he can do it.", "nobody"),
        Row("\(ask) / Jon: Okay, my assistant will do it.", "nobody"),
        Row("\(ask) / Jon: Okay, I'll ask finance.", "nobody"),
        Row("\(ask) / Jon: Okay, I'll get my team to do it.", "nobody"),
        Row("\(ask) / Jon: Okay, I'll get my team to draft it.", "nobody"),
        Row("\(ask) / Jon: Okay. / S3: Actually, never mind.", "nobody"),
        Row("\(ask) / Jon: Okay. / S3: Actually, Cameron can do it.", "nobody"),
        Row("\(ask) / Jon: Okay. / Cameron: I'm on it.", "nobody"),
        Row("\(ask) / Jon: Okay. / S3: Thanks. / Jon: Oh wait, I can't this week.", "nobody"),
        Row("\(ask) / Jon: Okay. / Jon: Oh wait, I can't this week.", "nobody"),
        Row("\(ask) / Jon: Okay. / S3: Thanks. / Jon: Sorry, I can't.", "nobody"),
        Row("Cameron: I'll draft the harbor budget. / S3: Thanks. / Cameron: Sorry, I can't.", "nobody"),
        Row("Cameron: I'll draft the harbor budget. / S3: Thanks. / S3: Actually, never mind.", "nobody"),
        Row("Cameron: I'll ask finance to draft the harbor budget.", "nobody"),
        Row("Cameron: I'll get my team to draft the harbor budget.", "nobody"),
        Row("Cameron: I'll tell my assistant to draft the harbor budget.", "nobody"),
        Row("Cameron: The harbor budget is late. / Cameron: I'll ask finance to draft it.", "nobody"),
        Row("Cameron: I'll ask finance to check the numbers and draft the harbor budget.", "nobody"),
        // Still theirs.
        Row("Cameron: Jon, could you draft the harbor budget? / Jon: Sure, Cameron.", "Jon Park"),
        Row("Cameron: Jon, could you draft the harbor budget? / Jon: Will do. / Jon: Thanks Cameron.", "Jon Park"),
        Row("\(ask) / Jon: Sure, I'll draft it and send it to Cameron.", "Jon Park"),
        Row("\(ask) / Jon: Okay. / S3: Thanks. / Jon: The venue is booked.", "Jon Park"),
        Row("\(ask) / Jon: Okay. / S3: Is the venue booked? / Jon: No, not yet.", "Jon Park"),
        Row("\(ask) / Jon: Okay. / S3: Could you also book the venue? / S3: Actually, never mind.", "Jon Park"),
        Row("\(ask) / Jon: Yes, will do.", "Jon Park"), Row("\(ask) / Jon: Sure, I'll take a look.", "Jon Park"),
        Row("\(ask) / Jon: Sure, leave it to me.", "Jon Park"), Row("\(ask) / Jon: Sure, we can.", "Jon Park"),
        Row("\(ask) / Jon: Okay. / S3: I still need the gate code. / Cameron: I'm on it.", "Jon Park"),
        Row("S3: The harbor budget is late. / Cameron: Right. / Cameron: I'll draft it.", "Cameron"),
        Row("Cameron: The harbor budget is late. / Cameron: I'll take care of the draft.", "Cameron"),
        Row("Cameron: I'll go ahead and draft the harbor budget.", "Cameron"),
        Row("Cameron: I'll call finance and draft the harbor budget.", "Cameron"),
    ])
    func aYesThatIsNone(row: Row) throws { try check(row) }

    /// The sentences of the summary need the same proof.
    @Test(arguments: [
        ("Cameron: Can you call the florist? / Cameron: I'll take care of the cake. / Jon: Sure.", "Cameron", false),
        ("Cameron: Can you call the florist? / Cameron: I'll take care of the cake. / Jon: Sure.", "Jon", false),
        (
            "Cameron: Jon, could you call the florist? / Cameron: I'll take care of the cake. / Jon: Sure.", "Cameron",
            false
        ),
        ("Cameron: Jon, could you call the florist? / Cameron: I'll take care of the cake. / Jon: Sure.", "Jon", true),
    ])
    func aSentenceSaysNoMore(talk: String, name: String, isKept: Bool) throws {
        let check = MeetingSummaryCheck(
            turns: Self.turns(talk, Self.everyone), startedAt: .distantPast, isEnglish: true,
            calendar: .init(identifier: .gregorian))
        let reply = try #require(
            MeetingSummaryReply("{\"kind\":\"overview\",\"text\":\"\(name) will call the florist.\",\"refs\":[3]}"))
        #expect(check.lines(reply).kept.isEmpty == !isKept)
    }

    // MARK: Nobody told apart

    /// A call whose people were not told apart reads as in 0.0.2: these are the owners its code gives the same talks, right
    /// or not. "?" is any of the others.
    @Test(arguments: [
        Row("?: Could you draft the harbor budget? / Me: Sure.", "Me"),
        Row("?: Jon, could you draft the harbor budget? / Me: Sure, I'll draft it tonight.", "Me"),
        Row("?: Jon, could you draft the harbor budget? / ?: Sure.", "Jon"),
        Row("?: Jon, could you draft the harbor budget? / Me: Okay, I'll draft it tonight.", "Jon"),
        Row("?: Jon, could you draft the harbor budget? / Me: I'm on it.", "Jon"),
        Row("?: Jon, could you draft the harbor budget? / Me: Yes, please.", "Me"),
        Row("?: Jon, could you draft the harbor budget? / Me: Okay. / Me: I'm on it.", "Jon"),
        Row("?: Jon, could you draft the harbor budget? / ?: Cameron, please book the venue. / Me: Sure.", "Jon"),
        Row("?: Jon, could you draft the harbor budget? / ?: Sorry, I can't. / Me: I'm on it.", "dropped"),
        Row("?: Jon, could you draft the harbor budget? / ?: I still need the gate code. / Me: I'm on it.", "dropped"),
        Row("?: Jon will draft the harbor budget. / ?: We also need a venue. / Me: I'm on it.", "Jon"),
        Row("?: Jon will draft the harbor budget. / Me: I'm on it.", "Jon"),
        Row("?: Jon, could you draft the harbor budget? / ?: Sorry, I mean Cameron. / Me: Sure.", "dropped"),
        Row("?: Jon, could you draft the harbor budget? / ?: Or Cameron? / Me: Sure.", "Jon"),
        Row("?: Jon, could you draft the harbor budget? / ?: Cameron, could you? / Me: Sure.", "Jon"),
        Row(
            "?: Jon, could you draft the harbor budget? / ?: When do you need it? / ?: Friday. / ?: Sorry, I can't.",
            "Jon"),
        Row("?: Jon, could you draft the harbor budget? / ?: It is for finance. / Me: Sorry, I can't.", "Jon"),
        Row("?: Could you draft the harbor budget? / Me: I can send you the numbers.", "Me"),
        Row("?: Could you draft the harbor budget? / Me: Okay, next topic.", "Me"),
        Row("?: Could you draft the harbor budget? / ?: Cameron, could you review it? / Me: Sure.", "Me"),
        Row("?: Could you draft the harbor budget? / ?: Could you book the venue? / Me: Sure.", "Me"),
        Row("?: Could you draft the harbor budget? / Me: Okay. / Me: Sorry, I can't.", "Me"),
        Row("?: Could you draft the harbor budget? / Me: Sorry, I can't.", "dropped"),
        Row("?: Could you draft the harbor budget? / ?: Sure.", "nobody"),
        Row("Me: Jon, could you draft the harbor budget? / ?: Sure.", "Jon"),
        Row("Me: Jon, could you draft the harbor budget? / ?: It is for finance.", "Jon"),
        Row("Me: Could you draft the harbor budget? / ?: Sure.", "nobody"),
        Row("?: Somebody has to draft the harbor budget. / Me: I'm on it.", "Me"),
        Row("Me: I'll remind him to draft the harbor budget.", "Me"),
    ])
    func withoutSpeakersNothingChanges(row: Row) throws { try check(row, []) }
}
