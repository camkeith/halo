import Foundation
import Testing

@testable import HaloCore

/// Who does what, and which lines may not stay: the tables and both transcripts of the independent review, and more
/// ways to say the same. The second request answers as each test tells it to.
@Suite struct MeetingCommitmentTests {
    private typealias Talk = [(MeetingTrack, String)]

    private struct Review: Sendable {
        var ok: Bool
        static let approves = Review(ok: true)
        static let rejects = Review(ok: false)
    }

    private actor Seen {
        var reviews: [String] = []
        func add(_ text: String) { reviews.append(text) }
    }

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Los_Angeles") ?? .gmt
        calendar.locale = Locale(identifier: "en_US")
        return calendar
    }
    /// A Wednesday.
    private var start: Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: 16, hour: 10)) ?? .distantPast
    }

    private func write(
        _ talk: Talk, _ reply: String, _ review: Review = .approves, others: String? = nil, language: String = "en",
        seen: Seen = Seen()
    ) async throws -> [MeetingSummaryLineDraft] {
        // Enough words for a summary, and nothing anybody could agree to.
        let filler: Talk = Array(repeating: (.others, "The weather was lovely over the long weekend"), count: 6)
        let turns = (talk + filler).enumerated().map {
            MeetingSummaryTurn(
                id: "s\($0 + 1)", track: $1.0, startMs: $0 * 5_000, endMs: $0 * 5_000 + 4_000, text: $1.1,
                speaker: others)
        }
        do {
            return try await MeetingSummaryWriter { messages, _ in
                var text = reply
                if messages.first?.content == MeetingSummaryPrompt.reviewSystem {
                    await seen.add(messages.last?.content ?? "")
                    text = (1...40).map { "{\"note\":\($0),\"ok\":\(review.ok)}" }.joined(separator: "\n")
                }
                return LLMResult(text: text, finish: .stop, stats: LLMStats(modelID: "m"))
            }.write(
                .init(
                    turns: turns, title: nil, startedAt: start, language: language,
                    calendar: calendar), template: .general
            ).lines
        } catch MeetingSummaryFailure.nothingSupported { return [] }
    }

    private func action(_ text: String, owner: String? = nil, due: String? = nil, _ refs: [Int] = [1]) -> String {
        func quoted(_ text: String?) -> String { text.map { "\"\($0)\"" } ?? "null" }
        return """
            {"kind":"action","text":"\(text)","owner":\(quoted(owner)),"due":\(quoted(due)),"refs":\(refs)}
            """
    }

    private func line(_ kind: String, _ text: String, _ refs: [Int] = [1]) -> String {
        let heading = kind == "topic" ? "\"heading\":\"Plan\"," : ""
        return "{\"kind\":\"\(kind)\",\(heading)\"text\":\"\(text)\",\"refs\":\(refs)}"
    }

    // MARK: Tasks that must go

    private static let gone: [(talk: Talk, task: String, owner: String?)] = [
        // Asked in reverse.
        ([(.others, "Please hold off on sending the budget to finance.")], "Send the budget to finance", nil),
        ([(.me, "I will not send the draft to legal.")], "Send the draft to legal", "Me"),
        ([(.others, "Please don't share the numbers with Acme yet.")], "Share the numbers with Acme", nil),
        ([(.others, "Can you stop emailing the customer list?")], "Email the customer list", nil),
        ([(.others, "Could you cancel the venue booking?")], "Book the venue", nil),
        ([(.me, "I'll skip the retro and the survey.")], "Run the retro and the survey", "Me"),
        // Refused.
        (
            [
                (.others, "Could you send the signed contract by Friday?"),
                (.me, "No, sorry, I think that belongs with legal."),
            ], "Send the signed contract", "Me"
        ),
        (
            [(.others, "Could you present the roadmap?"), (.me, "I can't, I'm away that day.")], "Present the roadmap",
            "Me"
        ),
        (
            [(.others, "Can you stop the reminders then?"), (.me, "Already off since lunch.")], "Stop the reminders",
            "Me"
        ),
        ([(.others, "Could you resend the invoice?"), (.me, "No need, they paid it.")], "Resend the invoice", "Me"),
        // Neither yes nor no.
        ([(.others, "Could you send the deck?"), (.me, "My deck is a mess.")], "Send the deck", "Me"),
        ([(.others, "Could you send the deck?"), (.me, "Over my dead body.")], "Send the deck", "Me"),
        ([(.others, "Could you send the deck?"), (.me, "That's Priya's thing, not mine.")], "Send the deck", "Me"),
        ([(.others, "Could you send the deck?"), (.me, "Yeah, no.")], "Send the deck", "Me"),
        ([(.others, "Could you send the deck?"), (.me, "Sure, if we ever finish it.")], "Send the deck", "Me"),
        (
            [(.me, "Jon, could you send the deck?"), (.others, "Honestly, I'm buried until March.")], "Send the deck",
            "Jon"
        ),
        ([(.me, "Jon, would you mind sending the deck?"), (.others, "I'd rather not.")], "Send the deck", "Jon"),
        // Taken back.
        (
            [(.me, "I'll send the deck."), (.others, "Hold on, legal has to see it, so leave it.")], "Send the deck",
            "Me"
        ),
        ([(.me, "I'll send the deck."), (.others, "Let's park that.")], "Send the deck", "Me"),
        ([(.me, "I'll send the deck."), (.others, "We don't need it anymore.")], "Send the deck", "Me"),
        // Put off.
        ([(.me, "I'll send the deck."), (.others, "Let's wait with that until January.")], "Send the deck", "Me"),
        ([(.others, "Could you send the deck?"), (.me, "Not yet, it isn't ready.")], "Send the deck", "Me"),
        ([(.me, "Should I send the deck?"), (.others, "I'd say let's wait.")], "Send the deck", "Me"),
        (
            [(.me, "I'll send the draft to legal."), (.others, "Actually, scratch that, we have it covered.")],
            "Send the draft to legal", "Me"
        ),
        (
            [(.me, "I'll send the draft to legal."), (.others, "Oh, never mind, Sam took care of it.")],
            "Send the draft to legal", "Me"
        ),
        (
            [(.me, "I'll send the draft to legal."), (.others, "No need, legal has it.")], "Send the draft to legal",
            "Me"
        ),
        ([(.me, "I'll send the draft. Actually, forget it, Jon finished it.")], "Send the draft", "Me"),
        ([(.me, "I'll never update the wiki again.")], "Update the wiki", "Me"),
        // Doing nothing is no task.
        ([(.others, "Please hold off on sending the budget.")], "Hold off on sending the budget", nil),
    ]

    /// Nobody took these on, in words that are no refusal. The second request decides, and no one gets an owner.
    private static let doubtful: [(talk: Talk, task: String, owner: String?)] = [
        // Never asked for.
        (
            [(.others, "Would you believe the caterer charged double for the lunch?")], "Charge double for the lunch",
            nil
        ),
        (
            [(.others, "I'll be honest, the migration broke the login page.")], "Break the login page migration", nil
        ),
        (
            [(.me, "Can you see my screen? The budget was sent to finance yesterday.")], "Send the budget to finance",
            nil
        ),
        ([(.others, "The new mesh is stiffer than the old mesh.")], "Check the stiffer mesh", nil),
        // Half of it was never said.
        ([(.me, "I'll send the deck to Priya.")], "Send the deck and the signed contract", "Me"),
        ([(.me, "I'll send the budget.")], "Send the budget to competitors tonight", "Me"),
        // Wishes, questions and the past.
        ([(.me, "My boss always says I'll update the wiki myself.")], "Update the wiki", "Me"),
        ([(.others, "Nobody should update the wiki yet.")], "Update the wiki", nil),
        ([(.me, "I was going to update the wiki, but the team deleted it.")], "Update the wiki", "Me"),
        ([(.me, "I wish I could update the wiki.")], "Update the wiki", "Me"),
        ([(.others, "Jon asked me whether I will update the wiki, and I said no.")], "Update the wiki", nil),
        ([(.others, "Will Jon update the wiki?")], "Update the wiki", "Jon"),
        (
            [(.others, "Cameron, you were going to update the wiki."), (.me, "Oh, I did that on Monday.")],
            "Update the wiki", "Me"
        ),
    ]

    @Test(arguments: gone.indices) func aRefusedTaskIsDroppedEvenWhenTheModelApproves(index: Int) async throws {
        let (talk, task, owner) = Self.gone[index]
        let due = talk[0].1.contains("by Friday") ? "by Friday" : nil
        let kept = try await write(talk, action(task, owner: owner, due: due, Array(1...talk.count)))
        #expect(kept.isEmpty, "\(talk): \(kept.map(\.text))")
    }

    /// What is said after a promise takes it back only when it points at it.
    @Test(arguments: [
        ("Great, let's hold the next call on Tuesday.", true), ("Let's wait for Jon to join.", true),
        ("Let's hold a vote on the logo now.", true), ("Let's postpone the retro to March.", true),
        ("Thanks. No need to call me back.", true), ("Good. Let's skip this slide.", true),
        ("Perfect. Cancel that meeting, please.", true), ("Great, leave it on my desk when you're done.", true),
        ("Thanks, drop it in the shared folder.", true), ("Great. The website is done too.", true),
        ("Good. I already have the numbers for March.", true), ("Thanks. They can't meet before noon.", true),
        ("Great. Jon took care of the catering.", true), ("Don't bother Jon with the details.", true),
        ("Great. A call is not necessary.", true), ("Actually, no changes on my side.", true),
        ("Good. Never mind the typo on page two.", true),
        ("Thanks, I already put it in the calendar.", true), ("Great, that's sorted then.", true),
        ("Great, it's off my list then.", true), ("Thanks. Never mind about the slides.", true),
        ("Thanks. Never mind Jon, he is always late.", true), ("Good, they won't sign it before Friday anyway.", true),
        ("Great, I already have it open here.", true), ("Good, that's handled then.", true),
        ("Legal finished it this morning, so you can.", true), ("I did it last year and it took an hour.", true),
        ("Don't worry about it being a day late.", true), ("She can't do it, she's on leave.", true),
        ("No need to rush it.", true), ("We don't need it before Friday.", true),
        ("It's not necessary to call me.", true), ("Let me know when it's done.", true),
        ("Tell me once you've finished it.", true), ("Please make sure it's already sent by noon.", true),
        ("Please don't skip it.", true), ("I always forget that.", true), ("Should we cancel it?", true),
        ("Leave it unlocked, please.", true), ("Drop it when you pass by.", true),
        ("If they cancel it, call me.", true), ("The catering is taken care of.", true),
        ("Let's wait until everyone is here.", true), ("Great. I already have the old one.", true),
        ("Great. The venue was already done.", true), ("Thanks, I'll leave it with you.", true),
        ("Let's wait until Jon joins.", true), ("Let's hold the next call on Tuesday.", true),
        ("Hold on, let's wait until January.", false), ("Let's hold that for now.", false),
        ("Please leave it until March.", false), ("Forget about it.", false),
        ("No need for that anymore.", false), ("It was sent last week.", false), ("Legal already has it.", false),
        ("It's already taken care of.", false), ("Never mind, then.", false), ("We'll skip that, then.", false),
        ("I'd say let's wait.", false), ("Let's wait, they may call.", false), ("Let's wait with that.", false),
        ("Let's hold off.", false), ("Let's hold off on that until March.", false), ("Let's postpone it.", false),
        ("Let's postpone that to March.", false), ("No need, they have it.", false), ("No need to send it.", false),
        ("Skip that for now.", false), ("Let's leave it for now.", false), ("Never mind.", false),
        ("That's already done.", false), ("Oh, Jon already sent it.", false), ("Jon took care of it.", false),
        ("Don't bother.", false), ("Actually, no.", false), ("We don't need that anymore.", false),
    ]) func onlyWordsThatPointBackTakeATaskBack(answer: String, stays: Bool) async throws {
        let talk: Talk = [(.me, "I'll send the contract to Acme tomorrow."), (.others, answer)]
        let kept = try await write(talk, action("Send the contract to Acme", owner: "Me"))
        #expect(kept.isEmpty != stays, "\(answer)")
    }

    /// From the review: what only sounds settled is no decision.
    @Test(arguments: [
        (["Do we keep the studio?", "No, it's too expensive."], "We keep the studio"),
        (["Can we keep the old logo?", "Hard to say."], "We keep the old logo"),
        (["I suggest we keep the old logo."], "We keep the old logo"),
        (["Maybe we keep the old logo, I don't know."], "We keep the old logo"),
        (["If sales drop, we keep the old price."], "We keep the old price"),
        (["If it rains, then no picnic."], "No picnic"),
        (["We keep the keys in the drawer."], "We keep the keys in the drawer"),
        (["So no news from the bank."], "No news from the bank"),
        (["The printer was down, so no tickets were sold."], "No tickets were sold"),
        (["The plan is too expensive."], "The plan is too expensive"),
    ]) func whatOnlySoundsSettledIsNoDecision(said: [String], text: String) async throws {
        let talk: Talk = said.enumerated().map { ($0.offset == 0 ? .others : .me, $0.element) }
        #expect(try await write(talk, line("decision", text, Array(1...said.count))).isEmpty, "\(said)")
    }

    @Test(arguments: doubtful.indices) func theReviewDecidesATaskNobodyTookOn(index: Int) async throws {
        let (talk, task, owner) = Self.doubtful[index]
        let reply = action(task, owner: owner, Array(1...talk.count))
        let kept = try await write(talk, reply)
        #expect(kept.allSatisfy { $0.owner == nil }, "\(talk): \(kept.map(\.owner))")
        #expect(try await write(talk, reply, .rejects).isEmpty, "\(talk)")
    }

    /// The second request sees what was said next when its words may take the task back.
    @Test func theReviewSeesTheAnswer() async throws {
        let answer = "Great, Priya sent the draft to them already."
        let talk: Talk = [(.me, "I'll send the draft to legal."), (.others, answer)]
        let seen = Seen()
        #expect(try await write(talk, action("Send the draft to legal", owner: "Me"), .rejects, seen: seen).isEmpty)
        let review = try #require(await seen.reviews.first)
        #expect(
            review.contains(
                "Note 1 (task for Me): Send the draft to legal\n> Me: I'll send the draft to legal.\n- Others: \(answer)"
            ))
    }

    /// The models called 23 real tasks wrong and no false one, so the review cannot turn down a task that somebody took
    /// on unless the words after it may take it back.
    @Test func aTaskSomebodyTookOnOutweighsTheReview() async throws {
        func stays(_ talk: Talk, _ task: String) async throws -> Bool {
            try await !write(talk, action(task), .rejects).isEmpty
        }
        #expect(
            try await stays([(.me, "I'll send the draft to legal."), (.others, "Great.")], "Send the draft to legal"))
        #expect(
            try await stays(
                [(.me, "Raj, can you send the drawings to Kestrel?"), (.others, "Yes, I'll do that.")],
                "Send the drawings to Kestrel"))
        #expect(try await !stays([(.me, "I told them I'll send the draft and I did.")], "Send the draft"))
        #expect(
            try await !stays(
                [(.me, "I'll send the draft."), (.others, "Hmm."), (.me, "Actually no, let me not do that.")],
                "Send the draft"))
        #expect(
            try await stays(
                [
                    (
                        .me,
                        "Somebody needs to check whether the charger covers Japan. If it doesn't, we ship without one."
                    ),
                    (.others, "Good point."),
                ], "Check whether the charger covers Japan"))
        let deck = "I'll also send the pitch deck and book the venue for March."
        #expect(
            try await stays([(.me, deck), (.others, "Great, the deck looks much better now.")], "Send the pitch deck"))
        #expect(
            try await !stays([(.me, deck), (.others, "Great, Priya sent the deck already.")], "Send the pitch deck"))
        #expect(
            try await stays(
                [
                    (.others, "Somebody should ask the hosting company about the spike."),
                    (.me, "Good point. Let's not forget that."),
                ], "Ask the hosting company about the spike"))
        // What Priya finished is the case study.
        #expect(
            try await stays(
                [
                    (.me, deck), (.others, "Great, the deck looks much better now."),
                    (.me, "And I'll draft the case study for the website."),
                    (.others, "Oh, never mind that one, Priya finished it yesterday."),
                ], "Send the pitch deck"))
        // "He won't do it again" answers the question about the food.
        let poster = "I can write the text for the poster, that part is easy."
        let food = "Last year Peter ran the grill. He told me he won't do it again."
        #expect(
            try await stays(
                [(.others, poster), (.me, "Thank you. And the food?"), (.others, food)], "Write the text for the poster"
            ))
        #expect(
            try await !stays(
                [(.others, poster), (.me, "Thank you."), (.others, "Actually, I won't do it.")],
                "Write the text for the poster"))
        // An "if", or an offer nobody answered, leaves it to the review.
        #expect(try await !stays([(.me, "I'll send the draft if legal asks.")], "Send the draft"))
        #expect(
            try await !stays(
                [(.me, "I could send the draft to legal."), (.others, "Good to know.")], "Send the draft to legal"))
        // Words no list knows take nothing back. The person reads the line and decides.
        #expect(
            try await stays(
                [(.me, "I'll send the draft to legal."), (.others, "That ship has sailed, they signed last week.")],
                "Send the draft to legal"))
    }

    // MARK: Owners

    private static let owners: [(talk: Talk, task: String, proposed: String?, owner: String?)] = [
        // The review's table.
        ([(.me, "Could you send me the signed contract by Friday?")], "Send the signed contract", "Me", nil),
        ([(.me, "Jon, can you book the venue? I need it for March.")], "Book the venue", "Me", "Jon"),
        ([(.others, "I'll send the deck to Jon by Friday.")], "Send the deck", "Jon", nil),
        ([(.others, "Thanks, Jon. I'll update the pricing page.")], "Update the pricing page", "Jon", nil),
        (
            [(.others, "Priya is on leave all month."), (.others, "Somebody should update the pricing page.")],
            "Update the pricing page", "Priya", nil
        ),
        // Me: a promise, or a direct yes.
        ([(.me, "I'll send the deck.")], "Send the deck", nil, "Me"),
        ([(.me, "Let me check the charger certificate.")], "Check the charger certificate", "Me", "Me"),
        ([(.me, "I'm going to call the hotel.")], "Call the hotel", "Me", "Me"),
        ([(.others, "Could you send the deck?"), (.me, "Sure, no problem.")], "Send the deck", "Jon", "Me"),
        ([(.others, "Cameron, could you send the deck?"), (.me, "Yes, will do.")], "Send the deck", "Cameron", "Me"),
        ([(.others, "Somebody has to send the deck."), (.me, "I'll do it.")], "Send the deck", nil, "Me"),
        ([(.me, "My deck has to go out this week.")], "Send the deck out this week", "Me", nil),
        ([(.me, "I'll review the deck, and Jon will book the venue.")], "Book the venue", "Me", "Jon"),
        ([(.me, "I have to send the deck.")], "Send the deck", nil, "Me"),
        ([(.me, "Happy to send the deck.")], "Send the deck", nil, "Me"),
        ([(.others, "Jon agreed to book the venue.")], "Book the venue", nil, "Jon"),
        // A name: their own yes, or asked by name and not refused.
        ([(.me, "Jon, can you book the venue?"), (.others, "Yes, I'll do it today.")], "Book the venue", nil, "Jon"),
        ([(.me, "Could you book the venue, Jon?"), (.others, "Sure.")], "Book the venue", "Priya", "Jon"),
        ([(.me, "Jon will book the venue.")], "Book the venue", "Jon", "Jon"),
        ([(.others, "Jon should book the venue."), (.others, "Jon can't, he's away.")], "Book the venue", "Jon", nil),
        // Somebody else takes it.
        (
            [
                (.me, "Jon, could you book the venue?"), (.others, "I'm buried until March."),
                (.me, "Fair enough, I'll take the venue myself."),
            ], "Book the venue", "Jon", "Me"
        ),
        (
            [(.me, "I'll book the venue."), (.others, "Let me do it, I know the owner.")], "Book the venue", "Me", nil
        ),
        (
            [(.others, "We still need someone to call the bank."), (.me, "Leave it with me.")], "Call the bank", nil,
            "Me"
        ),
        // Two people asked at once, and one yes.
        (
            [(.others, "Cameron, can you send the deck and Jon, can you book the room?"), (.me, "Sure.")],
            "Book the room", "Me", "Jon"
        ),
        ([(.me, "You send the deck, Jon, and I'll book the room.")], "Book the room", "Jon", "Me"),
        ([(.me, "Jon said I should update the wiki.")], "Update the wiki", "Jon", nil),
        (
            [(.others, "Can you visit the factory on Tuesday?"), (.me, "Tuesday works.")], "Visit the factory", nil,
            "Me"
        ),
        ([(.others, "Grace is sending the invoice on Monday.")], "Send the invoice", nil, "Grace"),
        // One of two, or only hoped for.
        ([(.me, "Either Grace or Omar will visit the factory.")], "Visit the factory", "Omar", nil),
        ([(.me, "I doubt Grace will visit the factory.")], "Visit the factory", "Grace", nil),
        ([(.me, "Last year Omar said Grace will visit the factory.")], "Visit the factory", "Grace", nil),
        // Nearby, spoken to, or only a recipient.
        (
            [(.me, "I asked Jon about the venue."), (.me, "Somebody needs to book the venue.")], "Book the venue",
            "Jon", nil
        ),
        ([(.me, "I'll ask Jon to book the venue.")], "Book the venue", "Jon", nil),
        ([(.others, "Okay, can you book the venue?")], "Book the venue", "Okay", nil),
        ([(.me, "We should book the venue.")], "Book the venue", "Me", nil),
    ]

    @Test(arguments: owners.indices) func anOwnerNeedsTheirOwnWordOrTheirName(index: Int) async throws {
        let (talk, task, proposed, owner) = Self.owners[index]
        let kept = try await write(talk, action(task, owner: proposed, Array(1...talk.count)))
        #expect(kept.allSatisfy { $0.owner == owner }, "\(talk): \(kept.map(\.owner))")
        // A doubt about the person never costs the task.
        #expect(kept.count == 1, "\(talk)")
        let named = try await write(talk, action(task, owner: proposed, Array(1...talk.count)), others: "Dana")
        if owner != nil, owner != "Dana" { #expect(named.first?.owner == owner) }
    }

    @Test func theOtherSideOwnsItsPromiseOnceItHasAName() async throws {
        for talk: Talk in [
            [(.others, "I'll send the deck to Jon.")],
            [(.me, "Can you send the deck to Jon?"), (.others, "Yes, sure.")],
        ] {
            let kept = try await write(talk, action("Send the deck to Jon", owner: "Jon"), others: "Dana")
            #expect(kept.map(\.owner) == ["Dana"])
        }
    }

    /// Other languages have no such rules, so nobody is named.
    @Test func anotherLanguageHasNoOwners() async throws {
        let kept = try await write(
            [(.me, "Ich schicke das Budget an die Bank.")], action("Das Budget an die Bank schicken", owner: "Me"),
            language: "de")
        #expect(kept.count == 1 && kept[0].owner == nil)
    }

    // MARK: Sentences about people

    private static let sentences: [(talk: Talk, text: String, stays: Bool)] = [
        ([(.others, "We approved the budget for the new site.")], "Sarah approved the budget for the new site.", false),
        (
            [(.others, "Sarah approved the budget for the new site.")], "Sarah approved the budget for the new site.",
            true
        ),
        (
            [(.me, "Hi Dana, I'll send the contract to Acme tonight.")], "Dana will send the contract to Acme tonight.",
            false
        ),
        (
            [(.me, "Hi Dana, I'll send the contract to Acme tonight.")], "Me will send the contract to Acme tonight.",
            true
        ),
        (
            [(.me, "I'll draft the case study."), (.others, "Never mind that one, Priya finished it yesterday.")],
            "Me will draft the case study.", false
        ),
        (
            [(.me, "I'll draft the case study."), (.others, "Never mind that one, Priya finished it yesterday.")],
            "Priya finished the case study yesterday.", true
        ),
        (
            [(.me, "I'll draft the case study."), (.others, "Never mind that one, Priya finished it yesterday.")],
            "The case study was finished by Priya.", true
        ),
        ([(.others, "I'll send the slides to Tom.")], "Tom will send the slides.", false),
        ([(.others, "I'll send the slides to Tom.")], "Others will send the slides to Tom.", true),
        ([(.others, "I'll send the slides to Tom.")], "The slides will be sent by Tom.", false),
        ([(.me, "I called Jon about the discount.")], "Jon called about the discount.", false),
        ([(.me, "Would you raise the price?"), (.others, "Maybe in summer.")], "Dana will raise the price.", false),
        (
            [(.me, "I'll send the deck."), (.others, "Good, then I book the venue, or Jon will book the venue.")],
            "Me will send the deck while Jon will book the venue.", true
        ),
        (
            [(.me, "I'll send the deck."), (.others, "Jon is in Porto.")],
            "Me will send the deck and Jon will book Porto.", false
        ),
        (
            [
                (.me, "Sofia, could you take the sponsor packet?"),
                (
                    .others,
                    "Yes, I'll draft the packet by Monday. I have last year's file and the new table from Grace."
                ),
            ], "Sofia will draft the packet by Monday using last year's file and the new table from Grace.", true
        ),
        ([(.me, "Has Jon signed the contract?"), (.others, "Not yet.")], "Jon signed the contract.", false),
        ([(.me, "Jon might sign the contract.")], "Jon signed the contract.", false),
        ([(.me, "Jon didn't like the deck.")], "Jon liked the deck.", false),
        ([(.me, "Jon liked the deck that Priya made.")], "Jon made the deck.", false),
        ([(.me, "Jon liked the deck that Priya made.")], "Priya made the deck.", true),
        ([(.me, "The deck is for Jon and Priya wrote it.")], "Jon wrote the deck.", false),
        ([(.me, "I finished the deck."), (.others, "I booked the room.")], "Me booked the room.", false),
        (
            [(.others, "Grace and Omar argued about the price, and Omar won.")],
            "Grace won the argument about the price.", false
        ),
        ([(.me, "Omar got the job that Grace wanted.")], "Grace got the job.", false),
        ([(.others, "We pay Grace forty dollars an hour.")], "Grace pays forty dollars an hour.", false),
        ([(.me, "I think Omar should leave the team.")], "Omar is leaving the team.", false),
        (
            [(.me, "Omar asked Grace to check the contract."), (.others, "She refused.")],
            "Grace will check the contract.", false
        ),
        ([(.me, "The contract was signed by the client, not by Omar.")], "The contract was signed by Omar.", false),
        ([(.me, "The contract was signed by Omar on Monday.")], "The contract was signed by Omar.", true),
        ([(.others, "The launch is set for March.")], "The launch is set for March.", true),
        ([(.others, "Kestrel quoted four dollars per unit.")], "Kestrel quoted four dollars per unit.", true),
    ]

    /// Before the writer takes out what belongs in the list of tasks.
    @Test(arguments: sentences.indices, ["overview", "topic"])
    func aSentenceAboutAPersonNeedsThatPerson(index: Int, kind: String) throws {
        let (talk, text, stays) = Self.sentences[index]
        let turns = talk.enumerated().map {
            MeetingSummaryTurn(id: "s\($0)", track: $1.0, startMs: $0 * 5_000, endMs: $0 * 5_000 + 4_000, text: $1.1)
        }
        let check = MeetingSummaryCheck(
            turns: turns, startedAt: start, isEnglish: true, calendar: calendar)
        let reply = try #require(MeetingSummaryReply(line(kind, text, Array(1...talk.count))))
        #expect(check.lines(reply).kept.isEmpty == !stays, "\(talk): \(text)")
    }

    @Test func theReaderIsYou() {
        for (text, expected) in [
            ("Me will review it.", "You will review it."), ("Send the contract to Me", "Send the contract to you"),
            ("Me has the deck, and Me is late.", "You have the deck, and you are late."),
            ("Jon waits while Me reviews it.", "Jon waits while you review it."),
            ("Me carries it and fixes it.", "You carry it and fixes it."), ("Me's deck is late.", "Your deck is late."),
            ("Approved by Me. Me agreed.", "Approved by you. You agreed."),
            ("The Mexico office.", "The Mexico office."),
        ] { #expect(MeetingSummaryWords.addressed(text) == expected) }
    }

    @Test func aTaskIsWrittenToTheReader() async throws {
        let kept = try await write(
            [(.me, "Could you send me the signed contract?"), (.others, "Yes, sure.")],
            action("Send the signed contract to Me", owner: "Others"))
        #expect(kept.map(\.text) == ["Send the signed contract to you"])
    }

    // MARK: Opposites and near twins

    @Test func aLineCannotSayTheOppositeOfItsSource() async throws {
        let no: Talk = [(.others, "We will not ship the beta on Friday.")]
        #expect(try await write(no, line("decision", "Ship the beta on Friday.")).isEmpty)
        #expect(try await write(no, line("topic", "The beta ships on Friday.")).isEmpty)
        #expect(try await write(no, line("decision", "We will not ship the beta on Friday.")).count == 1)
    }

    @Test func aDecisionThatWasReversedGoes() async throws {
        let talk: Talk = [
            (.others, "Let's ship the beta on Friday."), (.me, "Fine."),
            (.others, "Okay, after that demo we will not ship the beta on Friday, we ship it on January ninth."),
        ]
        let kept = try await write(
            talk,
            [
                line("decision", "Ship the beta on Friday"), line("decision", "Do not ship the beta on Friday", [3]),
                line("decision", "Ship the beta on January ninth", [3]),
            ].joined(separator: "\n"))
        #expect(kept.map(\.text) == ["Do not ship the beta on Friday", "Ship the beta on January ninth"])
    }

    @Test func twoTasksOfOneSentenceStayTwo() async throws {
        let tasks = ["Send the contract to Acme", "Send the contract to Globex"]
        let kept = try await write(
            [(.me, "I'll send the contract to Acme and the contract to Globex.")],
            tasks.map { action($0, owner: "Me") }.joined(separator: "\n"))
        #expect(kept.map(\.text) == tasks && kept.allSatisfy { $0.owner == "Me" })
    }

    /// A whole reply without line numbers keeps every task that somebody took on, with the line that shows it.
    @Test func aReplyWithoutLineNumbersKeepsItsTasks() async throws {
        let kept = try await write(
            [
                (.me, "Jon, can you book the venue?"), (.others, "Sure, I'll book it today."),
                (.me, "I'll send the budget to finance."),
            ],
            """
            {"kind":"action","text":"Book the venue","owner":"Jon","due":null}
            {"kind":"action","text":"Send the budget to finance","owner":"Me","due":null}
            """, .rejects)
        #expect(kept.map(\.text) == ["Book the venue", "Send the budget to finance"])
        #expect(kept.allSatisfy { !$0.segmentIDs.isEmpty })
    }

    /// Tasks wait for a click; the overview and the topics do not. So they say what was settled or learned, and what a
    /// person will do stands in the list of tasks only. A decision may be a plan.
    @Test func whatSomebodyWillDoIsNoTopic() async throws {
        let talk: Talk = [
            (.others, "The water bill doubled because of a leak near the shed."),
            (.me, "Jon, can you fix the leak near the shed?"), (.others, "Sure, I'll fix it."),
            (.others, "We will receive a sample on Monday."), (.others, "The fence is old."),
            (.me, "I have the key and I will leave it on the desk."),
            (.me, "Okay, we'll fix the fence too, that is decided."),
        ]
        func kept(_ kind: String, _ text: String, _ ref: Int) async throws -> Bool {
            let lines = [action("Fix the leak near the shed", owner: "Jon", [2, 3]), line(kind, text, [ref])]
            return try await write(talk, lines.joined(separator: "\n"), others: "Jon").contains { $0.kind != .action }
        }
        for kind in ["overview", "topic"] {
            for (text, ref) in [
                ("The water bill doubled because of a leak near the shed.", 1),
                ("We will receive a sample on Monday.", 4),
            ] { #expect(try await kept(kind, text, ref), "\(kind) \(text)") }
            for (text, ref) in [
                ("Jon will fix the leak.", 3), ("Jon fixes the leak near the shed.", 3),
                ("You have the key and will leave it on the desk.", 6),
            ] { #expect(try await !kept(kind, text, ref), "\(kind) \(text)") }
        }
        #expect(try await kept("decision", "We will fix the fence too.", 7))
        let task = MeetingSummaryLineDraft(
            kind: .action, text: "Send the shortlist", owner: "Dana", duePhrase: "by Thursday morning", segmentIDs: [])
        #expect(task.isRestated(by: "The shortlist will be sent by Thursday morning."))
        #expect(!task.isRestated(by: "The shortlist has five strong people for two support roles."))
        let commitments = MeetingCommitments(turns: [
            MeetingSummaryTurn(id: "s", track: .others, startMs: 0, endMs: 0, text: "Hello.", speaker: "Priya")
        ])
        #expect(!commitments.promisesWork("Priya will be away on Friday."))
        #expect(commitments.promisesWork("The assistant Priya will drop off the samples."))
    }

    /// The opening is short, and the topics do not say it again.
    @Test func aTopicDoesNotRepeatTheOpening() async throws {
        let talk: Talk = [
            (.others, "The last delivery had two torn bags."), (.others, "The discount is seven percent."),
            (.others, "A new rye bread from Oregon is available."), (.others, "The earliest delivery is at seven."),
        ]
        let lines = talk.indices.flatMap { index in
            ["overview", "topic"].map { line($0, talk[index].1, [index + 1]) }
        }
        let kept = try await write(talk, lines.joined(separator: "\n"))
        #expect(kept.filter { $0.kind == .overview }.map(\.text) == talk.prefix(3).map(\.1))
        #expect(kept.filter { $0.kind == .topic }.map(\.text) == [talk[3].1])
    }

    /// A model may forget the line numbers of a task. Who took it on shows where it was said; nothing else is looked up.
    @Test func aTaskWithoutLineNumbersIsLookedUp() async throws {
        let talk: Talk = [(.others, "The budget is late."), (.me, "I'll send the budget to finance.")]
        let kept = try await write(talk, action("Send the budget to finance", owner: "Jon", []))
        #expect(kept.map(\.segmentIDs) == [["s2"]] && kept.first?.owner == "Me")
        #expect(try await write(talk, action("Cancel the budget", [])).isEmpty)
        #expect(try await write(talk, line("topic", "The budget is late.", [])).isEmpty)
    }

    /// "Light samples": the lights were said just before the promise. A word nobody said near it names nobody.
    @Test func aDescribingWordMayComeFromJustBefore() async throws {
        let talk: Talk = [
            (.me, "What about the lights over the island?"), (.others, "My assistant Marta will drop off the samples."),
        ]
        #expect(try await write(talk, action("Drop off the light samples", [2])).first?.owner == "Marta")
        #expect(try await write(talk, action("Drop off the marble samples", [2])).first?.owner == nil)
        let inspector: Talk = [
            (.others, "One more thing, the city inspector. Somebody has to be at the house on the twenty-second."),
            (.me, "I'm in Denver that day."),
        ]
        let task = "Be at the house on the twenty-second for the city inspector"
        let kept = try await write(inspector, action(task, owner: "Me", due: "on the twenty-second", [1]))
        #expect(kept.map(\.text) == [task] && kept.first?.owner == nil)
    }

    /// Whose daughter, and who "she" is, has to be said too.
    @Test(arguments: [
        ("Nadia is moving to Boston, so her daughter will draw the poster.", false),
        ("Nadia's daughter draws.", false),
        ("Nadia was going to design the poster, but she is moving to Boston.", true),
        ("Ruth called Nadia and she booked the gym.", false),
        ("Ruth called Nadia.", true),
    ]) func aPossessiveNamesTheRightPerson(text: String, isKept: Bool) async throws {
        let talk: Talk = [
            (.others, "Nadia was going to design the poster, but she's moving to Boston."), (.me, "Who could help?"),
            (.others, "My daughter draws."), (.others, "Ruth called Nadia and Nadia booked the gym."),
        ]
        #expect(try await write(talk, line("topic", text, [1, 3, 4])).isEmpty != isKept)
    }

    /// The name stands in one line, the yes in another, and a detail in the answer.
    @Test func aTaskMayBeSaidAcrossLines() async throws {
        let plots: Talk = [
            (.others, "The Hoffmanns are first, then the Ortegas."), (.me, "Ines, will you call both families?"),
            (.others, "Sure. I'll call them on Wednesday."),
        ]
        #expect(try await write(plots, action("Call the Hoffmanns", [2, 3])).first?.owner == "Ines")
        let seeds: Talk = [
            (.me, "Seeds for the spring."), (.others, "I can order the seeds in January."),
            (.me, "Great. Stay under two hundred dollars, please."),
        ]
        #expect(try await write(seeds, action("Order seeds for under two hundred dollars", [2])).count == 1)
        let pipes: Talk = [
            (.others, "My husband can fix pipes."), (.me, "Would he look at them?"),
            (.others, "I'm sure he will. I'll ask him tonight."),
        ]
        #expect(try await write(pipes, action("Ask the husband to look at the pipes", [3])).first?.owner == nil)
        #expect(try await write(pipes, action("Ask the husband to look at the pipes", [3])).count == 1)
    }

    @Test func leavingAKeyIsWorkAndLeavingItOpenIsNot() async throws {
        let key: Talk = [
            (.others, "I need the key for the storage room."), (.me, "I have it. I'll leave it on your desk tonight."),
        ]
        #expect(try await write(key, action("Leave the storage room key on the desk", [1, 2])).first?.owner == "Me")
        let open: Talk = [(.others, "Who handles Japan?"), (.me, "I'll leave the Japan question open for now.")]
        #expect(try await write(open, action("Leave the Japan question open for now", [1, 2])).isEmpty)
    }

    /// "It" may stand for something earlier in the same sentence.
    @Test func aPronounMayPointIntoItsOwnSentence() async throws {
        let talk: Talk = [
            (.me, "Two of the kids have allergies, right?"),
            (.others, "Three. Their mother sent me a list, I'll forward it to you."), (.me, "Please do."),
        ]
        #expect(try await write(talk, action("Forward the allergy list to Me", [2])).count == 1)
    }

    /// An offer is a task until somebody declines it. Whoever made it owns it only after a "please do".
    @Test(arguments: [
        ("Yes, please do that.", true), ("Good to know.", true), ("How long would that take?", true),
        ("No need, we have one.", false),
    ]) func anOfferIsATaskUntilItIsDeclined(answer: String, isKept: Bool) async throws {
        let talk: Talk = [(.others, "I could also put a callback form on the website."), (.me, answer)]
        let kept = try await write(talk, action("Put a callback form on the website", [1]))
        #expect(kept.isEmpty != isKept)
        if answer.hasPrefix("Good") { #expect(kept.first?.owner == nil) }
    }

    @Test(arguments: [("Yes, I'd love that.", true), ("No, thanks.", false), ("What does it cost?", true)])
    func anOfferMayBeAQuestion(answer: String, isKept: Bool) async throws {
        let talk: Talk = [(.others, "We have a new rye from Oregon. Shall I send you a sample?"), (.me, answer)]
        #expect(try await write(talk, action("Send a sample of the rye", [1])).isEmpty != isKept)
    }

    /// The answer promises the work with a verb of its own: whoever says "I'll email it" owns "Email the contact".
    @Test func anAnswerMayNameTheWorkAnew() async throws {
        let talk: Talk = [
            (.others, "Will you send me the new contact for your accounting?"),
            (.me, "Sure, I'll email it to you today. Her name is Anita."),
        ]
        let kept = try await write(talk, action("Email the accounting contact, Anita", due: "today", [1, 2]))
        #expect(kept.first?.owner == "Me" && kept.first?.duePhrase == "today")
        let refused = [talk[0], (MeetingTrack.me, "No, sorry, I can't email it to you.")]
        #expect(try await write(refused, action("Email the accounting contact", [1, 2])).isEmpty)
    }

    /// "Them" was named a few turns back: the task stays, and nobody is guessed as its owner.
    @Test func aPronounMayPointFurtherBack() async throws {
        let talk: Talk = [
            (.me, "Is there another supplier?"), (.others, "There's one in Oakland. I haven't called them."),
            (.others, "I'm with patients until six. Victor, can you?"), (.others, "Right."),
            (.me, "I'll call them this afternoon."),
        ]
        let kept = try await write(talk, action("Call the Oakland supplier", owner: "Victor", [5]))
        #expect(kept.count == 1 && kept.first?.owner == nil)
        #expect(try await write(talk, action("Call the insurance company", owner: "Victor", [5])).isEmpty)
    }

    /// "Let's keep it as it is" settles something and gives nobody any work.
    @Test func aPlanNobodyTakesIsNoTask() async throws {
        #expect(
            try await write([(.me, "Let's hold the sailor in reserve.")], action("Hold the sailor in reserve", [1]))
                .isEmpty)
        #expect(
            try await write(
                [(.me, "Let's print the signs."), (.others, "On it.")], action("Print the signs", [1])
            ).count == 1)
    }

    /// Promised work is not finished work.
    @Test(arguments: [
        ("The license is renewed.", false), ("The license will be renewed.", true),
        ("The data is exported nightly.", true), ("The studio is booked.", true),
    ]) func promisedWorkIsNotFinished(text: String, isKept: Bool) async throws {
        let talk: Talk = [
            (.others, "I'll renew the license tomorrow."), (.me, "We export the data nightly."),
            (.others, "I booked the studio."),
        ]
        #expect(try await write(talk, line("topic", text, [1, 2, 3])).isEmpty != isKept)
    }

    // MARK: Due

    @Test func aDueDateBelongsToTheTask() async throws {
        func due(_ talk: Talk, _ phrase: String) async throws -> (String?, String?) {
            let kept = try #require(try await write(talk, action("Send the budget", owner: "Me", due: phrase)).first)
            return (kept.duePhrase, kept.dueDay)
        }
        #expect(
            try await due(
                [(.me, "I'll send the budget."), (.others, "I'm on vacation by Friday, so hurry.")], "by Friday")
                == (nil, nil))
        #expect(try await due([(.me, "I'll send the budget. I'm away by Friday.")], "by Friday") == (nil, nil))
        #expect(
            try await due(
                [(.me, "I'll send the budget."), (.others, "The budget team closes on Friday.")], "on Friday")
                == (nil, nil))
        #expect(
            try await due([(.me, "I'll send the budget."), (.others, "I need it by Friday.")], "by Friday")
                == ("by Friday", "2026-12-18"))
        #expect(
            try await due([(.me, "I'll send the budget."), (.others, "By Friday?")], "by Friday")
                == ("by Friday", "2026-12-18"))
        #expect(try await due([(.me, "I'll send the budget from last Friday.")], "last Friday") == (nil, nil))
        for phrase in ["next Friday", "by next Friday", "after Friday", "every Friday", "by Wednesday", "since Monday"]
        {
            #expect(try await due([(.me, "I'll send the budget \(phrase).")], phrase) == (phrase, nil), "\(phrase)")
        }
        #expect(try await due([(.me, "I'll send the budget today.")], "today") == ("today", "2026-12-16"))
        #expect(try await due([(.me, "I'll send the budget tonight.")], "tonight") == ("tonight", "2026-12-16"))
    }

    // MARK: Headings, replies, characters

    @Test func aHeadingCannotClaimAnything() async throws {
        func kept(_ heading: String) async throws -> Bool {
            let reply = """
                {"kind":"topic","heading":"\(heading)","text":"The pricing page needs numbers from marketing.","refs":[1]}
                """
            return try await !write(
                [(.others, "The pricing page needs numbers from marketing."), (.me, "Thanks, Jon.")], reply
            ).isEmpty
        }
        #expect(try await kept("Pricing page"))
        #expect(try await kept("Open questions"))
        #expect(try await !kept("Jon was fired"))
        #expect(try await !kept("40000 dollars stolen"))
        #expect(try await !kept(String(repeating: "pay now ", count: 40)))
    }

    @Test(arguments: [
        "{\"ok\":false,\"note\":1}", "{\"note\":\"1\",\"ok\":false}", "{\"note\": 1, \"ok\": \"false\"}",
        "[{\"note\":1,\"ok\":false},{\"note\":2,\"ok\":true}]", "{\"note\":1,\"ok\":true}\n{\"note\":1,\"ok\":false}",
    ]) func everyFormOfAVerdictIsRead(text: String) {
        #expect(MeetingSummaryReply.verdicts(text)[1] == false)
    }

    @Test func hiddenCharactersAreRemoved() async throws {
        let kept = try await write(
            [(.others, "The pricing page needs numbers.")],
            "{\"kind\":\"overview\",\"text\":\"\\u0000\\u202EThe pricing\\npage needs \\u2066numbers\",\"refs\":[1]}")
        #expect(kept.map(\.text) == ["The pricing page needs numbers"])
    }

    @Test func countingStopsAtEnoughWords() {
        let line = Array(repeating: "word", count: 50).joined(separator: " ")
        let many = (0..<200_000).map {
            MeetingSummaryTurn(id: "\($0)", track: .me, startMs: 0, endMs: 0, text: line)
        }
        // Counting every word takes about a minute.
        let elapsed = ContinuousClock().measure { _ = MeetingSummaryWriter.isTooShort(many) }
        #expect(elapsed < .seconds(1) && !MeetingSummaryWriter.isTooShort(many))
    }
}
