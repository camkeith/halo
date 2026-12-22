import Foundation
import Testing

@testable import HaloCore

@Suite struct ItemTitleCheckTests {
    private static let dentist = """
        I need to move the dentist appointment from Thursday to the following week. Cameron said the clinic opens \
        at eight. I should call them before Friday so the slot does not go.
        """

    @Test func acceptsATitleOfTheItemsOwnWords() {
        #expect(ItemTitleCheck.check("Moving the dentist appointment", source: Self.dentist) == nil)
        #expect(ItemTitleCheck.check("Call the clinic before Friday", source: Self.dentist) == nil)
    }

    @Test func refusesOneWordAndEightWords() {
        #expect(ItemTitleCheck.check("Dentist", source: Self.dentist) == .tooFewWords)
        #expect(
            ItemTitleCheck.check("Move the dentist appointment to the next week", source: Self.dentist)
                == .tooManyWords)
    }

    @Test func refusesFortyNineCharacters() {
        let source = "The dentist appointment moves because the clinic closes on Thursday afternoon this week."
        let title = "Dentist appointment moves because clinic closes"
        #expect(title.count == 47)
        #expect(ItemTitleCheck.check(title, source: source) == nil)
        let longer = "Dentist appointment moves because the clinic closes"
        #expect(longer.count == 51)
        #expect(ItemTitleCheck.check(longer, source: source) == .tooLong)
    }

    @Test func refusesAForeignName() {
        #expect(ItemTitleCheck.check("Jon moves the dentist appointment", source: Self.dentist) == .notInSource)
        #expect(ItemTitleCheck.check("Cameron moves the dentist appointment", source: Self.dentist) == nil)
    }

    @Test func refusesAChangedNumber() {
        let source = "The clinic opens at eight and I have to be there by nine."
        #expect(ItemTitleCheck.check("Clinic opens at 8", source: source) == nil)
        #expect(ItemTitleCheck.check("Clinic opens at 10", source: source) == .notInSource)
    }

    @Test func refusesAGenericTitle() {
        for generic in ["Meeting notes", "Summary", "Untitled", "Conversation", "Dictation"] {
            #expect(ItemTitleCheck.check(generic, source: Self.dentist) != nil, "\(generic) should be refused")
        }
    }

    @Test func refusesATitleOfOnlyFunctionWords() {
        #expect(ItemTitleCheck.check("Team meeting discussion", source: Self.dentist) == .noContentWord)
    }

    @Test func refusesTheOppositeOfWhatWasSaid() {
        let source = "We should not buy the blue tiles, because the grey ones arrive on Monday."
        #expect(ItemTitleCheck.check("Buy the blue tiles", source: source) == .opposed)
        #expect(ItemTitleCheck.check("Not buying the blue tiles", source: source) == nil)
    }

    @Test func refusesMarkdownAndTwoLines() {
        #expect(ItemTitleCheck.check("## Dentist appointment", source: Self.dentist) == .markdown)
        #expect(ItemTitleCheck.check("Dentist appointment\nand the clinic", source: Self.dentist) == .multipleLines)
    }

    @Test func refusesQuotesAndATrailingStop() {
        #expect(ItemTitleCheck.check("Moving the \"dentist\" appointment", source: Self.dentist) == .quoted)
        #expect(ItemTitleCheck.check("Moving the dentist appointment!", source: Self.dentist) == .trailingPunctuation)
    }

    @Test func acceptsJapaneseWithoutCountingWords() {
        let source = "\u{6B6F}\u{79D1}\u{306E}\u{4E88}\u{7D04}\u{3092}\u{6765}\u{9031}\u{306B}\u{79FB}\u{3059}"
        let title = "\u{6B6F}\u{79D1}\u{306E}\u{4E88}\u{7D04}"
        #expect(title.split(whereSeparator: \.isWhitespace).count == 1)
        #expect(ItemTitleCheck.check(title, source: source) == nil)
    }

    @Test func refusesAnEmptyTitle() {
        #expect(ItemTitleCheck.check("   ", source: Self.dentist) == .empty)
    }

    @Test func cleanTakesOffQuotesLabelsAndOneStop() {
        #expect(ItemTitleCheck.clean("  \"Moving the dentist appointment.\"  ") == "Moving the dentist appointment")
        #expect(ItemTitleCheck.clean("Title: Moving the dentist appointment") == "Moving the dentist appointment")
        #expect(ItemTitleCheck.clean("\u{201C}Call the clinic\u{201D}") == "Call the clinic")
        #expect(ItemTitleCheck.clean("Call the clinic") == "Call the clinic")
    }

    private static let thursday = """
        I need to move the dentist appointment from Thursday to the following week, and Cameron said the clinic \
        opens at eight.
        """

    @Test(arguments: [
        "Jo moves the dentist appointment", "Ed moves the dentist appointment", "Will moves the dentist appointment",
        "Li's dentist appointment", "May dentist appointment", "UK dentist appointment",
    ])
    func refusesAFirstWordThatWasNotSaid(title: String) {
        #expect(ItemTitleCheck.check(title, source: Self.thursday) == .notInSource)
    }

    @Test(arguments: [
        "Dentist appointment for Jo", "Dentist appointment for jo", "Dentist: Jo moves the appointment",
        "Dentist appointment for An", "Team dentist appointment", "Dentist appointment after Thursday",
        "Cameron has no dentist appointment",
    ])
    func refusesALaterWordThatWasNotSaid(title: String) {
        #expect(ItemTitleCheck.check(title, source: Self.thursday) == .notInSource)
    }

    @Test(arguments: [
        "The dentist appointment", "My dentist appointment", "Moving the dentist appointment",
        "About the dentist appointment", "Getting the dentist appointment moved", "Cameron on the clinic",
        "Cameron's dentist appointment",
    ])
    func acceptsConnectingWordsAndSaidWords(title: String) {
        #expect(ItemTitleCheck.check(title, source: Self.thursday) == nil)
    }

    @Test func refusesANumberThatOnlyStartsLikeTheSaidOne() {
        let source = "Order 120 blue tiles for the bathroom before Friday."
        #expect(ItemTitleCheck.check("Order 1200 blue tiles", source: source) == .notInSource)
        #expect(ItemTitleCheck.check("Order 120 blue tiles", source: source) == nil)
    }

    @Test func refusesANoThatSaysTheOpposite() {
        #expect(ItemTitleCheck.check("No dentist appointment", source: Self.thursday) == .notInSource)
        let answered = "No, Friday is bad. I need to move the dentist appointment."
        #expect(ItemTitleCheck.check("No dentist appointment", source: answered) == .opposed)
        #expect(ItemTitleCheck.check("Move the dentist appointment", source: answered) == nil)

        let none = "There is no dentist appointment on Thursday, so I can stay at the office."
        #expect(ItemTitleCheck.check("Dentist appointment on Thursday", source: none) == .opposed)
        #expect(ItemTitleCheck.check("No dentist appointment on Thursday", source: none) == nil)
    }

    @Test(arguments: [
        "Send the report to Cameron no later than Friday.", "No I need to send the report to Cameron on Friday.",
        "There is no rush but send the report to Cameron.",
    ])
    func aNoThatDeniesNothingRefusesNothing(source: String) {
        #expect(ItemTitleCheck.check("Send the report to Cameron", source: source) == nil)
    }

    /// The person changed their mind later in the same dictation.
    @Test func refusesATitleThatALaterSentenceTakesBack() {
        let source = "Order the blue tiles today. Actually, do not order the blue tiles, the grey ones are cheaper."
        #expect(ItemTitleCheck.check("Order the blue tiles", source: source) == .opposed)
    }

    @Test func refusesAGenericTitleOfTheItemsOwnWords() {
        let source = "Send Cameron the meeting notes before the clinic opens."
        #expect(ItemTitleCheck.check("Meeting notes", source: source) == .generic)
    }

    @Test(arguments: ["- Moving the dentist appointment", "1. Moving the dentist appointment", "+ Dentist appointment"])
    func refusesAListMark(title: String) {
        #expect(ItemTitleCheck.check(title, source: Self.thursday + " One more thing.") == .markdown)
    }

    @Test func refusesAHiddenDirectionMark() {
        let title = "Moving the \u{202E}dentist appointment"
        #expect(ItemTitleCheck.check(title, source: Self.thursday) == .hiddenCharacter)
    }
}
