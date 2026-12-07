import Foundation
import HaloCore
import MLX
import MLXLLM
import MLXLMCommon
import Testing

@testable import HaloLLMEngine

/// The tier defaults on this Mac (add-llm-service D21, tasks 6.9 and 9.2). Opt in with
/// `TEST_RUNNER_HALO_LLM_MODEL_TESTS=1 make test`; never set in CI. It reads Halo's installed store only, never
/// downloads and never writes there. Qwen3.5-4B is required; the 9B and the 35B-A3B are used when installed.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["HALO_LLM_MODEL_TESTS"] == "1"), .serialized)
struct LLMRealModelTests {
    static let root = ModelStoreLocation.defaultRoot()

    static func isInstalled(_ spec: ModelSpec) -> Bool {
        FileManager.default.fileExists(
            atPath: ModelStoreLocation.installDirectory(for: spec, root: root).appending(path: "config.json")
                .path(percentEncoded: false))
    }

    static var installed: [ModelSpec] { ModelRegistry.languageModels.filter(isInstalled) }

    let gate = GPUGate()
    let manager: ModelManager

    init() throws {
        try #require(Self.isInstalled(ModelRegistry.qwen35_4B), "Qwen3.5-4B must be installed in Halo's store")
        manager = ModelManager.production(
            gate: gate, defaults: UserDefaults(suiteName: "LLMRealModelTests-\(UUID())")!)
    }

    func ask(_ text: String, role: ModelRole = .agent, maxTokens: Int = 64) -> LLMRequest {
        LLMRequest(role: role, messages: [LLMMessage(role: .user, content: text)], maxTokens: maxTokens)
    }

    @Test func loaderParity() async throws {
        for spec in Self.installed {
            // Two copies of the weights must fit with room to spare.
            guard spec.totalBytes * 5 / 2 < Int64(ProcessInfo.processInfo.physicalMemory) else {
                print("loaderParity skipped model=\(spec.id) reason=memory")
                continue
            }
            let directory = try await ServiceVerifier().verifiedDirectory(for: spec)
            try await withError {
                let halo = try await HaloLoader(options: .ownerInitiated).load(spec: spec, from: directory)
                let config = try Data(contentsOf: directory.appending(path: "config.json"))
                let base = try JSONDecoder.json5().decode(BaseConfiguration.self, from: config)
                let reference = try await LLMTypeRegistry.shared.createModel(
                    configuration: config, modelType: base.modelType)
                try loadWeights(
                    modelDirectory: directory, model: reference, perLayerQuantization: base.perLayerQuantization)
                let ours = Dictionary(uniqueKeysWithValues: halo.model.parameters().flattened())
                let theirs = Dictionary(uniqueKeysWithValues: reference.parameters().flattened())
                #expect(ours.count == theirs.count, "\(spec.id)")
                for (key, value) in theirs {
                    let mine = try #require(ours[key], "\(spec.id) \(key) missing")
                    #expect(mine.dtype == value.dtype && mine.shape == value.shape, "\(spec.id) \(key)")
                    #expect(arrayEqual(mine, value).item(Bool.self), "\(spec.id) \(key)")
                }
            }
            Memory.clearCache()
        }
    }

    @Test func generateRoundTrip() async throws {
        #expect(await manager.activate(ActivateRequest(spec: ModelRegistry.qwen35_4B, loadNow: true)) != .selected)
        let result = try await manager.generate(ask("Name one planet in the solar system."))
        #expect(!result.text.isEmpty)
        #expect(result.finish == .stop)
        #expect(result.stats.modelID == ModelRegistry.qwen35_4B.id)
        #expect(result.stats.promptTokens > 0 && result.stats.generatedTokens > 0)
        #expect(result.stats.prefillTokensPerSecond > 0 && result.stats.decodeTokensPerSecond > 0)
        #expect(result.stats.peakBytes > 0)
    }

