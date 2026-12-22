import Foundation
import HaloCore

/// What cleanup made of the snapped text (add-personalization D14, D21): the cleaned text, the rule route's output
/// of the same input (the fallback a swallowed snippet trigger expands instead), and whether the model route ran.
public struct CleanStep: Sendable, Equatable {
    public var text: String
    public var ruleText: String
    public var modelRan: Bool

    public init(text: String, ruleText: String, modelRan: Bool) {
        self.text = text
        self.ruleText = ruleText
        self.modelRan = modelRan
    }

    /// No cleanup: the text is its own rule output.
    public static func identity(_ text: String) -> CleanStep {
        CleanStep(text: text, ruleText: text, modelRan: false)
    }
}

/// One replacement as history stores it (D10): which occurrence (from 0) of `replacement` in the final text it is.
public struct LoggedReplacement: Sendable, Equatable {
    public var original: String
    public var replacement: String
    public var kind: Replacement.Kind
    public var source: Replacement.Source
    public var note: Replacement.Note?
    public var occurrence: Int

    public init(
        original: String, replacement: String, kind: Replacement.Kind, source: Replacement.Source,
        note: Replacement.Note? = nil, occurrence: Int
    ) {
        self.original = original
        self.replacement = replacement
        self.kind = kind
        self.source = source
        self.note = note
        self.occurrence = occurrence
    }
}

/// A dictation after personalization (D1, D10, D23).
public struct PersonalizedText: Sendable, Equatable {
    /// The text Halo inserts.
    public var text: String
    /// The snapped text before cleanup, with its snippets expanded: history's raw text (D23).
    public var rawText: String
    /// Every change still in `text`, in text order.
    public var replacements: [LoggedReplacement]
    /// Cleanup swallowed a trigger, so the rule output was expanded instead.
    public var snippetFallback: Bool
    /// The parts of `text` a snippet took from the clipboard, in UTF-16 units: nobody said them (add-agent-memory D4).
    public var clipboard: [Range<Int>]

    public init(
        text: String, rawText: String, replacements: [LoggedReplacement], snippetFallback: Bool = false,
        clipboard: [Range<Int>] = []
    ) {
        self.text = text
        self.rawText = rawText
        self.replacements = replacements
        self.snippetFallback = snippetFallback
        self.clipboard = clipboard
    }

    /// Where the parts of `text` came from, for Halo's own field.
    func origins(dictationID: String) -> [AskInputSpan] {
        clipboard.reduce([AskInputSpan(0..<text.utf16.count, .dictated, dictationID: dictationID)]) { spans, range in
            spans.replacing(range, count: range.count, with: [AskInputSpan(0..<range.count, .outside)])
        }
    }

    public var ctcHits: Int { replacements.count { $0.kind == .ctc } }
    public var snapHits: Int { replacements.count { [.exact, .alias, .fuzzy].contains($0.kind) } }
    public var snippets: Int { replacements.count { $0.kind == .snippet } }
}

