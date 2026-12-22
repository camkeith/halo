import Foundation

/// The text of a read tool's result (add-agent-tools D4, D5). It is material to read, so it is escaped as the prompt's
/// passages are, and every number is one the run gave out.
public enum AgentResults {
    /// No passage or row matched.
    public static let nothing = "nothing found"

    /// One passage, as the prompt holds one.
    public static func passage(number: Int, source: String, text: String) -> String {
        "<passage n=\"\(number)\" source=\"\(AskPrompt.attribute(source))\">\n"
            + "\(AskPrompt.body(text, tools: true))\n</passage>"
    }

    /// One row of `list_items`: no text of the item, only its title and date.
    public static func row(number: Int, kind: String, title: String, date: String?) -> String {
        let date = date.map { " date=\"\(AskPrompt.attribute($0))\"" } ?? ""
        return
            "<item n=\"\(number)\" kind=\"\(AskPrompt.attribute(kind))\" title=\"\(AskPrompt.attribute(title))\"\(date)/>"
    }

    /// One page of an opened item, `page` counted from 1, with the way to the next one.
    public static func page(_ page: Int, of count: Int, number: Int, source: String, text: String) -> String {
        let more = page < count ? "\nPage \(page) of \(count). For more, call open_item with page \(page + 1)." : ""
        return passage(number: number, source: source, text: text) + more
    }

    /// Cuts `text` into pages of about `AgentRun.pageTokens` each, at a line end when there is one in the second half
    /// of the page. Each page is a UTF-16 range, so the words that were read can be cited.
    public static func pages(_ text: String, tokens: Int = AgentRun.pageTokens) -> [Range<Int>] {
        let units = Array(text.utf16)
        let size = max(1, Int(Double(tokens - 40) * AskPrompt.charactersPerToken))
        var pages: [Range<Int>] = []
        var start = 0
        while start < units.count {
            var end = min(units.count, start + size)
            if end < units.count {
                if let line = units[(start + size / 2)..<end].lastIndex(of: 0x0A) {
                    end = line + 1
                } else if UTF16.isTrailSurrogate(units[end]) {
                    end -= 1
                }
            }
            pages.append(start..<end)
            start = end
        }
        return pages.isEmpty ? [0..<0] : pages
    }
}

extension AskScope {
    /// Look In narrowed to one kind for a read tool, or nil when that kind is outside it (add-agent-tools D5). A
    /// choice of folders allows notes in those folders only.
    public func narrowed(to kind: Kind) -> AskScope? {
        if kinds.contains(kind) { return AskScope(shipped: [kind]) }
        guard kind == .notes, shipped.contains(.notes), !items.isEmpty else { return nil }
        var scope = AskScope(shipped: shipped)
        for item in items { scope.choose(item: item) }
        return scope
    }

    /// Whether notes in `folderID` are inside Look In.
    public func allowsNote(inFolder folderID: String?) -> Bool {
        kinds.contains(.notes) || (folderID.map { id in items.contains { $0.id == id } } ?? false)
    }
}
