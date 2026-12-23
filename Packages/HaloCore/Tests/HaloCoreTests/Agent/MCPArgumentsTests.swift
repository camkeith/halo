import Foundation
import HaloCore
import Testing

/// What a call sends is what its card shows (add-agent-tools D11).
@Suite struct MCPArgumentsTests {
    private static let schema =
        #"{"type":"object","properties":{"title":{"type":"string"},"count":{"type":"integer"},"#
        + #""ratio":{"type":"number"},"draft":{"type":"boolean"},"tags":{"type":"array"},"#
        + #""parent":{"type":["string","null"]},"any":{"anyOf":[{"type":"string"}]}},"required":["title"]}"#

    private static func read(_ json: String) throws -> MCPArguments { try MCPArguments(json, schema: schema) }

    @Test func everyArgumentIsShownAndSent() throws {
        let arguments = try Self.read(
            #"{"title":"Harbor plan","count":3,"tags":["a/b","c"],"draft":false,"parent":null,"extra":{"b":1,"a":2}}"#)
        #expect(
            arguments.shown.map { "\($0.name)=\($0.value)" } == [
                "count=3", "draft=false", #"extra={"a":2,"b":1}"#, "parent=null", #"tags=["a/b","c"]"#,
                "title=Harbor plan",
            ])
        #expect(
            arguments.json
                == #"{"count":3,"draft":false,"extra":{"a":2,"b":1},"parent":null,"tags":["a/b","c"],"title":"Harbor plan"}"#
        )
    }

    /// Of a name written twice, a server could read the one that the card does not show.
    @Test func aNameWrittenTwiceIsSentOnce() throws {
        let arguments = try Self.read(#"{"title":"shown","title":"other"}"#)
        #expect(arguments.shown.count == 1)
        #expect(arguments.json == #"{"title":\#(MCPJSON.text(arguments.shown[0].value))}"#)
    }

    @Test func aMissingOrWrongArgumentNeverReachesTheServer() {
        for (json, message) in [
            (#"{"count":1}"#, "missing required argument title"),
            (#"{"title":1}"#, "argument title is not a valid string"),
            (#"{"title":"a","count":1.5}"#, "argument count is not a valid integer"),
            (#"{"title":"a","count":true}"#, "argument count is not a valid integer"),
            (#"{"title":"a","draft":1}"#, "argument draft is not a valid boolean"),
            (#"{"title":"a","parent":4}"#, "argument parent is not a valid string or null"),
            ("[1]", "the arguments are not a JSON object"),
            (#"{"title":"a"} more"#, "the arguments are not a JSON object"),
            ("", "the arguments are not a JSON object"),
        ] {
            #expect(throws: AgentCallError(message)) { try Self.read(json) }
        }
    }

    @Test func aSchemaHaloCannotReadChecksNothing() throws {
        #expect(try Self.read(#"{"title":"a","any":4,"ratio":2}"#).shown.count == 3)
        #expect(try MCPArguments("{}", schema: "not json").json == "{}")
    }

    @Test func argumentsDeeperThanARequestCanCarryAreRefused() {
        let deep = #"{"title":"a","x":"# + String(repeating: "[", count: 70) + String(repeating: "]", count: 70) + "}"
        #expect(throws: AgentCallError.self) { try Self.read(deep) }
    }

    /// The model writes the names too, so text it read could leave in one.
    @Test func aNameTheSchemaDoesNotHaveIsRefusedWhenItAllowsNoOthers() throws {
        let closed = #"{"type":"object","properties":{"title":{"type":"string"}},"additionalProperties":false}"#
        #expect(try MCPArguments(#"{"title":"a"}"#, schema: closed).shown.count == 1)
        #expect(throws: AgentCallError("unexpected argument secret words")) {
            try MCPArguments(#"{"title":"a","secret words":"b"}"#, schema: closed)
        }
        let long = String(repeating: "w", count: 200)
        #expect(throws: AgentCallError("the name of an argument is too long")) {
            try MCPArguments(#"{"\#(long)":1}"#, schema: "{}")
        }
    }

    /// Escaping is for the eyes. The bytes that leave are the ones the model wrote.
    @Test func whatIsSentIsNotEscaped() throws {
        let arguments = try Self.read(#"{"title":"a\u202Eb\u200Bc"}"#)
        #expect(arguments.shown[0].shown(all: true) == "a\\u{202E}b\\u{200B}c")
        #expect(arguments.json == "{\"title\":\"a\u{202E}b\u{200B}c\"}")
    }
}
