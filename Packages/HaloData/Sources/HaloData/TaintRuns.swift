import Foundation
import GRDB

/// Provenance of a span of note text. An empty run list means the whole body is first-party.
public enum TaintLabel: String, Sendable, Equatable {
    case firstParty = "first-party"
    case mixed
    case thirdParty = "third-party"
}

/// A half-open span in UTF-16 code units of `String.utf16`. Stored lists omit `first-party`.
public struct TaintRun: Sendable, Equatable {
    public var start: Int
    public var end: Int
    public var label: TaintLabel

    public init(start: Int, end: Int, label: TaintLabel) {
        self.start = start
        self.end = end
        self.label = label
    }
}

/// UTF-16 taint runs stored on a note version. First-party units are left out, so `[]` covers the whole body.
enum TaintRuns {
    static func load(_ db: Database, versionID: String?) throws -> [TaintRun] {
        guard let versionID else { return [] }
        guard
            let json = try String.fetchOne(
                db.cachedStatement(sql: "SELECT taint_runs FROM note_version WHERE id = ?"), arguments: [versionID])
        else { throw StoreError.invalidJournal }
        return try decode(json)
    }

    /// `claimed == nil` keeps each unchanged unit's label and labels inserted or replaced units by author.
    /// An empty claimed list is not that default: it claims every unit is first-party. `added` is Ask's own way to label
    /// an edit, without a claimed list: its label goes on the inserted units. With a range the edit replaced one passage,
    /// so no diff has to guess: the text around the range keeps its labels, and the range takes the label, or the higher
    /// one of the passage it replaced.
    static func stored(
        previousBody: String,
        previousRuns: [TaintRun],
        nextBody: String,
        claimed: [TaintRun]?,
        added: NoteEdit.AgentWords? = nil,
        author: ChangeAuthor,
        preservingClippedLines: Bool = false
    ) throws -> [TaintRun] {
        let previousUnits = Array(previousBody.utf16)
        let nextUnits = Array(nextBody.utf16)
        if let claimed {
            try validate(claimed, count: nextUnits.count, allowFirstParty: true)
        }
        if let added {
            guard author == .agent, claimed == nil else { throw StoreError.invalidJournal }
            if let range = added.range {
                return try replaced(
                    previousUnits, labels: labelValues(count: previousUnits.count, runs: previousRuns), by: nextUnits,
                    at: range, label: added.label)
            }
        }
        let previousLabels = try labelValues(count: previousUnits.count, runs: previousRuns)
        let oldIndex =
            try (preservingClippedLines ? anchoredMatch(previous: previousUnits, next: nextUnits) : nil)
            ?? matchedOldIndex(previous: previousUnits, next: nextUnits)
        var nextLabels = Array(repeating: TaintLabel.firstParty, count: nextUnits.count)
        if claimed?.isEmpty != true {
            let inserted = added?.label ?? (author == .owner ? .firstParty : .thirdParty)
            for index in nextLabels.indices {
                if let old = oldIndex[index] {
                    nextLabels[index] = previousLabels[old]
                } else {
                    nextLabels[index] = inserted
                }
            }
            if let claimed {
                for run in claimed {
                    for index in run.start..<run.end {
                        nextLabels[index] = run.label
                    }
                }
            }
        }
        for index in nextLabels.indices {
            if let old = oldIndex[index] {
                if rank(nextLabels[index]) < rank(previousLabels[old]) {
                    throw StoreError.invalidJournal
                }
            } else if author == .agent, nextLabels[index] == .firstParty, added?.label != .firstParty {
                throw StoreError.invalidJournal
            }
        }
        return coalesce(nextLabels)
    }

    /// `next` is `previous` with one passage replaced by `range` of it.
    private static func replaced(
        _ previous: [UInt16], labels: [TaintLabel], by next: [UInt16], at range: Range<Int>, label: TaintLabel
    ) throws -> [TaintRun] {
        let after = next.count - range.upperBound
        guard range.upperBound <= next.count, range.lowerBound + after <= previous.count,
            previous[..<range.lowerBound].elementsEqual(next[..<range.lowerBound]),
            previous.suffix(after).elementsEqual(next[range.upperBound...])
        else { throw StoreError.invalidJournal }
        let highest = labels[range.lowerBound..<(previous.count - after)].reduce(label, maximum)
        return coalesce(
            labels[..<range.lowerBound] + Array(repeating: highest, count: range.count) + labels.suffix(after))
    }

    /// Sets one span to first-party without a text diff. The caller has already rejected an agent author.
    static func cleared(body: String, runs: [TaintRun], start: Int, end: Int) throws -> [TaintRun] {
        let count = body.utf16.count
        guard start >= 0, start < end, end <= count else { throw StoreError.invalidJournal }
        var labels = try labelValues(count: count, runs: runs)
        for index in start..<end {
            labels[index] = .firstParty
        }
        return coalesce(labels)
    }

