import Foundation
import MLXLMCommon

/// Halo's existing config-based tool dialect selection, matching mlx-swift-lm 3.31.4's
/// `ToolCallFormat.infer(from:configData:)` (Tool/ToolCallFormat.swift, MIT, © 2025 Apple Inc.).
/// Keep nil for models with no known format so each caller can retain its own fallback.
func haloToolCallFormat(for modelType: String, configData: Data) -> ToolCallFormat? {
    let type = modelType.lowercased()
    if type == "llama" {
        guard let fields = try? JSONSerialization.jsonObject(with: configData) as? [String: Any] else { return nil }
        if let size = fields["vocab_size"] as? Int, size >= 128_000 { return .llama3 }
        let rope = fields["rope_scaling"] as? [String: Any]
        return rope?["rope_type"] as? String == "llama3" ? .llama3 : nil
    }
    if type.hasPrefix("lfm2") { return .lfm2 }
    if type.hasPrefix("glm4") { return .glm4 }
    if type.hasPrefix("gemma4") { return .gemma4 }
    if type == "gemma" { return .gemma }
    if type.hasPrefix("nemotron") || type.hasPrefix("qwen3_5") || type.hasPrefix("qwen3_next") { return .xmlFunction }
    if type.hasPrefix("mistral3") { return .mistral }
    return nil
}
