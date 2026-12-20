import Foundation
import HaloCore
import Jinja
import MLXLMCommon
import Synchronization

extension ToolCallFormat {
    /// Qwen's dialect when the model's chat template teaches it, else nil: `ToolCallReader` reads no other, and every
    /// language model in the registry teaches this one.
    static func prompted(in directory: URL) -> ToolCallFormat? {
        let template = try? String(contentsOf: directory.appending(path: "chat_template.jinja"), encoding: .utf8)
        return template.flatMap(inferred(fromChatTemplate:)) == .xmlFunction ? .xmlFunction : nil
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
    /// The tool as a chat template receives it, with the schema's keys in their written order. A schema that is not
    /// one JSON object is refused; otherwise `{},"name":"x"` would rename the tool.
    func templateValue() throws(LLMServiceError) -> Value {
        func json(_ text: String) -> String { JSONValue.string(text).sortedJSON }
        let tool =
            #"{"type":"function","function":{"name":\#(json(name)),"description":\#(json(description)),"#
            + #""parameters":\#(parameters)}}"#
        do {
            try OrderedJSON.requireObject(parameters)
            return try OrderedJSON.parse(Data(tool.utf8), wrapping: 2)
        } catch { throw .malformedSpec }
    }

    /// The tool as mlx-swift-lm's parsers read it: the name they accept, and each parameter's type.
    var parserSchema: [String: any Sendable] {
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
        do {
            for call in self { try OrderedJSON.requireObject(call.arguments) }
            return try OrderedJSON.parse(Data("[\(calls.joined(separator: ","))]".utf8), wrapping: 3)
        } catch { throw .malformedSpec }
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
/// own decoding sorts keys, gap-hf 2.3). Strict, because connected tools bring schemas from outside: a repeated key,
/// a number JSON does not have and deep nesting are refused.
enum OrderedJSON {
    struct Malformed: Error {}

    /// Deeper than any real schema, and far from where the parser or the template would run out of stack.
    static let maximumDepth = 64

    static func requireObject(_ text: String) throws {
        guard case .object = try parse(Data(text.utf8)) else { throw Malformed() }
    }

    /// `levels` are those that Halo wrote around the text from outside. They do not count.
    static func parse(_ data: Data, wrapping levels: Int = 0) throws -> Value {
        var parser = Parser(bytes: Array(data), depth: -levels)
        let value = try parser.value()
        parser.skipWhitespace()
        guard parser.index == parser.bytes.count else { throw Malformed() }
        return value
    }

    private struct Parser {
        let bytes: [UInt8]
        var index = 0
        var depth: Int

        init(bytes: [UInt8], depth: Int) {
            self.bytes = bytes
            self.depth = depth
        }

        mutating func skipWhitespace() {
            while index < bytes.count, [0x20, 0x0A, 0x0D, 0x09].contains(bytes[index]) { index += 1 }
        }

        mutating func value() throws -> Value {
            skipWhitespace()
            guard index < bytes.count else { throw Malformed() }
            switch bytes[index] {
            case UInt8(ascii: "{"): return try nested { try $0.object() }
            case UInt8(ascii: "["): return try nested { try $0.array() }
            case UInt8(ascii: "\""): return .string(try string())
            default: return try scalar()
            }
        }

        mutating func nested(_ read: (inout Parser) throws -> Value) throws -> Value {
            guard depth < OrderedJSON.maximumDepth else { throw Malformed() }
            depth += 1
            defer { depth -= 1 }
            return try read(&self)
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
                guard storage[.string(key)] == nil else { throw Malformed() }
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
                guard token.wholeMatch(of: /-?(0|[1-9][0-9]*)(\.[0-9]+)?([eE][+-]?[0-9]+)?/) != nil else {
                    throw Malformed()
                }
                if let int = Int(token) { return .int(int) }
                guard let double = Double(token), double.isFinite else { throw Malformed() }
                return .double(double)
            }
        }
    }
}
