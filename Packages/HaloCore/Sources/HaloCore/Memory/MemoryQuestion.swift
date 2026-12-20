import Foundation

/// Decides whether a memory clearly matches a question, from words alone (add-agent-memory D5): it holds every main word
/// of the question, or at least two of them and every name in it. The rule is frozen until the held-out
/// measurement (task 1.12).
public struct MemoryQuestion: Sendable {
    private var terms: [AskQuery.Term]
    private let names: Set<String>
    /// April, May, June, August and Jan are also people. The memory must hold such a name, and it does not count as a shared word,
    /// so it can only take a match away.
    private let people: Set<String>
    /// About another day, or about a change. Only such a question reads memories that ended.
    public let isAboutPast: Bool

    public init(_ question: String, query: AskQuery) {
        // A time, and a word that only asks for a change, are not what a memory is about.
        terms = query.terms.filter { $0.isPhrase || !Self.isTime($0.text) && !Self.changeWords.contains($0.text) }
        people = Self.peopleNamedLikeMonths(question)
        var names: Set<String> = []
        // A capital at the start of a sentence says nothing.
        for match in question.matches(of: /\b\p{Lu}[\p{L}\p{N}'\u{2019}]*/) {
            let before = question[..<match.range.lowerBound].last { !$0.isWhitespace }
            guard let before, !".?!:\"\u{201C}".contains(before), let name = AskQueryTerms.tokens(String(match.0)).first
            else { continue }
            if terms.contains(where: { $0.text == name }) {
                names.insert(name)
            } else if name.count == 2, name.allSatisfy(\.isLetter), !AskQueryTerms.stopWords.contains(name) {
                // Too short to search for, and still a name that the memory must hold: "Jo", "UK".
                names.insert(name)
                terms.append(AskQuery.Term(text: name))
            }
        }
        self.names = names
        isAboutPast =
            query.includesEarlierVersions || query.range != nil || query.searchesEveryDate
            || question.contains(
                /(?i)\b(was|were|used\s+to|before|previous\w*|former\w*|earlier|originally|old|history|chang\w+|change|switch\w*|since\s+when)\b/
            )
    }

    /// How many main words the memory holds, or nil when it does not clearly match.
    public func matches(_ words: String) -> Int? {
        let held = AskQueryTerms.tokens(words).map(Self.folded)
        let found = terms.filter { term in
            if term.isPhrase {
                return (" " + held.joined(separator: " ") + " ").contains(
                    " " + AskQueryTerms.tokens(term.text).map(Self.folded).joined(separator: " ") + " ")
            }
            let (text, prefix) = (Self.folded(term.text), term.prefix.map(Self.folded))
            return held.contains { $0 == text || prefix.map($0.hasPrefix) == true }
        }
        guard !found.isEmpty, names.isSubset(of: found.map(\.text)), people.isSubset(of: held) else { return nil }
        return found.count == terms.count || found.count >= 2 ? found.count : nil
    }

    /// For each main word, what the letters of a matching memory hold when it has that word. A memory without this for
    /// two of them, or for all when there are fewer, cannot match, so the library need not read it. Only `matches`
    /// decides.
    public var parts: [[String]] {
        terms.map { term in
            if term.isPhrase { return AskQueryTerms.tokens(term.text).prefix(1).map(Self.folded) }
            let (text, prefix) = (Self.folded(term.text), term.prefix.map(Self.folded))
            return prefix.map { text.hasPrefix($0) ? [$0] : [text, $0] } ?? [text]
        }
    }

    private static let changeWords: Set<String> = ["change", "changed", "changes", "switch", "switched", "old", "new"]
    private static let months: Set<String> = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "en_US_POSIX")
        return Set((calendar.monthSymbols + calendar.shortMonthSymbols).map { $0.lowercased() })
    }()

    private static func isTime(_ word: String) -> Bool {
        months.contains(word) || AskQueryTerms.dateWords.contains(word) || word.wholeMatch(of: /(19|20)\d\d/) != nil
    }

    private static let peopleMonths: Set<String> = ["april", "may", "june", "august", "jan"]

    /// "June" in "Does June like tea?", and not in "before June", "the end of May", "June 3" or "June 2026". "May I" is a
    /// verb. A word that stands before people as often, such as "to" or "for", says nothing about a date.
    private static func peopleNamedLikeMonths(_ question: String) -> Set<String> {
        var people: Set<String> = []
        for match in question.matches(of: /\b\p{Lu}\p{L}+(['\u{2019}]s)?/) {
            guard let word = AskQueryTerms.tokens(String(match.0)).first, peopleMonths.contains(word) else { continue }
            let before = question[..<match.range.lowerBound]
            let after = question[match.range.upperBound...]
            let isDate =
                before.contains(
                    /(?i)(\b(in|on|since|until|till|during|before|after|by|from|through|around|between|the|every|past|last|next|this|early|late|mid|(up|prior) to|(start|beginning|middle|end|week|half|rest|as) of|(january|february|march|april|may|june|july|august|september|october|november|december),? (and|or|to|through))|\d(st|nd|rd|th)?( of)?)[\s\-]+$/
                )
                || after.contains(/^\.?,?\s+\d/)
            let isVerb = word == "may" && !before.contains(where: { !$0.isWhitespace })
            // "in June's office" names a person.
            if match.1 != nil || !isDate && !isVerb { people.insert(word) }
        }
        return people
    }

    private static func folded(_ word: String) -> String {
        word.folding(options: .diacriticInsensitive, locale: nil)
    }
}
