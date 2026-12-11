import Darwin
import Foundation
import HaloCore
import Testing

@Suite struct CleanupRulesTests {
    private func rules(_ text: String, _ language: DictationLanguage = .en, terminal: Bool = false) -> String {
        CleanupRules.apply(text, language: language, terminal: terminal)
    }

    // MARK: Rule sets per language (spec)

    @Test func dutchErIsAWord() {
        #expect(rules("er staat een boek op tafel", .nl) == "er staat een boek op tafel")
    }

    @Test func genericLanguagesKeepTheirWords() {
        #expect(rules("um to jest to jest dobre", .pl) == "um to jest dobre")
    }

    @Test func japaneseGetsNoSpaces() {
        #expect(rules("今日は良い天気ですね。", .ja) == "今日は良い天気ですね。")
        #expect(rules("今日は 良い天気", .ja) == "今日は良い天気")
    }

    // MARK: What the rule pass may change (spec)

    @Test func englishFillersAndRepeats() {
        #expect(rules("um so I was I was thinking we should uh ship it") == "so I was thinking we should ship it")
    }

    @Test func portugueseUmIsAWord() {
        #expect(rules("comprei um livro", .pt) == "comprei um livro")
    }

    @Test func spokenEmailKeptExact() {
        let output = rules("send it to john dot smith at acme dot com period")
        #expect(output.contains("john.smith@acme.com"))
        #expect(output.hasSuffix("."))
        #expect(output == "send it to john.smith@acme.com.")
    }

    @Test func barePointIsNotPunctuation() {
        #expect(rules("de mon point de vue", .fr) == "de mon point de vue")
        #expect(rules("il punto è chiaro", .it) == "il punto è chiaro")
    }

    @Test func colonAndSemicolon() {
        #expect(rules("two things colon apples semicolon pears") == "two things: apples; pears")
    }

    @Test func aNewlineIsNotSentToAShell() {
        let output = rules("git status new line", terminal: true)
        #expect(!output.contains("\n"))
        #expect(output == "git status new line")
        #expect(rules("git status new line", terminal: false) == "git status\n")
    }

    // MARK: Fillers and spoken punctuation per language

    @Test(arguments: [
        (DictationLanguage.en, "uh we ship tomorrow", "we ship tomorrow"),
        (.de, "äh wir treffen uns um drei", "wir treffen uns um drei"),
        (.fr, "euh je pense que oui", "je pense que oui"),
        (.es, "eh vamos mañana", "vamos mañana"),
        (.pt, "hã vamos amanhã", "vamos amanhã"),
        (.it, "ehm andiamo domani", "andiamo domani"),
        (.nl, "uhm we gaan morgen", "we gaan morgen"),
    ])
    func fillerPerLanguage(language: DictationLanguage, input: String, expected: String) {
        #expect(rules(input, language) == expected)
    }

    @Test(arguments: [
        (DictationLanguage.en, "is it ready question mark", "is it ready?"),
        (.de, "hallo Komma wie geht's Fragezeichen", "hallo, wie geht's?"),
        (.fr, "bonjour virgule ça va point d'interrogation", "bonjour, ça va?"),
        (.es, "hola coma qué tal signo de interrogación", "hola, qué tal?"),
        (.pt, "olá vírgula tudo bem ponto de interrogação", "olá, tudo bem?"),
        (.it, "ciao virgola come stai punto interrogativo", "ciao, come stai?"),
        (.nl, "hallo komma kom je ook vraagteken", "hallo, kom je ook?"),
    ])
    func spokenPunctuationPerLanguage(language: DictationLanguage, input: String, expected: String) {
        #expect(rules(input, language) == expected)
    }

