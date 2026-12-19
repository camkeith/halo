import Foundation
import HaloCore
import MLX
import Testing

@testable import HaloLLMEngine

/// The real embedding model (add-context-retrieval D8). Opt in with `TEST_RUNNER_HALO_RETRIEVAL_EVAL=<directory>`;
/// never set in CI. `<directory>/models` is a model root holding the pinned files. When `texts.json` is there (an
/// array of `{"purpose", "text"}`, written by `RetrievalQualityTests` in `AppTests`), its vectors go to
/// `vectors.f32`. It uses the GPU.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["HALO_RETRIEVAL_EVAL"] != nil), .serialized)
struct EmbeddingModelTests {
    struct Input: Decodable {
        var purpose: EmbeddingPurpose
        var text: String
    }

    static let dimensions = 512
    let directory = URL(filePath: ProcessInfo.processInfo.environment["HALO_RETRIEVAL_EVAL"]!)
    let manager: ModelManager

    init() {
        manager = ModelManager.production(
            gate: GPUGate(), defaults: UserDefaults(suiteName: "EmbeddingModelTests-\(UUID())")!,
            root: directory.appending(path: "models"))
    }

    func embed(_ texts: [String], _ purpose: EmbeddingPurpose) async throws -> [[Float]] {
        let reply = try await manager.embed(
            EmbeddingRequest(
                spec: ModelRegistry.qwen3Embedding, texts: texts, purpose: purpose, dimensions: Self.dimensions))
        return try #require(reply.vectors(count: texts.count))
    }

    static func cosine(_ a: [Float], _ b: [Float]) -> Float { zip(a, b).reduce(0) { $0 + $1.0 * $1.1 } }

    @Test(.timeLimit(.minutes(5))) func aBatchGivesTheSameVectorsAndMeaningRanksFirst() async throws {
        let texts = [
            "Boiler\nThe heating engineer is booked for Thursday morning.", "Ok",
            "Budget\n" + String(repeating: "The marketing budget was cut by ten percent this quarter. ", count: 10),
        ]
        let together = try await embed(texts, .passage)
        for (text, vector) in zip(texts, together) {
            let alone = try await embed([text], .passage)[0]
            #expect(Self.cosine(alone, vector) > 0.999)
            #expect(abs(Self.cosine(vector, vector) - 1) < 0.001)
        }
        let query = try await embed(["When is someone coming to fix the radiators?"], .query)[0]
        let scores = together.map { Self.cosine(query, $0) }
        #expect(scores[0] == scores.max())
    }

    @Test(.timeLimit(.minutes(15))) func writesVectorsForTheQuestionSet() async throws {
        let file = directory.appending(path: "texts.json")
        guard FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) else { return }
        let inputs = try JSONDecoder().decode([Input].self, from: Data(contentsOf: file))
        _ = try await embed(["warm up"], .query)
        Memory.peakMemory = 0
        let clock = ContinuousClock()
        var output = Data()
        var queries: [Double] = []
        var passages = Duration.zero
        var passageCount = 0
        var next = 0
        while next < inputs.count {
            let purpose = inputs[next].purpose
            let limit = purpose == .query ? 1 : 16
            let batch = inputs[next...].prefix(limit).prefix { $0.purpose == purpose }.map(\.text)
            let start = clock.now
            let vectors = try await embed(batch, purpose)
            let spent = clock.now - start
            if purpose == .query {
                queries.append(spent / .milliseconds(1))
            } else {
                passages += spent
                passageCount += batch.count
            }
            for vector in vectors { vector.withUnsafeBytes { output.append(contentsOf: $0) } }
            next += batch.count
        }
        try output.write(to: directory.appending(path: "vectors.f32"))
        queries.sort()
        if !queries.isEmpty {
            print(
                "embedding query n=\(queries.count) p50=\(queries[queries.count / 2])"
                    + " p95=\(queries[min(queries.count - 1, queries.count * 95 / 100)])")
        }
        if passageCount > 0 {
            print("embedding passages n=\(passageCount) msEach=\(passages / .milliseconds(1) / Double(passageCount))")
        }
        print("embedding peakBytes=\(Memory.peakMemory) activeBytes=\(Memory.activeMemory)")
    }
}
