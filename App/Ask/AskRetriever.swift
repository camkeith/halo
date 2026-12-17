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
    }

    let store: LocalStore
    var tier: HardwareTier = .essentials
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
            if !result.passages.isEmpty { grounded.append(question) }
        }
        return grounded
    }

    func retrieve(
        _ question: String, scope: AskScope, excluding conversationID: String? = nil,
        attachments: [AskPrompt.AttachmentChunk] = [], attachmentBudget: Int = 0,
        now: Date, calendar: Calendar, locale: Locale = .autoupdatingCurrent
    ) async throws -> Result {
        let query = AskQueryTerms.parse(question, now: now, calendar: calendar)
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

        let time = AskTimeFormat(locale: locale, calendar: calendar)
        var items: Set<Item> = []
        if query.dateOnly, let range = query.range, kinds.contains(.dictations) {
            var cursor: DictationSummary?
            while result.passages.count < passageLimit {
                try Task.checkCancellation()
                let page = try await store.dictationSummaries(before: cursor, limit: Self.searchLimit, range: range)
                let hits = page.map {
                    SearchHit(id: $0.id, kind: .dictation, title: "Dictation", createdAt: $0.createdAt, excerpt: nil)
                }
                try await append(hits, terms: [], time: time, now: now, to: &result, items: &items)
                guard page.count == Self.searchLimit else { break }
                cursor = page.last
            }
        }
        let indexed = try await appendIndexed(query, scope: scope, time: time, now: now, to: &result)
        items.formUnion(indexed)
        if query.snapshot == nil {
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
        result.evidence.passages = result.passages.count
        result.evidence.items = items.count
        result.evidenceLine = AskPassages.evidenceLine(
            kinds: ordered, passages: result.evidence.passages, items: result.evidence.items)
        return result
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
    }

    private func appendIndexed(
        _ query: AskQuery, scope: AskScope, time: AskTimeFormat, now: Date, to result: inout Result
    ) async throws -> Set<Item> {
        let notes: RetrievalLexicalQuery.Notes
        if scope.kinds.contains(.notes) {
            notes = .all
        } else if scope.shipped.contains(.notes) && !scope.items.isEmpty {
            notes = .folders(Set(scope.items.map(\.id)))
        } else {
            notes = .none
        }
        let meetings = scope.kinds.contains(.meetings)
        guard notes != .none || meetings, result.passages.count < passageLimit else { return [] }
        let history: RetrievalLexicalQuery.History =
            if case .at(let date) = query.snapshot { .asOf(date) } else {
                query.includesEarlierVersions ? .includeEarlier : .current
            }
        let request = RetrievalLexicalQuery(query: query, notes: notes, meetings: meetings, history: history)
        var cursor: RetrievalLexicalCursor?
        var count: [Item: Int] = [:]
        var tokens = tier == .gigabytes48 ? 1_500 : 1_000
        for _ in 0..<2 {
            let page = try await store.retrievalLexicalPage(request, after: cursor, limit: Self.searchLimit)
            for passage in page.passages where result.passages.count < passageLimit {
                let item = Item(kind: passage.kind, id: passage.sourceID)
                guard count[item, default: 0] < 2 else { continue }
                let matches = AskPassages.matches(in: passage.text, terms: query.terms)
                let windows = AskPassages.windows(text: passage.text, matches: matches.isEmpty ? [0..<0] : matches)
                guard let window = windows.first, let excerpt = passage.excerpt(in: window.range) else { continue }
                let label = excerpt.kind == .meeting ? "Meeting" : (excerpt.title ?? "Note")
                let provenance =
                    excerpt.taint == .firstParty ? "" : " · \(excerpt.taint.rawValue) evidence"
                let source = excerpt.askSource(number: result.passages.count + 1)
                let dateLabel =
                    source.earlierVersionDate.map { "Earlier version, \(time.long($0))" }
                    ?? time.time(excerpt.observedAt, now: now)
                let prompt = AskPrompt.Passage(
                    source: "\(label) · \(dateLabel)\(provenance)", text: excerpt.text)
                let cost = AskPrompt.tokens(prompt.source) + AskPrompt.tokens(prompt.text)
                guard cost <= tokens else { continue }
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
        guard !hits.isEmpty, result.passages.count < passageLimit else { return }
        let dictationIDs = hits.filter { $0.kind == .dictation }.map(\.id)
        let dictations = dictationIDs.isEmpty ? [:] : try await store.dictationTexts(ids: dictationIDs)
        for hit in hits where result.passages.count < passageLimit {
            try Task.checkCancellation()
            let text: String?
            let label: String
            var meetingGeneration: Int?
            var title = hit.title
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
                text = try await store.noteBody(id: hit.id)
                label = hit.title
            case .meeting:
                guard let snapshot = try await store.askMeetingTranscript(id: hit.id) else { continue }
                text = Self.meetingText(snapshot)
                meetingGeneration = snapshot.redactionGeneration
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
                    .init(source: "\(label) · \(time.time(hit.createdAt, now: now))", text: window.text))
                result.sources.append(
                    AskSourceRecord(
                        number: result.passages.count, kind: hit.kind.rawValue, itemID: hit.id,
                        spanStart: window.range.lowerBound, spanEnd: window.range.upperBound, excerpt: window.text,
                        title: title, itemDate: hit.createdAt,
                        meetingGeneration: meetingGeneration))
            }
        }
    }

    /// A meeting's transcript as its page shows it, one speaker turn per line, so a hit on the transcript grounds
    /// a passage (add-ask D26). A meeting with no transcript yet falls back to its title.
    private static func meetingText(_ record: AskMeetingTranscript) -> String? {
        let me = record.inPerson ? MeetingViewState.inTheRoomLabel : MeetingViewState.meLabel
        let others = record.speakerOthers.flatMap { $0.isEmpty ? nil : $0 } ?? MeetingViewState.othersLabelDefault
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
