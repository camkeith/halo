import Foundation

/// Decides what may be stored. A line stands only on transcript lines that hold its words, every number and every
/// name. In English a task also needs somebody who promised it or asked for it, an owner needs that person's own
/// promise or yes, and a sentence about a person needs the same proof (`MeetingCommitments`). Whatever is in doubt is
/// left out, never repaired by guessing.
struct MeetingSummaryCheck {
    /// The share of a line's meaningful words its citations must hold.
    static let minimumSupport = 0.5
    static let maximumCitations = 3
    /// How far from the model's citation a better one is looked for.
    private static let reach = 4
    /// Per part of the transcript.
    static let maximumOverviews = 3
    private static let timeUnits = Set(
        ["minute", "hour", "day", "night", "week", "weekend", "month", "quarter", "year"].compactMap(
            MeetingSummaryWords.stem))
    static let maximumDecisions = 5
    static let maximumTopics = 8
    static let maximumActions = 10

    let turns: [MeetingSummaryTurn]
    let startedAt: Date
    let isEnglish: Bool
    let calendar: Calendar
    /// What was said after these turns, in later parts of the transcript. Nothing cites it.
    let later: [MeetingSummaryTurn]
    private let content: [Set<String>]
    private let spoken: [Set<String>]
    /// Nil when the transcript is not English: then nobody can be shown to own anything.
    private let commitments: MeetingCommitments?
    /// The lines, `later` included, that may take something back, with their words. Found once: a long meeting has
    /// thousands of lines.
    private let reversals: [(index: Int, words: Set<String>)]

    init(
        turns: [MeetingSummaryTurn], startedAt: Date, isEnglish: Bool, calendar: Calendar,
        later: [MeetingSummaryTurn] = [], everyone: [MeetingSummaryTurn] = []
    ) {
        self.turns = turns
        self.later = later
        self.startedAt = startedAt
        self.isEnglish = isEnglish
        self.calendar = calendar
        content = turns.map { MeetingSummaryWords.content($0.text) }
        spoken = turns.map { Set(MeetingSummaryWords.tokens($0.text)) }
        let commitments = isEnglish ? MeetingCommitments(turns: turns + later, everyone: everyone) : nil
        self.commitments = commitments
        reversals = (turns + later).enumerated().compactMap { index, turn in
            guard let commitments,
                MeetingSummaryWords.isOpposed(turn.text)
                    || Self.withoutReminders(turn.text).contains(/\b(instead|already|only if)\b/)
            else { return nil }
            return (index, commitments.content[index])
        }
    }

    /// The checked lines in reading order and how many of the model's lines were dropped.
    func lines(_ reply: MeetingSummaryReply) -> (kept: [MeetingSummaryLineDraft], dropped: Int) {
        var kept: [MeetingSummaryLineDraft] = []
        var dropped = 0
        let limits: [MeetingSummaryLineKind: Int] = [
            .overview: Self.maximumOverviews, .decision: Self.maximumDecisions, .topic: Self.maximumTopics,
            .action: Self.maximumActions,
        ]
        for line in reply.lines {
            if let limit = limits[line.kind], kept.count(where: { $0.kind == line.kind }) >= limit { continue }
            if let draft = checked(line) { kept.append(draft) } else { dropped += 1 }
        }
        return (kept, dropped)
    }

