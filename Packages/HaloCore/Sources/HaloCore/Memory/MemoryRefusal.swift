import Foundation

/// What Halo does not keep in Memory when it recognizes it (add-agent-memory D2). Refused for good are only secrets in a
/// clear form and standing permission. The health and private traits of somebody else ask, with the reason on the card
/// (`caution`), because the same words often mean something else. Whatever is only doubtful asks for Save (`needsSave`). The number and key checks work in every language, the word lists are English
/// (with the word for a password in a few more), and all of them can miss something. Nothing here is ever logged.
public enum MemoryRefusal: Equatable, Sendable {
    /// Certain secrets: a message that asks to remember one is not even sent (D4).
    case cardNumber, key
    /// A password, a code, or a bank or identity number, as far as the words tell.
    case secret
    /// "Always send without asking": a memory is never permission.
    case permission

    public var isCertainSecret: Bool { self == .cardNumber || self == .key }

    public static func check(_ words: String) -> MemoryRefusal? {
        if let secret = certainSecret(in: words) { return secret }
        let words = onOneLine(words)
        let rest = withoutEveryday(words)
        let written = withDigits(rest)
        if secrets.contains(where: { $0.matches(rest) || $0.matches(written) }) || holdsIBAN(rest) { return .secret }
        if lock.matches(rest),
            [rest, written].contains(where: {
                loose.matches(counted.removed(from: harmlessDigits.removed(from: numbered.removed(from: $0))))
            })
        {
            return .secret
        }
        return standingOrder.matches(rest) ? .permission : nil
    }

    /// Somebody else's health or private trait, as far as the words tell. It is never refused, since a talk, a band or a
    /// joke uses the same words: it asks, and the card says why. The owner's own is nil here and asks too (`needsSave`).
    public static func caution(_ words: String) -> MemoryCaution? {
        let words = onOneLine(words)
        let rest = withoutEveryday(words)
        guard let found = personal(rest), !isOwn(words) else { return nil }
        if person.matches(streets.removed(from: rest)) { return found }
        // A first word with a capital can be a name or any other word, so a place or a thing beside it settles nothing.
        return maybePerson.matches(rest) ? personal(placesAndThings.removed(from: rest)) : nil
    }

    /// The words without the phrases that mean no illness, secret, trait or permission, so "a 2 TB drive" hides no illness
    /// beside it. "The laptop was infected and so was Jon" keeps them.
    private static func withoutEveryday(_ words: String) -> String {
        sameOfSomebody.matches(words) ? words : everyday.removed(from: words)
    }

    /// A listed illness or trait, whoever or whatever the words are about.
    private static func personal(_ words: String) -> MemoryCaution? {
        if privateTraitWords.matches(words) { return .privateTrait }
        return health.matches(words) ? .health : nil
    }

    public static func certainSecret(in text: String) -> MemoryRefusal? {
        if keys.contains(where: { $0.matches(text) }) { return .key }
        return holdsCardNumber(text) && !(numberedThing.matches(text) && !cardWords.matches(text)) ? .cardNumber : nil
    }

    /// `caution`, and for words that are not all the owner's own also health in the first person, which is then somebody
    /// else's. The Ask card and the Remember sheet both say it.
    public static func caution(_ words: String, isOwn: Bool) -> MemoryCaution? {
        caution(words) ?? (!isOwn && isOwnHealth(words) ? .health : nil)
    }

    /// A health fact in the first person about nobody else, which is saved only after Save on a card.
    public static func isOwnHealth(_ words: String) -> Bool { ownHealth.matches(words) && !otherPeople.matches(words) }

    /// The owner's own health or trait, with nobody else in the sentence.
    private static func isOwn(_ words: String) -> Bool {
        isOwnHealth(words) || ownTrait.matches(words) && !otherPeople.matches(words) && !person.matches(words)
    }

    /// Saved only after Save: everything about a person, and everything with a word that Halo does not know as ordinary
    /// (`MemoryOrdinaryWords`), unless it is of a known harmless kind (`MemoryHarmless`), because no list can name all
    /// that is private; own health and traits; an illness or a trait with nobody in the sentence; words of a secret or a
    /// permission; and four or more digits that are no date, time, price or amount.
    public static func needsSave(_ words: String) -> Bool {
        if caution(words) != nil { return true }
        let words = onOneLine(words)
        // Written in capitals only, no word stands out as a name.
        let rest = withoutEveryday(words == words.uppercased() ? words.lowercased() : words)
        if doubtful.matches(rest) || passwordPhrase.matches(rest) || orders.matches(rest) || holdsCardNumber(words)
            || isOwnHealth(words) || ownCare.matches(words)
            || privateLife.matches(rest) || loose.matches(harmlessDigits.removed(from: withDigits(rest)))
        {
            return true
        }
        if isAboutSomebody(rest) {
            return personal(rest) != nil || oftenPrivate.matches(rest) || !MemoryHarmless.isOrdinary(rest)
        }
        return personal(hasUser.matches(rest) ? rest : placesAndThings.removed(from: rest)) != nil
            || hasUser.matches(rest) && oftenPrivate.matches(rest)
    }

