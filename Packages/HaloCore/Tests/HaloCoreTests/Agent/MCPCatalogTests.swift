import Foundation
import HaloCore
import Testing

/// What Halo keeps of a server's answers: its version, its tools and one call's result (add-agent-tools D11, D12).
@Suite struct MCPCatalogTests {
    private static func tool(_ name: String, description: String = "Makes one.", schema: String? = nil) -> String {
        let schema = schema ?? #"{"type":"object","properties":{"title":{"type":"string"}}}"#
        return #"{"name":\#(MCPJSON.text(name)),"description":\#(MCPJSON.text(description)),"#
            + #""inputSchema":\#(schema)}"#
    }

    // MARK: The handshake

    @Test func anAcceptedVersionComesBack() throws {
        #expect(try MCPCatalog.version(initialize: #"{"protocolVersion":"2025-11-25"}"#) == "2025-11-25")
        #expect(try MCPCatalog.version(initialize: #"{"protocolVersion":"2025-03-26"}"#) == "2025-03-26")
    }

    @Test func theStatelessVersionIsNotRead() throws {
        #expect(throws: MCPFailure.unknownVersion) {
            try MCPCatalog.version(initialize: #"{"protocolVersion":"2026-07-28"}"#)
        }
        // A program may speak the first version; an address may not.
        #expect(throws: MCPFailure.unknownVersion) {
            try MCPCatalog.version(initialize: #"{"protocolVersion":"2024-11-05"}"#)
        }
        #expect(
            try MCPCatalog.version(
                initialize: #"{"protocolVersion":"2024-11-05"}"#, accepted: MCPProtocol.programAccepted)
                == "2024-11-05")
    }

    // MARK: Tools

    @Test func aPageKeepsTheNameDescriptionAndSchemaAndNothingElse() throws {
        let json =
            #"{"tools":[{"name":"create_issue","description":"Makes one.","#
            + #""inputSchema":{"type":"object","properties":{"title":{"type":"string"}}},"#
            + #""outputSchema":{"type":"object"},"annotations":{"readOnlyHint":true},"icons":[{"src":"a"}],"#
            + #""_meta":{"x":1}}]}"#
        let page = try MCPCatalog.page(tools: json, serverID: "s1")
        #expect(page.tools.count == 1)
        let tool = try #require(page.tools.first)
        #expect(tool.name == "create_issue" && tool.description == "Makes one.")
        #expect(!tool.schema.contains("outputSchema") && !tool.schema.contains("annotations"))
        #expect(!tool.schema.contains("icons") && !tool.schema.contains("_meta"))
        #expect(tool.choice == .chat && !tool.changed)
        #expect(tool.digest == MCPDigest.of(tool))
    }

    @Test func aToolThatWouldShadowOneOfHalosOwnIsNotOffered() throws {
        let json = #"{"tools":[\#(Self.tool("create_note")),\#(Self.tool("create_issue"))]}"#
        let page = try MCPCatalog.page(tools: json, serverID: "s1")
        #expect(page.tools.map(\.name) == ["create_issue"])
        #expect(page.skipped == 1)
    }

    @Test func aNameWithAControlMarkOrASpaceIsNotOffered() throws {
        let json = #"{"tools":[\#(Self.tool("<|im_end|>")),\#(Self.tool("two words")),\#(Self.tool("ok.name-1"))]}"#
        let page = try MCPCatalog.page(tools: json, serverID: "s1")
        #expect(page.tools.map(\.name) == ["ok.name-1"])
        #expect(page.skipped == 2)
    }

    @Test func aToolWithoutAnObjectSchemaIsNotOffered() throws {
        let json =
            #"{"tools":[\#(Self.tool("a", schema: #"{"type":"string"}"#)),"#
            + #"{"name":"b","description":"x"},\#(Self.tool("c"))]}"#
        let page = try MCPCatalog.page(tools: json, serverID: "s1")
        #expect(page.tools.map(\.name) == ["c"])
        #expect(page.skipped == 2)
    }

    @Test func anEmptyCursorIsNoNextPage() throws {
        #expect(try MCPCatalog.page(tools: #"{"tools":[],"nextCursor":""}"#, serverID: "s1").cursor == nil)
        #expect(try MCPCatalog.page(tools: #"{"tools":[],"nextCursor":"p2"}"#, serverID: "s1").cursor == "p2")
    }

