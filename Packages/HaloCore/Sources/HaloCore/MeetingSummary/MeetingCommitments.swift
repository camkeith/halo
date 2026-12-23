import Foundation

/// Who took on what in an English meeting. The same answer serves the owner of a task and every sentence that says
/// what a person will do or did. Being named nearby is not enough, and a doubt means nobody.
struct MeetingCommitments: Sendable {
    enum Party: Equatable, Sendable {
        case me
        /// Somebody else who speaks: the separated speaker, or nil for a track whose people were not told apart, and
        /// their name once it is known. Two speakers without a name are two people.
        case others(id: String?, name: String?)
        /// Somebody a line names.
        case person(String)

        /// Somebody speaks, and nothing says who: "Jon, could you?" may.
        var isUnknown: Bool { if case .others(let id, let name) = self { id == nil || name == nil } else { false } }
    }

    struct Work: Equatable, Sendable {
        /// The root of the first word.
        let verb: String
        /// What the work is about: its words without the verb and without days.
        var things: Set<String>
        var names: Set<String>
        let isOpposed: Bool

        init(_ text: String, due: String? = nil) {
            let words = MeetingSummaryWords.tokens(text)
            verb = words.first.map(MeetingSummaryWords.root) ?? ""
            var things = MeetingSummaryWords.content(words.dropFirst().joined(separator: " "))
            things.subtract(MeetingCommitments.days)
            if let due { things.subtract(MeetingSummaryWords.content(due)) }
            self.things = things
            names = MeetingSummaryWords.names(text).subtracting(MeetingCommitments.calendarWords)
            isOpposed = MeetingSummaryWords.isOpposed(text)
        }
    }

    struct Commitment: Equatable, Sendable {
        var party: Party?
        /// The name a request used for whoever took it: "Cameron, could you...?" "Sure."
        var alias: String?
        /// The lines that show it, the act first.
        var turns: [Int]
        var answer: Int?
        var share: Double
        /// "I'll do it" leans on what was said before it.
        var leans: Bool
        /// The act names the work's verb.
        var namesVerb: Bool
        /// The words of the work that were said.
        var said: Set<String>
        /// Asked for, and the answer was neither yes nor no. Nobody took it on unless somebody does so later.
        var isOpen = false
        /// Said with an "if", or offered and left unanswered.
        var isDoubtful = false
    }

    let turns: [MeetingSummaryTurn]
    /// What the transcript calls each separated speaker, by id.
    private let labels: [String: String]
    /// The people of this meeting were told apart, so an owner is somebody whose own voice says so (`toldApart`).
    private let isToldApart: Bool
    let content: [Set<String>]
    private let talk: [[MeetingTalk]]
    /// Words that name somebody or something here: capitalized inside a sentence, or a speaker's name.
    let names: Set<String>
    /// Words somebody used in lowercase, which are no names.
    private let ordinary: Set<String>
    private let spoken: Set<String>
    /// Words somebody used with a capital, also where a sentence starts.
    private let capitalized: Set<String>

    static let calendarWords: Set<String> = [
        "monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday", "january", "february", "march",
        "april", "may", "june", "july", "august", "september", "october", "november", "december", "christmas", "easter",
        "today", "tomorrow", "tonight", "yesterday",
    ]
    private static let days = Set(
        (calendarWords.union(["morning", "afternoon", "evening", "week", "month", "end", "year", "day", "noon"]))
            .map(MeetingSummaryWords.root))
    /// Words that open a sentence and never name a person.
    private static let openers: Set<String> = [
        "okay", "ok", "great", "good", "right", "yes", "yeah", "no", "sure", "well", "so", "now", "thanks", "thank",
        "perfect",
        "alright", "hey", "hi", "hello", "morning", "afternoon", "evening", "sorry", "actually", "fine", "cool", "nice",
        "true", "exactly", "again", "then", "finally", "next", "hmm", "oh", "ah", "look", "listen", "honestly",
        "basically", "obviously", "maybe", "fair", "understood", "excellent", "awesome", "wonderful", "lovely",
        "brilliant", "absolutely", "definitely", "certainly", "anyway", "meanwhile", "however", "otherwise", "please",
        "happy", "glad", "have", "guys", "everybody", "somebody", "anybody", "anyone", "nobody", "folks", "welcome",
        "correct", "noted",
        "indeed", "a", "an", "i", "we", "it", "he", "if",
        "to", "in", "on", "at", "of", "by", "as", "or", "is", "be", "do", "my",
    ]
    /// Words a summary may start a sentence with although nobody said them.
    private static let summaryWords: Set<String> = [
        "participants", "attendees", "members", "people", "users", "customers", "work", "progress", "concerns",
        "issues",
        "questions", "feedback", "plans", "planning", "testing", "tests", "results", "details", "updates", "current",
        "new", "final", "overall", "additional", "further", "several", "various", "key", "main", "total", "based",
        "following", "regarding", "despite", "due", "during", "since", "although", "still", "already", "currently",
        "recent", "future", "action", "actions", "decision", "decisions", "summary", "topic", "topics", "note", "notes",
        "everything", "nothing", "something", "nobody", "somebody", "another", "every", "many", "few", "less",
        "without", "between", "before", "per", "option", "options", "staff", "management", "project", "projects",
    ]

    /// `everyone` is the whole meeting when `turns` are a part of it.
    init(turns: [MeetingSummaryTurn], everyone: [MeetingSummaryTurn] = []) {
        self.turns = turns
        labels = Dictionary(
            turns.compactMap { turn in turn.speakerID.map { ($0, turn.speakerLabel) } }, uniquingKeysWith: { $1 })
        isToldApart = (everyone + turns).contains { $0.speakerID != nil }
        content = turns.map { MeetingSummaryWords.content($0.text) }
        var names = Set(Set(turns.compactMap(\.speaker)).flatMap(MeetingSummaryWords.tokens))
        var ordinary: Set<String> = []
        var spoken: Set<String> = []
        var openings: Set<String> = []
        var capitalized: Set<String> = []
        for turn in turns {
            names.formUnion(MeetingSummaryWords.names(turn.text))
            for sentence in MeetingTalk.split(turn.text) {
                if let name = Self.opening(sentence.words) { openings.insert(name) }
            }
            for word in turn.text.split(whereSeparator: \.isWhitespace) {
                let tokens = MeetingSummaryWords.tokens(String(word))
                spoken.formUnion(tokens.map(MeetingSummaryWords.root))
                if word.first(where: \.isLetter)?.isLowercase == true {
                    ordinary.formUnion(tokens)
                } else {
                    capitalized.formUnion(tokens)
                }
            }
        }
        names.formUnion(openings.subtracting(ordinary))
        names.subtract(Self.calendarWords.union(Self.openers))
        // "The Granary."
        names = names.filter { !MeetingSummaryWords.isFunctionWord($0) }
        (self.names, self.ordinary, self.spoken, self.capitalized) = (names, ordinary, spoken, capitalized)
        talk = turns.map { turn in
            MeetingTalk.sentences(turn.text) { Self.isPerson($0, names: names, ordinary: ordinary) }
        }
    }

