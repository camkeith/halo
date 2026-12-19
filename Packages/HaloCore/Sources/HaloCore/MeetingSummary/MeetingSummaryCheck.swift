import Foundation

/// Decides what may be stored. A line stands only on transcript lines that hold its words, every number and every
/// name; an owner or a due phrase stands only when someone said it. Whatever fails is dropped, never repaired by
/// guessing.
struct MeetingSummaryCheck {
    /// The share of a line's meaningful words its citations must hold.
    static let minimumSupport = 0.5
    static let maximumCitations = 3
    /// How far from the model's citation a better one is looked for.
    private static let reach = 4
    /// Per part of the transcript.
    static let maximumDecisions = 5
    static let maximumTopics = 8
    static let maximumActions = 10

    let turns: [MeetingSummaryTurn]
    let othersName: String?
    let startedAt: Date
    let isEnglish: Bool
    let calendar: Calendar
    /// What was said after these turns, in later parts of the transcript. Nothing cites it.
    let later: [MeetingSummaryTurn]
    private let content: [Set<String>]
    private let spoken: [Set<String>]
    /// Words that can name a person here: capitalized inside somebody's sentence, or the other side's name.
    private let people: Set<String>
    /// The lines, `later` included, that may take something back, with their words. Found once: a long meeting has
    /// thousands of lines.
    private let reversals: [(index: Int, words: Set<String>)]

    init(
        turns: [MeetingSummaryTurn], othersName: String?, startedAt: Date, isEnglish: Bool, calendar: Calendar,
        later: [MeetingSummaryTurn] = []
    ) {
        self.turns = turns
        self.later = later
        self.othersName = othersName
        self.startedAt = startedAt
        self.isEnglish = isEnglish
        self.calendar = calendar
        content = turns.map { MeetingSummaryWords.content($0.text) }
        spoken = turns.map { Set(MeetingSummaryWords.tokens($0.text)) }
        reversals =
            isEnglish
            ? (turns + later).enumerated().compactMap { index, turn in
                let text = Self.withoutReminders(turn.text)
                guard
                    text.contains(
                        /\b(not|never|instead|already|no longer|only if|cancel(l?ed)?|skip|drop|scrap|hold off)\b|n't\b/
                    )
                else { return nil }
                return (index, MeetingSummaryWords.content(turn.text))
            } : []
        people = turns.reduce(into: Set(MeetingSummaryWords.tokens(othersName ?? "") + ["me"])) {
            $0.formUnion(MeetingSummaryWords.names($1.text))
            // "Raj, can you send it?" starts with the name.
            for word in $1.text.split(separator: " ") where word.last == "," && word.first?.isUppercase == true {
                $0.formUnion(MeetingSummaryWords.tokens(String(word)))
            }
        }
    }

    /// The checked lines in reading order and how many of the model's lines were dropped.
    func lines(_ reply: MeetingSummaryReply) -> (kept: [MeetingSummaryLineDraft], dropped: Int) {
        var kept: [MeetingSummaryLineDraft] = []
        var dropped = 0
        let limits: [MeetingSummaryLineKind: Int] = [
            .decision: Self.maximumDecisions, .topic: Self.maximumTopics, .action: Self.maximumActions,
        ]
        for line in reply.lines {
            if let limit = limits[line.kind], kept.count(where: { $0.kind == line.kind }) >= limit { continue }
            if let draft = checked(line) { kept.append(draft) } else { dropped += 1 }
        }
        return (kept, dropped)
    }

    private func checked(_ original: MeetingSummaryReply.Line) -> MeetingSummaryLineDraft? {
        let line = original.kind == .action ? withoutLeadingName(original) : original
        guard var cited = citations(for: line) else { return nil }
        if line.kind == .action {
            addOwnPromise(line, to: &cited)
            guard !isEnglish || cited.contains(where: { asksOrPromises(turns[$0].text) }) else { return nil }
        }
        if line.kind == .decision, isEnglish, !cited.contains(where: { settles(turns[$0].text) }) { return nil }
        let due = line.due.flatMap { duePhrase($0, cited: &cited) }
        let owner = line.owner.flatMap { owner($0, cited: &cited) }
        return MeetingSummaryLineDraft(
            kind: line.kind, heading: line.heading, text: line.text, owner: owner, duePhrase: due?.phrase,
            dueDay: due?.day, segmentIDs: cited.map { turns[$0].id })
    }

