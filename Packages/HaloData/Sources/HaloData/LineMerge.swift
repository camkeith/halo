import Foundation

/// Line Myers diff used to undo a body field. A newline stays on the line that had one.
/// A missed after-sequence is left in place. It is not spliced into the line.
/// Lines match by UTF-8 bytes, not by Swift String's canonical equivalence. When that leaves part of the change in
/// place, lines are matched again without their line break: a last line that only gained one when text was added
/// after it is the same line, so taking out that text and keeping a line the owner wrote after it do not conflict.
enum LineMerge {
    struct Result {
        var body: String
        var runs: [TaintRun]
        var kept: Bool
    }

    /// Where a unit of the current text came from, following the saves after a change (`ChangeJournal.carried`):
    /// a unit of the change's after text, a unit an owner's save brought in with no match before it (a paste or a
    /// move the matcher did not follow; the owner cannot type a label, so a labelled one may be the change's; an
    /// Undo's set is the owner's too, so text an Undo restored counts here), or a unit another author's save brought
    /// in (another step's line).
    enum Carry: Equatable, Sendable {
        case from(Int)
        case pasted
        case other
    }

    /// Reverts the change from `beforeBody` to `afterBody` against `currentBody`.
    /// When `currentBody` is still `afterBody`, the text is `beforeBody`. `afterRuns` are the labels the change wrote:
    /// a line comes out only while it has the text and the labels the change wrote, so a line the owner typed again
    /// stays. `carried` (from `ChangeJournal.carried`) picks which copy of a moved line is the change's.
    static func revert(
        beforeBody: String, beforeRuns: [TaintRun], afterBody: String, afterRuns: [TaintRun] = [],
        currentBody: String, currentRuns: [TaintRun], carried: [Carry]? = nil
    ) throws -> Result {
        let keptRuns = try withoutStrayLineEnds(
            afterBody: afterBody, afterRuns: afterRuns, currentBody: currentBody, currentRuns: currentRuns)
        let exact = try revert(
            beforeBody: beforeBody, beforeRuns: beforeRuns, afterBody: afterBody, afterRuns: afterRuns,
            currentBody: currentBody, currentRuns: currentRuns, keptRuns: keptRuns, carried: carried, loose: false)
        guard exact.kept else { return exact }
        let loose = try revert(
            beforeBody: beforeBody, beforeRuns: beforeRuns, afterBody: afterBody, afterRuns: afterRuns,
            currentBody: currentBody, currentRuns: currentRuns, keptRuns: keptRuns, carried: carried, loose: true)
        guard loose.kept else { return loose }
        return try movedAdditions(
            beforeBody: beforeBody, beforeRuns: beforeRuns, afterBody: afterBody, afterRuns: afterRuns,
            currentBody: currentBody, currentRuns: keptRuns, carried: carried)
            ?? exact
    }

    /// The current labels with each line end that holds a label the change wrote, at the end of a line whose words
    /// are all the owner's, made the owner's. The change wrote such a line end only to end its own text; when the
    /// owner deleted Halo's line with the line end on the other side of it (a triple click, or the selection from the
    /// line above, depending on which one the change's run covers), Halo's line end is the one that stays, between the
    /// owner's lines, and the revert keeps it to keep them apart. It holds no words, so it does not stay labelled
    /// after Undo. The label is compared, not who wrote the line end: one that held the same label before the change
    /// (from a paste) is cleared too. Lines are matched without their line ends, so this changes no match.
    private static func withoutStrayLineEnds(
        afterBody: String, afterRuns: [TaintRun], currentBody: String, currentRuns: [TaintRun]
    ) throws -> [TaintRun] {
        guard !afterRuns.isEmpty, !currentRuns.isEmpty else { return currentRuns }
        let written = Set(try TaintRuns.labels(for: afterBody, runs: afterRuns).filter { $0 != .firstParty })
        var labels = try TaintRuns.labels(for: currentBody, runs: currentRuns)
        var changed = false
        for line in try lines(of: currentBody) {
            let text = key(line.text, true).utf16.count
            let end = line.utf16Start + text
            guard end < line.utf16End, written.contains(labels[end]),
                labels[line.utf16Start..<end].allSatisfy({ $0 == .firstParty })
            else { continue }
            for index in end..<line.utf16End { labels[index] = .firstParty }
            changed = true
        }
        return changed ? TaintRuns.runs(from: labels) : currentRuns
    }

