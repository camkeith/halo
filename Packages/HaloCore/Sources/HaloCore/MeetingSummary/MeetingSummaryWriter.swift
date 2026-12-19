import Foundation

public enum MeetingSummaryFailure: Error, Equatable, Sendable {
    /// Too little was said to summarize.
    case tooShort
    /// The model's reply was not usable JSON, also after a retry.
    case unreadableReply
    /// Nothing the model wrote was supported by the transcript.
    case nothingSupported
}

/// Writes one summary from a finished transcript through any text model. It holds no model, store or clock: the app
/// gives it `generate`, which carries the request to the language model service.
public struct MeetingSummaryWriter: Sendable {
    public typealias Generate = @Sendable (_ messages: [LLMMessage], _ maxTokens: Int) async throws -> LLMResult

    public struct Source: Sendable {
        public var turns: [MeetingSummaryTurn]
        public var title: String?
        /// The name the person gave the other side, or nil while it is just "Others".
        public var othersName: String?
        public var startedAt: Date
        /// The transcript's language code.
        public var language: String?
        public var calendar: Calendar

        public init(
            turns: [MeetingSummaryTurn], title: String?, othersName: String?, startedAt: Date, language: String?,
            calendar: Calendar
        ) {
            self.turns = turns
            self.title = title
            self.othersName = othersName
            self.startedAt = startedAt
            self.language = language
            self.calendar = calendar
        }
    }

    public struct Output: Equatable, Sendable {
        public var lines: [MeetingSummaryLineDraft]
        public var droppedLines: Int
    }

    /// Fewer words than this is a hello and a goodbye.
    public static let minimumWords = 40
    /// About 20 minutes of talk. Short parts keep each pause for a dictation small and the model's recall high.
    static let partCharacters = 16_000
    static let partOverlap = 3
    static let maxTokens = 1_600

    private let generate: Generate
    private let progress: @Sendable (_ part: Int, _ parts: Int) async -> Void

    public init(
        progress: @escaping @Sendable (_ part: Int, _ parts: Int) async -> Void = { _, _ in },
        generate: @escaping Generate
    ) {
        self.generate = generate
        self.progress = progress
    }

    public static func isTooShort(_ turns: [MeetingSummaryTurn]) -> Bool {
        var words = 0
        for turn in turns {
            words += MeetingSummaryWords.tokens(turn.text).count
            if words >= minimumWords { return false }
        }
        return true
    }

    public func write(_ source: Source, template: MeetingSummaryTemplate) async throws -> Output {
        let turns = source.turns.filter { !$0.text.allSatisfy(\.isWhitespace) }
        guard !Self.isTooShort(turns) else { throw MeetingSummaryFailure.tooShort }
        let parts = Self.parts(turns)
        var lines: [MeetingSummaryLineDraft] = []
        var openings: [MeetingSummaryLineDraft] = []
        var dropped = 0
        for (index, part) in parts.enumerated() {
            try Task.checkCancellation()
            await progress(index + 1, parts.count)
            let result = try await write(
                part, source: source, template: template, position: parts.count > 1 ? (index, parts.count) : nil,
                mayRetry: true)
            lines += result.lines
            // A sentence that stands alone.
            openings +=
                result.lines.first { $0.kind == .overview && ($0.part ?? .init()) == .init() }.map { [$0] } ?? []
            dropped += result.droppedLines
        }
        if parts.count > 1 {
            let body = lines.filter { $0.kind != .overview }
            // Tasks have a list of their own, so the opening is not written from them.
            let facts = body.filter { $0.kind != .action }
            if let overview = try await overview(of: facts, source: source, turns: turns) {
                lines = overview.lines + body
                dropped += overview.droppedLines
            } else {
                lines = openings + body
            }
        }
        lines = Self.merged(lines, order: Dictionary(uniqueKeysWithValues: turns.enumerated().map { ($1.id, $0) }))
        let tasks = lines.filter { $0.kind == .action }
        let talk = Self.isEnglish(source) ? MeetingCommitments(turns: turns, othersName: source.othersName) : nil
        lines.removeAll { line in
            (line.kind == .overview || line.kind == .topic)
                && (talk?.promisesWork(line.text) == true || tasks.contains { $0.isRestated(by: line.text) })
        }
        lines = Self.withoutLooseEnds(lines)
        // A model may say its opening again as a topic.
        let opening = lines.filter { $0.kind == .overview }.map { MeetingSummaryWords.content($0.text) }
        lines.removeAll { line in
            let words = MeetingSummaryWords.content(line.text)
            return line.kind == .topic
                && opening.contains { 5 * words.intersection($0).count >= 4 * words.count }
        }
        guard !lines.isEmpty else { throw MeetingSummaryFailure.nothingSupported }
        if Self.isEnglish(source) {
            for index in lines.indices { lines[index].text = MeetingSummaryWords.addressed(lines[index].text) }
        }
        return Output(lines: lines, droppedLines: dropped)
    }