    /// The transcript lines that support `line`, the one that says most of it first, or nil when none do.
    func citations(for line: MeetingSummaryReply.Line) -> [Int]? {
        let words = MeetingSummaryWords.content(line.text)
        let refs = Set(line.refs.map { $0 - 1 }.filter(turns.indices.contains)).sorted()
        guard !words.isEmpty, !refs.isEmpty else { return nil }
        let near = Set(refs.flatMap { max(0, $0 - Self.reach)...min(turns.count - 1, $0 + Self.reach) }).sorted()
        var missing = words
        var chosen: [Int] = []
        while chosen.count < Self.maximumCitations, !missing.isEmpty {
            // The model's own citations win a tie over their neighbors.
            let best = (refs + near).max { left, right in
                let (a, b) = (content[left].intersection(missing).count, content[right].intersection(missing).count)
                if a != b { return a < b }
                return !refs.contains(left) && refs.contains(right)
            }
            // A line that shares one stray word is no proof, unless it holds a number the others do not.
            guard let best else { break }
            let added = content[best].intersection(missing)
            guard
                added.count >= (chosen.isEmpty ? 1 : 2) || added.contains(where: { $0.allSatisfy(\.isNumber) })
                    || (!added.isEmpty && refs.contains(best))
            else { break }
            chosen.append(best)
            missing.subtract(content[best])
        }
        guard !chosen.isEmpty else { return nil }
        let support = Double(words.count - missing.count) / Double(words.count)
        guard support >= Self.minimumSupport,
            MeetingSummaryWords.digits(line.text).isDisjoint(with: missing),
            MeetingSummaryWords.names(line.text).allSatisfy({ name in
                chosen.contains { spoken[$0].contains(name) } || isSpeakerName(name, cited: chosen)
            })
        else { return nil }
        return chosen
    }

    private func isSpeakerName(_ name: String, cited: [Int]) -> Bool {
        guard let othersName else { return false }
        return MeetingSummaryWords.tokens(othersName).contains(name) && cited.contains { turns[$0].track == .others }
    }

    // MARK: Work

    /// "Jon updates the page" claims an owner in the sentence, where nothing checks it. The name moves to the owner,
    /// which stands only when somebody said it.
    private func withoutLeadingName(_ line: MeetingSummaryReply.Line) -> MeetingSummaryReply.Line {
        let words = line.text.split(separator: " ")
        guard words.count > 2, let first = MeetingSummaryWords.tokens(String(words[0])).first, people.contains(first)
        else { return line }
        // "Jon Park updates", and "Jon to update" or "Jon will update".
        let name = words.prefix { people.contains(MeetingSummaryWords.tokens(String($0)).first ?? "") }
        var rest = words.dropFirst(name.count)
        guard let next = rest.first?.lowercased() else { return line }
        if ["to", "will", "should", "must"].contains(next) {
            rest = rest.dropFirst()
        } else if !next.hasSuffix("s") {
            return line
        }
        guard let verb = rest.first else { return line }
        var result = line
        result.text = ([verb.prefix(1).uppercased() + verb.dropFirst()] + rest.dropFirst().map(String.init))
            .joined(separator: " ")
        if result.owner == nil { result.owner = first == "me" ? "Me" : name.joined(separator: " ") }
        return result
    }

    /// "Can you draft it?" and "I'll take it, then" belong together: the model cites both, but the second shares few
    /// words with the task. It is kept because it says who.
    private func addOwnPromise(_ line: MeetingSummaryReply.Line, to cited: inout [Int]) {
        guard line.owner?.lowercased() == "me", cited.count < Self.maximumCitations else { return }
        let words = MeetingSummaryWords.content(line.text)
        let promise = line.refs.map { $0 - 1 }.first { index in
            turns.indices.contains(index) && !cited.contains(index) && turns[index].track == .me
                && speaksForItself(index) && !content[index].isDisjoint(with: words)
        }
        if let promise { cited.append(promise) }
    }

