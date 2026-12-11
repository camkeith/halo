import Foundation
import MLXLMCommon
import Testing

@testable import HaloLLMEngine

struct LegacyToolFormatTests {
    @Test func matchesPinnedConfigRules() {
        let cases: [(String, String, ToolCallFormat?)] = [
            ("llama", #"{"vocab_size":127999}"#, nil),
            ("LLAMA", #"{"vocab_size":128000}"#, .llama3),
            ("llama", #"{"rope_scaling":{"rope_type":"llama3"}}"#, .llama3),
            ("llama", #"{"rope_scaling":{"rope_type":"linear"}}"#, nil),
            ("llama", "invalid", nil),
            ("LFM2_MOE", "{}", .lfm2), ("glm4_moe", "{}", .glm4),
            ("gemma4_text", "{}", .gemma4), ("gemma", "{}", .gemma), ("gemma3", "{}", nil),
            ("nemotron_h", "{}", .xmlFunction), ("qwen3_5_moe", "{}", .xmlFunction),
            ("qwen3_next", "{}", .xmlFunction), ("qwen3", "{}", nil),
            ("mistral3_text", "{}", .mistral), ("unknown", "{}", nil),
        ]
        for (type, config, expected) in cases {
            #expect(haloToolCallFormat(for: type, configData: Data(config.utf8)) == expected, "model type: \(type)")
        }
    }
}
