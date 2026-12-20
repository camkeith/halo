import Foundation

/// The facts about a person that are saved without a question (add-agent-memory D2): job, team, company, project, role,
/// contact through work, meeting habits, birthday, time zone, city, languages, food, hobbies, and how to spell or say a
/// name. No list can name everything private, so this one names what is harmless: every word must be in it, or be a name
/// where a name belongs, and one of them must say which kind of fact it is. Only the thing that somebody works on, likes
/// or sits by can be any ordinary word (`objectStart`). Any other word shows the Save card.
public enum MemoryHarmless {
    /// "my", "sister", "Monday": a word that alone tells nobody which fact it is from.
    public static func isCommon(_ word: String) -> Bool { plain.contains(word) || people.contains(word) }

    static func isOrdinary(_ words: String) -> Bool {
        guard !stillPrivate.matches(words) else { return false }
        let plainer = wantsToSee.replaced(
            in: fondOf.replaced(in: inCharge.replaced(in: words) { $0.hasSuffix(" ") ? "handles " : "handles" }) { _ in
                "likes"
            }
        ) { _ in "wants" }
        let tokens = tokens(phrases.removed(from: plainer).replacingOccurrences(of: "…", with: " … "))
        let lower = tokens.map(bare)
        let object = objectStart(lower)
        var saysKind = object != nil
        for (index, word) in lower.enumerated() {
            // "Jon likes the new intern", "Cameron teaches his son".
            if let object, index >= object,
                isRole(word) && lower[object] != "as" || people.contains(word) || people.contains(single(word))
            {
                return false
            }
            if word.contains("…") || kinds.contains(word) || kinds.contains(single(word)) {
                saysKind = true
            } else if isRole(word) {
                // "Jon is a designer" says it, and so does "Our designer is Jon" with the name.
                saysKind = saysKind || lower[..<index].contains(where: isWords.contains)
            } else if let object, index == object - 1 || index >= object && fits(lower, object: object, at: index) {
                continue
            } else if index + 1 < lower.count, namedThings.contains(single(lower[index + 1])), isPlainObject(word) {
                continue
            } else if plain.contains(word) || people.contains(word) || people.contains(single(word)) || isNumber(word) {
                continue
            } else if languages.contains(word), lower.contains(where: languageWords.contains) {
                saysKind = true
            } else if !isName(tokens, lower, at: index) {
                return false
            } else if let object, index > object,
                lower[object..<index].contains(where: { !isListed($0) && MemoryOrdinaryWords.contains($0) })
            {
                // "Jon writes poems for Cameron".
                return false
            } else if index > 0,
                isWords.contains(lower[index - 1])
                    || lower[index - 1] == "called" && index > 1
                        && lower[index - 2] == "is"
            {
                saysKind = true
            }
        }
        return saysKind
    }

    /// Where the thing starts that somebody works on, likes, studies or sits by: "Jon maintains …", "my sister works at …".
    /// After it any ordinary word will do, unless it can turn the sentence into a private one (`loaded`).
    private static func objectStart(_ lower: [String]) -> Int? {
        // "Email Jon the seating plan", "The slides from Cameron are in the folder".
        if lower.count > 2, requests.contains(lower[0]), !isListed(lower[1]) { return 2 }
        if lower.count > 4, lower[0] == "the", isListed(lower[1]),
            ["from", "by", "of", "for", "with"].contains(lower[2]),
            !isListed(lower[3])
        {
            return 4
        }
        if let favorite = lower.firstIndex(where: { $0 == "favorite" || $0 == "favourite" }) { return favorite + 1 }
        // "Jon is the product owner for checkout".
        if let role = lower.lastIndex(where: { isRole($0) || $0 == "contact" || $0 == "…" }), role + 2 < lower.count,
            ["for", "of"].contains(lower[role + 1]),
            lower[..<role].contains(where: isWords.contains)
        {
            return role + 2
        }
        guard let verb = lower.indices.dropFirst().prefix(4).first(where: { isObjectVerb(lower[$0]) }) else {
            return nil
        }
        // "Jon is based near …", "Cameron usually reads …".
        let subject = lower[..<verb].reversed().drop {
            between.contains($0) || isWords.contains($0) && (lower[verb].hasSuffix("ing") || lower[verb] == "based")
        }
        // "To" starts a wish or a plan, not a thing, except in "moved to the mobile team".
        guard
            subject.allSatisfy({ !plain.contains($0) || ["my", "our", "the", "and", "new", "i", "we"].contains($0) }),
            !subject.isEmpty, verb + 1 < lower.count, lower[verb + 1] != "not",
            lower[verb + 1] != "to" || ["moved", "belongs"].contains(lower[verb])
        else { return nil }
        return verb + 1
    }

