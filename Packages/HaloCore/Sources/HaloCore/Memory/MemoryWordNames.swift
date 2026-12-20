import Foundation

/// Ordinary words that are also given names or surnames, and the places in a sentence where they name somebody
/// (add-agent-memory D2): before a verb without an article, before 's, and after "Miss". The place counts as much as the
/// list: a verb that only people do makes any word without an article a possible name. "The hall opens at nine" has the
/// article, so it is about the hall.
enum MemoryWordNames {
    static func nameSomebody(in words: String) -> Bool {
        clauses.replaced(in: words) { _ in "\n" }.split(separator: "\n").contains { clause in
            let tokens = clause.split(separator: " ")
                .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "\"“”„'‘’().,…-")) }
                .map { $0.isEmpty ? "…" : $0 }
            return tokens.indices.contains { isName(tokens, at: $0) }
        }
    }

    private static func isName(_ tokens: [String], at index: Int) -> Bool {
        let lower = tokens.map { $0.lowercased().replacingOccurrences(of: "’", with: "'") }
        let word = lower[index]
        let before = index > 0 ? lower[index - 1] : nil
        guard word.first?.isLetter == true else { return false }
        let hasArticle =
            before.map(articles.contains) == true
            || index > 1 && articles.contains(lower[index - 2]) && before.map(MemoryOrdinaryWords.contains) == true
        if word.hasSuffix("'s") { return !hasArticle && !notPossessive.contains(String(word.dropLast(2))) }
        let isWritten = tokens[index].first?.isUppercase == true && index > 0
        if isWritten, months.contains(word), isWhoNotWhen(lower, at: index) { return true }
        let isListed = names.contains(word)
        // A clause starts here, or somebody wrote the word as a name.
        guard index == 0 || before == "miss" || openers.contains(before ?? "") || isWritten && isListed, !hasArticle,
            index + 1 < lower.count
        else { return false }
        let isMaybeThing = things.contains(word)
        if isMaybeThing, before == "and" { return false }  // "Red and grey is the brand."
        if isListed, !isMaybeThing, ["from", "and", "who"].contains(lower[index + 1]) { return true }
        guard
            let verb = lower[(index + 1)...].firstIndex(where: { !adverbs.contains($0) && !$0.hasSuffix("ly") })
        else { return false }
        // "Price lists are", "Summer tests start".
        if verb == index + 1, lower[verb].hasSuffix("s"), verb + 1 < lower.count, pluralVerbs.contains(lower[verb + 1])
        {
            return false
        }
        if isListed {
            guard isFinite(lower[verb]) else { return false }
            return
                !(isMaybeThing && thingVerbs.contains(lower[verb])
                && lower[(verb + 1)...].contains(where: saidOfThings.contains))
        }
        return personVerbs.contains(lower[verb]) && !neverNames.contains(word) && !word.hasSuffix("ing")
    }

    /// "The bag belongs to May" and "We told May", but not "in May", "from April to June" or "starts May 3".
    private static func isWhoNotWhen(_ lower: [String], at index: Int) -> Bool {
        let before = lower[index - 1]
        if index + 1 < lower.count, lower[index + 1].first?.isNumber == true { return false }
        if index + 1 < lower.count, isFinite(lower[index + 1]) { return !articles.contains(before) }
        if ["with", "like", "than"].contains(before) { return true }
        if before == "to" {
            return !lower.contains { moves.contains($0) || ["from", "until"].contains($0) }
                && lower.count(where: months.contains) == 1
        }
        if before == "of" {
            return index < 2 || !partsOfMonths.contains(lower[index - 2]) && lower[index - 2].first?.isNumber != true
        }
        return objectVerbs.contains(before)
    }

    private static func isFinite(_ word: String) -> Bool {
        auxiliaries.contains(word) || pasts.contains(word) || MemoryOrdinaryWords.isFiniteVerb(word)
    }

    private static let clauses = Pattern(#"[.!?;:,] |\s[-–—]\s|\n"#)
    private static let articles = set(
        """
        the a an my our your his her their its this that these those each every no any some all both another other next last
        first second third new old same one two three four five six seven eight nine ten main
        """)
    private static let openers = set(
        """
        and but so then that because if when while since why how whether yesterday today tonight tomorrow monday tuesday
        wednesday thursday friday saturday sunday week night year month morning evening afternoon now again later says said
        knows think thinks thought hope hear heard
        """)
    private static let adverbs = set(
        "always never often sometimes usually still already also just only now soon again once almost no longer quite not"
    )
    private static let pluralVerbs = set(
        "are were aren't weren't have haven't need come go cost start end take run open close look arrive do don't can will must should"
    )
    private static let auxiliaries = set(
        """
        is was isn't wasn't has had hasn't hadn't does did doesn't didn't will won't would wouldn't can can't cannot could
        couldn't should shouldn't may might must gets got
        """)
    private static let pasts = set(
        """
        slept forgot lost kept left told took went wrote wore came ate drove flew gave held hid knew made met paid ran sat
        saw sent shut sold spent spoke stood stuck swam taught thought threw woke won broke brought bought built felt found
        froze fell led quit drew rode sang sank shook stole understood became began chose heard hurt
        """)
    /// Only people do this, so the word before it can be any name.
    private static let personVerbs = set(
        """
        sleeps slept forgets forgot hides hid eats ate wears wore loves loved hates hated likes liked wants wanted wishes
        wished hopes hoped walks walked talks talked speaks spoke thinks thought knows knew believes throws threw avoids
        refuses refused pays buys sells asks asked tells learns teaches visits visited waits waited wakes woke drives drove
        rides rode swims swam misses promises promised quits
        """)
    private static let neverNames = set(
        """
        the a an my our your its it this that these those there here what who which nothing something everything anything none one both each all
        any many much most more less few other others another either neither i you we
        """)
    /// "Today's", "Monday's", "it's".
    private static let notPossessive = set(
        """
        it that there here what who where when how let one today tomorrow yesterday tonight monday tuesday wednesday thursday
        friday saturday sunday january february march july september october november december week month year day night
        morning evening afternoon quarter
        """)
    private static let months = set("may april june august")
    private static let moves = set("moved moves move pushed postponed shifted delayed extended changed")
    private static let partsOfMonths = set(
        "end start beginning middle first second third last half week weeks rest month day days most all part 1st 2nd 3rd"
    )
    private static let objectVerbs = set(
        "told tell tells asked ask asks gave give gives lent lend paid pay pays met meet meets saw see sees invited invite call called"
    )

    /// With one of these verbs and one of those words a season, a food, a material, a color or a direction is the thing.
    private static let thingVerbs = set(
        "is was isn't wasn't has starts ends begins started ended comes costs cooks grows takes needs lasts gets can will should opens closes"
    )
    private static let saidOfThings = set(
        """
        season month time year weather color colour cheap cheaper cheapest expensive likely fresh frozen heavy light soft hard
        hot cold warm dry wet best in-season shelf cupboard pantry fridge freezer drawer basket jar bag bowl container kitchen
        euros dollars minutes water heat sun january february march april may june july august september october november
        december left right top bottom side out off down free low high limited open closed slow full empty ready north south east west logo background material flavor flavour
        """)
    private static let things = set(
        """
        apple april august autumn bacon bank basil bean beer berry black blue brand brown cherry coffee corn cotton
        curry dev east fish frost ginger glass gold gray green grey honey ice iron july june lamb lemon lime link marble
        march may mint mustard north october olive orange patch peach pear pepper power price rain red rice sale sales
        salmon salt sample silence silk silver snow south speed spring steel stock stone storm straw sugar summer sun
        tea thu velvet water west white wind winter wood word
        """)
    /// Compared with lists of English given names and surnames, not only with the first that come to mind.
    private static let names = things.union(
        set(
            """
            almond an anchor ball balls banks barrel bass beach bell bench best bill bird block bold book booth booths
            bowl bowls box branch brick bridge bridges bright broom bush button buttons camp camps candle card case
            cases castle cat chain chance chip circle cleaner close cloud cloudy coast coats combs constant cook cookie
            cooks corner corners crane crisp cross cup cups curl cutting daily dance dash day days deal deep dish do
            dock docks dollar dot draw drew driver drum duck dusty eagle early earth echo fair fan fast fence field
            fielding fields fine finish flash flower flowers fly fold foot forest fork fountain frame free fry gate
            gates gentle gift good ground grounds guest hall halls ham hammer handy happy hedge held herb hill hills
            hinge hold holder hook hooks hope host house hub hurry hut im island jan jar jun kettle keys kind kit lake
            lakes land lands lane law laws lead leads leaf lean learn legend lever lines lion little lock lodge long
            look love lovely loving low lower luck lucky major mark marks mars mat mats meadow meadows memory middle
            mile miles minor mood moon mount mountain my nail name neat nice noon nut oat oats ocean old pace pack page
            pages paint pan park parks pass path patience peaches peak pen pencil pick pie pin pink pipes pitch plant
            play pleasant pond ponds pool porch port post pot pound powers press prize profit pump quick race rains read
            reading reason reward ride ridge ring rings rise river rivers robot rock rocket rocks rooms rope rough
            rounds rug rule ruler run runner rush said sand sands sandy saw screws sea seal seals see sell sells shade
            shadow share sharp shell shells ship shore shores short shower showers sides sight signal single sink skip
            sky slack slim small smart smooth snows solid song springs square stable stain stamp stamps stand steam
            steep stick still stills stocks stones storms street streets string strong style styles suits summers sunday
            sunny surprise sweet swift tall tank tart taste thick tiger tipping tough tower towers town towns trace tram
            travel treasure treat tree trick trunk tune turtle valley van vest vine visit wait walk wall walls warm wash
            watch waters wave way weeks welcome well wells will wing wings winning winters woods wool worth yellow
            """))
    private static func set(_ words: String) -> Set<String> {
        Set(words.split(whereSeparator: \.isWhitespace).map(String.init))
    }
}
