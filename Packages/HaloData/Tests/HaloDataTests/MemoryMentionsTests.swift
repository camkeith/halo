import Foundation
import Testing

@testable import HaloData

/// Which texts come close to a memory (add-agent-memory D6), without a library. `MemoryForgetDateWordsTests` asks the same
/// of Forget's question and of the search index.
@Suite struct MemoryMentionsTests {
    private func calendar(_ language: String) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: language)
        return calendar
    }

    private func isClose(_ words: String, _ told: String, language: String = "en_US") -> Bool {
        MemoryMentions([words], calendar: calendar(language)).matches(told)
    }

    /// One text too many is safer than one too few, so only a text that surely tells another date is left out.
    @Test(arguments: [
        // Two main words do not need their date.
        ("Cameron was diagnosed on Tuesday", "Cameron was diagnosed on Friday."),
        ("Cameron was diagnosed in March 2025", "In June 2025 Cameron told me he was diagnosed."),
        // The text has the memory's own month somewhere, or the same month and day beside another weekday.
        ("I have been sober since March 2025", "Jon came in June 2025. Cameron got sober in Mar."),
        ("I got sober on Tuesday, March 14", "Jon got sober on Friday, March 14."),
        // A year without a month, and a month told as a number.
        ("I have been sober since March 2025", "Jon came in June 2025. Cameron was sober all of 2025."),
        ("I have been sober since March 2025", "Cameron was sober in 2025. June was hard."),
        ("I got sober on March 14 2025", "2025-04-14: sober."),
        ("I got sober on March 14 2025", "2025-06-08: sober."),
        // "Tuesdays" is no other day than Tuesday.
        ("I got sober on Tuesday", "Cameron is sober on Tuesdays."),
        // A month right after the day can start another sentence.
        ("I got sober on Tuesday, March 14", "Cameron got sober on Tuesday. May was hard."),
        ("I got sober on March 14", "Cameron got sober on 14 June."),
        // The memory names no month, or tells it as a number.
        ("I got sober on Tuesday", "Cameron got sober on Tuesday, April 4."),
        ("I got sober on 3/14/2025", "Cameron got sober in June 2025."),
        // The 8 is not a day of March.
        ("I got sober on March 14 2025", "Cameron got sober in March, and 8 of us came."),
        // "Sat" and "Jan" are also other words, so a number after them is no other day.
        ("Cameron was diagnosed on January 6 2025", "I saw Jan 2 weeks ago, after Cameron was diagnosed."),
        (
            "Cameron was diagnosed on Saturday 14 March 2025",
            "We sat 2 hours in the clinic before Cameron was diagnosed."
        ),
        ("My flight is on Saturday 14 March", "We sat 3 rows behind on the flight in March."),
        ("I relapsed on Saturday 14 March", "We sat 3 hours in the car. Cameron relapsed in March."),
        // A month after the year starts another sentence.
        ("I have been sober since March 2025", "Cameron was sober in 2025. June 3 was hard."),
    ])
    func whatMayTellTheSameDateIsClose(_ words: String, _ told: String) {
        #expect(isClose(words, told))
    }

    @Test(arguments: [
        ("I have been sober since March 2025", "Jon got sober on June 8th, 2025."),
        ("I got sober on March 14 2025", "Jon got sober on the 14th of April 2025."),
        ("I got sober at the end of March", "Jon got sober at the end of June."),
        ("I got sober on March 14 2025", "Jon got sober on June the 14th, 2025."),
        ("I got sober on March 14 2025", "Jon got sober on 14 June 2025."),
    ])
    func anotherMonthBesideTheSamePartIsNotClose(_ words: String, _ told: String) {
        #expect(!isClose(words, told))
    }

    /// With one main word the text needs the year, or all the other numbers, unless another number stands in its place.
    @Test(arguments: [
        ("My locker is 42", "Locker 42 or 43, he says.", true),
        ("My locker is 42", "Locker 43 is mine.", false),
        ("My locker is 12 or 120", "Locker 120 or 12 is mine.", true),
        ("My locker is 12 or 120", "Locker 12 is mine.", false),
        ("My budget for 2025 is 4471", "The budget for 2025 is 5000.", false),
        ("My budget for 2025 is 4471", "The budget is 4471.", true),
        ("Jon's phone is 555 1234", "Jon's phone is 555 something.", true),
        // "14, 200" is read as 14200 too.
        ("I got sober on 3/14", "Cameron got sober on 3/14, 200 people came.", true),
    ])
    func numbersCountBesideOneMainWord(_ words: String, _ told: String, _ isClose: Bool) {
        #expect(self.isClose(words, told) == isClose)
    }

    /// A short number is in most long texts, so it counts only near the word.
    @Test func aNumberFarFromTheWordIsNotClose() {
        let between = String(repeating: "and we talked ", count: 30)
        #expect(!isClose("My locker is 42", "The locker is new, \(between) 42 people came."))
        #expect(!isClose("I got sober on March 14 2025", "Jon is sober, \(between) 2025 was hard."))
        #expect(isClose("My locker is 42", "\(between) my locker, the one with the 42 on it, \(between)"))
    }

    /// "Sat" is Saturday too, but it is mostly another word.
    @Test func aWordLikeAWeekdayIsNoDay() {
        #expect(!isClose("I got sober on Saturday", "Jon sat with a sober friend."))
        #expect(isClose("I got sober on Sat", "Cameron got sober on Saturday."))
    }

    /// Some type "dont" and "OBrien", in the memory or in the text.
    @Test(arguments: [
        ("I don't drink", "i dont drink anymore", true),
        ("I dont drink", "i dont drink anymore", true),
        ("I havent smoked since Monday", "Cameron hasn't smoked since Monday.", true),
        ("Dr O'Brien treats me", "Dr OBrien treats Cameron.", true),
        ("Dr O'Brien treats me", "Dr O\u{2019}Brien treats Cameron.", true),
        ("I've been sober since March 2025", "ive been sober since june 2025", false),
        ("I don't drink", "Cameron drinks tea.", false),
    ])
    func apostrophesCanBeMissing(_ words: String, _ told: String, _ isClose: Bool) {
        #expect(self.isClose(words, told) == isClose)
    }

    /// Text that no index holds, such as a call's title, is read for a quoted name too. Signs are no word of a text.
    @Test(arguments: [
        ("My band is \"The Who\"", "The Who, his band", true),
        ("My band is \"The Who\"", "Who has the band?", false),
        ("My band is \"!!!\"", "The band plays", false),
        ("My band is \u{24D0}\u{24D1}\u{24D2}", "The band plays", false),
    ])
    func aShortNameIsReadWhole(_ words: String, _ told: String, _ isClose: Bool) {
        #expect(self.isClose(words, told) == isClose)
    }

    /// "It" and "was" say nothing, so the whole date is needed.
    @Test func aMemoryWithoutAMainWordNeedsItsWholeDate() {
        #expect(isClose("It was on Tuesday, March 14", "On March 14, a Tuesday, it was."))
        #expect(!isClose("It was on Tuesday, March 14", "On Tuesday 14 of us came."))
        #expect(isClose("It was on March 14 2025", "On 14 March 2025 it was."))
        #expect(!isClose("It was on March 14 2025", "Jon came in March 2025."))
    }

    /// Accents are gone from the names of months too, as from every text.
    @Test func monthsAreReadInTheLanguageOfTheMac() {
        #expect(isClose("Sobre depuis f\u{E9}vrier 2025", "Jon est sobre depuis f\u{E9}vrier.", language: "fr_FR"))
        #expect(isClose("Sobre f\u{E9}vrier 14 2025", "Jon, sobre en f\u{E9}vrier 2025.", language: "fr_FR"))
        #expect(!isClose("Sobre en mars 2025", "Jon, sobre en f\u{E9}vrier 2025.", language: "fr_FR"))
        #expect(isClose("Sobre en f\u{E9}vrier 2025", "Jon, sobre en f\u{E9}vr.", language: "fr_FR"))
        #expect(!isClose("Sobre en f\u{E9}vrier 2025", "Jon, sobre en janv. 2025.", language: "fr_FR"))
    }
}
