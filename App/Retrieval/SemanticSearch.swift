import Foundation
import HaloCore

/// Search by meaning with the optional Qwen3-Embedding model (add-context-retrieval D8).
nonisolated enum SemanticSearch {
    static let model = ModelRegistry.qwen3Embedding
    /// Half of the model's 1,024 dimensions lost no answers on the question set and halves the index. The floor drops
    /// most of what comes back for a question the library cannot answer, and few real answers.
    static let space = EmbeddingSpace(
        modelID: model.id, revision: model.revision, dimensions: 512, scheme: 1, floor: 0.45)
}

/// Embeds in `HaloLLM.xpc`, where dictation holds every step back.
nonisolated struct ServiceEmbedder: PassageEmbedder {
    let client: LLMServiceClient
    var space: EmbeddingSpace { SemanticSearch.space }

    func embed(_ texts: [String], purpose: EmbeddingPurpose) async throws -> [[Float]] {
        try await client.embed(
            EmbeddingRequest(spec: SemanticSearch.model, texts: texts, purpose: purpose, dimensions: space.dimensions))
    }
}
