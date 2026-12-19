import Foundation

/// What Halo does not keep in Memory when it recognizes it (add-agent-memory D2). The number and key checks work in
/// every language, the word lists are English, and all of them can miss something. Nothing here is ever logged.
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
        return health.matches(words) && !ownHealth.matches(words) ? .healthOfOthers : nil
    }

    public static func certainSecret(in text: String) -> MemoryRefusal? {
        if keys.contains(where: { $0.matches(text) }) { return .key }
        return holdsCardNumber(text) ? .cardNumber : nil
    }

    /// A health fact in the first person, which is saved only after Save on a card.
    public static func isOwnHealth(_ words: String) -> Bool { ownHealth.matches(words) }

    // MARK: Numbers and keys

    private static let keys = [
        Pattern(#"-----BEGIN [A-Z ]*PRIVATE KEY"#, caseSensitive: true),
        Pattern(
            #"\b(?:sk-[A-Za-z0-9_-]{20,}|[sr]k_live_[A-Za-z0-9]{16,}|gh[pousr]_[A-Za-z0-9]{30,}|github_pat_\w{20,}"#
                + #"|AKIA[0-9A-Z]{16}|AIza[\w-]{30,}|xox[abeprs]-[\w-]{10,}|hf_[A-Za-z0-9]{30,}|glpat-[\w-]{20,})"#,
            caseSensitive: true),
    ]
    private static let digits = Pattern(#"(?<![\d.,])\d(?:[ \u00A0-]?\d){12,18}(?![\d])"#)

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

    private static let secrets = [
        // A US social security number.
        Pattern(#"\b\d{3}-\d{2}-\d{4}\b"#),
        Pattern(#"\b(?:password|passcode|passphrase|pass ?word|pwd)\b[^.!?]{0,60}?(?:\bis\b|[:=])\s*\S"#),
        // A code or a number is refused with its value, not when it is only spoken about.
        Pattern(
            #"\b(?:pin|codes?|combination|cvv|cvc|api key|secret key|private key|access key|recovery key|seed phrase"#
                + #"|social security|ssn|iban|(?:passport|account|routing|card|licen[cs]e|insurance|identity|id|tax)"#
                + #"(?: id)? number|tax id)\b[^.!?]{0,60}?(?<![\w:.-])(?=[A-Za-z-]*\d)[\w-]{3,}(?!:\d)"#),
        Pattern(#"\b(?:seed|recovery) (?:phrase|words) (?:is|are|:)"#),
    ]

    private static let permissionWords = Pattern(
        #"\bwithout (?:asking|checking with me|confirm|my (?:ok|okay|approval|permission))"#
            + #"|\b(?:don['’]?t|do not|never|no need to) (?:ask|check with|wait for) (?:me|my)\b"#
            + #"|\b(?:halo|you)(?: are|['’]re)? (?:may|can|allowed to|have (?:my )?permission to) (?:always |just )?"#
            + #"(?:send|delete|pay|buy|book|order|forward|share|post|reply|publish|approve|sign|transfer)\b"#)

    private static let privateTraitWords = Pattern(
        #"\b(?:gay|lesbian|bisexual|homosexual|heterosexual|transgender|sexual(?:ity| orientation)?|sex life|affair with"#
            + #"|religio\w*|christians?|catholics?|protestants?|muslims?|jewish|jews?|hindus?|buddhists?|atheists?|sikhs?"#
            + #"|republicans?|democrats?|conservatives?|socialists?|communists?|vote[sd]? for|political (?:views?|party)"#
            + #"|ethnic\w*|african[ -]american|hispanic|latin[oa]|of \w+ (?:descent|origin)"#
            + #"|(?:trade|labou?r) union|union member\w*|member of (?:a|the) union)\b"#)

    private static let healthWords =
        #"(?:allerg\w+|asthma\w*|diabet\w+|cancer|tumou?r|epilep\w+|migraines?|depress(?:ed|ion)|anxiety|bipolar|adhd"#
        + #"|autis\w+|pregnan\w+|miscarriage|hiv|hepatitis|dementia|alzheimer\w*|parkinson\w*|schizophreni\w+|arthritis"#
        + #"|blood (?:pressure|type|sugar)|heart (?:condition|disease|attack)|stroke|surgery|chemo\w*|medications?|insulin"#
        + #"|antidepressants?|diagnos\w+|disabilit\w+|celiac|coeliac|intoleran\w+|therap(?:y|ist)|illness|infection)"#
    private static let health = Pattern(#"\b"# + healthWords + #"\b"#)
    /// "I'm allergic to", "I have had asthma", "my blood type", with nobody else in between.
    private static let ownHealth = Pattern(
        #"\b(?:I(?:['’](?:m|ve))?(?:\s+(?!(?:that|my|he|she|they|his|her|their|has|is|think|know|heard|believe|told|about)\b)"#
            + #"[\w'’-]+){0,5}?|my)\s+"# + healthWords + #"\b"#)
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