    /// "Cameron, you were there", "Jon." and "Cameron will check": the word may be a name although every sentence starts with
    /// a capital.
    private static func opening(_ words: [MeetingTalk.Word]) -> String? {
        guard let first = words.first, first.text.first?.isUppercase == true, first.text.contains(where: \.isLowercase),
            first.endsClause || words.count == 1 || words[1].plain.hasSuffix("ed")
                || [
                    "will", "should", "must", "has", "needs", "is", "to", "can", "might", "may", "would", "could",
                    "was",
                    "had", "did", "didn't", "won't", "can't", "isn't", "wasn't", "hasn't", "doesn't", "said", "says",
                    "told", "wants", "thinks", "made", "sent", "wrote", "got", "took", "went", "left", "gave", "found",
                ].contains(words[1].plain)
        else { return nil }
        return MeetingSummaryWords.tokens(first.text).first
    }

    /// A capitalized word that names somebody. One seen only at the start of a sentence counts when nobody used it in
    /// lowercase; "will" and "mark" stay words there.
    private static func isPerson(_ word: String, names: Set<String>, ordinary: Set<String>) -> Bool {
        guard word.first?.isUppercase == true, word.count > 1, !(word.allSatisfy { !$0.isLowercase }),
            !word.contains("'"), let token = MeetingSummaryWords.tokens(word).first,
            !calendarWords.contains(token), !openers.contains(token)
        else { return false }
        return names.contains(token) || (!ordinary.contains(token) && !MeetingSummaryWords.isFunctionWord(token))
    }

    private func isPerson(_ word: String) -> Bool { Self.isPerson(word, names: names, ordinary: ordinary) }

    // MARK: Who does it

    /// Follows the work from the cited lines on: a request and its answer, a promise, a refusal, somebody else who
    /// takes it later. Nil when nobody asked for it or it was refused or taken back. `wide` looks for the words of the
    /// work in the whole turn: only the person is in question.
    func commitment(to work: Work, near cited: [Int], wide: Bool = false) -> Commitment? {
        trace(work, near: cited, wide: wide).commitment
    }

    /// The commitment, and whether the last thing said about the work was a no, or neither a yes nor a no.
    func trace(_ work: Work, near cited: [Int], wide: Bool = false) -> (commitment: Commitment?, isRefused: Bool) {
        guard let first = cited.min() else { return (nil, false) }
        var isRefused = false
        let near = Set(cited.flatMap { ($0 - 1)...($0 + 3) })
        var found: Commitment?
        var claims = Claims()
        // Told apart, a promise may answer a request that stands some lines before it.
        for index in max(0, first - (isToldApart ? 12 : 1))..<turns.count {
            let isNear = near.contains(index)
            guard isNear || (!work.things.isEmpty && work.things.isSubset(of: content[index])) else { continue }
            for (place, sentence) in talk[index].enumerated() {
                for act in sentence.acts {
                    guard
                        let match = match(
                            act, in: sentence, place: place, at: index, work,
                            also: wide ? content[index] : [], asked: found?.said ?? []),
                        isNear || (match.namesVerb && match.share == 1 && !match.leans)
                    else { continue }
                    if let found, match.share < found.share { continue }
                    // "Yes, I'll book it" was read with its request.
                    if found?.answer == index, found?.party != nil, act.kind == .promise { continue }
                    let settled =
                        isToldApart
                        ? toldApart(act, sentence, place: place, at: index, match, work, &claims)
                        : settle(act, sentence, place: place, at: index, match, work)
                    guard var next = settled else {
                        (found, isRefused) = (nil, true)
                        continue
                    }
                    // "Sure." "I'll do it."
                    if isToldApart, act.kind == .promise, next.party == nil, found?.party == turns[index].party {
                        continue
                    }
                    if next.party?.isUnknown == true, let name = asked(work, said: match.said, before: index) {
                        next.party = .person(name)
                        next.turns.append(index - 1)
                    }
                    // "It has to go out this week" and "I could add a chart" do not undo "I'll send it".
                    if act.kind == .need || act.kind == .plan || act.kind == .offer, next.party == nil,
                        found?.party != nil
                    {
                        continue
                    }
                    var taken = next
                    // Two people who each promised the same words far apart may mean two tasks.
                    if let last = found, let before = last.party, let after = next.party, before != after, !next.leans,
                        index > (last.turns.max() ?? index) + 3
                    {
                        taken.party = nil
                    }
                    (found, isRefused) = (taken, false)
                }
            }
        }
        if claims.isDisputed { found?.party = nil }
        return found?.isOpen == true ? (nil, true) : (found, isRefused)
    }

    // MARK: People who were told apart

    /// Who came up for one work: whoever was named for it or promised it, and whoever asked for it without a name.
    private struct Claims {
        var people: [Party] = []
        var askers: [Party] = []

        /// A task never moves from one person to another.
        var isDisputed: Bool {
            people.contains { one in people.contains { !Self.isSame(one, $0) } }
        }

        private static func isSame(_ one: Party, _ other: Party) -> Bool {
            switch (one, other) {
            case (.person(let name), .others(_, let known?)), (.others(_, let known?), .person(let name)):
                MeetingCommitments.isCalled(name, known)
            case (.person(let name), .person(let other)): isCalled(name, other) || isCalled(other, name)
            default: one == other
            }
        }
    }

