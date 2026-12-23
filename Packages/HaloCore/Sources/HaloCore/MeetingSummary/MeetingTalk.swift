import Foundation

/// One English sentence of a transcript, read for who commits to what: "I'll send it", "Jon, can you book it?",
/// "somebody has to check". It knows a few forms of promise and request and nothing about their topics. A form it does
/// not know commits nobody, so a summary leaves the line or the owner out.
struct MeetingTalk: Equatable, Sendable {
    struct Word: Equatable, Sendable {
        /// Without the punctuation around it.
        let text: String
        /// Lowercased, with straight apostrophes.
        let plain: String
        let endsClause: Bool
    }

    enum Kind: Equatable, Sendable {
        /// The speaker takes the work.
        case promise
        /// Somebody is asked: the person named in the sentence, or whoever answers.
        case request(of: String?)
        /// "Jon will book it."
        case assignment(to: String)
        /// "Somebody has to book it", "the form needs to go out": the work may stand before the words that ask for it.
        case need
        /// "Let's book it", "we'll book it."
        case plan
        /// "I could book it", "shall I book it?": work only once somebody says "please do".
        case offer

        /// Who is asked or given the work by name.
        var person: String? {
            switch self {
            case .request(of: let name): name
            case .assignment(to: let name): name
            case .promise, .need, .plan, .offer: nil
            }
        }
    }

    struct Act: Equatable, Sendable {
        let kind: Kind
        /// The words of the work, and where the next act begins.
        let body: Range<Int>
    }

    let words: [Word]
    let isQuestion: Bool
    let acts: [Act]
    /// "If they still ask, I will move it": the work may never come.
    let isConditional: Bool

    var text: String { words.map(\.text).joined(separator: " ") }

    /// The sentences of one turn. `isPerson` says whether a capitalized word names somebody.
    static func sentences(_ text: String, isPerson: (String) -> Bool) -> [MeetingTalk] {
        split(text).map { MeetingTalk($0.words, isQuestion: $0.isQuestion, isPerson: isPerson) }
    }

    /// Lowercased, with a comma where a clause ends and a full stop or a question mark after each sentence.
    static func marked(_ sentences: some Sequence<(words: [Word], isQuestion: Bool)>) -> String {
        sentences.map { sentence in
            sentence.words.map { $0.plain + ($0.endsClause ? "," : "") }.joined(separator: " ")
                + (sentence.isQuestion ? "?" : ".")
        }.joined(separator: " ")
    }

    static func split(_ text: String) -> [(words: [Word], isQuestion: Bool)] {
        var result: [(words: [Word], isQuestion: Bool)] = []
        var words: [Word] = []
        for raw in text.replacing("\u{2019}", with: "'").split(whereSeparator: \.isWhitespace) {
            let bare = raw.trimmingCharacters(in: .punctuationCharacters.union(.symbols))
            let tail = raw.reversed().prefix { !$0.isLetter && !$0.isNumber }
            if bare.isEmpty {
                // A dash between spaces.
                if let last = words.popLast() {
                    words.append(Word(text: last.text, plain: last.plain, endsClause: true))
                }
                continue
            }
            words.append(Word(text: bare, plain: bare.lowercased(), endsClause: tail.contains { ",;:".contains($0) }))
            if tail.contains(where: { ".?!".contains($0) }) {
                result.append((words, tail.contains("?")))
                words = []
            }
        }
        if !words.isEmpty { result.append((words, false)) }
        return result
    }

    private init(_ words: [Word], isQuestion: Bool, isPerson: (String) -> Bool) {
        self.words = words
        self.isQuestion = isQuestion
        let plain = words.map(\.plain)
        isConditional = plain.indices.contains { index in
            if ["unless", "maybe", "might", "perhaps", "possibly", "hypothetically"].contains(plain[index]) {
                return true
            }
            // "Check if the venue is free" asks for work; "if they call" waits for something.
            return plain[index] == "if"
                && (index == 0
                    || !["check", "see", "ask", "out", "know", "confirm", "sure", "verify", "whether"]
                        .contains(plain[index - 1]))
        }
        var starts: [(kind: Kind, start: Int, body: Int)] = []
        var index = 0
        while index < words.count {
            if let found = Self.act(words, plain, at: index, after: starts.last?.kind, isPerson: isPerson) {
                starts.append((found.kind, index, index + found.length))
                index += found.length
            } else {
                index += 1
            }
        }
        acts = starts.enumerated().map { place, act in
            let end = place + 1 < starts.count ? starts[place + 1].start : words.count
            return Act(kind: act.kind, body: min(act.body, end)..<end)
        }
    }