    /// The units of `afterBody` the change wrote: added (no match in `beforeBody`), not first-party, not white space.
    private struct Written {
        var wrote: [Bool]

        init(beforeBody: String, afterBody: String, afterLabels: [TaintLabel]) throws {
            let afterUnits = Array(afterBody.utf16)
            let fromBefore = try TaintRuns.matchedOldIndex(previous: Array(beforeBody.utf16), next: afterUnits)
            let space = Set(" \t\n\r".utf16)
            let added = fromBefore.map { $0 == nil }
            wrote = afterUnits.indices.map { index in
                added[index] && afterLabels[index] != .firstParty && !space.contains(afterUnits[index])
            }
        }

        /// How many units of a current line's text were carried from the words the change wrote; nil when a
        /// labelled unit of it came from another author's save (another step's line with the same words): that line
        /// is not the change's.
        func ownUnits(_ line: TextLine, carried: [Carry]?, labels: [TaintLabel]) -> Int? {
            guard let carried else { return 0 }
            var count = 0
            for unit in line.utf16Start..<(line.utf16Start + key(line.text, true).utf16.count) {
                switch carried[unit] {
                case .from(let origin): if wrote[origin] { count += 1 }
                case .pasted: break
                case .other: if labels[unit] != .firstParty { return nil }
                }
            }
            return count
        }
    }

    /// A carry map has one entry per current unit, each origin a unit of the after text.
    private static func check(_ carried: [Carry]?, afterBody: String, currentBody: String) throws {
        guard let carried else { return }
        let afterCount = afterBody.utf16.count
        guard carried.count == currentBody.utf16.count,
            carried.allSatisfy({
                if case .from(let origin) = $0 { return (0..<afterCount).contains(origin) } else { return true }
            })
        else { throw StoreError.invalidJournal }
    }

    /// Whether a current unit may be one the change wrote: carried from a written unit, or brought in by an owner's
    /// save with a label the change wrote.
    private static func isChanges(
        _ carry: Carry, label: TaintLabel, written: Written, labelsWritten: Set<TaintLabel>
    ) -> Bool {
        guard label != .firstParty else { return false }
        switch carry {
        case .from(let index): return written.wrote[index]
        case .pasted: return labelsWritten.contains(label)
        case .other: return false
        }
    }

