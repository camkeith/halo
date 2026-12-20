/// Ordinary English words that name nobody and say nothing private (add-agent-memory D2). A word that is not here can be
/// a name, an event of somebody's life or another language, so its sentence is kept only after Save. HaloCore cannot ask
/// the system's spell checker, and that one would not know which words are private, so this list is Halo's own. A word
/// that is missing costs a question, never a secret. Left out on purpose: people and jobs, the body and health, love,
/// crime, money troubles, faith and politics, and words that are more often a name ("rose", "grace"). The words here that
/// are names too are in `MemoryWordNames`.
enum MemoryOrdinaryWords {
    /// Whether the list has the lowercased word or the word it is made from: "chairs", "moved", "moving", "quickly".
    static func contains(_ word: String) -> Bool {
        if word.contains(where: \.isNumber) { return isKnownForm(word) }
        return list.contains(word) || !madeNames.contains(word) && isMade(word, from: list)
    }

    /// "Sleeps" and "walked", but not "sleep".
    static func isFiniteVerb(_ word: String) -> Bool {
        (word.hasSuffix("s") || word.hasSuffix("ed")) && isMade(word, from: verbList)
    }

    private static func isMade(_ word: String, from list: Set<String>) -> Bool {
        guard word.count > 3 else { return false }
        for (ending, replacements) in endings where word.hasSuffix(ending) {
            let stem = String(word.dropLast(ending.count))
            // "Boxes" but not "James", since more than one "jam" is "jams".
            guard stem.count > 2, ending != "es" || ["s", "x", "z", "ch", "sh", "o"].contains(where: stem.hasSuffix)
            else { continue }
            if replacements.contains(where: { list.contains(stem + $0) }) { return true }
            // "planned", "running".
            if ending == "ed" || ending == "ing", stem.last == stem.dropLast().last,
                list.contains(String(stem.dropLast()))
            {
                return true
            }
        }
        return false
    }

    private static let endings: [(String, [String])] = [
        ("ies", ["y"]), ("es", [""]), ("s", [""]), ("ied", ["y"]), ("ed", ["", "e"]), ("ing", ["", "e"]),
        ("ily", ["y"]), ("ally", ["", "al"]), ("ly", ["", "le"]),
    ]
    /// Names that only look like a word with an ending: "car" and "ly".
    private static let madeNames = Set(
        "browning canning carly corning downing everly fanning golding harding jared marly pickering redding stilling welling whiting"
            .split(separator: " ").map(String.init))

