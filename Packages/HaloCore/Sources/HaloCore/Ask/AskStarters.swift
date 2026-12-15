import Foundation

/// Landing starters built only from facts about the library (add-ask D8), each one a question the retriever
/// answers with at least one passage. Never model text, never an app name.
public enum AskStarters {
    public static let limit = 3

    public struct Facts: Equatable, Sendable {
        public var yesterdayDictations: Int
        public var thisMorningDictations: Int
        /// A recent dictation's most distinctive word (`distinctiveTerm`), nil when none qualifies.
        public var recentTerm: String?

        public init(yesterdayDictations: Int = 0, thisMorningDictations: Int = 0, recentTerm: String? = nil) {
            self.yesterdayDictations = yesterdayDictations
            self.thisMorningDictations = thisMorningDictations
            self.recentTerm = recentTerm
        }
    }

    public static func starters(_ facts: Facts) -> [String] {
        var starters: [String] = []
        if facts.yesterdayDictations > 0 { starters.append("Summarize yesterday's dictations") }
        if facts.thisMorningDictations > 0 { starters.append("What did I dictate this morning?") }
        if let term = facts.recentTerm, !term.isEmpty { starters.append("What did I say about \(term)?") }
        return Array(starters.prefix(limit))
    }

    /// The word of `text` that is most frequent there and rarest in `background` (other recent dictations): at least
    /// five letters, not a stop word or a date word, ties to the first. Nil when no word qualifies.
    public static func distinctiveTerm(in text: String, background: [String]) -> String? {
        let words = AskQueryTerms.tokens(text).filter {
            $0.count >= 5 && $0.allSatisfy(\.isLetter) && !AskQueryTerms.stopWords.contains($0)
                && !AskQueryTerms.dateWords.contains($0)
        }
        guard !words.isEmpty else { return nil }
        let others = background.map { Set(AskQueryTerms.tokens($0)) }
        var counts: [String: Int] = [:]
        for word in words { counts[word, default: 0] += 1 }
        var best: (word: String, score: Double)?
        for word in words where best?.word != word {
            let spread = others.filter { $0.contains(word) }.count
            let score = Double(counts[word] ?? 0) / Double(1 + spread)
            if score > (best?.score ?? 0) { best = (word, score) }
        }
        return best?.word
    }
}
