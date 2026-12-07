import Foundation

/// Fits the cleaned text to the characters around the caret (add-dictation-cleanup D5): the leading space, the first
/// letter and the trailing punctuation, with the language variants of gap-multilingual-v1-scope Q4.
/// Rules-only apps never reach it: they get no caret read, so their text stays as cleaned (review finding 5).
public enum CasingPass {
    /// `protected` holds the `TermFold.key` of every glossary word (`Glossary.casingWords`): such a word is never
    /// lowercased (add-personalization D7).
    public static func apply(
        _ text: String, context: CaretContext?, language: DictationLanguage, style: CleanupStyle,
        protected: Set<String> = []
    ) -> String {
        guard !text.isEmpty else { return text }
        guard let context else { return language == .fr ? frenchSpacing(text) : text }
        var result = firstLetter(text, before: context.before, language: language, style: style, protected: protected)
        result = trailing(result, after: context.after)
        if language == .fr { result = frenchSpacing(result) }
        if needsLeadingSpace(result, before: context.before, language: language) { result = " " + result }
        return result
    }

    static let openers: Set<Character> = [
        "(", "[", "{", "\u{201C}", "\u{2018}", "\"", "'", "\u{AB}", "\u{BF}", "\u{A1}", "/", "@", "#", "$",
    ]
    /// Insertions that start with these never get a leading space (Arabic and Hindi marks included).
    static let punctuationStarts: Set<Character> = [
        ",", ".", ";", ":", "!", "?", ")", "%", "\u{060C}", "\u{061F}", "\u{061B}", "\u{0964}",
    ]
    static let sentenceEnds: Set<Character> = [".", "!", "?", "\u{2026}", "\u{3002}", "\u{FF01}", "\u{FF1F}"]
    static let openingQuotes: Set<Character> = ["\u{201C}", "\u{2018}", "\"", "'", "\u{AB}"]

    /// Rule 1.
    static func needsLeadingSpace(_ text: String, before: String, language: DictationLanguage) -> Bool {
        guard language != .ja, language != .zh, let last = before.last, let first = text.first else { return false }
        if last.isWhitespace || openers.contains(last) || first.isWhitespace || punctuationStarts.contains(first) {
            return false
        }
        return !CleanupToken.isCJK(last) && !CleanupToken.isCJK(first)
    }