    static func encode(_ runs: [TaintRun]) -> String {
        if runs.isEmpty { return "[]" }
        let parts = runs.map { run in
            "{\"start\":\(run.start),\"end\":\(run.end),\"label\":\"\(run.label.rawValue)\"}"
        }
        return "[\(parts.joined(separator: ","))]"
    }

    /// The labels of the owner's editor save (`LocalStore.saveNote`): the labels the editor sends, which follow each
    /// character through typing, cut and paste, raised to the previous label on every unit of a line the save left
    /// whole (a line diff, so a deleted line's first characters are never paired with a line that starts the same
    /// way). The editor can label typed text as the owner's, but a save never lowers the label of a line it did not
    /// change (Mark as My Writing does that), and it never fails for a label. Letters typed over a labelled line that
    /// leave it as it was keep the label, since the line is whole.
    ///
    /// Two passes. Lines equal in text and in the labels they carry pair first, so of two lines with the same words
    /// the one the editor sends with the owner's labels is the owner's. The second pass pairs the lines left by
    /// their words alone, and only inside one gap between two consecutive first-pass pairs, never across one: a line
    /// the owner typed on the other side of a line with text the save kept keeps its own label, also when its words
    /// equal a line the save deleted (code audit round 6, B-1). Only such a line separates: blank lines are not
    /// compared, and a line the save edited is no pair. So a line of Halo's the owner deletes and types again in its
    /// place, or with only blank or edited lines between the two places, is still raised, as the save cannot tell it
    /// from letters typed over the line in place.
    /// The cost: a move the editor sends without its labels loses the floor, which the live editor never does.
    static func editorStored(
        previousBody: String, previousRuns: [TaintRun], nextBody: String, sent: [TaintRun]
    ) throws -> [TaintRun] {
        let previousUnits = Array(previousBody.utf16)
        let nextUnits = Array(nextBody.utf16)
        try validate(sent, count: nextUnits.count, allowFirstParty: true)
        var labels = Array(repeating: TaintLabel.firstParty, count: nextUnits.count)
        for run in sent {
            for index in run.start..<run.end { labels[index] = run.label }
        }
        let previousLabels = try labelValues(count: previousUnits.count, runs: previousRuns)
        // Only lines with units: an empty line has nothing to raise, and blank lines, all equal, could otherwise make
        // a diff through them alone as long as one through a labelled line the save left whole.
        let oldLines = lineRanges(previousUnits).filter { !$0.isEmpty }
        let newLines = lineRanges(nextUnits).filter { !$0.isEmpty }
        let oldText = oldLines.map { Array(previousUnits[$0]) }
        let newText = newLines.map { Array(nextUnits[$0]) }
        // Lines the save left whole with the labels they had pair first: of two lines with the same words (Halo's
        // copy beside the owner's), the one the editor sends with the owner's labels is the owner's, and the other
        // was deleted. Only the lines left then pair by their words alone, and those are raised.
        let same = keptPairs(
            old: zip(oldText, oldLines.map { Array(previousLabels[$0]) }).map(LabelledLine.init),
            new: zip(newText, newLines.map { Array(labels[$0]) }).map(LabelledLine.init))
        // The word-only pass runs inside one gap between two consecutive first-pass pairs at a time, never across
        // one: a line the owner typed on the other side of a line with text the save kept does not take the label of
        // a line the save deleted (code audit round 6, B-1). A blank or edited line is no pair and bounds no gap.
        var kept: [(old: Int, new: Int)] = []
        var oldCursor = 0
        var newCursor = 0
        for gap in 0...same.count {
            let oldEnd = gap < same.count ? same[gap].old : oldLines.count
            let newEnd = gap < same.count ? same[gap].new : newLines.count
            let gapOld = Array(oldCursor..<oldEnd)
            let gapNew = Array(newCursor..<newEnd)
            kept += keptPairs(old: gapOld.map { oldText[$0] }, new: gapNew.map { newText[$0] }).map {
                (old: gapOld[$0.old], new: gapNew[$0.new])
            }
            oldCursor = oldEnd + 1
            newCursor = newEnd + 1
        }
        for (old, new) in kept {
            for offset in 0..<newLines[new].count {
                let index = newLines[new].lowerBound + offset
                labels[index] = maximum(labels[index], previousLabels[oldLines[old].lowerBound + offset])
            }
        }
        return coalesce(labels)
    }

    private struct LabelledLine: Equatable {
        var units: [UInt16]
        var labels: [TaintLabel]
    }

