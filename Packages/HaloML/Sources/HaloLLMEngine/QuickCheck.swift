import Foundation
import HaloCore
import Jinja

/// The tokenizer calls the quick check and generation need. `TokenizerBridge` is the production one.
public protocol ChatTemplateTokenizer: Sendable {
    /// Renders the chat template with thinking off and the generation prompt, as token ids.
    func render(_ messages: [[String: any Sendable]], tools: [Value]?) throws -> [Int]
    func decode(tokenIds: [Int], skipSpecialTokens: Bool) -> String
    func encode(text: String, addSpecialTokens: Bool) -> [Int]
}

extension TokenizerBridge: ChatTemplateTokenizer {
    public func render(_ messages: [[String: any Sendable]], tools: [Value]?) throws -> [Int] {
        try applyChatTemplate(messages: messages, tools: tools)
    }
}

/// Halo's quick check after a download (add-llm-service D13; gap-hf-model-swap-qualification 4.1 and 4.2). Stage B
/// renders the template (basic, tools, a tool round trip and multi-turn, thinking off), checks that tool names
/// reach the prompt and that the turn-end token stops generation. Stage B0 is the load within admission (the
/// manager's). Stage C asks for exactly "OK": it must stop on a stop token within 16 tokens and contain no
/// reasoning or template text. Each failure is a short reason the row shows after "Didn't pass Halo's quick
/// check:".
public enum QuickCheck {
    public static let prompt = "Reply with exactly the word OK"
    public static let maxTokens = 16
    static let toolName = "halo_quick_check_lookup"
    static let replyMarker = "Halo quick check reply"

    /// Special-token and reasoning text that must never appear in an answer (gap-hf 4.2's leak list).
    public static let leakList = [
        "<think>", "</think>", "<|channel", "[THINK]", "[/THINK]", "<|im_start|>", "<|im_end|>", "<tool_call>",
        "</tool_call>", "<tool_response>", "</tool_response>", "<|endoftext|>", "<|end|>", "<|eot_id|>",
        "<|start_header_id|>", "<|end_header_id|>", "<start_of_turn>", "<end_of_turn>", "<|assistant|>", "<|user|>",
        "<|system|>", "<|message|>", "<|start|>", "<|return|>", "<|tool_call", "[TOOL_CALLS]", "<|python_tag|>",
        "<reasoning>", "</reasoning>", "<|reserved_special_token",
    ]

    public enum Reason {
        public static let templateFails = "its chat template doesn't render a conversation Halo uses"
        public static let toolsDropped = "its chat template drops tools"
        public static let turnEndMissing = "its turn end doesn't stop generation"
        public static let noStop = "it didn't stop within 16 tokens"
        public static let leaked = "its answer contains reasoning or template text"
        public static let notOK = "it didn't answer OK"
    }

    static var tool: Value {
        [
            "type": .string("function"),
            "function": [
                "name": .string(toolName),
                "description": .string("Looks up a word."),
                "parameters": [
                    "type": .string("object"),
                    "properties": ["word": ["type": .string("string")]],
                    "required": .array([.string("word")]),
                ],
            ],
        ]
    }

    /// Stage B. Nil when every check passes, else the reason.
    public static func stageB(tokenizer: any ChatTemplateTokenizer, stopTokens: Set<Int>) -> String? {
        let user: [String: any Sendable] = ["role": "user", "content": "Look up the word halo."]
        let call: [String: any Sendable] = [
            "role": "assistant", "content": "",
            "tool_calls": [
                [
                    "type": .string("function"),
                    "function": ["name": .string(toolName), "arguments": ["word": .string("halo")]],
                ]
            ] as Value,
        ]
        let result: [String: any Sendable] = ["role": "tool", "content": "A ring of light."]
        let reply: [String: any Sendable] = ["role": "assistant", "content": replyMarker]
        let next: [String: any Sendable] = ["role": "user", "content": "Thanks."]
        do {
            _ = try tokenizer.render([user], tools: nil)
            let withTools = try tokenizer.render([user], tools: [tool])
            _ = try tokenizer.render([user, call, result], tools: [tool])
            let multiTurn = try tokenizer.render([user, reply, next], tools: nil)
            guard tokenizer.decode(tokenIds: withTools, skipSpecialTokens: false).contains(toolName) else {
                return Reason.toolsDropped
            }
            guard let turnEnd = tokenAfter(replyMarker, in: multiTurn, tokenizer: tokenizer),
                stopTokens.contains(turnEnd)
            else { return Reason.turnEndMissing }
        } catch {
            return Reason.templateFails
        }
        return nil
    }

    /// The token that follows the first appearance of `marker` in `tokens`.
    static func tokenAfter(_ marker: String, in tokens: [Int], tokenizer: any ChatTemplateTokenizer) -> Int? {
        var text = ""
        for (index, token) in tokens.enumerated() {
            text += tokenizer.decode(tokenIds: [token], skipSpecialTokens: false)
            if text.contains(marker) { return index + 1 < tokens.count ? tokens[index + 1] : nil }
        }
        return nil
    }

    /// Stage C over one generation of `prompt`. Nil when it passes, else the reason.
    public static func stageC(text: String, finish: LLMFinish, generatedTokens: Int) -> String? {
        guard finish == .stop, generatedTokens <= maxTokens else { return Reason.noStop }
        guard !leakList.contains(where: { text.contains($0) }) else { return Reason.leaked }
        guard text.trimmingCharacters(in: .whitespacesAndNewlines) == "OK" else { return Reason.notOK }
        return nil
    }
}
