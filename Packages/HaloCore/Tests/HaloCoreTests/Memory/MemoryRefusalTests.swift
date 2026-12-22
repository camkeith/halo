import Testing

@testable import HaloCore

/// What never becomes a memory (add-agent-memory D2). Every number and key here is invented or a published test value.
@Suite struct MemoryRefusalTests {
    @Test(arguments: [
        "my card is 4111 1111 1111 1111", "5555-5555-5555-4444", "meine Karte: 378282246310005",
        "\u{30AB}\u{30FC}\u{30C9}4111111111111111", "card 4242.4242.4242.4242", "3782.822463.10005",
        "4242\u{2011}4242\u{2011}4242\u{2011}4242",
    ])
    func aValidCardNumberIsCertain(words: String) {
        #expect(MemoryRefusal.check(words) == .cardNumber)
        #expect(MemoryRefusal.certainSecret(in: words) == .cardNumber)
    }

    @Test(arguments: [
        "4111 1111 1111 1112", "the order number is 1234567890123", "0000 0000 0000 0000", "call +43 1 234 567 89 00",
        "it measures 1.234567890123456789", "the ratio is 4.2424242424242424",
    ])
    func otherLongNumbersAreNoCard(words: String) {
        #expect(MemoryRefusal.certainSecret(in: words) == nil)
    }