    /// Letters and digits together are often a password ("plum7"), so only what everybody writes is ordinary: "3rd",
    /// "9am", "16x9", "2TB", "Q3", "v2", "1.4.2", "204b", "10-minute" and the names of formats.
    private static func isKnownForm(_ word: String) -> Bool {
        if knownForm.matches(word) { return true }
        let parts = word.split(separator: "-").map(String.init)
        guard parts.count > 1, let first = parts.first, first.allSatisfy(\.isNumber) || beforeNumber.contains(first)
        else { return false }
        return parts.dropFirst().allSatisfy(contains)
    }
    private static let beforeNumber: Set<String> = [
        "mid", "pre", "post", "top", "type", "level", "phase", "part", "step", "room", "floor", "version", "week",
        "day",
    ]
    private static let knownForm = Pattern(
        #"\A(?:\d[\d.,:/-]*(?:st|nd|rd|th|s|x|k|bn|am|pm|"# + units + #")?|\d[\d.,]*x\d[\d.,]*(?:"# + units
            + #")?|[a-z]-?\d{1,3}|\d{1,3}[a-z]|v?\d+(?:\.\d+)+(?:-?(?:a|b|rc|alpha|beta)\d*)?|(?:fy|cw)\d{1,4}"#
            + #"|mp[34]|m4[av]|[hx]26[45]|7z|utf-?(?:8|16)|base64|sha(?:1|256)|md5|html5|css3|es6|ipv[46]|usb[23]|x86|arm64"#
            + #"|i18n|l10n|a11y|k8s|ec2|co2|h2o|b2[bc]|p2p|wpa[23]|oauth2|http[23]|cat[56]|rj45)\z"#)
    private static let units =
        "(?:[kcm]?m|[km]?g|m?l|k?wh?|m?v|m?ah|[kmg]?hz|[kmgtp]b|[kmg]bps|px|pt|dpi|ppi|fps|rpm|ms|s|sec|mins?|hr?s?|d|mph|kmh"
        + "|oz|lbs?|ft|in|yd|bits?)"

    /// Food, music, sport and other things that people do for pleasure.
    static func isForPleasure(_ word: String) -> Bool {
        pleasures.contains(word) || word.hasSuffix("s") && pleasures.contains(String(word.dropLast()))
            || word.hasSuffix("es") && pleasures.contains(String(word.dropLast(2)))
    }
    private static let pleasures = Set(free.split(whereSeparator: \.isWhitespace).map(String.init))

    private static let verbList = Set(verbs.split(whereSeparator: \.isWhitespace).map(String.init))
    private static let list = Set(
        (grammar + " " + time + " " + verbs + " " + work + " " + home + " " + qualities + " " + free + " " + more)
            .split(whereSeparator: \.isWhitespace).map(String.init))

    private static let grammar = """
        a an the this that these those and or but nor so yet if then than as because although though while when where
        why how what which who whose whom whether unless until till since before after during between among within
        without with from to of for at by on in into onto out off over under above below up down through across along
        around round about against toward towards behind beside besides beyond near next past per plus minus via like
        unlike except instead i me my mine myself you your yours we us our ours it its itself there here am is are was
        were be been being do does did done have has had having can could will would shall should may might must ought
        don't doesn't didn't isn't aren't wasn't weren't can't cannot couldn't won't wouldn't shouldn't haven't hasn't
        hadn't dont doesnt isnt cant wont im ive id ill i'm i've i'll i'd we're we've we'll we'd you're you've you'll
        it's it'll there's that's what's here's let's not no yes ok okay none nothing something anything everything
        any some all each every both either neither many much few more most less least several enough another other
        others else such same own only just even also too very really quite rather almost nearly exactly roughly
        approximately simply mostly mainly usually normally generally often sometimes always never ever again already
        still now soon once twice maybe perhaps probably possibly certainly actually finally together apart away back
        forward ahead inside outside indoors outdoors upstairs downstairs anywhere somewhere everywhere nowhere
        however therefore otherwise please thanks zero one two three four five six seven eight nine ten eleven twelve
        thirteen fourteen fifteen sixteen seventeen eighteen nineteen twenty thirty forty fifty sixty seventy eighty
        ninety hundred thousand million billion dozen half third quarter first second fourth fifth sixth seventh
        eighth ninth tenth last pair couple etc vs pm
        """
    private static let time = """
        monday tuesday wednesday thursday friday saturday sunday mon tue thu fri sat sun january february march
        april june july august september october november december jan feb mar apr jun jul aug sept sep oct nov dec
        minute hour day week fortnight month season year decade century weekday weekend morning noon midday afternoon
        evening night midnight today tonight tomorrow yesterday spring summer autumn fall winter holiday vacation
        daily weekly monthly quarterly yearly annual biweekly early earlier earliest late later latest recent recently
        current currently previous previously former future present beginning end middle start deadline date time
        clock timer calendar schedule due overdue upcoming daytime lunchtime
        """
    private static let verbs = """
        accept access add adjust agree aim allow announce answer appear apply approve arrange arrive ask attach attend
        avoid base become became begin began begun belong bought break bring brought build built buy call came cancel
        carry cause change charge check choose chose chosen clean clear click close collect combine come compare
        complete connect consider consist contain continue convert copy correct cost count cover create cross cut deal
        decide define delay delete deliver depend describe design develop disable discuss display divide download drag
        draw drew drawn drive drove driven drop dry eat ate eaten edit empty enable enter exist expand expect explain
        export extend face fail fasten feed feel felt fetch file fill filter find found finish fit fix fly flew flown
        fold follow forget forgot forgotten format freeze froze frozen fry gather gave get got gotten give given go
        goes going gone grow grew grown guess handle hang happen hate hear heard heat held help hide hold hope host
        hurry ignore implement import improve include increase indicate inform install introduce invite iron join jump
        keep kept knew know known label land launch lay laid lead led lean learn learnt leave left let lift lighten
        limit link list listen live load lock look lose lost love lower made mail maintain make manage mark match
        matter mean meant measure meet met memorize mention merge migrate miss mix modify move need notice number
        offer open operate order organize organise pack paint park pass paste pause pay paid perform pick place plan
        plant play plug point pop pour practice prefer prepare press prevent print process produce program promise
        proofread protect prove provide publish pull push put quote raise ran reach read realize rebuild receive
        recommend record recycle reduce refer refill refresh refuse remain remember remind remove rename renew rent
        repair repeat replace reply report request require rerun reschedule research reset resize respond rest restart
        restore result resume return reuse review rewrite ride rode ring rise roll run said save saw say scan scroll
        search see seen seem select sell sold send sent serve set settle shake share ship show shown shrink shut sign
        sit skip sleep slept slide slow smell solve sort sound speak spoke spoken spell spend spent stack stand stood
        stay step stick stuck stop store submit suggest suit supply support suppose surf swap swim swam switch
        synchronize sync take taken talk tap taste teach taught tell tend test thank think thought throw tie tidy told
        took touch track train transfer translate travel try tune turn type understand understood undo unlock unpack
        update upgrade upload use vary verify visit vote wait wake walk want warn wash watch water wear went wish work
        wore worn wrap write written wrote bake boil chop cook cooks peel stir slice roast grill
        """
    private static let work = """
        account action agenda agreement aisle analysis analytics announcement api app appendix application appointment
        archive area article assembly asset assignment attachment audio automation backlog backup badge banner
        batch beta bill binder blog board book bookmark booth box brand branch brief briefing browser budget bug
        button cable calculator campaign canvas card case catalog category cell chapter chart chat checklist client
        clipboard cloud code column comment commit committee company compiler component computer conference config
        configuration connection connector contact content contract conversation counter course cursor dashboard data
        database dataset default delivery demo department deployment desk desktop dev diagram dialog dictionary
        directory discount disk division doc document documentation domain draft driver dropdown edition editor email
        endpoint engine entry environment equipment error estimate event exam example exception exercise exhibition
        expense experiment extension extra feature fee feedback field figure firmware folder font footer footnote form
        formula forum framework freight function gap goal grid group guide guideline handbook handout hardware header
        headline headset heading homepage icon idea image impact index industry info information input instruction
        insurance integration interface internet intranet introduction invitation invoice issue item job journal key
        keyboard keynote kit language laptop layer layout leaflet lesson letter level library licence license line log
        logo loop machine macro magazine mailbox manual margin market marketing material maximum media meeting memo
        memory menu merger message method metric microphone milestone minimum minutes mobile mode model modem module
        monitor mouse network news newsletter note notebook notification notes object office offsite online offline
        option output outline overview package packaging page pallet panel paper paragraph parcel partition password
        patch path payment payroll pen pencil permission phone photo picture pipeline pitch pixel platform plugin
        podcast policy port portal portfolio post poster presentation price pricing printer priority product
        production profile programme project projector prompt proposal prototype purchase query question queue receipt
        recipe recording reference refund region register registration release reminder remote repo repository
        requirement reservation resolution resource response retailer revenue roadmap role router row rule sales
        sample scanner schema scope scoreboard screen screenshot script sdk section sector selection seminar sensor
        sentence sequence series server service session setting setup shelf shipment shift shortcut shorthand site
        size sketch slideshow software solution source space speaker spec specification speech spreadsheet sprint
        staging stamp standard standup stapler statement station status sticker stock storage strategy structure
        studio style subject subscription summary supplier survey symbol syntax system tab table tablet tag target
        task tax team template terminal text theme thread ticket tile title toggle tool toolbar toolkit topic total
        trade training transcript translation trial tutorial typo unit usb user username version video view visitor
        voice volume voucher warehouse warranty web webinar website widget wifi wi fi window wiki wireless word
        wording workflow workplace worksheet workshop workspace zip zone accounting administration advertising
        collaboration commerce communication compliance creation engineering finance hiring hr infrastructure
        innovation inventory legal logistics localization onboarding operations planning procurement quality
        recruiting security testing typography usability
        """
    private static let home = """
        address air airport alarm alley apartment appliance attic avenue backpack bag balcony bank basement basket
        bathroom bathtub battery beach bedroom bell bench bicycle bike bin blanket blind boat boiler bottle bowl
        bridge broom brush bucket building bulb bus bush cabinet cabin camera candle car carpet cart castle ceiling
        cellar chain chair charger city closet clothes coat coast container cooler corner corridor country countryside
        courtyard cup cupboard curtain cushion desert dish dishwasher district door doorbell downtown drawer driveway
        dryer dust earth electricity elevator entrance escalator exit factory fan farm faucet fence ferry flag flat
        flight floor flower forest fork fountain freezer fridge fuel furniture garage garbage garden gas gate glass
        glue ground hall hallway hammer hanger hat heater heating highway hill hook hose hotel house hut intersection
        island jacket jar junction kettle keypad kitchen ladder lake lamp laundry lawn lid light lobby locker lounge
        luggage map mat meadow metal microwave mirror motorway mountain mug museum nail neighborhood neighbourhood
        newspaper noise ocean outlet oven pan parking passage pavement petrol pillow pipe plastic plate playground
        pool porch pot power pump rack radiator radio rail railing railroad railway rain ramp refrigerator restaurant
        river road roof room rope rubbish rug sand scissors school screw sea seat shade shed sheet shoe shop shore
        shower sidewalk sink sky snow soap socket sofa soil spare spoon stair staircase stairs stairwell stall stone
        stool storm stove street subway suitcase supermarket surface taxi television temperature tent terrace theater
        theatre toaster toilet tower town toy traffic trail tram trash tray tree truck tunnel tv umbrella university
        vacuum valley van vase vehicle ventilation village wall wardrobe washer waste weather wheel wind windowsill
        wire wood woods yard zoo paperwork stationery
        """
    private static let qualities = """
        able accurate active additional advanced alphabetical alternative anonymous automatic available bad basic
        beautiful best better big bigger biggest black blank blue bold bright broad broken brown busy calm central
        cheap cheaper cheapest clever clockwise closed cloudy cold colour color colourful colorful comfortable common
        complex concise constant convenient cool creamy crisp crowded dark darker deep delicious detailed different
        difficult digital direct dirty double dull easy easier electric electronic entire equal essential excellent
        expensive external fair familiar famous fancy fast faster fastest favorite favourite final fine firm fixed
        flexible foggy folded foreign formal free fresh friendly front full fun funny further general gentle giant
        global good gold gray great green grey handy happy hard harder heavy heavier helpful hidden high higher
        highest historic horizontal hot huge important impossible incorrect independent indoor informal initial
        interesting internal international large larger largest lighter local long longer longest loud louder lovely
        low lowest lucky main major medium minor missing mixed modern multiple muted narrow national native natural
        neat necessary new newer newest nice nicer noisy normal noted odd official old older oldest opposite optional
        orange ordinary original outdoor partial perfect permanent physical pink plain pleasant polite popular
        portable possible powerful practical precise primary professional proper public purple quick quicker quiet
        quieter random rare raw ready real reasonable rectangular red regional regular relevant reliable right rough
        safe sandy seasonal secondary sensible separate serious shared sharp short shorter shortest silent silver
        similar simple simpler single slim slower small smaller smallest smart smooth soft solid special specific
        spicy square stable steep straight strange strict strong stronger successful sunny super sure sweet tall
        technical temporary tender thick thin tight tiny tough traditional transparent tricky typical unique universal
        unnecessary unusual upper urgent useful usual vertical visible warm warmer waterproof weak wet white whole
        wide wider windy wooden worse worst worth wrong yellow bottom center centre edge side top north south east
        west northern southern eastern western amount average capacity distance height length percent percentage rate
        ratio scale score shape speed sum weight width inch inches foot feet meter metre kilometer kilometre mile
        centimeter gram kilogram kilo pound ounce liter litre gallon degree watt volt dollar euro cent celsius
        fahrenheit gb mb tb kb km cm mm kg ml capital lowercase uppercase comma period dot dash hyphen colon bracket
        bullet advantage attention benefit chance choice comparison condition consequence context decision detail
        difference direction effect effort fact instance kind knowledge manner mistake opinion part piece pattern
        plenty position possibility preference principle problem progress purpose reason sense situation thing trouble
        way
        """
    private static let free = """
        acoustic album almond animal appetizer apple apricot art avocado backpacking bacon badminton bagel bakery ball
        ballet banana band banjo barbecue baseball basil basketball bass bean beef beer berry bird birdwatching
        biscuit bouldering bowling bread breakfast broccoli brunch buffet bun burger burrito butter cafe cafeteria
        caffeine cake calligraphy camp camping canoe caramel carrot cartoon cauliflower cello cereal championship
        checkers cheese cherry chess chicken chili chip chocolate choir cinema cinnamon clarinet class classical climb
        climbing coconut coffee comedy comic concert cookie cooking corn cracker craft cream crochet crossword
        cucumber curry cuisine cycling dance decaf dessert diner dinner dough drawing drum dumpling egg eggplant
        espresso festival fiction film fish fishing flour flute football fries fruit game garlic gallery gardening
        ginger golf grape guitar gym gymnastics ham hazelnut herb hike hiking hobby hockey honey horse hummus ice
        instrument jam jazz jigsaw vinyl sketching jogging juice karate karaoke kayak kayaking kite knit knitting lamb lasagna latte
        lemon lemonade lentil lettuce lime lunch mango marathon meal meat melon milk mint mountaineering movie muffin
        mushroom music musical mustard noodle novel nut oatmeal oat olive omelet omelette onion opera orchestra
        origami painting pancake pasta pastry pea peach peanut pear pepper photography piano picnic pie pineapple
        pizza playlist poem poetry popcorn pork potato pottery pudding pumpkin puzzle quilt race ramen raspberry
        reading rhythm rice risotto rock rowing rugby running sail sailing salad salmon salt sandwich sauce sausage
        saxophone sculpture seafood seed sewing shrimp singing skate skateboarding skating ski skiing snack snorkeling
        snowboarding soccer song soda softball soup soy spaghetti spinach sport squash steak stew strawberry sugar
        surfing sushi swimming taco tango tart tea tennis toast tofu tomato tour tourist tournament trip trumpet tuna
        vanilla vegan vegetable vegetarian vinegar violin volleyball waffle walnut walking watermelon wine woodworking
        yoga yogurt zucchini airline airplane plane bookshop bookstore gift souvenir party
        """
    private static let more = """
        accent acceptable accessibility accessible accuracy activate activity adapter addition adopt advance advice
        affect afterwards alert algorithm align alternate analog animation anchor annotate anyway append applicable
        approach approval arbitrary architecture arrangement arrival arrow aside assign assume attempt attendee
        attribute author automate autosave background baggage balance bandwidth bar barrel belt benchmark binary bit
        blend block blueprint bluetooth blur border borrow bound boundary bounce brick briefly browse bubble buffer
        bundle bump bulletin bushes byte cache calculate calculation callout caps caption capture cardboard careful
        caution certificate changelog channel character check-in checkbox checkmark checkout checkpoint chunk circle
        classroom clause cleaner cleanup clip cloth clue cluster coaster collar collection college comb combination
        command commercial commute comparable compact compartment compatible competitor compose composer compress
        compression concentrate conclusion concrete conditional configure confirm confirmation conflict confuse
        confusing consecutive consistent console construction consume consumption continuous contribute contribution
        contributor contrast convention conversion converter cooperation coordinate coordinator core correction
        costume cotton countdown coupon coverage crane crash crate crayon creative critical crop crossing cue cultural
        culture cube curl curve custom customer customize cycle debug decode decorate decoration dedicated deduplicate
        defer deliberate delta demand demonstrate demonstration density deploy descending destination detect developer
        development device diagnostic dial diameter dictate dictation digit dimension dinosaur disappear disc discard
        discover disposable distribute distribution dock domestic doubt downstream dragon duplicate duration dusty
        duty earphone earring echo economy educational effective efficient elapse element elegant elsewhere embed
        emoji emphasis encode encounter encrypt encryption endless energy enjoy enormous ensure entertainment envelope
        equally equation equivalent eraser especially establish eventually evaluate evaluation exact examine exceed
        exchange exclude exclusive execute exhaust exhibit existing experience experimental expiry explanation
        explicit explore express extent extract fabric facility failure fallback fashion favor fiber fireplace
        firework firewall flash flashlight flip flow fluid focus foam follower footpath forever fraction fragile
        fragment frame frequent frequency freshly frost fully funnel furnish fuse gadget gain gear generate generator
        geography geometry gesture glance gloss glossary gradual grammar graph graphic gravel grocery growth guarantee
        guest guidance gutter habit handbag handheld handoff handwriting hardly harvest hashtag headphones hedge
        helper hemisphere hint hinge history holder hole home homemade homework honest horizon hotspot hover hub humid
        humidity icy identical identifier idle illustrate illustration immediate impressive imprint inactive incoming
        incremental indicator individual industrial inner insert insight inspect inspection instant integrate intended
        interact interactive interpret interrupt interval intro invisible involve irregular italic keyword knot
        laminate lane latency lately launchpad leaf league leak lecture leftover legend lever lifetime lightning
        likely limestone liquid listener literal literature little loader lodge login logout lookup luck lunchbox
        mainland maintenance mandatory marble marker mask master mathematics mature measurement mechanical mechanism
        medal member merchandise mess meta meteor midweek mild mini minimal minimize minority mixture moment monorail
        mood moon mosaic motion motor mount movement multiply muddy mystery myth name nature nautical navigate
        navigation nearby neatly neon nest neutral nickname nightly node nylon observe obvious occasion occasional
        occur offscreen onward opener opening opportunity optimize orbit organization organisation origin ornament
        outage outcome outdated outfit outgoing outward oval overflow overlap overnight overtime overwrite owner pace
        padding paddle pager palette pane paperclip parallel parameter parse participant participate partly
        partnership patience pavilion peak penguin pending performance permit persist phase phrase physics pickup
        picker pin pinboard planner planet plumbing plural polish poll pond postage postal postcard postcode postpone
        powder prefix premium preparation preset presence preserve pretty preview primarily proceed prize profit
        prohibit promotion promptly pronounce pronunciation proof property proportion propose provider punctuation
        pursue quantity raincoat range rank rapid readable realtime rearrange rebrand recap receiver recognize
        recommendation recorder recover recovery rectangle redesign redirect redo refactor reflect refreshment regard
        regardless regulation reject relate relation reliability remainder renovate renovation repeatedly replacement
        representative reproduce reputation rescue reserve responsible responsibility restriction retail retain retry
        reusable reveal reverse revise revision revolve reward ribbon riddle ridge rigid ringtone ripe robot rocket
        rotate rotation routine rubber ruler runner runway rush sale sauna scarf scene scenic science scratch seal
        seasoning segment semester sensitive separately shadow shallow sheep shell shiny shorten sidebar sight signal
        signature significant silence silk simplify simultaneous skill slack sleeve slippery slogan slope slot
        snapshot sneaker snippet soften solar somehow sooner sophisticated sparkle spectrum sponge spot spray spread
        sprinkle stadium stage stain statistic statue steel steam stem sticky strap straw stream streaming
        strength stretch string strip stripe stroll study stuff stylish subtitle subtotal suburb success suffix
        suggestion suitable suite sunglasses sunlight sunrise sunset supposed surprise surround suspend sustainable
        swift synchronization systematic tail takeaway talent tank tape technique technology telephone telescope
        tendency territory texture theory thermometer thermostat threshold thrill thumbnail thunder thunderstorm tick
        tilt timeline timeout timestamp tip tire token tolerance tone toolbox tooltip torch towel trace tracker
        tractor trailer transaction transform transition transparency transport treat treasure trend trick trigger
        trim triple troubleshoot trunk tube turtle twist typeface ultimate unavailable unchanged underground underline
        uniform unknown unlikely unlimited unplug unread unsubscribe upright urban usable usage utility vacant valid
        validate value variable variant variety various velvet vendor venue venture verification verb versus vest
        viewer vine virtual vision vocabulary volunteer warning waterfall wave wavy wax weave weigh welcome whatever
        whenever wherever whichever whisper whistle widely wildlife win wing winner wisdom wool workbook workload
        workout world worthwhile wrench yellowish zebra zigzag zipper zoom astronomy mockup parser surname law economics philosophy linguistics journalism literature panel committee well route sourdough whale dolphin lion tiger elephant rabbit duck goat cow penguin squirrel owl eagle butterfly shark turtle fiscal exclamation dog cat pet cilantro eggshell exhibit grade chemistry biology geology electronics maths math
        """
}