    /// The pairs of equal elements a diff of `old` to `new` keeps, in order.
    private static func keptPairs<Element: Equatable>(old: [Element], new: [Element]) -> [(old: Int, new: Int)] {
        var removed = Set<Int>()
        var inserted = Set<Int>()
        for change in new.difference(from: old) {
            switch change {
            case .remove(let offset, _, _): removed.insert(offset)
            case .insert(let offset, _, _): inserted.insert(offset)
            }
        }
        return Array(
            zip(old.indices.filter { !removed.contains($0) }, new.indices.filter { !inserted.contains($0) })
        ).map { (old: $0.0, new: $0.1) }
    }

    /// Each line's units without its line end, so a last line that only gained one is the same line. A line ends at
    /// a line feed, a carriage return (with the line feed after it, if any), U+0085, U+2028 or U+2029 (the line ends
    /// `NSString` counts).
    private static func lineRanges(_ units: [UInt16]) -> [Range<Int>] {
        var ranges: [Range<Int>] = []
        var start = 0
        var index = 0
        while index < units.count {
            switch units[index] {
            case 10, 0x85, 0x2028, 0x2029:
                ranges.append(start..<index)
                start = index + 1
            case 13:
                ranges.append(start..<index)
                if index + 1 < units.count, units[index + 1] == 10 { index += 1 }
                start = index + 1
            default:
                break
            }
            index += 1
        }
        ranges.append(start..<units.count)
        return ranges
    }

    /// One label per UTF-16 unit. An empty run list is first-party for the whole body.
    static func labels(for body: String, runs: [TaintRun]) throws -> [TaintLabel] {
        try labelValues(count: body.utf16.count, runs: runs)
    }

    /// Joins adjacent units and drops first-party spans.
    static func runs(from labels: [TaintLabel]) -> [TaintRun] {
        coalesce(labels)
    }

    static func checkStored(_ json: String, utf16Count: Int) throws {
        _ = try labelValues(count: utf16Count, runs: try decode(json))
    }

    /// A title has no label of its own. An imported note's title came with its text.
    static func title(_ db: Database, noteID: String) throws -> TaintLabel {
        let provenance = try Data.fetchAll(
            db, sql: "SELECT provenance FROM source_version WHERE note_id = ?", arguments: [noteID])
        return provenance.reduce(.firstParty) { result, stored in
            maximum(result, TaintLabel(rawValue: String(decoding: stored, as: UTF8.self)) ?? .thirdParty)
        }
    }

    static func maximum(_ left: TaintLabel, _ right: TaintLabel) -> TaintLabel {
        rank(left) < rank(right) ? right : left
    }

    static func maximum(in span: Range<Int>, count: Int, runs: [TaintRun]) throws -> TaintLabel {
        try validate(runs, count: count, allowFirstParty: false)
        return runs.reduce(.firstParty) { result, run in
            (run.start..<run.end).overlaps(span) ? maximum(result, run.label) : result
        }
    }

    private static func rank(_ label: TaintLabel) -> Int {
        switch label {
        case .firstParty: 0
        case .mixed: 1
        case .thirdParty: 2
        }
    }

    static func decode(_ json: String) throws -> [TaintRun] {
        guard let data = json.data(using: .utf8) else { throw StoreError.invalidJournal }
        let stored: [StoredRun]
        do {
            stored = try JSONDecoder().decode([StoredRun].self, from: data)
        } catch {
            throw StoreError.invalidJournal
        }
        return try stored.map { item in
            guard let label = TaintLabel(rawValue: item.label) else { throw StoreError.invalidJournal }
            return TaintRun(start: item.start, end: item.end, label: label)
        }
    }

    private struct StoredRun: Decodable {
        var start: Int
        var end: Int
        var label: String
    }

    private static func validate(_ runs: [TaintRun], count: Int, allowFirstParty: Bool) throws {
        var coveredThrough = 0
        let ordered = runs.sorted { left, right in
            if left.start != right.start { return left.start < right.start }
            return left.end < right.end
        }
        for run in ordered {
            guard run.start >= coveredThrough, run.start < run.end, run.end <= count else {
                throw StoreError.invalidJournal
            }
            if run.label == .firstParty, !allowFirstParty {
                throw StoreError.invalidJournal
            }
            coveredThrough = run.end
        }
    }

    private static func labelValues(count: Int, runs: [TaintRun]) throws -> [TaintLabel] {
        try validate(runs, count: count, allowFirstParty: false)
        var labels = Array(repeating: TaintLabel.firstParty, count: count)
        for run in runs {
            for index in run.start..<run.end {
                labels[index] = run.label
            }
        }
        return labels
    }

