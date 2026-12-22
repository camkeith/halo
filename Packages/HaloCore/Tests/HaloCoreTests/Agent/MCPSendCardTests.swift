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
}