    private func checked(_ original: MeetingSummaryReply.Line) -> MeetingSummaryLineDraft? {
        let line = original.kind == .action ? withoutLeadingName(original) : original
        guard var cited = citations(for: line), isHeadingSaid(line) else { return nil }
        var owner: String?
        var due: (phrase: String, day: String?)?
        if line.kind == .action {
            due = line.due.flatMap { duePhrase($0, of: line, cited: &cited) }
            if let commitments {
                // The person decides about a task that nobody clearly took on, but one without line numbers has no other
                // proof.
                let (found, isRefused) = commitments.trace(.init(line.text, due: line.due), near: cited)
                let shown = found?.turns ?? []
                guard !isIdle(line.text), commitments.relationsHold(line.text, cited: cited), !isRefused,
                    found != nil
                        || (!line.refs.isEmpty && !isReversed(line.text, cited: cited, takenBack: true, half: true)),
                    !isTakenBack(line.text, after: (cited + shown).max() ?? 0)
                else { return nil }
                // What shows who takes it is cited too.
                for index in shown where index < turns.count && !cited.contains(index) { cited.append(index) }
                owner =
                    switch shown.contains(where: { $0 >= turns.count }) ? nil : found?.party {
                    case .me: "Me"
                    // "Speaker 2" is nobody until the owner names them.
                    case .others(_, let name): name
                    case .person(let name): name
                    case nil: nil
                    }
            }
        } else if let commitments {
            if line.kind == .decision, !cited.contains(where: { settles(turns[$0].text) }) { return nil }
            guard !isReversed(line.text, cited: cited, takenBack: line.kind == .decision) else { return nil }
            var shown = cited
            guard commitments.holds(line.text, cited: &shown) else { return nil }
            cited = shown.filter { $0 < turns.count }
        }
        var draft = MeetingSummaryLineDraft(
            kind: line.kind, heading: line.heading, text: line.text, owner: owner, duePhrase: due?.phrase,
            dueDay: due?.day, segmentIDs: cited.map { turns[$0].id })
        draft.part = line.part
        return draft
    }