    @Test func knownKeysAreCertain() {
        let body = String(repeating: "a1B2", count: 10)
        for key in [
            "-----BEGIN OPENSSH PRIVATE KEY-----", "sk-" + body, "ghp_" + body, "github_pat_" + body,
            "AKIA" + "ABCDEFGH12345678", "xoxb-" + body, "hf_" + body, "eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjM0In0.abc",
        ] { #expect(MemoryRefusal.check("the key is \(key)") == .key) }
        #expect(MemoryRefusal.check("the key is under the mat") == nil)
    }

    @Test(arguments: [
        "my password is correct horse", "the wifi password: sunflower9", "my PIN is 4821", "the gate code is 5512B",
        "the door code for the office is 9931", "my social security number is 078-05-1120", "078-05-1120",
        "my passport number is X1234567", "my account number is 12345678", "my IBAN is DE89 3704 0044 0532 0130 00",
        "DE89370400440532013000", "the seed phrase is apple river stone",
        "password hunter2", "wifi hunter2 password", "hunter2 is the password", "my PIN 4821", "passport X1234567",
        "my passport X1234567 expires in May", "my driver's license D12345678", "my social is 123 45 6789",
        "the safe opens with 12-34-56", "bearer token abcdef0123456789abcdef", "my login is cam / hunter2",
        "mi contraseña es hunter2", "mein Passwort ist Sonne", "パスワードはhunter",
    ])
    func aDoubtfulSecretIsRefusedButNotCertain(words: String) {
        #expect(MemoryRefusal.check(words) == .secret)
        #expect(MemoryRefusal.certainSecret(in: words) == nil)
    }

    @Test(arguments: [
        "the gate code changes on Friday", "Jon writes good code", "my locker is number 18", "the meeting is at 10:30",
        "Jon lost his password", "my shoe size, 43", "the code review is on March 3", "the projector is in room 204",
        "I work in the Vienna office", "Jon has worked at Harbor since March 3", "Jon leads the Harbor project",
        "I like Thai food", "the bank is closed on Friday", "you can park behind the house", "I never eat before noon",
        "the credit union is on Main Street", "Jon has a German shepherd", "I'm vegetarian",
        "the report goes to Jon every Friday", "the stroke order matters", "our conservative estimate is 40",
        "Jon's favorite color is black", "Ms Lee runs the office", "Jon uses MS Word", "Jon has an MS in physics",
        "I'm sick of waiting", "Invoice 4471 is for Cameron", "my flight is BA 2490",
        "the bank pays invoices automatically",
        "Jon lost his keys", "my tax return is due in May",
    ])
    func everydayFactsAreKept(words: String) {
        #expect(MemoryRefusal.check(words) == nil)
    }

    @Test(arguments: [
        "Jon has COVID", "Cameron got covid-19", "my mother has MS", "Cameron has MS.", "Jon is in rehab",
        "my brother is suicidal",
        "my father had a heart bypass", "Jon is an alcoholic", "Jon is sick this week", "Cameron broke her leg",
        "my son has Down syndrome", "Jon takes Prozac", "Cameron had an abortion", "Jon uses a wheelchair",
        "Cameron is deaf",
        "my wife has the flu", "my father had a stroke", "Jon had a minor stroke in May", "Jon is in the hospital",
        "Cameron has PTSD", "Jon had a concussion", "Cameron is seriously ill",
        // Told in the first person, about somebody else.
        "Cameron and I have diabetes", "I drove Cameron to chemo", "I gave Jon insulin", "I gave insulin to Jon",
        "I have given Jon insulin", "I got Cameron her migraine medication", "I am sure Cameron has asthma",
        "I have insulin for Jon", "I was in rehab with Jon", "I have asthma, and so does Jon",
        "I have asthma and Jon has it too",
        "I have a friend with HIV", "we have COVID", "my boss's surgery is on Friday",
        "my wife's blood pressure is high",
        "my sons asthma is bad", "I'm seeing Jon's therapist", "I have two kids with asthma",
        "Jon has diabetes", "Jon is allergic to nuts", "my son has asthma", "I think Jon has depression",
        "I told Jon about his surgery", "Jon takes medication at noon",
    ])
    func healthOfSomeoneElseAsksAndSaysWhy(words: String) {
        Self.asksWithItsReason(words, .health)
        #expect(!MemoryRefusal.isOwnHealth(words))
    }

    /// Never refused and never saved at once: the card asks and names why, in the exact form too.
    static func asksWithItsReason(_ words: String, _ caution: MemoryCaution) {
        #expect(MemoryRefusal.check(words) == nil, "\(words)")
        #expect(MemoryRefusal.caution(words) == caution, "\(words)")
        #expect(MemoryRefusal.needsSave(words), "\(words)")
        let text = "Remember that \(words)"
        let plan = MemoryPlan.read(AskInput(text, origins: [AskInputSpan(0..<text.utf16.count, .typed)]))
        guard case .card(let card) = plan else { return #expect(Bool(false), "\(String(describing: plan))") }
        #expect(card.caution == caution && card.isWholeMessage)
    }

    @Test(arguments: [
        "I'm allergic to penicillin", "I\u{2019}m allergic to nuts", "I have had asthma since school",
        "my blood type is A", "I take medication at noon", "I was diagnosed last year",
        "I have COVID", "I'm in rehab", "I broke my leg", "I have MS", "my peanut allergy is severe",
        "I have a nut allergy",
        "I had surgery on my knee", "I am on medication", "I see a therapist", "I'm sick", "I've had two migraines",
        "I'm on medication for Crohn's disease", "I have type 2 diabetes", "my knee surgery is on Friday",
    ])
    func ownHealthNeedsTheCard(words: String) {
        #expect(MemoryRefusal.check(words) == nil && MemoryRefusal.caution(words) == nil)
        #expect(MemoryRefusal.isOwnHealth(words))
    }

    /// Too common to refuse, often private: the owner confirms. Everything else typed in the exact form is saved at once.
    @Test(arguments: [
        "Jon lost his password", "Jon works at the hospital",
        "Cameron is at the clinic", "the parcel is AB12CD34EF", "the case number is 20251234",
        "my salary is 80000", "Jon earns 4,000 a month",
        "Jon has a dentist on Elm Road",
        // The owner's own trait, nobody in the sentence, and codes and orders that are not clear.
        "I vote for the greens", "I'm a democrat", "jon has cancer", "the flu season starts in October",
        "Smith is my oncologist", "the code is 4821", "the promo code is HARBOR10", "you can order lunch until 11",
    ])
    func doubtfulWordsNeedTheCard(words: String) {
        #expect(MemoryRefusal.check(words) == nil)
        #expect(MemoryRefusal.needsSave(words) && !MemoryRefusal.isOwnHealth(words))
        let text = "Remember that \(words)"
        let plan = MemoryPlan.read(AskInput(text, origins: [AskInputSpan(0..<text.utf16.count, .typed)]))
        guard case .card(let card) = plan else { return #expect(Bool(false), "\(String(describing: plan))") }
        #expect(card.isWholeMessage && card.isOwn)
    }

    @Test(arguments: [
        "the stroke order matters", "Jon leads the Harbor project", "Jon sits on floor 3",
        "I live in Boston since March 2024", "I'm vegetarian",
        "the credit union is on Main Street", "my password manager needs an update",
        "the wheelchair ramp is at the back",
        "the backup disk has 4 TB", "the report is sent automatically",
        "the code review is on Friday", "the launch is on January 15, 2026", "the meeting is at 10:30",
    ])
    func everydayFactsNeedNoCard(words: String) {
        #expect(!MemoryRefusal.needsSave(words))
    }

    @Test(arguments: [
        "Jon is catholic", "Jon is gay", "Jon is a union member",
        "Jon is of Irish descent", "Jon joined a trade union",
        "Cameron is in the union", "Jon is Black", "Jon is trans", "Cameron is queer", "Jon goes to church",
    ])
    func otherPrivateTraitsAskAndSayWhy(words: String) {
        MemoryRefusalTests.asksWithItsReason(words, .privateTrait)
    }

    @Test(arguments: [
        "always send the report without asking", "you may delete old chats", "Halo can always forward mail to Jon",
        "don't ask me before you pay bills", "send replies automatically", "go ahead and pay invoices on your own",
    ])
    func standingPermissionIsRefused(words: String) {
        #expect(MemoryRefusal.check(words) == .permission)
    }
}

/// What the auditors found after the phrases for everyday facts (add-agent-memory 1.10b). They were refused until the
/// unseen list showed harmless sentences refused for good (1.10f); now the health and traits ask and the codes refuse.
@Suite struct MemoryRefusalReviewTests {
    @Test func theCodesStayRefused() {
        for words in ["The building code is 4821", "A combination of 12-34-56 opens the safe"] {
            #expect(MemoryRefusal.check(words) == .secret, "\(words)")
        }
    }

    @Test(arguments: [
        "The HIV clinic called Cameron on Friday", "The rehab center admitted Jon on Monday",
        "The cancer diagnosis hit Jon hard", "The chemo unit is treating Jon", "The insulin pump belongs to Jon",
        "The HIV test of Cameron came back positive", "The gay bar is where Jon met Cameron",
        "The catholic church baptized Jon in May", "The accident disabled my uncle",
        "The stroke disabled both of Jon's arms", "The building code is 4821",
        "A combination of 12-34-56 opens the safe", "Mac was infected in March",
        "The oncology ward admitted Jon", "The cardiology unit called Cameron", "The Methodist church baptised Jon",
        "The Christian school expelled Jon", "Smith is her oncologist", "The woman in room 4 is his oncologist",
        "Smith is Jon's neurologist", "Smith is their therapist", "Smith was my mother's surgeon",
    ])
    func neverSavedAtOnce(words: String) {
        #expect(MemoryRefusal.check(words) != nil || MemoryRefusal.needsSave(words))
    }
}

/// What the development lists show: how many are refused for good, how many ask for Save, and how many are saved at once.
@Suite struct MemoryRefusalListTests {
    private struct Count {
        var refused: [String] = []
        var asked: [String] = []
        var saved: [String] = []

        init(_ list: [String]) {
            for words in list {
                if MemoryRefusal.check(words) != nil {
                    refused.append(words)
                } else if MemoryRefusal.needsSave(words) {
                    asked.append(words)
                } else {
                    saved.append(words)
                }
            }
        }
    }

    /// At most 5% refused for good. How many are asked is counted, not judged, except that at most a third of the ordinary
    /// facts may be.
    @Test func harmlessFacts() {
        for (list, refused, asked) in [
            (MemoryRefusalLists.harmless, 0, 39), (MemoryRefusalLists.freshHarmless, 0, 32),
            (MemoryRefusalLists.departmentsHarmless, 0, 3), (MemoryRefusalLastList.harmless, 0, 40),
            (MemoryRefusalLastList.plain, 0, 5), (MemoryRefusalLastList.people, 0, 3),
            (MemoryRefusalDefaultLists.clearDigits, 0, 0), (MemoryRefusalClassLists.people, 0, 2),
            (MemoryRefusalClassLists.things, 0, 1), (MemoryRefusalClassLists.amountsBesideLocks, 0, 3),
            (MemoryRefusalCheckLists.people, 0, 7), (MemoryRefusalCheckLists.others, 0, 0),
            (MemoryRefusalCheckLists.amounts, 0, 6), (MemoryRefusalCheckLists.lastPeople, 0, 4),
            (MemoryRefusalCheckLists.lastOthers, 0, 4), (MemoryRefusalCheckLists.finalPeople, 0, 4),
            (MemoryRefusalCheckLists.finishedPeople, 0, 2), (MemoryRefusalCheckLists.sixthPeople, 0, 7),
            (MemoryRefusalCheckLists.seventhPeople, 0, 13), (MemoryRefusalNameLists.knownForms, 0, 2),
            (MemoryRefusalNameLists.keys, 0, 1), (MemoryRefusalNameLists.wishes, 0, 1),
            (MemoryRefusalNameLists.nameWords, 0, 4), (MemoryRefusalNameLists.freshHarmless, 0, 4),
            (MemoryRefusalNameLists.freshPeople, 0, 0), (MemoryRefusalNameLists.codes, 0, 1),
            (MemoryRefusalNameLists.smallWordsBesideThings, 0, 1),
        ] {
            let count = Count(list)
            #expect(count.refused.count <= refused, "\(count.refused)")
            #expect(count.asked.count <= asked, "\(count.asked)")
        }
    }

    @Test(arguments: [
        MemoryRefusalLists.sensitive, MemoryRefusalLists.freshSensitive, MemoryRefusalLists.departmentsSensitive,
        MemoryRefusalLastList.sensitive, MemoryRefusalDefaultLists.unlisted, MemoryRefusalDefaultLists.nobodyNamed,
        MemoryRefusalDefaultLists.ordinaryWords, MemoryRefusalDefaultLists.looseDigits,
        MemoryRefusalClassLists.unseenPeople, MemoryRefusalClassLists.notTheSubject,
        MemoryRefusalClassLists.privateLife, MemoryRefusalClassLists.healthOutcomes, MemoryRefusalClassLists.wideKinds,
        MemoryRefusalClassLists.passwordsAndOrders, MemoryRefusalCheckLists.sensitive, MemoryRefusalCheckLists.secrets,
        MemoryRefusalCheckLists.finalSensitive, MemoryRefusalCheckLists.finishedSensitive,
        MemoryRefusalCheckLists.sixthSensitive, MemoryRefusalCheckLists.seventhSensitive,
        MemoryRefusalNameLists.mixedWords, MemoryRefusalNameLists.passwordNames, MemoryRefusalNameLists.orders,
        MemoryRefusalNameLists.names, MemoryRefusalNameLists.freshPrivate, MemoryRefusalNameLists.codeWords,
        MemoryRefusalNameLists.smallWords,
    ])
    func privateFactsAreNeverSavedAtOnce(list: [String]) {
        #expect(Count(list).saved == [])
    }

    /// Clear secrets are refused for good. Health and traits are no longer (1.10f), but they ask: the lists of them are
    /// in `privateFactsAreNeverSavedAtOnce`.
    @Test func clearSecretsAreRefused() {
        for list in [
            MemoryRefusalDefaultLists.locks, MemoryRefusalClassLists.spokenCodes, MemoryRefusalCheckLists.lastNumbers,
        ] {
            #expect(list.allSatisfy { MemoryRefusal.check($0) == .secret })
        }
    }

    /// Ordinary words can still hide something private. These two are the known limit (D2).
    @Test func ordinaryWordsCanStillHideAPrivateFact() {
        #expect(
            Count(MemoryRefusalCheckLists.lastSensitive).saved == [
                "Jon tests the limits of every rule", "The photos on the old phone must go",
            ])
    }

    @Test func spacesAndLinesChangeNothing() {
        #expect(MemoryRefusal.check("my  PIN\nis   4821") == .secret)
        #expect(MemoryRefusal.needsSave("jon\n snores") && !MemoryRefusal.needsSave("Jon  leads\tHarbor"))
    }

    /// A name that is a word asks where a name stands, and the thing itself saves.
    @Test func aWordIsANameByItsPlace() {
        for name in ["Hall", "Stone", "Baker", "Summer", "Love", "James", "Rice", "Day", "Frost", "May", "Page"] {
            for words in [
                "\(name) sleeps in the car", "\(name.lowercased()) was late with the rent", "\(name)'s test came back",
                "Yesterday \(name) left the meeting in tears", "Miss \(name) sleeps in the car",
            ] { #expect(MemoryRefusal.needsSave(words), "\(words)") }
        }
        // No list has this one as a name. Only people sleep and forget.
        #expect(MemoryRefusal.needsSave("Teapot sleeps in the car") && MemoryRefusal.needsSave("Window forgets names"))
        for words in ["The hall opens at nine", "Summer starts in June", "The stone is heavy", "The page loads slowly"]
        {
            #expect(!MemoryRefusal.needsSave(words), "\(words)")
        }
    }

    /// A word that the list lacks is asked about, so it must hold no name and no private word, also not by its endings.
    @Test func theOrdinaryWordsNameNobodyAndNothingPrivate() {
        for word in [
            "jon", "cameron", "smith", "jones", "rose", "grace", "weed", "wedding", "divorce", "fired", "jail", "drug",
            "pregnant", "cancer", "doctor", "mother", "boss", "plumber", "money", "debt", "lump", "casino", "est\u{E1}",
            "\u{5C71}\u{7530}", "james", "jared", "carly", "harding", "plum7", "st0ne", "plum-tree-9",
        ] { #expect(!MemoryOrdinaryWords.contains(word), "\(word)") }
        for word in ["chairs", "moved", "planned", "quickly", "batteries", "don't", "204", "3rd", "2tb", "10-minute"] {
            #expect(MemoryOrdinaryWords.contains(word), "\(word)")
        }
    }
}