    /// A change that only added lines, whose every added line is still in the note unchanged, with the labels the
    /// change wrote, but not where it was put (the owner moved it, and the editor's cut and paste keeps labels):
    /// those lines come out wherever they are now, and every other line stays as it is. Nil when the change also
    /// removed or replaced lines, wrote a first-party line, or an added line is no longer in the note with its text
    /// and labels. A line the owner typed is first-party and never matches, nor does a pasted copy with another label.
    /// With `carried`, a copy that came from another author's save (another step's line with the same words) is not
    /// this change's, and of the others the one with most units carried from the change's words, then the last, is;
    /// when every line taken out was followed to the change's words, a line the note had before and has since lost
    /// (another step's line that was undone) does not stop it.
    private static func movedAdditions(
        beforeBody: String, beforeRuns: [TaintRun], afterBody: String, afterRuns: [TaintRun], currentBody: String,
        currentRuns: [TaintRun], carried: [Carry]?
    ) throws -> Result? {
        let before = try lines(of: beforeBody)
        let after = try lines(of: afterBody)
        let current = try lines(of: currentBody)
        let afterLabels = try TaintRuns.labels(for: afterBody, runs: afterRuns)
        let edits = try changeEdits(
            before: before, beforeLabels: try TaintRuns.labels(for: beforeBody, runs: beforeRuns), after: after,
            afterLabels: afterLabels, loose: true)
        let currentLabels = try TaintRuns.labels(for: currentBody, runs: currentRuns)
        let written = try Written(beforeBody: beforeBody, afterBody: afterBody, afterLabels: afterLabels)
        try check(carried, afterBody: afterBody, currentBody: currentBody)
        var added: [(text: String, labels: ArraySlice<TaintLabel>)] = []
        for edit in edits {
            switch edit {
            case .delete: return nil
            case .insert(let line):
                let line = labelled(after[line], afterLabels)
                guard !line.text.trimmingCharacters(in: .whitespaces).isEmpty else { continue }
                guard line.labels.allSatisfy({ $0 != .firstParty }) else { return nil }
                added.append(line)
            case .equal: break
            }
        }
        guard !added.isEmpty else { return nil }
        var removed = Set<Int>()
        var followed = carried != nil
        for line in added {
            let candidates = current.indices.compactMap { index -> (index: Int, own: Int)? in
                let candidate = labelled(current[index], currentLabels)
                guard !removed.contains(index), candidate.text.utf8.elementsEqual(line.text.utf8),
                    candidate.labels.elementsEqual(line.labels),
                    let own = written.ownUnits(current[index], carried: carried, labels: currentLabels)
                else { return nil }
                return (index, own)
            }
            // Most units from the change's words, then the last copy: a line the note had before keeps its place.
            guard let pick = candidates.max(by: { ($0.own, $0.index) < ($1.own, $1.index) }) else { return nil }
            removed.insert(pick.index)
            followed = followed && pick.own > 0
        }
        // Unless the saves since followed every line taken out to the change's words, the rest must still hold every
        // line the note had before, as many times (a line the note had and has since lost is then no reason to keep
        // the change's line).
        var remaining = current.indices.filter { !removed.contains($0) }.map { key(current[$0].text, true) }
        for line in before {
            guard let index = remaining.firstIndex(of: key(line.text, true)) else {
                if followed { continue }
                return nil
            }
            remaining.remove(at: index)
        }
        var body = ""
        var labels: [TaintLabel] = []
        for index in current.indices where !removed.contains(index) {
            if !body.isEmpty, !body.hasSuffix("\n") {
                body.append("\n")
                labels.append(labels.last ?? .firstParty)
            }
            body += current[index].text
            labels += currentLabels[current[index].utf16Start..<current[index].utf16End]
        }
        // A line break that only separated a removed last line goes with it.
        if body.hasSuffix("\n"), !currentBody.hasSuffix("\n") {
            body.removeLast()
            labels.removeLast()
        }
        return Result(body: body, runs: TaintRuns.runs(from: labels), kept: false)
    }

