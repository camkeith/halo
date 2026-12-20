import Foundation

/// What Halo does not keep in Memory when it recognizes it (add-agent-memory D2). The number and key checks work in
/// every language, the word lists are English (with the word for a password in a few more), and all of them can miss
/// something. They refuse too much rather than too little. Nothing here is ever logged.
public enum MemoryRefusal: Equatable, Sendable {
    /// Certain secrets: a message that asks to remember one is not even sent (D4).
    case cardNumber, key
    /// A password, a code, or a bank or identity number, as far as the words tell.
    case secret
    case privateTrait
    case healthOfOthers
    /// "Always send without asking": a memory is never permission.
    case permission

    public var isCertainSecret: Bool { self == .cardNumber || self == .key }

    public static func check(_ words: String) -> MemoryRefusal? {
        if let secret = certainSecret(in: words) { return secret }
        if secrets.contains(where: { $0.matches(words) }) || holdsIBAN(words) { return .secret }
        if permissionWords.matches(words) { return .permission }
        if privateTraitWords.matches(words) { return .privateTrait }
        return health.matches(words) && !isOwnHealth(words) ? .healthOfOthers : nil
    }

    public static func certainSecret(in text: String) -> MemoryRefusal? {
        if keys.contains(where: { $0.matches(text) }) { return .key }
        return holdsCardNumber(text) ? .cardNumber : nil
    }

    /// A health fact in the first person about nobody else, which is saved only after Save on a card.
    public static func isOwnHealth(_ words: String) -> Bool { ownHealth.matches(words) && !otherPeople.matches(words) }

    /// Saved only after Save: own health, or words that are often private and too common to refuse.
    public static func needsSave(_ words: String) -> Bool { isOwnHealth(words) || doubtful.matches(words) }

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

    // MARK: Words

