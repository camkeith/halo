import Foundation

/// Reciprocal rank fusion of word search and search by meaning (add-context-retrieval D6).
public enum PassageFusion {
    static let rankOffset = 60.0
    /// About one place near the top of the list. The larger boost first planned buried better answers.
    static let recencyWeight = 0.02
    static let recencyDays = 30.0

    /// `wordRank` and `meaningRank` start at 1; nil when that search did not return the passage.
    /// `coverage` is the share of the question's terms the passage contains: a passage that shares one common word
    /// with the question counts for less than one that contains all of it.
    public static func score(wordRank: Int?, coverage: Double, meaningRank: Int?, age: TimeInterval?) -> Double {
        let words = wordRank.map { coverage / (rankOffset + Double($0)) } ?? 0
        let meaning = meaningRank.map { 1 / (rankOffset + Double($0)) } ?? 0
        let recency = age.map { recencyWeight * exp(-max(0, $0) / 86_400 / recencyDays) } ?? 0
        return (words + meaning) * (1 + recency)
    }

    /// Whether two excerpts of one item show the same place: the middle half of the shorter is inside the longer.
    public static func isSamePassage(_ a: String, _ b: String) -> Bool {
        let (short, long) = a.count <= b.count ? (a, b) : (b, a)
        let quarter = short.count / 4
        return long.contains(short.dropFirst(quarter).dropLast(quarter))
    }

    public static func coverage(of terms: [AskQuery.Term], in text: String) -> Double {
        guard !terms.isEmpty else { return 0 }
        let found = terms.filter { !AskPassages.matches(in: text, terms: [$0]).isEmpty }.count
        return Double(found) / Double(terms.count)
    }
}
