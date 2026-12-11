import Foundation
import HaloCore
import Testing

@testable import HaloLLMEngine

/// The quick check's stage B on the fixture template and stage C on fake answers (add-llm-service D13, task 6.7).
@Suite struct QuickCheckTests {
    static let fixture = Bundle.module.resourceURL!.appending(path: "Fixtures/tiny-tokenizer")

    @Test func theFixtureTemplatePassesStageB() async throws {
        let tokenizer = try await FixtureTokenizer.load()
        #expect(QuickCheck.stageB(tokenizer: tokenizer, stopTokens: [FixtureTokenizer.imEnd]) == nil)
    }

    @Test func aStopSetWithoutTheTurnEndFailsStageB() async throws {
        let tokenizer = try await FixtureTokenizer.load()
        #expect(QuickCheck.stageB(tokenizer: tokenizer, stopTokens: [256]) == QuickCheck.Reason.turnEndMissing)
    }

    @Test func aTemplateWithoutTheTurnEndTokenFailsStageB() async throws {
        let tokenizer = try await TokenizerBridge.load(
            from: try Self.folder(
                template:
                    #"{%- if tools %}{%- for tool in tools %}{{- tool | tojson + '\n' }}{%- endfor %}{%- endif %}{%- for message in messages %}{{- message.role + ': ' + message.content + '\n\n' }}{%- endfor %}{%- if add_generation_prompt %}{{- 'assistant: ' }}{%- endif %}"#
            ))
        #expect(
            QuickCheck.stageB(tokenizer: tokenizer, stopTokens: [FixtureTokenizer.imEnd])
                == QuickCheck.Reason.turnEndMissing)
    }

    @Test func aTemplateThatDropsToolsFailsStageB() async throws {
        let tokenizer = try await TokenizerBridge.load(
            from: try Self.folder(
                template:
                    #"{%- for message in messages %}{{- '<|im_start|>' + message.role + '\n' + message.content + '<|im_end|>\n' }}{%- endfor %}{%- if add_generation_prompt %}{{- '<|im_start|>assistant\n' }}{%- endif %}"#
            ))
        #expect(
            QuickCheck.stageB(tokenizer: tokenizer, stopTokens: [FixtureTokenizer.imEnd])
                == QuickCheck.Reason.toolsDropped)
    }

    @Test func stageCPassesOK() {
        #expect(QuickCheck.stageC(text: "OK", finish: .stop, generatedTokens: 2) == nil)
        #expect(QuickCheck.stageC(text: "OK\n", finish: .stop, generatedTokens: 3) == nil)
    }

    @Test func stageCFailsLeakedReasoning() {
        #expect(QuickCheck.stageC(text: "<think>OK", finish: .stop, generatedTokens: 3) == QuickCheck.Reason.leaked)
    }

    @Test func stageCFailsPastSixteenTokens() {
        #expect(
            QuickCheck.stageC(text: String(repeating: "x", count: 17), finish: .length, generatedTokens: 17)
                == QuickCheck.Reason.noStop)
        #expect(QuickCheck.stageC(text: "OK", finish: .stop, generatedTokens: 17) == QuickCheck.Reason.noStop)
    }

    @Test func stageCFailsAnotherAnswer() {
        #expect(QuickCheck.stageC(text: "Okay.", finish: .stop, generatedTokens: 3) == QuickCheck.Reason.notOK)
    }

    @Test func theLeakListHasThirtyEntries() {
        #expect(QuickCheck.leakList.count == 30)
        #expect(QuickCheck.leakList.contains("<think>"))
        #expect(QuickCheck.leakList.contains("<|im_start|>"))
        #expect(QuickCheck.leakList.contains("<tool_call>"))
    }

    /// A tokenizer folder with the fixture's vocabulary and `template`.
    static func folder(template: String) throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: "QuickCheckTests-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.copyItem(
            at: fixture.appending(path: "tokenizer.json"), to: folder.appending(path: "tokenizer.json"))
        var config =
            try JSONSerialization.jsonObject(with: Data(contentsOf: fixture.appending(path: "tokenizer_config.json")))
            as! [String: Any]
        config["chat_template"] = template
        try JSONSerialization.data(withJSONObject: config).write(to: folder.appending(path: "tokenizer_config.json"))
        return folder
    }
}