    @Test func okProtocol() async throws {
        _ = await manager.activate(ActivateRequest(spec: ModelRegistry.qwen35_4B, loadNow: true))
        let result = try await manager.generate(ask(QuickCheck.prompt, maxTokens: QuickCheck.maxTokens + 1))
        #expect(
            QuickCheck.stageC(text: result.text, finish: result.finish, generatedTokens: result.stats.generatedTokens)
                == nil)
        #expect(!result.text.contains("<think>"))
    }

    @Test func quickCheckPasses() async throws {
        for spec in Self.installed {
            let result = try await manager.quickCheck(spec)
            #expect(result.passed, "\(spec.id): \(result.failure ?? "")")
            print("quickCheck model=\(spec.id) stages=\(result.stages)")
        }
    }

    @Test func speedCheckRates() async throws {
        let measurement = try await manager.speedCheck(ModelRegistry.qwen35_4B)
        #expect(measurement.prefillTokPerSec > 0)
        #expect(measurement.decodeTokPerSec > 0)
        #expect(measurement.loadBytesPerSecond > 0)
        #expect(measurement.peakBytes > 0)
        print(
            "speedCheck model=\(measurement.modelID) prefill=\(measurement.prefillTokPerSec) decode=\(measurement.decodeTokPerSec) spread=\(measurement.spreadPercent) loadSeconds=\(measurement.loadSeconds)"
        )
    }

    @Test func preemptionAtStepBoundary() async throws {
        _ = await manager.activate(ActivateRequest(spec: ModelRegistry.qwen35_4B, loadNow: true))
        let manager = manager
        let long = String(repeating: "The meeting covered the launch plan and the budget. ", count: 1_600)
        let notes = Task { try await manager.generate(ask(long + "Summarize.", role: .notes, maxTokens: 16)) }
        try await Task.sleep(for: .seconds(1))
        let agent = try await manager.generate(ask("Reply with exactly the word OK", maxTokens: 8))
        let notesResult = try await notes.value
        #expect(agent.finish == .stop)
        #expect(notesResult.finish != .cancelled)
        #expect(notesResult.stats.preemptions >= 1)
        #expect(notesResult.stats.promptTokens > 16_000)
    }

    @Test func guardPausesDecode() async throws {
        _ = await manager.activate(ActivateRequest(spec: ModelRegistry.qwen35_4B, loadNow: true))
        let manager = manager
        let notes = Task {
            try await manager.generate(ask("Count from one to two hundred in words.", role: .notes, maxTokens: 400))
        }
        try await Task.sleep(for: .seconds(2))
        await gate.setGuard(held: true, sequence: 1)
        try await Task.sleep(for: .seconds(2))
        await gate.setGuard(held: false, sequence: 2)
        let result = try await notes.value
        #expect(result.stats.guardWaits >= 1)
        #expect(result.finish != .cancelled)
    }

    /// Measured peak bytes at 2k, 16k and 40k tokens (step 512) against `FitEstimator`; task 9.4 refits the
    /// transient from these lines.
    @Test func fitRefit() async throws {
        for spec in Self.installed {
            _ = await manager.activate(ActivateRequest(spec: spec, loadNow: true))
            for context in [2_000, 16_000, 40_000] {
                let text = String(
                    repeating: "The quarterly review covered hiring, budget and travel. ", count: context / 10)
                Memory.peakMemory = 0
                let result = try await manager.generate(ask(text, role: .notes, maxTokens: 1))
                let directory = ModelStoreLocation.installDirectory(for: spec, root: Self.root)
                let predicted = MLXModelLoader(gate: gate.flag).predictedBytes(
                    spec: spec, directory: directory, context: result.stats.promptTokens)
                print(
                    "fitRefit model=\(spec.id) promptTokens=\(result.stats.promptTokens) peakBytes=\(result.stats.peakBytes) predictedBytes=\(predicted)"
                )
                #expect(result.stats.peakBytes > 0)
            }
            await manager.unload()
        }
    }
}