    /// Whether the insertion starts a sentence: an empty field, after a newline, after a sentence end, after an
    /// opening quote that follows one, or after a list bullet.
    static func isSentenceStart(_ before: String) -> Bool {
        let trimmed = before.reversed().drop { $0 == " " || $0 == "\t" || $0 == "\u{A0}" || $0 == "\u{202F}" }
        guard let last = trimmed.first else { return true }
        if last.isNewline || sentenceEnds.contains(last) { return true }
        if openingQuotes.contains(last) {
            let previous = trimmed.dropFirst().drop { $0 == " " }.first
            return previous.map { sentenceEnds.contains($0) || $0.isNewline } ?? true
        }
        let line = String(before.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).last ?? "")
        let marker = line.trimmingCharacters(in: .whitespaces)
        return ["-", "*", "\u{2022}"].contains(marker)
            || (marker.hasSuffix(".") && marker.dropLast().allSatisfy(\.isNumber) && marker.count > 1)
    }

    /// Rule 2.
    static func firstLetter(
        _ text: String, before: String, language: DictationLanguage, style: CleanupStyle, protected: Set<String> = []
    ) -> String {
        guard let start = text.firstIndex(where: { !$0.isWhitespace }), text[start].isLetter else { return text }
        let wordEnd = text[start...].firstIndex(where: \.isWhitespace) ?? text.endIndex
        let word = String(text[start..<wordEnd])
        let core = CleanupToken.strip(word).core
        if isSentenceStart(before) {
            guard style != .veryCasual, !CleanupToken.isIdentifier(core) else { return text }
            if language == .nl, core.hasPrefix("ij") {
                return text.replacingCharacters(in: start..<text.index(start, offsetBy: 2), with: "IJ")
            }
            return text.replacingCharacters(in: start...start, with: text[start].uppercased())
        }
        guard text[start].isUppercase, language != .de, !protected.contains(TermFold.key(core)),
            core.dropFirst().allSatisfy({ !$0.isUppercase }),
            commonStartWords(language).contains(core.lowercased())
        else { return text }
        return text.replacingCharacters(in: start...start, with: text[start].lowercased())
    }

    /// Rule 3.
    static func trailing(_ text: String, after: String) -> String {
        guard let next = after.first(where: { $0 != " " && $0 != "\t" }) else { return text }
        var result = text
        if next.isLowercase || next.isNumber || openers.contains(next) {
            if let last = result.last, ".!?".contains(last) { result.removeLast() }
            if after.first?.isWhitespace != true, result.last?.isWhitespace != true { result += " " }
        } else if ".,;:".contains(next), let last = result.last, ".,;:!?".contains(last) {
            result.removeLast()
        }
        return result
    }

    /// Rule 4: a narrow no-break space before `? ! : ;` and inside `« »`. A colon in a URL or a time is left alone.
    static func frenchSpacing(_ text: String) -> String {
        let narrow: Character = "\u{202F}"
        let characters = Array(text)
        var result: [Character] = []
        var index = 0
        while index < characters.count {
            let character = characters[index]
            let next = index + 1 < characters.count ? characters[index + 1] : nil
            let colon = character == ":" && next != "/" && next?.isNumber != true && result.last?.isNumber != true
            if "?!;\u{BB}".contains(character) || colon {
                if result.last == " " {
                    result[result.count - 1] = narrow
                } else if let last = result.last, !last.isWhitespace, !"?!;:".contains(last) {
                    result.append(narrow)
                }
            }
            result.append(character)
            if character == "\u{AB}", let next, next != narrow, next != "\u{A0}" {
                result.append(narrow)
                if next == " " { index += 1 }
            }
            index += 1
        }
        return String(result)
    }

    static func commonStartWords(_ language: DictationLanguage) -> Set<String> {
        switch language {
        case .en: english
        case .fr: french
        case .es: spanish
        case .pt: portuguese
        case .it: italian
        case .nl: dutch
        default: []
        }
    }

    /// About 150 common English sentence-start words; never names that are also words ("Will", "May", "Mark").
    static let english: Set<String> = [
        "the", "a", "an", "and", "but", "or", "so", "then", "also", "because", "if", "when", "while", "as", "that",
        "this", "these", "those", "there", "here", "it", "its", "it's", "we", "we're", "we'll", "we've", "you",
        "you're", "you'll", "he", "she", "they", "they're", "our", "your", "my", "his", "her", "their", "me", "us",
        "them", "what", "which", "who", "why", "how", "where", "please", "thanks", "thank", "yes", "no", "not",
        "maybe", "just", "now", "today", "tomorrow", "yesterday", "let's", "can", "could", "would", "should",
        "shall", "might", "must", "do", "does", "did", "don't", "is", "are", "was", "were", "be", "been", "have",
        "has", "had", "all", "some", "any", "every", "each", "one", "many", "more", "most", "much", "very", "really",
        "actually", "still", "even", "only", "both", "either", "after", "before", "since", "until", "though",
        "although", "however", "otherwise", "instead", "meanwhile", "anyway", "for", "from", "to", "in", "on", "at",
        "by", "with", "without", "about", "of", "into", "over", "under", "between", "through", "during", "again",
        "once", "first", "next", "finally", "sure", "okay", "ok", "great", "good", "sounds", "looks", "let", "make",
        "send", "check", "see", "go", "get", "take", "put", "add", "call", "ask", "tell", "keep", "try", "use",
        "need", "want", "think", "know", "like", "well", "oh", "hi", "hello", "hey", "sorry", "perhaps",
        "probably", "definitely", "other", "another", "such", "same", "nothing", "everything", "something",
        "anything", "someone", "everyone", "never", "always", "often", "sometimes", "usually", "soon", "later",
        "yet", "already", "almost", "too",
    ]

    static let french: Set<String> = [
        "le", "la", "les", "l'", "un", "une", "des", "du", "de", "et", "mais", "ou", "donc", "que", "qui", "il",
        "elle", "ils", "elles", "nous", "vous", "on", "je", "ce", "cette", "ces", "mon", "ma", "mes", "ton", "ta",
        "son", "sa", "ses", "notre", "votre", "leur", "leurs", "en", "dans", "pour", "avec", "sur", "par", "si",
        "alors", "puis", "aussi",
    ]

    static let spanish: Set<String> = [
        "el", "la", "los", "las", "un", "una", "unos", "unas", "y", "pero", "o", "que", "de", "del", "en", "con",
        "por", "para", "es", "este", "esta", "estos", "estas", "ese", "esa", "mi", "tu", "su", "nos", "se", "lo",
        "le", "yo", "también", "entonces", "si",
    ]

    static let portuguese: Set<String> = [
        "o", "a", "os", "as", "um", "uma", "e", "mas", "ou", "que", "de", "do", "da", "em", "no", "na", "com", "por",
        "para", "eu", "ele", "ela", "nós", "eles", "meu", "minha", "seu", "sua", "este", "esta", "isso", "isto",
        "também", "então", "se",
    ]

    static let italian: Set<String> = [
        "il", "lo", "la", "i", "gli", "le", "un", "uno", "una", "e", "ma", "o", "che", "di", "del", "della", "in",
        "con", "per", "su", "io", "lui", "lei", "noi", "voi", "loro", "mio", "mia", "suo", "sua", "questo",
        "questa", "anche", "allora", "se",
    ]

    static let dutch: Set<String> = [
        "de", "het", "een", "en", "maar", "of", "dat", "die", "dit", "deze", "in", "op", "met", "voor", "van", "ik",
        "je", "jij", "hij", "zij", "we", "wij", "ze", "mijn", "jouw", "zijn", "haar", "ons", "onze", "ook", "dan",
        "als",
    ]
}