    @Test(arguments: [
        (DictationLanguage.en, "note colon buy milk", "note: buy milk"),
        (.en, "first semicolon second", "first; second"),
        (.en, "great exclamation mark", "great!"),
        (.en, "great exclamation point", "great!"),
        (.en, "hello next line world", "hello\nworld"),
        (.en, "hello line break world", "hello\nworld"),
        (.en, "dear Sam new paragraph thanks", "dear Sam\n\nthanks"),
        (.en, "we ship Friday full stop", "we ship Friday."),
        (.en, "yes comma please", "yes, please"),
        (.de, "ja Semikolon nein", "ja; nein"),
        (.de, "super Ausrufezeichen", "super!"),
        (.de, "Liste Doppelpunkt Milch", "Liste: Milch"),
        (.de, "ja Komma bitte", "ja, bitte"),
        (.fr, "oui point-virgule non", "oui; non"),
        (.fr, "super point d'exclamation", "super!"),
        (.fr, "oui virgule merci", "oui, merci"),
        (.es, "sí punto y coma no", "sí; no"),
        (.es, "genial signo de exclamación", "genial!"),
        (.es, "sí coma gracias", "sí, gracias"),
        (.pt, "sim ponto e vírgula não", "sim; não"),
        (.pt, "ótimo ponto de exclamação", "ótimo!"),
        (.pt, "sim vírgula obrigado", "sim, obrigado"),
        (.it, "sì punto e virgola no", "sì; no"),
        (.it, "ottimo punto esclamativo", "ottimo!"),
        (.it, "sì virgola grazie", "sì, grazie"),
        (.nl, "ja puntkomma nee", "ja; nee"),
        (.nl, "geweldig uitroepteken", "geweldig!"),
        (.nl, "lijst dubbele punt melk", "lijst: melk"),
        (.nl, "ja komma graag", "ja, graag"),
    ])
    func eachPhrase(language: DictationLanguage, input: String, expected: String) {
        #expect(rules(input, language) == expected)
    }

    @Test func aCommaWordBetweenNumbersIsANumber() {
        #expect(rules("drei Komma fünf", .de) == "drei Komma fünf")
        #expect(rules("ganamos dos puntos", .es) == "ganamos dos puntos")
    }

    @Test func articleGuard() {
        #expect(rules("the period ends today") == "the period ends today")
        #expect(rules("add a comma here") == "add a comma here")
        #expect(rules("das Komma fehlt", .de) == "das Komma fehlt")
    }

    @Test func periodOnlyAtAClauseEnd() {
        #expect(rules("the trial period ends Friday") == "the trial period ends Friday")
        #expect(rules("we ship Friday period See you then") == "we ship Friday. See you then")
        #expect(rules("we ship Friday period new line thanks") == "we ship Friday.\nthanks")
    }

    @Test func sentenceEndCapitalizesTheNextWord() {
        #expect(rules("ready question mark yes") == "ready? Yes")
    }

    @Test func wordsThatOnlyLookLikeFillers() {
        #expect(rules("er kommt morgen", .de) == "er kommt morgen")
        #expect(rules("er staat een boek op tafel", .nl) == "er staat een boek op tafel")
        #expect(rules("comprei um livro", .pt) == "comprei um livro")
        #expect(rules("um carro", .pt) == "um carro")
    }

    @Test func punctuatedTranscripts() {
        #expect(rules("Um, so we ship it, uh, Friday.") == "So we ship it Friday.")
        #expect(rules("We ship it, um.") == "We ship it.")
        #expect(rules("I was, I was thinking.") == "I was thinking.")
        #expect(rules("The the launch moved.") == "The launch moved.")
        #expect(rules("I know that that works") == "I know that that works")
        #expect(rules("We are done. We are done.") == "We are done. We are done.")
    }