    /// The owner rule (add-meeting-speakers design): a task keeps the person it names only when they are the next to speak
    /// and say yes, or when a person says "I'll draft it" of themself. Nobody else's answer gives it an owner, except what
    /// Me says to a request without a name. How a yes or a no reads is `settle`'s and `MeetingAnswer`'s matter.
    private func toldApart(
        _ act: MeetingTalk.Act, _ sentence: MeetingTalk, place: Int, at index: Int, _ match: Match, _ work: Work,
        _ claims: inout Claims
    ) -> Commitment? {
        let speaker = turns[index].party
        switch act.kind {
        case .request(of: let name?), .assignment(to: let name):
            // "Jon, could you draft it and Cameron, could you book the venue?" The venue is no matter of Jon's.
            if match.namesVerb || names(work, act, sentence) { claims.people.append(.person(name)) }
            return askedByName(name, act, sentence, place: place, at: index, match)
        case .promise:
            guard var result = settle(act, sentence, place: place, at: index, match, work) else { return nil }
            claims.people.append(speaker)
            // "Jon, could you draft the budget?" just before asks for "the harbor budget" too.
            let turn = (0...index).last { $0 == 0 || turns[$0 - 1].party != speaker } ?? index
            for line in max(0, turn - 4)..<turn {
                for sentence in talk[line] {
                    for act in sentence.acts where names(work, act, sentence) {
                        switch act.kind {
                        case .request(of: let name?), .assignment(to: let name): claims.people.append(.person(name))
                        case .request(of: nil), .need: claims.askers.append(turns[line].party)
                        case .promise, .plan, .offer: break
                        }
                    }
                }
            }
            let isAnswer = claims.askers.contains { $0 != speaker }
            let isTakenBack = lines(from: index).dropFirst().prefix(3).contains {
                MeetingAnswer(turns[$0].text) == .refuses
            }
            if speaker != .me, isAnswer || isTakenBack || !speaksOfSelf(act, sentence, at: index, work) {
                result.party = nil
            }
            return result
        case .request(of: nil), .need, .plan, .offer:
            claims.askers.append(speaker)
            // As before people were told apart, what the others say to each other is no answer.
            if act.kind == .request(of: nil), !turns[index].isMe,
                !turns[index...].prefix(4).drop(while: { $0.party == speaker }).prefix(1).contains(where: \.isMe)
            {
                return unanswered(sentence, at: index, match)
            }
            var result = settle(act, sentence, place: place, at: index, match, work)
            if result?.party != .me { result?.party = nil }
            return result
        }
    }

    /// The words of this act name a thing the work is about.
    private func names(_ work: Work, _ act: MeetingTalk.Act, _ sentence: MeetingTalk) -> Bool {
        let body = act.body.map { sentence.words[$0].text }.joined(separator: " ")
        return !MeetingSummaryWords.content(body).isDisjoint(with: work.things)
    }

    /// "Jon, could you draft it?" and "Jon will draft it": his if the next voice after the asker's turn is his own and says
    /// yes. The lines of one person that follow each other are one turn.
    private func askedByName(
        _ name: String, _ act: MeetingTalk.Act, _ sentence: MeetingTalk, place: Int, at index: Int, _ match: Match
    ) -> Commitment? {
        var result = unanswered(sentence, at: index, match)
        let voice = lines(from: index).upperBound
        let rest = talk[index][(place + 1)...].map { MeetingTalk.marked([($0.words, $0.isQuestion)]) }
        if (rest + (index + 1..<voice).map(start)).contains(where: MeetingAnswer.withdraws) { return nil }
        guard voice < turns.count, !(index + 1..<voice).contains(where: takesIt) else { return result }
        let answers = lines(from: voice).prefix(4).map { ($0, MeetingAnswer(turns[$0].text)) }
        let isRequest = if case .request = act.kind { true } else { false }
        switch answers.first(where: { $0.1 != .somethingElse }) {
        // A no drops the task, whoever says it, unless the one who asked went on: it may be to something newer.
        case (_, .refuses)? where voice == index + 1: return nil
        case (_, .unsure)?: result.isOpen = isRequest && voice == index + 1
        case (let line, .accepts)?:
            guard turns[voice].speakerID != nil, Self.isCalled(name, turns[voice].speaker ?? ""),
                !answers.contains(where: { $0.1 == .refuses }), match.namesVerb, !sentence.isConditional,
                isRequest || !sentence.isQuestion
            else { break }
            result.turns.append(line)
            (result.answer, result.party, result.alias) = (line, turns[voice].party, name)
        default: break
        }
        return result
    }

    private func unanswered(_ sentence: MeetingTalk, at index: Int, _ match: Match) -> Commitment {
        var result = Commitment(
            party: nil, alias: nil, turns: [index], answer: nil, share: match.share, leans: match.leans,
            namesVerb: match.namesVerb, said: match.said)
        result.isDoubtful = sentence.isConditional
        return result
    }

    /// The lines one person says without a break. Nobody can say whose the line after an unplaced one is.
    private func lines(from first: Int) -> Range<Int> {
        guard turns[first].speakerID != nil || turns[first].isMe else { return first..<first + 1 }
        return first..<(turns[first...].firstIndex { $0.party != turns[first].party } ?? turns.count)
    }

    private static func isCalled(_ name: String, _ known: String) -> Bool {
        Set(MeetingSummaryWords.tokens(name)).isSubset(of: MeetingSummaryWords.tokens(known))
    }

    /// "I'll draft it", but not "I'll help him draft it", nor "I'll do it" when they did not say what.
    private func speaksOfSelf(
        _ act: MeetingTalk.Act, _ sentence: MeetingTalk, at index: Int, _ work: Work
    ) -> Bool {
        let body = act.body.map { sentence.words[$0] }
        if let verb = body.firstIndex(where: { MeetingSummaryWords.root($0.plain) == work.verb }) {
            return !body[..<verb].contains { word in
                ["help", "him", "her", "them", "you", "somebody", "someone"].contains(word.plain) || isPerson(word.text)
            }
        }
        let own = (0...index).reversed().prefix { turns[$0].party == turns[index].party }
        return own.contains { !content[$0].isDisjoint(with: work.things) }
    }

    /// "Sofia, could you take the packet?" before "Yes, I'll draft it": the one who promises is Sofia, while nobody was told
    /// apart.
    private func asked(_ work: Work, said: Set<String>, before index: Int) -> String? {
        guard !isToldApart, index > 0, MeetingAnswer(turns[index].text) == .accepts else { return nil }
        var work = work
        work.things.formIntersection(said)
        work.names = []
        for (place, sentence) in talk[index - 1].enumerated() {
            for act in sentence.acts {
                if case .request(of: let name?) = act.kind,
                    let match = match(act, in: sentence, place: place, at: index - 1, work, also: content[index]),
                    match.namesVerb
                {
                    return name
                }
            }
        }
        return nil
    }

