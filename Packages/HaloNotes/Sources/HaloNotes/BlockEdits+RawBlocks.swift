import Foundation

// MARK: - Raw HTML that runs past a blank line, and code inside a quote (design D3)

extension BlockEdits.Document {
    /// The scan ends every HTML block at a blank line. CommonMark's HTML blocks of types 1 to 5 (`<pre>`,
    /// `<script>`, `<style>`, `<textarea>`, a comment, `<?`, `<!X` and CDATA) run to their end condition instead,
    /// or to the note's end, so every edit here treats such a block, blank lines included, as one block.
    static func joiningRawHTML(_ units: [UInt16], _ scanned: [BlockScanner.ScannedBlock]) -> [BlockScanner.ScannedBlock]
    {
        var result: [BlockScanner.ScannedBlock] = []
        result.reserveCapacity(scanned.count)
        var index = 0
        while index < scanned.count {
            var block = scanned[index]
            index += 1
            guard block.kind == .html, let stop = rawHTMLStop(units, from: block.range.location) else {
                result.append(block)
                continue
            }
            while index < scanned.count, scanned[index].range.location < stop {
                let next = scanned[index]
                block.range = NSRange(block.range.location, max(block.range.end, next.range.end))
                block.next = next.next
                block.endState = next.endState
                index += 1
            }
            result.append(block)
        }
        return result
    }

    /// For an HTML block of types 1 to 5 starting at `start`, the start of the line after the line that meets its
    /// end condition (the note's end when none does); nil for any other line.
    static func rawHTMLStop(_ units: [UInt16], from start: Int) -> Int? {
        let line = BlockScanner.line(units, at: start)
        let (columns, first) = units.indentation(line.start, line.end)
        guard columns < 4, let (terminator, searchFrom) = rawHTMLTerminator(units, first, line.end) else {
            return nil
        }
        var current = line
        var from = searchFrom
        while true {
            if containsCaseInsensitive(units, terminator, from: from, to: current.end) { return current.next }
            guard current.next < units.count, current.next > current.start else { return units.count }
            current = BlockScanner.line(units, at: current.next)
            from = current.start
        }
    }

    /// The end condition of an HTML block of types 1 to 5 starting at `first`, and where on the first line to look
    /// for it.
    static func rawHTMLTerminator(_ units: [UInt16], _ first: Int, _ end: Int) -> ([UInt16], Int)? {
        func starts(_ prefix: String, at offset: Int) -> Bool {
            let wanted = Array(prefix.utf16)
            guard offset + wanted.count <= end else { return false }
            return zip(units[offset..<(offset + wanted.count)], wanted).allSatisfy { lowered($0) == lowered($1) }
        }
        guard first < end, units[first] == Unit.lessThan else { return nil }
        for tag in ["pre", "script", "style", "textarea"] where starts(tag, at: first + 1) {
            let after = first + 1 + tag.utf16.count
            guard after == end || Unit.isSpaceOrTab(units[after]) || units[after] == Unit.greaterThan else {
                continue
            }
            return (Array("</\(tag)>".utf16), after)
        }
        if starts("!--", at: first + 1) { return (Array("-->".utf16), first + 4) }
        if starts("?", at: first + 1) { return (Array("?>".utf16), first + 2) }
        if starts("![CDATA[", at: first + 1) { return (Array("]]>".utf16), first + 9) }
        if first + 2 < end, units[first + 1] == Unit.bang, Unit.isASCIILetter(units[first + 2]) {
            return (Array(">".utf16), first + 2)
        }
        return nil
    }

    static func lowered(_ unit: UInt16) -> UInt16 { (0x41...0x5A).contains(unit) ? unit + 0x20 : unit }

    static func containsCaseInsensitive(_ units: [UInt16], _ needle: [UInt16], from: Int, to end: Int) -> Bool {
        guard !needle.isEmpty, end - from >= needle.count else { return false }
        for start in from...(end - needle.count)
        where zip(units[start..<(start + needle.count)], needle).allSatisfy({ lowered($0) == $1 }) {
            return true
        }
        return false
    }

    /// The line starts of the lines of fenced code inside a quote or callout, fence lines included. Turn Into on
    /// one of them would rewrite one quoted line of the fence and leave the fence open (design D3).
    func quotedFenceLines(from first: Int, to last: Int) -> Set<Int> {
        var result: Set<Int> = []
        for block in blocks where block.range.location <= last && block.range.end >= first {
            switch block.kind {
            case .blockQuote, .callout: break
            default: continue
            }
            var fence: (unit: UInt16, length: Int)?
            var current = line(at: block.range.location)
            while current.start <= block.range.end {
                let content = quotedContentStart(current)
                let run = fenceRun(at: content, end: current.end)
                if let open = fence {
                    result.insert(current.start)
                    if let run, run.unit == open.unit, run.length >= open.length,
                        units.isBlank(content + run.length, current.end)
                    {
                        fence = nil
                    }
                } else if let run {
                    result.insert(current.start)
                    fence = run
                }
                guard current.next > current.start, current.next < units.count else { break }
                current = line(at: current.next)
            }
        }
        return result
    }

    /// Where a quoted line's own text starts: past its `>` markers (nested ones too), the optional space after
    /// each, and up to three spaces of indent.
    func quotedContentStart(_ current: BlockScanner.Line) -> Int {
        var index = current.start
        while true {
            var spaces = 0
            while index < current.end, units[index] == Unit.space, spaces < 3 {
                index += 1
                spaces += 1
            }
            guard index < current.end, units[index] == Unit.greaterThan else { return index }
            index += 1
            if index < current.end, Unit.isSpaceOrTab(units[index]) { index += 1 }
        }
    }

    /// A run of three or more backticks or tildes at `start`.
    func fenceRun(at start: Int, end: Int) -> (unit: UInt16, length: Int)? {
        guard start < end, units[start] == Unit.backtick || units[start] == Unit.tilde else { return nil }
        var index = start
        while index < end, units[index] == units[start] { index += 1 }
        return index - start >= 3 ? (units[start], index - start) : nil
    }
}