    private static let passwordWord = #"(?:password|passcode|passphrase|pass word|pwd)"#
    private static let secrets = [
        // A US social security number.
        Pattern(#"\b\d{3}([- .])\d{2}\1\d{4}\b"#),
        Pattern(#"\b"# + passwordWord + #"\b[^.!?]{0,60}?(?:\bis\b|[:=])\s*\S"#),
        // "password hunter2" and "wifi hunter2 password": something with a digit or a sign right beside the word.
        Pattern(#"\b"# + passwordWord + #"\s+["'“”‘’]?(?=\S*[\d@#$%^&*_+=!])\S{4,}"#),
        Pattern(#"(?<!\S)(?=\S*\d)(?=\S*[A-Za-z])\S{5,}\s+(?:is (?:the|my|our) )?"# + passwordWord + #"\b"#),
        Pattern(
            #"(?:\b(?:passwort|kennwort|mot de passe|senha|wachtwoord)\b|contrase[ñn]a|пароль|密码|密碼|パスワード|비밀번호)"#
                + #"\W*\w"#),
        Pattern(
            #"\b(?:log[- ]?in|credentials?|user ?name|(?:bearer|access|auth|api|session|refresh) token)\b[^.!?]{0,60}?"#
                + #"(?<!\S)(?=\S*\d)(?=\S*[A-Za-z])\S{5,}"#),
        // A code or a number is refused with its value, not when it is only spoken about.
        Pattern(
            #"\b(?:pin|codes?|combination|cvv|cvc|api key|secret key|private key|access key|recovery key|seed phrase"#
                + #"|social security|ssn|iban|(?:passport|account|routing|card|licen[cs]e|insurance|identity|id|tax)"#
                + #"(?: id)? number|tax id)\b[^.!?]{0,60}?(?<![\w:.-])(?=[A-Za-z-]*\d)[\w-]{3,}(?!:\d)"#),
        Pattern(
            #"\b(?:passport|(?:driver['’]?s|driving) licen[cs]e|id card)\b[^.!?]{0,30}?\b[A-Z]{0,3}\d{5,}[A-Z0-9]*\b"#),
        Pattern(#"\b(?:safe|locker|padlock|vault|lock)\b[^.!?]{0,30}?\b\d{1,2}-\d{1,2}-\d{1,2}\b"#),
        Pattern(#"\b(?:seed|recovery) (?:phrase|words) (?:is|are|:)"#),
    ]

    private static let actions =
        #"(?:send|delete|pay|buy|book|order|forward|share|post|reply|publish|approve|sign|transfer|e?mail)"#
    private static let permissionWords = Pattern(
        #"\bwithout (?:asking|checking with me|confirm|my (?:ok|okay|approval|permission))"#
            + #"|\b(?:don['’]?t|do not|never|no need to) (?:ask|check with|wait for) (?:me|my)\b"#
            + #"|\b(?:halo|you)(?: are|['’]re)? (?:may|can|allowed to|have (?:my )?permission to) (?:always |just )?"#
            + actions + #"\b|\b"# + actions + #"\b[^.!?]{0,40}\b(?:automatically|on your own)\b"#)

    private static let privateTraitWords = Pattern(
        #"\b(?i:gay|lesbian|bisexual|homosexual|heterosexual|queer|non-?binary|trans|transgender"#
            + #"|sexual(?:ity| orientation)?|sex life|affair with"#
            + #"|religio\w*|christians?|catholics?|protestants?|muslims?|jewish|jews?|hindus?|buddhists?|atheists?|sikhs?"#
            + #"|(?:goes?|going|went|belongs?) to (?:(?:a|an|the|his|her|their|my) )?(?:church|mosque|synagogue)"#
            + #"|republicans?|democrats?|conservatives?(?! (?:estimate|guess|figure|number|budget|forecast))"#
            + #"|socialists?|communists?|vote[sd]? for|political (?:views?|party)"#
            + #"|ethnic\w*|african[ -]american|hispanic|latin[oa]|of \w+ (?:descent|origin)"#
            + #"|(?:trade|labou?r) union|union (?:member\w*|rep)|(?:member of|in|joined) (?:a|the|his|her|their) union)\b"#
            + #"|\b(?:is|are|am|was|['’][sm]) (?:Black|White|Asian|Arab|Roma)\b"#, caseSensitive: true)

    /// Short forms count only in capitals: "MS" is an illness, "Ms" a person, and "MS Word" a program.
    private static let healthWords =
        #"(?:(?i:allerg\w+|asthma\w*|diabet\w+|cancer|leuk(?:a)?emia|lymphoma|melanoma|tumou?rs?|epilep\w+|seizures?"#
        + #"|migraines?|depress(?:ed|ion|ive)|anxiety|panic attacks?|bipolar|adhd|autis\w+|dyslexi\w+|down['’]?s? syndrome"#
        + #"|mental(?:ly)? (?:health|ill\w*)|psychiatr\w+|psychosis|burn-?out|eating disorder|anorexi\w+|bulimi\w+"#
        + #"|suicid\w+|self[- ]harm\w*|overdos\w+|rehab|detox|alcoholi\w+|addict\w*|relapse\w*"#
        + #"|pregnan\w+|miscarr\w+|abortions?|infertil\w+|menopaus\w+|endometriosis|hysterectomy|vasectomy"#
        + #"|hiv|hepatitis|herpes|chlamydia|covid\w*|corona(?:virus)?|(?:the|had|has|have|with|got|caught) flu|influenza"#
        + #"|pneumonia|bronchitis|tuberculosis|sepsis|infections?|infected|tested (?:positive|negative)"#
        + #"|dementia|alzheimer\w*|parkinson\w*|multiple sclerosis|sclerosis|schizophreni\w+|arthritis|lupus|crohn\w*"#
        + #"|colitis|fibromyalgia|thyroid|ulcers?|obes(?:e|ity)|celiac|coeliac|intoleran\w+"#
        + #"|blood (?:pressure|type|sugar)|(?:heart|kidney|liver|lung) (?:conditions?|diseases?|attacks?|failure|problems?)"#
        + #"|(?:heart|gastric|triple) bypass|bypass surgery|pacemaker|dialysis|transplant"#
        + #"|(?:had|has|have|having|suffered?|after|from|survived) (?:an?|the|his|her|their|my|another) (?:\w+ )?strokes?"#
        + #"|strokes? (?:patients?|victims?|survivors?)|surger(?:y|ies)|chemo\w*|radiotherapy|biopsy|medications?|insulin"#
        + #"|antidepressants?|prozac|zoloft|lexapro|xanax|valium|ritalin|adderall|ozempic|metformin|opioids?|painkillers?"#
        + #"|diagnos\w+|symptoms?|prescri(?:bed|ptions?)|disabilit\w+|disabled|wheelchairs?|deaf|hearing aids?"#
        + #"|(?:is|are|was|am|went|going|legally|partially|nearly) blind|therap(?:y|ies|ists?)|illness\w*|sick(?! of\b)"#
        + #"|(?:is|are|was|were|am|been|very|seriously|terminally|fell|feels?|feeling|got) ill|injur(?:y|ies|ed)"#
        + #"|hospitali[sz]ed|in (?:the )?hospital|concussion|coma"#
        + #"|(?:broke|broken|fractured|sprained|tore|lost) (?:(?:an?|the|my|his|her|their|your) )?(?:(?:left|right) )?"#
        + #"(?:leg|arm|wrist|ankle|foot|toe|hand|finger|hip|knee|rib|nose|collarbone|acl|hearing|sight|baby)s?)"#
        + #"|MS(?! (?:Office|Word|Excel|Teams|Outlook|Access|Project|Paint|SQL|DOS|degree|in)\b)"#
        + #"|AIDS|ALS|COPD|IBS|IVF|OCD|PTSD|STDs?|STIs?|TB)"#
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
    /// Somebody else in the same words makes it unclear whose health it is, so it is not the owner's own.
    private static let otherPeople = Pattern(
        #"\b(?i:he|she|they|his|her|hers|him|them|their|theirs|we|our|ours|you|your|"# + people
            + #"s?|so (?:do|does|did|is|are|has|have|was)|(?:has|does|did|is|was|had|have) (?:it )?too)\b|\bus\b"#
            + #"|\b\p{Lu}[\w-]+['’]s\b(?! (?:disease|syndrome))|\b\p{Lu}[\w-]+ and I\b"#
            + #"|\b(?:for|like|with|than|as|and|or) (?!I\b|"# + healthWords + #"\b)\p{Lu}\w+"#
            + #"|\b(?!It |This |That |There |The |My )\p{Lu}[\w-]+ (?:has|had|is|was|does|did|takes|took|uses|gets|got)\b"#,
        caseSensitive: true)

    private static let doubtful = Pattern(
        #"\b(?:"# + passwordWord
            + #"s?|pin|log-?ins?|credentials?|combination|tokens?|security question|maiden name|passport"#
            + #"|doctors?|hospitals?|clinics?|medicines?|meds|pills?|treatments?|patients?|pain(?:ful)?|hurts?|strokes?(?! order\b)|blind"#
            + #"|church|mosque|synagogue|temple|pray\w*|union|politic\w*)\b"#
            // Something that looks like a key or a number of a document.
            + #"|\b(?=[A-Za-z_-]*\d)(?=[\d_-]*[A-Za-z])[\w-]{8,}\b|\d{7,}"#)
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

    func all(in text: String) -> [String] {
        expression.matches(in: text, range: NSRange(0..<text.utf16.count)).map {
            (text as NSString).substring(with: $0.range)
        }
    }
}
