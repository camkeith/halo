import Foundation
import HaloCore
import Testing

/// Which connected tools a run offers, and which it leaves out (add-agent-tools D11).
@Suite struct MCPOfferTests {
    private static func tool(
        _ name: String, server: String = "s1", description: String = "Makes one.", padding: Int = 0,
        choice: MCPToolChoice = .chat, changed: Bool = false
    ) -> MCPToolRecord {
        let schema = #"{"type":"object","properties":{}}"# + String(repeating: " ", count: padding)
        return MCPToolRecord(
            serverID: server, name: name, description: description, schema: schema,
            digest: MCPDigest.of(name: name, description: description, schema: schema), choice: choice,
            changed: changed)
    }

    @Test func offAndChangedToolsAreNeverOffered() {
        let tools = [
            Self.tool("a", choice: .off), Self.tool("b", changed: true), Self.tool("c"),
        ]
        #expect(MCPOffer.choose(from: tools, message: "do something", servers: [:]).map(\.name) == ["c"])
        #expect(MCPOffer.withheld(tools[0]) == "Off.")
        #expect(MCPOffer.withheld(tools[1]) == "Changed. Check it again.")
        #expect(MCPOffer.withheld(tools[2]) == nil)
    }

    @Test func oneHugeToolIsLeftOutWithItsOwnSentence() {
        let huge = Self.tool("huge", padding: MCPOffer.largestTool * 4)
        #expect(MCPOffer.isTooLarge(huge))
        #expect(MCPOffer.withheld(huge) == MCPOffer.tooLargeText)
        #expect(MCPOffer.choose(from: [huge, Self.tool("small")], message: "x", servers: [:]).map(\.name) == ["small"])
    }

    @Test func aRunOffersAtMostTwelve() {
        let tools = (1...30).map { Self.tool("tool\($0)") }
        #expect(MCPOffer.choose(from: tools, message: "x", servers: [:]).count == MCPOffer.count)
    }

    @Test func theBudgetStopsTheList() {
        // Each tool costs a large share of the budget, so some fit and the rest wait.
        let tools = (1...8).map { Self.tool("tool\($0)", padding: MCPOffer.tokens) }
        let chosen = MCPOffer.choose(from: tools, message: "x", servers: [:])
        let cost = chosen.reduce(0) { $0 + $1.tokens }
        #expect(!chosen.isEmpty && chosen.count < tools.count)
        #expect(cost <= MCPOffer.tokens)
        // The next one would not have fitted.
        let names = Set(chosen.map(\.name))
        let next = tools.first { !names.contains($0.name) }
        #expect(next != nil)
        #expect(cost + (next?.tokens ?? 0) > MCPOffer.tokens)
    }

    @Test func aServerTheMessageNamesComesFirst() {
        let tools = [Self.tool("alpha", server: "s1"), Self.tool("beta", server: "s2")]
        let chosen = MCPOffer.choose(
            from: tools, message: "file this in Linear please", servers: ["s1": "Notion", "s2": "Linear"])
        #expect(chosen.first?.name == "beta")
        #expect(MCPOffer.server(of: "beta", in: tools) == "s2")
    }

    @Test func sharedWordsRankTheRest() {
        let tools = [
            Self.tool("one", description: "Reads the weather."),
            Self.tool("two", description: "Creates an issue in the tracker."),
        ]
        let chosen = MCPOffer.choose(from: tools, message: "create an issue", servers: [:])
        #expect(chosen.map(\.name) == ["two", "one"])
    }

    @Test func twoServersWithTheSameToolNameOfferItOnce() {
        let tools = [Self.tool("search", server: "s1"), Self.tool("search", server: "s2")]
        let chosen = MCPOffer.choose(from: tools, message: "x", servers: [:])
        #expect(chosen.count == 1)
    }

    @Test func theOrderIsTheSameEveryTime() {
        let tools = (1...5).map { Self.tool("tool\($0)", server: "s\($0 % 2)") }
        let first = MCPOffer.choose(from: tools, message: "x", servers: [:]).map(\.name)
        let again = MCPOffer.choose(from: tools.reversed(), message: "x", servers: [:]).map(\.name)
        #expect(first == again)
    }
}