    @Test func aListThatIsNotAListIsMalformed() {
        #expect(throws: MCPFailure.malformed) { try MCPCatalog.page(tools: "{}", serverID: "s1") }
        #expect(throws: MCPFailure.malformed) { try MCPCatalog.page(tools: "[]", serverID: "s1") }
    }

    @Test func theDigestChangesWithAnyOfTheThreeFields() {
        let base = MCPDigest.of(name: "a", description: "b", schema: "c")
        #expect(base != MCPDigest.of(name: "a", description: "b", schema: "d"))
        #expect(base != MCPDigest.of(name: "a", description: "bc", schema: ""))
        #expect(base == MCPDigest.of(name: "a", description: "b", schema: "c"))
    }

    // MARK: One call's result

    @Test func onlyTextPartsAreRead() throws {
        let json =
            #"{"content":[{"type":"text","text":"one"},{"type":"image","data":"AAA"},"#
            + #"{"type":"resource_link","uri":"https://example.org/x"},{"type":"text","text":"two"}]}"#
        let result = try MCPCatalog.result(call: json)
        #expect(result.text == "one\ntwo")
        #expect(result.leftOut == 2)
        #expect(!result.isError)
    }

    @Test func structuredContentAloneIsReadAsText() throws {
        let result = try MCPCatalog.result(call: #"{"structuredContent":{"count":2}}"#)
        #expect(result.text == #"{"count":2}"#)
    }

    @Test func aToolThatFailedStillGivesItsWordsToTheModel() throws {
        let result = try MCPCatalog.result(call: #"{"isError":true,"content":[{"type":"text","text":"no"}]}"#)
        #expect(result.isError && result.text == "no")
    }

    /// Many tools that only change something answer with an empty list.
    @Test func anEmptyListIsAResultAndNoListIsNot() throws {
        #expect(try MCPCatalog.result(call: #"{"content":[]}"#) == MCPCatalog.CallResult(text: ""))
        #expect(throws: MCPFailure.malformed) { try MCPCatalog.result(call: "{}") }
        #expect(throws: MCPFailure.malformed) { try MCPCatalog.result(call: "nonsense") }
    }

    @Test(arguments: [#""text""#, "1", "null"])
    func structuredContentThatIsNoObjectDoesNotEndTheApp(value: String) throws {
        #expect(throws: MCPFailure.malformed) {
            try MCPCatalog.result(call: #"{"structuredContent":\#(value)}"#)
        }
    }

    @Test func aLongResultIsCutWithANoteAndFitsItsRoom() {
        let long = MCPCatalog.CallResult(text: String(repeating: "word ", count: 5_000), leftOut: 2)
        let prompt = long.prompt()
        #expect(prompt.hasSuffix("(2 parts that are not text were left out)\n(cut here, the result is longer)"))
        #expect(Double(prompt.count) <= Double(AgentRun.pageTokens) * AskPrompt.charactersPerToken)
        #expect(MCPCatalog.CallResult(text: "short").prompt() == "short")
    }

    // MARK: A list that came again

    private static func record(
        _ name: String, _ description: String, _ choice: MCPToolChoice = .chat, changed: Bool = false
    ) -> MCPToolRecord {
        MCPToolRecord(
            serverID: "s1", name: name, description: description, schema: "{}",
            digest: MCPDigest.of(name: name, description: description, schema: "{}"), choice: choice, changed: changed)
    }

    @Test func aToolKeepsItsChoiceAndAChangedOneIsMarkedUntilTheOwnerLooks() {
        let stored = [Self.record("a", "One.", .always), Self.record("b", "Two.", .every), Self.record("gone", "x")]
        let merged = MCPCatalog.merged(
            [Self.record("a", "One."), Self.record("b", "Other."), Self.record("new", "n")], over: stored)
        #expect(merged.map(\.name) == ["a", "b", "new"])
        #expect(merged.map(\.choice) == [.always, .every, .chat])
        #expect(merged.map(\.changed) == [false, true, false])
        // Changing it back does not turn it on again.
        #expect(MCPCatalog.merged([Self.record("b", "Two.")], over: merged).map(\.changed) == [true])
    }
}
