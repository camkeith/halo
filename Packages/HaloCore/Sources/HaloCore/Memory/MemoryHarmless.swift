import Foundation

/// The facts about a person that are saved without a question (add-agent-memory D2): job, team, company, project, role,
/// contact through work, meeting habits, birthday, time zone, city, languages, food, hobbies, and how to spell or say a
/// name. No list can name everything private, so this one names what is harmless: every word must be in it, or be a name
/// where a name belongs, and one of them must say which kind of fact it is. Any other word shows the Save card.
public enum MemoryHarmless {
    /// "my", "sister", "Monday": a word that alone tells nobody which fact it is from.
    public static func isCommon(_ word: String) -> Bool { plain.contains(word) || people.contains(word) }

    static func isOrdinary(_ words: String) -> Bool {
        guard !stillPrivate.matches(words) else { return false }
        let shortened = phrases.removed(from: words).replacingOccurrences(of: "…", with: " … ")
        let tokens = shortened.split { !($0.isLetter || $0.isNumber || "'’-:.,…".contains($0)) }
            .map { String($0).trimmingCharacters(in: CharacterSet(charactersIn: "'’-:.,")) }.filter { !$0.isEmpty }
        let lower = tokens.map(bare)
        var saysKind = false
        for (index, word) in lower.enumerated() {
            if word.contains("…") || kinds.contains(word) || kinds.contains(single(word)) {
                saysKind = true
            } else if jobs.contains(word) || jobs.contains(single(word)) {
                // "Our designer is …" says nothing yet, "Jon is a designer" does.
                saysKind = saysKind || lower[..<index].contains(where: isWords.contains)
            } else if plain.contains(word) || people.contains(word) || people.contains(single(word)) || isNumber(word) {
                continue
            } else if languages.contains(word), lower.contains(where: languageWords.contains) {
                saysKind = true
            } else if !isName(tokens, lower, at: index) {
                return false
            }
        }
        return saysKind
    }

    /// Where a name can stand: at the start, after another name or a relative, and after words such as "with" or "at".
    /// After "has", "takes" or "is" an unknown word with a capital is as often an illness, a faith or an origin.
    private static func isName(_ tokens: [String], _ lower: [String], at index: Int) -> Bool {
        if index == 0 { return true }
        guard tokens[index].first?.isUppercase == true else { return false }
        let before = lower[index - 1]
        if index == 1, !plain.contains(before), !kinds.contains(before) { return true }
        if index + 1 < lower.count, namedThings.contains(single(lower[index + 1])) { return true }
        if people.contains(before)
            || ["and", "to", "for", "by", "called", "than", "or", "leads", "led", "runs", "manages", "managed"]
                .contains(before)
        {
            return true
        }
        guard ["with", "at", "in", "near", "of", "from"].contains(before) else { return false }
        if index >= 2, isWords.contains(lower[index - 2]) { return false }
        return before == "with" || before == "of" || lower.contains(where: placed.contains)
    }

    private static func bare(_ token: String) -> String {
        let word = token.lowercased().replacingOccurrences(of: "’", with: "'")
        return word.hasSuffix("'s") ? String(word.dropLast(2)) : word.hasSuffix("'") ? String(word.dropLast()) : word
    }

    private static func single(_ word: String) -> String { word.hasSuffix("s") ? String(word.dropLast()) : word }