    private static func act(
        _ words: [Word], _ plain: [String], at index: Int, after last: Kind?, isPerson: (String) -> Bool
    ) -> (kind: Kind, length: Int)? {
        func word(_ offset: Int) -> String { plain.indices.contains(index + offset) ? plain[index + offset] : "" }
        let (first, second, third) = (word(0), word(1), word(2))
        func promise(_ length: Int) -> (kind: Kind, length: Int)? {
            let verb = word(length)
            // "Jon asked whether I will update it."
            if index > 0, ["whether", "if", "when", "what", "how", "until", "once", "why"].contains(plain[index - 1]) {
                return nil
            }
            // "My boss always says I'll do it", "I was thinking I'll do it."
            if plain[..<index].contains(where: { ["says", "said", "thinking", "thought", "joked"].contains($0) }) {
                return nil
            }
            // "I'll be honest" promises nothing; "I'll be sending it" does.
            if verb == "be" { return word(length + 1).hasSuffix("ing") ? (.promise, length + 1) : nil }
            return (.promise, length)
        }
        func request(_ length: Int) -> (kind: Kind, length: Int)? {
            // "Would you believe it?" asks for nothing.
            let idle = [
                "believe", "imagine", "say", "think", "know", "agree", "like", "prefer", "want", "hear", "guess",
            ]
            if idle.contains(word(length)) { return nil }
            if word(length) == "see", !["if", "whether", "to"].contains(word(length + 1)) { return nil }
            return (.request(of: vocative(words, before: index, isPerson: isPerson)), length)
        }

        switch first {
        case "i'll": return promise(1)
        case "i" where ["will", "can", "shall"].contains(second): return promise(2)
        case "i" where second == "could": return (.offer, 2)
        // "Shall I send you one?", "Do you want me to print them?"
        case "shall" where second == "i", "should" where second == "i": return (.offer, 2)
        case "want" where second == "me" && third == "to": return (.offer, 3)
        case "i'm" where second == "gonna": return promise(2)
        case "i'm" where second == "going" && third == "to": return promise(3)
        // "I'm sending it tonight."
        case "i'm" where second.hasSuffix("ing") && second != "going": return promise(1)
        case "i" where second == "am" && third == "going" && word(3) == "to": return promise(4)
        case "i" where ["need", "have"].contains(second) && third == "to": return promise(3)
        case "i" where second == "must": return promise(2)
        case "happy", "glad": if second == "to" { return promise(2) }
        case "let" where second == "me": return third == "know" ? nil : promise(2)
        case "can", "could", "would", "will": if second == "you" { return request(2) }
        case "are" where second == "you" && third == "able" && word(3) == "to": return request(4)
        case "please":
            if case .request = last { return nil }
            return request(1)
        case "you'll": return request(1)
        case "you" where ["should", "must", "will", "to"].contains(second): return request(2)
        case "you" where ["need", "have"].contains(second) && third == "to": return request(3)
        case "remember" where second == "to", "make" where second == "sure": return request(2)
        case "don't" where second == "forget": return request(third == "to" ? 3 : 2)
        case "let's", "we'll": return (.plan, 1)
        case "we" where second == "will": return (.plan, 2)
        case "he'll", "she'll", "they'll": return (.plan, 1)
        case "he", "she", "they": if second == "will" { return (.plan, 2) }
        case "need" where ["someone", "somebody", "anyone"].contains(second) && third == "to": return (.need, 3)
        default: break
        }

        if let name = person(words, at: index, isPerson: isPerson) {
            let next = name.count
            let previous = index > 0 ? plain[index - 1] : ""
            var length: Int?
            if ["will", "shall", "must", "should"].contains(word(next)) { length = next + 1 }
            if ["needs", "has"].contains(word(next)), word(next + 1) == "to" { length = next + 2 }
            if ["agreed", "volunteered", "promised", "offered"].contains(word(next)), word(next + 1) == "to" {
                length = next + 2
            }
            if word(next) == "is", word(next + 1) == "going", word(next + 2) == "to" { length = next + 3 }
            if word(next) == "to", index == 0 || words[index - 1].endsClause { length = next + 1 }
            if word(next) == "is", word(next + 1).hasSuffix("ing"), word(next + 1) != "going" { length = next + 1 }
            // "Either Grace or Jon will book it", "I hope Jon will book it": nobody in particular, or not settled.
            let isPaired = index > 1 && ["or", "and", "nor"].contains(previous) && isPerson(words[index - 2].text)
            let isWeighed = plain[..<index].contains {
                ["hope", "doubt", "wish", "think", "guess", "assume", "suppose", "believe", "said", "says", "whether"]
                    .contains($0)
            }
            if let length, isPaired || isWeighed { return (.need, length) }
            // "I'll ask Jon to book it": Jon has not heard of it yet.
            if word(next) == "to", ["ask", "get", "want", "need", "tell", "asked", "told"].contains(previous) {
                return (last == .promise ? .need : .assignment(to: name.text), next + 1)
            }
            return length.map { (.assignment(to: name.text), $0) }
        }

        let negated = index > 0 && (plain[index - 1].hasSuffix("n't") || ["not", "no"].contains(plain[index - 1]))
        if !negated, ["need", "needs", "has", "have", "got", "ought"].contains(first), second == "to" {
            return (.need, 2)
        }
        // "Nobody should book it yet."
        if index > 0, ["nobody", "one", "never"].contains(plain[index - 1]) { return nil }
        if ["should", "must"].contains(first), !["have", "i", "we", "you", "be"].contains(second) {
            return (.need, 1)
        }
        if ["should", "must"].contains(first), second == "be", index > 0 { return (.need, 2) }
        return nil
    }

