import Foundation
import HaloCore
import Testing

/// What the card shows before a call leaves the Mac, and what it says afterwards (add-agent-tools D11, D14).
@Suite struct MCPSendCardTests {
    private static func card(
        _ state: MCPSendCard.State, kind: MCPServerKind = .http, buttons: [MCPSendCard.Action] = []
    ) -> MCPSendCard {
        MCPSendCard(
            id: "step1", server: "Linear", address: "https://mcp.example.org/v1", kind: kind, tool: "create_issue",
            arguments: [MCPSendCard.Argument(name: "title", value: "Harbor plan")], state: state, buttons: buttons)
    }

    @Test func aWaitingCardNamesTheServerTheToolAndTheEdgeOfTheMac() {
        let card = Self.card(.waiting, buttons: [.allowInThisChat, .allowOnce, .dontAllow])
        #expect(card.sentence == "Linear wants to run create_issue.")
        #expect(card.leaves == "This leaves your Mac.")
        #expect(card.isWaiting)
        #expect(card.status == nil)
        #expect(card.buttons.map(\.rawValue) == ["Allow in This Chat", "Allow Once", "Don’t Allow"])
    }

    @Test func aProgramSaysItCanLeaveTheMac() {
        #expect(Self.card(.waiting, kind: .program).leaves == "This can leave your Mac.")
    }

    @Test func aCallWithNoAnswerSaysHaloDoesNotKnow() {
        let card = Self.card(.unknown)
        #expect(card.status == "Sent. Halo does not know whether it worked.")
        #expect(!card.isWaiting && card.buttons.isEmpty)
    }

    @Test func aCallTheServerRefusedWasStillSent() {
        #expect(Self.card(.refused).status == "Sent. The server answered with an error.")
        #expect(Self.card(.running).status == nil && !Self.card(.running).isWaiting)
    }

    @Test func aDeclinedOrFailedCallSaysNothingLeft() {
        #expect(Self.card(.failed).status == "Nothing was sent.")
        #expect(Self.card(.declined).status == "Not sent.")
        #expect(Self.card(.failed).leaves == nil && Self.card(.declined, kind: .program).leaves == nil)
        #expect(!Self.card(.declined).accessibilityLabel.contains("Mac"))
        #expect(Self.card(.unknown).leaves == "This leaves your Mac.")
        #expect(Self.card(.sent).sentence == "Linear ran create_issue.")
    }

    @Test func voiceOverHearsWaitingForYouOnce() {
        let label = Self.card(.waiting).accessibilityLabel
        #expect(label.contains("Waiting for you"))
        #expect(label.components(separatedBy: "Waiting for you").count == 2)
        #expect(!Self.card(.sent).accessibilityLabel.contains("Waiting for you"))
    }

    @Test func aLongArgumentIsCutUntilShowAll() {
        let long = String(repeating: "x", count: MCPSendCard.shownCharacters + 50)
        let argument = MCPSendCard.Argument(name: "text", value: long)
        #expect(argument.isLong)
        #expect(argument.shown(all: false).count == MCPSendCard.shownCharacters)
        #expect(argument.shown(all: true) == long)
        let short = MCPSendCard.Argument(name: "text", value: "short")
        #expect(!short.isLong && short.shown(all: false) == "short")
    }

    /// The server reads characters that draw nothing. The card writes them out, so nothing leaves unseen.
    @Test func hiddenCharactersAreShownAndEmojiStayWhole() {
        let hidden = MCPSendCard.Argument(name: "text", value: "a\u{202E}b\u{200B}c\u{E0041}d\u{0}\n")
        #expect(hidden.shown(all: true) == "a\\u{202E}b\\u{200B}c\\u{E0041}d\\u{0}\n")
        let family = "\u{1F469}\u{200D}\u{1F467} \u{2764}\u{FE0F}"
        #expect(MCPSendCard.Argument(name: "text", value: family).shown(all: true) == family)
    }

    private static func shown(_ text: String) -> String { MCPSendCard.visible(text) }

    /// A joiner stays only where it does its job. Everywhere else it could carry words that nobody sees.
    @Test func joinersStayOnlyWhereTheyJoin() {
        let whole = [
            "\u{1F469}\u{200D}\u{1F467}\u{200D}\u{1F466}",  // a family
            "\u{1F3F3}\u{FE0F}\u{200D}\u{1F308}",  // a rainbow flag
            "\u{1F469}\u{1F3FD}\u{200D}\u{1F4BB}",  // a skin tone, then a profession
            "\u{2764}\u{FE0F}", "1\u{FE0F}\u{20E3}",
            "\u{0645}\u{06CC}\u{200C}\u{062E}\u{0648}\u{0627}\u{0647}\u{0645}",  // Persian: I want
            "\u{0915}\u{094D}\u{200D}\u{0937}",  // Hindi: a half letter
        ]
        for text in whole { #expect(Self.shown(text) == text) }
        #expect(Self.shown("a\u{200D}b") == "a\\u{200D}b")
        #expect(Self.shown("a\u{200C}\u{200C}b") == "a\\u{200C}\\u{200C}b")
        #expect(Self.shown("1\u{FE0F}2") == "1\\u{FE0F}2")
        #expect(Self.shown("\u{2764}\u{FE0F}\u{FE0F}") == "\u{2764}\u{FE0F}\\u{FE0F}")
        #expect(
            Self.shown("\u{1F469}\u{200D}\u{200D}\u{1F467}") == "\u{1F469}\\u{200D}\\u{200D}\u{1F467}")
        #expect(Self.shown("\u{0645}\u{200C}\u{200C}\u{062E}") == "\u{0645}\\u{200C}\\u{200C}\u{062E}")
    }

    /// It looks like one letter. The card must still offer to show it all.
    @Test func aValueThatHidesItsLengthIsLong() {
        let value = MCPSendCard.Argument(name: "a", value: "e" + String(repeating: "\u{0301}", count: 5_000))
        #expect(value.value.count == 1 && value.isLong && value.hiddenCharacters == 4_601)
        #expect(value.shown(all: false).unicodeScalars.count == MCPSendCard.shownCharacters)
        let hidden = MCPSendCard.Argument(name: "a", value: "ok" + String(repeating: "\u{200D}", count: 500))
        #expect(hidden.isLong && hidden.shown(all: true).hasSuffix("\\u{200D}"))
    }

    /// Names, addresses and tools go through the same eyes as the values.
    @Test func nothingOnTheCardIsHidden() {
        var card = Self.card(.waiting)
        card.server = "Lin\u{202E}ear"
        card.address = "/Applications/a\u{200B}b"
        card.tool = "x\u{2066}y"
        #expect(card.sentence == "Lin\\u{202E}ear wants to run x\\u{2066}y.")
        #expect(card.shownAddress == "/Applications/a\\u{200B}b")
        let name = MCPSendCard.Argument(name: "n\u{E0041}" + String(repeating: "m", count: 500), value: "")
        #expect(name.shownName.hasPrefix("n\\u{E0041}mm") && name.shownName.count < 150)
    }
}
