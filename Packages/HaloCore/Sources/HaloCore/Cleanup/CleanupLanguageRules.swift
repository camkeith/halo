/// The rule pass's data, one table per language (add-dictation-cleanup D3), so each language can be checked line by
/// line against gap-multilingual-v1-scope Q2. Behavior lives in `CleanupRules`.
struct CleanupLanguageRules: Sendable {
    /// Which D3 steps run: `full` all six, `generic` steps 1, 3 and 6, `noSpace` only step 6 with the no-space rule.
    enum Coverage: Sendable { case full, generic, noSpace }

    /// What a spoken punctuation phrase becomes.
    enum Mark: Sendable, Equatable {
        /// A mark attached to the word before it. `clauseEnd` marks ("period", "full stop") convert only at a clause
        /// end; `comma` marks never convert between two number words.
        case punctuation(String, clauseEnd: Bool, comma: Bool)
        case newLine
        case newParagraph

        var isLine: Bool { self == .newLine || self == .newParagraph }
    }

    struct Phrase: Sendable {
        let words: [String]
        let mark: Mark
    }

    struct FillerPatterns: Sendable {
        private let patternsByInitial: [Character?: [[Character]]]

        init(_ patterns: [String]) {
            var indexed: [Character?: [[Character]]] = [:]
            for pattern in patterns.map(Array.init) {
                var initialCharacters: Set<Character?> = []
                var position = 0
                while position < pattern.count {
                    initialCharacters.insert(pattern[position])
                    if position + 1 == pattern.count || pattern[position + 1] != "?" { break }
                    position += 2
                }
                if position == pattern.count { initialCharacters.insert(nil) }
                for initial in initialCharacters { indexed[initial, default: []].append(pattern) }
            }
            patternsByInitial = indexed
        }

        func contains(_ word: String) -> Bool {
            guard let patterns = patternsByInitial[word.first] else { return false }
            let characters = Array(word)
            return patterns.contains { CleanupLanguageRules.matches(characters, pattern: $0) }
        }
    }

    let coverage: Coverage
    /// Filled-pause patterns, whole words, lowercased. `+` repeats the letter before it, `?` makes it optional.
    var fillers = FillerPatterns([])
    /// Words that are fillers only when followed by a comma or by another filler (es "este").
    var conditionalFillers: [String] = []
    /// The multi-word retraction cue ("scratch that").
    var retraction: [String] = []
    /// Words after the cue that make it ordinary speech ("scratch that itch").
    var retractionExceptNext: [String] = []
    /// Spoken punctuation by first word, longest phrase first within each group.
    var phrasesByFirstWord: [String: [Phrase]] = [:]
    /// Words after which a phrase is a noun, never punctuation ("the period", "das Komma").
    var articles: [String] = []
    /// Number words for the comma guard ("drei Komma fünf").
    var numberWords: [String] = []
    /// One-word repeats that are grammatical ("that that", "had had").
    var keepRepeats: [String] = []
    /// Spoken email and URL words.
    var atWords: [String] = ["at"]
    var dotWords: [String] = []
    var underscoreWords: [String] = ["underscore"]
    var dashWords: [String] = []
    /// Words that, right before an at-word, mean the at-word is a preposition ("look at google dot com").
    var notLocalPart: [String] = []

    /// Whether a span without an at-word may end in `domain`: never when the domain word is one of the language's
    /// articles or prepositions ("point de vue", "ponto de interrogação", "punt de").
    func allowsBareDomain(_ domain: String) -> Bool { !articles.contains(domain) }

    /// Top-level domain words that end a spoken email or URL span.
    static let domainWords: Set<String> = [
        "com", "org", "net", "io", "dev", "app", "ai", "co", "uk", "us", "de", "fr", "es", "pt", "it", "nl", "eu",
        "ch", "at", "be", "ca", "edu", "gov", "me", "info", "biz", "tv", "pl", "se", "dk", "no", "fi",
    ]

    static func rules(for language: DictationLanguage) -> CleanupLanguageRules {
        switch language {
        case .en: english
        case .de: german
        case .fr: french
        case .es: spanish
        case .pt: portuguese
        case .it: italian
        case .nl: dutch
        case .ja, .zh: CleanupLanguageRules(coverage: .noSpace)
        default: CleanupLanguageRules(coverage: .generic, underscoreWords: [])
        }
    }