    private static func revert(
        beforeBody: String, beforeRuns: [TaintRun], afterBody: String, afterRuns: [TaintRun], currentBody: String,
        currentRuns: [TaintRun], keptRuns: [TaintRun], carried: [Carry]?, loose: Bool
    ) throws -> Result {
        let before = try lines(of: beforeBody)
        let after = try lines(of: afterBody)
        let current = try lines(of: currentBody)
        let beforeLabels = try TaintRuns.labels(for: beforeBody, runs: beforeRuns)
        let afterLabels = try TaintRuns.labels(for: afterBody, runs: afterRuns)
        let edits = try changeEdits(
            before: before, beforeLabels: beforeLabels, after: after, afterLabels: afterLabels, loose: loose)
        let currentLabels = try TaintRuns.labels(for: currentBody, runs: currentRuns)
        try check(carried, afterBody: afterBody, currentBody: currentBody)
        let written = try Written(beforeBody: beforeBody, afterBody: afterBody, afterLabels: afterLabels)
        // An added line is found again only with the text (its line break aside when `loose`) and the labels the change
        // wrote, and not as a copy another author's save brought in.
        let applied = apply(edits, before: before, after: after, current: current, loose: loose) { line, index in
            let wrote = labelled(after[line], afterLabels)
            let now = labelled(current[index], currentLabels)
            return key(after[line].text, loose).utf8.elementsEqual(key(current[index].text, loose).utf8)
                && wrote.labels.elementsEqual(now.labels)
                && written.ownUnits(current[index], carried: carried, labels: currentLabels) != nil
        }
        var merged = try merge(
            applied.pieces, before: before, beforeLabels: beforeLabels, current: current,
            currentLabels: try TaintRuns.labels(for: currentBody, runs: keptRuns))
        // The kept last line had its line break only for the text taken out after it.
        if loose, case .current? = applied.pieces.last, merged.body.hasSuffix("\n"), !currentBody.hasSuffix("\n"),
            !beforeBody.hasSuffix("\n")
        {
            var labels = try TaintRuns.labels(for: merged.body, runs: merged.runs)
            labels.removeLast()
            merged.body.removeLast()
            merged.runs = TaintRuns.runs(from: labels)
        }
        if currentBody.utf8.elementsEqual(afterBody.utf8), currentLabels == afterLabels, carried == nil,
            !merged.body.utf8.elementsEqual(beforeBody.utf8)
        {
            throw StoreError.invalidJournal
        }
        return Result(body: merged.body, runs: merged.runs, kept: applied.kept)
    }

    /// The change's own line edits from `before` to `after`. Lines match by text and by the labels of their text (a
    /// line break aside), so when the change added a line with the same words as one the note had (Halo's copy
    /// beside the owner's), the added line is the copy with the change's labels and the owner's line stays equal:
    /// a revert then never takes out the owner's line. An `equal` edit carries the line's text alone.
    private static func changeEdits(
        before: [TextLine], beforeLabels: [TaintLabel], after: [TextLine], afterLabels: [TaintLabel], loose: Bool
    ) throws -> [Edit] {
        func keyed(_ line: TextLine, _ labels: [TaintLabel]) -> String {
            key(line.text, loose) + "\u{0}" + labelled(line, labels).labels.map(\.rawValue).joined(separator: ",")
        }
        return try myers(before.map { keyed($0, beforeLabels) }, after.map { keyed($0, afterLabels) }).map { edit in
            guard case .equal(let keyed) = edit, let cut = keyed.lastIndex(of: "\u{0}") else { return edit }
            return .equal(String(keyed[..<cut]))
        }
    }

    /// A line's text and labels without its line break.
    private static func labelled(_ line: TextLine, _ labels: [TaintLabel]) -> (
        text: String, labels: ArraySlice<TaintLabel>
    ) {
        let text = key(line.text, true)
        return (text, labels[line.utf16Start..<(line.utf16Start + text.utf16.count)])
    }

    /// The text and labels of a line as one key, for comparing lines of different versions.
    static func lineKeys(_ body: String, runs: [TaintRun]) throws -> [String] {
        let labels = try TaintRuns.labels(for: body, runs: runs)
        return try lines(of: body).map { line in
            let line = labelled(line, labels)
            return line.text + "\u{0}" + line.labels.map(\.rawValue).joined(separator: ",")
        }
    }

    /// The lines a change added (its insertions, matched without line breaks and with their labels) as `lineKeys`.
    static func addedLineKeys(
        beforeBody: String, beforeRuns: [TaintRun], afterBody: String, afterRuns: [TaintRun]
    ) throws -> [String] {
        let after = try lines(of: afterBody)
        let keys = try lineKeys(afterBody, runs: afterRuns)
        return try changeEdits(
            before: try lines(of: beforeBody), beforeLabels: try TaintRuns.labels(for: beforeBody, runs: beforeRuns),
            after: after, afterLabels: try TaintRuns.labels(for: afterBody, runs: afterRuns), loose: true
        ).compactMap { edit in
            if case .insert(let line) = edit { return keys[line] }
            return nil
        }
    }