    /// The name that starts at `index`: one capitalized word, or two.
    private static func person(
        _ words: [Word], at index: Int, isPerson: (String) -> Bool
    ) -> (text: String, count: Int)? {
        let name = words[index...].prefix(2).prefix { isPerson($0.text) }
        guard let first = name.first else { return nil }
        if name.count == 2, !first.endsClause { return (first.text + " " + words[index + 1].text, 2) }
        return first.endsClause ? nil : (first.text, 1)
    }

    /// "Jon, can you book it?" and "Can you book it, Jon?" The name stands right before the request, or alone between
    /// commas or at an end. Two such names are nobody in particular.
    private static func vocative(_ words: [Word], before start: Int, isPerson: (String) -> Bool) -> String? {
        // "Jon, could you book it, or Cameron?"
        if let last = words.last, isPerson(last.text), words.count > start + 4,
            words[words.count - 2].plain == "or", words[words.count - 3].endsClause
        {
            return nil
        }
        if start > 0, words[start - 1].endsClause, isPerson(words[start - 1].text) {
            // "Jon and Cameron, could you" and "Jon, Cameron, could you" ask two people.
            let before = words[..<(start - 1)]
            let isPaired =
                before.last.map { word in
                    (word.endsClause && isPerson(word.text))
                        || (["and", "or"].contains(word.plain)
                            && before.dropLast().last.map { isPerson($0.text) } == true)
                } == true
            return isPaired ? nil : words[start - 1].text
        }
        var names: [String] = []
        for index in words.indices where isPerson(words[index].text) {
            let opens =
                index == 0 || words[index - 1].endsClause
                || (index <= 2
                    && ["hi", "hey", "okay", "ok", "so", "and", "now", "then", "thanks", "well"]
                        .contains(words[index - 1].plain))
            let closes = words[index].endsClause || index == words.count - 1
            // "Could you draft it, Cameron, could you review it?" The name belongs to the request after it.
            let isNext =
                index + 2 < words.count && ["can", "could", "would", "will"].contains(words[index + 1].plain)
                && words[index + 2].plain == "you"
            if opens, closes, !isNext { names.append(words[index].text) }
        }
        return names.count == 1 ? names[0] : nil
    }
}

/// What the next person made of a request.
enum MeetingAnswer: Equatable, Sendable {
    case accepts
    case refuses
    /// It speaks of itself and says neither: "I'm buried this week."
    case unsure
    case somethingElse

