/// Which words are common, as a `Sendable` value the passes can read anywhere (add-personalization D5). It holds the
/// lowercased words known not to be common; every other word counts as common, so a word nobody looked up makes snap
/// refuse more, never less. The live answers come from `SpellCheckerCommonWords` in HaloPlatform.
public struct CommonWords: Sendable, Equatable {
    /// Lowercased words known not to be common.
    public let notCommon: Set<String>

    public init(notCommon: Set<String> = []) {
        self.notCommon = Set(notCommon.map { $0.lowercased() })
    }

    /// True for every word not known to be uncommon. Case is ignored.
    public func isCommon(_ word: String) -> Bool {
        !notCommon.contains(word.lowercased())
    }

    /// Both sets of answers.
    public func merging(_ other: CommonWords) -> CommonWords {
        CommonWords(notCommon: notCommon.union(other.notCommon))
    }
}