    /// The thing itself: up to four ordinary words, none of them after "to", "before" or "his", where a second and often a
    /// private part begins ("Jon edits his time sheets", "Cameron works two shifts to pay the bank").
    private static func fits(_ lower: [String], object: Int, at index: Int) -> Bool {
        let before = lower[object..<index]
        guard isPlainObject(lower[index]), before.count(where: { !isListed($0) }) < 4,
            !before.contains(where: ["his", "her", "their"].contains),
            ["i", "we"].contains(lower[0]) || !before.dropFirst().contains(where: turns.contains)
        else { return false }
        return !pleasureVerbs.contains(lower[object - 1]) || MemoryOrdinaryWords.isForPleasure(lower[index])
            || before.isEmpty && ["old", "new"].contains(lower[index])
    }
    private static let requests = set("call email ask tell remind send give show invite text message meet")
    private static let ownVerbs = set("use drive ride play meet visit call email ask text join help")
    private static let between = set("usually always often sometimes also now will")
    private static let turns = set("to before after when while if so until for")
    private static let pleasureVerbs = set("plays play collects collect goes watches")

    /// In one of the lists that are fine about a person, wherever the word stands.
    private static func isListed(_ word: String) -> Bool {
        plain.contains(word) || kinds.contains(word) || kinds.contains(single(word)) || word.contains("…")
            || isNumber(word)
    }

    /// "Presents" and "presenting".
    private static func isObjectVerb(_ word: String) -> Bool {
        objectVerbs.contains(word)
            || word.hasSuffix("ing") && ["s", "es"].contains { objectVerbs.contains(word.dropLast(3) + $0) }
    }

    /// No word of how somebody does it either: "Cameron reads slowly".
    private static func isPlainObject(_ word: String) -> Bool {
        MemoryOrdinaryWords.contains(word) && (!word.hasSuffix("ly") || ["weekly", "daily", "monthly"].contains(word))
            && !loaded.contains(word) && !loaded.contains(single(word))
    }

    private static func isRole(_ word: String) -> Bool { jobs.contains(word) || jobs.contains(single(word)) }

    /// Where a name can stand: at the start, after another name or a relative, and after words such as "with" or "at".
    /// After "has", "takes" or "is" an unknown word with a capital is as often an illness, a faith or an origin.
    private static func isName(_ tokens: [String], _ lower: [String], at index: Int) -> Bool {
        if index == 0 { return true }
        guard tokens[index].first?.isUppercase == true else { return false }
        let before = lower[index - 1]
        if index == 1, requests.contains(before) { return true }
        if index == 2, ["i", "we"].contains(lower[0]), ownVerbs.contains(before) { return true }
        if before == "the" || isWords.contains(before),
            lower.contains(where: ["favorite", "favourite", "nickname"].contains)
        {
            return true
        }
        if index == 1, !plain.contains(before), !kinds.contains(before) { return true }
        if index + 1 < lower.count, namedThings.contains(single(lower[index + 1])) { return true }
        // "Our designer is Jon", but not "is Kurdish": an origin or a faith ends like that, and so do a few names that ask.
        if isWords.contains(before) {
            return lower[..<(index - 1)].contains {
                isRole($0) || $0.contains("…") || ["contact", "boss", "teammate", "colleague"].contains($0)
            }
                && !origin.matches(lower[index])
        }
        if people.contains(before) || before.contains("…")
            || before == "like"
                && lower.contains(where: { $0.hasPrefix("pronounce") || $0.hasPrefix("sound") })
            || before == "on" && index >= 2 && ["runs", "run", "built"].contains(lower[index - 2])
            || [
                "under", "and", "to", "for", "by", "called", "than", "or", "leads", "led", "runs", "manages", "managed",
            ]
            .contains(before)
        {
            return true
        }
        guard ["with", "at", "in", "near", "of", "from"].contains(before) else { return false }
        if index >= 2, isWords.contains(lower[index - 2]), index == 2 || !namedThings.contains(lower[index - 3]) {
            return false
        }
        return before == "with" || before == "of" || lower.contains(where: placed.contains)
    }

    private static func tokens(_ words: String) -> [String] {
        words.split { !($0.isLetter || $0.isNumber || "'’-:.,…".contains($0)) }
            .map { String($0).trimmingCharacters(in: CharacterSet(charactersIn: "'’-:.,")) }.filter { !$0.isEmpty }
    }