    /// A sentence of an opening goes with the one it cannot stand without.
    private static func withoutLooseEnds(_ lines: [MeetingSummaryLineDraft]) -> [MeetingSummaryLineDraft] {
        let kept = lines.filter { line in
            [line.part?.after, line.part?.before].compactMap(\.self).allSatisfy { text in
                lines.contains { $0.text == text }
            }
        }
        return kept.count == lines.count ? kept : withoutLooseEnds(kept)
    }

    private static func isEnglish(_ source: Source) -> Bool { source.language?.hasPrefix("en") == true }

    private func write(
        _ turns: [MeetingSummaryTurn], source: Source, template: MeetingSummaryTemplate,
        position: (index: Int, count: Int)?, mayRetry: Bool
    ) async throws -> Output {
        let messages = MeetingSummaryPrompt.messages(
            turns: turns, title: source.title, othersName: source.othersName, template: template, part: position)
        let result = try await generate(messages, Self.maxTokens)
        if result.finish == .cancelled { throw CancellationError() }
        // Topics come last, so a reply cut off there has everything that matters. Cut off earlier it had too much to
        // say: ask again for each half, then take what is there.
        guard var reply = MeetingSummaryReply(result.text),
            result.finish == .stop || !mayRetry || turns.count < 8 || reply.lines.contains(where: { $0.kind == .topic })
        else {
            guard mayRetry, turns.count >= 8 else { throw MeetingSummaryFailure.unreadableReply }
            var output = Output(lines: [], droppedLines: 0)
            for half in [Array(turns[..<(turns.count / 2)]), Array(turns[(turns.count / 2)...])] {
                try Task.checkCancellation()
                let next = try await write(
                    half, source: source, template: template, position: position, mayRetry: false)
                output.lines += next.lines
                output.droppedLines += next.droppedLines
            }
            return output
        }
        var written = result.text
        // Now and then a model files every task under decisions and topics, where the checks refuse them all.
        if !reply.lines.contains(where: { $0.kind == .action }),
            reply.lines.contains(where: { $0.text.contains(/\b(will|needs? to|ha(s|ve) to)\b/) })
        {
            try Task.checkCancellation()
            let again = try await generate(
                messages + [
                    .init(role: .assistant, content: result.text),
                    .init(role: .user, content: MeetingSummaryPrompt.tasksOnly),
                ],
                Self.maxTokens)
            if again.finish == .cancelled { throw CancellationError() }
            reply.lines += MeetingSummaryReply(again.text)?.lines.filter { $0.kind == .action } ?? []
            written += "\n" + again.text
        }
        let check = MeetingSummaryCheck(
            turns: turns, othersName: source.othersName, startedAt: source.startedAt,
            isEnglish: Self.isEnglish(source), calendar: source.calendar,
            later: source.turns.lastIndex { $0.id == turns.last?.id }.map { Array(source.turns[($0 + 1)...]) } ?? [])
        // Or it leaves out the line numbers, and then nothing can show that a line is true. Half a part was asked about
        // twice already.
        if mayRetry {
            reply.lines = try await withRefs(reply.lines, written: written, after: messages, by: check)
        }
        reply.lines = reply.lines.flatMap { $0.sentences(isEnglish: check.isEnglish) }
        let checked = check.lines(reply)
        let reviewed = Self.withoutLooseEnds(try await reviewed(checked.kept, by: check))
        return Output(lines: reviewed, droppedLines: checked.dropped + checked.kept.count - reviewed.count)
    }

