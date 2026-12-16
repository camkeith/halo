/// The cleanup guard's glossary check (add-personalization D7): the cleanup model may re-case or re-space a term,
/// which snap 2 restores, but it may not drop one.
public enum GlossaryLock {
    /// True (trip) when a glossary term whose match fold appears as a span of `input` has no span with that fold in
    /// `output`. Spans are one to three words, as in the snap pass.
    public static func check(input: String, output: String, glossary: Glossary) -> Bool {
        guard !glossary.isEmpty else { return false }
        let terms = Set(glossary.entries.map(\.matchFold).filter { !$0.isEmpty })
        let present = spanFolds(input).intersection(terms)
        guard !present.isEmpty else { return false }
        return !present.isSubset(of: spanFolds(output))
    }

    /// The match folds of every span of one to three words joined only by spaces or hyphens.
    static func spanFolds(_ text: String) -> Set<String> {
        let tokens = SnapTokenizer.tokens(text, mergingLetters: true)
        var folds = Set<String>()
        for start in tokens.indices {
            for end in start..<min(start + 3, tokens.count) {
                if end > start {
                    guard !tokens[end - 1].hasPossessive, SnapTokenizer.joinable(text, tokens[end - 1], tokens[end])
                    else { break }
                }
                let fold = TermFold.match(String(text[tokens[start].range.lowerBound..<tokens[end].base.upperBound]))
                if !fold.isEmpty { folds.insert(fold) }
            }
        }
        return folds
    }
}