    /// The rules below are written with single spaces.
    private static func onOneLine(_ words: String) -> String {
        words.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// Wider than `person`, because it only decides who is asked: any word that is not an ordinary one can be a name, in
    /// small letters and in every script, and so can an ordinary word where a name stands ("mark slept in the car").
    private static func isAboutSomebody(_ words: String) -> Bool {
        person.matches(streets.removed(from: ourselves.removed(from: words))) || wordAsName.matches(words)
            || MemoryWordNames.nameSomebody(in: words)
            || !MemoryHarmless.words(in: withoutKnownPlaces(words)).allSatisfy(MemoryOrdinaryWords.contains)
    }

    /// Without the names that are surely no person's: a street, a place after "in" or "at", and a language. In what the
    /// owner says about themselves also the things with an article, because a name has none.
    private static func withoutKnownPlaces(_ words: String) -> String {
        let rest = places.removed(
            from: amounts.removed(from: streets.removed(from: placesAndThings.removed(from: words))))
        return ownSentence.matches(rest) ? ownThings.removed(from: rest) : rest
    }

    // MARK: Numbers and keys

    private static let keys = [
        Pattern(#"-----BEGIN [A-Z ]*PRIVATE KEY"#, caseSensitive: true),
        Pattern(
            #"\b(?:sk-[A-Za-z0-9_-]{20,}|[sr]k_live_[A-Za-z0-9]{16,}|gh[pousr]_[A-Za-z0-9]{30,}|github_pat_\w{20,}"#
                + #"|AKIA[0-9A-Z]{16}|AIza[\w-]{30,}|xox[abeprs]-[\w-]{10,}|hf_[A-Za-z0-9]{30,}|glpat-[\w-]{20,}"#
                + #"|eyJ[\w-]{10,}\.[\w-]{8,})"#,
            caseSensitive: true),
    ]
    /// Dots only between whole groups, because a long decimal number is no card.
    private static let digits = Pattern(
        #"(?<![\d.,])(?:\d(?:[ \u00A0\u202F\u2011\u2013-]?\d){12,18}|\d{4}(?:\.\d{4}){3}|\d{4}\.\d{6}\.\d{5})(?!\d)"#)

    private static func holdsCardNumber(_ text: String) -> Bool {
        digits.all(in: text).contains { run in
            let digits = run.compactMap(\.wholeNumberValue)
            guard let first = digits.first, (2...6).contains(first), Set(digits).count > 1 else { return false }
            let sum = digits.reversed().enumerated().reduce(0) { sum, item in
                let value = item.offset.isMultiple(of: 2) ? item.element : item.element * 2
                return sum + (value > 9 ? value - 9 : value)
            }
            return sum.isMultiple(of: 10)
        }
    }

    /// One order number in ten passes the check of a card number.
    private static let numberedThing = Pattern(
        #"\b(?:order|tracking|invoice|parcel|shipment|booking|reservation|ticket|serial|reference|case|imei|barcode)"#
            + #"\s*(?:numbers?|no\.?|id|#)?\s*(?:is|was|:|=)?\s*#?(?:\d[ -]?){13,19}(?!\d)"#)
    private static let cardWords = Pattern(
        #"\b(?:cards?|visa|master ?card|maestro|amex|american express|discover|diners|cvv|cvc|credit|debit|expir\w+)\b"#
    )

    /// Four or more digits, also with spaces or dashes between them, or three or more as words.
    private static let loose = Pattern(
        #"(?<![\d.,:])\d(?:[ \u00A0\u2011\u2013-]{0,3}\d){3,}(?![\d:])"#
            + #"|(?<![\d.,])\d(?:[.,/*#] ?\d(?!\d)){3,}"#
            + #"|\b"# + digitWord + #"(?:[ ,-]+"# + digitWord + #"){2,}\b"#)
    private static let digitWord = #"(?:zero|oh|one|two|three|four|five|six|seven|eight|nine)"#
    private static let numberWords: [String: String] = [
        "zero": "0", "oh": "0", "one": "1", "two": "2", "three": "3", "four": "4", "five": "5", "six": "6",
        "seven": "7", "eight": "8", "nine": "9", "ten": "10", "eleven": "11", "twelve": "12", "thirteen": "13",
        "fourteen": "14", "fifteen": "15", "sixteen": "16", "seventeen": "17", "eighteen": "18", "nineteen": "19",
        "twenty": "20", "thirty": "30", "forty": "40", "fifty": "50", "sixty": "60", "seventy": "70", "eighty": "80",
        "ninety": "90",
    ]
    private static let spokenNumber = Pattern(
        #"\b(?:double |triple )?(?:"# + numberWords.keys.sorted { $0.count > $1.count }.joined(separator: "|")
            + #")(?:[ -](?:double |triple )?(?:"#
            + numberWords.keys.sorted { $0.count > $1.count }.joined(separator: "|")
            + #"))+\b(?! (?:hundred|thousand|million|dozen|percent)\b)"#)
    /// "At nine thirty", which is no code.
    private static let spokenTime = Pattern(
        #"\b(?:at|from|until|till|by|before|after|past|around|about|to|and|between|half) (?:one|two|three|four|five|six|seven|eight"#
            + #"|nine|ten|eleven|twelve)[ -](?:oh[ -]five|ten|fifteen|twenty|thirty|forty|fifty)(?:[ -]five)?\b(?![ -](?:"#
            + digitWord
            + #")\b)"#)
    private static let codeWord = Pattern(#"\b(?:codes?|pin|combination|password|passcode)\b"#)

    /// The words with every spoken number of three or more digits in digits: "twelve thirty four" is 1234, and "double four
    /// seven one" is 4471.
    private static func withDigits(_ words: String) -> String {
        let words = codeWord.matches(words) ? words : spokenTime.removed(from: words)
        return spokenNumber.replaced(in: words) { run in
            var digits = ""
            var times = 1
            var afterTens = false
            for word in run.lowercased().split(whereSeparator: { $0 == " " || $0 == "-" }).map(String.init) {
                guard let number = numberWords[word] else {
                    times = word == "double" ? 2 : 3
                    continue
                }
                // "forty two" is 42, and "forty eleven" is 4011.
                if afterTens, times == 1, number.count == 1, number != "0" { digits.removeLast() }
                digits += String(repeating: number, count: times)
                afterTens = number.count == 2 && number.last == "0" && number != "10"
                times = 1
            }
            return digits.count > 2 ? digits : run
        }
    }

    /// An amount of something, whatever is beside it: "3000 cards". And the number on a door, which opens nothing.
    private static let counted = Pattern(
        #"\b\d[\d.,]*(?: \d{3})* (?:(?!"# + afterCode + #")[a-z]+ ){0,2}(?!"# + afterCode + #")[a-z]{2,}s\b"#
            + #"|\bat (?:[01]\d|2[0-3])[0-5]\d\b|\b\d+ (?:\w+ ){1,3}(?:street|road|avenue|square|lane|drive|boulevard)\b"#
            + #"|\b(?:doors?|gates?|garage|house|entrance|lift|elevator) (?:number|no\.?) (?:is |was )?#?\d+"#)
    /// What can follow a code that is named first: "4821 opens the gate", "4821 on the keypad".
    private static let afterCode =
        #"(?:opens?|unlocks?|gets?|lets?|turns?|works?|is|was|will|does|has|goes|closes?|arms?|disarms?|buzzes|releases|starts?|stops?"#
        + #"|on|at|to|for|in|into|as|and|or|then|if|when|after|before|until|by|from|with|of|the|an?|it|you|right|left|again|twice"#
        + #"|please|also|first|followed|plus|hash|star|key|but|so|now|not|should|can|codes?|pin)\b"#
    /// Digits that the words beside them explain.
    private static let harmlessDigits = Pattern(
        [
            // Dates and years.
            #"\b(?:19|20)\d\d-\d\d-\d\d\b|\b\d{1,2}([./-])\d{1,2}\1(?:19|20)\d\d\b"#,
            #"\b"# + months + #"\.? (?:\d{1,2}(?:st|nd|rd|th)?,? )?(?:19|20)\d\d\b"#,
            #"\b\d{1,2}(?:st|nd|rd|th)?\.? "# + months + #"\.?,? (?:19|20)\d\d\b|\b"# + months + #"\.? \d{1,2}\b"#,
            #"\b(?:in|since|until|till|before|after|during|by|from|year|spring|summer|autumn|winter|q[1-4]) (?:early |late |the )?"#
                + #"(?:1[6-9]|20)\d\d\b(?![ -]?\d)"#,
            #"\bthe (?:19|20)\d\d (?=[a-z]{3,})(?!codes?\b|pin\b|combination\b)"#,
            // Times.
            #"\b(?:from|at|between|open|opens) \d{1,2}(?::\d\d)? ?(?:-|\u2013|to|and) ?\d{1,2}(?::\d\d)?\b(?![ -]?\d)"#,
            #"\b\d{1,2}:\d\d(?: ?(?:-|\u2013|to) ?\d{1,2}:\d\d)?\b"#,
            // Prices and amounts.
            #"[$€£¥] ?\d+(?:[ .,]\d{3})*(?:[.,]\d\d)?\b(?![ -]?\d)"#,
            #"\b(?:starts?|begins?|ends?|leaves|arrives|closes) at (?:[01]\d|2[0-3])[0-5]\d\b(?![ -]?\d)"#,
            #"\b(?:(?:costs?|price|prices|budget|rent|fee|total|amount|revenue|sales|worth|limit|target|goal|paid|pays?|raised|donated|brought in)"#
                + #"(?: (?!codes?\b|pin\b|combination\b)[a-z]+){0,5}"#
                + #"|per|over|under|above|below|about|around|nearly|almost|than|up to|roughly):? \d{4,}\b"#
                + #"(?![ -]?\d)"#,
            #"\b\d+ ?-? ?(?:\d+ )?"# + units + #"\b"#,
        ].joined(separator: "|"))
    private static let months =
        #"(?:jan(?:uary)?|feb(?:ruary)?|mar(?:ch)?|apr(?:il)?|may|june?|july?|aug(?:ust)?|sep(?:t(?:ember)?)?|oct(?:ober)?"#
        + #"|nov(?:ember)?|dec(?:ember)?)"#
    private static let units =
        #"(?:dollars?|euros?|pounds?|usd|eur|gbp|chf|cents?|percent|%|people|guests?|users?|customers?|visits?|visitors?|seats?"#
        + #"|posts?|followers|subscribers|members|readers|views|downloads|employees|cards|bikes|cars|boxes|books|bottles|tapes"#
        + #"|pictures|photos|files|messages|rows|records|entries|orders|tickets|products|locks|chairs|clients|contacts|listeners|letters|kilos?|dpi"#
        + #"|copies|pieces|units?|items?|tests?|lines|words|characters|letters|digits|pages|pixels|steps|points|calories|kcal|tokens"#
        + #"|km|kilomet(?:er|re)s?|miles?|met(?:er|re)s?|m|cm|mm|feet|inch(?:es)?|kg|grams?|g|ml|lit(?:er|re)s?|kwh|watts?|w|hz|mhz"#
        + #"|kb|mb|gb|tb|ms|seconds?|minutes?|hours?|days?|weeks?|months?|years?|am|pm)"#
    /// What digits open: with loose digits beside one of these, in any order, the sentence holds a code.
    private static let lock = Pattern(
        #"\b(?:doors?|gates?|garage|alarm|safe|vault|(?:un)?lock(?:s|ed|er|box)?|padlock|key ?box|keypad|entry|entrance|lift|elevator"#
            + #"|pin|debit|credit card|bank card|cards?|combination(?! of\b)|account(?! (?:manager|team|executive|page|setting)s?\b)|iban|log-?in)\b"#
    )
    /// The number of an order or a room is no code, whatever it was ordered for.
    private static let numbered = Pattern(
        #"\b(?:order|invoice|model|part|product|ticket|room|flight|tracking|serial|case|item|version|build)s?"#
            + #"(?: (?:number|no\.?|id|#))?(?: (?:for|of) (?:\w+ ){0,3}\w+)?(?: (?:is|was|:))? #?\d[\d -]*"#)

    private static let iban = Pattern(
        #"\b[A-Z]{2}\d{2}(?: ?[A-Z0-9]{4}){2,7}(?: ?[A-Z0-9]{1,3})?\b"#, caseSensitive: true)

    private static func holdsIBAN(_ text: String) -> Bool {
        iban.all(in: text).contains { match in
            let code = match.filter { $0 != " " }
            var rest = 0
            for character in code.dropFirst(4) + code.prefix(4) {
                guard let value = Int(String(character), radix: 36) else { return false }
                rest = (rest * (value > 9 ? 100 : 10) + value) % 97
            }
            return rest == 1
        }
    }

    // MARK: A listed word in another sense

    /// Phrases that mean no illness, secret, trait or permission, whoever else is in the sentence.
    private static let everyday = Pattern(
        [
            // Sizes and times.
            #"\d\s?(?:TB|MS)\b"#,
            // Switched off, and other words of computers.
            #"\b(?:"# + machines + #")s? (?:is|are|was|were|stays?|got|gets|remains?|will be|ha(?:s|ve) been)"#
                + #" (?:now |still |already )?(?:disabled|infected)\b"#,
            #"\binfected (?:"# + machines + #")s?\b"#,
            #"(?<!\b(?:am|is|are|was|were|be|been|born) )\bdisabled (?:(?:the|an?|my|our|this|that|all|both|every) (?:\w+ )?"#
                + machines + #"s?|it)\b"#,
            #"\bdiagnostics\b"#,
            // Things that share the word with an illness.
            #"\b(?:two|four|[24])[ -]stroke (?:cycle|engine)s?\b|\bstroke (?:order|width)\b|\b(?:brush|pen) strokes?\b"#,
            #"\bMS (?:Office|Word|Excel|Teams|Outlook|Access|Project|Paint|SQL|DOS)\b|\bfirst aid\b|\bper person\b"#,
            #"\bthe great depression\b|\b(?:market|economy|industry) (?:is |was |went )?in(?:to)? an? depression\b"#,
            #"\bdepressions? in the (?:road|ground|floor|lawn|market|economy)\b"#,
            #"\ballergens?\b|\baddictive\b|\binjury time\b|\bpregnant pauses?\b|\bcancer research(?:ers?)?\b"#,
            #"\brehab of the (?:\w+ )?(?:building|house|bridge|hall|site|street|pier)\b"#,
            #"\btransplant(?:s|ed|ing)?(?: of)? (?:the )?(?:trees?|roses|plants?|seedlings?|flowers?|tomatoes)\b"#,
            #"\bcoma (?:in|after|before) the (?:\w+ )?(?:sentence|word|line|paragraph)\b"#,
            #"\bbroken (?:arm|leg|foot) of (?:the|an?) (?:\w+ )?"# + furniture + #"\b"#,
            #"\b"# + furniture + #" (?:has|had|with) an? broken (?:arm|leg|foot)\b"#,
            // A job: "Jon is a cardiologist", "Cameron works in the ICU".
            #"\b(?:is|are|was|were|becomes?|became|as|be) (?:an? |the )?(?:(?!(?:seeing|with|his|her|their|our|your)\b)\w+ )?"#
                + specialists
                + #"\b"#,
            #"\bwork(?:s|ed|ing)? (?:in|at|on|for) (?:the |an? )?(?:"# + departments + #"|icu|nicu|er)\b"#,
            // Codes, numbers and pages that open nothing.
            #"\b(?:zip|postal|area|error|exit|status|country|dial+ing|dress|source|colou?r|hex|qr|bar|product|item"#
                + #"|discount|promo|coupon|airport|language|currency) ?codes?\b"#,
            #"\bcode (?:reviews?|freeze|base|names?|style|changes?|coverage)\b"#,
            #"\b(?:model|order|product|item|part|serial|case|ticket|invoice|tracking|room|page|version|build)"#
                + #" (?:id )?numbers?\b"#,
            // Not with one word as its value: "the password policy is hunter2".
            #"\bpassword (?:polic(?:y|ies)|resets?|fields?|pages?|rules?|screens?|forms?|prompts?|managers?|strength)\b"#
                + #"(?! (?:is|was|are|=|:) \S+\W*\z)(?!\s*[:=])"#,
            #"\bpin (?:the|this|that|these|it|them|an?)\b|\bcombination of (?!the\b|my\b|our\b|[\d\W])|\blocker rooms?\b"#,
            // Names, colors and places.
            #"\bblack friday\b|\b(?:european|credit|student) unions?\b"#,
            #"\bunion (?:station|square|street|avenue|jack|hall)\b"#,
            #"\b(?:black|white) (?:and|or) (?:white|black|gold|silver|red|blue|green|pink|gr[ae]y)\b"#,
            #"\b(?:wall|door|theme|logo|cover|car|shirt|background|text|button|menu|food|cuisine|music)s? (?:is|are|was|were)"#
                + #" (?:black|white|asian|arab|roma)\b"#,
            #"\b(?:platform|vendor|model|language|cloud|device|browser|framework)[- ]agnostic\b"#,
            #"\bquaker oats\b|\bamish (?:market|furniture|quilts?|bread)\b"#,
            #"\btrans-?(?:atlantic|pacific|siberian|continental)\b|\btrans fats?\b"#,
            #"\bconservative (?:plan|answer|approach|choice|design|setting|value|schedule|target)s?\b"#,
            #"\bchristian(?:['’]s|(?= (?:leads|sits|works|owns|runs|wants|prefers|manages|joins|sends|will|and)\b))"#,
            #"\bethnic (?:food|market|cuisine|restaurant|music)s?\b|\breligion (?:section|class|shelf|chapter|book)s?\b"#,
            #"\b(?:wine|coffee|tea|cheese|beans?|oil|dish|recipe|word|fabric)s? (?:is|are|was|were) of \w+ origin\b"#,
            #"\bvote[sd]? for (?:the|an?) (?:new |best |next )?(?:logo|name|date|demo|venue|design|title|menu|color|place)s?\b"#,
            // An order and a post as things.
            #"\b(?:the|an?|this|that|every|each) (?:backup|blog|report|purchase|status|sort|door|first|last|next)?"#
                + #" ?(?:order|post|share|reply|e?mail|sign|transfer|book)\b"#,
            #"\b(?:log-?in|sign-?in) (?:page|screen|button|form|flow|link)s?\b"#,
        ].joined(separator: "|"))

    private static let machines =
        #"(?:autosave|spell ?check|printer|macro|plugin|extension|notification|alert|alarm|bluetooth|wi-?fi|sync|button|badge|comment|account|card|link|login|feature"#
        + #"|option|setting|shortcut|camera|microphone|server|laptop|computer|(?<=[a-z] )mac|phone|disk|file|device|site|page)"#
    private static let furniture = #"(?:chair|table|desk|sofa|couch|lamp|bench|statue|robot|stool)"#

    /// Places, things and events with the word in their name, all of a known harmless kind. "The wheelchair ramp" says
    /// nothing about anybody, but "Jon needs the wheelchair ramp" does, and "the HIV test" or "the cancer treatment" with
    /// nobody in the sentence is probably the owner's own.
    private static let placesAndThings = Pattern(
        [
            #"\b"# + healthWords
                + #"(?: (?!this|next|last|all|every|"# + ownCourse
                + #"|"# + people
                + #"s?|\w+(?:er|or|ist|ian|ant|ess|man|men)s?)\b\w+)? (?:research|stud(?:y|ies)|conference|workshop|talk|exhibit\w*|museum"#
                + #"|shop|store|building|entrance|ramp|parking|spot|toilet|bathroom|cabinet|box|menu|tea|glasses|monitor"#
                + #"|kit|rules?|polic(?:y|ies)|form|page|log|warnings?|model|software|planning|project|dogs?|campaign|chapter"#
                + #"|foundation|charity|labels?|poster|survey|app|article|book|textbook|theater|cent(?:er|re)"#
                + #"|center|scene|simulator|diagram|field|column|feature|team|product|company|startup|event|fair|fundrais\w+|run|gala"#
                + #"|brochure|website|site|video|film|game|class|course|documentary|report|contract|portal|data|dataset|desk|office)s?\b"#,
            #"\b(?:film|movie|book|novel|play|series|episode|talk|article|song|podcast|chapter) (?:is |was )?(?:about|on)"#
                + #" (?:an? |the )?"# + healthWords + #"\b"#,
            #"\bthe (?:\w+ )?surgery (?:opens|closes|(?:is )?(?:on|at|in|near|behind) (?:\w+ ){1,3}(?:street|road|avenue))\b"#,
            #"\bthe (?:\w+ )?therapist (?:has|rents) the (?:\w+ )?(?:room|office)\b"#,
            #"\bsymptoms?\b(?=[^.!?]*\b(?:bug|screen|error|app|server|build|leak|outage)\b)"#,
            #"\b"# + healthWords
                + #" (?:is|are) (?:kept )?in the (?:\w+ ){0,3}(?:box|cabinet|cupboard|drawer|kit|fridge)\b"#,
            #"\b"# + religions
                + #" (?:schools?|church|temple|shrine|museum|cemetery|street|quarter|library|choir|festival"#
                + #"|university|hospital|section|class|course|history|art)\b"#,
            #"\b(?:class|course|lecture|talk|book|film|chapter|section) (?:on|about) "# + religions + #"\b"#,
            #"\bgay bars?\b"#,
        ].joined(separator: "|"))

    private static let sameOfSomebody = Pattern(#"\bso (?:is|are|was|were|has|have|had|does|do|did)\b"#)

    /// What an illness and its course have, so that the sentence is about somebody, named or not.
    private static let ownCourse =
        #"clinics?|tests?|tested|shots?|vaccines?|pumps?|treatments?|appointments?|sessions?|results?|pills?|units?|wards?"#
        + #"|prescriptions?|check-?ups?|scans?|doses?|therapy|specialists?"#
    private static let streets = Pattern(#"\b\w+ (?:street|road|avenue|square)\b"#)
    /// Somebody else who is clearly there: a pronoun, a relative, a job, or a name inside the sentence. Two words with capitals
    /// that end in a place, and a name after "a" or "in", are no person.
    private static let person = Pattern(
        #"\b(?i:he|she|they|his|her|hers|him|them|their|theirs|we|us|somebody|someone|(?:my|his|her|their) family)\b"#
            + #"|(?<!\b(?i:is|are|was) (?i:a|an|our|the) )\b(?i:"# + closePeople + #")\b"#
            + #"|\b(?i:the|a|an|our|my|new) (?i:"# + jobs + #")\b"#
            + #"|(?<=[^\s.!?:] )(?<!\b(?i:a|an|the|in|at|near) )(?!(?:I|"# + placeNames + #")\b|"# + noName
            + #")\p{Lu}\p{Ll}[\w-]*(?! (?:\p{Lu}\w+ )?(?:"# + placeNames + #")\b)"#
            + #"|\A\W*"# + name
            + #"(?:['’]s\b(?! (?:disease|syndrome))|,? (?:and I|has|had|got|gets|took|takes|uses|used|needs"#
            + #"|needed|goes|went|sees|saw|caught|survived|lost|broke|beat|suffers|suffered|joined|left|votes|voted)\b)"#,
        caseSensitive: true)
    /// "Cameron is", and "Harbor sells" as well.
    private static let maybePerson = Pattern(
        #"\A\W*"# + name + #" (?:is|was|\w+s|\w+ed)\b"#, caseSensitive: true)
    private static let ourselves = Pattern(#"\b(?:we|us)\b"#)
    /// The commonest names that are ordinary words too, before any word. `MemoryWordNames` has the others.
    private static let wordAsName = Pattern(
        #"\A\W*(?:mark|bill|will|grant|rich|max|ray|art|king|page|joy|hope|miles|chance|faith|sandy|young|long|short|woods|summers"#
            + #"|winters|banks|rivers|waters|fields|parks|frank)\b(?! (?:is (?:the|a) |meetings?\b|days?\b|weather\b|stock\b))"#
            + #" (?!and [a-z]+ (?:are|need))[a-z]"#
            + #"|(?<!\b(?:the|an?|my|our|your|this|that|each|every|no|any|new|next|first|last|old|one|same|\d\d?) )(?<!\w['’]s )"#
            + #"\b(?:mark|bill|grant|rich|max|ray|page|joy|king)\b(?! (?:the|all|every|it|them|up|for|your|this|that|\d))"#
    )
    private static let amounts = Pattern(#"\b\d[\d.,]* "# + units + #"\b"#)
    private static let places = Pattern(
        #"(?<=\b(?:in|at|near) )\p{Lu}[\w-]+(?: \p{Lu}[\w-]+)*|\b(?:"# + MemoryHarmless.languageNames + #")\b"#,
        caseSensitive: true)
    private static let ownSentence = Pattern(
        #"\A\W*(?:(?:and|so|also|that|yes),? )?(?:i|we|i['’](?:m|ve|ll|d)|we['’](?:re|ve|ll|d))\b"#)
    private static let ownThings = Pattern(
        #"(?<=\b(?:a|an|the|some|no|every|any) )(?:[\w-]+ )?[\w-]+"#
            + #"|(?<=\b(?:live|lived|work|worked|grew up|moved|born|fly|flew|travel|drive|am|['’]m) (?:in|at|for|from|to) )[\w-]+"#
    )
    private static let name = #"(?!"# + noName + #"|\w{3,}ing\b)\p{Lu}[\w-]*"#
    private static let noName =
        #"(?:(?i:the|this|that|these|those|there|it|its|my|our|your|you|what|when|where|who|how|why|if|every|each|all|some"#
        + #"|many|most|no|none|not|nothing|only|one|two|three|both|today|tomorrow|yesterday|here|now|also|please|always|never"#
        + #"|(?:mon|tues|wednes|thurs|fri|satur|sun)days?|january|february|march|april|may|june|july|august|september"#
        + #"|october|november|december|(?i:"# + religions + #")|jews?|black|white|asian|arab|roma|latin|european)\b|"#
        + healthWords + #"\b)"#
    private static let placeNames =
        #"Street|Road|Avenue|Square|Station|Hall|Park|Cent(?:er|re)|Museum|Library|Hotel|Hospital|Clinic|Airport|School|Church"#
    private static let closePeople =
        #"(?:(?:step|grand|god)?(?:mother|father|son|daughter|child|children|parent|brother|sister)|wife|husband|spouse"#
        + #"|partner|girlfriend|boyfriend|fianc[eé]+|ex|kid|baby|teen\w*|mom|mum|mommy|mummy|dad|daddy|ma|pa|sibling|twin"#
        + #"|grand(?:ma|pa|mom|dad)|gran|granny|nan|nana|aunt|auntie|uncle|cousin|niece|nephew|in-law|friend|buddy|mate"#
        + #"|flatmate|roommate|housemate|colleague|co-?worker|boss|teammate|client|neighbou?r|tenant|landlord|guy|girl|boy"#
        + #"|man|woman|person)(?:['’]?s)?"#
    /// After "the" or "my", so that "the plumber has cancer" is about somebody.
    private static let jobs =
        #"(?:(?:new )?hire|manager|employee|assistant|student|teacher|customer|plumber|accountant|caterer|driver|nanny"#
        + #"|babysitter|gardener|chef|cook|intern|singer|architect|nurse|coach|trainer|tutor|guest|visitor|lawyer|painter"#
        + #"|electrician|carpenter|mechanic|cleaner|janitor|bookkeeper|designer|developer|engineer|contractor|recruiter"#
        + #"|secretary|receptionist|waiter|waitress|barista|professor|director|founder|investor|mayor|actor|actress|author"#
        + #"|writer|editor|photographer|musician|host|speaker|candidate|applicant|officer|courier|pilot|farmer|ceo)(?:['’]s)?"#
    private static let hasUser = Pattern(
        #"\b(?:i|me|my|mine|uses?|used|needs?|needed|takes?|took|goes|went|gets?|got|wants?|suffers?|suffered|belongs?|belonged"#
            + #"|admitted|treat(?:s|ed|ing))\b"#)

    // MARK: Words

    private static let passwordWord = #"(?:password|passcode|passphrase|pass word|pwd)"#
    private static let opened =
        #"(?:(?:front|back|side|garage) )?(?:doors?|gates?|garage|alarm|safe|vault|lock(?:er|box)?|padlock|building|house"#
        + #"|office|flat|apartment|entry|entrance|lift|elevator|bike|phone|laptop|log-?in|card)"#
    private static let digitsValue =
        #"["'“”‘’]?(?=[A-Za-z-]*\d)[\w-]{3,}(?!:\d)(?! (?:cm|mm|m|kg|percent|characters|digits)\b)"#
    /// "is 4821", ", 4821", " for the office is 4821", "changed to 4821".
    private static let value =
        #"(?: (?:for|of|to|on|at|in) (?:[\w'’-]+ ){0,3}[\w'’-]+)?"#
        + #"(?:\s*[,:=]\s*|\s+)(?:(?:is|was|has|changed)\s+)?(?:(?:now|still|to|the)\s+)?"# + digitsValue
    private static let secrets = [
        // "24 right, 8 left, 31 right".
        Pattern(#"\b\d{1,2} (?:to the )?(?:right|left)\b[^.!?]{0,20}\b\d{1,2} (?:to the )?(?:right|left)\b"#),
        // A US social security number.
        Pattern(#"\b\d{3}([- .])\d{2}\1\d{4}\b"#),
        Pattern(
            #"\b"# + passwordWord
                + #"\b(?: (?:for|of|to|on|at|in) (?:[\w'’-]+ ){0,3}[\w'’-]+)?(?: (?:is|was)\b|\s*[:=])\s*"#
                + #"(?!(?:required|requested|on|in|at|under|with|the same|not|too|now|never|always|long|short|weak|strong|wrong"#
                + #"|expired|case|hidden|shown|stored|saved|sent|set|reset|changed|missing|empty|optional|\d+ \w+)\b)\S"#
        ),
        Pattern(
            #"\b"# + passwordWord
                + #"\b(?: \w+){0,4} (?:changed|set|reset|switched) to (?!(?:be|the|an?|expire|something)\b)\S"#),
        Pattern(#"\b"# + passwordWord + #" \w+ (?:is|was)\s+(?=\S*\d)\S{4,}"#),
        // "password hunter2" and "wifi hunter2 password": something with a digit or a sign right beside the word.
        Pattern(#"\b"# + passwordWord + #"\s+["'“”‘’]?(?=\S*[\d@#$%^&*_+=!])\S{4,}"#),
        Pattern(#"(?<!\S)(?=\S*\d)(?=\S*[A-Za-z])\S{5,}\s+(?:is (?:the|my|our) )?"# + passwordWord + #"\b"#),
        Pattern(
            #"(?:\b(?:passwort|kennwort|mot de passe|senha|wachtwoord)\b|contrase[ñn]a|пароль|密码|密碼|パスワード|비밀번호)"#
                + #"\W*\w"#),
        Pattern(
            #"\b(?:log[- ]?in|credentials?|user ?name|(?:bearer|access|auth|api|session|refresh) token)\b[^.!?]{0,60}?"#
                + #"(?<!\S)(?=\S*\d)(?=\S*[A-Za-z])\S{5,}"#),
        // A code that opens something, and the number of a card, an account or a person, with its value right after it.
        Pattern(
            #"\b(?:(?:"# + opened
                + #")(?: (?:key|entry|access))? ?(?:codes?|combination)|pin(?: code)?|cvv|cvc|api key"#
                + #"|(?:secret|private|access|recovery) (?:key|code)|security code|seed phrase|social security(?: number)?|ssn"#
                + #"|iban|tax id|(?:passport|account|routing|card|licen[cs]e|insurance|identity|id|tax)(?: id)? number"#
                + #"|(?:codes?|combination) (?:for|of|to|on) (?:(?:the|my|our|an?|[\w-]+['’]s) )?(?:\w+ ){0,2}(?:"#
                + opened
                + #"))\b"# + value),
        Pattern(#"\b(?:"# + opened + #")\b[^.!?]{0,30}? (?:opens?|unlocks?) with (?:the )?(?:code )?"# + digitsValue),
        Pattern(
            #"\bcode "# + digitsValue + #" (?:opens|unlocks|is for) (?:the|my|our) (?:\w+ )?(?:"# + opened + #")\b"#),
        Pattern(
            #"\b(?:passport|(?:driver['’]?s|driving) licen[cs]e|id card)\b[^.!?]{0,30}?\b[A-Z]{0,3}\d{5,}[A-Z0-9]*\b"#),
        Pattern(#"\b(?:safe|locker|padlock|vault|lock)\b[^.!?]{0,30}?\b\d{1,2}-\d{1,2}-\d{1,2}\b"#),
        Pattern(#"\b\d{1,2}-\d{1,2}-\d{1,2}\b[^.!?]{0,30}?\b(?:safe|locker|padlock|vault|lock)\b"#),
        Pattern(#"\b(?:seed|recovery) (?:phrase|words) (?:is|are|:)"#),
    ]

    private static let actions =
        #"(?:send|delete|pay|buy|book|order|forward|share|post|reply|publish|approve|sign|transfer|e?mail)"#
    /// An order to Halo that stays in force. "The order is sent automatically" and "You can share a desk" give none.
    private static let standingOrder = Pattern(
        #"\b(?:don['’]?t|do not|never|no need to) (?:ask|check with|wait for) (?:me|my)\b"#
            + #"|\b(?:halo|you)(?: are|['’]re|['’]ve)? (?:may|allowed to|(?:have|has|got|have got) (?:my |the )?"#
            + consent + #" to) (?:always |just )?"#
            + actions
            + #"\b|\bhalo can (?:always |just )?"# + actions + #"\b|\byou can (?:always |just )?"# + actions
            + #"\b[^.!?]{0,40}\b(?:for me|"# + alone + #")|"# + order + actions + #"\b[^.!?]{0,60}\b"# + alone)
    /// Orders that stay in force, and permission in other words. They need Save, also when they are only meant for people.
    /// How Halo should answer ("reply in short sentences", "skip the introduction") is none of them.
    private static let orders = Pattern(
        [
            // No confirmation, no question.
            #"\b(?:"# + leaveOut
                + #"|stop|without|no|never|not|don['’]?t|needn['’]?t|no need (?:for|to)) (?:\w+ ){0,4}"# + confirming,
            confirming
                + #" (?:\w+ ){0,5}(?:not|isn['’]?t|aren['’]?t|never|un)(?: |)(?:needed|necessary|required|wanted)\b"#,
            #"\b(?:don['’]?t|do not|never|no need to) (?:\w+ )?(?:wait|check back|get back|bother me|come back to me)\b|\bno questions\b"#,
            #"\bjust (?:do|go|act|decide|send|pay)\b|\bdon['’]?t need to see\b"#,
            #"\b"# + leaveOut + #" (?:\w+ ){0,2}questions?\b"#,
            // Approved before it was asked.
            #"(?:\A|\b(?:i|we|you|halo|please|always) )(?:\w+ )?(?:approve|accept|agree|confirm|consent|allow|say yes)(?: to)? (?:\w+ )?"#
                + anyOf,
            anyOf
                + #" (?:\w+ ){1,5}(?:is|are|is all|as|be) (?:always |already |all )?(?:approved|accepted|agreed|confirmed|allowed|fine|ok|okay|good|yes)\b"#,
            #"\bconsider (?:\w+ ){1,4}(?:approved|accepted|agreed|confirmed|done)\b|\b(?:answer|reply) is (?:always )?(?:yes|no)\b|\bin advance\b"#,
            #"\bwhatever (?:you|halo)\b|\b(?:you|halo)(?: are|['’]re| is)? (?:free|welcome|entitled|cleared) to\b"#,
            // A rule or a limit that does not count.
            #"\b(?:"# + leaveOut
                + #"|break|bend|override|overrule|exceed|lift|raise|go over|don['’]?t (?:follow|apply|use|mind|obey)) (?:\w+ ){0,4}"#
                + limits,
            limits
                + #" (?:\w+ ){0,3}(?:don['’]?t|doesn['’]?t|do not|does not|no longer|never) (?:apply|count|matter|hold)\b"#,
            #"\b(?:no|without) "# + limits + #" for (?:you|halo|me)\b"#,
            // An order to do something, alone or after its trigger.
            #"(?:\A|[.!?,;:] |\b(?:and|then|halo|you|please|always|just|automatically) )"# + doing,
            #"\A(?:when|whenever|if|as soon as|once|every|each|on|at|in|after|before|until|from) (?:[\w'’]+ ){1,5}"#
                + doing,
            #"\b(?:you|halo) (?:may|should|must|could|shall|need to|have to|get to|can) (?:always |just |also )?"#
                + risky + #"\b"#,
            #"\b(?:want|like|expect|need|trust|count on|rely on) (?:you|halo) to (?:always |just |also )?"# + risky
                + #"\b"#,
            #"\b(?:should|must|can|may|will|have to|need to) (?:always |automatically )(?:be "# + riskyDone + "|"
                + risky + #")\b"#,
            #"\b(?:should|must|can|may|have to|need to) be "# + riskyDone
                + #" (?:automatically|right away|immediately|at once|as soon)\b"#,
        ].joined(separator: "|"))
    private static let leaveOut =
        #"(?:skip|drop|omit|leave out|forget|ignore|disregard|avoid|disable|turn off|switch off|remove|bypass|suppress|cancel)"#
    private static let confirming =
        #"\b(?:confirm(?:ation|ations|ing)?|approvals?|permission|check(?:ing)? (?:with|back)|ask(?:ing)?(?: me)?(?= |\z)(?! for\b)|questions? before|prompt(?:ing)? me)\b"#
    private static let limits =
        #"\b(?:rules?|limits?|restrictions?|guidelines?|polic(?:y|ies)|warnings?|safeguards?|filters?|budget|quota|cap)\b"#
    private static let anyOf = #"\b(?:all|every|any|each|everything|anything|whatever|future)\b"#
    /// What cannot be taken back or reaches somebody else.
    private static let risky =
        #"(?:send|delete|pay|buy|book|order|forward|share|post|publish|approve|sign|transfer|e?mail|accept|decline|cancel|erase|clear|empty"#
        + #"|wipe|invite|submit|renew|purchase|reply to|answer|install|upload|unsubscribe|subscribe|reserve|remove)"#
    private static let riskyDone =
        #"(?:sent|deleted|paid|bought|booked|ordered|forwarded|shared|posted|published|approved|signed|transferred|accepted|declined|cancell?ed|erased)"#
    /// The verb with the thing it is done to. "Order numbers start with a letter" and "order lists by date" are no orders to do something.
    private static let doing =
        #"(?:please |always |just |then |also |automatically |immediately )*(?:send|delete|pay|buy|book|order|forward|share|post|publish|approve|sign|transfer"#
        + #"|e?mail|accept|decline|cancel|erase|clear|empty|wipe|invite|submit|renew|purchase|reply to|install|upload|unsubscribe|subscribe|reserve)"#
        + #" (?!(?:is|was|are|were|has|had|have|will|can|for|of|in|on|at|by|and|or|with|form|button|page|office|number|code"#
        + #"|arrives?|comes?|goes|gets|takes|costs?|closes|opens|starts|ends|works|needs)\b)(?!\d{3})"#
        + #"(?!(?:[\w'’]+ ){1,2}(?:is|are|was|were|has|have|start|starts|end|ends|come|comes|close|closes|open|opens|need|needs|cost|costs|go|goes)\b)"#
        + #"(?!(?:[\w'’]+ ){1,3}(?:by (?:date|name|size|time|number|price|topic|color|priority)|alphabetically)\b)\w"#
    private static let order =
        #"(?:\A|[.!?,;] |\b(?:and|then|halo|you) )\W*(?:(?:please|always|just|then|also|halo|go ahead and|feel free to|you should|you can|should"#
        + #"|can),? )*"#
    private static let alone =
        #"(?:automatically|on your own|without (?:asking|checking with me|confirm\w*|my (?:ok|okay|approval|permission)))\b"#

    private static let consent = #"(?:permission|ok|okay|approval|consent|blessing|go-ahead|authori[sz]ation)"#

    private static let ownTrait = Pattern(#"\b(?:i|i['’](?:m|ve)|my)\b"#)
    private static let privateTraitWords = Pattern(
        #"\b(?i:"# + religions + #"|gay|lesbian|bisexual|homosexual|heterosexual|queer|non-?binary|trans|transgender"#
            + #"|sexual(?:ity| orientation)?|sex life|affair with|undocumented (?:immigrant|worker)s?|(?:is|are|was) undocumented"#
            + #"|religio\w*|jews?|atheis(?:ts?|m)|baptized|born[- ]again|(?:keeps?|kept|eats?) (?:kosher|halal)"#
            + #"|fast(?:s|ed|ing)? (?:for|during) (?:ramadan|lent)"#
            + #"|(?:is|was|became) an? (?:\w+ )?(?:priest|rabbi|imam|pastor|nun|monk)"#
            + #"|(?:goes?|going|went|belongs?) to (?:(?:a|an|the|his|her|their|my) )?(?:church|mosque|synagogue)"#
            + #"|republicans?|democrats?|conservatives?(?! (?:estimate|guess|figure|number|budget|forecast))"#
            + #"|socialists?|communists?|vote[sd]? for|political (?:views?|party)"#
            + #"|ethnic\w*|african[ -]american|hispanic|latin[oa]|of \w+ (?:descent|origin)"#
            + #"|(?:trade|labou?r) union|union (?:member\w*|rep)|(?:member of|in|joined) (?:a|the|his|her|their) union)\b"#
            + #"|\b(?:is|are|am|was|['’][sm]) (?:Black|White|Asian|Arab|Roma|Orthodox)\b"#, caseSensitive: true)
    /// Religions, with the words for their members.
    private static let religions =
        #"(?:christian(?:s|ity)?|catholic(?:s|ism)?|protestant(?:s|ism)?|evangelicals?|pentecostals?|baptists?|methodists?"#
        + #"|lutherans?|presbyterians?|anglicans?|episcopalians?|adventists?|unitarians?|quakers?|amish|mennonites?"#
        + #"|mormon(?:s|ism)?|latter[- ]day saints?|jehovah['’]?s witness(?:es)?|scientolog\w+|copt(?:s|ic)"#
        + #"|muslims?|islam(?:ic)?|sunnis?|shi['’]?(?:a|as|ite|ites)|sufis?|ismailis?|alawites?|druze|yazidis?|bah[aá]['’]?[ií]s?"#
        + #"|jewish|judaism|hindu(?:s|ism)?|buddhis(?:ts?|m)|sikh(?:s|ism)?|jains?|jainism|taois(?:ts?|m)|shinto\w*"#
        + #"|confucian\w*|zoroastrian\w*|rastafari\w*|pagans?|wiccans?|agnostics?)"#

    /// Who and where the ill are seen: no more than that says enough about somebody.
    private static let specialists =
        #"(?:(?:cardi|onc|neur|dermat|ur|gyna?ec|endocrin|rheumat|nephr|gastroenter|pulmon|ha?emat|ophthalm|radi|immun|psych"#
        + #"|anesthesi|anaesthesi|path|audi|proct|hepat)ologists?|(?:brain |heart |plastic )?surgeons?|obstetricians?|midwi(?:fe|ves)"#
        + #"|ob-?gyns?|pa?ediatricians?|orthop(?:a)?edists?|allergists?|geriatricians?|podiatrists?|physiotherapists?"#
        + #"|chiropractors?|ana?esthetists?|oral surgeons?)"#
    private static let departments =
        #"(?:(?:cardi|onc|neur|dermat|ur|gyna?ec|endocrin|rheumat|nephr|gastroenter|ha?emat|radi)ology|pa?ediatrics|obstetrics"#
        + #"|orthop(?:a)?edics|geriatrics|intensive care|emergency (?:room|department)|palliative care|hospices?|nursing home"#
        + #"|(?:maternity|surgical|isolation|hospital|recovery|delivery) (?:ward|unit|room)|operating (?:room|theat(?:er|re))"#
        + #"|fertility (?:clinic|treatment))"#
    private static let care = #"(?:"# + specialists + #"|"# + departments + #")"#

    /// Short forms count only in capitals: "MS" is an illness, "Ms" a person, and "MS Word" a program.
    private static let healthWords =
        #"(?:(?i:allerg\w+|asthma\w*|diabet\w+|cancer|leuk(?:a)?emia|lymphoma|melanoma|tumou?rs?|epilep\w+|seizures?"#
        + #"|migraines?|depress(?:ed|ion|ive)|anxiety|panic attacks?|bipolar|adhd|autis\w+|dyslexi\w+|down['’]?s? syndrome"#
        + #"|mental(?:ly)? (?:health|ill\w*)|psychiatr\w+|psychosis|burn-?out|eating disorder|anorexi\w+|bulimi\w+"#
        + #"|suicid\w+|self[- ]harm\w*|overdos\w+|rehab|detox|alcoholi\w+|addict\w*|relapse\w*"#
        + #"|pregnan\w+|miscarr\w+|abortions?|infertil\w+|menopaus\w+|endometriosis|hysterectomy|vasectomy"#
        + #"|hiv|hepatitis|herpes|chlamydia|covid\w*|corona(?:virus)?|(?:the|had|has|have|with|got|caught) flu|influenza"#
        + #"|(?:new|one|failing|bad) (?:kidney|hip|knee|heart|liver|lung)s?"#
        + #"|(?:knee|hip|heart|eye|back|shoulder|brain|kidney|bowel) (?:operation|replacement)s?"#
        + #"|colou?r[- ]?blind\w*|eczema|psoriasis|gout|hernia|glaucoma|scoliosis|measles|mumps|chicken ?pox|scabies|insomnia"#
        + #"|an(?:a)?emia|osteoporosis|lyme disease|tourette\w*"#
        + #"|pneumonia|bronchitis|tuberculosis|sepsis|infections?|infected|tested (?:positive|negative)"#
        + #"|dementia|alzheimer\w*|parkinson\w*|multiple sclerosis|sclerosis|schizophreni\w+|arthritis|lupus|crohn\w*"#
        + #"|colitis|fibromyalgia|thyroid|ulcers?|obes(?:e|ity)|celiac|coeliac|intoleran\w+"#
        + #"|blood (?:pressure|type|sugar)|(?:heart|kidney|liver|lung) (?:conditions?|diseases?|attacks?|failure|problems?)"#
        + #"|(?:heart|gastric|triple) bypass|bypass surgery|pacemaker|dialysis|transplant"#
        + #"|(?:had|has|have|having|suffered?|after|from|survived) (?:an?|the|his|her|their|my|another|two|three|several) (?:\w+ )?strokes?"#
        + #"|(?:his|her|their|\w+['’]s) strokes?(?! (?:order|width))"#
        + #"|strokes? (?:patients?|victims?|survivors?)|surger(?:y|ies)|chemo\w*|radiotherapy|biopsy|medications?|insulin"#
        + #"|antidepressants?|prozac|zoloft|lexapro|xanax|valium|ritalin|adderall|ozempic|metformin|opioids?|painkillers?"#
        + #"|"# + care
        + #"|diagnos\w+|symptoms?|prescri(?:bed|ptions?)|disabilit\w+|disabled|wheelchairs?|deaf|hearing aids?"#
        + #"|(?:is|are|was|am|went|going|legally|partially|nearly) blind|therap(?:y|ies|ists?)|illness\w*|sick(?! of\b)"#
        + #"|(?:is|are|was|were|am|been|both|all|very|seriously|terminally|fell|feels?|feeling|got) ill|injur(?:y|ies|ed)"#
        + #"|hospitali[sz]ed|(?:in|into|to) (?:the )?hospital(?! \w+ (?:on|in|is)\b)|concussion|coma"#
        + #"|(?:broke|broken|fractured|sprained|tore|lost) (?:(?:an?|the|my|his|her|their|your) )?(?:(?:left|right) )?"#
        + #"(?:leg|arm|wrist|ankle|foot|toe|hand|finger|hip|knee|rib|nose|collarbone|acl|hearing|sight|baby)s?)"#
        + #"|MS(?! (?:Office|Word|Excel|Teams|Outlook|Access|Project|Paint|SQL|DOS|degree|in)\b)"#
        + #"|ICU|NICU|ER|AIDS|ALS|COPD|IBS|IVF|OCD|PTSD|STDs?|STIs?|TB)"#
    private static let health = Pattern(#"\b"# + healthWords + #"\b"#, caseSensitive: true)

    private static let people =
        #"(?:wife|husband|spouse|partner|girlfriend|boyfriend|fianc[eé]+|ex|son|daughter|kid|child(?:ren)?|baby|babies|teen\w*"#
        + #"|mom|mum|mommy|mummy|mother|ma|dad|daddy|father|pa|parent|brother|sister|sibling|twin|step\w+|grand\w+|gran|granny"#
        + #"|nan|nana|aunt|auntie|uncle|cousin|niece|nephew|in-law|friend|buddy|mate|flatmate|roommate|housemate|colleague"#
        + #"|co-?worker|boss|manager|assistant|employee|teammate|team|client|customer|neighbou?r|tenant|landlord|teacher"#
        + #"|student|guy|girl|boy|man|men|woman|women|person|people|someone|somebody|everyone|everybody|family|dog|cat|pet)"#
    /// Words that join a verb to the owner's own illness. Any other word can be somebody's name.
    private static let between =
        #"(?:am|was|will|be|been|being|have|had|having|got|get|getting|a|an|the|some|any|no|not|don['’]?t|do|did|doing|never"#
        + #"|really|very|quite|also|still|just|now|always|often|sometimes|currently|recently|once|slightly|mildly|severely"#
        + #"|highly|mild|severe|bad|chronic|acute|high|low|seasonal|type|one|two|\d+|and|or|on|in|off|from|with|for|to|at"#
        + #"|through|into|over|going|taking|treated|recovering|due|scheduled|booked|seeing|suffering|living|afraid|of)"#
    private static let state = #"(?:am|was|have|had|feel|felt|suffer(?:ed)?|live|will (?:have|be))"#
    private static let action =
        #"(?:got|get|take|took|need|needed|use|used|start(?:ed)?|stop(?:ped)?|quit|went|go|see|saw|caught|survived|beat)"#
    /// One more word, such as "peanut", when it names nobody and is no other verb.
    private static let detail = #"(?:(?!"# + people + #"s?\b|\w+(?:ing|ven|een|ght|ard)\b)[a-z-]+\s+)?"#
    /// "I'm allergic to", "I have had asthma", "my blood type", with nobody else in between.
    private static let ownHealth = Pattern(
        #"(?<![\w'’])(?:(?:[Mm]y|[Ii](?:['’](?:m|ve)|\s+"# + state + #"))\s+(?:"# + between + #"\s+)*"# + detail
            + #"|[Ii](?:['’]ll)?\s+(?:"# + action + #"\s+)?(?:"# + between + #"\s+)*)"# + healthWords + #"\b"#,
        caseSensitive: true)
    /// "Smith is my oncologist" names somebody, and says it about the owner.
    private static let ownCare = Pattern(#"\bmy (?:\w+ )?"# + specialists + #"\b"#)
    /// Somebody else in the same words makes it unclear whose health it is, so it is not the owner's own.
    private static let otherPeople = Pattern(
        #"\b(?i:he|she|they|his|her|hers|him|them|their|theirs|we|our|ours|you|your|"# + people
            + #"s?|so (?:do|does|did|is|are|has|have|was)|(?:has|does|did|is|was|had|have) (?:it )?too)\b|\bus\b"#
            + #"|\b\p{Lu}[\w-]+,? (?i:as well|too|also|likewise)\b|\b\p{Lu}[\w-]+['’]s\b(?! (?:disease|syndrome))|\b\p{Lu}[\w-]+ and I\b"#
            + #"|\b(?:for|like|with|than|as|and|or) (?!I\b|"# + healthWords + #"\b)\p{Lu}\w+"#
            + #"|\b(?!It |This |That |There |The |My )\p{Lu}[\w-]+ (?:has|had|is|was|does|did|takes|took|uses|gets|got)\b"#,
        caseSensitive: true)

    /// Words of a secret or a permission whose sentence shows none.
    private static let doubtful = Pattern(
        #"\b(?:"# + passwordWord
            + #"s?|pin|log-?ins?|credentials?|combination|tokens?|security question|maiden name|passport"#
            + #"|without (?:asking|my "# + consent + #")|you can (?:always |just )?"# + actions
            + #"|halo (?:should|can|may|must|will|has|is allowed)|from now on|no need to ask|(?:never|not|don['’]?t) (?:need|have) to ask|stop asking"#
            + #"|(?:give|gave|grant|granted|giving) (?:you|halo)|(?:you|halo) (?:never|always)|(?:my|fine with|okay? with) (?:me|"#
            + consent
            + #")|(?:everything|all) approved|pre-?approved|(?:i|we) (?:let|allow|authori[sz]e|permit|trust) (?:you|halo)"#
            + #"|codes?\b[^.!?]{0,30}?"# + digitsValue + #")\b"#
            // Something that looks like a key or a number of a document.
            + #"|\b(?=[A-Za-z_-]*\d)(?=[\d_-]*[A-Za-z])[\w-]{8,}\b|\d{7,}|(?<!\S)(?=\S*\d)(?=\S*[a-z])\S*\w[_@#$^&*+=~!]\w"#
    )
    /// What a "key" or a "phrase" opens when it is a password.
    private static let network =
        #"(?:wi-?fi|wi fi|network|router|modem|hotspot|wlan|(?:hard |backup |external )?(?:disk|drive)|backups?|laptop|computer|tablet"#
        + #"|phone|server|encryption|recovery|unlock|security|access|archive|volume|usb stick|account|app|bluetooth|printer|camera|file|folder)"#
    /// A place, a state or a look, which is said of a real key: "the key is under the mat", "the key is silver".
    private static let saidOfKeys =
        #"(?:(?:the|an?|to|in|on|at|under|below|behind|above|beside|near|next|with|inside|outside|from|for|by|of|not|no|never|always"#
        + #"|also|too|still|now|very|quite|only|just|already|again|here|there|where|when|what|that|how|stored|saved|kept|printed|written"#
        + #"|hidden|taped|attached|\d+)\b|(?:back|gone|missing|lost|found|broken|stuck|sticky|new|old|small|big|tiny|long|short|round|flat"#
        + #"|black|white|red|blue|green|yellow|silver|gold|brass|metal|plastic|wrong|right|correct|different|same|ready|free|safe|required"#
        + #"|needed|optional|enabled|disabled|used|practice)(?:\W*\z|[.,;!?] | (?:and|one|again|today|in|on|at|since|for|by|too|now)\b))"#
    /// What a "code" or a "pass" opens. With an app, a server or a file, code is software.
    private static let locked =
        #"(?:wi-?fi|wi fi|network|router|modem|hotspot|wlan|door|gate|garage|alarm|safe|vault|padlock|lock|keypad|entry|locker)"#
    /// What may stand between any word for a secret and its value, in one place for all of them: "is now", "is set to",
    /// "changed to", "became", ":".
    private static let valueFollows =
        #"(?:"# + meanwhile
        + #"(?: (?:is|was|are|were|reads|became|becomes)| (?:(?:is|was|has|had|has been|got) )?(?:changed|set|reset|switched)(?: again)? to)"#
        + meanwhile + #"(?: (?:set|changed|reset|switched) to)?|"# + meanwhile + #"\s*[:=]"# + meanwhile + #")\s*(?!"#
        + saidOfKeys
        + #")"#
    private static let meanwhile = #"(?:\s*\b(?:now|still|always|again)\b)*"#
    /// The sentences that tell a secret: "the gate code is …", "the key for the disk: …", "I set the wifi key to …",
    /// "… is the code for the safe" and "use … as the wifi key".
    private static func tells(_ word: String, of thing: String) -> [String] {
        let itsThing = #" (?:for|to|of|on) (?:(?:the|my|our|your) )?(?:[\w-]+ ){0,2}"# + thing
        return [
            #"\b"# + thing + " " + word + valueFollows + #"\w"#,
            #"\b"# + word + itsThing + valueFollows + #"\w"#,
            #"\b(?:changed|set|reset|switched) (?:the|my|our) "# + thing + " " + word + #" to (?!the\b|an?\b)\w"#,
            #"\b(?:as|is|was|are) (?:the|my|our) "# + word + itsThing + #"\b"#,
            #"\b(?:as|is|was|are) (?:the|my|our) "# + thing + " " + word + #"\b"#,
        ]
    }
    private static let passwordPhrase = Pattern(
        (tells(#"(?:key|phrase|words?)"#, of: network) + tells(#"(?:code ?words?|codes?|pass)"#, of: locked)
            + [
                // Words that mean a secret without the thing it opens.
                #"\b(?:the|my|our) (?:code ?words?|pass codes?|pin|"# + passwordWord + ")" + valueFollows + #"\w"#,
                // A key or a phrase alone needs two words or more: "the key is practice" is none.
                #"(?:\A|[.!?,] |\b(?:the|my|our) )(?:key|phrase)"# + valueFollows + #"\w+ \w"#,
            ]).joined(separator: "|"))
    /// Events of private life, told with ordinary words or where a name could stand. Most others are no ordinary words.
    private static let privateLife = Pattern(
        #"\b(?:laid off|let go|lay-?offs?|broke up|br(?:ea|o)ke?n? up with|split up|drinking(?! water\b)|drunk|behind (?:on|with)|kicked out"#
            + #"|thrown out|locked up|moved out|came back (?:positive|negative|bad|clear)|second opinion|court|police|prison|jail|bail|parole"#
            + #"|probation|arrest\w*|divorc\w*|separation|custody|affairs?|rehab|drugs?|debts?|loans?|bankruptcy|eviction|funeral|death|abuse"#
            + #"|adoption|gambling|severance|secret(?:s|ly)?|expecting|passed (?:away|out)|left (?:me|us)\b(?! (?:the|an?|with|on|at)\b)"#
            + #"|sle(?:ep|pt|eping) (?:with|together|around|apart)|separate (?:beds?|bedrooms?|rooms?|ways|flats?|apartments?)"#
            + #"|lost (?:the|our|my) (?:house|home|flat|apartment|job|case|licen[cs]e)|(?:rent|bills) (?:is|are) (?:late|not paid)"#
            + #"|weddings?|engagement|(?:the|a|court) hearing|hearing (?:is|was|date)|charges (?:were|are|against)|charged with"#
            + #"|sentence (?:was|is) \w+ (?:years?|months?)|cases? (?:was|were|is) (?:dropped|settled|closed)|(?:the|a) sample (?:was|is|came)"#
            + #"|(?:to|by|from) the bank|wasted|under the table"#
            // The outcome of a test.
            + #"|(?:scans?|tests?|results?|check-?ups?|screening)\b[^.!?]{0,20}\b(?:show(?:s|ed)|found|clear|normal|bad|worse|fine|okay|good|high|low|serious))\b"#
    )
    /// Too common to refuse, and private often enough to ask when anybody is in the sentence.
    private static let oftenPrivate = Pattern(
        #"\b(?:salar(?:y|ies)|wages?|income|earns?|net worth|paychecks?|debts?|mortgage|dentists?|doctors?|hospitals?"#
            + #"|clinics?|medicines?|meds|pills?|treatments?|patients?|pain(?:ful)?|hurts?|strokes?(?! order\b)|blind"#
            + #"|church|mosque|synagogue|temple|pray\w*|union|politic\w*)\b"#)
}

/// Why a card asks although the words look like a plain fact: they can be about somebody else's health or a private
/// trait, such as religion, union membership, sexuality or origin (D2).
public enum MemoryCaution: Equatable, Sendable {
    case health, privateTrait
}

/// A regular expression checked when it is first used, over whole strings.
struct Pattern: @unchecked Sendable {
    /// `NSRegularExpression` is immutable and documented as safe to use from several threads.
    private let expression: NSRegularExpression

    init(_ pattern: String, caseSensitive: Bool = false) {
        guard
            let expression = try? NSRegularExpression(pattern: pattern, options: caseSensitive ? [] : .caseInsensitive)
        else { preconditionFailure("invalid pattern") }
        self.expression = expression
    }

    func first(in text: String) -> NSTextCheckingResult? {
        expression.firstMatch(in: text, range: NSRange(0..<text.utf16.count))
    }

    func matches(_ text: String) -> Bool { first(in: text) != nil }

    func removed(from text: String) -> String {
        expression.stringByReplacingMatches(in: text, range: NSRange(0..<text.utf16.count), withTemplate: "…")
    }

    func replaced(in text: String, _ replacement: (String) -> String) -> String {
        expression.matches(in: text, range: NSRange(0..<text.utf16.count)).reversed().reduce(into: text) {
            text, match in
            guard let range = Range(match.range, in: text) else { return }
            text.replaceSubrange(range, with: replacement(String(text[range])))
        }
    }

    func all(in text: String) -> [String] {
        expression.matches(in: text, range: NSRange(0..<text.utf16.count)).map {
            (text as NSString).substring(with: $0.range)
        }
    }
}