    /// Asks once for the numbers of the lines that came without any. Only numbers are taken from the answer, and only
    /// for a line it repeats word for word; the others stay as they are, for the checks to refuse. The model looks for
    /// these numbers after it wrote the line, so each one has to be about the line. An
    /// English task is not asked about: the checks find its lines themselves, and a wrong number would only mislead them.
    private func withRefs(
        _ lines: [MeetingSummaryReply.Line], written: String, after messages: [LLMMessage],
        by check: MeetingSummaryCheck
    ) async throws -> [MeetingSummaryReply.Line] {
        func isCited(_ line: MeetingSummaryReply.Line) -> Bool {
            line.refs.contains { (1...check.turns.count).contains($0) }
        }
        let raw = written.split(whereSeparator: \.isNewline)
        let open = lines.filter { !isCited($0) && !($0.kind == .action && check.isEnglish) }.compactMap { line in
            raw.first { MeetingSummaryReply(String($0))?.lines == [line] }
        }
        guard !open.isEmpty else { return lines }
        try Task.checkCancellation()
        let again = try await generate(
            messages + [
                .init(role: .assistant, content: written),
                .init(role: .user, content: MeetingSummaryPrompt.refsOnly + "\n" + open.joined(separator: "\n")),
            ],
            Self.maxTokens)
        if again.finish == .cancelled { throw CancellationError() }
        let answers = MeetingSummaryReply(again.text)?.lines ?? []
        return lines.map { line in
            guard !isCited(line), let same = answers.first(where: { $0.kind == line.kind && $0.text == line.text })
            else { return line }
            var line = line
            line.refs = same.refs.filter { check.isAbout(line.text, ref: $0) }
            return line
        }
    }

    /// The word check cannot tell "about a third" from "most": the model reads every line again beside the words it
    /// cites and what was said next, and the ones it calls wrong are dropped. A line it passed over is asked about once
    /// more and then dropped too. A task that somebody took on needs no second opinion unless a later line raises a
    /// doubt: of 81 recorded ones the models called 23 wrong, and every one of those was real.
    private func reviewed(
        _ lines: [MeetingSummaryLineDraft], by check: MeetingSummaryCheck
    ) async throws -> [MeetingSummaryLineDraft] {
        let isKept = try await verdicts(on: lines.filter { $0.kind != .action }, by: check)
        let isOpen = { $0.kind == .action && !check.isTakenOn($0) }
        let isTask = try await verdicts(on: lines.filter(isOpen), by: check)
        var (rest, tasks) = (isKept[...], isTask[...])
        return lines.filter { line in
            if line.kind != .action { return rest.removeFirst() }
            return isOpen(line) ? tasks.removeFirst() : true
        }
    }

    private func verdicts(on lines: [MeetingSummaryLineDraft], by check: MeetingSummaryCheck) async throws -> [Bool] {
        var verdicts: [Int: Bool] = [:]
        for _ in 0..<2 {
            let open = lines.indices.filter { verdicts[$0] == nil }
            guard !open.isEmpty else { break }
            try Task.checkCancellation()
            let notes = open.map { index in
                var line = lines[index]
                if let before = lines.first(where: { $0.text == line.part?.after }) {
                    line.text = before.text + " " + line.text
                    line.segmentIDs += before.segmentIDs
                }
                return MeetingSummaryPrompt.Note(line: line, turns: check.context(of: line))
            }
            let result = try await generate(
                MeetingSummaryPrompt.reviewMessages(notes, othersName: check.othersName), 40 + open.count * 20)
            if result.finish == .cancelled { throw CancellationError() }
            for (note, ok) in MeetingSummaryReply.verdicts(result.text) where (1...open.count).contains(note) {
                verdicts[open[note - 1]] = ok
            }
        }
        return lines.indices.map { verdicts[$0] == true }
    }

    /// The opening of a long meeting, written from its checked lines and held to the transcript like every other line.
    /// A poor reply leaves the first opening of each part in place.
    private func overview(
        of lines: [MeetingSummaryLineDraft], source: Source, turns: [MeetingSummaryTurn]
    ) async throws -> Output? {
        guard !lines.isEmpty else { return nil }
        try Task.checkCancellation()
        let result = try await generate(MeetingSummaryPrompt.combineMessages(lines, title: source.title), 400)
        if result.finish == .cancelled { throw CancellationError() }
        guard result.finish == .stop, let reply = MeetingSummaryReply(result.text) else { return nil }
        // First against the lines it was written from, then against what those lines cite.
        let notes = MeetingSummaryCheck(
            turns: lines.enumerated().map { .init(id: String($0), track: .me, startMs: 0, endMs: 0, text: $1.text) },
            othersName: nil, startedAt: .distantPast, isEnglish: false, calendar: source.calendar)
        let check = MeetingSummaryCheck(
            turns: turns, othersName: source.othersName, startedAt: source.startedAt,
            isEnglish: Self.isEnglish(source), calendar: source.calendar)
        let written = reply.lines.filter { $0.kind == .overview }.prefix(MeetingSummaryCheck.maximumOverviews)
            .flatMap { $0.sentences(isEnglish: check.isEnglish) }
        let openings = written.compactMap { line -> MeetingSummaryLineDraft? in
            guard let cited = notes.citations(for: line) else { return nil }
            let segments = Set(cited.flatMap { lines[$0].segmentIDs })
            var opening = check.opening(line.text, cited: turns.indices.filter { segments.contains(turns[$0].id) })
            opening?.part = line.part
            return opening
        }
        let shown = Array(openings.prefix(MeetingSummaryCheck.maximumOverviews))
        let kept = Self.withoutLooseEnds(try await reviewed(shown, by: check))
        return kept.isEmpty
            ? nil : Output(lines: kept, droppedLines: written.count - openings.count + shown.count - kept.count)
    }

