/// One thing to read aloud in "Teach Halo your words": a sentence with one or two of the person's words in it, or a
/// word on its own (add-word-calibration D4).
public struct CalibrationPrompt: Sendable, Equatable {
    public enum Piece: Sendable, Equatable {
        /// The sentence's fixed words.
        case text(String)
        /// One of the person's words.
        case word(String)
    }

    public let pieces: [Piece]

    public init(_ pieces: [Piece]) {
        self.pieces = pieces
    }

    /// The person's words, in reading order.
    public var words: [String] {
        pieces.compactMap { if case .word(let word) = $0 { word } else { nil } }
    }

    /// The whole prompt as text.
    public var text: String {
        pieces.map { piece in
            switch piece {
            case .text(let text), .word(let text): text
            }
        }.joined()
    }

    /// Whether this is a word on its own.
    public var isWordAlone: Bool { pieces.count == 1 && words.count == 1 }
}

/// The fixed sentences of "Teach Halo your words" (add-word-calibration D4). They treat the word as something on a
/// list or in notes, so they read naturally for a person, a company or a thing. A slot is never first or last, and
/// its neighbors are not words with a common homophone ("to", "for").
public enum CalibrationPrompts {
    /// The most words one session teaches.
    public static let maximumWords = 5

    private struct Templates {
        let singles: [String]
        let pairs: [String]
    }

    /// Whether the language has sentences; every other language says the word alone.
    public static func hasSentences(_ language: DictationLanguage) -> Bool {
        templates(language) != nil
    }

    /// How many words one check reads.
    public static func wordsPerCheck(_ language: DictationLanguage) -> Int {
        hasSentences(language) ? 2 : 1
    }

    /// The learning takes: one word is read twice; more are read once each, two to a sentence, in at least two
    /// sentences. `used` counts the prompts already read, so later takes use other sentences.
    public static func learning(_ words: [String], language: DictationLanguage, used: Int = 0) -> [CalibrationPrompt] {
        guard let only = words.first else { return [] }
        if words.count == 1 { return (0..<2).map { prompt([only], language: language, index: used + $0) } }
        guard hasSentences(language), words.count > 2 else {
            return words.enumerated().map { prompt([$0.element], language: language, index: used + $0.offset) }
        }
        return stride(from: 0, to: words.count, by: 2).enumerated().map { offset, start in
            prompt(Array(words[start..<min(start + 2, words.count)]), language: language, index: used + offset)
        }
    }

    /// The check's prompt for the first `wordsPerCheck` of `words`.
    public static func check(_ words: [String], language: DictationLanguage, used: Int) -> CalibrationPrompt {
        prompt(Array(words.prefix(wordsPerCheck(language))), language: language, index: used)
    }

    private static func prompt(_ words: [String], language: DictationLanguage, index: Int) -> CalibrationPrompt {
        guard let templates = templates(language) else { return CalibrationPrompt(words.map { .word($0) }) }
        let options = words.count == 1 ? templates.singles : templates.pairs
        let fixed = options[index % options.count].split(separator: "@", omittingEmptySubsequences: false)
        var pieces: [CalibrationPrompt.Piece] = []
        for (offset, text) in fixed.enumerated() {
            pieces.append(.text(String(text)))
            if offset < words.count { pieces.append(.word(words[offset])) }
        }
        return CalibrationPrompt(pieces)
    }

    /// `@` marks a slot.
    private static func templates(_ language: DictationLanguage) -> Templates? {
        switch language {
        case .en:
            Templates(
                singles: [
                    "Please put @ on the list today.", "I was reading about @ this morning.",
                    "Can you find @ in my notes?", "We talked about @ after lunch.",
                ],
                pairs: [
                    "Please put @ and then @ on the list.", "I was reading about @ and then @ this morning.",
                    "Can you find @ and also @ in my notes?",
                ])
        case .de:
            Templates(
                singles: [
                    "Bitte setz @ heute auf die Liste.", "Ich habe @ gestern in den Notizen gesehen.",
                    "Kannst du @ in meinen Notizen finden?", "Das Wort @ steht auf der Liste.",
                ],
                pairs: [
                    "Bitte setz @ und dann @ auf die Liste.", "Ich habe @ und auch @ in den Notizen gesehen.",
                    "Kannst du @ und auch @ in meinen Notizen finden?",
                ])
        case .fr:
            Templates(
                singles: [
                    "Merci de noter @ sur la liste.", "Ce matin, j'ai lu @ dans mes notes.",
                    "Peux-tu chercher @ dans mes notes ?", "Le mot @ est sur la liste.",
                ],
                pairs: [
                    "Merci de noter @ et puis @ sur la liste.", "Ce matin, j'ai lu @ et puis @ dans mes notes.",
                    "Peux-tu chercher @ et aussi @ dans mes notes ?",
                ])
        case .es:
            Templates(
                singles: [
                    "Por favor, apunta @ en la lista.", "Esta mañana leí @ en mis notas.",
                    "¿Puedes escribir @ en mis notas?", "La palabra @ está en la lista.",
                ],
                pairs: [
                    "Por favor, apunta @ y luego @ en la lista.", "Esta mañana leí @ y también @ en mis notas.",
                    "¿Puedes escribir @ y después @ en mis notas?",
                ])
        case .pt:
            Templates(
                singles: [
                    "Por favor, anote @ na lista.", "Hoje de manhã li @ nas minhas notas.",
                    "Pode escrever @ nas minhas notas?", "A palavra @ está na lista.",
                ],
                pairs: [
                    "Por favor, anote @ e depois @ na lista.", "Hoje de manhã li @ e também @ nas minhas notas.",
                    "Pode escrever @ e depois @ nas minhas notas?",
                ])
        case .it:
            Templates(
                singles: [
                    "Per favore, scrivi @ nella lista.", "Stamattina ho letto @ nelle mie note.",
                    "Puoi cercare @ nelle mie note?", "La parola @ si trova nella lista.",
                ],
                pairs: [
                    "Per favore, scrivi @ e poi @ nella lista.", "Stamattina ho letto @ e anche @ nelle mie note.",
                    "Puoi cercare @ e anche @ nelle mie note?",
                ])
        case .nl:
            Templates(
                singles: [
                    "Zet @ vandaag op de lijst.", "Vanochtend las ik @ in mijn notities.",
                    "Kun je @ in mijn notities zoeken?", "Het woord @ staat op de lijst.",
                ],
                pairs: [
                    "Zet @ en daarna @ op de lijst.", "Vanochtend las ik @ en ook @ in mijn notities.",
                    "Kun je @ en ook @ in mijn notities zoeken?",
                ])
        default:
            nil
        }
    }
}