    /// In English a task needs someone promising it, asking for it or saying it has to be done. "The new mesh is
    /// stiffer" is not "Check the mesh". Other languages rely on the model's own review.
    private func asksOrPromises(_ text: String) -> Bool {
        text.replacingOccurrences(of: "\u{2019}", with: "'").lowercased().contains(
            /\b(will(?! (be|have|need)\b)|shall|must|please|i'll|(we|he|she|they)'ll(?! (be|have|need|see)\b)|i can|i could|i'd|let me|let's|going to|gonna|(can|could|would) (you|someone|somebody)|(need|needs|have|has|got) to|should(?! have)|make sure|remember to|don't forget)\b/
        )
    }

    /// What was said after the line's last citation that may take its task or decision back: it names the same thing
    /// with "not", "instead" or "already", or is a "skip it" right after. The review reads these beside the line.
    func doubts(_ line: MeetingSummaryLineDraft) -> [MeetingSummaryTurn] {
        guard isEnglish, line.kind == .action || line.kind == .decision,
            let last = turns.lastIndex(where: { line.segmentIDs.contains($0.id) })
        else { return [] }
        // "Send the draft" and "I already sent the draft" share the thing, not the verb.
        let words = MeetingSummaryWords.content(line.text)
        let verb = MeetingSummaryWords.tokens(line.text).first.flatMap(MeetingSummaryWords.stem)
        let thing = line.kind == .action && words.count > 1 ? words.subtracting([verb].compactMap(\.self)) : words
        guard !thing.isEmpty else { return [] }
        func turn(_ index: Int) -> MeetingSummaryTurn {
            index < turns.count ? turns[index] : later[index - turns.count]
        }
        let soon = ((last + 1)..<min(last + 4, turns.count + later.count)).filter { index in
            Self.withoutReminders(turn(index).text)
                .contains(/\b(skip|cancel|drop|forget|scrap|finished|completed|did|done) (it|that|this)\b/)
        }
        // One stray word of several ("sponsor" for "the sponsor packet") is another subject.
        let named = reversals.filter { index, said in
            guard index > last else { return false }
            let shared = said.intersection(words).count
            return thing.isSubset(of: said) || (shared > 1 && 2 * shared >= words.count)
        }
        return Set(soon + named.map(\.index)).sorted().prefix(2).map(turn)
    }

    /// "Let's not forget that" asks for the work.
    private static func withoutReminders(_ text: String) -> String {
        text.replacingOccurrences(of: "\u{2019}", with: "'").lowercased().replacing(/(\bnot|n't) forget\b/, with: "")
    }

    /// True when a cited English sentence plainly promises or asks for the work, with no condition in it, and nothing
    /// said later casts doubt on it. The model's review is not asked about such a task: it also turned down real ones.
    func isPlainlyAgreed(_ line: MeetingSummaryLineDraft) -> Bool {
        guard isEnglish, line.kind == .action, doubts(line).isEmpty else { return false }
        return turns.contains { turn in
            line.segmentIDs.contains(turn.id)
                && turn.text.replacingOccurrences(of: "\u{2019}", with: "'").lowercased()
                    .split(whereSeparator: { ".?!".contains($0) })
                    .contains {
                        $0.contains(
                            /\b(i'll|i will|(can|could|would|will) you|please|(somebody|someone) (needs to|has to|should|must))\b/
                        ) && !$0.contains(/\b(if|unless|maybe|might|not|never)\b|n't\b/)
                    }
        }
    }

    /// A suggestion, an offer or a fact is not a decision. In English one cited line has to settle it.
    private func settles(_ text: String) -> Bool {
        text.replacingOccurrences(of: "\u{2019}", with: "'").lowercased().contains(
            /\b(let's|decided|decision|agreed?|settled?|settles|locked|(is|are) fixed|approved|rejected|we go with|go(ing)? with|we're not|we are not|we won't|we'll|we will|stays?|keep it|then that's|is the plan|no [a-z ]{1,20} then)\b/
        )
    }

    private func promises(_ text: String) -> Bool {
        text.replacingOccurrences(of: "\u{2019}", with: "'").lowercased().contains(/\bi(?:'ll| will| can)\b/)
    }

    // MARK: Owner

    private static let firstPerson: Set<String> = [
        "i", "i'll", "i'm", "i'd", "i've", "me", "my", "mine", "ich", "mich", "mir", "mein", "je", "j'ai", "moi", "mon",
        "ma", "yo", "mi", "eu", "meu", "minha", "io", "mio", "mia", "ik", "mijn",
    ]

    /// "Me" when a cited line of the Me track speaks in the first person; a name when a cited line says it, or when it
    /// is the name the person gave the other side and that side takes the work itself. Nobody else.
    private func owner(_ name: String, cited: inout [Int]) -> String? {
        let tokens = MeetingSummaryWords.tokens(name)
        guard !tokens.isEmpty else { return nil }
        if ["me", "i", "myself"].contains(name.lowercased()) {
            return cited.contains { turns[$0].track == .me && speaksForItself($0) } ? "Me" : nil
        }
        if let othersName, Set(tokens).isSubset(of: Set(MeetingSummaryWords.tokens(othersName))),
            cited.contains(where: { turns[$0].track == .others && speaksForItself($0) })
        {
            return othersName
        }
        guard
            !["others", "other", "speaker", "they", "them", "someone", "team", "we", "everyone", "us", "you"]
                .contains(where: tokens.contains)
        else { return nil }
        // "Thanks, Jon. I'll update the page": the person who promises is the owner, not the one they talk to.
        if let first = cited.first, turns[first].track == .me, promises(turns[first].text) { return nil }
        if cited.contains(where: { Set(tokens).isSubset(of: spoken[$0]) }) { return name }
        guard cited.count < Self.maximumCitations, let first = cited.first,
            let near = [first - 1, first + 1].first(where: {
                turns.indices.contains($0) && Set(tokens).isSubset(of: spoken[$0])
            })
        else { return nil }
        cited.append(near)
        return name
    }

    private func speaksForItself(_ index: Int) -> Bool {
        let words = turns[index].text.lowercased().replacingOccurrences(of: "’", with: "'")
            .split { !$0.isLetter && $0 != "'" }
        return words.contains { Self.firstPerson.contains(String($0)) }
    }

    // MARK: Due

    /// The phrase as someone said it, and its day when it names exactly one. A phrase nobody said is dropped.
    private func duePhrase(_ phrase: String, cited: inout [Int]) -> (phrase: String, day: String?)? {
        let wanted = MeetingSummaryWords.tokens(phrase)
        guard !wanted.isEmpty, wanted.count <= 12 else { return nil }
        func holds(_ index: Int) -> Bool {
            let said = MeetingSummaryWords.tokens(turns[index].text)
            guard said.count >= wanted.count else { return false }
            return (0...(said.count - wanted.count)).contains { Array(said[$0..<($0 + wanted.count)]) == wanted }
        }
        var source = cited.first(where: holds)
        if source == nil, cited.count < Self.maximumCitations, let first = cited.first {
            source = (max(0, first - 2)...min(turns.count - 1, first + 2)).first(where: holds)
            if let source { cited.append(source) }
        }
        guard let source else { return nil }
        return (phrase, day(of: phrase, saidAt: startedAt.addingTimeInterval(Double(turns[source].startMs) / 1_000)))
    }

    /// `yyyy-MM-dd` in the meeting's calendar, or nil when the phrase is not one day ("next week", "soon").
    func day(of phrase: String, saidAt date: Date) -> String? {
        let resolver = DateResolver(calendar: calendar)
        var text = phrase.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters)).lowercased()
        for lead in [
            "due ", "no later than ", "by ", "before ", "until ", "till ", "on ", "the ", "end of day ", "eod ",
        ] {
            if text.hasPrefix(lead) { text = String(text.dropFirst(lead.count)) }
        }
        for tail in [" at the latest", " end of day", " eod", " morning", " afternoon", " evening"] {
            if text.hasSuffix(tail) { text = String(text.dropLast(tail.count)) }
        }
        if let range = resolver.resolveRange(text, now: date, preference: .upcoming), range.duration > 25 * 3_600 {
            return nil
        }
        guard let resolved = resolver.resolve(text, now: date, preference: .upcoming), resolved.hasDay else {
            return nil
        }
        let parts = resolver.calendar.dateComponents([.year, .month, .day], from: resolved.date)
        // Nobody means a year of five digits, and the store takes four.
        guard let year = parts.year, (1_000...9_999).contains(year), let month = parts.month, let day = parts.day
        else { return nil }
        return String(format: "%04d-%02d-%02d", year, month, day)
    }
}
