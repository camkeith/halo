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

        /// Somebody speaks, and nothing says who: "Jon, could you?" may, while no other speaker is called Jon.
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
        /// The lines of the answer that were read with a request: a promise in them was weighed there.
        var weighed: Range<Int>?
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
    /// The separated speakers whose name is known, by id.
    private let speakers: [String: String]
    /// There is a call, so the microphone hears one person. In a room it hears everybody.
    private let isCall: Bool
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

    /// `everyone` is the whole meeting when `turns` are a part of it: a speaker heard only before them is still there.
    init(turns: [MeetingSummaryTurn], everyone: [MeetingSummaryTurn] = []) {
        self.turns = turns
        labels = Dictionary(
            turns.compactMap { turn in turn.speakerID.map { ($0, turn.speakerLabel) } }, uniquingKeysWith: { $1 })
        speakers = Dictionary(
            (everyone + turns).compactMap { turn in turn.speakerID.flatMap { id in turn.speaker.map { (id, $0) } } },
            uniquingKeysWith: { $1 })
        isCall = (everyone + turns).contains { $0.track == .others }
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
        for index in max(0, first - 1)..<turns.count {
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
                    if found?.weighed?.contains(index) == true, [.promise, .plan, .offer].contains(act.kind) {
                        continue
                    }
                    guard var next = settle(act, sentence, place: place, at: index, match, work) else {
                        (found, isRefused) = (nil, true)
                        continue
                    }
                    if next.party?.isUnknown == true, let name = asked(work, said: match.said, before: index) {
                        next.party = .person(name)
                        next.turns.append(index - 1)
                    }
                    next.party = speaker(called: next.party, saidBy: index)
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
        return found?.isOpen == true ? (nil, true) : (found, isRefused)
    }

    /// "Jon, could you send it?" and "Jon will send it" name the speaker Jon Park when no other speaker is called Jon.
    /// Whoever says it speaks of somebody else.
    private func speaker(called party: Party?, saidBy index: Int) -> Party? {
        guard case .person(let name) = party else { return party }
        let wanted = Set(MeetingSummaryWords.tokens(name))
        var found: Party?
        for (id, known) in speakers where wanted.isSubset(of: MeetingSummaryWords.tokens(known)) {
            guard found == nil else { return party }
            found = .others(id: id, name: known)
        }
        return found == turns[index].party ? party : found ?? party
    }

    /// Whoever says this line is not the person called `name`: they have another name, or, when nobody knows theirs or
    /// they are the owner, another separated speaker has that one.
    private func isSomebodyElse(_ name: String, than index: Int) -> Bool {
        let wanted = Set(MeetingSummaryWords.tokens(name))
        if turns[index].speakerID != nil, let known = turns[index].speaker {
            return !wanted.isSubset(of: MeetingSummaryWords.tokens(known))
        }
        return speakers.values.contains { wanted.isSubset(of: MeetingSummaryWords.tokens($0)) }
    }

    /// "Sofia, could you take the packet?" before "Yes, I'll draft it": the one who promises is Sofia, unless another
    /// speaker is called that.
    private func asked(_ work: Work, said: Set<String>, before index: Int) -> String? {
        guard index > 0, MeetingAnswer(turns[index].text) == .accepts else { return nil }
        var work = work
        work.things.formIntersection(said)
        work.names = []
        for (place, sentence) in talk[index - 1].enumerated() {
            for act in sentence.acts {
                if case .request(of: let name?) = act.kind,
                    let match = match(act, in: sentence, place: place, at: index - 1, work, also: content[index]),
                    match.namesVerb
                {
                    return isSomebodyElse(name, than: index) ? nil : name
                }
            }
        }
        return nil
    }

    private func settle(
        _ act: MeetingTalk.Act, _ sentence: MeetingTalk, place: Int, at index: Int, _ match: Match, _ work: Work
    ) -> Commitment? {
        var result = Commitment(
            party: nil, alias: nil, turns: [index], answer: nil, share: match.share, leans: match.leans,
            namesVerb: match.namesVerb, said: match.said)
        result.isDoubtful = sentence.isConditional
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
            }
            if !sentence.isConditional, !sentence.isQuestion,
                let line = taker(of: work, act, place, at: index)
            {
                result.party = turns[line].party
                result.turns.append(line)
                result.answer = line
            }
            // "Let's keep it as it is" is a decision. It is a task once somebody takes it.
            if act.kind == .plan, result.party == nil { return nil }
        case .request, .assignment: return assigned(act, sentence, place, at: index, match, work, result)
        }
        return result
    }

    /// Whoever says this line says every line of the same party: a separated speaker, or the owner on a call.
    private func isOnePerson(_ index: Int) -> Bool { turns[index].speakerID != nil || (turns[index].isMe && isCall) }

    // MARK: Answers

    /// One sentence of a turn that may run over several lines.
    private struct Part {
        let line: Int
        let place: Int
        let sentence: MeetingTalk
    }

    /// The next turn after a request, and what the one who asked said in between.
    private struct Reply {
        let lines: Range<Int>
        let gap: Gap
    }

    private enum Gap {
        /// Nothing, or more about the work: "It is for finance."
        case none
        /// Something else: "Is the gate open?" An "I'm on it" may mean either.
        case talk
        /// Other work, or work whoever answers was asked for by name: the answer belongs to that.
        case work
    }

    /// Whose the work of a request or an assignment is. The name in it holds until somebody else clearly takes the work
    /// in the very next turn. A mere yes from them is a doubt, and a doubt means nobody.
    private func assigned(
        _ act: MeetingTalk.Act, _ sentence: MeetingTalk, _ place: Int, at index: Int, _ match: Match, _ work: Work,
        _ start: Commitment
    ) -> Commitment? {
        var result = start
        let name = act.kind.person
        let isRequest = if case .request = act.kind { true } else { false }
        let isClear = match.namesVerb && !sentence.isConditional && (isRequest || !sentence.isQuestion)
        func given(_ party: Party?, _ line: Int? = nil, alias: String? = nil, weighed: Range<Int>? = nil) -> Commitment
        {
            var next = result
            next.answer = line
            guard isClear else { return next }
            (next.party, next.alias, next.weighed) = (party, alias, weighed)
            if let line { next.turns.append(line) }
            return next
        }
        let reply = reply(to: act, place, at: index, work)
        // The one who asked goes on: "Actually, never mind", "Jon can't, he's away", "Leave it with me".
        let own = index + 1..<(reply?.lines.lowerBound ?? lines(from: index).upperBound)
        for line in own {
            if MeetingAnswer.withdraws(self.start(line)) || MeetingAnswer.someoneRefuses(self.start(line)) {
                return nil
            }
        }
        let rest = talk[index].indices.dropFirst(place + 1).map {
            Part(line: index, place: $0, sentence: talk[index][$0])
        }
        if isOnePerson(index), let line = claim(of: work, name, in: rest + opening(of: own)) {
            return given(turns[index].party, line)
        }
        if let name, own.contains(where: { talk[$0].contains { isOpposed($0, about: name) } }) { return result }
        guard let reply else { return given(name.map { .person($0) }) }
        let first = reply.lines.lowerBound
        let answerer = turns[first].party

        if let name, isSomebodyElse(name, than: first) {
            let (taking, line) = takes(work, match, from: name, isRequest: isRequest, reply)
            let read = first..<(opening(of: reply.lines).last?.line ?? first) + 1
            let after = reply.lines.upperBound
            switch taking {
            case .refused: return nil
            case .theirs:
                // "No, Jon should do it", says the one who asked.
                let isRefused = after < turns.count && MeetingAnswer(turns[after].text) == .refuses
                if isRefused, MeetingAnswer.withdraws(self.start(after)) { return nil }
                return given(isRefused || answerer.isUnknown ? nil : answerer, line, weighed: read)
            case .nothing:
                // A line nobody could place may be the asker's, and then "I'm on it" comes right after.
                if !isOnePerson(first), after < turns.count, isSomebodyElse(name, than: after),
                    case let next = Reply(lines: lines(from: after), gap: .none),
                    takes(work, match, from: name, isRequest: false, next).taking == .theirs
                {
                    return given(nil, after, weighed: first..<next.lines.upperBound)
                }
                return given(.person(name), weighed: read)
            case .doubt:
                // "Yes, the budget is overdue." "Sure", says Jon.
                if after < turns.count, turns[after].speakerID != nil, turns[after].speaker != nil,
                    !isSomebodyElse(name, than: after), verdict(on: work, name, lines(from: after)).answer == .accepts
                {
                    return given(.person(name), after, weighed: first..<lines(from: after).upperBound)
                }
                return given(nil, line, weighed: read)
            }
        }

        let (answer, line) = verdict(on: work, name, reply.lines)
        let parts = opening(of: reply.lines)
        // "Could you draft it? Could you book the venue?" "Sure": the last one was meant.
        if reply.gap == .work || (reply.gap == .talk && name != nil) {
            return reply.gap == .talk && parts.contains { takesBack($0.sentence) }
                ? result : given(name.map { .person($0) })
        }
        switch answer {
        case .refuses, .unsure:
            // "Sorry, I can't." "Leave it with me", says somebody else.
            let after = reply.lines.upperBound
            if after < turns.count, turns[after].party != answerer {
                let next = Reply(lines: lines(from: after), gap: .none)
                let (taking, line) = takes(work, match, from: name ?? "", isRequest: isRequest, next)
                if taking == .theirs {
                    return given(turns[after].party, line, weighed: next.lines)
                }
            }
            if answer == .refuses { return nil }
            if isRequest {
                result.isOpen = true
            } else if let name, answerer == turns[index].party, !mentions(name, line) {
                return given(.person(name))
            }
            return result
        case nil: return result
        case .somethingElse: return given(name.map { .person($0) })
        case .accepts:
            guard let name else {
                // "Yes, please" from somebody who was not meant.
                let said = parts.prefix(2).map { $0.sentence.text.lowercased() }.joined(separator: " ")
                let isWelcome = said.contains(/\b(yes,? please|please do|go ahead|that would (be|help))\b/)
                return isWelcome ? result : given(answerer, line, weighed: line..<line + 1)
            }
            let isTaken =
                claim(of: work, name, in: parts) != nil || (isRequest && agrees(parts, asOne: true))
                || ((isRequest || !answerer.isUnknown) && pledge(of: work, match, name, in: parts) != nil)
            guard isTaken, !answerer.isUnknown, isOnePerson(first) else {
                return isRequest || isTaken
                    ? given(.person(name), line, weighed: reply.lines) : given(.person(name))
            }
            return given(answerer, line, alias: name, weighed: reply.lines)
        }
    }

    /// The turn that answers the act at `index`: the first line within reach of somebody else, with the lines they add. Two
    /// people nobody told apart answer each other on one track, so after a name it is the next line.
    private func reply(to act: MeetingTalk.Act, _ place: Int, at index: Int, _ work: Work) -> Reply? {
        let isNamed = act.kind.person != nil
        let isNext = isNamed && !isOnePerson(index)
        let first = (index + 1..<min(index + (isNamed ? 9 : 4), turns.count)).first {
            isNext || turns[$0].party != turns[index].party
        }
        return first.map { Reply(lines: lines(from: $0), gap: gap(after: act, place, at: index, before: $0, work)) }
    }

    /// What one person says without a break. A transcript line is one sentence, so "Okay. I'm on it." is two of them. Nobody
    /// can say whose the next line is on a track whose people were not told apart.
    private func lines(from first: Int) -> Range<Int> {
        let end = min(first + (isOnePerson(first) ? 6 : 1), turns.count)
        return first..<((first..<end).first { turns[$0].party != turns[first].party } ?? end)
    }

    /// What the one who asked went on to between the act at `index` and the answer at `first`.
    private func gap(
        after act: MeetingTalk.Act, _ place: Int, at index: Int, before first: Int, _ work: Work
    ) -> Gap {
        let name = act.kind.person
        let isRequest = if case .request = act.kind { true } else { false }
        // Whoever answers was asked for this work, so only a question can stand between.
        var isAsked = false
        if name != nil || !isRequest {
            // "Jon, could you draft it? Cameron, please book the venue." Cameron answers for the venue, wherever it stands.
            var from = index
            while from > max(0, index - 8), isOnePerson(index), turns[from - 1].party == turns[index].party {
                from -= 1
            }
            var calls: [(name: String, isRequest: Bool, isThis: Bool)] = []
            for line in from..<first {
                for (other, sentence) in talk[line].enumerated() {
                    for call in sentence.acts {
                        guard let person = call.kind.person, !isSomebodyElse(person, than: first) else { continue }
                        let isRequest = if case .request = call.kind { true } else { false }
                        calls.append((person, isRequest, line == index && other == place && call == act))
                    }
                }
            }
            if turns[first].speaker == nil || turns[first].speakerID == nil {
                // Nobody here has either name, so nobody can say which of the two answers.
                if calls.contains(where: { $0.isRequest }) { calls.removeAll { !$0.isRequest } }
                if Set(calls.map { $0.name }).count > 1 { return .work }
                if name == nil { calls = [] }
            }
            if let last = calls.last {
                guard last.isThis else { return .work }
                isAsked = true
            }
        }
        var gap = Gap.none
        for line in index..<first {
            for (other, sentence) in talk[line].enumerated() where line > index || other >= place {
                let isSame = line == index && other == place
                for call in sentence.acts
                where !isAsked && (!isSame || call.body.lowerBound > act.body.lowerBound) {
                    let isOtherName = name != nil && call.kind.person != nil && call.kind.person != name
                    switch call.kind {
                    case .request, .assignment:
                        if isOtherName { return .work }
                        if isSame || isOnly(work, call, sentence) { continue }
                        // "And please send it to finance": the same person is asked, or whoever answers.
                        guard isAbout(work, name, sentence) else { return .work }
                        if call.kind.person != name { gap = .talk }
                    case .need:
                        if name != nil || !isRequest, !isSame, !isOnly(work, call, sentence) { return .work }
                    case .promise, .plan, .offer: break
                    }
                }
                if !isSame, !isAsked || sentence.isQuestion, !isAbout(work, name, sentence) { gap = .talk }
            }
        }
        return gap
    }

    /// "Please send it by Friday" and "It has to go out this week" ask for the same work again.
    private func isOnly(_ work: Work, _ act: MeetingTalk.Act, _ sentence: MeetingTalk) -> Bool {
        if act.kind == .need, let first = sentence.words.first, Self.pronouns.contains(first.plain) { return true }
        let body = act.body.map { sentence.words[$0].text }.joined(separator: " ")
        return Self.matter(body).isSubset(of: work.things.union([work.verb]))
    }

    /// The sentence says nothing of its own or speaks of the work or the person asked: "Great", "It is urgent", "Jon is
    /// away". "It" and "I'm on it" after "The venue is late" may mean the venue.
    private func isAbout(_ work: Work, _ name: String?, _ sentence: MeetingTalk) -> Bool {
        let matter = Self.matter(sentence.text)
        if matter.isEmpty || !matter.isDisjoint(with: work.things.union([work.verb])) { return true }
        if let name, mentions(name, in: sentence) { return true }
        let words = sentence.words
        return words.indices.contains { index in
            if ["it", "them"].contains(words[index].plain) { return true }
            // "That would help", but not "that venue".
            return ["that", "this", "those", "these"].contains(words[index].plain)
                && (words[index].endsClause || index + 1 == words.count
                    || MeetingSummaryWords.stem(words[index + 1].plain) == nil)
        }
    }

    private func mentions(_ name: String, in sentence: MeetingTalk) -> Bool {
        !Set(MeetingSummaryWords.tokens(name)).isDisjoint(with: MeetingSummaryWords.tokens(sentence.text))
    }

    /// "Jon can't, he's away", but not "Jon, don't worry".
    private func isOpposed(_ sentence: MeetingTalk, about name: String) -> Bool {
        let wanted = Set(MeetingSummaryWords.tokens(name))
        return MeetingSummaryWords.isOpposed(sentence.text)
            && sentence.words.contains {
                !$0.endsClause && !wanted.isDisjoint(with: MeetingSummaryWords.tokens($0.text))
            }
    }

    /// The words that carry meaning, without days and courtesies.
    private static func matter(_ text: String) -> Set<String> {
        MeetingSummaryWords.content(text).subtracting(days).subtracting(courtesies)
    }

    private static let openerRoots = Set(openers.map(MeetingSummaryWords.root))
    private static let courtesies = openerRoots.union(
        ["sounds", "problem", "worry", "worries", "don", "course", "idea", "point"].map(MeetingSummaryWords.root))

    /// The sentences that open a turn, up to the third one that says something.
    private func opening(of lines: Range<Int>) -> [Part] {
        var parts: [Part] = []
        var count = 0
        for line in lines {
            for (place, sentence) in talk[line].enumerated() {
                if count == 3 { return parts }
                parts.append(Part(line: line, place: place, sentence: sentence))
                if !Self.matter(sentence.text).isEmpty { count += 1 }
            }
        }
        return parts
    }

    /// What a turn makes of work its speaker was asked for: its first line that says anything decides. Nil when a no follows
    /// a yes: "Okay. Sorry, I can't."
    private func verdict(
        on work: Work, _ name: String?, _ lines: Range<Int>
    ) -> (answer: MeetingAnswer?, line: Int) {
        let parts = opening(of: lines)
        if let line = claim(of: work, name, in: parts) { return (.accepts, line) }
        // "The gate is late. I'm on it."
        if parts.contains(where: { claims($0.sentence) }) { return (nil, lines.lowerBound) }
        let first =
            lines.first { !Self.matter(turns[$0].text).isEmpty || MeetingAnswer(turns[$0].text) != .somethingElse }
            ?? lines.lowerBound
        let answer = MeetingAnswer(turns[first].text)
        let isTakenBack = answer != .refuses && parts.contains { $0.line > first && takesBack($0.sentence) }
        return (isTakenBack ? nil : answer, first)
    }

    private enum Taking { case theirs, doubt, refused, nothing }

    /// What somebody makes of work that `name` was asked for. Only their own words take it, and only when nothing else was
    /// spoken of: "Okay, I'll draft it tonight", "I'm on it".
    private func takes(
        _ work: Work, _ asked: Match, from name: String, isRequest: Bool, _ reply: Reply
    ) -> (taking: Taking, line: Int) {
        let first = reply.lines.lowerBound
        let parts = opening(of: reply.lines)
        if let taken = pledge(of: work, asked, name, in: parts, onlyNamed: reply.gap != .none) {
            return (parts.contains { $0.line > taken && takesBack($0.sentence) } ? .doubt : .theirs, taken)
        }
        if reply.gap == .work { return (.nothing, first) }
        if let doubt = parts.first(where: { pledge(of: work, asked, $0) != nil }) { return (.doubt, doubt.line) }
        if reply.gap == .talk { return (.nothing, first) }
        let answer = MeetingAnswer(turns[first].text)
        if answer == .refuses { return (.refused, first) }
        // "Sure", "Okay, I need the numbers first": they may have it, or only agree.
        let speaksOfSelf = parts.contains { part in
            part.sentence.acts.isEmpty
                && part.sentence.words.contains { ["i", "i'm", "i've", "i'd"].contains($0.plain) }
        }
        let isYes =
            isRequest && !parts.prefix(2).contains { mentions(name, in: $0.sentence) }
            && (agrees(parts, asOne: false)
                || (answer == .accepts
                    && (turns[first].party.isUnknown
                        || parts.allSatisfy {
                            MeetingSummaryWords.content($0.sentence.text).isSubset(of: Self.openerRoots)
                        })))
            && !welcomes(parts)
        return (speaksOfSelf || isYes || (answer == .unsure && mentions(name, first)) ? .doubt : .nothing, first)
    }

    private enum Pledge {
        /// "I'll draft the budget."
        case named
        /// "I'll draft it", "I'm on it": this work, unless something else was spoken of.
        case meant
        /// "I'll send it", "maybe", "we'll": the work, or what comes after it.
        case doubtful
    }

    /// The line that takes the work.
    private func pledge(
        of work: Work, _ asked: Match, _ name: String, in parts: [Part], onlyNamed: Bool = false
    ) -> Int? {
        var isOnWork = !onlyNamed
        for part in parts {
            let pledge = pledge(of: work, asked, part)
            if pledge == .named || (pledge == .meant && isOnWork) { return part.line }
            isOnWork = isOnWork && isAbout(work, name, part.sentence)
        }
        return nil
    }

    private func pledge(of work: Work, _ asked: Match, _ part: Part) -> Pledge? {
        let sentence = part.sentence
        // "Jon said leave it with me."
        let isReported = sentence.words.contains { ["says", "said", "told", "thought", "joked"].contains($0.plain) }
        if claims(sentence) { return isReported ? .doubtful : .meant }
        var found: Pledge?
        for act in sentence.acts {
            let isPlan = act.kind == .plan && sentence.words.contains { $0.plain == "we'll" }
            guard act.kind == .promise || act.kind == .offer || isPlan else { continue }
            let words = act.body.map { sentence.words[$0].plain }.filter { !Self.fillers.contains($0) }
            let own = Self.matter(words.joined(separator: " "))
            let match = self.match(act, in: sentence, place: part.place, at: part.line, work, asked: asked.said)
            let opensWithVerb = words.first.map(MeetingSummaryWords.root) == work.verb
            guard match?.namesVerb == true || (own == [work.verb] && opensWithVerb) else {
                // "I'll have a draft ready", but not "I'll draft the invitation".
                if match != nil || (own.contains(work.verb) && !opensWithVerb) || !Self.pronouns.isDisjoint(with: words)
                {
                    found = found ?? .doubtful
                }
                continue
            }
            // "I'll draft the agenda for the budget meeting" is other work.
            let object = words.firstIndex {
                Self.pronouns.contains($0) || work.things.contains(MeetingSummaryWords.root($0))
            }
            var rest = Self.matter(words[..<(object ?? words.endIndex)].joined(separator: " "))
            let isNamed = !own.isDisjoint(with: work.things)
            if isNamed, (match?.share ?? 0) < 1 { rest.formUnion(own.subtracting(asked.said)) }
            rest.subtract(work.things.union([work.verb]).union(Self.genericRoots))
            let isFirmly = act.kind == .promise && !sentence.isConditional && (!sentence.isQuestion || isFirm(sentence))
            guard isFirmly, !isReported, rest.isEmpty else {
                found = found ?? .doubtful
                continue
            }
            if isNamed { return .named }
            found = .meant
        }
        return found
    }

    /// The line of `parts` that says "I'm on it" of the work and of nothing else.
    private func claim(of work: Work, _ name: String?, in parts: [Part]) -> Int? {
        for (place, part) in parts.enumerated() {
            if claims(part.sentence) {
                return parts[(place + 1)...].contains { takesBack($0.sentence) } ? nil : part.line
            }
            if !isAbout(work, name, part.sentence) { return nil }
        }
        return nil
    }

    /// Whoever says "I'm on it" after "Somebody has to book it": the same person, or the one who answers.
    private func taker(of work: Work, _ act: MeetingTalk.Act, _ place: Int, at index: Int) -> Int? {
        guard index + 1 < turns.count else { return nil }
        if let line = claim(of: work, nil, in: opening(of: lines(from: index + 1))) { return line }
        guard let reply = reply(to: act, place, at: index, work), reply.gap == .none else { return nil }
        return claim(of: work, nil, in: opening(of: reply.lines))
    }

    /// "I'm on it", "Will do", "Leave it with me": the words of somebody who takes work without naming it. "I'm on that call"
    /// and "I've got that in my notes" are not.
    private func claims(_ sentence: MeetingTalk) -> Bool {
        guard !sentence.isQuestion, !sentence.isConditional else { return false }
        return MeetingTalk.marked([(sentence.words, false)]).split(whereSeparator: { ",.".contains($0) })
            .contains { clause in
                !MeetingSummaryWords.isOpposed(String(clause)) && !clause.contains(/\bwith (him|her|them)\b/)
                    && clause.contains(
                        /^ ?((yes|yeah|yep|ok|okay|sure) )?(on it|will do(?! (you|him|her|them|us|a|an|the|my|some)\b))\b|\bi'm (already )?on (it\b|(that|this)( one)?$)|\bleave (it|that|this)( one)? (with|to) me\b|\b(i've got (it|this|that)|i got this)( one)?( covered| handled| from here| already| now| then)?$|\bconsider it done\b/
                    )
            }
    }

    /// "Sorry, I can't" after a yes.
    private func takesBack(_ sentence: MeetingTalk) -> Bool {
        let text = sentence.text.lowercased()
        return MeetingAnswer(text) == .refuses && text.contains(/\bi('m|'ve)?\b/) && !text.contains(/\bi don't\b/)
    }

    /// "Sure, no problem." From the one who was asked, `asOne`, "I'll ..." is a yes too.
    private func agrees(_ parts: [Part], asOne: Bool) -> Bool {
        let said = parts.prefix(2).map { $0.sentence.text.lowercased() }.joined(separator: " ")
        return said.contains(
            /^((oh|ah|well|um|hmm|ok|okay|yes|yeah|yep|sure|of course|absolutely|certainly|definitely) )*(will do|on it|happy to|gladly|no problem|not a problem|can do|you got it|my pleasure)\b/
        )
            || said.contains(
                /^((oh|ah|well|um|hmm|ok|okay) )*(yes|yeah|yep|sure|of course|absolutely|certainly|definitely)\b/)
            || (asOne && said.contains(/^(i'll|i can)\b/))
    }

    private func welcomes(_ parts: [Part]) -> Bool {
        Self.welcomes(parts.prefix(2).map { $0.sentence.text.lowercased() }.joined(separator: " "))
    }

    /// The answer to an offer tells its speaker to go on. "Good to know" does not.
    private func welcomes(_ index: Int) -> Bool {
        !talk[index].contains { $0.isQuestion } && Self.welcomes(opening(index))
    }

    private static func welcomes(_ said: String) -> Bool {
        !MeetingSummaryWords.isOpposed(said)
            && said.contains(/\b(please do|do (it|that)|go ahead|yes,? please|that would (be|help))\b/)
    }

    /// "I'll send it, okay?" is a promise; "I can send it?" is an offer.
    private func isFirm(_ sentence: MeetingTalk) -> Bool { sentence.words.contains { $0.plain == "i'll" } }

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
    private static let genericRoots = Set(generic.union(["care"]).map(MeetingSummaryWords.root))

    private func match(
        _ act: MeetingTalk.Act, in sentence: MeetingTalk, place: Int, at index: Int, _ work: Work,
        also: Set<String> = [], asked: Set<String> = []
    ) -> Match? {
        let words = sentence.words
        let body = Array(act.body)
        func isVerbPlace(_ position: Int) -> Bool {
            let before = body[..<position]
            guard let last = before.last else { return true }
            // "I'll remind him to draft it": he drafts it.
            if words[last].plain == "to", let one = before.dropLast().last.map({ words[$0] }),
                ["him", "her", "them", "you", "somebody", "someone"].contains(one.plain) || isPerson(one.text)
            {
                return false
            }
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
            // "I'll take it from there" starts where the work ends.
            if text(body[main...]).lowercased().contains("from there") { takesOver = false }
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
                            || (speaker.isUnknown && line > 0 && !isSomebodyElse(name, than: line)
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
