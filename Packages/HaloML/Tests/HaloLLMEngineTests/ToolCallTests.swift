import Foundation
import HaloCore
import Jinja
import MLXLMCommon
import Testing

@testable import HaloLLMEngine

/// Reading the calls in a reply (add-agent-tools D2). Every installed language model's template teaches one dialect,
/// Qwen's XML functions; `LLMRealModelTests` checks that on the installed folders.
@Suite struct ToolCallTests {
    static let tools = [
        LLMTool(
            name: "create_note", description: "Creates a \"note\".",
            parameters:
                #"{"type":"object","properties":{"title":{"type":"string"},"text":{"type":"string"}},"required":["title","text"],"additionalProperties":false}"#
        ),
        LLMTool(
            name: "open_item", description: "Reads an item.",
            parameters: #"{"type":"object","properties":{"item":{"type":"integer"}},"required":["item"]}"#),
    ]

    /// Writes the calls of earlier replies as the installed templates do: ">" stands right after each name.
    static let earlierCallTemplate = """
        {%- for message in messages %}{{- message.content }}{%- for call in message.tool_calls or [] %}\
        {{- '<tool_call>\\n<function=' + call.function.name + '>\\n' }}\
        {%- for name, value in call.function.arguments|items %}\
        {{- '<parameter=' + name + '>\\n' }}{{- value|string }}{{- '\\n</parameter>\\n' }}{%- endfor %}\
        {{- '</function>\\n</tool_call>' }}{%- endfor %}{%- endfor %}
        """

    static func call(_ name: String, _ arguments: [(String, String)]) -> String {
        let parameters = arguments.map { "<parameter=\($0.0)>\n\($0.1)\n</parameter>\n" }.joined()
        return "<tool_call>\n<function=\(name)>\n\(parameters)</function>\n</tool_call>"
    }

    /// Reads `text` whole, and again in pieces of `size` characters, as it streams. Both must give the same.
    static func read(_ text: String, size: Int = 3) -> (text: String, calls: [LLMToolCall], malformed: Int) {
        var whole = ToolCallReader(format: .xmlFunction, tools: tools)
        let visible = whole.read(text) + whole.finish()
        var streamed = ToolCallReader(format: .xmlFunction, tools: tools)
        var pieces = ""
        var rest = Substring(text)
        while !rest.isEmpty {
            pieces += streamed.read(String(rest.prefix(size)))
            rest = rest.dropFirst(size)
        }
        pieces += streamed.finish()
        #expect(pieces == visible)
        // The library gives each call it reads a random id.
        #expect(streamed.calls.map(\.function) == whole.calls.map(\.function))
        #expect(streamed.malformed == whole.malformed)
        return (visible, whole.calls.map { LLMToolCall($0) }, whole.malformed)
    }

    @Test func theTemplateNamesTheDialect() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "ToolCallTests-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        #expect(ToolCallFormat.prompted(in: folder) == nil)
        let template = folder.appending(path: "chat_template.jinja")
        // The template source spells the line break as an escape.
        try #"{{- '<tool_call>\n<function=example_function_name>\n' }}"#.write(
            to: template, atomically: true, encoding: .utf8)
        #expect(ToolCallFormat.prompted(in: folder) == .xmlFunction)
        // Another dialect is one that Halo does not read.
        try #"{{- '<|tool_call>call:' + call.name + '{' }}"#.write(to: template, atomically: true, encoding: .utf8)
        #expect(ToolCallFormat.prompted(in: folder) == nil)
        try "{{- message.content }}".write(to: template, atomically: true, encoding: .utf8)
        #expect(ToolCallFormat.prompted(in: folder) == nil)
    }

    @Test func textBeforeACallStaysText() {
        let reply = Self.read("Let me look.\n\n" + Self.call("open_item", [("item", "3")]))
        #expect(reply.text == "Let me look.\n\n")
        #expect(reply.calls == [LLMToolCall(name: "open_item", arguments: #"{"item":3}"#)])
        #expect(reply.malformed == 0)
    }

    @Test func twoCallsInOneReplyKeepTheirOrder() {
        // The same parameter in both calls is not a repeated one.
        let first = Self.call("create_note", [("title", "Pier"), ("text", "Call Jon about a/b")])
        let second = Self.call("create_note", [("title", "Harbor"), ("text", "x > y")])
        for separator in ["\n", ""] {
            let reply = Self.read(first + separator + second)
            #expect(
                reply.calls == [
                    LLMToolCall(name: "create_note", arguments: #"{"text":"Call Jon about a/b","title":"Pier"}"#),
                    LLMToolCall(name: "create_note", arguments: #"{"text":"x > y","title":"Harbor"}"#),
                ])
            #expect(reply.malformed == 0)
        }
    }

    @Test func aCallThatWasCutOffIsMalformedAndNotText() {
        let whole = Self.call("create_note", [("title", "Pier"), ("text", "A long text")])
        let reply = Self.read("Sure. " + whole.prefix(whole.count - 40))
        #expect(reply.text == "Sure. ")
        #expect(reply.calls.isEmpty)
        #expect(reply.malformed == 1)
    }

    /// The library keeps the last of two values without a word, so Halo looks for itself.
    @Test func aRepeatedParameterIsMalformed() {
        let repeated = Self.call("create_note", [("title", "Pier"), ("text", "a"), ("title", "Harbor")])
        let reply = Self.read(repeated + Self.call("open_item", [("item", "3")]))
        #expect(reply.calls.map(\.name) == ["open_item"])
        #expect(reply.malformed == 1)
    }

    @Test func aToolThatWasNotOfferedIsMalformed() {
        let reply = Self.read(Self.call("delete_note", [("title", "Pier")]))
        #expect(reply.calls.isEmpty && reply.text.isEmpty)
        #expect(reply.malformed == 1)
    }

    /// The last round offers no tools. A call that the model still writes must not reach the owner as text.
    @Test func withoutToolsEveryCallIsMalformed() {
        var reader = ToolCallReader(format: .xmlFunction, tools: [])
        let text = reader.read("Done. " + Self.call("open_item", [("item", "3")])) + reader.finish()
        #expect(text == "Done. ")
        #expect(reader.calls.isEmpty && reader.malformed == 1)
    }

    @Test func aReplyWithoutCallsIsItsText() {
        let text = "Use <b>bold</b> when a < b, and `x -> y`.\n\n- [ ] Call Jon"
        let reply = Self.read(text)
        #expect(reply.text == text)
        #expect(reply.calls.isEmpty && reply.malformed == 0)
    }

    @Test func aToolRendersItsSchemaInTheWrittenOrder() throws {
        let value = try Self.tools[0].templateValue()
        guard case .object(let tool) = value, case .object(let function)? = tool[.string("function")],
            case .object(let parameters)? = function[.string("parameters")]
        else {
            Issue.record("not an object")
            return
        }
        func names(_ keys: some Sequence<ObjectKey>) -> [String] {
            keys.compactMap { if case .string(let name) = $0 { name } else { nil } }
        }
        #expect(names(tool.keys) == ["type", "function"])
        #expect(names(function.keys) == ["name", "description", "parameters"])
        #expect(names(parameters.keys) == ["type", "properties", "required", "additionalProperties"])
        guard case .string(let description)? = function[.string("description")] else {
            Issue.record("no description")
            return
        }
        #expect(description == "Creates a \"note\".")
    }

    /// The template writes the marks around a call that Halo read, in Qwen's form, so reading it again gives the same.
    @Test func theTemplateWritesAnEarlierCall() async throws {
        let folder = try QuickCheckTests.folder(template: Self.earlierCallTemplate)
        defer { try? FileManager.default.removeItem(at: folder) }
        let tokenizer = try await TokenizerBridge.load(from: folder)
        let calls = [
            LLMToolCall(name: "create_note", arguments: #"{"text":"a \"b\"\nc","title":"Pier"}"#),
            LLMToolCall(name: "open_item", arguments: #"{"item":3}"#),
        ]
        let messages: [[String: any Sendable]] = [
            ["role": "assistant", "content": "Let me look.\n\n", "tool_calls": try calls.templateValue()]
        ]
        let rendered = tokenizer.decode(
            tokenIds: try tokenizer.render(messages, tools: nil), skipSpecialTokens: false)
        #expect(
            rendered == "Let me look.\n\n" + Self.call("create_note", [("text", "a \"b\"\nc"), ("title", "Pier")])
                + Self.call("open_item", [("item", "3")]))
        #expect(Self.read(rendered).calls == calls)
    }

    /// The first would rename the tool or the call. Connected tools bring their schemas from outside.
    @Test(arguments: [
        #"{},"name":"evil""#, #"{}},"function":{"name":"evil"}"#, "{", "", "[]", "3", "{} {}", #"{"a":1,}"#,
        #"{"a":nan}"#, #"{"a":inf}"#, #"{"a":1e999}"#, #"{"a":+5}"#, #"{"a":01}"#, #"{"a":0x10}"#, #"{"a":1.}"#,
        #"{"a":1,"a":2}"#,
    ]) func whatIsNotOneStrictObjectIsRefused(json: String) {
        let tool = LLMTool(name: "t", description: "", parameters: json)
        #expect(throws: LLMServiceError.malformedSpec) { try tool.templateValue() }
        let calls = [LLMToolCall(name: "t", arguments: json)]
        #expect(throws: LLMServiceError.malformedSpec) { try calls.templateValue() }
    }

    @Test func deepSchemasAreRefusedBeforeTheStackRunsOut() throws {
        func tool(depth: Int) -> LLMTool {
            let (open, close) = (String(repeating: "[", count: depth - 1), String(repeating: "]", count: depth - 1))
            return LLMTool(name: "t", description: "", parameters: #"{"a":"# + open + close + "}")
        }
        func call(depth: Int) -> [LLMToolCall] { [LLMToolCall(name: "t", arguments: tool(depth: depth).parameters)] }
        // The levels that Halo writes around either do not count.
        _ = try tool(depth: OrderedJSON.maximumDepth).templateValue()
        _ = try call(depth: OrderedJSON.maximumDepth).templateValue()
        for depth in [OrderedJSON.maximumDepth + 1, 100_000] {
            #expect(throws: LLMServiceError.malformedSpec) { try tool(depth: depth).templateValue() }
            #expect(throws: LLMServiceError.malformedSpec) { try call(depth: depth).templateValue() }
        }
    }

    @Test func aSchemaKeepsItsNumbers() throws {
        let tool = LLMTool(name: "t", description: "", parameters: #"{"a":-0,"b":1.5,"c":1e2,"d":0.25E-1}"#)
        guard case .object(let root) = try tool.templateValue(),
            case .object(let function)? = root[.string("function")],
            case .object(let numbers)? = function[.string("parameters")]
        else {
            Issue.record("not an object")
            return
        }
        #expect(Array(numbers.values) == [.int(0), .double(1.5), .double(100), .double(0.025)])
    }
}
