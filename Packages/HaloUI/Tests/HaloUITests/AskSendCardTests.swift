import AppKit
import HaloCore
import SwiftUI
import Testing

@testable import HaloUI

/// The card of a call to a connected tool, drawn (add-agent-tools D11, task 5.6).
@MainActor @Suite struct AskSendCardTests {
    private static func card(
        _ state: MCPSendCard.State = .waiting, value: String = "Harbor plan",
        buttons: [MCPSendCard.Action] = [.allowInThisChat, .allowOnce, .dontAllow]
    ) -> MCPSendCard {
        MCPSendCard(
            id: "c", server: "Linear", address: "https://mcp.example.org/mcp", tool: "create_issue",
            arguments: [.init(name: "title", value: value)], state: state, buttons: buttons)
    }

    private static func height(_ card: MCPSendCard, whole: Set<String> = [], width: CGFloat = 480) -> CGFloat {
        let host = NSHostingView(
            rootView: AskSendCardView(card: card, appearance: .init(), whole: whole, perform: { _ in })
                .frame(width: width))
        return host.fittingSize.height
    }

    /// Nothing that leaves the Mac may be behind the edge of the card.
    @Test func aLongArgumentIsShownWhole() {
        let long = Self.card(value: String(repeating: "word ", count: 400))
        let cut = Self.height(long)
        let whole = Self.height(long, whole: ["title"])
        #expect(whole > cut * 2)
        // A narrow panel wraps the text and cuts none of it.
        #expect(Self.height(long, whole: ["title"], width: 300) > whole)
    }

    @Test func aCardWithoutButtonsIsShorter() {
        #expect(Self.height(Self.card(.sent, buttons: [])) < Self.height(Self.card()))
        #expect(Self.height(Self.card(.unknown, buttons: [])) > Self.height(Self.card(.sent, buttons: [])))
    }

    /// A Return meant for the composer must not allow anything, and an Escape must not refuse it.
    @Test func noKeyAnswersTheCard() throws {
        var pressed: [MCPSendCard.Action] = []
        let host = NSHostingView(
            rootView: AskSendCardView(card: Self.card(), appearance: .init(), perform: { pressed.append($0) }))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 480, height: 300), styleMask: [.titled], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        for (characters, code) in [("\r", UInt16(36)), ("\u{1b}", 53), ("\u{3}", 76)] {
            let event = try #require(
                NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                    windowNumber: window.windowNumber, context: nil, characters: characters,
                    charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
            #expect(!host.performKeyEquivalent(with: event))
        }
        #expect(pressed.isEmpty)
    }
}
