import Foundation

/// Whole-block Markdown for a streaming reply (add-ask D11, STREAMING RESULTS). Completed blocks keep their inline
/// Markdown and never change once returned; the open block hides unclosed `**`, `*` and backticks, so no half-parsed
/// Markdown shows. A list item appears only when its line ends.
public enum AskMarkdown {
    public enum Block: Equatable, Sendable {
        case paragraph(String)
        case bullet(String)
        case numbered(Int, String)
        case code(language: String?, text: String)
    }

    public struct Blocks: Equatable, Sendable {
        public var completed: [Block]
        public var open: Block?
    }

    /// `final` is true once the reply has ended: then every block is completed.
    public static func blocks(_ text: String, final: Bool) -> Blocks {
        var lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        let partial = final ? nil : lines.removeLast()
        var completed: [Block] = []
        var paragraph: [String] = []
        var fence: (language: String?, lines: [String])?

        func flushParagraph() {
            if !paragraph.isEmpty { completed.append(.paragraph(paragraph.joined(separator: "\n"))) }
            paragraph = []
        }

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if let open = fence {
                if trimmed.hasPrefix("```") {
                    completed.append(.code(language: open.language, text: open.lines.joined(separator: "\n")))
                    fence = nil
                } else {
                    fence?.lines.append(line)
                }
            } else if trimmed.hasPrefix("```") {
                flushParagraph()
                let language = trimmed.dropFirst(3).trimmingCharacters(in: .whitespaces)
                fence = (language.isEmpty ? nil : language, [])
            } else if trimmed.isEmpty {
                flushParagraph()
            } else if let item = listItem(trimmed) {
                flushParagraph()
                completed.append(item)
            } else {
                paragraph.append(heading(trimmed))
            }
        }

        guard let partial else {
            flushParagraph()
            if let open = fence {
                completed.append(.code(language: open.language, text: open.lines.joined(separator: "\n")))
            }
            return Blocks(completed: completed, open: nil)
        }
        if let open = fence {
            return Blocks(
                completed: completed,
                open: .code(language: open.language, text: (open.lines + [partial]).joined(separator: "\n")))
        }
        let trimmed = partial.trimmingCharacters(in: .whitespaces)
        if !trimmed.isEmpty, !mayStartBlock(trimmed) { paragraph.append(heading(trimmed)) }
        let open = paragraph.isEmpty ? nil : Block.paragraph(hideUnclosed(paragraph.joined(separator: "\n")))
        return Blocks(completed: completed, open: open)
    }

    /// `- item`, `* item`, `• item`, `1. item` or `1) item`.
    static func listItem(_ line: String) -> Block? {
        for marker in ["- ", "* ", "• "] where line.hasPrefix(marker) {
            return .bullet(String(line.dropFirst(marker.count)).trimmingCharacters(in: .whitespaces))
        }
        let digits = line.prefix { $0.isASCII && $0.isNumber }
        guard !digits.isEmpty, digits.count <= 3, let number = Int(digits) else { return nil }
        let rest = line.dropFirst(digits.count)
        guard rest.hasPrefix(". ") || rest.hasPrefix(") ") else { return nil }
        return .numbered(number, String(rest.dropFirst(2)).trimmingCharacters(in: .whitespaces))
    }

    /// An unfinished line that could still become a list item or a code fence, so it is not shown yet.
    static func mayStartBlock(_ line: String) -> Bool {
        if listItem(line) != nil || line.hasPrefix("```") || line.allSatisfy({ $0 == "`" }) { return true }
        if ["-", "*", "•"].contains(line) { return true }
        let digits = line.prefix { $0.isASCII && $0.isNumber }
        guard !digits.isEmpty, digits.count <= 3 else { return false }
        let rest = line.dropFirst(digits.count)
        return rest.isEmpty || rest == "." || rest == ")"
    }

    /// A heading line reads as a paragraph without its `#` marks.
    private static func heading(_ line: String) -> String {
        let marks = line.prefix { $0 == "#" }
        guard !marks.isEmpty, marks.count <= 6, line.dropFirst(marks.count).first == " " else { return line }
        return String(line.dropFirst(marks.count + 1))
    }

    /// Removes the markers of `**`, `*` and backtick spans that have not closed yet.
    static func hideUnclosed(_ text: String) -> String {
        let characters = Array(text)
        var openers: [(marker: String, index: Int)] = []
        var index = 0
        while index < characters.count {
            let character = characters[index]
            if character == "`" {
                if let last = openers.last, last.marker == "`" {
                    openers.removeLast()
                } else {
                    openers.append(("`", index))
                }
                index += 1
                continue
            }
            if openers.last?.marker == "`" {
                index += 1
                continue
            }
            if character == "*" {
                let double = index + 1 < characters.count && characters[index + 1] == "*"
                let marker = double ? "**" : "*"
                if let position = openers.lastIndex(where: { $0.marker == marker }) {
                    openers.removeSubrange(position...)
                } else {
                    let next = index + marker.count < characters.count ? characters[index + marker.count] : nil
                    // A marker at the very end is still arriving, so it hides too.
                    if next.map({ !$0.isWhitespace }) ?? true { openers.append((marker, index)) }
                }
                index += marker.count
                continue
            }
            index += 1
        }
        var result = characters
        for opener in openers.reversed() {
            result.removeSubrange(opener.index..<(opener.index + opener.marker.count))
        }
        return String(result)
    }
}
