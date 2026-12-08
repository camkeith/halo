import Foundation
import Jinja
import MLXLMCommon
import Testing

@testable import HaloLLMEngine

/// The tokenizer bridge over a bundled byte-level fixture (add-llm-service D2, task 5.4). The fixture folder is
/// local, so the bridge builds offline; nothing here calls the Hub.
@Suite struct TokenizerBridgeTests {
    static var fixture: URL {
        Bundle.module.resourceURL!.appending(path: "Fixtures/tiny-tokenizer")
    }

    static func bridge() async throws -> TokenizerBridge {
        try await TokenizerBridge.load(from: fixture)
    }

    @Test func roundTripsText() async throws {
        let tokenizer = try await Self.bridge()
        let text = "Move the design review to Tuesday, café at 3 pm."
        let tokens = tokenizer.encode(text: text, addSpecialTokens: false)
        #expect(!tokens.isEmpty)
        #expect(tokenizer.decode(tokenIds: tokens, skipSpecialTokens: false) == text)
        #expect(tokenizer.eosToken == "<|im_end|>")
        #expect(tokenizer.eosTokenId == 258)
    }

    @Test func rendersTheThinkingOffBranch() async throws {
        let tokenizer = try await Self.bridge()
        let tokens = try tokenizer.applyChatTemplate(messages: [["role": "user", "content": "Hello"]])
        let rendered = tokenizer.decode(tokenIds: tokens, skipSpecialTokens: false)
        #expect(rendered.hasPrefix("<|im_start|>user\nHello<|im_end|>\n<|im_start|>assistant\n"))
        #expect(rendered.hasSuffix("<think>\n\n</think>\n\n"))
    }

    @Test func toolSchemaKeysKeepTheirDeclaredOrder() async throws {
        let tokenizer = try await Self.bridge()
        // `Value`'s dictionary literal keeps the written order.
        let tool: Value = [
            "type": .string("function"),
            "function": [
                "name": .string("search_notes"),
                "description": .string("Search the local library."),
                "parameters": [
                    "type": .string("object"),
                    "properties": [
                        "query": ["type": .string("string")],
                        "limit": ["type": .string("integer")],
                    ],
                    "required": .array([.string("query")]),
                ],
            ],
        ]
        let tokens = try tokenizer.applyChatTemplate(
            messages: [["role": "user", "content": "Find the launch notes"]], tools: [tool])
        let rendered = tokenizer.decode(tokenIds: tokens, skipSpecialTokens: false)
        let order = [
            #""type""#, #""function""#, #""name""#, #""description""#, #""parameters""#, #""query""#, #""limit""#,
        ]
        let positions = order.map { rendered.range(of: $0)?.lowerBound }
        #expect(positions.allSatisfy { $0 != nil })
        let found = positions.compactMap(\.self)
        #expect(found == found.sorted())
        #expect(rendered.hasSuffix("<think>\n\n</think>\n\n"))
    }

    @Test func loaderBuildsTheBridge() async throws {
        let tokenizer = try await TokenizerBridgeLoader().load(from: Self.fixture)
        #expect(tokenizer.decode(tokenIds: tokenizer.encode(text: "ok", addSpecialTokens: false)) == "ok")
    }
}