    private static func groupPhrases(_ phrases: [Phrase]) -> [String: [Phrase]] {
        Dictionary(grouping: phrases) { $0.words[0] }
    }

    private static func phrase(_ text: String, _ mark: Mark) -> Phrase {
        Phrase(words: text.split(separator: " ").map { String($0) }, mark: mark)
    }

    private static func mark(_ value: String, clauseEnd: Bool = false, comma: Bool = false) -> Mark {
        .punctuation(value, clauseEnd: clauseEnd, comma: comma)
    }

    static let english = CleanupLanguageRules(
        coverage: .full,
        fillers: FillerPatterns(["um+", "uh+", "uhm", "erm", "er", "hmm+", "mm+", "ah"]),
        retraction: ["scratch", "that"],
        retractionExceptNext: ["itch", "off", "out", "surface", "record"],
        phrasesByFirstWord: groupPhrases([
            phrase("exclamation point", mark("!")),
            phrase("exclamation mark", mark("!")),
            phrase("question mark", mark("?")),
            phrase("new paragraph", .newParagraph),
            phrase("full stop", mark(".", clauseEnd: true)),
            phrase("new line", .newLine),
            phrase("next line", .newLine),
            phrase("line break", .newLine),
            phrase("semicolon", mark(";")),
            phrase("period", mark(".", clauseEnd: true)),
            phrase("comma", mark(",", comma: true)),
            phrase("colon", mark(":")),
        ]),
        articles: ["the", "a", "an", "of"],
        numberWords: [
            "zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "eleven", "twelve",
            "twenty", "thirty", "forty", "fifty", "hundred", "thousand", "million",
        ],
        keepRepeats: ["that", "had"],
        dotWords: ["dot"],
        dashWords: ["dash", "hyphen"],
        notLocalPart: [
            "look", "looking", "looked", "be", "is", "are", "was", "were", "me", "us", "him", "her", "them", "it",
            "meet", "arrive", "stay", "stop", "here", "there", "home", "work", "you", "go",
        ])

    static let german = CleanupLanguageRules(
        coverage: .full,
        fillers: FillerPatterns(["äh+m?", "öh+m?", "hm+"]),
        retraction: ["streich", "das"],
        phrasesByFirstWord: groupPhrases([
            phrase("neuer absatz", .newParagraph),
            phrase("neue zeile", .newLine),
            phrase("ausrufezeichen", mark("!")),
            phrase("fragezeichen", mark("?")),
            phrase("doppelpunkt", mark(":")),
            phrase("semikolon", mark(";")),
            phrase("komma", mark(",", comma: true)),
        ]),
        articles: ["der", "die", "das", "den", "dem", "des", "ein", "eine", "einen", "einem", "einer", "eines"],
        numberWords: [
            "null", "eins", "zwei", "drei", "vier", "fünf", "sechs", "sieben", "acht", "neun", "zehn", "elf", "zwölf",
            "zwanzig", "dreißig", "vierzig", "fünfzig", "hundert", "tausend",
        ],
        dotWords: ["punkt"])

    static let french = CleanupLanguageRules(
        coverage: .full,
        fillers: FillerPatterns(["euh+", "heu+", "hum+", "bah"]),
        retraction: ["efface", "ça"],
        phrasesByFirstWord: groupPhrases([
            phrase("point d'interrogation", mark("?")),
            phrase("point d'exclamation", mark("!")),
            phrase("nouveau paragraphe", .newParagraph),
            phrase("nouvelle ligne", .newLine),
            phrase("point-virgule", mark(";")),
            phrase("virgule", mark(",", comma: true)),
        ]),
        articles: ["le", "la", "les", "l'", "un", "une", "des", "du", "de"],
        numberWords: [
            "zéro", "un", "deux", "trois", "quatre", "cinq", "six", "sept", "huit", "neuf", "dix", "vingt", "cent",
            "mille",
        ],
        atWords: ["at", "arobase"],
        dotWords: ["point"])

    static let spanish = CleanupLanguageRules(
        coverage: .full,
        fillers: FillerPatterns(["eh+", "em+"]),
        conditionalFillers: ["este"],
        retraction: ["borra", "eso"],
        phrasesByFirstWord: groupPhrases([
            phrase("signo de interrogación", mark("?")),
            phrase("signo de exclamación", mark("!")),
            phrase("punto y coma", mark(";")),
            phrase("nuevo párrafo", .newParagraph),
            phrase("nueva línea", .newLine),
            phrase("coma", mark(",", comma: true)),
        ]),
        articles: ["el", "la", "los", "las", "un", "una", "unos", "unas", "del", "de"],
        numberWords: [
            "cero", "uno", "dos", "tres", "cuatro", "cinco", "seis", "siete", "ocho", "nueve", "diez", "veinte",
            "cien", "mil",
        ],
        atWords: ["at", "arroba"],
        dotWords: ["punto"])

