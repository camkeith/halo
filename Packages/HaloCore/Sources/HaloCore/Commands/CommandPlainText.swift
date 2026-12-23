import Foundation

/// A voice command's result as another app takes it (add-voice-commands D10). A Markdown table becomes tab-separated
/// rows, which Numbers, Excel and Sheets read as cells and Mail shows as plain lines; heading marks and bold marks go.
/// A kind of mark that the selected text already used stays, because the person was writing Markdown there. Lines
/// inside a code fence never change. The panel shows this text, so what is inserted is what was read.
public enum CommandPlainText {
    public static func make(_ text: String, source: String) -> String {
        let sourceLines = CommandBlocks.lines(source)
        let sourceKinds = CommandBlocks.kinds(sourceLines, finished: true)
        let keepsTables = sourceKinds.contains(.tableHeader)
        let keepsHeadings = sourceKinds.contains(.heading)
        let keepsBold = source.contains("**") || source.contains("__")

        let lines = CommandBlocks.lines(text)
        var result: [String] = []
        var isFenced = false
        for (line, kind) in zip(lines, CommandBlocks.kinds(lines, finished: true)) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if !keepsTables, kind == .tableHeader || kind == .tableRow {
                let cells = CommandBlocks.cells(line).map { $0.replacingOccurrences(of: "\t", with: " ") }
                result.append(plain(cells.joined(separator: "\t"), keepsBold: keepsBold))
            } else if !keepsTables, kind == .tableSeparator {
                continue
            } else if !keepsHeadings, kind == .heading {
                let title = trimmed.drop { $0 == "#" }.drop { $0 == " " }
                result.append(plain(String(title), keepsBold: keepsBold))
            } else if kind == .text, trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                isFenced.toggle()
                result.append(line)
            } else {
                result.append(isFenced ? line : plain(line, keepsBold: keepsBold))
            }
        }
        // Nothing to change keeps the text as it came, line ends included.
        return result == lines ? text : result.joined(separator: "\n")
    }

    /// `**bold**` and `__bold__` lose their marks; a lone pair of stars, `snake__case` and `a ** b` keep theirs.
    private static func plain(_ line: String, keepsBold: Bool) -> String {
        guard !keepsBold, line.contains("**") || line.contains("__") else { return line }
        let range = NSRange(line.startIndex..., in: line)
        return bold.stringByReplacingMatches(in: line, range: range, withTemplate: "$1$2")
    }

    private static let bold = try! NSRegularExpression(
        pattern: #"\*\*(?=\S)(.+?)(?<=\S)\*\*|(?<![\p{L}\p{N}_])__(?=\S)(.+?)(?<=\S)__(?![\p{L}\p{N}_])"#)
}
