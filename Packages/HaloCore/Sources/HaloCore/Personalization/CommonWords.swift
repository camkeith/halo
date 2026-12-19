/// Which words are common, as a `Sendable` value the passes can read anywhere (add-personalization D5). It holds the
/// lowercased words known not to be common; every other word counts as common, so a word nobody looked up makes snap
/// refuse more, never less. The live answers come from `SpellCheckerCommonWords` in HaloPlatform.
public struct CommonWords: Sendable, Equatable {
    /// Lowercased words known not to be common.
    public let notCommon: Set<String>
    /// Those of them that are words all the same when written with a capital ("monday"), lowercased.
    public let capitalized: Set<String>
    /// Lowercased words a fuzzy match never replaces, though they are not common: the dictation language's weekdays and
    /// months, and in German every word known with a capital. Only an exact spelling or an alias does.
    public let kept: Set<String>

    public init(notCommon: Set<String> = [], capitalized: Set<String> = [], kept: Set<String> = []) {
        self.notCommon = Set(notCommon.map { $0.lowercased() })
        self.capitalized = Set(capitalized.map { $0.lowercased() })
        self.kept = Set(kept.map { $0.lowercased() })
    }

    /// True for every word not known to be uncommon. Case is ignored.
    public func isCommon(_ word: String) -> Bool {
        !notCommon.contains(word.lowercased())
    }

    /// Common, or a word that is written with a capital: "Monday", "London", "Sean", a German noun. "Teach Halo
    /// your words" never saves one as a spelling by itself.
    public func isEveryday(_ word: String) -> Bool {
        isCommon(word) || capitalized.contains(word.lowercased())
    }

    /// Whether a fuzzy match may replace the word.
    func isReplaceable(_ word: String) -> Bool {
        !isCommon(word) && !kept.contains(word.lowercased())
    }

    /// Both sets of answers.
    public func merging(_ other: CommonWords) -> CommonWords {
        CommonWords(
            notCommon: notCommon.union(other.notCommon), capitalized: capitalized.union(other.capitalized),
            kept: kept.union(other.kept))
    }
}
