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
    let gate = GPUGate()
    let manager: ModelManager

    init() {
        manager = ModelManager.production(
            gate: gate, defaults: UserDefaults(suiteName: "EmbeddingModelTests-\(UUID())")!,
            root: directory.appending(path: "models"))
    }

    func embed(_ texts: [String], _ purpose: EmbeddingPurpose) async throws -> [[Float]] {
        let reply = try await manager.embed(
            EmbeddingRequest(
                spec: ModelRegistry.qwen3Embedding, texts: texts, purpose: purpose, dimensions: Self.dimensions))
        // A failed expectation would print the texts, which may be held-out questions.
        guard let vectors = reply.vectors(count: texts.count) else { throw CocoaError(.coderInvalidValue) }
        return vectors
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

    /// The manager runs a step without giving up its actor, so a call to it after the guard closes returns when the
    /// step already on the GPU is done. No other step may start before the guard opens.
    @Test(.timeLimit(.minutes(5))) func dictationWaitsForAtMostOneStep() async throws {
        let text = String(repeating: "The marketing budget was cut by ten percent this quarter. ", count: 10)
        let started = ContinuousClock.now
        _ = try await embed(["warm up"], .query)
        print("embedding first question with load ms=\((ContinuousClock.now - started) / .milliseconds(1))")
        let indexing = Task {
            while !Task.isCancelled { _ = try await embed(Array(repeating: text, count: 16), .passage) }
        }
        defer { indexing.cancel() }
        let clock = ContinuousClock()
        var drains: [Double] = []
        for hold in 1...100 {
            try await Task.sleep(for: .milliseconds(150 + hold % 7 * 20))
            let start = clock.now
            await gate.setGuard(held: true, sequence: UInt64(hold * 2))
            _ = await manager.status()
            drains.append((clock.now - start) / .milliseconds(1))
            // A second call is immediate only while nothing runs.
            try await Task.sleep(for: .milliseconds(50))
            let held = clock.now
            _ = await manager.status()
            #expect(clock.now - held < .milliseconds(100))
            await gate.setGuard(held: false, sequence: UInt64(hold * 2 + 1))
        }
        drains.sort()
        print("embedding drain n=100 p50=\(drains[50]) p95=\(drains[95]) max=\(drains[99])")
        #expect(drains[99] < 300)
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