    @Test func commaWrappedFillersLeaveNoOrphanComma() {
        #expect(rules("I was, um, thinking we could, uh, ship it.") == "I was thinking we could ship it.")
        #expect(
            rules("Um, so I think we should, uh, move the review to Thursday.")
                == "So I think we should move the review to Thursday.")
        #expect(rules("we should, uh move") == "we should move")
        #expect(rules("we should, uh, um, move") == "we should move")
        #expect(rules("Lo hice, este, ayer.", .es) == "Lo hice ayer.")
        #expect(rules("So, uh, let's go.") == "So, let's go.")
        #expect(rules("Done. Well, um, next.") == "Done. Well, next.")
    }

    @Test func repeatsNeverTouchDigits() {
        #expect(rules("call 5 5 now") == "call 5 5 now")
    }

    @Test func spanishEsteOnlyBeforeAPauseOrComma() {
        #expect(rules("este libro es bueno", .es) == "este libro es bueno")
        #expect(rules("este, vamos mañana", .es) == "vamos mañana")
        #expect(rules("este eh vamos", .es) == "vamos")
    }

    @Test(arguments: [
        (DictationLanguage.en, "send it to Bob scratch that send it to Alice", "send it to Alice"),
        (.de, "wir treffen uns Montag streich das wir treffen uns Dienstag", "wir treffen uns Dienstag"),
        (.fr, "rendez-vous lundi efface ça rendez-vous mardi", "rendez-vous mardi"),
        (.es, "nos vemos el lunes borra eso nos vemos el martes", "nos vemos el martes"),
        (.pt, "até segunda apaga isso até terça", "até terça"),
        (.it, "ci vediamo lunedì cancella quello ci vediamo martedì", "ci vediamo martedì"),
        (.nl, "tot maandag schrap dat tot dinsdag", "tot dinsdag"),
    ])
    func scratchThat(language: DictationLanguage, input: String, expected: String) {
        #expect(rules(input, language) == expected)
    }

    @Test func scratchThatKeepsEarlierSentences() {
        #expect(
            rules("Hi team. Let's meet Tuesday. Scratch that. Let's meet Wednesday.")
                == "Hi team. Let's meet Wednesday.")
        #expect(rules("We need milk, eggs scratch that bread") == "We need milk, bread")
        #expect(rules("We need milk, eggs, scratch that.") == "We need milk.")
        #expect(rules("I need to scratch that itch") == "I need to scratch that itch")
        #expect(rules("he scratched that chair") == "he scratched that chair")
    }

    @Test(arguments: [
        (DictationLanguage.en, "write to john dot smith at acme dot com", "john.smith@acme.com"),
        (.de, "max punkt müller at beispiel punkt de", "max.müller@beispiel.de"),
        (.fr, "écris à marie point dupont at exemple point fr", "marie.dupont@exemple.fr"),
        (.es, "escribe a juan punto garcia arroba ejemplo punto es", "juan.garcia@ejemplo.es"),
        (.pt, "escreve para ana ponto silva arroba exemplo ponto pt", "ana.silva@exemplo.pt"),
        (.it, "scrivi a luca punto rossi chiocciola esempio punto it", "luca.rossi@esempio.it"),
        (.nl, "mail jan punt jansen apenstaartje voorbeeld punt nl", "jan.jansen@voorbeeld.nl"),
    ])
    func emailProtection(language: DictationLanguage, input: String, email: String) {
        #expect(rules(input, language).contains(email))
    }

    @Test func urlsAndPrepositions() {
        #expect(rules("look at google dot com") == "look at google.com")
        #expect(rules("email me at sam underscore lee at mail dot com") == "email me at sam_lee@mail.com")
        #expect(rules("meet at noon") == "meet at noon")
    }

    @Test func identifiersAreFrozen() {
        #expect(rules("call getUserById um now") == "call getUserById now")
        #expect(rules("the the iPhone iPhone") == "the iPhone iPhone")
    }

    @Test func terminalKeepsLineCommandsAsWords() {
        #expect(rules("echo hi new line", terminal: true) == "echo hi new line")
        #expect(rules("echo hi comma there", terminal: true) == "echo hi, there")
    }

    // MARK: Small passes

    @Test func lineCommands() {
        #expect(
            CleanupRules.lineCommands("hello new line world um", language: .en, terminal: false) == "hello\nworld um")
        #expect(
            CleanupRules.lineCommands("hello new line world um", language: .en, terminal: true)
                == "hello new line world um")
        #expect(
            CleanupRules.lineCommands("dear Sam new paragraph thanks", language: .en, terminal: false)
                == "dear Sam\n\nthanks")
        #expect(
            CleanupRules.lineCommands("um the new line  comma", language: .en, terminal: false)
                == "um the new line  comma")
        #expect(CleanupRules.lineCommands("hallo neue Zeile Welt", language: .de, terminal: false) == "hallo\nWelt")
        #expect(CleanupRules.lineCommands("to jest nowa linia", language: .pl, terminal: false) == "to jest nowa linia")
    }

    @Test func removeDashes() {
        #expect(CleanupRules.removeDashes("Friday \u{2014} maybe", input: "friday maybe") == "Friday, maybe")
        #expect(CleanupRules.removeDashes("Friday\u{2014}maybe", input: "friday maybe") == "Friday, maybe")
        #expect(CleanupRules.removeDashes("Friday \u{2013} maybe", input: "friday maybe") == "Friday, maybe")
        #expect(
            CleanupRules.removeDashes("Friday \u{2014} maybe", input: "friday \u{2014} maybe")
                == "Friday \u{2014} maybe")
        #expect(
            CleanupRules.removeDashes("Friday \u{2013} maybe", input: "friday \u{2013} maybe")
                == "Friday \u{2013} maybe")
        #expect(CleanupRules.removeDashes("pages 3\u{2013}5", input: "pages three to five") == "pages 3\u{2013}5")
        #expect(
            CleanupRules.removeDashes("We ship Friday \u{2014} maybe Monday.", input: "we ship friday maybe monday")
                == "We ship Friday, maybe Monday.")
    }

    @Test func finishStyle() {
        #expect(CleanupRules.finishStyle("Sounds good. See you.", style: .veryCasual) == "sounds good. see you")
        #expect(
            CleanupRules.finishStyle("I think so. NASA called. iPhone works.", style: .veryCasual)
                == "I think so. NASA called. iPhone works")
        #expect(CleanupRules.finishStyle("I'm in. Really?", style: .veryCasual) == "I'm in. really?")
        #expect(CleanupRules.finishStyle("Wait!", style: .veryCasual) == "wait!")
        #expect(CleanupRules.finishStyle("Line one.\nLine two.", style: .veryCasual) == "line one.\nline two")
        #expect(CleanupRules.finishStyle("Sounds good. See you.", style: .standard) == "Sounds good. See you.")
        #expect(CleanupRules.finishStyle("Sounds good. See you.", style: .casual) == "Sounds good. See you.")
    }

    @Test func applyIsFast() {
        let sentence = "um so I was I was thinking we should uh ship it on Friday comma and then send it to "
        let input = String(repeating: sentence, count: 6)
        #expect(input.split(separator: " ").count >= 100)
        _ = rules(input)
        // The fastest of five runs, so a test scheduled off the CPU while the suite runs in parallel does not fail.
        let clock = ContinuousClock()
        let samples = (0..<5).map { _ in
            var start = timespec()
            var end = timespec()
            let started = clock_gettime(CLOCK_THREAD_CPUTIME_ID, &start)
            let wall = clock.measure { _ = rules(input) }
            let ended = clock_gettime(CLOCK_THREAD_CPUTIME_ID, &end)
            let cpu = (end.tv_sec - start.tv_sec) * 1_000_000_000 + end.tv_nsec - start.tv_nsec
            return (wall: wall, cpu: started == 0 && ended == 0 ? cpu : -1)
        }
        let elapsed = samples.map(\.wall).min() ?? .zero
        let nanoseconds = samples.map {
            $0.wall.components.seconds * 1_000_000_000 + $0.wall.components.attoseconds / 1_000_000_000
        }
        let process = ProcessInfo.processInfo
        let launch = process.environment["HALO_PROOF_LAUNCH"] ?? "unknown"
        print(
            "PROOF90 HaloCoreTests/CleanupRulesTests/applyIsFast() ns=\(nanoseconds) cpu_ns=\(samples.map(\.cpu)) "
                + "launch=\(launch) pid=\(process.processIdentifier)")
        #expect(elapsed < .milliseconds(5))
        #expect(samples.allSatisfy { $0.cpu >= 0 })
    }
}