    private static func isNumber(_ word: String) -> Bool {
        word.first?.isNumber == true && number.matches(word)
    }
    private static let number = Pattern(#"\A\d[\d:.,-]*(?:am|pm|st|nd|rd|th|k|h)?\z"#)

    private static func set(_ words: String) -> Set<String> {
        Set(words.split(whereSeparator: \.isWhitespace).map(String.init))
    }

    /// Phrases that are harmless as a whole, with a word that alone is not.
    private static let phrases = Pattern(
        [
            #"\bgoes (?=by\b)|\bhead of\b|\btime ?zones?\b|\brhymes with\b|\bwith an? [A-Z]\b|\bused to (?=work|lead|run|play)"#,
            #"\b(?:works?|working|worked) (?:from home|remotely|part[- ]time|full[- ]time)\b"#,
            #"\bon (?:vacation|holiday)\b|\bout of (?:the )?office\b|\bgoes to (?:work|the office|school)\b"#,
            #"\b(?:is|are|will be) (?:off|out|back|away|free|busy) (?:(?:on|until|at|every) (?=\d|noon|(?:mon|tues|wednes|thurs"#
                + #"|fri|satur|sun)day|(?:"# + days + #") \d)|(?=(?:this|next) week)|in (?=(?:"# + days
                + #"|week)\b)|(?=on (?:"#
                + days + #")s?\b))"#,
            #"\bleaves (?:work|the office|early)(?= (?:at|on|every|before)\b)|\bhours (?:ahead|behind)(?: of)?\b"#,
            #"\bdrinks? (?:(?:his|her|their|only|a lot of) )?(?:black |green |iced )?(?:coffee|tea|water|juice)"#
                + #"(?: (?:black|with milk|with sugar|without sugar|without milk))?\b"#,
            #"\b(?:do not|does not|don['’]t|doesn['’]t) (?=(?:like|read|answer|use|eat (?:meat|fish))\b)"#,
            #"\b(?:reports?|invoices?|contracts?|e?mails?|copy|copies|files?|documents?|lists?|orders?) goe?s? (?=to\b)"#,
            #"\b(?:shift|store|hr) managers?\b"#,
            #"\bcomes? (?=(?:on|at|in|every|back on) (?:\d|"# + days + #"))"#,
            #"\btakes? (?=(?:the|an?|his|her|their) (?:\S+ )?(?:train|bus|car|bike)\b|notes\b)"#,
            #"\b(?:works? in|leads|runs) hr\b|\bbusiness partner\b|\b(?:is|was) an? (?:lawyer|nurse|dentist|judge|vet)\b"#,
            #"\bmy (?:wife|husband|partner|girlfriend|boyfriend)\b(?=['’]s birthday| (?:works|plays|likes|speaks|teaches))"#,
        ].joined(separator: "|"))
    private static let days =
        #"(?:mon|tues|wednes|thurs|fri|satur|sun)day|january|february|march|april|may|june|july|august|september|october"#
        + #"|november|december"#

    /// Made of harmless words only, and still nothing to keep without a question: feelings about a person or a job, a job
    /// search, a home and who shares it, family ties, and talks with the personnel department.
    private static let stillPrivate = Pattern(
        #"\b(?:lov|lik|hat|dislik|miss|want|prefer|enjoy|need|know|trust)(?:e|es|ed|s)? (?:(?:my|his|her|their|our|the|an?|working"#
            + #"|to work|with|for) ){0,3}(?:him|her|them|me|you|us|job|work|team|company|office|boss|manager|"#
            + relatives
            + #")(?:['’]?s)?(?! (?:chair|space|park|party|email)\b)\b"#
            + #"|\b(?:mak(?:e|es|ing)|made|gets?|got|uses?|needs?|paid|pays?) (?:(?:about|around|over|almost|nearly) )?(?:[$€£]?\d[\d.,]*k?|one|two"#
            + #"|three|half|more|less|most|both|every|before|after)\b|\bneeds? to\b|\b(?:can|could) (?:only|work)\b|\bhalf (?:a )?days?\b"#
            + #"|\bnew (?:job|role|company|position)\b|\binterviews?(?:ed)? (?:at|with|for)\b|\bdates?\b(?= \p{Lu}| (?:my|his|her|our)\b)"#
            + #"|\bneeds? (?:food|water|juice|lunch|cake|fruit|sweet)\b|\blast in\b|\b(?:support|special) class\b|\bcalled about\b"#
            + #"|\b(?:dog|cat) (?:leads|helps)\b|\bfinish(?:es|ed)? with\b|\bnever at\b|\b(?:two|three|four|several) jobs\b"#
            + #"|\b(?:with|to|from) hr\b|\bliv(?:e|es|ed|ing)\b(?! (?:in|near|close to) (?-i:\p{Lu}))"#
            + #"|\b(?:"# + relatives + #") of\b|\bshar(?:e|es|ed|ing) (?:an?|the|one|his|her|my) rooms?\b"#)
    private static let relatives =
        #"children|child|kids|kid|mother|father|mom|mum|dad|son|daughter|brother|sister|cousin|aunt|uncle|niece|nephew|friend|colleague|neighbou?r"#
        + #"|client|customer|assistant|teacher"#

    private static let isWords = set("is are was were be been as becomes became")
    private static let languageWords = set(
        "speaks speak spoke learns learning learn writes reads teaches translates food lessons lesson class")
    /// What can follow the name of a place or a company: "the Boston office", "Thai food".
    private static let namedThings = set(
        "office team project account contract client contact food restaurant music time branch meeting release launch event"
            + " room conference training campaign website app report demo")
    /// With one of these, "at", "in", "from" and "the" name a place or a company.
    private static let placed = set(
        "work works worked working leads led runs manages managed started joined lives lived office team project desk"
            + " contract account contact client conference flies travels trip class teacher engineer designer manager")

    private static let plain = set(
        """
        a an the and or of to for from with at in on by as is are was were be been will would can has have had his her their
        my our your he she they him them me i we us you its this that these those until till since before after between
        during about around over under than more most less very always usually often sometimes never also both each
        every all now already first second third next last new old best main other same own one two three four five six
        seven eight nine ten eleven twelve half who which how when what where
        monday tuesday wednesday thursday friday saturday sunday mondays tuesdays wednesdays thursdays fridays saturdays
        sundays january february march april may june july august september october november december week weeks weekend
        weekends month months year years day days hour hours minute minutes morning mornings afternoon afternoons evening
        evenings noon today tomorrow yesterday spring summer autumn winter quarter am pm time times daily weekly monthly
        yearly called early earlier later inch short long big small quick fast brief good great favorite favourite quiet
        red green blue yellow orange purple pink grey gray brown silver moved needs need wants want wanted likes
        like loves love hates hate dislikes prefers prefer enjoys enjoy uses use asks ask asked comes coming brings bring
        sits sit gets get makes make made keeps knows know shares share same
        """)
    private static let people = set(
        """
        mother father mom mum dad son daughter kid kids child children brother sister cousin aunt uncle niece nephew
        grandmother grandfather grandma grandpa friend colleague coworker co-worker neighbor neighbour boss landlord tenant
        parents parent teammate guest visitor
        """)
    private static let jobs = set(
        """
        manager director ceo cto cfo coo founder engineer developer designer teacher professor chef cook plumber electrician
        carpenter mechanic accountant assistant intern editor writer author architect photographer musician painter driver
        pilot gardener receptionist secretary recruiter contractor consultant analyst scientist researcher programmer
        librarian journalist translator salesperson buyer trainer host speaker coordinator supervisor lead leader head
        freelancer student  firefighter baker farmer barber hairdresser interviewer client customer
        """)
    private static let languages = set(
        """
        english german french spanish italian portuguese dutch polish swedish norwegian danish finnish japanese chinese
        mandarin korean thai vietnamese greek czech russian ukrainian turkish hindi arabic
        """)
    private static let kinds = set(
        """
        lead leads led leading leader manage manages managed managing run runs running own owns owner works work worked
        working job role team company department division branch project product account contact contract invoice budget
        report reports slide slides deck presentation document doc spreadsheet page site website app design redesign release
        launch demo ticket task list plan schedule calendar agenda meeting call calls standup stand-up sync review reviews
        interviewer office desk floor printer laptop phone computer email emails mail text chat message pdf link template
        venue event conference workshop training supplier vendor sales marketing finance legal support billing engineering
        operations qa data numbers number notes note rooms fastest login newsletter
        approve approves approved send sends sent write writes wrote check checks book books booked handle handles handled
        organize organizes organise organises plans prepare prepares present presents hosts build builds built designs
        draft drafts edit edits attend attends start starts started finish finishes answer answers reply replies meet meets
        joined
        name named spelled spelling spells spell pronounced pronunciation nickname initials birthday born
        timezone zone pacific eastern gmt utc cet est pst available online remote reachable vacation holiday visiting
        commutes train bus bike car truck lives lived fly flies flight flights travels trip
        coffee tea water juice lunch dinner breakfast pizza pasta sushi salad soup cake cakes bread chocolate cheese fruit
        vegetables rice curry tacos burgers food spicy sweet restaurant vegetarian vegan meat fish eat eats bakery bakes bake
        guitar piano violin drums football soccer tennis basketball baseball golf chess cycling hiking hikes climbing climbs
        sailing sails surfing surfs skiing skis swimming swims yoga photography gardening cooking cooks baking reading reads
        read music concert movie movies film films game games puzzle puzzles map maps stamps garden painting paints draws sings
        knitting knits fishing camping pottery marathon museum museums art band plays play collects collect collecting
        speaks speak learns learning teaches teaching taught school class college university party gift dog cat pet
        macbook iphone ipad excel figma keynote github notion google slack zoom teams drives drive
        """)
}