    /// Whether undoing the change leaves text that this change wrote: the revert keeps a hunk, and a line of
    /// `currentBody` that `beforeBody` lacked still holds a `mixed` or `third-party` unit that may be the change's
    /// (`isChanges`): carried from a unit the change added (one of `afterBody` with no match in `beforeBody`, with the
    /// change's label, not white space), or brought in by an owner's save with a label the change wrote (a moved line
    /// the matcher did not follow). `carried` comes from `ChangeJournal.carried`, which follows the saves in between;
    /// without it the character matcher of stored labels (`TaintRuns.matchedOldIndex`) maps `afterBody` to
    /// `currentBody` directly. A line equal in text and labels to one another standing change added (`standing`), with
    /// units from another author's save, is that change's and does not count. A word the owner changed inside Halo's line leaves the rest of it Halo's.
    /// Undo must not then be called done.
    ///
    /// Labels follow the store, not the keyboard (design D7): the matcher of a save can carry Halo's label onto letters
    /// the owner typed in that save, or onto the first letters of a neighbouring line that shares them (a list
    /// marker), and those then count. That errs toward keeping Undo open; it never takes text out.
    static func leavesLabelledText(
        beforeBody: String, beforeRuns: [TaintRun], afterBody: String, afterRuns: [TaintRun], currentBody: String,
        currentRuns: [TaintRun], carried: [Carry]? = nil, standing: Set<String> = []
    ) throws -> Bool {
        let result = try revert(
            beforeBody: beforeBody, beforeRuns: beforeRuns, afterBody: afterBody, afterRuns: afterRuns,
            currentBody: currentBody, currentRuns: currentRuns, carried: carried)
        guard result.kept else { return false }
        let afterLabels = try TaintRuns.labels(for: afterBody, runs: afterRuns)
        let written = try Written(beforeBody: beforeBody, afterBody: afterBody, afterLabels: afterLabels)
        let labelsWritten = Set(afterLabels.indices.filter { written.wrote[$0] }.map { afterLabels[$0] })
        let currentUnits = Array(currentBody.utf16)
        let fromAfter =
            try carried
            ?? TaintRuns.matchedOldIndex(previous: Array(afterBody.utf16), next: currentUnits).map {
                $0.map(Carry.from) ?? .pasted
            }
        try check(fromAfter, afterBody: afterBody, currentBody: currentBody)
        let labels = try TaintRuns.labels(for: currentBody, runs: currentRuns)
        let old = Set(try lines(of: beforeBody).map { key($0.text, true) })
        let keys = try lineKeys(currentBody, runs: currentRuns)
        return try lines(of: currentBody).enumerated().contains { index, line in
            let units = line.utf16Start..<line.utf16End
            // Another standing step's line: its text and labels, and part of it from that step's save.
            let anothers =
                standing.contains(keys[index]) && (carried == nil || units.contains { fromAfter[$0] == .other })
            return !old.contains(key(line.text, true)) && !anothers
                && units.contains { unit in
                    isChanges(fromAfter[unit], label: labels[unit], written: written, labelsWritten: labelsWritten)
                }
        }
    }

    /// A line as it is matched: without its line break when `loose`.
    private static func key(_ text: String, _ loose: Bool) -> String {
        loose && text.hasSuffix("\n") ? String(text.dropLast()) : text
    }

    private struct TextLine {
        var text: String
        var utf16Start: Int
        var utf16End: Int
    }

    private enum Piece {
        case current(Int)
        case before(Int)
    }

    enum Edit {
        case equal(String)
        case delete(Int)
        case insert(Int)
    }

