import Foundation

/// A request to remember something, read from an Ask message without a model (add-agent-memory D4). English only: in
/// other languages nothing is recognized, and the other ways into Memory work.
public enum MemoryCommand: Equatable, Sendable {
    /// The whole message is "Remember that …". The range holds the words after it, in UTF-16 units.
    case exact(Range<Int>)
    /// Something like it, or a request inside a longer message: the words to offer on a card.
    case nearMiss(Range<Int>)

    public var words: Range<Int> {
        switch self {
        case .exact(let words), .nearMiss(let words): words
        }
    }

    public static func read(_ message: String) -> MemoryCommand? {
        let sentences = sentences(of: message)
        for sentence in sentences {
            let text = (message as NSString).substring(with: NSRange(sentence))
            if question.matches(text) { continue }
            if exact.matches(text) {
                // "Remember that restaurant?" asks, and "Remember that." names nothing.
                guard !text.hasSuffix("?"), let words = words(after: exact, in: text, at: sentence) else { continue }
                return sentences.count == 1 ? .exact(words) : .nearMiss(words)
            }
            if let match = closing.first(in: text), match.range(at: 1).length > 0 {
                let words = match.range(at: 1)
                return .nearMiss(sentence.lowerBound + words.location..<sentence.lowerBound + words.upperBound)
            }
            if let words = words(after: opening, in: text, at: sentence) {
                // "Can you remember X?" asks, and X does not: the mark stays with the request.
                let marks = text.reversed().prefix { $0 == "?" }.count
                return .nearMiss(words.lowerBound..<max(words.lowerBound, words.upperBound - marks))
            }
        }
        return nil
    }

    /// A wish about how Halo should answer, which is the only kind of preference. When unsure, it is a fact (D2).
    public static func isAboutAnswers(_ words: String) -> Bool { aboutAnswers.matches(words) }

    // MARK: Forms

