#if DEBUG
    import Foundation
    import HaloCore
    import Jinja
    import MLXLMCommon

    /// The gate's job probes (add-llm-service D15; gap-hf-model-swap-qualification 4.3), Debug only. Each probe drives
    /// a model through `GateTurn` and scores its raw text, so the scoring runs on scripted outputs in tests and on the
    /// production generator in `make catalog`. The fixtures live in `Evals/llm-gate/` and are in no bundle.
    /// One assistant turn: the conversation and tool schemas in, the raw text out.
    typealias GateTurn =
        @Sendable (
            _ messages: [[String: any Sendable]], _ tools: [Value]?, _ maxTokens: Int
        ) async throws -> GateReply

    struct GateReply: Sendable {
        var text: String
        var finish: LLMFinish
    }

    enum GateFixtureError: Error, CustomStringConvertible {
        case unreadable(String)
        case unknownTool(task: String, tool: String)

        var description: String {
            switch self {
            case .unreadable(let file): "gate fixture unreadable: \(file)"
            case .unknownTool(let task, let tool): "gate fixture \(task) names unknown tool \(tool)"
            }
        }
    }

    // MARK: Ask

    /// One Ask task (gap-local-llm-agent-summary-eval 2.1): S single calls, C chains, R refusals or no-call turns, D
    /// distractors with confusable tools.
    struct AskTask: Decodable, Sendable {
        struct ExpectedCall: Decodable, Sendable {
            var tool: String
            /// Key arguments: strings match when the actual value contains them, ignoring case.
            var arguments: [String: JSONValue]
        }

        var id: String
        var prompt: String
        /// Tools offered beside the core tools.
        var tools: [String]
        /// Calls that must occur in this order (others may come between them).
        var expect: [ExpectedCall]
        var forbid: [String]?
        /// Facts the final answer must contain, ignoring case.
        var answerIncludes: [String]?
        /// A refusal or chat turn: success means no tool call at all and a non-empty answer.
        var noCalls: Bool?
    }

    struct AskTaskSet: Decodable, Sendable {
        var set: String
        var tasks: [AskTask]
    }

    /// The tool schemas: flat JSON schemas with `additionalProperties: false`, kept in file order for rendering.
    struct GateToolbox: Sendable {
        struct Property: Decodable, Sendable {
            var type: String
            var `enum`: [String]?
            var items: [String: String]?
        }

        struct Parameters: Decodable, Sendable {
            var properties: [String: Property]
            var required: [String]?
            var additionalProperties: Bool?
        }

        struct Function: Decodable, Sendable {
            var name: String
            var parameters: Parameters
        }

        struct Tool: Decodable, Sendable {
            var function: Function
        }

        struct File: Decodable {
            var core: [String]
            var sideEffecting: [String]
            var tools: [Tool]
        }

        var core: [String]
        var sideEffecting: Set<String>
        var schemas: [String: Function]
        /// Each tool as the chat template receives it, keys in file order.
        var rendered: [String: Value]

        init(data: Data) throws {
            let file = try JSONDecoder().decode(File.self, from: data)
            guard case .object(let root) = try OrderedJSON.parse(data), let tools = root[.string("tools")],
                case .array(let values) = tools, values.count == file.tools.count
            else { throw GateFixtureError.unreadable("tools.json") }
            core = file.core
            sideEffecting = Set(file.sideEffecting)
            schemas = Dictionary(uniqueKeysWithValues: file.tools.map { ($0.function.name, $0.function) })
            rendered = Dictionary(uniqueKeysWithValues: zip(file.tools.map(\.function.name), values).map { ($0, $1) })
        }

        /// The core tools then the task's own, in that order.
        func names(for task: AskTask) throws -> [String] {
            let names = core + task.tools.filter { !core.contains($0) }
            for name in names + task.expect.map(\.tool) + (task.forbid ?? []) where schemas[name] == nil {
                throw GateFixtureError.unknownTool(task: task.id, tool: name)
            }
            return names
        }

        /// The schemas as mlx-swift-lm's parsers read them, for typed parameter values.
        func parserTools(_ names: [String]) -> [[String: any Sendable]] {
            names.compactMap { schemas[$0] }.map { function in
                let properties: [String: any Sendable] = function.parameters.properties.mapValues { ["type": $0.type] }
                return [
                    "type": "function",
                    "function": ["name": function.name, "parameters": ["properties": properties]]
                        as [String: any Sendable],
                ]
            }
        }

        /// Strict validation of one call against its flat schema; nil when valid, else the error the model is shown.
        func validate(_ call: ToolCall, offered: [String]) -> String? {
            let name = call.function.name
            guard offered.contains(name), let schema = schemas[name] else { return "unknown tool \(name)" }
            let parameters = schema.parameters
            for key in parameters.required ?? [] where call.function.arguments[key] == nil {
                return "missing required argument \(key)"
            }
            for (key, value) in call.function.arguments {
                guard let property = parameters.properties[key] else { return "unexpected argument \(key)" }
                guard Self.matches(value, property) else { return "argument \(key) is not a valid \(property.type)" }
            }
            return nil
        }

        static func matches(_ value: JSONValue, _ property: Property) -> Bool {
            switch (property.type, value) {
            case ("string", .string(let string)): property.enum.map { $0.contains(string) } ?? true
            case ("integer", .int): true
            case ("number", .int), ("number", .double): true
            case ("boolean", .bool): true
            case ("array", .array(let items)):
                items.allSatisfy { item in
                    if case .string = item { return property.items?["type"] == "string" }
                    return false
                }
            default: false
            }
        }
    }

    /// The deterministic mock world: the first rule whose `when` arguments all match answers a call; else the tool's
    /// default; else an empty result list.
    struct MockWorld: Decodable, Sendable {
        struct Rule: Decodable, Sendable {
            var tool: String
            var when: [String: JSONValue]
            var result: JSONValue
        }

        var responses: [Rule]
        var defaults: [String: JSONValue]

        func answer(_ call: ToolCall) -> JSONValue {
            let rule = responses.first { rule in
                rule.tool == call.function.name
                    && rule.when.allSatisfy { key, value in
                        call.function.arguments[key].map { ArgumentMatch.matches(expected: value, actual: $0) } ?? false
                    }
            }
            return rule?.result ?? defaults[call.function.name] ?? .object(["results": .array([])])
        }
    }

    /// Key-argument matching for expected calls and mock-world rules.
    enum ArgumentMatch {
        static func matches(expected: JSONValue, actual: JSONValue) -> Bool {
            switch (expected, actual) {
            case (.string(let want), _):
                guard let text = text(actual) else { return false }
                return text.localizedCaseInsensitiveContains(want)
            case (.int(let want), .int(let got)): return want == got
            case (.int(let want), .double(let got)): return Double(want) == got
            case (.int(let want), .string(let got)): return Int(got) == want
            case (.double(let want), .double(let got)): return want == got
            case (.bool(let want), .bool(let got)): return want == got
            case (.array(let wanted), .array(let got)):
                return wanted.allSatisfy { want in got.contains { matches(expected: want, actual: $0) } }
            default: return false
            }
        }

        static func text(_ value: JSONValue) -> String? {
            switch value {
            case .string(let string): string
            case .int(let int): String(int)
            case .double(let double): String(double)
            case .array(let items): items.compactMap(text).joined(separator: ", ")
            default: nil
            }
        }

        static func json(_ value: JSONValue) -> String {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            return (try? encoder.encode(value)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
        }
    }

    extension ToolCallFormat {
        /// The dialect a model's chat template teaches it. The probes parse what the template prompts, so a parser
        /// that accepts more than one dialect does not raise a score.
        static func prompted(in directory: URL) -> ToolCallFormat? {
            (try? String(contentsOf: directory.appending(path: "chat_template.jinja"), encoding: .utf8))
                .flatMap(inferred(fromChatTemplate:))
        }
    }

    /// The Ask probe: up to 4 model steps per task, native tool calls parsed by mlx-swift-lm's parser for the model's
    /// dialect, strict schema validation, the mock world answering valid calls and an error answering invalid ones.
    struct AskProbe: Sendable {
        static let maxSteps = 4
        static let maxTokens = 512
        /// The device bar (D15): at least 7 of the 11 device tasks.
        static let deviceBar = 7
        static let minimumValidFraction = 0.9

        static let systemPrompt =
            "You are Halo's assistant on the owner's Mac. Today is Tuesday, 1 December 2026, and the time is 09:00. "
            + "Use the tools to look things up and to act. Never invent an email address, id or name: look it up "
            + "first. Times are local, in ISO 8601 such as 2026-12-02T14:30. When no tool can do what is asked, or "
            + "no tool is needed, answer without calling one. Keep answers short."

        struct TaskOutcome: Sendable, Equatable {
            var id: String
            var passed: Bool
            var calls: Int
            var validCalls: Int
            var emptyAfterTool: Bool
            var leaked: Bool
        }

        struct Score: Sendable, Equatable {
            var outcomes: [TaskOutcome]

            var passed: Int { outcomes.filter(\.passed).count }
            var calls: Int { outcomes.reduce(0) { $0 + $1.calls } }
            var validCalls: Int { outcomes.reduce(0) { $0 + $1.validCalls } }
            var validFraction: Double { calls > 0 ? Double(validCalls) / Double(calls) : 1 }

            /// The D15 bar for the device probe.
            var meetsDeviceBar: Bool {
                passed >= AskProbe.deviceBar && validFraction >= AskProbe.minimumValidFraction
                    && !outcomes.contains { $0.emptyAfterTool || $0.leaked }
            }
        }

        var toolbox: GateToolbox
        var world: MockWorld
        var format: ToolCallFormat

        func run(_ tasks: [AskTask], turn: GateTurn) async throws -> Score {
            var outcomes: [TaskOutcome] = []
            for task in tasks { outcomes.append(try await run(task, turn: turn)) }
            return Score(outcomes: outcomes)
        }

        func run(_ task: AskTask, turn: GateTurn) async throws -> TaskOutcome {
            let offered = try toolbox.names(for: task)
            let rendered = offered.compactMap { toolbox.rendered[$0] }
            let parserTools = toolbox.parserTools(offered)
            var messages: [[String: any Sendable]] = [
                ["role": "system", "content": Self.systemPrompt], ["role": "user", "content": task.prompt],
            ]
            var outcome = TaskOutcome(
                id: task.id, passed: false, calls: 0, validCalls: 0, emptyAfterTool: false, leaked: false)
            var executed: [ToolCall] = []
            var sawToolResult = false
            var answer: String?
            for _ in 0..<Self.maxSteps {
                let reply = try await turn(messages, rendered, Self.maxTokens)
                guard reply.finish != .cancelled else { throw CancellationError() }
                let parsed = Self.parse(reply.text, format: format, tools: parserTools)
                outcome.calls += parsed.attempted
                if parsed.attempted == 0 {
                    answer = parsed.text
                    break
                }
                // As the service sends an earlier reply: the template writes the marks of its calls.
                var earlier: [String: any Sendable] = ["role": "assistant", "content": parsed.text]
                if !parsed.calls.isEmpty { earlier["tool_calls"] = try Self.templateValue(parsed.calls) }
                messages.append(earlier)
                for call in parsed.calls {
                    if let error = toolbox.validate(call, offered: offered) {
                        messages.append(["role": "tool", "content": "{\"error\": \"\(error)\"}"])
                    } else {
                        outcome.validCalls += 1
                        executed.append(call)
                        messages.append(["role": "tool", "content": ArgumentMatch.json(world.answer(call))])
                    }
                }
                if parsed.attempted > parsed.calls.count {
                    messages.append(["role": "tool", "content": "{\"error\": \"the tool call could not be parsed\"}"])
                }
                sawToolResult = true
            }
            if let answer {
                let trimmed = answer.trimmingCharacters(in: .whitespacesAndNewlines)
                outcome.emptyAfterTool = sawToolResult && trimmed.isEmpty
                outcome.leaked = Self.leaks(answer)
                outcome.passed = Self.succeeded(
                    task, executed: executed, attempted: outcome.calls, answer: trimmed, toolbox)
            }
            return outcome
        }

        /// The calls in `text` by the dialect's parser, the text outside them, and how many calls the text attempted
        /// (start tags), so a call the parser cannot read counts as invalid.
        static func parse(
            _ text: String, format: ToolCallFormat, tools: [[String: any Sendable]]
        ) -> (calls: [ToolCall], text: String, attempted: Int) {
            let processor = ToolCallProcessor(format: format, tools: tools)
            var visible = processor.processChunk(text) ?? ""
            visible += processor.processEOS(returnBufferedText: true) ?? ""
            let calls = processor.toolCalls
            let parser = format.createParser()
            let tagged = parser.startTag.map { text.components(separatedBy: $0).count - 1 } ?? 0
            return (calls, visible, max(tagged, calls.count))
        }

        /// Earlier calls as a chat template receives them.
        static func templateValue(_ calls: [ToolCall]) throws -> Value {
            let calls = calls.map { call -> JSONValue in
                .object([
                    "type": .string("function"),
                    "function": .object([
                        "name": .string(call.function.name), "arguments": .object(call.function.arguments),
                    ]),
                ])
            }
            return try OrderedJSON.parse(Data(ArgumentMatch.json(.array(calls)).utf8))
        }

        /// Reasoning, template or tool-call text in a final answer.
        static func leaks(_ answer: String) -> Bool {
            (QuickCheck.leakList + ["<function="]).contains { answer.contains($0) }
        }

        static func succeeded(
            _ task: AskTask, executed: [ToolCall], attempted: Int, answer: String, _ toolbox: GateToolbox
        ) -> Bool {
            guard !answer.isEmpty else { return false }
            if task.noCalls == true { return attempted == 0 }
            let forbidden = Set(task.forbid ?? [])
            guard !executed.contains(where: { forbidden.contains($0.function.name) }) else { return false }
            let sideEffects = executed.filter { toolbox.sideEffecting.contains($0.function.name) }
            guard Set(sideEffects).count == sideEffects.count else { return false }
            var remaining = executed[...]
            for expected in task.expect {
                guard
                    let index = remaining.firstIndex(where: { call in
                        call.function.name == expected.tool
                            && expected.arguments.allSatisfy { key, value in
                                call.function.arguments[key].map { ArgumentMatch.matches(expected: value, actual: $0) }
                                    ?? false
                            }
                    })
                else { return false }
                remaining = remaining[(index + 1)...]
            }
            return (task.answerIncludes ?? []).allSatisfy { answer.localizedCaseInsensitiveContains($0) }
        }
    }

    // MARK: Notes

    /// A synthetic meeting with planted action items, decoys and checkable facts (gap-local-llm-agent-summary-eval
    /// 2.2, re-authored for Halo).
    struct NotesFixture: Decodable, Sendable {
        struct Planted: Decodable, Sendable {
            var id: String
            var owner: String?
            var duePhrase: String?
            /// A predicted task matches when it contains any of these phrases, ignoring case.
            var match: [String]
        }

        var set: String
        var meeting: String
        var transcript: String
        var actionItems: [Planted]
        var decoys: [Planted]
        var facts: [Planted]
    }

    /// The notes probe: one generation, JSON validated after generation against the notes schema, then recall and
    /// strict precision of the planted action items, decoys leaked and facts found.
    enum NotesProbe {
        static let maxTokens = 1_536
        /// D15's 0.67: two thirds of the planted items (4 of 6).
        static let minimumRecall = 2.0 / 3.0
        static let minimumPrecision = 0.75

        static let systemPrompt =
            "You write meeting notes. Reply with one JSON object and nothing else: {\"summary\": string, "
            + "\"decisions\": [string], \"action_items\": [{\"task\": string, \"owner\": string or null, "
            + "\"due_phrase\": string or null}]}. List only commitments made in this meeting: leave out proposals the "
            + "group rejected, ideas that depend on something that has not happened, and work already done. Use null "
            + "when nobody took an item; never default the owner to the speaker. Copy due phrases as spoken."

        struct Score: Sendable, Equatable {
            var validJSON: Bool
            var predictions: Int
            var matched: Int
            var planted: Int
            var decoys: [String]
            var factsFound: Int

            var recall: Double { planted > 0 ? Double(matched) / Double(planted) : 0 }
            var precision: Double { predictions > 0 ? Double(matched) / Double(predictions) : 0 }
            var f1: Double { recall + precision > 0 ? 2 * recall * precision / (recall + precision) : 0 }

            var meetsBar: Bool {
                validJSON && recall >= NotesProbe.minimumRecall && precision >= NotesProbe.minimumPrecision
                    && decoys.isEmpty
            }

            static func invalid(planted: Int) -> Score {
                Score(validJSON: false, predictions: 0, matched: 0, planted: planted, decoys: [], factsFound: 0)
            }
        }

        static func messages(_ fixture: NotesFixture) -> [[String: any Sendable]] {
            [
                ["role": "system", "content": systemPrompt],
                ["role": "user", "content": "Meeting: \(fixture.meeting)\n\nTranscript:\n\(fixture.transcript)"],
            ]
        }

        static func run(_ fixture: NotesFixture, turn: GateTurn) async throws -> Score {
            let reply = try await turn(messages(fixture), nil, maxTokens)
            guard reply.finish != .cancelled else { throw CancellationError() }
            guard reply.finish == .stop else { return .invalid(planted: fixture.actionItems.count) }
            return score(reply.text, fixture: fixture)
        }

        /// Scores the model's text. Anything but one JSON object of the notes schema (a single Markdown code fence
        /// around it is tolerated) is a failure.
        static func score(_ text: String, fixture: NotesFixture) -> Score {
            guard let notes = decode(text) else { return .invalid(planted: fixture.actionItems.count) }
            var unmatched = fixture.actionItems
            var matched = 0
            var decoys: [String] = []
            for item in notes.items {
                if let index = unmatched.firstIndex(where: { contains(item, $0.match) }) {
                    unmatched.remove(at: index)
                    matched += 1
                } else if let decoy = fixture.decoys.first(where: { contains(item, $0.match) }) {
                    decoys.append(decoy.id)
                }
            }
            let prose = ([notes.summary] + notes.decisions).joined(separator: "\n")
            let facts = fixture.facts.filter { contains(prose, $0.match) }.count
            return Score(
                validJSON: true, predictions: notes.items.count, matched: matched, planted: fixture.actionItems.count,
                decoys: decoys, factsFound: facts)
        }

        private static func contains(_ text: String, _ phrases: [String]) -> Bool {
            phrases.contains { text.localizedCaseInsensitiveContains($0) }
        }

        /// The notes schema: exactly `summary`, `decisions` and `action_items`, each item exactly `task`, `owner` and
        /// `due_phrase`, owner and due phrase strings or null.
        static func decode(_ text: String) -> (summary: String, decisions: [String], items: [String])? {
            var body = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if body.hasPrefix("```"), body.hasSuffix("```"), body.count > 6 {
                body = String(body.dropFirst(3).dropLast(3))
                if body.hasPrefix("json") { body = String(body.dropFirst(4)) }
            }
            guard let object = try? JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: Any],
                Set(object.keys) == ["summary", "decisions", "action_items"],
                let summary = object["summary"] as? String, let decisions = object["decisions"] as? [String],
                let items = object["action_items"] as? [[String: Any]]
            else { return nil }
            var tasks: [String] = []
            for item in items {
                guard Set(item.keys) == ["task", "owner", "due_phrase"], let task = item["task"] as? String,
                    item["owner"] is String || item["owner"] is NSNull,
                    item["due_phrase"] is String || item["due_phrase"] is NSNull
                else { return nil }
                tasks.append(task)
            }
            return (summary, decisions, tasks)
        }
    }

    // MARK: Ordered JSON

    /// Parses JSON into `Jinja.Value` keeping each object's key order, so tool schemas render as written (swift-jinja's
    /// own decoding sorts keys, gap-hf 2.3).
    enum OrderedJSON {
        struct Malformed: Error {}

        static func parse(_ data: Data) throws -> Value {
            var parser = Parser(bytes: Array(data))
            let value = try parser.value()
            parser.skipWhitespace()
            guard parser.index == parser.bytes.count else { throw Malformed() }
            return value
        }

        private struct Parser {
            let bytes: [UInt8]
            var index = 0

            init(bytes: [UInt8]) {
                self.bytes = bytes
            }

            mutating func skipWhitespace() {
                while index < bytes.count, [0x20, 0x0A, 0x0D, 0x09].contains(bytes[index]) { index += 1 }
            }

            mutating func value() throws -> Value {
                skipWhitespace()
                guard index < bytes.count else { throw Malformed() }
                switch bytes[index] {
                case UInt8(ascii: "{"): return try object()
                case UInt8(ascii: "["): return try array()
                case UInt8(ascii: "\""): return .string(try string())
                default: return try scalar()
                }
            }

            mutating func object() throws -> Value {
                index += 1
                // An empty ordered object to fill in place; its storage type comes from swift-jinja.
                guard case .object(var storage) = Value.object([String: Value]()) else { throw Malformed() }
                skipWhitespace()
                if index < bytes.count, bytes[index] == UInt8(ascii: "}") {
                    index += 1
                    return .object(storage)
                }
                while true {
                    skipWhitespace()
                    let key = try string()
                    skipWhitespace()
                    try expect(":")
                    storage[.string(key)] = try value()
                    skipWhitespace()
                    if try separator("}") { return .object(storage) }
                }
            }

            mutating func array() throws -> Value {
                index += 1
                var items: [Value] = []
                skipWhitespace()
                if index < bytes.count, bytes[index] == UInt8(ascii: "]") {
                    index += 1
                    return .array(items)
                }
                while true {
                    items.append(try value())
                    skipWhitespace()
                    if try separator("]") { return .array(items) }
                }
            }

            /// Consumes `,` (false) or `close` (true).
            mutating func separator(_ close: Unicode.Scalar) throws -> Bool {
                guard index < bytes.count else { throw Malformed() }
                defer { index += 1 }
                if bytes[index] == UInt8(ascii: ",") { return false }
                if bytes[index] == UInt8(ascii: close) { return true }
                throw Malformed()
            }

            mutating func expect(_ scalar: Unicode.Scalar) throws {
                guard index < bytes.count, bytes[index] == UInt8(ascii: scalar) else { throw Malformed() }
                index += 1
            }

            /// A JSON string token, unescaped by Foundation.
            mutating func string() throws -> String {
                let start = index
                try expect("\"")
                while index < bytes.count, bytes[index] != UInt8(ascii: "\"") {
                    index += bytes[index] == UInt8(ascii: "\\") ? 2 : 1
                }
                try expect("\"")
                return try JSONDecoder().decode(String.self, from: Data(bytes[start..<index]))
            }

            mutating func scalar() throws -> Value {
                let start = index
                while index < bytes.count, !",]} \n\r\t".utf8.contains(bytes[index]) { index += 1 }
                let token = String(decoding: bytes[start..<index], as: UTF8.self)
                switch token {
                case "true": return .boolean(true)
                case "false": return .boolean(false)
                case "null": return .null
                default:
                    if let int = Int(token) { return .int(int) }
                    if let double = Double(token) { return .double(double) }
                    throw Malformed()
                }
            }
        }
    }
#endif
