import Foundation

/// What `offer_to_remember` puts on a card (add-agent-tools D10): a part of the owner's message, in UTF-16 units. The step
/// keeps the range and not the words, so forgetting the message empties the card too.
public struct AgentRememberOffer: Codable, Equatable, Sendable {
    public var start: Int
    public var end: Int

    public init(_ range: Range<Int>) {
        (start, end) = (range.lowerBound, range.upperBound)
    }

    public var range: Range<Int> { start..<max(start, end) }

    /// The step's `arguments`, or nil for ones that do not fit the message any more. A forgotten message loses its words
    /// and their marks, so no part of what stands there instead is the owner's.
    public init?(arguments: String?, in message: AskInput) {
        guard let arguments, let read = try? JSONDecoder().decode(Self.self, from: Data(arguments.utf8)),
            read.start >= 0, read.start < read.end, read.end <= message.text.utf16.count,
            message.origins.areOwn(in: read.start..<read.end)
        else { return nil }
        self = read
    }

    public func encoded() throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return String(decoding: try encoder.encode(self), as: UTF8.self)
    }

    /// Finds `words` in the message, where the owner typed or dictated all of them. Case does not count, and a word is
    /// whole. The model's own words, pasted ones and what Memory never keeps give an error and no card. A message that
    /// asks to remember something has its own card already.
    public static func read(_ words: String, in message: AskInput) throws(AgentCallError) -> AgentRememberOffer {
        let words = words.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty else { throw AgentCallError("words is empty") }
        guard MemoryPlan.read(message) == nil else {
            throw AgentCallError("this message has a card for Memory already, so no second one was made")
        }
        guard words.unicodeScalars.count <= MemoryLimits.characters else {
            throw AgentCallError("that is too long for Memory. Offer one sentence")
        }
        guard let range = own(words, in: message) else {
            throw AgentCallError(
                "the owner did not type or dictate those words in this message, so no card was made. Give their own words"
            )
        }
        guard MemoryRefusal.certainSecret(in: message.text) ?? MemoryRefusal.check(words) == nil else {
            throw AgentCallError("Halo does not keep that in Memory, so no card was made")
        }
        return AgentRememberOffer(range)
    }

    private static func own(_ words: String, in message: AskInput) -> Range<Int>? {
        let text = message.text as NSString
        var from = 0
        while from < text.length {
            let found = text.range(
                of: words, options: [.caseInsensitive], range: NSRange(location: from, length: text.length - from))
            guard let range = Range(found) else { return nil }
            if message.origins.areOwn(in: range), isWhole(range, in: text) { return range }
            from = range.lowerBound + 1
        }
        return nil
    }

    private static func isWhole(_ range: Range<Int>, in text: NSString) -> Bool {
        func isLetter(at index: Int) -> Bool {
            guard index >= 0, index < text.length else { return false }
            let character = text.substring(with: text.rangeOfComposedCharacterSequence(at: index)).first
            return character.map { ($0.isLetter || $0.isNumber) && !AgentOwnWords.runsOn($0) } ?? false
        }
        return !(isLetter(at: range.lowerBound - 1) && isLetter(at: range.lowerBound))
            && !(isLetter(at: range.upperBound) && isLetter(at: range.upperBound - 1))
    }

    /// The card of the offer, as a message that asks to remember these words has it.
    public func plan(in message: AskInput) -> MemoryPlan {
        let words = (message.text as NSString).substring(with: NSRange(range))
        let isOwn = message.origins.areOwn(in: range)
        return .card(
            .init(
                words: range, isWholeMessage: false, isOwn: isOwn,
                isAboutAnswers: isOwn && MemoryCommand.isAboutAnswers(words), caution: MemoryRefusal.caution(words)))
    }
}