    private func settle(
        _ act: MeetingTalk.Act, _ sentence: MeetingTalk, place: Int, at index: Int, _ match: Match, _ work: Work
    ) -> Commitment? {
        var result = unanswered(sentence, at: index, match)
        let speaker = turns[index].party
        // "I'll send it. Actually, scratch that."
        let rest = talk[index][(place + 1)...].map { MeetingTalk.marked([($0.words, $0.isQuestion)]) }
        if rest.contains(where: MeetingAnswer.withdraws) { return nil }
        let next = index + 1 < turns.count ? index + 1 : nil
        switch act.kind {
        case .promise:
            if let next, MeetingAnswer.withdraws(start(next)) || isDone(work, next) { return nil }
            if match.namesVerb, !match.isFar, !sentence.isConditional, !(sentence.isQuestion && !isFirm(sentence)) {
                result.party = speaker
            }
        case .offer:
            // "I could add a form." "Yes, please do that."
            let answers = (index + 1..<min(index + 5, turns.count)).filter { turns[$0].party != speaker }
            if answers.contains(where: { MeetingAnswer.withdraws(start($0)) })
                || (sentence.isQuestion && answers.contains { MeetingAnswer(turns[$0].text) == .refuses })
            {
                return nil
            }
            guard
                let yes = answers.first(where: { welcomes($0) })
                    ?? (sentence.isQuestion ? answers.first { MeetingAnswer(turns[$0].text) == .accepts } : nil)
            else {
                result.isDoubtful = true
                return result
            }
            result.turns.append(yes)
            result.answer = yes
            if match.namesVerb, !sentence.isConditional { result.party = speaker }
        case .need, .plan:
            if let next {
                if MeetingAnswer.withdraws(start(next)) || MeetingAnswer.someoneRefuses(start(next)) { return nil }
                if takesIt(next), !sentence.isConditional, !sentence.isQuestion {
                    result.party = turns[next].party
                    result.turns.append(next)
                    result.answer = next
                }
            }
            // "Let's keep it as it is" is a decision. It is a task once somebody takes it.
            if act.kind == .plan, result.party == nil { return nil }
        case .assignment(let name):
            if let next {
                let answer = MeetingAnswer(turns[next].text)
                if answer == .refuses { return nil }
                if answer == .unsure, mentions(name, next) || turns[next].party != speaker { return result }
            }
            if match.namesVerb, !sentence.isConditional, !sentence.isQuestion { result.party = .person(name) }
        case .request(let name):
            guard let next else {
                if match.namesVerb, !sentence.isConditional { result.party = name.map { .person($0) } }
                return result
            }
            // Two people nobody told apart answer each other on one track.
            let answered =
                name == nil
                ? (next..<min(next + 3, turns.count)).first { turns[$0].party != speaker } : next
            guard let answered else { return result }
            let answer = MeetingAnswer(turns[answered].text)
            switch answer {
            case .refuses: return nil
            case .accepts:
                result.answer = answered
                guard match.namesVerb, !sentence.isConditional else { return result }
                result.turns.append(answered)
                let answerer = turns[answered].party
                if let name, answerer.isUnknown {
                    result.party = .person(name)
                } else if let name, answerer == speaker || !takesItOn(answered) || asksSeveral(index) {
                    // "Okay, next topic" from somebody else is no yes, and one "Sure" does not answer for two people.
                    result.party = .person(name)
                } else {
                    (result.party, result.alias) = (answerer, name)
                }
            case .unsure: result.isOpen = true
            case .somethingElse:
                if match.namesVerb, !sentence.isConditional { result.party = name.map { .person($0) } }
            }
        }
        return result
    }

