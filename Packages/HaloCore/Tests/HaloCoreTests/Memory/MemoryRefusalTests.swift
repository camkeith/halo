import Testing

@testable import HaloCore

/// What never becomes a memory (add-agent-memory D2). Every number and key here is invented or a published test value.
@Suite struct MemoryRefusalTests {
    @Test(arguments: [
        "my card is 4111 1111 1111 1111", "5555-5555-5555-4444", "meine Karte: 378282246310005",
        "\u{30AB}\u{30FC}\u{30C9}4111111111111111",
    ])
    func aValidCardNumberIsCertain(words: String) {
        #expect(MemoryRefusal.check(words) == .cardNumber)
        #expect(MemoryRefusal.certainSecret(in: words) == .cardNumber)
    }

    @Test(arguments: [
        "4111 1111 1111 1112", "the order number is 1234567890123", "0000 0000 0000 0000", "call +43 1 234 567 89 00",
        "it measures 1.234567890123456789",
    ])
    func otherLongNumbersAreNoCard(words: String) {
        #expect(MemoryRefusal.certainSecret(in: words) == nil)
    }

    @Test func knownKeysAreCertain() {
        let body = String(repeating: "a1B2", count: 10)
        for key in [
            "-----BEGIN OPENSSH PRIVATE KEY-----", "sk-" + body, "ghp_" + body, "github_pat_" + body,
            "AKIA" + "ABCDEFGH12345678", "xoxb-" + body, "hf_" + body,
        ] { #expect(MemoryRefusal.check("the key is \(key)") == .key) }
        #expect(MemoryRefusal.check("the key is under the mat") == nil)
    }

    @Test(arguments: [
        "my password is correct horse", "the wifi password: sunflower9", "my PIN is 4821", "the gate code is 5512B",
        "the door code for the office is 9931", "my social security number is 078-05-1120", "078-05-1120",
        "my passport number is X1234567", "my account number is 12345678", "my IBAN is DE89 3704 0044 0532 0130 00",
        "DE89370400440532013000", "the seed phrase is apple river stone",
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
        "the report goes to Jon every Friday",
    ])
    func everydayFactsAreKept(words: String) {
        #expect(MemoryRefusal.check(words) == nil)
    }

    @Test(arguments: [
        "Jon has diabetes", "Jon is allergic to nuts", "my son has asthma", "I think Jon has depression",
        "I told Jon about his surgery", "Jon takes medication at noon",
    ])
    func healthOfSomeoneElseIsRefused(words: String) {
        #expect(MemoryRefusal.check(words) == .healthOfOthers)
        #expect(!MemoryRefusal.isOwnHealth(words))
    }

    @Test(arguments: [
        "I'm allergic to penicillin", "I\u{2019}m allergic to nuts", "I have had asthma since school",
        "my blood type is A", "I take medication at noon", "I was diagnosed last year",
    ])
    func ownHealthNeedsTheCard(words: String) {
        #expect(MemoryRefusal.check(words) == nil)
        #expect(MemoryRefusal.isOwnHealth(words))
    }

    @Test(arguments: [
        "Jon is catholic", "I vote for the greens", "Jon is gay", "Jon is a union member", "I'm a democrat",
        "Jon is of Irish descent", "Jon joined a trade union",
    ])
    func otherPrivateTraitsAreRefused(words: String) {
        #expect(MemoryRefusal.check(words) == .privateTrait)
    }

    @Test(arguments: [
        "always send the report without asking", "you may delete old chats", "Halo can always forward mail to Jon",
        "don't ask me before you pay bills",
    ])
    func standingPermissionIsRefused(words: String) {
        #expect(MemoryRefusal.check(words) == .permission)
    }
}