    /// Cuts a long transcript at the longest silence near each limit, with a few lines of overlap so a promise and
    /// its answer are read together.
    static func parts(_ turns: [MeetingSummaryTurn]) -> [[MeetingSummaryTurn]] {
        var parts: [[MeetingSummaryTurn]] = []
        var start = 0
        while start < turns.count {
            var end = start
            var characters = 0
            while end < turns.count, characters < partCharacters {
                characters += turns[end].text.count + 12
                end += 1
            }
            let rest = turns[end...].reduce(0) { $0 + $1.text.count + 12 }
            if rest < partCharacters / 4 { end = turns.count }
            if end < turns.count {
                let earliest = start + max(1, (end - start) * 3 / 4)
                end = (earliest..<end).max { gap(turns, before: $0) < gap(turns, before: $1) } ?? end
            }
            parts.append(Array(turns[max(0, start - (parts.isEmpty ? 0 : partOverlap))..<end]))
            start = end
        }
        return parts
    }

    private static func gap(_ turns: [MeetingSummaryTurn], before index: Int) -> Int {
        turns[index].startMs - turns[index - 1].endMs
    }

    /// One list in reading order: the opening, decisions, actions, then topics with a heading's lines together. The
    /// same thing said twice is kept once, with the first place it was said.
    static func merged(_ lines: [MeetingSummaryLineDraft], order: [String: Int]) -> [MeetingSummaryLineDraft] {
        var kept: [MeetingSummaryLineDraft] = []
        for line in lines {
            let words = MeetingSummaryWords.content(line.text)
            if let index = kept.firstIndex(where: { other in
                guard (other.kind == .action) == (line.kind == .action), other.kind != .overview, line.kind != .overview
                else { return other.kind == line.kind && other.text.lowercased() == line.text.lowercased() }
                // Acme's contract is not Globex's, and a plan is not its opposite.
                guard !MeetingSummaryWords.differ(line.text, other.text) else { return false }
                let theirs = MeetingSummaryWords.content(other.text)
                let shared = Double(words.intersection(theirs).count) / Double(max(1, min(words.count, theirs.count)))
                let sameEvidence = !Set(line.segmentIDs).isDisjoint(with: other.segmentIDs)
                return shared >= (sameEvidence ? 0.6 : 0.8)
            }) {
                if kept[index].owner == nil { kept[index].owner = line.owner }
                if kept[index].duePhrase == nil {
                    kept[index].duePhrase = line.duePhrase
                    kept[index].dueDay = line.dueDay
                }
                // What says who or when must stay cited.
                for id in line.segmentIDs where !kept[index].segmentIDs.contains(id) {
                    kept[index].segmentIDs.append(id)
                }
                if line.kind == .decision {
                    kept[index].kind = .decision
                    kept[index].heading = nil
                }
                continue
            }
            kept.append(line)
        }
        func sorted(_ kind: MeetingSummaryLineKind) -> [MeetingSummaryLineDraft] {
            kept.filter { $0.kind == kind }
                .map { (line: $0, place: $0.segmentIDs.compactMap { order[$0] }.min() ?? .max) }
                .sorted { $0.place < $1.place }.map(\.line)
        }
        var headings: [String] = []
        for line in kept {
            if let heading = line.heading, !headings.contains(heading.lowercased()) {
                headings.append(heading.lowercased())
            }
        }
        let topics = headings.flatMap { heading in kept.filter { $0.heading?.lowercased() == heading } }
        return kept.filter { $0.kind == .overview } + sorted(.decision) + sorted(.action) + topics
    }
}