    private func takesIt(_ index: Int) -> Bool {
        opening(index).contains(
            /^(yes |ok |okay |sure )?(leave (it|that) (with|to) me|(i'm )?on it|i've got (it|this|that)|consider it done)\b/
        )
    }

    /// The answer to an offer tells its speaker to go on. "Good to know" does not.
    private func welcomes(_ index: Int) -> Bool {
        !talk[index].contains { $0.isQuestion } && !MeetingSummaryWords.isOpposed(opening(index))
            && opening(index).contains(/\b(please do|do (it|that)|go ahead|yes,? please|that would (be|help))\b/)
    }

    /// "I'll send it, okay?" is a promise; "I can send it?" is an offer.
    private func isFirm(_ sentence: MeetingTalk) -> Bool { sentence.words.contains { $0.plain == "i'll" } }

    private func asksSeveral(_ index: Int) -> Bool {
        let names = talk[index].flatMap(\.acts).compactMap { act -> String? in
            if case .request(of: let name) = act.kind { name } else { nil }
        }
        return Set(names).count > 1
    }

    private func takesItOn(_ index: Int) -> Bool {
        opening(index).contains(
            /^(yes|yeah|yep|sure|will do|on it|of course|happy to|absolutely|no problem|i'll|i can)\b/)
    }

    /// The first two sentences of a turn, lowercased.
    private func opening(_ index: Int) -> String {
        talk[index].prefix(2).map { $0.text.lowercased() }.joined(separator: " ")
    }

    /// "I already sent the draft."
    private func isDone(_ work: Work, _ index: Int) -> Bool {
        !work.things.isEmpty && work.things.isSubset(of: content[index])
            && opening(index).contains(/\balready (did|done|handled|sorted|finished|sent)\b/)
    }

    /// The same with its clauses marked.
    private func start(_ index: Int) -> String {
        MeetingTalk.marked(talk[index].prefix(2).map { ($0.words, $0.isQuestion) })
    }

    private func mentions(_ name: String, _ index: Int) -> Bool {
        !Set(MeetingSummaryWords.tokens(name)).isDisjoint(with: MeetingSummaryWords.tokens(turns[index].text))
    }

    /// Somebody takes or asks for work in this turn: "finished it" right after it is about that.
    func startsWork(_ index: Int) -> Bool {
        talk[index].contains { sentence in
            sentence.acts.contains { act in
                switch act.kind {
                case .promise, .request, .offer: true
                case .assignment, .need, .plan: false
                }
            }
        }
    }

    // MARK: Is this the same work

    struct Match {
        var namesVerb: Bool
        var share: Double
        var leans: Bool
        var said: Set<String>
        /// "It" stands for something said more than two turns ago: enough for the task, too little for its owner.
        var isFar = false
    }

    private static let pronouns: Set<String> = ["it", "that", "this", "those", "these", "them", "him", "both", "one"]
    /// Words between "I'll" and the verb that change nothing.
    private static let fillers: Set<String> = [
        "also", "just", "then", "now", "still", "actually", "definitely", "quickly", "personally", "gladly", "really",
        "certainly", "go", "ahead", "and", "try", "to", "please", "be", "able", "have", "either", "first", "kindly",
        "again", "always", "happily", "start", "mind", "help", "us", "me", "or", "too", "maybe", "soon", "probably",
    ]
    /// "I'll take it" promises the work under another verb.
    private static let generic: Set<String> = ["do", "take", "handle", "own", "tackle", "cover", "deal", "manage"]

    private func match(
        _ act: MeetingTalk.Act, in sentence: MeetingTalk, place: Int, at index: Int, _ work: Work,
        also: Set<String> = [], asked: Set<String> = []
    ) -> Match? {
        let words = sentence.words
        let body = Array(act.body)
        func isVerbPlace(_ position: Int) -> Bool {
            let before = body[..<position]
            guard let last = before.last else { return true }
            return before.allSatisfy { Self.fillers.contains(words[$0].plain) }
                || ["and", "then", "to", "or", "also", "please"].contains(words[last].plain) || words[last].endsClause
        }
        func root(_ position: Int) -> String {
            MeetingSummaryWords.root(MeetingSummaryWords.tokens(words[body[position]].text).first ?? "")
        }
        func text(_ range: some Sequence<Int>) -> String { range.map { words[$0].text }.joined(separator: " ") }

        let verb = body.indices.first { root($0) == work.verb && isVerbPlace($0) }
        if let verb {
            // "I will not send it", "hold off on sending it".
            guard !MeetingSummaryWords.isOpposed(text(body[..<verb])) else { return nil }
        } else {
            guard MeetingSummaryWords.isOpposed(text(body)) == work.isOpposed else { return nil }
        }
        let main = body.indices.first { !Self.fillers.contains(words[body[$0]].plain) }
        var takesOver = false
        if verb == nil, let main, Self.generic.contains(words[body[main]].plain), act.kind != .need, act.kind != .plan {
            let object = main + 1 < body.count ? words[body[main + 1]].plain : ""
            let rest = MeetingSummaryWords.content(text(body[main...]))
            takesOver = (Self.pronouns.union(["care", "with"])).contains(object) || !rest.isDisjoint(with: work.things)
        }

        let rest = act.kind == .need ? Array(words.indices) : Array(act.body.lowerBound..<words.count)
        var said = MeetingSummaryWords.content(text(rest)).union(also)
        var tokens = Set(MeetingSummaryWords.tokens(text(rest)))
        // "I'll take the spec myself" takes all that was asked for.
        if takesOver, !said.isDisjoint(with: work.things) { said.formUnion(asked) }
        // "Could you draft the spec? It needs the part numbers."
        for next in talk[index][(place + 1)...].prefix(while: {
            $0.words.first.map { Self.pronouns.union(["her", "his", "their", "its"]).contains($0.plain) } == true
        }) {
            said.formUnion(MeetingSummaryWords.content(next.text))
            tokens.formUnion(MeetingSummaryWords.tokens(next.text))
        }
        var (leans, isFar) = (false, false)
        if !work.things.isSubset(of: said),
            takesOver || rest.contains(where: { Self.pronouns.contains(words[$0].plain) })
        {
            // What "it" stands for: earlier in the sentence or the turn, or the turn before.
            var context = talk[index][..<place].map(\.text) + [text(0..<act.body.lowerBound)]
            if index > 0 { context.append(turns[index - 1].text) }
            if index > 1, turns[index - 1].party == turns[index].party { context.append(turns[index - 2].text) }
            let before = context.joined(separator: " ")
            leans = !MeetingSummaryWords.content(before).isDisjoint(with: work.things.subtracting(said))
            said.formUnion(MeetingSummaryWords.content(before))
            tokens.formUnion(MeetingSummaryWords.tokens(before))
            // "Could you call them?" "Victor, can you?" "Sure, I'll call them": the supplier was named before that.
            // "I'll take care of that" needs a sentence with the verb and the thing.
            if verb != nil || takesOver, act.kind == .promise, !work.things.isSubset(of: said) {
                let earlier = (max(0, index - 5)..<index).filter { line in
                    verb != nil
                        || talk[line].contains { sentence in
                            sentence.words.contains { MeetingSummaryWords.root($0.plain) == work.verb }
                                && !MeetingSummaryWords.content(sentence.text).isDisjoint(with: work.things)
                        }
                }
                let far = earlier.reduce(into: Set<String>()) { $0.formUnion(content[$1]) }
                if !far.isDisjoint(with: work.things.subtracting(said)) {
                    (leans, isFar) = (true, true)
                    said.formUnion(far)
                    for line in earlier { tokens.formUnion(MeetingSummaryWords.tokens(turns[line].text)) }
                }
            }
        }
        if !also.isEmpty { tokens.formUnion(MeetingSummaryWords.tokens(turns[index].text)) }
        guard work.names.subtracting(["me"]).isSubset(of: tokens) else { return nil }
        let share =
            work.things.isEmpty
            ? (verb == nil ? 0 : 1) : Double(work.things.intersection(said).count) / Double(work.things.count)
        let namesVerb = verb != nil || takesOver
        // "It" stands for the work only beside its verb.
        guard namesVerb || !leans else { return nil }
        // "Marta drops off the samples" after talk of the lights: half of "light samples" is in the promise, and the
        // rest was said just before it.
        if namesVerb, !leans, share > 0, share <= 0.5 {
            let missing = work.things.subtracting(said)
            let turn = MeetingSummaryWords.content(talk[index][..<place].map(\.text).joined(separator: " "))
            let before = (max(0, index - 5)..<index).reduce(into: turn) { $0.formUnion(content[$1]) }
            // "I'll order the seeds." "Stay under two hundred dollars, please."
            let around = (index + 1..<min(index + 3, turns.count)).reduce(into: before) { $0.formUnion(content[$1]) }
            if missing.isSubset(of: turn) || (share == 0.5 && !missing.isDisjoint(with: before))
                || (!work.things.isDisjoint(with: said) && missing.isSubset(of: around))
            {
                return Match(namesVerb: true, share: share, leans: false, said: said)
            }
        }
        return share > (namesVerb ? 0.5 : 0.79)
            ? Match(namesVerb: namesVerb, share: share, leans: leans, said: said, isFar: isFar) : nil
    }

    /// Somebody promised the work, asked for it or said yes to it, without an "if", and what was said next has none of
    /// the words that take a thing back.
    func isTakenOn(_ text: String, due: String?, near cited: [Int]) -> Bool {
        let work = Work(text, due: due)
        guard let found = commitment(to: work, near: cited), !found.isDoubtful, let last = found.turns.max() else {
            return false
        }
        // "I told them I'll send it and I did."
        guard !MeetingSummaryWords.plain(turns[found.turns[0]].text).contains(/\bi told\b.*\bi did\b/) else {
            return false
        }
        if last + 1 < turns.count, found.answer == nil, undoes(work, turns[last + 1].text) { return false }
        // "Thank you." "Actually, I won't do it."
        return
            !(last + 2 < turns.count
            && MeetingSummaryWords.plain(turns[last + 2].text).contains(/^(actually|no)\b/)
            && undoes(work, turns[last + 2].text))
    }

    /// "Cameron sent the deck already" takes it back. "The deck looks much better now" does not.
    private func undoes(_ work: Work, _ text: String) -> Bool {
        let plain = MeetingSummaryWords.plain(text)
        return MeetingAnswer.withdraws(plain)
            || (returns(to: work, text)
                && (MeetingSummaryWords.isOpposed(text)
                    || plain.contains(/\b(already|instead|did|done|finished|took|sent)\b/)))
    }

    private func returns(to work: Work, _ text: String) -> Bool {
        !MeetingSummaryWords.content(text).isDisjoint(with: work.things)
            || MeetingSummaryWords.tokens(text).contains(where: Self.pronouns.contains)
    }
}

// MARK: Sentences about people

extension MeetingCommitments {
    private static let notVerbs: Set<String> = [
        "to", "for", "with", "from", "about", "at", "of", "in", "on", "and", "or", "by", "as", "if", "the", "a", "an",
        "this", "that", "these", "those", "his", "her", "their", "my", "our", "your", "its", "than", "until", "before",
        "after", "because", "but", "so", "when", "while", "whether", "who", "what", "where", "how", "directly", "too",
    ]
    private static let promising: Set<String> = [
        "will", "to", "must", "should", "shall", "needs", "agreed", "promised", "offered", "plans", "volunteered",
        "committed", "wants", "intends", "has to", "is going", "going",
    ]

    /// Whether every person `text` gives something to do, or says did something, really does or did it. The lines that
    /// show it are added to `cited`.
    func holds(_ text: String, cited: inout [Int]) -> Bool {
        guard relationsHold(text, cited: cited), !isEarly(text, cited: cited) else { return false }
        for sentence in MeetingTalk.split(text) {
            var subject: String?
            var person: String?
            var isPromise = false
            for piece in pieces(sentence.words) {
                if let agent = agent(piece) {
                    let will = !Set(piece.map(\.plain)).isDisjoint(with: ["will", "must", "should", "to"])
                    guard stands(agent.name, will: will, piece.filter { !agent.words.contains($0) }, cited: &cited)
                    else {
                        return false
                    }
                    subject = nil
                    continue
                }
                var rest = piece
                if let found = self.subject(piece, opensSentence: piece.first == sentence.words.first) {
                    guard let names = found.names else { return false }
                    rest = found.rest
                    subject = names
                    person = names
                    (isPromise, rest) = Self.promise(rest)
                } else if let person,
                    let place = piece.prefix(2).firstIndex(where: { ["he", "she"].contains($0.plain) })
                {
                    // "Jon is ill, so she presents."
                    subject = person
                    (isPromise, rest) = Self.promise(Array(piece[(place + 1)...]))
                } else if !startsWork(piece) {
                    // A part without a person.
                    subject = nil
                }
                guard let subject else { continue }
                guard stands(subject, will: isPromise, rest, cited: &cited) else { return false }
            }
        }
        return true
    }

    /// "Cameron's assistant", and "her assistant" after Cameron: somebody said so in one breath, or Cameron said "my
    /// assistant".
    func relationsHold(_ text: String, cited: [Int]) -> Bool {
        let near = Set(cited.flatMap { ($0 - 1)...($0 + 1) }).filter(turns.indices.contains)
        for sentence in MeetingTalk.split(text) {
            var person: String?
            for (index, word) in sentence.words.enumerated() {
                let bare = word.text.replacing(/['\u{2019}]s$/, with: "")
                let isOwner = bare != word.text && isPerson(bare)
                if isPerson(bare) { person = bare }
                guard isOwner || ["his", "her"].contains(word.plain), let person, index + 1 < sentence.words.count
                else { continue }
                let thing = MeetingSummaryWords.root(sentence.words[index + 1].plain)
                let name = MeetingSummaryWords.tokens(person).first ?? ""
                let isSaid = near.contains { line in
                    let said = MeetingSummaryWords.tokens(turns[line].text)
                    guard said.contains(where: { MeetingSummaryWords.root($0) == thing }) else { return false }
                    if said.contains(name) { return true }
                    let speaker = turns[line].party
                    return speaker != .me && said.contains("my")
                        && (MeetingSummaryWords.tokens(turns[line].speaker ?? "").contains(name)
                            || (speaker.isUnknown && !isToldApart && line > 0
                                && MeetingSummaryWords.tokens(turns[line - 1].text).contains(name)))
                }
                guard isSaid else { return false }
            }
        }
        return true
    }

    /// "The license is renewed", and all anybody said is "I'll renew it": promised work told as finished.
    private func isEarly(_ text: String, cited: [Int]) -> Bool {
        let near = Set(cited.flatMap { ($0 - 1)...($0 + 1) }).filter(turns.indices.contains).flatMap { talk[$0] }
        return MeetingTalk.split(text).contains { sentence in
            let words = sentence.words.map(\.plain)
            return words.indices.contains { index in
                let word = words[index]
                guard word.hasSuffix("ed"), word.count > 4, !Self.telling.contains(word),
                    words[..<index].suffix(4).allSatisfy({ !Self.ahead.contains($0) })
                else { return false }
                let root = MeetingSummaryWords.root(word)
                let said = near.filter { $0.words.contains { MeetingSummaryWords.root($0.plain) == root } }
                // "The data is exported nightly" from "we export it nightly" is a fact: nobody promised it.
                let isWork = said.contains { sentence in
                    sentence.acts.contains { act in
                        act.kind != .plan
                            && act.body.contains { MeetingSummaryWords.root(sentence.words[$0].plain) == root }
                    }
                }
                return isWork
                    && said.allSatisfy { sentence in
                        !sentence.acts.contains { $0.kind == .plan }
                            && !sentence.words.contains {
                                MeetingSummaryWords.root($0.plain) == root && $0.plain.hasSuffix("ed")
                            }
                    }
            }
        }
    }

    /// Verbs that tell what was said or wanted, and words that leave the work ahead.
    private static let telling: Set<String> = [
        "asked", "wanted", "agreed", "needed", "decided", "planned", "proposed", "suggested", "discussed", "offered",
        "promised", "preferred", "liked", "approved", "rejected", "expected", "required", "related", "based", "used",
    ]
    private static let ahead: Set<String> = [
        "will", "to", "be", "should", "can", "must", "may", "would", "could", "if", "once", "when", "until", "not",
        "before", "needs", "no", "without",
    ]

    /// Splits at commas and at words that start another statement. A piece that only carries on a list stays with the
    /// one before it.
    private func pieces(_ words: [MeetingTalk.Word]) -> [[MeetingTalk.Word]] {
        var pieces: [[MeetingTalk.Word]] = [[]]
        for word in words {
            if ["while", "but", "because", "although", "whereas"].contains(word.plain) {
                pieces.append([])
                continue
            }
            if word.plain == "and" {
                pieces.append([])
                continue
            }
            pieces[pieces.count - 1].append(word)
            if word.endsClause { pieces.append([]) }
        }
        var result: [[MeetingTalk.Word]] = []
        for piece in pieces where !piece.isEmpty {
            let isPronoun = piece.prefix(2).contains { ["he", "she"].contains($0.plain) }
            if !result.isEmpty, !isPronoun, subject(piece, opensSentence: false) == nil, agent(piece) == nil,
                !startsWork(piece)
            {
                result[result.count - 1] += piece
            } else {
                result.append(piece)
            }
        }
        return result
    }

    /// "book the venue" after "Jon will send the deck, ": somebody committed to a work with this verb.
    private func startsWork(_ piece: [MeetingTalk.Word]) -> Bool {
        guard let first = piece.first, piece.count > 1, !Self.notVerbs.contains(first.plain) else { return false }
        let root = MeetingSummaryWords.root(first.plain)
        return talk.contains { sentences in
            sentences.contains { sentence in
                sentence.acts.contains { act in
                    act.body.contains { MeetingSummaryWords.root(sentence.words[$0].plain) == root }
                }
            }
        }
    }

    /// The person a piece is about. `names` is nil when nobody here is called that.
    private func subject(
        _ piece: [MeetingTalk.Word], opensSentence: Bool
    ) -> (names: String?, rest: [MeetingTalk.Word])? {
        let lead = piece.prefix { ["also", "then", "later", "meanwhile", "finally", "so", "that"].contains($0.plain) }
        let words = Array(piece.dropFirst(lead.count))
        guard words.count > 1, let first = words.first else { return nil }
        if ["Me", "Others", "I"].contains(first.text) { return (first.text, Array(words.dropFirst())) }
        // "Speaker 2 wants more time", "Jon Park agreed".
        if let label = shownLabel(words), label.count < words.count {
            return (label.map(\.text).joined(separator: " "), Array(words.dropFirst(label.count)))
        }
        let isFirstWord = opensSentence && lead.isEmpty
        let token = MeetingSummaryWords.tokens(first.text).first ?? ""
        let next = words[1].plain
        let isVerb =
            ["will", "is", "was", "has", "had", "should", "must", "can", "needs", "to"].contains(next)
            || next.hasSuffix("ed") || (next.hasSuffix("s") && !next.hasSuffix("ss"))
        var name = words.prefix { word in
            isPerson(word.text) && (!isFirstWord || isNamed(MeetingSummaryWords.tokens(word.text).first ?? ""))
        }
        // "New screens arrived" is about screens, also after "New York".
        if isFirstWord, ordinary.contains(token), !isVerb { name = [] }
        if name.isEmpty {
            // "Sarah approved the budget", and nobody ever said Sarah.
            if first.text.first?.isUppercase == true, !(first.text.count > 1 && first.text == first.text.uppercased()),
                isVerb, !spoken.contains(MeetingSummaryWords.root(token)), !MeetingSummaryWords.isFunctionWord(token),
                !Self.openers.contains(token), !Self.summaryWords.contains(token), !Self.calendarWords.contains(token)
            {
                return (nil, Array(words.dropFirst()))
            }
            return nil
        }
        let rest = Array(words.dropFirst(name.count))
        guard let next = rest.first, next.plain == "to" || !Self.notVerbs.contains(next.plain) else { return nil }
        return (name.map(\.text).joined(separator: " "), rest)
    }

    /// "The release was handled by Cameron", "the talk is assigned to Jon".
    private func agent(_ piece: [MeetingTalk.Word]) -> (name: String, words: [MeetingTalk.Word])? {
        for index in piece.indices.dropLast() {
            let next = piece[index + 1]
            let isAgent =
                piece[index].plain == "by"
                || (piece[index].plain == "to" && index > 0
                    && ["assigned", "given", "handed", "delegated", "passed"].contains(piece[index - 1].plain))
            if isAgent, let label = shownLabel(Array(piece[(index + 1)...])) {
                return (label.map(\.text).joined(separator: " "), label)
            }
            if isAgent, ["Me", "Others"].contains(next.text) || isPerson(next.text) { return (next.text, [next]) }
        }
        return nil
    }

    /// The words that open `words` and are what the transcript calls one of its separated speakers.
    private func shownLabel(_ words: [MeetingTalk.Word]) -> [MeetingTalk.Word]? {
        labels.values.lazy.compactMap { label -> [MeetingTalk.Word]? in
            let parts = label.split(separator: " ").map(String.init)
            return words.prefix(parts.count).map(\.text) == parts ? Array(words.prefix(parts.count)) : nil
        }.max { $0.count < $1.count }
    }

    /// Somebody said it, and never in lowercase.
    private func isNamed(_ token: String) -> Bool {
        names.contains(token) || (capitalized.contains(token) && !ordinary.contains(token))
    }

    private static func promise(_ rest: [MeetingTalk.Word]) -> (Bool, [MeetingTalk.Word]) {
        guard let first = rest.first?.plain else { return (false, rest) }
        let second = rest.dropFirst().first?.plain
        if first == "is", second == "going" { return (true, Array(rest.dropFirst(3))) }
        if first == "has", second == "to" { return (true, Array(rest.dropFirst(2))) }
        if first == "has", second == "agreed" { return (true, Array(rest.dropFirst(3))) }
        guard promising.contains(first) else { return (false, rest) }
        return (true, Array(rest.dropFirst(second == "to" ? 2 : 1)))
    }

    private func stands(_ name: String, will: Bool, _ rest: [MeetingTalk.Word], cited: inout [Int]) -> Bool {
        let text = rest.map(\.text).joined(separator: " ")
        func matches(_ party: Party?, _ alias: String?) -> Bool {
            let wanted = Set(MeetingSummaryWords.tokens(name))
            if let alias, wanted.isSubset(of: Set(MeetingSummaryWords.tokens(alias))) { return true }
            switch party {
            case .me: return ["Me", "I"].contains(name)
            case .others(let id, let known):
                // "Speaker 2" is one person, and "2" alone is nobody.
                if let id, known == nil { return name == labels[id] || name == "Others" }
                return name == "Others"
                    || (known.map { wanted.isSubset(of: Set(MeetingSummaryWords.tokens($0))) } ?? false)
            case .person(let said): return !wanted.isDisjoint(with: Set(MeetingSummaryWords.tokens(said)))
            case nil: return false
            }
        }
        if will {
            let verb = text.split(separator: " ").drop { ["be", "also", "then"].contains($0) }.joined(separator: " ")
            guard let found = commitment(to: Work(verb), near: cited, wide: true), matches(found.party, found.alias)
            else {
                return false
            }
            for index in found.turns where !cited.contains(index) { cited.append(index) }
            return true
        }
        // Nobody says "Speaker 2" aloud, so only their own lines show what they did.
        let isNumbered = turns.contains { $0.speakerID != nil && $0.speaker == nil && $0.speakerLabel == name }
        // What a person did or has: that person is the one a cited sentence is about, or the one who speaks.
        let words = MeetingSummaryWords.content(text)
        guard !words.isEmpty else { return true }
        let near =
            cited + cited.flatMap { [$0 + 1, $0 - 1] }.filter { turns.indices.contains($0) && !cited.contains($0) }
        for index in near {
            for (place, sentence) in talk[index].enumerated() {
                let speaks =
                    matches(turns[index].party, nil)
                    && sentence.words.contains {
                        ["i", "i'll", "i've", "i'm", "my", "we", "we've", "i'd"].contains($0.plain)
                    }
                // "Has Jon signed?", "Jon might sign", "Jon didn't sign".
                let start = speaks ? 0 : isNumbered ? nil : subjectIndex(name, in: sentence)
                guard let start, !sentence.isQuestion, !sentence.isConditional else { continue }
                guard speaks || doesIt(name, rest, from: start, in: sentence) else { continue }
                let clause = sentence.words[start...].prefix { !$0.endsClause }.map(\.text).joined(separator: " ")
                guard speaks || MeetingSummaryWords.isOpposed(clause) == MeetingSummaryWords.isOpposed(text) else {
                    continue
                }
                var said = MeetingSummaryWords.content(sentence.text)
                if sentence.words.contains(where: { Self.pronouns.contains($0.plain) }) {
                    said.formUnion(
                        MeetingSummaryWords.content(talk[index][..<place].map(\.text).joined(separator: " ")))
                    if index > 0 { said.formUnion(content[index - 1]) }
                }
                if 2 * words.intersection(said).count > words.count {
                    if !cited.contains(index) { cited.append(index) }
                    return true
                }
            }
        }
        return false
    }

    /// "Jon liked the deck that Cameron made": Cameron made it. "Jon should leave" is not "Jon left".
    private func doesIt(
        _ name: String, _ claim: [MeetingTalk.Word], from start: Int, in sentence: MeetingTalk
    ) -> Bool {
        let helpers: Set<String> = ["is", "was", "has", "had", "been", "have", "did", "does", "already", "also", "be"]
        guard
            let verb = claim.first(where: { !helpers.contains($0.plain) }).map({ MeetingSummaryWords.root($0.plain) }),
            sentence.words.contains(where: { MeetingSummaryWords.root($0.plain) == verb })
        else { return true }
        // "Signed by Jon."
        if start > 0, sentence.words[start - 1].plain == "by" { return true }
        let after = sentence.words[start...]
        guard let place = after.firstIndex(where: { MeetingSummaryWords.root($0.plain) == verb }) else { return false }
        let wanted = Set(MeetingSummaryWords.tokens(name))
        return !after[..<place].contains { word in
            ["should", "would", "could", "may", "might", "must", "can"].contains(word.plain)
                || (isPerson(word.text) && wanted.isDisjoint(with: MeetingSummaryWords.tokens(word.text)))
        }
    }

    /// "Cameron finished it", not "Hi Cameron," nor "to Cameron".
    private func subjectIndex(_ name: String, in sentence: MeetingTalk) -> Int? {
        let wanted = Set(MeetingSummaryWords.tokens(name))
        let words = sentence.words
        return words.indices.first { index in
            guard wanted.contains(MeetingSummaryWords.tokens(words[index].text).first ?? ""), index + 1 < words.count,
                !words[index].endsClause
            else { return false }
            let next = words[index + 1].plain
            let previous = index > 0 ? words[index - 1].plain : ""
            if ["to", "for", "with", "from", "about", "at", "of", "call", "ask", "tell", "send", "email", "give"]
                .contains(previous)
            {
                return false
            }
            if previous == "by" { return index < 2 || words[index - 2].plain != "not" }
            guard !Self.notVerbs.contains(next), !Self.calendarWords.contains(next) else { return false }
            // "We pay Cameron forty dollars": she is paid.
            let opens =
                index == 0 || words[index - 1].endsClause
                || [
                    "and", "but", "so", "that", "because", "since", "while", "when", "if", "then", "now", "or",
                    "thinks",
                    "think", "said", "says", "where", "which", "as", "after", "before", "until", "unless", "okay",
                    "yes",
                    "also", "only", "both", "maybe", "today", "yesterday", "how", "what", "why",
                ].contains(previous)
            return opens || next.hasSuffix("ed") || next.hasSuffix("s")
                || ["will", "had", "did", "can", "should", "made", "sent", "got", "took", "went"].contains(next)
        }
    }
}

extension MeetingCommitments {
    /// "Dana will book the venue", "You have the key and will leave it on the desk": a sentence of the summary that says
    /// what a person is going to do. "We will receive a sample" and "Dana will be away" say what happens.
    func promisesWork(_ line: String) -> Bool {
        let joins: Set<String> = ["and", "but", "so", "while", "because"]
        return MeetingTalk.split(line).contains { sentence in
            var clauses: [[String]] = [[]]
            for word in sentence.words {
                if joins.contains(word.plain) { clauses.append([]) }
                clauses[clauses.count - 1].append(word.plain)
                if word.endsClause { clauses.append([]) }
            }
            var isPerson = false
            return clauses.contains { clause in
                let words = clause.drop { joins.contains($0) || $0 == "the" }
                let subject = words.prefix { !["will", "has", "needs", "is", "agreed", "promised"].contains($0) }
                // "and will leave it" goes on about the same person.
                if !subject.isEmpty {
                    isPerson =
                        subject.prefix(3).contains { word in
                            let bare = MeetingSummaryWords.tokens(word).first ?? ""
                            return names.contains(bare) || ["me", "you", "i", "he", "she", "others"].contains(bare)
                        }
                        || labels.values.contains {
                            subject.starts(with: $0.lowercased().split(separator: " ").map(String.init))
                        }
                }
                return isPerson && (subject.count < 4 || subject.contains { $0.hasSuffix("'ll") })
                    && words.joined(separator: " ").contains(
                        /(\bwill|'ll|\b(is going|has|needs|agreed|promised) to) (?!be\b|not\b|have\b)/)
            }
        }
    }
}

extension MeetingSummaryLineDraft {
    /// Most of the line is this task: its verb, its thing and who does it, or "will be" and when. "The bill doubled
    /// because of a leak" has more to say than "Fix the leak".
    func isRestated(by line: String) -> Bool {
        let isPassive = line.lowercased().contains(/\b(will|must|needs to|has to) be\b/)
        let words = MeetingSummaryWords.content(line)
        let task = [text, owner, isPassive ? duePhrase : nil].compactMap(\.self).joined(separator: " ")
        let shared = words.intersection(MeetingSummaryWords.content(task))
        let verb = MeetingSummaryWords.tokens(text).first.flatMap(MeetingSummaryWords.stem)
        return shared.count > 1 && 5 * shared.count >= 3 * words.count
            && (isPassive || verb.map(shared.contains) != false)
    }
}
