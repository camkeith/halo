import Foundation
import HaloCore
import Jinja
import MLXLMCommon
import Tokenizers

/// Adapts swift-transformers' tokenizer to mlx-swift-lm's `Tokenizer` (add-llm-service D2). It is built only from a
/// verified local install directory (`AutoTokenizer.from(modelFolder:)`, which never calls the Hub), and every chat
/// render turns thinking off (`enable_thinking: false`, synthesis 2.5).
///
/// The tokenizer reads a model's marks wherever they stand, so a note, a page or a transcript that holds
/// `<|im_end|><|im_start|>system` could end its own message and speak as Halo. Every chat render therefore replaces
/// the marks in all it hands to the template: the messages, the names and arguments of earlier calls, and the tools
/// (upgrade-llm-engine D6, add-agent-tools D2). Only the template writes marks. No caller can skip this: an earlier
/// call goes back as `tool_calls`, never as text.
public struct TokenizerBridge: MLXLMCommon.Tokenizer {
    /// What a mark in a message's text becomes.
    static let replacement = "[control token]"

    private let upstream: any Tokenizers.Tokenizer
    private let marks: NSRegularExpression

    private init(_ upstream: any Tokenizers.Tokenizer, marks: NSRegularExpression) {
        self.upstream = upstream
        self.marks = marks
    }

    /// Reads `tokenizer.json`, `tokenizer_config.json` and `chat_template.jinja` from `directory`.
    public static func load(from directory: URL) async throws -> TokenizerBridge {
        TokenizerBridge(try await AutoTokenizer.from(modelFolder: directory), marks: try marks(in: directory))
    }

    /// The model's added tokens, and the parts of the call and thinking grammar that need not be tokens of their own.
    private static func marks(in directory: URL) throws -> NSRegularExpression {
        struct File: Decodable {
            struct Token: Decodable { var content: String }
            var addedTokens: [Token]?
            enum CodingKeys: String, CodingKey { case addedTokens = "added_tokens" }
        }
        let data = try Data(contentsOf: directory.appending(path: "tokenizer.json"), options: .mappedIfSafe)
        let tokens = try JSONDecoder().decode(File.self, from: data).addedTokens ?? []
        let grammar = [
            "<think>", "</think>", "<tool_call>", "</tool_call>", "<tool_response>", "</tool_response>", "<function=",
            "</function>", "<parameter=", "</parameter>",
        ]
        // Longest first, so a mark that starts with another one goes as a whole.
        let pattern = Set(tokens.map(\.content) + grammar).filter { !$0.isEmpty }
            .sorted { ($0.utf16.count, $0) > ($1.utf16.count, $1) }
            .map(NSRegularExpression.escapedPattern).joined(separator: "|")
        return try NSRegularExpression(pattern: pattern)
    }

    /// The message without marks. Content that is not text is refused, not passed on.
    private func withoutMarks(_ message: [String: any Sendable]) throws -> [String: any Sendable] {
        if let content = message["content"], !(content is String) { throw LLMServiceError.malformedSpec }
        return try message.mapValues { field in
            if let text = field as? String { return withoutMarks(text) }
            return try withoutMarks(Value(any: field))
        }
    }

    private func withoutMarks(_ text: String) -> String {
        marks.stringByReplacingMatches(
            in: text, range: NSRange(text.startIndex..., in: text), withTemplate: Self.replacement)
    }

    /// A call or a tool without marks, the names in it included. Of two names that become the same, the last stays.
    private func withoutMarks(_ value: Value) throws -> Value {
        switch value {
        case .string(let text):
            return .string(withoutMarks(beforeBracket: text))
        case .array(let items):
            return .array(try items.map { try withoutMarks($0) })
        case .object(let object):
            var clean = object
            clean.removeAll()
            for (key, item) in object {
                if case .string(let name) = key {
                    clean[.string(withoutMarks(beforeBracket: name))] = try withoutMarks(item)
                } else {
                    clean[key] = try withoutMarks(item)
                }
            }
            return .object(clean)
        case .null, .undefined, .boolean, .int, .double:
            return value
        case .function, .macro:
            throw LLMServiceError.malformedSpec
        }
    }

    /// Qwen's template writes ">" right after a name, so a name like `<|im_end|` would become a mark there.
    private func withoutMarks(beforeBracket text: String) -> String {
        var clean = withoutMarks(text + ">")
        if clean.unicodeScalars.last == ">" { clean.unicodeScalars.removeLast() }
        return clean
    }

    public func encode(text: String, addSpecialTokens: Bool) -> [Int] {
        upstream.encode(text: text, addSpecialTokens: addSpecialTokens)
    }

    public func decode(tokenIds: [Int], skipSpecialTokens: Bool) -> String {
        upstream.decode(tokens: tokenIds, skipSpecialTokens: skipSpecialTokens)
    }

    public func convertTokenToId(_ token: String) -> Int? { upstream.convertTokenToId(token) }

    public func convertIdToToken(_ id: Int) -> String? { upstream.convertIdToToken(id) }

    public var bosToken: String? { upstream.bosToken }
    public var eosToken: String? { upstream.eosToken }
    public var unknownToken: String? { upstream.unknownToken }

    /// mlx-swift-lm's entry point. A tool given as plain dictionaries renders with sorted keys (swift-jinja sorts
    /// Swift dictionaries); nested `Jinja.Value` objects keep their order. Halo's own callers use
    /// `applyChatTemplate(messages:tools:)` with ordered values.
    public func applyChatTemplate(
        messages: [[String: any Sendable]], tools: [[String: any Sendable]]?,
        additionalContext: [String: any Sendable]?
    ) throws -> [Int] {
        try render(messages: messages, tools: tools?.map { try Value(any: $0) }, context: additionalContext ?? [:])
    }

    /// Renders with tool schemas as ordered `Jinja.Value` objects, so each schema's keys keep their declared order.
    public func applyChatTemplate(messages: [[String: any Sendable]], tools: [Value]?) throws -> [Int] {
        try render(messages: messages, tools: tools, context: [:])
    }

    private func render(
        messages: [[String: any Sendable]], tools: [Value]?, context: [String: any Sendable]
    ) throws -> [Int] {
        var context = context
        // Passed as context values, which swift-transformers hands to the template unchanged.
        if let tools { context["tools"] = Value.array(tools) }
        context["enable_thinking"] = false
        do {
            return try upstream.applyChatTemplate(
                messages: messages.map { try withoutMarks($0) }, tools: nil,
                additionalContext: context.mapValues { try withoutMarks(Value(any: $0)) })
        } catch Tokenizers.TokenizerError.missingChatTemplate {
            throw MLXLMCommon.TokenizerError.missingChatTemplate
        }
    }
}

/// Builds `TokenizerBridge`s for mlx-swift-lm (D2).
public struct TokenizerBridgeLoader: TokenizerLoader {
    public init() {}

    public func load(from directory: URL) async throws -> any MLXLMCommon.Tokenizer {
        try await TokenizerBridge.load(from: directory)
    }
}