    /// Not doing something is no work.
    private func isIdle(_ text: String) -> Bool {
        // "Leave the key on the desk" is work, "Leave it as it is" is not.
        MeetingSummaryWords.plain(text).contains(
            /^((hold off|do not|don't|avoid|never|not|wait|refrain)\b|leave\b.*\b(open|alone|unchanged|as (it )?is|as they are|for now)\b)/
        )
    }

    /// A heading is a few words, and the names and numbers in it were said. One with a name may hold nothing else that
    /// nobody said.
    private func isHeadingSaid(_ line: MeetingSummaryReply.Line) -> Bool {
        guard let heading = line.heading else { return true }
        guard heading.count <= 48, heading.split(separator: " ").count <= 6 else { return false }
        var said = content.reduce(into: Set<String>()) { $0.formUnion($1) }
        for turn in turns where turn.speakerID != nil { said.formUnion(Self.nameWords(turn)) }
        let words = MeetingSummaryWords.content(heading)
        guard MeetingSummaryWords.digits(heading).isSubset(of: said) else { return false }
        let first = MeetingSummaryWords.tokens(heading).first.map { [$0] } ?? []
        let names = (commitments?.names ?? []).intersection(MeetingSummaryWords.names(heading).union(first))
        return names.isEmpty || words.isSubset(of: said)
    }

    /// The opening of a long meeting, held to the transcript again.
    func opening(_ text: String, cited: [Int]) -> MeetingSummaryLineDraft? {
        var cited = cited
        if let commitments {
            guard !isReversed(text, cited: cited, takenBack: true), commitments.holds(text, cited: &cited) else {
                return nil
            }
        }
        return MeetingSummaryLineDraft(kind: .overview, text: text, segmentIDs: cited.map { turns[$0].id })
    }

    /// The line says the opposite of the clause it comes from, or somebody later said the opposite of it. With `half`,
    /// a question or a clause with half of the words counts too: "Can you stop emailing them?" is no "Email them".
    private func isReversed(_ text: String, cited: [Int], takenBack: Bool, half: Bool = false) -> Bool {
        let words = MeetingSummaryWords.content(text)
        let isOpposed = MeetingSummaryWords.isOpposed(text)
        guard !words.isEmpty else { return false }
        let sources = cited.flatMap { clauses(turns[$0], questions: half) }.filter {
            let shared = MeetingSummaryWords.content($0).intersection(words).count
            return half ? 2 * shared >= words.count : 5 * shared >= 4 * words.count
        }
        if !sources.isEmpty, !sources.contains(where: { MeetingSummaryWords.isOpposed($0) == isOpposed }) {
            return true
        }
        return takenBack && isTakenBack(text, after: cited.max() ?? 0)
    }

    /// One clause said later holds every word of the line and says not to.
    private func isTakenBack(_ text: String, after last: Int) -> Bool {
        let words = MeetingSummaryWords.content(text)
        guard words.count > 1, !MeetingSummaryWords.isOpposed(text) else { return false }
        return reversals.contains { index, said in
            index > last && words.isSubset(of: said)
                && clauses(turn(index)).contains {
                    MeetingSummaryWords.isOpposed($0) && words.isSubset(of: MeetingSummaryWords.content($0))
                }
        }
    }

    private func clauses(_ turn: MeetingSummaryTurn, questions: Bool = false) -> [String] {
        MeetingTalk.split(turn.text).filter { questions || !$0.isQuestion }.flatMap { sentence in
            var parts: [[String]] = [[]]
            for word in sentence.words {
                if ["but", "because", "so", "since", "while"].contains(word.plain) { parts.append([]) }
                parts[parts.count - 1].append(word.text)
                if word.endsClause { parts.append([]) }
            }
            return parts.map { $0.joined(separator: " ") }
        }
    }

    private func turn(_ index: Int) -> MeetingSummaryTurn {
        index < turns.count ? turns[index] : later[index - turns.count]
    }

    /// The transcript line with this 1-based number says more of the text than one stray word. "Sunday" alone, said about
    /// something else, would lend a wrong line its day.
    func isAbout(_ text: String, ref: Int) -> Bool {
        let words = MeetingSummaryWords.content(text)
        return turns.indices.contains(ref - 1)
            && content[ref - 1].intersection(words).count >= min(2, max(1, words.count))
    }

    /// The transcript lines that support `line`, the one that says most of it first, or nil when none do.
    func citations(for line: MeetingSummaryReply.Line) -> [Int]? {
        // Nobody says "Speaker 2" aloud: that person has to be the one who speaks in a cited line.
        var text = line.text
        var numbered: Set<String> = []
        for label in Set(turns.filter { $0.speakerID != nil && $0.speaker == nil && !$0.isMe }.map(\.speakerLabel)) {
            let bare = text.replacingOccurrences(of: "\\b\(label)\\b", with: "", options: .regularExpression)
            guard bare != text else { continue }
            text = bare
            numbered.insert(label)
        }
        let words = MeetingSummaryWords.content(text)
        let refs = Set(line.refs.map { $0 - 1 }.filter(turns.indices.contains)).sorted()
        // A model may forget the numbers of a task. Somebody has to have taken it on anyway, so any line can show it.
        guard !words.isEmpty, !refs.isEmpty || (line.kind == .action && isEnglish) else { return nil }
        let near =
            refs.isEmpty
            ? Array(turns.indices)
            : Set(refs.flatMap { max(0, $0 - Self.reach)...min(turns.count - 1, $0 + Self.reach) }).sorted()
        let names = MeetingSummaryWords.names(text)
        let named = Set(names.compactMap(MeetingSummaryWords.stem))
        var missing = words
        var chosen: [Int] = []
        while chosen.count < Self.maximumCitations, !missing.isEmpty {
            // The model's own citations win a tie over their neighbors.
            let best = (refs + near).max { left, right in
                let (a, b) = (content[left].intersection(missing).count, content[right].intersection(missing).count)
                if a != b { return a < b }
                return !refs.contains(left) && refs.contains(right)
            }
            // A line that shares one stray word is no proof, unless it holds a number or a name the others do not.
            guard let best else { break }
            let added = content[best].intersection(missing)
            guard
                added.count >= (chosen.isEmpty ? 1 : 2) || added.contains(where: { $0.allSatisfy(\.isNumber) })
                    || !added.isDisjoint(with: named)
                    || (!added.isEmpty && refs.contains(best))
            else { break }
            chosen.append(best)
            missing.subtract(content[best])
        }
        guard !chosen.isEmpty else { return nil }
        for label in numbered where !chosen.contains(where: { turns[$0].speakerLabel == label }) {
            guard chosen.count < Self.maximumCitations,
                let line = refs.first(where: { turns[$0].speakerLabel == label })
            else { return nil }
            chosen.append(line)
        }
        // "Jon wants it by Friday" cites Jon's own line, which does not say his name.
        for index in chosen where turns[index].speakerID != nil { missing.subtract(Self.nameWords(turns[index])) }
        let support = Double(words.count - missing.count) / Double(words.count)
        guard support >= Self.minimumSupport,
            MeetingSummaryWords.digits(text).isDisjoint(with: missing),
            // One sentence has fewer words to go by. "Every other month" is as exact as a number.
            line.part == nil || Self.timeUnits.isDisjoint(with: missing),
            names.allSatisfy({ name in
                chosen.contains { spoken[$0].contains(name) } || isSpeakerName(name, cited: chosen)
            })
        else { return nil }
        return chosen
    }

    /// The cited line is that person's own.
    private func isSpeakerName(_ name: String, cited: [Int]) -> Bool {
        cited.contains { MeetingSummaryWords.tokens(turns[$0].speaker ?? "").contains(name) }
    }

    /// The words of a speaker's name, without its numbers: "Room 5 wants 5 chairs" still needs the chairs said.
    private static func nameWords(_ turn: MeetingSummaryTurn) -> Set<String> {
        MeetingSummaryWords.content(turn.speaker ?? "").filter { !$0.allSatisfy(\.isNumber) }
    }

    // MARK: Work

    /// "Jon updates the page" claims an owner in the sentence. The name goes: the owner comes from the transcript.
    private func withoutLeadingName(_ line: MeetingSummaryReply.Line) -> MeetingSummaryReply.Line {
        let words = line.text.split(separator: " ")
        let people = (commitments?.names ?? []).union(["me"])
        // "Speaker 2 sends", and "Jon Park updates".
        let label =
            turns.lazy.filter { $0.speakerID != nil }.map { $0.speakerLabel.split(separator: " ") }
            .first(where: words.starts)?.count ?? 0
        let name = max(
            label, words.prefix { people.contains(MeetingSummaryWords.tokens(String($0)).first ?? "") }.count)
        guard words.count > 2, name > 0 else { return line }
        // "Jon to update" and "Jon will update".
        var rest = words.dropFirst(name)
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
        return result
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
        let soon = ((last + 1)..<min(last + 4, turns.count + later.count)).filter { index in
            // "And I'll draft the study." "Never mind, Cameron finished it": the study, not the task before it.
            !(index - 1 > last && commitments?.startsWork(index - 1) == true)
                && Self.withoutReminders(turn(index).text)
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

    /// The cited lines and what was said right after each, where somebody may refuse, change the plan or say it is
    /// done, in the order they were spoken.
    func context(of line: MeetingSummaryLineDraft) -> [MeetingSummaryTurn] {
        let cited = turns.indices.filter { line.segmentIDs.contains(turns[$0].id) }
        let near = Set(cited.flatMap { $0...($0 + 2) }).sorted().filter { $0 < turns.count + later.count }.map(turn)
        return near + doubts(line).filter { !near.contains($0) }
    }

    /// Somebody promised the task, accepted it or asked for it, and nothing said later casts doubt on it.
    func isTakenOn(_ line: MeetingSummaryLineDraft) -> Bool {
        guard let commitments, doubts(line).isEmpty else { return false }
        let cited = turns.indices.filter { line.segmentIDs.contains(turns[$0].id) }
        return commitments.isTakenOn(line.text, due: line.duePhrase, near: cited)
    }

    /// A suggestion, an offer or a fact is not a decision. In English one cited line has to settle it.
    private func settles(_ text: String) -> Bool {
        text.replacingOccurrences(of: "\u{2019}", with: "'").lowercased().contains(
            /\b(let's|decided|decision|agreed?|settled?|settles|locked|(is|are) fixed|approved|rejected|we go with|go(ing)? with|we're not|we are not|we won't|we'll|we will|stays?|keep it|then that's|then [a-z ]{1,20} it is|we wait|stick with|is the plan|no [a-z ]{1,20} then)\b/
        )
    }

    // MARK: Due

    /// The phrase as someone said it about this task, and its day when it names exactly one. It comes from a cited line
    /// or the one after it.
    private func duePhrase(
        _ phrase: String, of line: MeetingSummaryReply.Line, cited: inout [Int]
    ) -> (phrase: String, day: String?)? {
        let wanted = MeetingSummaryWords.tokens(phrase)
        guard !wanted.isEmpty, wanted.count <= 12, !phrase.lowercased().contains(/\b(yesterday|last|ago|earlier)\b/)
        else { return nil }
        let words = MeetingSummaryWords.content(line.text).subtracting(MeetingSummaryWords.content(phrase))
        let verb = MeetingSummaryWords.tokens(line.text).first.map(MeetingSummaryWords.root)
        func holds(_ index: Int) -> Bool {
            MeetingTalk.split(turns[index].text).contains { sentence in
                let text = sentence.words.map(\.text).joined(separator: " ")
                let said = MeetingSummaryWords.tokens(text)
                guard said.count >= wanted.count,
                    (0...(said.count - wanted.count)).contains(where: {
                        Array(said[$0..<($0 + wanted.count)]) == wanted
                    })
                else { return false }
                guard isEnglish, said.count > wanted.count + 2 else { return true }
                // "I'm away by Friday" and "the bank closes on Friday" say nothing about the task "Call the bank".
                let isAbout =
                    !words.isDisjoint(with: MeetingSummaryWords.content(text))
                    || said.contains { ["it", "that", "this", "those", "them"].contains($0) }
                return isAbout
                    && said.contains { word in
                        MeetingSummaryWords.root(word) == verb
                            || [
                                "i'll", "will", "can", "could", "need", "needs", "want", "have", "has", "due",
                                "deadline",
                                "ready", "done", "finished", "get", "should", "must",
                            ].contains(word)
                    }
            }
        }
        var source = cited.first(where: holds)
        if source == nil {
            source = cited.map { $0 + 1 }.first { turns.indices.contains($0) && !cited.contains($0) && holds($0) }
            if let source { cited.append(source) }
        }
        guard let source else { return nil }
        return (phrase, day(of: phrase, saidAt: startedAt.addingTimeInterval(Double(turns[source].startMs) / 1_000)))
    }

    /// `yyyy-MM-dd` in the meeting's calendar, or nil when the phrase is not one day ("next week", "soon").
    func day(of phrase: String, saidAt date: Date) -> String? {
        // "Next Friday" is this week's for some people and the week after for others. "After Friday" is no day.
        guard
            !phrase.lowercased().contains(
                /\bnext (mon|tues|wednes|thurs|fri|satur|sun)day\b|\b(after|since|from|starting|every|each|not before|last|yesterday|ago)\b/
            )
        else { return nil }
        let resolver = DateResolver(calendar: calendar)
        var text = phrase.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters)).lowercased()
        for lead in [
            "due ", "no later than ", "by ", "before ", "until ", "till ", "on ", "the ", "end of day ", "eod ",
        ] {
            if text.hasPrefix(lead) { text = String(text.dropFirst(lead.count)) }
        }
        if ["tonight", "this morning", "this afternoon", "this evening"].contains(text) { text = "today" }
        for tail in [" at the latest", " end of day", " eod", " morning", " afternoon", " evening"] {
            if text.hasSuffix(tail) { text = String(text.dropLast(tail.count)) }
        }
        if let range = resolver.resolveRange(text, now: date, preference: .upcoming), range.duration > 25 * 3_600 {
            return nil
        }
        guard let resolved = resolver.resolve(text, now: date, preference: .upcoming), resolved.hasDay else {
            return nil
        }
        // "By Wednesday", said on a Wednesday.
        if text.hasSuffix("day"), text != "today", resolver.calendar.isDate(resolved.date, inSameDayAs: date) {
            return nil
        }
        let parts = resolver.calendar.dateComponents([.year, .month, .day], from: resolved.date)
        // Nobody means a year of five digits, and the store takes four.
        guard let year = parts.year, (1_000...9_999).contains(year), let month = parts.month, let day = parts.day
        else { return nil }
        return String(format: "%04d-%02d-%02d", year, month, day)
    }
}
