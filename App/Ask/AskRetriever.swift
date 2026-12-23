import Foundation
import HaloCore
import HaloData
import HaloUI

/// Model-free evidence for one Ask turn. Prompt passages and their citation records share the same order.
nonisolated struct AskRetriever: Sendable {
    struct Result: Sendable {
        var passages: [AskPrompt.Passage] = []
        var sources: [AskSourceRecord] = []
        var attachments: [AskPrompt.AttachmentChunk] = []
        var evidence: AskEvidenceRecord
        var evidenceLine: String
        var snapshot: AskQuery.Snapshot?
        /// Added to the system text when the passages are not from the question's dates.
        var datesNote = ""
        fileprivate var remembered = MemoryMessages()
        /// Notes, meetings or messages that matched had no place left.
        fileprivate var leftOut = false
        /// The trust label of each passage made, by its source.
        fileprivate var labels: [String: TaintLabel] = [:]

        /// The highest trust label of the passages returned (add-agent-tools D6): first-party when there are none.
        var taint: TaintLabel { .highest(sources.compactMap { labels[Self.key($0)] }) }

        fileprivate mutating func label(_ source: AskSourceRecord, _ label: TaintLabel) {
            let key = Self.key(source)
            labels[key] = .highest([labels[key] ?? .firstParty, label])
        }

        static func key(_ source: AskSourceRecord) -> String {
            "\(source.kind)\u{1F}\(source.itemID)\u{1F}\(source.spanStart ?? -1)\u{1F}\(source.spanEnd ?? -1)"
        }
    }

    let store: LocalStore
    var tier: HardwareTier = .essentials
    /// Nil without the search model: word search alone.
    var embedder: (any PassageEmbedder)?
    /// Memory is on: a request to remember is not evidence beside the memory it made (add-agent-memory D5).
    var remembers = false
    /// Rules that are off until they are scored.
    var trials = RetrievalTrials()
    /// Covers loading the model. Past it, Ask answers from word search.
    private static let meaningDeadline: Duration = .milliseconds(1_500)
    private var passageLimit: Int { tier == .gigabytes48 ? 16 : 12 }
    private static let searchLimit = 40

    func landingStarters(facts: AskStarters.Facts, recentDictationIDs: [String], now: Date, calendar: Calendar)
        async throws -> [String]
    {
        guard !recentDictationIDs.isEmpty else { return [] }
        let texts = try await store.dictationTexts(ids: recentDictationIDs)
        let recent = recentDictationIDs.compactMap { texts[$0] }.filter {
            !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        var candidates = facts
        if let newest = recent.first {
            candidates.recentTerm = AskStarters.distinctiveTerm(in: newest, background: Array(recent.dropFirst()))
        }
        // Even a dated summary row may have no transcript. Only offer questions that find passages.
        let scope = AskScope(shipped: [.dictations])
        var grounded: [String] = []
        for question in AskStarters.starters(candidates) {
            let result = try await retrieve(question, scope: scope, now: now, calendar: calendar)
            if !result.passages.isEmpty, result.evidence.dates?.widened != true { grounded.append(question) }
        }
        return grounded
    }

    func retrieve(
        _ question: String, scope: AskScope, excluding conversationID: String? = nil,
        attachments: [AskPrompt.AttachmentChunk] = [], attachmentBudget: Int = 0,
        now: Date, calendar: Calendar, locale: Locale = .autoupdatingCurrent
    ) async throws -> Result {
        var query = AskQueryTerms.parse(question, now: now, calendar: calendar)
        var kinds = Set(scope.orderedKinds)
        if scope.shipped.contains(.notes), !scope.items.isEmpty { kinds.insert(.notes) }
        if query.snapshot != nil { kinds.formIntersection([.notes, .meetings]) }
        let ordered = AskScope.Kind.displayOrder.filter(kinds.contains)
        var result = Result(
            attachments: query.snapshot == nil
                ? Self.attachmentChunks(attachments, terms: query.terms, budget: attachmentBudget) : [],
            evidence: AskEvidenceRecord(kinds: ordered.map(\.rawValue), passages: 0, items: 0),
            evidenceLine: AskPassages.noWordsLine, snapshot: query.snapshot)
        guard !query.isEmpty, query.snapshot != .needsDate else { return result }

        if remembers { result.remembered = try await store.memoryMessages() }
        let time = AskTimeFormat(locale: locale, calendar: calendar)
        // Only current text has vectors, so a question about past versions uses word search alone.
        let byMeaning = query.snapshot == nil && !query.includesEarlierVersions && !query.terms.isEmpty
        async let vector = byMeaning ? embedder?.queryVector(question, within: Self.meaningDeadline) : nil
        var items: Set<Item> = []
        let asked = query
        // The score of the passage nearest in meaning at every date that was searched.
        var closestOfAll: Float = 0
        result.evidence.dates = AskSearchedDates(query, calendar: calendar)
        while true {
            // The newest dictations of a time, up to `limit` passages. Nil once there are no more.
            func appendDictations(
                after cursor: DictationSummary?, range: DateInterval, limit: Int
            ) async throws -> DictationSummary? {
                var cursor = cursor
                while result.passages.count < limit {
                    try Task.checkCancellation()
                    let size = limit - result.passages.count
                    let page = try await store.dictationSummaries(before: cursor, limit: size, range: range)
                    let hits = page.map {
                        SearchHit(
                            id: $0.id, kind: .dictation, title: "Dictation", createdAt: $0.createdAt, excerpt: nil)
                    }
                    try await append(hits, terms: [], time: time, now: now, to: &result, items: &items)
                    guard page.count == size else { return nil }
                    cursor = page.last
                }
                return try await store.dictationSummaries(before: cursor, limit: 1, range: range).isEmpty ? nil : cursor
            }
            let dictationRange = query.dateOnly && kinds.contains(.dictations) ? query.range : nil
            var moreDictations: DictationSummary?
            if let dictationRange {
                // Half the places stay free for the other kinds, and go to dictations when those do not fill them.
                moreDictations = try await appendDictations(
                    after: nil, range: dictationRange, limit: kinds.count > 1 ? passageLimit / 2 : passageLimit)
            }
            try await appendMatches(
                query, scope: scope, excluding: conversationID, time: time, now: now, calendar: calendar, to: &result,
                items: &items)
            if let dictationRange, let cursor = moreDictations {
                moreDictations = try await appendDictations(after: cursor, range: dictationRange, limit: passageLimit)
            }
            if query.dateOnly {
                let more = result.leftOut || moreDictations != nil
                result.evidence.dates?.newestOnly = more
                if more, let range = query.range {
                    result.evidence.dates?.total = try await store.evidenceItems(
                        in: range, query: indexedQuery(query, scope: scope),
                        dictations: kinds.contains(.dictations), chats: scope.kinds.contains(.chats),
                        excluding: conversationID)
                }
            }
            if result.evidence.dates?.unmatched != true, let vector = await vector, let space = embedder?.space {
                let found = try await near(
                    vector, query: query, scope: scope, space: space, remembered: result.remembered)
                let best = found.first?.score ?? 0
                closestOfAll = best
                let close = found.filter { $0.score >= best - SemanticSearch.askMargin }
                // No word matches in those dates, so a much closer passage from another date may be the answer.
                var elsewhere: [SemanticHit] = []
                if query.range != nil, result.passages.isEmpty, !found.isEmpty {
                    let all = try await near(
                        vector, query: query.withoutDates, scope: scope, space: space, remembered: result.remembered)
                    let closest = all.first?.score ?? best
                    elsewhere = all.filter {
                        $0.score > best + SemanticSearch.askMargin && $0.score >= closest - SemanticSearch.askMargin
                    }
                }
                if !close.isEmpty { fuse(close, query: query, time: time, now: now, into: &result) }
                if !elsewhere.isEmpty {
                    var others = Result(evidence: result.evidence, evidenceLine: "")
                    fuse(elsewhere, query: query.withoutDates, time: time, now: now, into: &others)
                    add(others, to: &result)
                    result.evidence.dates?.weak = true
                }
                items = Set(result.sources.compactMap { Item(source: $0) })
            }
            // Halo may have misread the dates, and a wrong date must not hide the answer: look once more without them.
            guard result.passages.isEmpty, query.snapshot == nil, !query.terms.isEmpty else { break }
            if query.range != nil {
                query = query.withoutDates
                result.evidence.dates?.widened = true
            } else if trials.newestWhenUnmatched, asked.range != nil {
                query = asked
                query.terms = []
                result.leftOut = false
                result.evidence.dates?.widened = false
                result.evidence.dates?.unmatched = true
            } else {
                break
            }
        }
        // The day may be the next one, so every date was searched. The day of that name must not be lost among them.
        if let day = asked.inNamedRange, !result.passages.isEmpty {
            var named = Result(evidence: result.evidence, evidenceLine: "")
            named.remembered = result.remembered
            try await appendMatches(
                day, scope: scope, excluding: conversationID, time: time, now: now, calendar: calendar, to: &named,
                items: &items)
            if let vector = await vector, let space = embedder?.space {
                let found = try await near(
                    vector, query: day, scope: scope, space: space, remembered: result.remembered)
                // As near as Ask asks of any date: what else was said that day must not take the places of the answer.
                let close = found.filter { $0.score >= closestOfAll - SemanticSearch.askMargin }
                if !close.isEmpty { fuse(close, query: day, time: time, now: now, into: &named) }
            }
            share(with: named, in: &result)
            items = Set(result.sources.compactMap { Item(source: $0) })
        }
        // Nothing was in the asked time either, so nothing is shown from it.
        if result.passages.isEmpty, result.evidence.dates?.unmatched == true {
            result.evidence.dates?.unmatched = false
            result.evidence.dates?.widened = true
        }
        if let dates = result.evidence.dates, dates.widened, !result.passages.isEmpty {
            result.datesNote = AskPrompt.otherDatesText(dates.label(calendar: calendar, locale: locale))
        }
        if let dates = result.evidence.dates, dates.weak {
            result.datesNote = AskPrompt.weakDatesText(dates.label(calendar: calendar, locale: locale))
        }
        if result.evidence.dates?.newestOnly == true { result.datesNote = AskPrompt.newestOnlyText }
        if let dates = result.evidence.dates, dates.unmatched {
            result.datesNote = AskPrompt.unmatchedText(dates.label(calendar: calendar, locale: locale))
        }
        result.evidence.passages = result.passages.count
        result.evidence.items = items.count
        result.evidenceLine = AskPassages.evidenceLine(
            kinds: ordered, passages: result.evidence.passages, items: result.evidence.items,
            dates: result.evidence.dates, calendar: calendar, locale: locale)
        return result
    }

    /// The passages that hold the words of the question.
    private func appendMatches(
        _ query: AskQuery, scope: AskScope, excluding conversationID: String?, time: AskTimeFormat, now: Date,
        calendar: Calendar, to result: inout Result, items: inout Set<Item>
    ) async throws {
        let indexed = try await appendIndexed(query, scope: scope, time: time, now: now, to: &result)
        items.formUnion(indexed)
        guard query.snapshot == nil else { return }
        var hits = try await search(query, scope: scope, excluding: conversationID, calendar: calendar)
            .filter { !indexed.contains(Item(kind: $0.kind, id: $0.id)) }
        if query.range != nil {
            for kind: SearchScope in [.note, .meeting] {
                let covered = try await store.completeRetrievalSources(
                    kind: kind, ids: hits.filter { $0.kind == kind }.map(\.id))
                hits.removeAll { $0.kind == kind && covered.contains($0.id) }
            }
        }
        try await append(hits, terms: query.terms, time: time, now: now, to: &result, items: &items)
    }

    /// The passages nearest in meaning, closest first.
    private func near(
        _ vector: [Float], query: AskQuery, scope: AskScope, space: EmbeddingSpace, remembered: MemoryMessages
    ) async throws -> [SemanticHit] {
        let request =
            indexedQuery(query, scope: scope) ?? RetrievalLexicalQuery(query: query, notes: .none, meetings: false)
        return try await store.semanticPassages(
            near: vector, query: request, dictations: scope.kinds.contains(.dictations), space: space,
            limit: Self.searchLimit
        ).filter { !remembered.isRequest($0.id) }
    }

    private func search(
        _ query: AskQuery, scope: AskScope, excluding conversationID: String?, calendar: Calendar
    ) async throws -> [SearchHit] {
        let search = SearchQuery.askEvidence(query)
        var kinds: Set<SearchScope> = []
        if scope.kinds.contains(.dictations), !query.dateOnly { kinds.insert(.dictation) }
        if scope.kinds.contains(.notes) { kinds.insert(.note) }
        if scope.kinds.contains(.meetings) { kinds.insert(.meeting) }
        var hits: [SearchHit] = []
        if !kinds.isEmpty {
            hits = try await libraryHits(search, kinds: kinds, range: query.range, calendar: calendar)
        }
        if scope.shipped.contains(.notes), !kinds.contains(.note), !scope.items.isEmpty {
            let folders = Dictionary(uniqueKeysWithValues: try await store.folders().map { ($0.id, $0) })
            var seen: Set<String> = []
            for folder in scope.items {
                guard let path = Self.folderPath(folder.id, folders: folders) else { continue }
                let scoped = try await libraryHits(
                    search.scoped(path: path), kinds: [.note], range: query.range,
                    calendar: calendar)
                hits += scoped.filter { seen.insert($0.id).inserted }
            }
        }
        if scope.kinds.contains(.chats) {
            hits += try await store.searchAskOwnWords(
                search, excluding: conversationID, range: query.range, limit: Self.searchLimit)
        }
        try Task.checkCancellation()
        return Array(
            hits.sorted {
                if $0.rank != $1.rank { return ($0.rank ?? 0) < ($1.rank ?? 0) }
                if $0.createdAt != $1.createdAt { return $0.createdAt > $1.createdAt }
                return ($0.kind.rawValue, $0.id, $0.versionID ?? "") < ($1.kind.rawValue, $1.id, $1.versionID ?? "")
            }.prefix(Self.searchLimit))
    }

    private func libraryHits(
        _ query: SearchQuery, kinds: Set<SearchScope>, range: DateInterval?, calendar: Calendar
    ) async throws -> [SearchHit] {
        let results = try await store.searchLibrary(
            query, kinds: kinds, range: range, calendar: calendar,
            limit: Self.searchLimit)
        if results.isCancelled { throw CancellationError() }
        return results.groups.flatMap(\.hits)
    }

    private struct Item: Hashable {
        let kind: SearchScope
        let id: String

        init(kind: SearchScope, id: String) {
            self.kind = kind
            self.id = id
        }

        init?(source: AskSourceRecord) {
            guard let kind = SearchScope(rawValue: source.kind) else { return nil }
            self.init(kind: kind, id: source.itemID)
        }
    }

    /// Orders the word search's passages and the ones close in meaning as one list, best first, within the same
    /// limits: two per item, and the tokens word search may use.
    private func fuse(
        _ close: [SemanticHit], query: AskQuery, time: AskTimeFormat, now: Date, into result: inout Result
    ) {
        struct Entry {
            var passage: AskPrompt.Passage
            var source: AskSourceRecord
            var wordRank: Int?
            var meaningRank: Int?
        }
        var entries = zip(result.passages, result.sources).enumerated().map { index, pair in
            Entry(passage: pair.0, source: pair.1, wordRank: index + 1)
        }
        for (index, hit) in close.enumerated() {
            let found: (passage: AskPrompt.Passage, source: AskSourceRecord)
            if let excerpt = hit.passage {
                found = indexedEvidence(excerpt, time: time, now: now)
                result.label(found.source, excerpt.taintWithTitle)
            } else {
                found = (
                    .init(source: "Dictation · \(written(hit.date, time: time, now: now))", text: hit.text),
                    AskSourceRecord(
                        number: 0, kind: hit.kind.rawValue, itemID: hit.id, spanStart: hit.range.lowerBound,
                        spanEnd: hit.range.upperBound, excerpt: hit.text, title: "Dictation", itemDate: hit.date)
                )
            }
            if let same = entries.firstIndex(where: {
                $0.meaningRank == nil && $0.source.kind == hit.kind.rawValue && $0.source.itemID == hit.id
                    && PassageFusion.isSamePassage($0.passage.text, hit.text)
            }) {
                entries[same].meaningRank = index + 1
                // A note that word search found by its title comes without a trust label; this copy has it.
                if let excerpt = hit.passage, excerpt.taintWithTitle != .firstParty {
                    entries[same].passage = found.passage
                    entries[same].source = found.source
                }
            } else {
                entries.append(Entry(passage: found.passage, source: found.source, meaningRank: index + 1))
            }
        }
        let scored = entries.enumerated().map { index, entry in
            let text = (entry.source.title ?? "") + "\n" + entry.passage.text
            // A question about a time already chose its dates, so newer is not better there.
            let age = query.range == nil ? entry.source.itemDate.map { now.timeIntervalSince($0) } : nil
            let score = PassageFusion.score(
                wordRank: entry.wordRank, coverage: PassageFusion.coverage(of: query.terms, in: text),
                meaningRank: entry.meaningRank, age: age)
            return (score: score, index: index)
        }
        var tokens = max(result.passages.reduce(0) { $0 + Self.cost($1) }, indexedTokens)
        var count: [Item: Int] = [:]
        result.passages = []
        result.sources = []
        for (_, index) in scored.sorted(by: { ($0.score, -$0.index) > ($1.score, -$1.index) })
        where result.passages.count < passageLimit {
            var entry = entries[index]
            guard let item = Item(source: entry.source), count[item, default: 0] < 2,
                Self.cost(entry.passage) <= tokens
            else { continue }
            tokens -= Self.cost(entry.passage)
            count[item, default: 0] += 1
            entry.source.number = result.passages.count + 1
            result.passages.append(entry.passage)
            result.sources.append(entry.source)
        }
    }

    /// Puts the passages from other dates after the ones from the asked dates, within the same limits. The closest of
    /// them always has a place.
    private func add(_ others: Result, to result: inout Result) {
        result.labels.merge(others.labels) { .highest([$0, $1]) }
        guard let closest = others.passages.first else { return }
        let asked = Array(zip(result.passages, result.sources))
        var tokens = indexedTokens - Self.cost(closest)
        (result.passages, result.sources) = ([], [])
        func take(_ pair: (AskPrompt.Passage, AskSourceRecord), limit: Int) {
            guard result.passages.count < limit, Self.cost(pair.0) <= tokens else { return }
            tokens -= Self.cost(pair.0)
            var source = pair.1
            source.number = result.passages.count + 1
            result.passages.append(pair.0)
            result.sources.append(source)
        }
        for pair in asked { take(pair, limit: passageLimit - 1) }
        tokens += Self.cost(closest)
        for pair in zip(others.passages, others.sources) { take(pair, limit: passageLimit) }
    }

    /// Gives the best passages of the day that the question names every second place, up to half of them, within the same
    /// limits. They do not stand at the end, because a prompt that is too long is cut there.
    private func share(with day: Result, in result: inout Result) {
        var entries = zip(result.passages, result.sources).enumerated().map { index, pair in
            (order: Double(index), passage: pair.0, source: pair.1)
        }
        for (index, pair) in zip(day.passages, day.sources).prefix(passageLimit / 2).enumerated() {
            let order = Double(index) + 0.5
            if let same = entries.firstIndex(where: {
                Item(source: $0.source) == Item(source: pair.1)
                    && PassageFusion.isSamePassage($0.passage.text, pair.0.text)
            }) {
                entries[same].order = min(entries[same].order, order)
            } else {
                entries.append((order, pair.0, pair.1))
            }
        }
        var tokens = max(result.passages.reduce(0) { $0 + Self.cost($1) }, indexedTokens)
        result.labels.merge(day.labels) { .highest([$0, $1]) }
        (result.passages, result.sources) = ([], [])
        for var entry in entries.sorted(by: { $0.order < $1.order })
        where result.passages.count < passageLimit && Self.cost(entry.passage) <= tokens {
            tokens -= Self.cost(entry.passage)
            entry.source.number = result.passages.count + 1
            result.passages.append(entry.passage)
            result.sources.append(entry.source)
        }
    }

    /// When a passage was written or said, as the prompt names it.
    private func written(_ date: Date, time: AskTimeFormat, now: Date) -> String {
        trials.fullDates ? time.passage(date) : time.time(date, now: now)
    }

    private static func cost(_ passage: AskPrompt.Passage) -> Int {
        AskPrompt.tokens(passage.source) + AskPrompt.tokens(passage.text)
    }

    private var indexedTokens: Int { tier == .gigabytes48 ? 1_500 : 1_000 }

    private func indexedEvidence(
        _ excerpt: RetrievalPassage, time: AskTimeFormat, now: Date, number: Int = 0
    ) -> (passage: AskPrompt.Passage, source: AskSourceRecord) {
        let label = excerpt.kind == .meeting ? "Meeting" : (excerpt.title ?? "Note")
        let source = excerpt.askSource(number: number)
        let dateLabel =
            source.earlierVersionDate.map { "Earlier version, \(time.long($0))" }
            ?? written(excerpt.observedAt, time: time, now: now)
        return (
            .init(source: "\(label) · \(dateLabel)\(Self.suffix(excerpt.taintWithTitle))", text: excerpt.text), source
        )
    }

    static func suffix(_ taint: TaintLabel) -> String {
        taint == .firstParty ? "" : " · \(taint.rawValue) evidence"
    }

    private func indexedQuery(_ query: AskQuery, scope: AskScope) -> RetrievalLexicalQuery? {
        let notes: RetrievalLexicalQuery.Notes
        if scope.kinds.contains(.notes) {
            notes = .all
        } else if scope.shipped.contains(.notes) && !scope.items.isEmpty {
            notes = .folders(Set(scope.items.map(\.id)))
        } else {
            notes = .none
        }
        let meetings = scope.kinds.contains(.meetings)
        guard notes != .none || meetings else { return nil }
        let history: RetrievalLexicalQuery.History =
            if case .at(let date) = query.snapshot { .asOf(date) } else {
                query.includesEarlierVersions ? .includeEarlier : .current
            }
        return RetrievalLexicalQuery(
            query: query, notes: notes, meetings: meetings, history: history,
            statistics: trials.scopedStatistics ? .scope : .library)
    }

    private func appendIndexed(
        _ query: AskQuery, scope: AskScope, time: AskTimeFormat, now: Date, to result: inout Result
    ) async throws -> Set<Item> {
        guard let request = indexedQuery(query, scope: scope), result.passages.count < passageLimit else { return [] }
        var cursor: RetrievalLexicalCursor?
        var count: [Item: Int] = [:]
        var tokens = indexedTokens
        for _ in 0..<2 {
            let page = try await store.retrievalLexicalPage(request, after: cursor, limit: Self.searchLimit)
            for passage in page.passages {
                guard result.passages.count < passageLimit else {
                    result.leftOut = true
                    break
                }
                let item = Item(kind: passage.kind, id: passage.sourceID)
                guard count[item, default: 0] < 2 else { continue }
                let matches = AskPassages.matches(in: passage.text, terms: query.terms)
                let windows = AskPassages.windows(text: passage.text, matches: matches.isEmpty ? [0..<0] : matches)
                guard let window = windows.first, let excerpt = passage.excerpt(in: window.range) else { continue }
                result.label(excerpt.askSource(number: 0), excerpt.taintWithTitle)
                let (prompt, source) = indexedEvidence(
                    excerpt, time: time, now: now, number: result.passages.count + 1)
                let cost = Self.cost(prompt)
                guard cost <= tokens else {
                    result.leftOut = true
                    continue
                }
                tokens -= cost
                count[item, default: 0] += 1
                result.passages.append(prompt)
                result.sources.append(source)
            }
            guard result.passages.count < passageLimit, let next = page.next else { break }
            cursor = next
        }
        return Set(count.keys)
    }

    private func append(
        _ hits: [SearchHit], terms: [AskQuery.Term], time: AskTimeFormat, now: Date,
        to result: inout Result, items: inout Set<Item>
    ) async throws {
        guard !hits.isEmpty else { return }
        let dictationIDs = hits.filter { $0.kind == .dictation }.map(\.id)
        let dictations = dictationIDs.isEmpty ? [:] : try await store.dictationTexts(ids: dictationIDs)
        for hit in hits {
            guard result.passages.count < passageLimit else {
                result.leftOut = true
                break
            }
            try Task.checkCancellation()
            guard !result.remembered.isRequest(hit.versionID ?? hit.id) else { continue }
            let text: String?
            let label: String
            var meetingGeneration: Int?
            var title = hit.title
            // Dictations and the owner's chat messages are the owner's words.
            var taint: (Range<Int>) -> TaintLabel = { _ in .firstParty }
            switch hit.kind {
            case .dictation:
                text = dictations[hit.id]
                label = "Dictation"
                title = label
            case .chat:
                guard let versionID = hit.versionID else { continue }
                text = try await store.askOwnMessage(conversationID: hit.id, versionID: versionID)
                label = "You in Ask"
            case .note:
                guard let note = try await store.askNoteText(id: hit.id) else { continue }
                text = note.body
                taint = note.taint
                label = hit.title
            case .meeting:
                guard let snapshot = try await store.askMeetingTranscript(id: hit.id) else { continue }
                text = Self.meetingText(snapshot)
                meetingGeneration = snapshot.redactionGeneration
                taint = { _ in snapshot.taint }
                label = "Meeting"
                title =
                    snapshot.title.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
                    ?? label
            }
            guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            let matches = AskPassages.matches(in: text, terms: terms)
            // A date-only result or a hit on the title has no in-body match, so show the opening words.
            let titleHit = hit.kind != .dictation && !AskPassages.matches(in: title, terms: terms).isEmpty
            guard terms.isEmpty || titleHit || !matches.isEmpty else { continue }
            let windows = AskPassages.windows(text: text, matches: matches.isEmpty ? [0..<0] : matches)
            for window in windows.prefix(passageLimit - result.passages.count) where !window.text.isEmpty {
                items.insert(Item(kind: hit.kind, id: hit.id))
                result.passages.append(
                    .init(
                        source:
                            "\(label) · \(written(hit.createdAt, time: time, now: now))\(Self.suffix(taint(window.range)))",
                        text: window.text))
                result.sources.append(
                    AskSourceRecord(
                        number: result.passages.count, kind: hit.kind.rawValue, itemID: hit.id,
                        spanStart: window.range.lowerBound, spanEnd: window.range.upperBound, excerpt: window.text,
                        title: title, itemDate: hit.createdAt,
                        meetingGeneration: meetingGeneration))
                result.label(result.sources[result.sources.count - 1], taint(window.range))
            }
        }
    }

    /// A meeting's transcript as its page shows it, one speaker turn per line, so a hit on the transcript grounds
    /// a passage (add-ask D26). A meeting with no transcript yet falls back to its title.
    static func meetingText(_ record: AskMeetingTranscript) -> String? {
        let me = record.inPerson ? MeetingViewState.inTheRoomLabel : MeetingViewState.meLabel
        // Once the call audio has speakers, its renamed label could stand for just one of them, and the page reads
        // "Others" for the call's unnamed lines. Slice 3 labels each speaker's turns.
        let separated = record.segments.contains { $0.track == .others && $0.speakerID != nil }
        let others =
            separated
            ? MeetingViewState.othersLabelDefault
            : record.speakerOthers.flatMap { $0.isEmpty ? nil : $0 } ?? MeetingViewState.othersLabelDefault
        var turns: [(track: MeetingTrack, text: String)] = []
        for segment in record.segments {
            let words = segment.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !words.isEmpty else { continue }
            if let last = turns.last, last.track == segment.track {
                turns[turns.count - 1].text += " " + words
            } else {
                turns.append((segment.track, words))
            }
        }
        guard !turns.isEmpty else { return record.title }
        return turns.map { "\($0.track == .me ? me : others): \($0.text)" }.joined(separator: "\n")
    }

    private static func folderPath(_ id: String, folders: [String: FolderRow]) -> String? {
        var current: String? = id
        var names: [String] = []
        var seen: Set<String> = []
        while let key = current {
            guard seen.insert(key).inserted, let folder = folders[key] else { return nil }
            names.append(folder.name)
            current = folder.parentID
        }
        return names.reversed().joined(separator: "/")
    }

    private static func attachmentChunks(
        _ attachments: [AskPrompt.AttachmentChunk], terms: [AskQuery.Term], budget: Int
    ) -> [AskPrompt.AttachmentChunk] {
        guard budget > 0 else { return [] }
        let chunks = attachments.flatMap { attachment in
            AskPassages.rankChunks(text: attachment.text, terms: terms, budgetCharacters: budget).map { chunk in
                (
                    chunk,
                    AskPrompt.AttachmentChunk(
                        name: attachment.name, ownWriting: attachment.ownWriting, text: chunk.text)
                )
            }
        }
        let ranked = chunks.enumerated().sorted { ($0.element.0.score, -$0.offset) > ($1.element.0.score, -$1.offset) }
        var remaining = budget
        var picked: [(Int, AskPrompt.AttachmentChunk)] = []
        for (index, (chunk, input)) in ranked where chunk.range.count <= remaining {
            picked.append((index, input))
            remaining -= chunk.range.count
        }
        return picked.sorted { $0.0 < $1.0 }.map(\.1)
    }
}

extension TaintLabel {
    /// Third-party over mixed over first-party; first-party for none.
    nonisolated static func highest(_ labels: some Sequence<TaintLabel>) -> TaintLabel {
        var highest = TaintLabel.firstParty
        for label in labels {
            if label == .thirdParty { return .thirdParty }
            if label == .mixed { highest = .mixed }
        }
        return highest
    }
}