    init(_ text: String) {
        let plain = MeetingSummaryWords.plain(text)
        let sentences = MeetingTalk.split(plain)
        let start = sentences.prefix(2).map { $0.words.map(\.plain).joined(separator: " ") }.joined(separator: " ")
        let hedged = start.contains(
            /\b(but|sorry|unfortunately|cannot|not|never|already|instead|however|unless|except|if|no need)\b|n't\b/)
        let accepted = start.contains(
            /^((oh|ah|well|um|hmm|and|great|good|perfect|thanks) )?(yes|yeah|yep|yup|sure|ok|okay|absolutely|definitely|certainly|of course|will do|on it|i'm on it|no problem|no worries|not a problem|not at all|happy to|gladly|consider it done|can do|got it|right|alright|all right|fine|sounds good|deal|i'll|i will|i can|leave (it|that) (with|to) me|that works|works for me|agreed|understood|you got it|my pleasure)\b/
        )
        // "Yeah, no."
        let turnsAround = accepted && start.contains(/\bno\b(?! (problem|worries|issue|trouble))/)
        let isFine = !hedged && start.contains(/^(\w+ ){1,2}(works|is (fine|good|okay|ok))\b/)
        if isFine || accepted, !turnsAround, !hedged || start.hasPrefix("not a") {
            self = .accepts
        } else if turnsAround {
            self = .refuses
        } else if !accepted,
            start.contains(
                /^((oh|ah|well|um|hmm|honestly|actually|yeah) )*(no|nope|nah|sorry|unfortunately|already|not|never|i can't|i cannot|i won't|i don't|i couldn't|we can't|we won't|don't|it's done|that's done)\b/
            ) || Self.withdraws(MeetingTalk.marked(sentences.prefix(2)))
                || Self.someoneRefuses(MeetingTalk.marked(sentences.prefix(2)))
        {
            self = .refuses
        } else if start.contains(/\b(i|i'm|i've|i'd|i'll|me|my|we|we're|we've)\b/) || hedged {
            self = .unsure
        } else {
            self = .somethingElse
        }
    }

    /// Words that take the last thing back, whatever it was. `said` keeps its punctuation, because the words count only
    /// when they point at that thing and close their clause. "Let's wait for Jon", "cancel that meeting", "leave it on
    /// my desk" and "that's sorted then" do not. Neither does a question or what hangs on an "if" or a "when". When in
    /// doubt the task stays: one click removes it, and a lost one is never seen.
    static func withdraws(_ said: String) -> Bool {
        let said = said.replacing(/[^.?!]*\?/, with: "")
            .replacing(
                /\b(if|when|once|after|whether|as soon as|make sure|let me know|tell me)\b[^.,;:!?]*/, with: "when"
            )
            // "Until January" puts the task off. "Until Jon joins" is about the call.
            .replacing(
                /\blet's wait until (january|february|march|april|may|june|july|august|september|october|november|december)(?=[.,;:!]|$)/,
                with: "let's wait"
            )
            .replacing(/\b(until|till)\b[^.,;:!?]*/, with: "until")
            .replacing(/(\bnot|n't|\bnever) (forget|skip|cancel|scrap|drop|leave|park|postpone)\b/, with: "")
            .replacing(/(\balways|\bi|\byou|'ll|\bmight|\bwould) forget\b/, with: "")
            // "That" and "this" without a thing after them.
            .replacing(
                /\b(that|this)(?=[.,;:!?]|$| (for|until|then|please|anymore|yet|today|yesterday|last|to|on|entirely|completely|is|was|has)\b)/,
                with: "it"
            )
            .replacing(/\b(it|that)('s| is| has been|'s been)\b/, with: "it's")
        return said.contains(
            /\b(scratch it|never ?mind( about)?( it)?|let's (wait|hold off)((?! until)| (with|on) it)|let's hold it|let's postpone it( to [^.,;:!?]+)?|no need( (to do|to send|for) it)?|it's( really)? not necessary|don't bother( (with|doing|sending) it)?|don't (worry about|need) it|actually,? no|let me not( do it)?|(park|leave|forget|skip|cancel|scrap|drop)( about)? it)(?=[.,;:!?]|$| (for (now|today|the moment)|until|then|please|anymore|entirely|completely)\b)/
        )
            || said.contains(
                /\b(it's already (done|handled|sorted|finished|sent|off|taken care of)|it was (done|handled|finished|sent)|already (did|has|have|got)( it)?|already (handled|sorted|finished|completed|sent) it|(finished|completed|handled|did|took care of) it)(?=[.,;:!?]|$| (yesterday|last (week|night|month))(?=[.,;:!?]|$))/
            )
            || said.contains(/^([a-z]+[.,] )?(already (off|done|handled|sorted|finished|sent)|not necessary)\b/)
    }

    /// "Omar asked Grace to check it." "She refused." Another person's no says nothing about what the speaker promised.
    static func someoneRefuses(_ said: String) -> Bool {
        said.contains(
            /\b(he|she|they) (refused|declined|can't|won't|couldn't|said no)(?=[.,;:!]| (to )?do (it|that)\b)/)
    }
}