/// The app side of one dictation's personalization, in D1's order: revert tombstoned CTC replacements, snap 1, find
/// snippet triggers, clean (skipped when the whole dictation is one trigger), expand on the final text (on the rule
/// output when cleanup swallowed a trigger), then log each replacement still in the final text.
public enum DictationPersonalization {
    /// - Parameters:
    ///   - variables: the date, locale and time zone for `{date}` and `{time}`; its clipboard is not used.
    ///   - clipboard: read once, and only when an expansion that will be inserted uses `{clipboard}`.
    ///   - clean: cleanup of the snapped text (`DictationCleanup`, D21); `CleanStep.identity` when cleanup is off.
    @MainActor public static func run(
        transcript: Transcript, glossary: Glossary, commonWords: CommonWords, snippets: SnippetSet,
        variables: SnippetVariables, clipboard: () -> String? = { nil },
        clean: @MainActor (String) async -> CleanStep = { CleanStep.identity($0) }
    ) async -> PersonalizedText {
        var text = transcript.text.trimmingCharacters(in: .whitespacesAndNewlines)

        // CTC replacements the user undid before are reverted and not logged (D10).
        var ctc: [Replacement] = []
        for boost in transcript.boostReplacements ?? [] {
            if glossary.isTombstoned(spanFold: TermFold.key(boost.original), termFold: TermFold.key(boost.replacement))
            {
                if let range = wordRange(of: boost.replacement, in: text) {
                    text.replaceSubrange(range, with: boost.original)
                }
            } else {
                ctc.append(
                    Replacement(
                        original: boost.original, replacement: boost.replacement, kind: .ctc,
                        source: source(of: boost.replacement, in: glossary)))
            }
        }

        // Snap 1. An exact snap of a CTC result restores its canonical spelling and stays one `ctc` change.
        let snap = SnapPass.apply(text, glossary: glossary, commonWords: commonWords)
        let snapAnchors = anchors(of: snap.replacements, in: text)
        var anchored: [(replacement: Replacement, anchor: Int?)] = ctc.map { ($0, nil) }
        for (replacement, anchor) in zip(snap.replacements, snapAnchors) {
            if replacement.kind == .exact,
                let index = anchored.firstIndex(where: {
                    $0.replacement.kind == .ctc && $0.anchor == nil
                        && $0.replacement.replacement == replacement.original
                })
            {
                let merged = anchored[index].replacement
                anchored[index] = (
                    Replacement(
                        original: merged.original, replacement: replacement.replacement, kind: .ctc,
                        source: merged.source),
                    anchor
                )
            } else {
                anchored.append((replacement, anchor))
            }
        }
        let snapped = snap.text

        // Triggers are found before cleanup, which may rewrite them (D14).
        let matches = SnippetExpander.detect(snapped, snippets: snippets)
        let filled = SnippetVariables(
            date: variables.date,
            clipboard: SnippetExpander.usesClipboard(matches, snippets: snippets) ? clipboard() : nil,
            locale: variables.locale, timeZone: variables.timeZone)
        let raw =
            matches.isEmpty ? (snapped, [], []) : SnippetExpander.expand(snapped, snippets: snippets, variables: filled)

        var final = raw
        var cleaned = snapped
        var fallback = false
        if matches.count != 1 || !matches[0].coversText {
            let step = await clean(snapped)
            cleaned = step.text
            if !matches.isEmpty {
                final = SnippetExpander.expand(step.text, snippets: snippets, variables: filled)
                if final.1.count < matches.count {
                    cleaned = step.ruleText
                    final = SnippetExpander.expand(step.ruleText, snippets: snippets, variables: filled)
                    fallback = true
                }
            } else {
                final = (step.text, [], [])
            }
        }

        // Positions are resolved once, on the final text (D10). A CTC or snap change's match in the snapped text is
        // carried through cleanup while cleanup kept the number of matches of its text, then through the expansion;
        // a change that lost its anchor takes the first free match, and one with none left was removed.
        var log = Occurrences(text: final.0)
        var unanchored: [Replacement] = []
        for (replacement, anchor) in anchored {
            let target = replacement.replacement
            let carried =
                cleaned == snapped || count(target, in: cleaned) == count(target, in: snapped) ? anchor : nil
            if let moved = carried.flatMap({ map($0, of: target, from: cleaned, through: final.1) }) {
                log.place(replacement, anchor: moved)
            } else {
                unanchored.append(replacement)
            }
        }
        for (replacement, anchor) in zip(final.1, anchors(of: final.1, in: cleaned)) {
            log.place(replacement, anchor: anchor)
        }
        for replacement in unanchored { log.place(replacement, anchor: nil) }
        return PersonalizedText(
            text: final.0, rawText: raw.0, replacements: log.sorted(), snippetFallback: fallback,
            clipboard: final.2)
    }

    /// Where each change of a pass ended up: which literal match of its text in the pass's output it is, rebuilt from
    /// the unchanged text between the changes (`log` is in text order, and each `original` is found in `before` in
    /// turn).
    static func anchors(of log: [Replacement], in before: String) -> [Int?] {
        var cursor = before.startIndex
        var prefix = ""
        return log.map { replacement in
            guard let range = before.range(of: replacement.original, range: cursor..<before.endIndex) else {
                return nil
            }
            prefix += before[cursor..<range.lowerBound]
            let anchor = count(replacement.replacement, in: prefix)
            prefix += replacement.replacement
            cursor = range.upperBound
            return anchor
        }
    }

    /// The match of `target` in a pass's output that its `occurrence`-th match in `before` became, or nil when the
    /// pass replaced it.
    static func map(_ occurrence: Int, of target: String, from before: String, through log: [Replacement]) -> Int? {
        let ranges = matchRanges(of: target, in: before)
        guard occurrence < ranges.count else { return nil }
        let match = ranges[occurrence]
        var cursor = before.startIndex
        var prefix = ""
        for change in log {
            guard let range = before.range(of: change.original, range: cursor..<before.endIndex),
                range.lowerBound < match.upperBound
            else { break }
            guard range.upperBound <= match.lowerBound else { return nil }
            prefix += before[cursor..<range.lowerBound]
            prefix += change.replacement
            cursor = range.upperBound
        }
        prefix += before[cursor..<match.lowerBound]
        return count(target, in: prefix)
    }