    /// The words in small letters, without a possessive ending and without what was taken out ("…").
    static func words(in text: String) -> [String] {
        tokens(text.replacingOccurrences(of: "…", with: " ")).flatMap { token in
            let word = token.lowercased().replacingOccurrences(of: "’", with: "'")
            if MemoryOrdinaryWords.contains(word) { return [word] }
            return bare(token).split { "-.,:".contains($0) }.map(String.init)
        }
    }

    private static func bare(_ token: String) -> String {
        let word = token.lowercased().replacingOccurrences(of: "’", with: "'")
        return word.hasSuffix("'s") ? String(word.dropLast(2)) : word.hasSuffix("'") ? String(word.dropLast()) : word
    }

    private static func single(_ word: String) -> String { word.hasSuffix("s") ? String(word.dropLast()) : word }

    private static func isNumber(_ word: String) -> Bool {
        word.first?.isNumber == true && number.matches(word)
    }
    private static let origin = Pattern(#"(?:ish|ese|ian|ean|can|ic|an|ist|i)\z"#)
    private static let number = Pattern(#"\A\d[\d:.,-]*(?:am|pm|st|nd|rd|th|k|h)?\z"#)

    private static func set(_ words: String) -> Set<String> {
        Set(words.split(whereSeparator: \.isWhitespace).map(String.init))
    }

    private static let inCharge = Pattern(
        #"\b(?:is|are|was) (?:in charge of|responsible for)\b|\b(?:is taking|takes|took) over\b|\bhas (?=the (?:\w+ (?:until|till|on|at)|latest|final|current|first|second)\b)"#
            + #"|\b(?:gave|gives|sent|sends|showed) (?:me|us)(?= (?:the|an?)\b)|\blooks? after\b|\btakes? care of\b|\bheads\b"#
    )
    private static let wantsToSee = Pattern(#"\bwants? to (?:see|review|check|get)(?= (?:the|an?|all)\b)"#)
    private static let fondOf = Pattern(#"\bis an? (?:big |huge )?fan of\b|\bis (?:into|fond of)\b"#)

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
            #"\b(?:shift|store|hr) managers?\b|\bteam lead(?:er)?s?\b|\b(?:birthday|launch|office|holiday|summer|farewell) party\b"#,
            #"\bgo(?:es)? to (?-i:(?:\p{Lu}\w+ )+(?:School|College|University|Elementary|Academy|High|Kindergarten)\b)"#,
            #"\b(?:dark|light) mode\b|\bcomes? in (?=at\b)|\bhas (?:no|a silent) [a-z]\b(?!['’])|\b(?:point|contact) person\b|(?<=speaks \w{4,12}) at home\b"#,
            #"\bon the (?:late|early|morning|evening|night) shift\b|\b(?:"# + days
                + #")s? off\b|\btakes? the minutes\b"#,
            #"\b(?:prefers|likes|wants) to be called\b|\bhas (?:one|two|three|a double|an?) [a-z]s?\b(?!['’])|\b(?:\d+|two|three|four|five|six|seven|eight|nine|ten|twelve|twenty) people\b"#,
            #"\bis free (?=(?:after|until|before|at)\b)"#,
            #"(?<!lives )\bon (?-i:\p{Lu}\w+ (?:Street|Road|Avenue|Square))\b"#,
            #"\bfrom home\b|\ba (?:little|bit of) (?=(?:"# + languageNames
                + #")\b)|\b(?:cycles|bikes|walks|drives|commutes) to work\b"#,
            #"\bturn(?:s|ed) \d\d\b|\bwill be (?:late|early|out|off|away|back) (?=(?:on|until|next|this|tomorrow|at)\b)"#,
            #"\bin (?:first|second|third|fourth|fifth|sixth|seventh|eighth|ninth|tenth|\d+th) grade\b|\bwith an? \w+ [a-z]\b(?!['’])"#,
            #"\b(?:gives|gave|is giving|will give) (?:an?|the|his|her) (?:talk|presentation|demo|tour|training|workshop|lecture)\b"#,
            #"\bnot (?=(?:coffee|tea|meat|fish|milk|beef|pork|email|phone|paper)\b)"#,
            #"\btakes? (?:piano|guitar|violin|cello|drum|singing|music|dance|ballet|karate|tennis|golf|swimming|language|cooking) (?:lessons|classes)\b"#,
            #"\bis short for\b|\bthe [a-z] in \w+ is silent\b|\bis silent\b|\bnext to (?=\p{Lu})"#,
            #"\bcomes? (?=(?:on|at|in|every|back on) (?:\d|"# + days + #"))"#,
            #"\btakes? (?=(?:the|an?|his|her|their) (?:\S+ )?(?:train|bus|car|bike)\b|notes\b)"#,
            #"\b(?:works? in|leads|runs) hr\b|\bbusiness partner\b|\b(?:is|was) an? (?:lawyer|nurse|dentist|judge|vet)\b"#,
            #"\bmy (?:wife|husband|partner|girlfriend|boyfriend)\b(?=['’]s birthday| (?:works|plays|likes|prefers|speaks|teaches|studies|bakes|cooks))"#,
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
            // Somebody else's things, a second life, how much somebody eats or drinks, and whom they spend their time with.
            + #"|\b(?:has|have|had|keeps?|kept|borrow(?:s|ed)|took|reads?|opens?) (?:(?:all|both|one) of )?(?:my|our|[\w-]+['’]s)\b"#
            + #"|\b(?:two|three|both|second|another|double|extra|other|different) (?:\w+ )?(?:jobs?|phones?|calendars?|laptops?|e?mails?"#
            + #"|accounts?|apartments?|cars?|names?|computers?|teams?)\b"#
            + #"|\b(?:never|hardly|barely|rarely|only|always|less|still|again|often|sometimes) (?:eats?|drinks?|ate|drank|has (?:lunch|dinner))\b"#
            + #"|\b(?:eats?|ate|eating|drinks?|drank|drinking) (?:[\w-]+ ){0,3}(?:once|twice|less|more|most|only|never|late|every|before|during"#
            + #"|after|all|alone|too|daily|always|often|at (?:work|night|\w+['’]s))\b|\b(?:eats?|drinks?) (?:and|in|at|with|from)\b"#
            + #"|\boff the books\b|\bon the run\b|\bfood stamps\b|\bcook(?:s|ed) the books\b|\bfor (?:hours|days|weeks|years)\b|\bhas no\b|\bhave no\b|\btime with\b|(?<!\A)(?<!\A(?:i|we) (?:have|had) )\b(?:breakfast|lunch|dinner|coffee|tea|drinks?|walks?|weekends?|evenings?|nights?|holidays?|vacation|trips?|travels?|flies|fly"#
            + #"|drives?|commutes?|swims?|hikes?|plays?|cooks?|stays?|sits|movies?|concerts?|museums?) (?:[\w-]+ ){0,4}with\b"#
            + #"|\bvisits? (?:my|his|her|their|our|(?-i:\p{Lu}))|\b(?:has|have|gets?) an? budget\b|\b(?:sunday|bible) school\b"#
            + #"|\b(?:lik|lov|enjoy|prefer|hat|want)(?:e|es|s|ed)? (?:to )?(?:work|be)(?:ing)? with\b"#
            + #"|\b(?:"# + relatives + #") of\b|\bshar(?:e|es|ed|ing) (?:an?|the|one|his|her|my) rooms?\b"#)
    private static let relatives =
        #"children|child|kids|kid|mother|father|mom|mum|dad|son|daughter|brother|sister|cousin|aunt|uncle|niece|nephew|friend|colleague|neighbou?r"#
        + #"|client|customer|assistant|teacher"#

    private static let objectVerbs = set(
        """
        updates updated maintains maintained orders ordered translates translated presents presented hosts hosted writes
        wrote designs designed builds built tests tested fixes fixed reviews reviewed approves approved answers answered
        handles handled organizes organized organises organised prepares prepared plans planned manages managed drafts
        drafted edits edited publishes published deploys deployed installs installed prints printed schedules scheduled
        books booked coordinates coordinated launches launched paints painted cleans cleaned repairs repaired documents
        documented archives archived uploads uploaded creates created migrates migrated researches compiles labels packs
        delivers delivered configures configured runs leads led opens closes supervises supervised reports
        prefers prefer likes like loves love enjoys enjoy studies study studied teaches taught plays play collects wants
        reads found keeps sets chose picks picked watches follows explains explained goes closed opened sent added removed renamed merged finished started learns learn learning
        working covers covered owns bakes baked cooks cooked grows grew reading does knows signs signed use need want like prefer collect handle write
        works worked sits based belongs moved
        """)
    /// Ordinary words that say something private, or may, as soon as they are said about a person.
    private static let loaded = set(
        """
        money cash wine beer bar club night dark rough hard alone late again still wrong bad worse worst poor weak lost
        broken dirty trouble problem mistake fail failed error issue sleep slept bedroom hide hidden hid forgot strange
        slow lazy less little enough nothing nobody none without against because instead outside quit stop stopped
        miss missed leave left leaving lose love hate gets got care careful away apart back home house apartment flat
        party key keys phone me him her them us mine yours attention help quiet silent warning complaint security legal
        never real fake false copied ring bottle reason truth everything anything resume cv high low clean wet hot cold heavy thin thick tender soft
        """)
    private static let isWords = set("is are was were be been as becomes became")
    private static let languageWords = set(
        "speaks speak spoke learns learning learn writes reads teaches translates food lessons lesson class")
    /// What can follow the name of a place or a company: "the Boston office", "Thai food".
    private static let namedThings = set(
        "office team project account contract client contact food restaurant music time branch meeting release launch event"
            + " room conference training campaign website app report demo school building department group server system service"
            + " tool file list panel committee board page channel plan guide choir band orchestra")
    /// With one of these, "at", "in", "from" and "the" name a place or a company.
    private static let placed = set(
        "based flight train work works worked working leads led runs manages managed started joined lives lived office team project desk"
            + " contract account contact client conference flies travels trip class teacher engineer designer manager")

    private static let plain = set(
        """
        a an the and or of to for from with at in on by as is are was were be been will would can has have had his her their
        my our your he she they him them me i we us you its this that these those until till since before after between
        during about around over under than more most less very always usually often sometimes also both each
        every all now already first second third next last new old best main other same own one two three four five six
        seven eight nine ten eleven twelve half once twice together well who which how when what where
        monday tuesday wednesday thursday friday saturday sunday mondays tuesdays wednesdays thursdays fridays saturdays
        sundays january february march april may june july august september october november december week weeks weekend
        weekends month months year years day days hour hours minute minutes morning mornings afternoon afternoons evening
        evenings noon today tomorrow yesterday spring summer autumn winter quarter am pm time times daily weekly monthly
        yearly called early earlier later inch short long big small quick fast brief good great favorite favourite quiet
        red green blue yellow orange purple pink grey gray brown silver moved needs need wants want wanted likes
        like loves love hates hate dislikes prefers prefer enjoys enjoy uses use asks ask asked comes coming brings bring
        sits sit end ends ended due under main gets get makes make made keeps knows know shares share same
        """)
    private static let people = set(
        """
        mother father mom mum dad son daughter kid kids child children brother sister cousin aunt uncle niece nephew
        grandmother grandfather grandma grandpa friend colleague coworker co-worker neighbor neighbour boss landlord tenant
        parents parent teammate roommate flatmate housemate classmate guest visitor
        """)
    private static let jobs = set(
        """
        manager director ceo cto cfo coo founder engineer developer designer teacher professor chef cook plumber electrician
        carpenter mechanic accountant assistant intern editor writer author architect photographer musician painter driver
        pilot gardener receptionist secretary recruiter contractor consultant analyst scientist researcher programmer
        librarian journalist translator salesperson buyer trainer host speaker coordinator supervisor lead leader head
        freelancer student owner guest visitor nurse firefighter baker farmer barber hairdresser interviewer client customer
        """)
    private static let languages = set(
        """
        english german french spanish italian portuguese dutch polish swedish norwegian danish finnish japanese chinese
        mandarin korean thai vietnamese greek czech russian ukrainian turkish hindi arabic
        """)
    /// With a capital each, for a pattern.
    static let languageNames = languages.sorted().map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(
        separator: "|")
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
        joined joins join proposal table tables format celsius fahrenheit based belongs moved studies studied
        name named spelled spelling spells spell pronounced pronunciation nickname initials birthday born
        timezone zone pacific eastern gmt utc cet est pst available online remote reachable vacation holiday visiting
        commutes train bus bike car truck lives lived fly flies flight flights travels trip
        coffee tea water juice lunch dinner breakfast pizza pasta sushi salad soup cake cakes bread chocolate cheese fruit
        vegetables rice curry tacos burgers food spicy sweet restaurant vegetarian vegan meat fish eat eats bakery bakes bake
        guitar piano violin drums football soccer tennis basketball baseball golf chess cycling hiking hikes climbing climbs
        sailing sails surfing surfs skiing skis swimming swims yoga photography gardening cooking cooks baking reading reads
        read music concert movie movies film films game games puzzle puzzles map maps stamps garden painting paints draws sings
        knitting knits fishing camping pottery marathon museum museums art band plays play collects collect collecting
        speaks speak learns learning teaches teaching taught school class college university gift dog cat pet
        lands fluent choir orchestra surname arrives arrive server database extension service panel committee pronounces mac macbook iphone ipad excel figma keynote github notion google slack zoom teams drives drive
        """)
}
