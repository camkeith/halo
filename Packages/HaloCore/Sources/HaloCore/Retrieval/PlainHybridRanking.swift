import Foundation

/// The plain ranking that every retrieval addition is measured against (gate G1, add-context-retrieval), read from
/// `Evals/brain/plain-hybrid-ranking-v1.json`: words and vectors joined by reciprocal rank, and newer a little better.
/// It is frozen, so a file that asks for any other rule does not decode. The app never ranks with it; Ask uses
/// `PassageFusion`.
public struct PlainHybridRanking: Decodable, Equatable, Sendable {
    public let lexicalCutoff: Int
    public let semanticCutoff: Int
    public let rrfConstant: Double
    public let recencyBoost: Double
    public let recencyDecayDays: Double

    private enum CodingKeys: String, CodingKey {
        case version, passageMembership, lexicalScorer, tieBreak, lexicalCutoff, semanticCutoff, rankStartsAt
        case rrfConstant, missingListContribution, recencyBoost, recencyDecayDays, recencyUnboundedOnly, mmr
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        func require<Value: Decodable & Equatable>(_ value: Value, for key: CodingKeys) throws {
            guard try values.decode(Value.self, forKey: key) == value else {
                throw DecodingError.dataCorruptedError(
                    forKey: key, in: values, debugDescription: "The frozen comparator has another rule here.")
            }
        }
        try require(1, for: .version)
        try require("current-only", for: .passageMembership)
        try require("fts5-bm25-ascending", for: .lexicalScorer)
        try require("stable-passage-id-ascending", for: .tieBreak)
        try require(1, for: .rankStartsAt)
        try require(0, for: .missingListContribution)
        try require(true, for: .recencyUnboundedOnly)
        try require(false, for: .mmr)
        lexicalCutoff = try values.decode(Int.self, forKey: .lexicalCutoff)
        semanticCutoff = try values.decode(Int.self, forKey: .semanticCutoff)
        rrfConstant = try values.decode(Double.self, forKey: .rrfConstant)
        recencyBoost = try values.decode(Double.self, forKey: .recencyBoost)
        recencyDecayDays = try values.decode(Double.self, forKey: .recencyDecayDays)
    }

    /// Best first. `words` and `meaning` are passage IDs, best first and each once. `age` is asked only when no time
    /// bounds the search.
    public func ranked<ID: Hashable & Comparable>(
        words: [ID], meaning: [ID], isBounded: Bool, age: (ID) -> TimeInterval
    ) -> [(id: ID, score: Double)] {
        var scores: [ID: Double] = [:]
        for list in [words.prefix(lexicalCutoff), meaning.prefix(semanticCutoff)] {
            for (index, id) in list.enumerated() { scores[id, default: 0] += 1 / (rrfConstant + Double(index + 1)) }
        }
        return scores.map { id, score in
            let recency =
                isBounded ? 0 : recencyBoost * exp(-max(0, age(id)) / 86_400 / recencyDecayDays)
            return (id, score * (1 + recency))
        }.sorted { ($0.score, $1.id) > ($1.score, $0.id) }
    }
}
