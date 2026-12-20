import Foundation

/// Splits a reply into running text and tables while it streams (add-voice-commands D7). A table appears once its
/// header and separator lines are complete, then row by row; a table line that is not complete is held back, never
/// shown as bars. What was shown once only grows.
public enum CommandBlocks {
    public enum Block: Equatable, Sendable {
        case text(String)
        /// A row has at least as many cells as the header. A longer row keeps its extra cells, because they are in
        /// the text the person accepts.
        case table(header: [String], rows: [[String]])
    }

    enum Line: Equatable {
        case text, heading, tableHeader, tableSeparator, tableRow
        /// At the end of a partial reply: not shown yet.
        case held
    }

    public static func split(_ reply: String, finished: Bool) -> [Block] {
        let lines = lines(reply)
        var blocks: [Block] = []
        var text: [String] = []
        func flush() {
            while text.first?.allSatisfy(\.isWhitespace) == true { text.removeFirst() }
            while text.last?.allSatisfy(\.isWhitespace) == true { text.removeLast() }
            if !text.isEmpty { blocks.append(.text(text.joined(separator: "\n"))) }
            text = []
        }
        for (line, kind) in zip(lines, kinds(lines, finished: finished)) {
            switch kind {
            case .text, .heading: text.append(line)
            case .tableHeader:
                flush()
                blocks.append(.table(header: cells(line), rows: []))
            case .tableRow:
                guard case .table(let header, var rows)? = blocks.popLast() else { continue }
                var row = cells(line)
                while row.count < header.count { row.append("") }
                rows.append(row)
                blocks.append(.table(header: header, rows: rows))
            case .tableSeparator, .held: break
            }
        }
        flush()
        return blocks
    }

    /// The part of a partial reply that `split` shows: what a stopped command may insert.
    public static func shown(_ reply: String) -> String {
        let lines = lines(reply)
        let shown = zip(lines, kinds(lines, finished: false)).prefix { $0.1 != .held }.map(\.0)
        return shown.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func lines(_ text: String) -> [String] {
        text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
    }

    /// What each line is. Only a line that begins with a bar can start a table, so no line that was already shown
    /// as text becomes one.
    static func kinds(_ lines: [String], finished: Bool) -> [Line] {
        var kinds: [Line] = []
        var isFenced = false
        var isTable = false
        for (index, line) in lines.enumerated() {
            let isComplete = finished || index < lines.count - 1
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            let hasBar = trimmed.hasPrefix("|") && !isFenced
            if kinds.last == .held {
                // The line above is a possible header.
                let isHeader = isComplete && hasBar && isSeparator(line, columns: cells(lines[index - 1]).count)
                if isHeader {
                    kinds[index - 1] = .tableHeader
                    kinds.append(.tableSeparator)
                    isTable = true
                    continue
                }
                if !isComplete {
                    kinds.append(.held)
                    continue
                }
                kinds[index - 1] = .text
            }
            if isTable, hasBar {
                kinds.append(isComplete ? .tableRow : .held)
                continue
            }
            isTable = false
            if hasBar {
                kinds.append(.held)
            } else {
                if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") { isFenced.toggle() }
                kinds.append(!isFenced && isHeading(trimmed) ? .heading : .text)
            }
        }
        if finished, kinds.last == .held { kinds[kinds.count - 1] = .text }
        return kinds
    }

    static func isHeading(_ trimmed: String) -> Bool {
        let marks = trimmed.prefix { $0 == "#" }.count
        return (1...6).contains(marks) && trimmed.dropFirst(marks).first == " "
    }

    /// The cells of a table line, without the outer bars. `\|` is a bar inside a cell.
    static func cells(_ line: String) -> [String] {
        var cells = [""]
        var isEscaped = false
        for character in line.trimmingCharacters(in: .whitespaces).dropFirst() {
            if character == "|", !isEscaped {
                cells.append("")
            } else if character == "|" {
                cells[cells.count - 1].removeLast()
                cells[cells.count - 1].append("|")
            } else {
                cells[cells.count - 1].append(character)
            }
            isEscaped = character == "\\" && !isEscaped
        }
        if cells.count > 1, cells.last?.allSatisfy(\.isWhitespace) == true { cells.removeLast() }
        return cells.map { $0.trimmingCharacters(in: .whitespaces) }
    }

    private static func isSeparator(_ line: String, columns: Int) -> Bool {
        let cells = cells(line)
        return cells.count == columns
            && cells.allSatisfy { cell in
                let dashes = cell.drop { $0 == ":" }.prefix { $0 == "-" }
                return !dashes.isEmpty && cell.count - dashes.count <= 2
                    && cell.allSatisfy { $0 == "-" || $0 == ":" }
                    && cell.filter { $0 == ":" }.count
                        == (cell.hasPrefix(":") ? 1 : 0) + (cell.hasSuffix(":") ? 1 : 0)
            }
    }
}