    private static func coalesce(_ labels: [TaintLabel]) -> [TaintRun] {
        var runs: [TaintRun] = []
        var index = 0
        while index < labels.count {
            let label = labels[index]
            var end = index + 1
            while end < labels.count, labels[end] == label {
                end += 1
            }
            if label != .firstParty {
                runs.append(TaintRun(start: index, end: end, label: label))
            }
            index = end
        }
        return runs
    }

    /// New-unit index to the previous unit it copies. Nil means the diff inserted or replaced that unit.
    static func matchedOldIndex(previous: [UInt16], next: [UInt16]) throws -> [Int?] {
        if previous == next {
            return previous.indices.map { $0 }
        }
        if previous.isEmpty {
            return Array(repeating: nil, count: next.count)
        }
        // Units both texts share at the start and the end match in place; only the middle is diffed, so a small
        // edit to a long note does not diff the whole note (add-notes-editor task 13.4).
        let shorter = min(previous.count, next.count)
        var prefix = 0
        while prefix < shorter, previous[prefix] == next[prefix] { prefix += 1 }
        var suffix = 0
        while suffix < shorter - prefix, previous[previous.count - 1 - suffix] == next[next.count - 1 - suffix] {
            suffix += 1
        }
        guard prefix > 0 || suffix > 0 else { return try middleMatch(previous: previous, next: next) }
        var result = [Int?](repeating: nil, count: next.count)
        for index in 0..<prefix { result[index] = index }
        for offset in 0..<suffix { result[next.count - 1 - offset] = previous.count - 1 - offset }
        let oldMiddle = Array(previous[prefix..<(previous.count - suffix)])
        let newMiddle = Array(next[prefix..<(next.count - suffix)])
        if !oldMiddle.isEmpty, !newMiddle.isEmpty {
            for (index, old) in try middleMatch(previous: oldMiddle, next: newMiddle).enumerated() {
                result[prefix + index] = old.map { $0 + prefix }
            }
        }
        return result
    }

    /// When the header changes and the owner types after an excerpt before one save, first match an intact line
    /// of the excerpt. Matching repeated punctuation across those two edits could otherwise move its taint.
    private static func anchoredMatch(previous: [UInt16], next: [UInt16]) throws -> [Int?]? {
        let oldLines = uniqueLines(previous)
        let newLines = uniqueLines(next)
        let anchors = oldLines.compactMap { line, source in
            newLines[line].map { (source: source, destination: $0) }
        }
        guard
            let best = anchors.max(by: {
                ($0.source.count, -$0.source.lowerBound) < ($1.source.count, -$1.source.lowerBound)
            })
        else { return nil }
        let before = try matchedOldIndex(
            previous: Array(previous[..<best.source.lowerBound]),
            next: Array(next[..<best.destination.lowerBound]))
        let after = try matchedOldIndex(
            previous: Array(previous[best.source.upperBound...]),
            next: Array(next[best.destination.upperBound...]))
        return before + best.source.map(Optional.some) + after.map { $0.map { $0 + best.source.upperBound } }
    }

    private static func uniqueLines(_ units: [UInt16]) -> [ArraySlice<UInt16>: Range<Int>] {
        var result: [ArraySlice<UInt16>: Range<Int>] = [:]
        var repeated: Set<ArraySlice<UInt16>> = []
        var start = 0
        for end in 0...units.count where end == units.count || units[end] == 10 {
            let range = start..<end
            start = end + 1
            guard range.count >= 6 else { continue }
            let line = units[range]
            if result.updateValue(range, forKey: line) != nil { repeated.insert(line) }
        }
        for line in repeated { result[line] = nil }
        return result
    }

    /// The units of `next` that `previous` already held, by Swift's collection difference.
    private static func middleMatch(previous: [UInt16], next: [UInt16]) throws -> [Int?] {
        let difference = next.difference(from: previous)
        var removed = Set<Int>()
        var inserted = Set<Int>()
        for change in difference {
            switch change {
            case .remove(let offset, _, _):
                guard removed.insert(offset).inserted, offset >= 0, offset < previous.count else {
                    throw StoreError.invalidJournal
                }
            case .insert(let offset, _, _):
                guard inserted.insert(offset).inserted, offset >= 0, offset < next.count else {
                    throw StoreError.invalidJournal
                }
            }
        }
        var oldCursor = 0
        var result = [Int?](repeating: nil, count: next.count)
        for newIndex in next.indices {
            if inserted.contains(newIndex) { continue }
            while removed.contains(oldCursor) {
                oldCursor += 1
            }
            guard oldCursor < previous.count, previous[oldCursor] == next[newIndex] else {
                throw StoreError.invalidJournal
            }
            result[newIndex] = oldCursor
            oldCursor += 1
        }
        return result
    }
}