    private static let polite = #"^(?:(?:please|halo|hey halo|ok halo|okay halo)[,:]?\s+)*"#
    private static let exact = Pattern(polite + #"remember\s*(?:that\b|this\s*:|:)[\s,:]*"#)
    /// These ask about the past, or ask for a task.
    private static let question = Pattern(
        polite + #"(?:(?:do|did|don['’]?t|didn['’]?t)\s+you\s+(?:still\s+)?remember\b"#
            + #"|(?:can|could|would)\s+you\s+(?:still\s+)?remember\s+(?:"#
            + #"if|when|what|where|who|whom|whose|why|how|which|whether|the|our|that (?:time|day)|me)\b)"#)
    private static let notAFact = #"(?!\s*(?:to|when|what|where|who|whom|whose|why|how|which|whether|if)\b)"#
    private static let opening = Pattern(
        #"(?:(?:^|[,;:]\s*|\b(?:please|you|also|and|then|halo)\s+)remember(?:ed)?"# + notAFact
            + #"(?:\s+(?:that|this)\b(?:\s*:)?|\s*:)?"#
            + #"|\b(?:keep|bear) in mind"# + notAFact + #"(?:\s+that\b|\s*:)?"#
            + #"|\b(?:don['’]?t|do not|never) forget"# + notAFact + #"(?:\s+that\b|\s*:)?"#
            + #"|\b(?:recall|(?:make|take) a note|note down|(?:you should|i want you to) know)(?:\s+that\b|\s*:)"#
            + #"|^(?:please |halo,? )*note(?:\s+that\b|\s*:)|\bjust so you know"#
            + #"|^(?:and |also )?for (?:future reference|the record)\b"#
            + #"|\b(?:save|store|keep) (?:this|that|it)(?:\s+(?:somewhere|for later|in (?:your )?memory))?\s*:)"#
            + #"[\s,:]+"#)
    private static let closing = Pattern(
        #"^(.+?)(?:[,;.]\s*|\s+)(?:(?:and|so|maybe|please|just)\s+)*"#
            + #"(?:(?:remember|note)\s+(?:that|this|it)|(?:keep|save|store)\s+(?:that|this|it)"#
            + #"\s+(?:in mind|for (?:me|later|next time|future reference)|in (?:your )?memory))"#
            + #"(?:\s+(?:for (?:me|later|next time|future reference)|down))?(?:,?\s*please)?[\s.!]*$"#)

    private static let aboutAnswers = Pattern(
        #"\b(?:answer|reply|respond|write|talk|speak)(?: to)?(?: me)?(?: back)?(?: always| only)? (?:in|with|briefly|shortly)\b"#
            + #"|\b(?:give|show|write|use|tell|put|format|state|express|say)\b(?: me)?[^.!?]{0,40}\b(?:in|as|with)\b"#
            + #"[^.!?]{0,20}\b(?:kilomet\w+|km|miles|metric|imperial|celsius|fahrenheit|24[- ]hour|12[- ]hour|euros?|dollars?"#
            + #"|month\w* written out)\b"#
            + #"|\b(?:give|show|write|state|express)\b[^.!?]{0,20}\b(?:distances?|temperatures?|dates?|times?|prices?|weights?"#
            + #"|measurements?|units?|numbers?)\b[^.!?]{0,20}\b(?:in|as|with)\b"#
            + #"|\buse (?:the )?(?:metric|imperial|celsius|fahrenheit|24[- ]hour|12[- ]hour|bullet|short|simple|plain)\b"#
            + #"|\b(?:answers?|repl(?:y|ies)|responses?|explanations?)\b[^.!?]{0,40}\b(?:short\w*|brief\w*|concise\w*|long\w*"#
            + #"|simple|detailed|under|words?|sentences?|paragraphs?|bullet\w*|lists?|tables?|emojis?|formal|informal)\b"#
            + #"|\b(?:short\w*|brief|concise|long\w*|simple|detailed|quick|formal|informal|plain)(?: and \w+)?,?"#
            + #" (?:answers?|repl(?:y|ies)|responses?|explanations?)\b"#
            + #"|\b(?:say|name|tell me|mention|cite)\b[^.!?]{0,20}\b(?:item|source)s?\b[^.!?]{0,20}\banswers?\b"#
            + #"|\b(?:don['’]?t|do not|never|avoid|no) (?:use |using )?(?:emojis?|bullet points?|tables|jargon|lists)\b"#
            + #"|^be (?:brief|concise|short|direct|formal|informal)\b"#)

    // MARK: Sentences

    private static func words(after pattern: Pattern, in text: String, at sentence: Range<Int>) -> Range<Int>? {
        guard let match = pattern.first(in: text) else { return nil }
        let rest = (text as NSString).substring(from: match.range.upperBound)
        guard rest.contains(where: { $0.isLetter || $0.isNumber }) else { return nil }
        return sentence.lowerBound + match.range.upperBound..<sentence.upperBound
    }

    private static let abbreviation = Pattern(
        #"(?:^|\s)(?:\p{Lu}|Dr|Mr|Mrs|Ms|Prof|St|No|vs|approx|e\.g|i\.e|etc)\.\s*$"#)

    /// The message's sentences without the space around them. A line break ends one, a title such as "Dr." does not.
    private static func sentences(of message: String) -> [Range<Int>] {
        let text = message as NSString
        var found: [Range<Int>] = []
        var joinsNext = false
        text.enumerateSubstrings(in: NSRange(0..<text.length), options: .bySentences) { _, range, _, _ in
            let sentence = text.substring(with: range)
            if joinsNext, let last = found.popLast() {
                found.append(last.lowerBound..<range.upperBound)
            } else {
                found.append(range.location..<range.upperBound)
            }
            joinsNext = abbreviation.matches(sentence)
        }
        return found.compactMap { range in
            let units = Array(text.substring(with: NSRange(range)).utf16)
            let isSpace = { (unit: UInt16) in Unicode.Scalar(unit)?.properties.isWhitespace == true }
            guard let first = units.firstIndex(where: { !isSpace($0) }),
                let last = units.lastIndex(where: { !isSpace($0) })
            else { return nil }
            return range.lowerBound + first..<range.lowerBound + last + 1
        }
    }
}

/// The same on every Mac (D8). At a limit Halo says so and saves nothing.
public enum MemoryLimits {
    /// Of one memory, in Unicode scalars, as the database counts.
    public static let characters = 280
    public static let open = 1_000
    /// Of all preferences together, as `AskPrompt.Memory.list` writes them.
    public static let preferenceTokens = 100
}

/// What Ask does with a message that asks to remember something (D2, D4).
public enum MemoryPlan: Equatable, Sendable {
    /// The exact form with a fact in the owner's own words: saved at once, without a model.
    case save(Range<Int>)
    /// Nothing is saved before Save.
    case card(Card)
    case refuse(MemoryRefusal, isWholeMessage: Bool)

    public struct Card: Equatable, Sendable {
        public var words: Range<Int>
        /// The whole message is the request, so no model answers it.
        public var isWholeMessage: Bool
        /// Every word is marked as typed or dictated. Other words can only be a fact.
        public var isOwn: Bool
        /// The kind the card starts with.
        public var isAboutAnswers: Bool
        /// Why the card asks, when the words can be about somebody else's health or private trait. Health in the first
        /// person in words the owner did not type or dictate is somebody else's.
        public var caution: MemoryCaution? = nil
    }

    public static func read(_ message: AskInput) -> MemoryPlan? {
        guard let command = MemoryCommand.read(message.text) else { return nil }
        let words = (message.text as NSString).substring(with: NSRange(command.words))
        let isWhole = if case .exact = command { true } else { false }
        // The whole message goes into the chat, so all of it is checked for what is certainly a secret.
        if let refusal = MemoryRefusal.certainSecret(in: message.text) ?? MemoryRefusal.check(words) {
            return .refuse(refusal, isWholeMessage: isWhole)
        }
        let isOwn = message.origins.areOwn(in: command.words)
        let isAboutAnswers = isOwn && MemoryCommand.isAboutAnswers(words)
        if isWhole, isOwn, !isAboutAnswers, !MemoryRefusal.needsSave(words),
            words.unicodeScalars.count <= MemoryLimits.characters
        {
            return .save(command.words)
        }
        return .card(
            Card(
                words: command.words, isWholeMessage: isWhole, isOwn: isOwn, isAboutAnswers: isAboutAnswers,
                caution: MemoryRefusal.caution(words, isOwn: isOwn)))
    }

    /// The whole message is a request, so Ask answers it without a model.
    public var isWholeMessage: Bool {
        switch self {
        case .save: true
        case .card(let card): card.isWholeMessage
        case .refuse(_, let isWhole): isWhole
        }
    }
}