    private static func lines(of body: String) throws -> [TextLine] {
        var lines: [TextLine] = []
        var lineStart = body.startIndex
        var lineUTF = 0
        var cursorUTF = 0
        var index = body.startIndex
        while index < body.endIndex {
            let character = body[index]
            let next = body.index(after: index)
            cursorUTF += character.utf16.count
            if character == "\n" {
                lines.append(
                    TextLine(text: String(body[lineStart..<next]), utf16Start: lineUTF, utf16End: cursorUTF))
                lineStart = next
                lineUTF = cursorUTF
            }
            index = next
        }
        if lineStart < body.endIndex {
            lines.append(
                TextLine(text: String(body[lineStart..<body.endIndex]), utf16Start: lineUTF, utf16End: cursorUTF))
        }
        guard lines.map(\.text).joined().utf8.elementsEqual(body.utf8), cursorUTF == body.utf16.count else {
            throw StoreError.invalidJournal
        }
        for line in lines {
            guard line.utf16End >= line.utf16Start, line.utf16End - line.utf16Start == line.text.utf16.count else {
                throw StoreError.invalidJournal
            }
        }
        return lines
    }

    private static func apply(
        _ edits: [Edit], before: [TextLine], after: [TextLine], current: [TextLine], loose: Bool,
        same: (_ afterLine: Int, _ currentLine: Int) -> Bool
    ) -> (
        pieces: [Piece], kept: Bool
    ) {
        var pieces: [Piece] = []
        var kept = false
        var cursor = 0
        var index = 0
        while index < edits.count {
            switch edits[index] {
            case .equal(let text):
                consume(text, in: current, cursor: &cursor, pieces: &pieces, loose: loose)
                index += 1
            case .delete, .insert:
                let hunk = takeHunk(edits, from: &index)
                if hunk.after.isEmpty {
                    for line in hunk.before {
                        pieces.append(.before(line))
                    }
                } else if let found = find(hunk.after, in: current, from: cursor, same: same) {
                    for line in cursor..<found {
                        pieces.append(.current(line))
                    }
                    for line in hunk.before {
                        pieces.append(.before(line))
                    }
                    cursor = found + hunk.after.count
                } else {
                    kept = true
                }
            }
        }
        for line in cursor..<current.count {
            pieces.append(.current(line))
        }
        return (pieces, kept)
    }

    /// Copies current lines through the next matching anchor. A missing anchor leaves the cursor where it is.
    private static func consume(
        _ text: String, in lines: [TextLine], cursor: inout Int, pieces: inout [Piece], loose: Bool
    ) {
        if cursor < lines.count, key(lines[cursor].text, loose).utf8.elementsEqual(text.utf8) {
            pieces.append(.current(cursor))
            cursor += 1
            return
        }
        let rest = lines[cursor...]
        guard let found = rest.firstIndex(where: { key($0.text, loose).utf8.elementsEqual(text.utf8) }) else { return }
        for line in cursor..<found {
            pieces.append(.current(line))
        }
        pieces.append(.current(found))
        cursor = found + 1
    }

    /// The first place from `cursor` where the hunk's added lines stand in a row, each the same by `same`.
    private static func find(
        _ sequence: [Int], in lines: [TextLine], from cursor: Int, same: (Int, Int) -> Bool
    ) -> Int? {
        let width = sequence.count
        guard width > 0 else { return nil }
        let last = lines.count - width
        guard last >= cursor else { return nil }
        var start = cursor
        while start <= last {
            if sequence.indices.allSatisfy({ same(sequence[$0], start + $0) }) { return start }
            start += 1
        }
        return nil
    }

    private static func takeHunk(_ edits: [Edit], from index: inout Int) -> (before: [Int], after: [Int]) {
        var before: [Int] = []
        var after: [Int] = []
        while index < edits.count {
            switch edits[index] {
            case .delete(let line):
                before.append(line)
                index += 1
            case .insert(let line):
                after.append(line)
                index += 1
            case .equal:
                return (before, after)
            }
        }
        return (before, after)
    }