    /// The number of non-overlapping literal matches, as the store counts them.
    static func count(_ target: String, in text: String) -> Int {
        matchRanges(of: target, in: text).count
    }

    static func matchRanges(of target: String, in text: String) -> [Range<String.Index>] {
        guard !target.isEmpty else { return [] }
        var ranges: [Range<String.Index>] = []
        var start = text.startIndex
        while let range = text.range(of: target, range: start..<text.endIndex) {
            ranges.append(range)
            start = range.upperBound
        }
        return ranges
    }

    /// The first literal match of `word` not touching a letter or digit on either side.
    private static func wordRange(of word: String, in text: String) -> Range<String.Index>? {
        matchRanges(of: word, in: text).first { range in
            let before = range.lowerBound > text.startIndex ? text[text.index(before: range.lowerBound)] : " "
            let after = range.upperBound < text.endIndex ? text[range.upperBound] : " "
            return !(before.isLetter || before.isNumber) && !(after.isLetter || after.isNumber)
        }
    }

    private static func source(of term: String, in glossary: Glossary) -> Replacement.Source {
        let key = TermFold.key(term)
        return glossary.entries.first { $0.key == key }?.source == .screen ? .screen : .dictionary
    }

    /// Hands out each match of a replacement's text in the final text at most once.
    private struct Occurrences {
        let text: String
        private var matches: [String: [Range<String.Index>]] = [:]
        private var used: [String: Set<Int>] = [:]
        private var placed: [(LoggedReplacement, String.Index)] = []

        init(text: String) { self.text = text }

        /// The anchored match when it is free, else the first free one; a replacement with no free match is gone.
        mutating func place(_ replacement: Replacement, anchor: Int?) {
            let target = replacement.replacement
            if matches[target] == nil { matches[target] = DictationPersonalization.matchRanges(of: target, in: text) }
            let ranges = matches[target] ?? []
            let taken = used[target, default: []]
            guard
                let occurrence = anchor.flatMap({ $0 < ranges.count && !taken.contains($0) ? $0 : nil })
                    ?? ranges.indices.first(where: { !taken.contains($0) })
            else { return }
            used[target, default: []].insert(occurrence)
            placed.append(
                (
                    LoggedReplacement(
                        original: replacement.original, replacement: target, kind: replacement.kind,
                        source: replacement.source, note: replacement.note, occurrence: occurrence),
                    ranges[occurrence].lowerBound
                ))
        }

        func sorted() -> [LoggedReplacement] {
            placed.enumerated().sorted { lhs, rhs in
                lhs.element.1 != rhs.element.1 ? lhs.element.1 < rhs.element.1 : lhs.offset < rhs.offset
            }.map(\.element.0)
        }
    }
}

/// The app's glossary as last published from the store, with the common-word answers for its own term words, so no
/// dictation pays for them (add-personalization D3, D5).
public struct AppGlossary: Sendable {
    public var glossary: Glossary
    public var termWords: CommonWords

    public init(glossary: Glossary, termWords: CommonWords) {
        self.glossary = glossary
        self.termWords = termWords
    }

    public static let empty = AppGlossary(glossary: .empty, termWords: CommonWords())
}

/// The personalization numbers of one dictation's done line (D18): counts and flags only.
public struct PersonalizationCounts: Sendable, Equatable {
    /// Terms sent in the boost vocabulary.
    public var boosted = 0
    public var ctcHits = 0
    public var snapHits = 0
    public var snippets = 0
    public var snippetFallback = false
    /// The context read was made.
    public var contextRead = false
    /// The context read included the field region for learning.
    public var learnRead = false

    public init() {}

    /// The fields appended to the `dictation done` line.
    public var doneFields: String {
        PersonalizationLogLine.doneFields(
            boosted: boosted, ctcHits: ctcHits, snapHits: snapHits, snippets: snippets,
            snippetFallback: snippetFallback, contextRead: contextRead, learnRead: learnRead)
    }
}

/// The last verified insertion, kept in memory for learning from the same field at the next dictation (D12): never
/// written to disk or logged.
struct InsertionRecord {
    /// The dictation that inserted the text, which anything learned from it came from.
    var dictationID: UUID
    var pid: pid_t
    var token: ElementToken
    var text: LearnRecord
    /// The insertion clock's time when it was kept.
    var time: Duration
    /// The style it was written in, nil when it can teach no habit (add-writing-styles-and-languages D8).
    var style: InsertedStyle?
}
