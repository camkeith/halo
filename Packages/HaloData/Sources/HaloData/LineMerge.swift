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

    /// Reverts the change from `beforeBody` to `afterBody` against `currentBody`.
    /// When `currentBody` is still `afterBody`, the text is `beforeBody`. `afterRuns` are the labels the change wrote;
    /// only a line that still carries them can be taken out as one the owner moved.
    static func revert(
        beforeBody: String, beforeRuns: [TaintRun], afterBody: String, afterRuns: [TaintRun] = [],
        currentBody: String, currentRuns: [TaintRun]
    ) throws -> Result {
        let exact = try revert(
            beforeBody: beforeBody, beforeRuns: beforeRuns, afterBody: afterBody, currentBody: currentBody,
            currentRuns: currentRuns, loose: false)
        guard exact.kept else { return exact }
        let loose = try revert(
            beforeBody: beforeBody, beforeRuns: beforeRuns, afterBody: afterBody, currentBody: currentBody,
            currentRuns: currentRuns, loose: true)
        guard loose.kept else { return loose }
        return try movedAdditions(
            beforeBody: beforeBody, afterBody: afterBody, afterRuns: afterRuns, currentBody: currentBody,
            currentRuns: currentRuns)
            ?? exact
    }

    /// A change that only added lines, whose every added line is still in the note unchanged, with the labels the
    /// change wrote, but not where it was put (the owner moved it, and the editor's cut and paste keeps labels):
    /// those lines come out wherever they are now, and every other line stays as it is. Nil when the change also
    /// removed or replaced lines, wrote a first-party line, or an added line is no longer in the note with its text
    /// and labels. A line the owner typed is first-party and never matches, nor does a pasted copy with another label.
    private static func movedAdditions(
        beforeBody: String, afterBody: String, afterRuns: [TaintRun], currentBody: String, currentRuns: [TaintRun]
    ) throws -> Result? {
        let before = try lines(of: beforeBody)
        let after = try lines(of: afterBody)
        let current = try lines(of: currentBody)
        let edits = try myers(before.map { key($0.text, true) }, after.map { key($0.text, true) })
        let afterLabels = try TaintRuns.labels(for: afterBody, runs: afterRuns)
        let currentLabels = try TaintRuns.labels(for: currentBody, runs: currentRuns)
        /// A line's text and labels without its line break.
        func written(_ line: TextLine, _ labels: [TaintLabel]) -> (text: String, labels: ArraySlice<TaintLabel>) {
            let text = key(line.text, true)
            return (text, labels[line.utf16Start..<(line.utf16Start + text.utf16.count)])
        }
        var added: [(text: String, labels: ArraySlice<TaintLabel>)] = []
        for edit in edits {
            switch edit {
            case .delete: return nil
            case .insert(let line):
                let line = written(after[line], afterLabels)
                guard !line.text.trimmingCharacters(in: .whitespaces).isEmpty else { continue }
                guard line.labels.allSatisfy({ $0 != .firstParty }) else { return nil }
                added.append(line)
            case .equal: break
            }
        }
        guard !added.isEmpty else { return nil }
        var removed = Set<Int>()
        for line in added {
            // The last copy: a line the note had before keeps an earlier place.
            let pick = current.indices.last { index in
                let candidate = written(current[index], currentLabels)
                return !removed.contains(index) && candidate.text.utf8.elementsEqual(line.text.utf8)
                    && candidate.labels.elementsEqual(line.labels)
            }
            guard let pick else { return nil }
            removed.insert(pick)
        }
        // The rest must still hold every line the note had before, as many times.
        var remaining = current.indices.filter { !removed.contains($0) }.map { key(current[$0].text, true) }
        for line in before {
            guard let index = remaining.firstIndex(of: key(line.text, true)) else { return nil }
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
        beforeBody: String, beforeRuns: [TaintRun], afterBody: String, currentBody: String, currentRuns: [TaintRun],
        loose: Bool
    ) throws -> Result {
        let before = try lines(of: beforeBody)
        let after = try lines(of: afterBody)
        let current = try lines(of: currentBody)
        let edits = try myers(before.map { key($0.text, loose) }, after.map { key($0.text, loose) })
        let applied = apply(edits, before: before, after: after, current: current, loose: loose)
        let beforeLabels = try TaintRuns.labels(for: beforeBody, runs: beforeRuns)
        let currentLabels = try TaintRuns.labels(for: currentBody, runs: currentRuns)
        var merged = try merge(
            applied.pieces, before: before, beforeLabels: beforeLabels, current: current,
            currentLabels: currentLabels)
        // The kept last line had its line break only for the text taken out after it.
        if loose, case .current? = applied.pieces.last, merged.body.hasSuffix("\n"), !currentBody.hasSuffix("\n"),
            !beforeBody.hasSuffix("\n")
        {
            var labels = try TaintRuns.labels(for: merged.body, runs: merged.runs)
            labels.removeLast()
            merged.body.removeLast()
            merged.runs = TaintRuns.runs(from: labels)
        }
        if currentBody.utf8.elementsEqual(afterBody.utf8) && !merged.body.utf8.elementsEqual(beforeBody.utf8) {
            throw StoreError.invalidJournal
        }
        return Result(body: merged.body, runs: merged.runs, kept: applied.kept)
    }

    /// Whether undoing the change leaves text that this change wrote: the revert keeps a hunk, and a line of
    /// `currentBody` that `beforeBody` lacked still holds a unit that is labelled `mixed` or `third-party` and that was
    /// carried from a unit the change added (one of `afterBody` with no match in `beforeBody`, with the change's label,
    /// not white space). `carried` maps each current unit to the after unit its label came from (the store follows
    /// the saves in between); without it the character matcher of stored labels (`TaintRuns.matchedOldIndex`) maps
    /// `afterBody` to `currentBody` directly. Labelled text the change never wrote (a clipping, another step's line)
    /// does not count. A word the owner changed inside Halo's line leaves the rest of it Halo's. Undo must not then
    /// be called done.
    ///
    /// Labels follow the store, not the keyboard: when the owner types over Halo's text in one save without claimed
    /// runs, or the editor sends runs that leave the typed units unclaimed, the matcher can carry Halo's label onto
    /// letters they typed (design D7).
    static func leavesLabelledText(
        beforeBody: String, beforeRuns: [TaintRun], afterBody: String, afterRuns: [TaintRun], currentBody: String,
        currentRuns: [TaintRun], carried: [Int?]? = nil
    ) throws -> Bool {
        let result = try revert(
            beforeBody: beforeBody, beforeRuns: beforeRuns, afterBody: afterBody, afterRuns: afterRuns,
            currentBody: currentBody, currentRuns: currentRuns)
        guard result.kept else { return false }
        let afterUnits = Array(afterBody.utf16)
        let currentUnits = Array(currentBody.utf16)
        let fromBefore = try TaintRuns.matchedOldIndex(previous: Array(beforeBody.utf16), next: afterUnits)
        let afterLabels = try TaintRuns.labels(for: afterBody, runs: afterRuns)
        let space = Set(" \t\n\r".utf16)
        let wrote = afterUnits.indices.map { index in
            fromBefore[index] == nil && afterLabels[index] != .firstParty && !space.contains(afterUnits[index])
        }
        let fromAfter = try carried ?? TaintRuns.matchedOldIndex(previous: afterUnits, next: currentUnits)
        guard fromAfter.count == currentUnits.count, fromAfter.allSatisfy({ $0.map(wrote.indices.contains) ?? true })
        else { throw StoreError.invalidJournal }
        let labels = try TaintRuns.labels(for: currentBody, runs: currentRuns)
        let old = Set(try lines(of: beforeBody).map { key($0.text, true) })
        return try lines(of: currentBody).contains { line in
            !old.contains(key(line.text, true))
                && (line.utf16Start..<line.utf16End).contains { index in
                    labels[index] != .firstParty && fromAfter[index].map { wrote[$0] } == true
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
        _ edits: [Edit], before: [TextLine], after: [TextLine], current: [TextLine], loose: Bool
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
                } else if let found = find(
                    hunk.after.map { key(after[$0].text, loose) }, in: current, from: cursor, loose: loose)
                {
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

    private static func find(_ sequence: [String], in lines: [TextLine], from cursor: Int, loose: Bool) -> Int? {
        let width = sequence.count
        guard width > 0 else { return nil }
        let last = lines.count - width
        guard last >= cursor else { return nil }
        var start = cursor
        while start <= last {
            var matches = true
            for offset in 0..<width {
                if !key(lines[start + offset].text, loose).utf8.elementsEqual(sequence[offset].utf8) {
                    matches = false
                    break
                }
            }
            if matches { return start }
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