    private static func merge(
        _ pieces: [Piece], before: [TextLine], beforeLabels: [TaintLabel], current: [TextLine],
        currentLabels: [TaintLabel]
    ) throws -> (body: String, runs: [TaintRun]) {
        var body = ""
        var labels: [TaintLabel] = []
        for piece in pieces {
            // A restored last line without its line break can come before another line on either path: loose
            // matching, or an exact revert of a change that emptied the note after the owner wrote new lines.
            if !body.isEmpty, !body.hasSuffix("\n") {
                body.append("\n")
                labels.append(labels.last ?? .firstParty)
            }
            let line: TextLine
            let source: [TaintLabel]
            switch piece {
            case .current(let index):
                guard current.indices.contains(index) else { throw StoreError.invalidJournal }
                line = current[index]
                source = currentLabels
            case .before(let index):
                guard before.indices.contains(index) else { throw StoreError.invalidJournal }
                line = before[index]
                source = beforeLabels
            }
            guard line.utf16Start >= 0, line.utf16End <= source.count else { throw StoreError.invalidJournal }
            body.append(line.text)
            labels.append(contentsOf: source[line.utf16Start..<line.utf16End])
        }
        guard labels.count == body.utf16.count else { throw StoreError.invalidJournal }
        return (body, TaintRuns.runs(from: labels))
    }

    /// The shortest edit script from `before` to `after` (`LineDiff` for the History tab).
    static func edits(_ before: [String], _ after: [String]) throws -> [Edit] {
        try myers(before, after)
    }

    /// Shortest line edit script. The trace follows Myers: each step is saved before that depth runs.
    private static func myers(_ before: [String], _ after: [String]) throws -> [Edit] {
        let countA = before.count
        let countB = after.count
        if countA == 0 && countB == 0 { return [] }
        var endpoints: [Int: Int] = [1: 0]
        var trace: [[Int: Int]] = []
        let maxDepth = countA + countB
        for depth in 0...maxDepth {
            trace.append(endpoints)
            for diagonal in stride(from: -depth, through: depth, by: 2) {
                let down: Bool
                if diagonal == -depth {
                    down = true
                } else if diagonal == depth {
                    down = false
                } else {
                    down = try point(endpoints, diagonal - 1) < point(endpoints, diagonal + 1)
                }
                var x = down ? try point(endpoints, diagonal + 1) : try point(endpoints, diagonal - 1) + 1
                var y = x - diagonal
                while x < countA && y < countB && before[x].utf8.elementsEqual(after[y].utf8) {
                    x += 1
                    y += 1
                }
                endpoints[diagonal] = x
                if x >= countA && y >= countB {
                    return try backtrack(trace, before: before, after: after)
                }
            }
        }
        throw StoreError.invalidJournal
    }

    private static func point(_ endpoints: [Int: Int], _ diagonal: Int) throws -> Int {
        guard let value = endpoints[diagonal] else { throw StoreError.invalidJournal }
        return value
    }

    private static func backtrack(_ trace: [[Int: Int]], before: [String], after: [String]) throws -> [Edit] {
        var x = before.count
        var y = after.count
        var reversed: [Edit] = []
        var depth = trace.count - 1
        while depth >= 0 {
            let endpoints = trace[depth]
            let diagonal = x - y
            let down: Bool
            if diagonal == -depth {
                down = true
            } else if diagonal != depth {
                down = try point(endpoints, diagonal - 1) < point(endpoints, diagonal + 1)
            } else {
                down = false
            }
            let previous = down ? diagonal + 1 : diagonal - 1
            let previousX = try point(endpoints, previous)
            let previousY = previousX - previous
            while x > previousX && y > previousY {
                x -= 1
                y -= 1
                guard x >= 0, y >= 0, before[x].utf8.elementsEqual(after[y].utf8) else {
                    throw StoreError.invalidJournal
                }
                reversed.append(.equal(before[x]))
            }
            if depth > 0 {
                if x == previousX {
                    y -= 1
                    guard y >= 0 else { throw StoreError.invalidJournal }
                    reversed.append(.insert(y))
                } else {
                    x -= 1
                    guard x >= 0 else { throw StoreError.invalidJournal }
                    reversed.append(.delete(x))
                }
            }
            depth -= 1
        }
        return Array(reversed.reversed())
    }
}
