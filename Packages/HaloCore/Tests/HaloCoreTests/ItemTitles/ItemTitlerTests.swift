import Foundation
import Testing

@testable import HaloCore

@Suite struct ItemTitlerTests {
    private static let source = """
        I need to move the dentist appointment from Thursday to the following week, and Cameron said the clinic \
        opens at eight.
        """

    @Test func acceptsACleanAnswer() {
        #expect(
            ItemTitler.resolve(reply: "Moving the dentist appointment", source: Self.source)
                == .accepted("Moving the dentist appointment"))
    }

    @Test func cleansQuotesAndAStopBeforeChecking() {
        #expect(
            ItemTitler.resolve(reply: " \"Moving the dentist appointment.\" ", source: Self.source)
                == .accepted("Moving the dentist appointment"))
    }

    @Test func takesTheFirstLineOfAChattyAnswer() {
        let reply = "\n\nMoving the dentist appointment\n\nI chose this because it names the task."
        #expect(ItemTitler.resolve(reply: reply, source: Self.source).title == "Moving the dentist appointment")
    }

    @Test func refusesAnAnswerThatFailsTheCheck() {
        #expect(ItemTitler.resolve(reply: "Jon's dentist appointment", source: Self.source).problem == .notInSource)
        #expect(ItemTitler.resolve(reply: "", source: Self.source).problem == .empty)
    }

    @Test func onlyAnItemLongerThanFortyCharactersIsWorthTitling() {
        #expect(!ItemTitler.isWorthTitling("On my way"))
        #expect(!ItemTitler.isWorthTitling(String(repeating: "a", count: 40)))
        #expect(ItemTitler.isWorthTitling(String(repeating: "a", count: 41)))
        #expect(!ItemTitler.isWorthTitling("   \(String(repeating: "a", count: 40))   "))
    }

    @Test func theRequestIsBackgroundWorkWithFewTokens() {
        let request = ItemTitler.request(kind: .dictation, source: Self.source)
        #expect(request.role == .notes)
        #expect(!request.role.isInteractive)
        #expect(request.maxTokens == ItemTitlePrompt.maximumTokens)
        #expect(request.temperature == 0)
    }

    @Test func fallbackIsTheItemsFirstWords() {
        #expect(ItemTitler.fallback("On my way") == "On my way")
        #expect(ItemTitler.fallback("  one\ntwo   three ") == "one two three")
        let long = ItemTitler.fallback(Self.source)
        #expect(long.count <= ItemTitleCheck.maximumCharacters)
        #expect(long == "I need to move the dentist appointment from")
    }
}
