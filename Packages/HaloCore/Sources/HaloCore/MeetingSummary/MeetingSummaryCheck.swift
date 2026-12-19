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

    let turns: [MeetingSummaryTurn]
    let othersName: String?
    let startedAt: Date
    let calendar: Calendar
    private let content: [Set<String>]
    private let spoken: [Set<String>]

    init(turns: [MeetingSummaryTurn], othersName: String?, startedAt: Date, calendar: Calendar) {
        self.turns = turns
        self.othersName = othersName
        self.startedAt = startedAt
        self.calendar = calendar
        content = turns.map { MeetingSummaryWords.content($0.text) }
        spoken = turns.map { Set(MeetingSummaryWords.tokens($0.text)) }
    }

    /// The checked lines in reading order and how many of the model's lines were dropped.
    func lines(_ reply: MeetingSummaryReply) -> (kept: [MeetingSummaryLineDraft], dropped: Int) {
        var kept: [MeetingSummaryLineDraft] = []
        var dropped = 0
        func add(_ line: MeetingSummaryLineDraft?) {
            if let line { kept.append(line) } else { dropped += 1 }
        }
        for line in reply.overview { add(checked(line, kind: .overview)) }
        for line in reply.decisions.prefix(Self.maximumDecisions) { add(checked(line, kind: .decision)) }
        for action in reply.actions { add(checked(action)) }
        for topic in reply.topics {
            for line in topic.lines { add(checked(line, kind: .topic, heading: topic.heading)) }
        }
        return (kept, dropped)
    }

    private func checked(_ line: MeetingSummaryReply.Line, kind: MeetingSummaryLineKind, heading: String? = nil)
        -> MeetingSummaryLineDraft?
    {
        citations(for: line).map {
            MeetingSummaryLineDraft(
                kind: kind, heading: heading, text: line.text, segmentIDs: $0.map { turns[$0].id })
        }
    }

    private func checked(_ action: MeetingSummaryReply.Action) -> MeetingSummaryLineDraft? {
        guard var cited = citations(for: action.line) else { return nil }
        let due = action.due.flatMap { duePhrase($0, cited: &cited) }
        let owner = action.owner.flatMap { owner($0, cited: &cited) }
        return MeetingSummaryLineDraft(
            kind: .action, text: action.line.text, owner: owner, duePhrase: due?.phrase, dueDay: due?.day,
            segmentIDs: cited.map { turns[$0].id })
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
            guard let best, !content[best].isDisjoint(with: missing) else { break }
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
        guard let year = parts.year, let month = parts.month, let day = parts.day else { return nil }
        return String(format: "%04d-%02d-%02d", year, month, day)
    }
}
