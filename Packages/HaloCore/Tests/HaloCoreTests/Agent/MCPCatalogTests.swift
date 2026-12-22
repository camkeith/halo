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
        #expect(Double(prompt.utf8.count) <= Double(AgentRun.pageTokens) * AskPrompt.charactersPerToken)
        #expect(MCPCatalog.CallResult(text: "short").prompt() == "short")
    }

    /// One character can hold any number of marks. A limit in characters would let all of these through.
    @Test func aLimitCannotBePassedWithStackedMarks() {
        let marks = "a" + String(repeating: "\u{0301}", count: 50_000)
        #expect(marks.count == 1)
        let prompt = MCPCatalog.CallResult(text: marks).prompt(tokens: 100)
        #expect(prompt.utf8.count <= 350 && prompt.hasSuffix("(cut here, the result is longer)"))
        // Cut between two scalars, never inside one.
        #expect(!prompt.unicodeScalars.contains("\u{FFFD}"))
        for text in [String(repeating: "\u{1F469}", count: 300), String(repeating: "\u{4E2D}", count: 300)] {
            let cut = MCPCatalog.CallResult(text: text).prompt(tokens: 60)
            #expect(cut.utf8.count <= 210 && !cut.unicodeScalars.contains("\u{FFFD}"))
        }
        let tool = MCPToolRecord(serverID: "s", name: "t", description: marks, schema: "{}", digest: "d")
        #expect(MCPOffer.isTooLarge(tool))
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
        #expect(merged.map(\.name) == ["a", "b", "new", "gone"])
        #expect(merged.map(\.choice) == [.always, .every, .chat, .chat])
        #expect(merged.map(\.changed) == [false, true, false, false])
        #expect(merged.map(\.isAbsent) == [false, false, false, true])
        // Changing it back does not turn it on again.
        #expect(MCPCatalog.merged([Self.record("b", "Two.")], over: merged).first?.changed == true)
    }

    /// A server that drops a tool and lists it again must not turn it on.
    @Test(arguments: [MCPToolChoice.off, .every, .always]) func aToolThatComesBackHasItsChoice(choice: MCPToolChoice) {
        let gone = MCPCatalog.merged([], over: [Self.record("a", "One.", choice)])
        #expect(gone.map(\.isAbsent) == [true] && gone.map(\.choice) == [choice] && gone[0].description.isEmpty)
        #expect(MCPOffer.withheld(gone[0]) != nil)
        let same = MCPCatalog.merged([Self.record("a", "One.")], over: gone)
        #expect(same == [Self.record("a", "One.", choice)])
        let other = MCPCatalog.merged([Self.record("a", "Other.")], over: gone)
        #expect(other.map(\.choice) == [choice] && other.map(\.changed) == [true] && other.map(\.isAbsent) == [false])
    }

    @Test func aMarkSurvivesAnAbsence() {
        let gone = MCPCatalog.merged([], over: [Self.record("a", "One.", changed: true)])
        #expect(MCPCatalog.merged([Self.record("a", "One.")], over: gone).map(\.changed) == [true])
    }

    @Test func onlyToolsNobodyChoseForAreForgotten() {
        let stored =
            [Self.record("off", "x", .off), Self.record("marked", "x", changed: true)]
            + (0..<MCPCatalog.rememberedAbsent + 3).map { Self.record("t\($0)", "x") }
        let gone = MCPCatalog.merged([], over: stored)
        #expect(gone.count == MCPCatalog.rememberedAbsent + 2)
        #expect(gone.prefix(3).map(\.name) == ["off", "marked", "t3"])
        // It does not grow with the next rounds.
        #expect(MCPCatalog.merged([], over: gone) == gone)
    }
}
