import Foundation

/// One short title, from the model's answer to the item's own words (add-notes-ai D14, D15). Pure: it builds the
/// request, cleans the reply and checks it. The app's coordinator decides when to ask and writes the result down.
///
/// A refused answer is not shown. The item then keeps showing its own words, which the lists already draw from the
/// item's text, and the refusal is stored so the same answer is not asked for twice (D14). `fallback` is those first
/// words, for a caller that has no row of its own to fall back to.
public enum ItemTitler {
    public enum Outcome: Equatable, Sendable {
        case accepted(String)
        case refused(ItemTitleCheck.Problem)

        public var title: String? { if case .accepted(let title) = self { title } else { nil } }
        public var problem: ItemTitleCheck.Problem? { if case .refused(let problem) = self { problem } else { nil } }
    }

    /// Whether an item of this kind is worth a title at all (D15). A dictation shorter than this already fits its
    /// row, so Halo leaves it alone.
    public static let shortestSource = 40

    public static func isWorthTitling(_ source: String) -> Bool {
        source.trimmingCharacters(in: .whitespacesAndNewlines).count > shortestSource
    }

    /// The request for one item.
    public static func request(kind: ItemTitleKind, source: String, id: UUID = UUID()) -> LLMRequest {
        LLMRequest(
            id: id, role: .notes, messages: ItemTitlePrompt.messages(kind: kind, source: source),
            maxTokens: ItemTitlePrompt.maximumTokens)
    }

    /// The model's answer, cleaned and checked against the words it was given.
    public static func resolve(reply: String, source: String) -> Outcome {
        let cleaned = ItemTitleCheck.clean(firstLine(reply))
        if let problem = ItemTitleCheck.check(cleaned, source: source) { return .refused(problem) }
        return .accepted(cleaned)
    }

    /// The item's own first words, at most 48 characters, ending on a word. What a row shows when no title stands.
    public static func fallback(_ source: String) -> String {
        let text = source.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard text.count > ItemTitleCheck.maximumCharacters else { return text }
        let head = text.prefix(ItemTitleCheck.maximumCharacters)
        guard let space = head.lastIndex(where: \.isWhitespace) else { return String(head) }
        return String(head[head.startIndex..<space])
    }

    /// A model that writes a line of its own before the title: take the first line that holds a letter or a number.
    private static func firstLine(_ reply: String) -> String {
        for line in reply.split(whereSeparator: \.isNewline) where line.contains(where: { $0.isLetter || $0.isNumber })
        {
            return String(line)
        }
        return reply
    }
}
