import Foundation
import Jinja
import MLXLMCommon
import Tokenizers

/// Adapts swift-transformers' tokenizer to mlx-swift-lm's `Tokenizer` (add-llm-service D2). It is built only from a
/// verified local install directory (`AutoTokenizer.from(modelFolder:)`, which never calls the Hub), and every chat
/// render turns thinking off (`enable_thinking: false`, synthesis 2.5).
public struct TokenizerBridge: MLXLMCommon.Tokenizer {
    private let upstream: any Tokenizers.Tokenizer

    public init(_ upstream: any Tokenizers.Tokenizer) {
        self.upstream = upstream
    }

    /// Reads `tokenizer.json`, `tokenizer_config.json` and `chat_template.jinja` from `directory`.
    public static func load(from directory: URL) async throws -> TokenizerBridge {
        TokenizerBridge(try await AutoTokenizer.from(modelFolder: directory))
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
                messages: messages.map(Self.joiningCalls), tools: nil, additionalContext: context)
        } catch Tokenizers.TokenizerError.missingChatTemplate {
            throw MLXLMCommon.TokenizerError.missingChatTemplate
        }
    }
}

extension TokenizerBridge {
    /// Puts the calls of an earlier reply (`LLMMessage.calls`) back after its text, as the model wrote them.
    private static func joiningCalls(_ message: [String: any Sendable]) -> [String: any Sendable] {
        guard let calls = message["calls"] as? String else { return message }
        var message = message
        message["calls"] = nil
        message["content"] = (message["content"] as? String ?? "") + calls
        return message
    }
}

/// Builds `TokenizerBridge`s for mlx-swift-lm (D2).
public struct TokenizerBridgeLoader: TokenizerLoader {
    public init() {}

    public func load(from directory: URL) async throws -> any MLXLMCommon.Tokenizer {
        try await TokenizerBridge.load(from: directory)
    }
}