    static let portuguese = CleanupLanguageRules(
        coverage: .full,
        fillers: FillerPatterns(["hã+", "éh+", "ahn", "hum+"]),
        retraction: ["apaga", "isso"],
        phrasesByFirstWord: groupPhrases([
            phrase("ponto de interrogação", mark("?")),
            phrase("ponto de exclamação", mark("!")),
            phrase("ponto e vírgula", mark(";")),
            phrase("novo parágrafo", .newParagraph),
            phrase("nova linha", .newLine),
            phrase("vírgula", mark(",", comma: true)),
        ]),
        articles: ["o", "a", "os", "as", "um", "uma", "uns", "umas", "do", "da", "dos", "das", "de"],
        numberWords: [
            "zero", "um", "dois", "três", "quatro", "cinco", "seis", "sete", "oito", "nove", "dez", "vinte", "cem",
            "mil",
        ],
        atWords: ["at", "arroba"],
        dotWords: ["ponto"])

    static let italian = CleanupLanguageRules(
        coverage: .full,
        fillers: FillerPatterns(["ehm+", "uhm+", "ehh+"]),
        retraction: ["cancella", "quello"],
        phrasesByFirstWord: groupPhrases([
            phrase("punto e virgola", mark(";")),
            phrase("punto interrogativo", mark("?")),
            phrase("punto esclamativo", mark("!")),
            phrase("nuovo paragrafo", .newParagraph),
            phrase("nuova riga", .newLine),
            phrase("virgola", mark(",", comma: true)),
        ]),
        articles: ["il", "lo", "la", "i", "gli", "le", "un", "uno", "una", "del", "della", "dei", "di"],
        numberWords: [
            "zero", "uno", "due", "tre", "quattro", "cinque", "sei", "sette", "otto", "nove", "dieci", "venti",
            "cento", "mille",
        ],
        atWords: ["at", "chiocciola"],
        dotWords: ["punto"])

    static let dutch = CleanupLanguageRules(
        coverage: .full,
        fillers: FillerPatterns(["uh+", "uhm+", "ehm+", "hm+"]),
        retraction: ["schrap", "dat"],
        phrasesByFirstWord: groupPhrases([
            phrase("dubbele punt", mark(":")),
            phrase("nieuwe alinea", .newParagraph),
            phrase("nieuwe regel", .newLine),
            phrase("uitroepteken", mark("!")),
            phrase("vraagteken", mark("?")),
            phrase("puntkomma", mark(";")),
            phrase("komma", mark(",", comma: true)),
        ]),
        articles: ["de", "het", "een", "van"],
        numberWords: [
            "nul", "een", "twee", "drie", "vier", "vijf", "zes", "zeven", "acht", "negen", "tien", "twintig",
            "honderd", "duizend",
        ],
        atWords: ["at", "apenstaartje"],
        dotWords: ["punt"])

    /// Whether `word` (lowercased) matches one of the filler patterns.
    func isFiller(_ word: String) -> Bool {
        fillers.contains(word)
    }

    /// A tiny matcher for the filler patterns: a letter, optionally followed by `+` (one or more) or `?` (optional).
    static func matches(_ word: [Character], pattern: [Character]) -> Bool {
        guard let letter = pattern.first else { return word.isEmpty }
        let quantifier = pattern.count > 1 && (pattern[1] == "+" || pattern[1] == "?") ? pattern[1] : nil
        if quantifier != "?", word.first != letter { return false }
        let rest = Array(pattern.dropFirst(quantifier == nil ? 1 : 2))
        switch quantifier {
        case "+":
            var index = 0
            while index < word.count, word[index] == letter {
                index += 1
                if matches(Array(word[index...]), pattern: rest) { return true }
            }
            return false
        case "?":
            if word.first == letter, matches(Array(word.dropFirst()), pattern: rest) { return true }
            return matches(word, pattern: rest)
        default:
            return word.first == letter && matches(Array(word.dropFirst()), pattern: rest)
        }
    }
}
