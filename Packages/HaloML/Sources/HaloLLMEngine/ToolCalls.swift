import Foundation
import HaloCore
import Jinja
import MLXLMCommon
import Synchronization

extension ToolCallFormat {
    /// The dialect a model's chat template teaches it. Halo reads what the template prompts, so the gate's scores do
    /// not rise with a parser that accepts more than one dialect.
    static func prompted(in directory: URL) -> ToolCallFormat? {
        (try? String(contentsOf: directory.appending(path: "chat_template.jinja"), encoding: .utf8))
            .flatMap(inferred(fromChatTemplate:))
    }
}

/// Splits a reply into the text for the owner and the calls (add-agent-tools D2). The service and the gate read
/// replies with it. Nothing it holds may be logged.
struct ToolCallReader {
    private let processor: ToolCallProcessor
    /// The raw text since the last call, which holds the whole next one when it closes.
    private var pending = ""
    private(set) var calls: [ToolCall] = []
    /// Calls that were cut off, that do not parse, that repeat a parameter, or that name a tool not in `tools`.
    private(set) var malformed = 0

    init(format: ToolCallFormat, tools: [LLMTool]) {
        processor = ToolCallProcessor(format: format, tools: tools.map(\.parserSchema))
    }

    /// Adds the next piece of the reply; returns the text outside calls that is certain so far.
    mutating func read(_ piece: String) -> String {
        var visible = ""
        var rest = Substring(piece)
        while !rest.isEmpty {
            // A call closes with ">", so a step ends at most one call and `pending` holds no part of the next.
            let end = rest.firstIndex(of: ">").map(rest.index(after:)) ?? rest.endIndex
            let step = String(rest[..<end])
            rest = rest[end...]
            pending += step
            visible += take(processor.processChunkOutputs(step))
        }
        return visible
    }

    /// Ends the reply; returns the text it held back.
    mutating func finish() -> String {
        take(processor.processEOSOutputs())
    }

    private mutating func take(_ outputs: [ToolCallProcessor.Output]) -> String {
        var visible = ""
        for output in outputs {
            switch output {
            case .response(let text):
                visible += text
            case .toolCall(let call):
                if Self.repeatsParameter(pending) { malformed += 1 } else { calls.append(call) }
                pending = ""
            case .rejectedToolCall:
                malformed += 1
                pending = ""
            }
        }
        return visible
    }

    /// mlx-swift-lm keeps the last of two values for one parameter. Halo cannot know which one was meant. Only Qwen's
    /// dialect is checked: no model in the registry teaches another.
    private static func repeatsParameter(_ call: String) -> Bool {
        let names = call.matches(of: /[\n>]\s*<parameter=([^>\s]+)>/).map(\.output.1)
        return Set(names).count < names.count
    }
}

/// Passes on only the text outside calls while a reply streams.
final class ToolCallFilter: Sendable {
    private let reader: Mutex<ToolCallReader>
    private let send: @Sendable (LLMStreamEvent.Kind) -> Void

    init(
        format: ToolCallFormat, tools: [LLMTool], send: @escaping @Sendable (LLMStreamEvent.Kind) -> Void
    ) {
        reader = Mutex(ToolCallReader(format: format, tools: tools))
        self.send = send
    }

    /// Text still held back when the reply ends is not sent: the client adds what is missing from the final reply.
    func pass(_ kind: LLMStreamEvent.Kind) {
        guard case .text(let piece) = kind else { return send(kind) }
        let text = reader.withLock { $0.read(piece) }
        if !text.isEmpty { send(.text(text)) }
    }
}

extension LLMTool {
    /// The tool as a chat template receives it, with the schema's keys in their written order.
    func templateValue() throws(LLMServiceError) -> Value {
        func json(_ text: String) -> String { JSONValue.string(text).sortedJSON }
        let tool =
            #"{"type":"function","function":{"name":\#(json(name)),"description":\#(json(description)),"#
            + #""parameters":\#(parameters)}}"#
        do { return try OrderedJSON.parse(Data(tool.utf8)) } catch { throw .malformedSpec }
    }

    /// The tool as mlx-swift-lm's parsers read it: the name they accept, and each parameter's type.
    fileprivate var parserSchema: [String: any Sendable] {
        struct Schema: Decodable {
            struct Property: Decodable { var type: String }
            var properties: [String: Property]
        }
        let schema = try? JSONDecoder().decode(Schema.self, from: Data(parameters.utf8))
        let properties: [String: any Sendable] = (schema?.properties ?? [:]).mapValues { ["type": $0.type] }
        let function: [String: any Sendable] = ["name": name, "parameters": ["properties": properties]]
        return ["type": "function", "function": function]
    }
}

extension [LLMToolCall] {
    /// The calls of an earlier reply as a chat template receives them. The template writes their marks.
    func templateValue() throws(LLMServiceError) -> Value {
        let calls = map {
            #"{"type":"function","function":{"name":\#(JSONValue.string($0.name).sortedJSON),"#
                + #""arguments":\#($0.arguments)}}"#
        }
        do { return try OrderedJSON.parse(Data("[\(calls.joined(separator: ","))]".utf8)) } catch {
            throw .malformedSpec
        }
    }
}

extension LLMToolCall {
    init(_ call: ToolCall) {
        self.init(name: call.function.name, arguments: JSONValue.object(call.function.arguments).sortedJSON)
    }
}

extension JSONValue {
    /// With sorted keys, so equal values have equal text.
    var sortedJSON: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return (try? encoder.encode(self)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }
}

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
