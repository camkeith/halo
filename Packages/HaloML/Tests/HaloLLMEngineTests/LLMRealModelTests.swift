import CryptoKit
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

    /// Whether admission (D6) would let `spec` run at `context` now. A model that does not fit beside what the Mac
    /// is running is skipped with a printed reason rather than left waiting for memory.
    static func admitsNow(_ spec: ModelSpec, context: Int, test: String) -> Bool {
        let probe = HostMemoryProbe()
        let predicted = MLXModelLoader(gate: OpenChunkGate()).predictedBytes(
            spec: spec, directory: ModelStoreLocation.installDirectory(for: spec, root: root), context: context)
        let free = probe.freeBytes()
        guard Admission.admits(freeBytes: free, peakBytes: predicted, memoryBytes: probe.memoryBytes) else {
            print("\(test) skipped model=\(spec.id) reason=memory predictedBytes=\(predicted) freeBytes=\(free)")
            return false
        }
        return true
    }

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

    /// Shape, dtype and a SHA-256 of each parameter's bytes, so the two loads never have to be resident together.
    static func digests(_ parameters: [(String, MLXArray)]) -> [String: String] {
        Dictionary(
            uniqueKeysWithValues: parameters.map { key, value in
                let bytes = value.asData(access: .noCopyIfContiguous).data
                let hash = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
                return (key, "\(value.dtype) \(value.shape) \(hash)")
            })
    }

    @Test func loaderParity() async throws {
        // One copy of the weights at a time, so the 35B-A3B on 48 GB is compared too (K1).
        for spec in Self.installed where Self.admitsNow(spec, context: 0, test: "loaderParity") {
            let directory = try await ServiceVerifier().verifiedDirectory(for: spec)
            try await withError {
                let ours = try await Self.digests(
                    HaloLoader(options: .ownerInitiated).load(spec: spec, from: directory).model.parameters()
                        .flattened())
                Memory.clearCache()
                let config = try Data(contentsOf: directory.appending(path: "config.json"))
                let base = try JSONDecoder.json5().decode(BaseConfiguration.self, from: config)
                let reference = try await LLMTypeRegistry.shared.createModel(
                    configuration: config, modelType: base.modelType)
                try await loadWeights(
                    modelDirectory: directory, model: reference, perLayerQuantization: base.perLayerQuantization)
                let theirs = Self.digests(reference.parameters().flattened())
                #expect(ours.count == theirs.count, "\(spec.id)")
                for (key, value) in theirs {
                    #expect(ours[key] == value, "\(spec.id) \(key)")
                }
                print("loaderParity model=\(spec.id) parameters=\(theirs.count) identical=\(ours == theirs)")
            }
            Memory.clearCache()
        }
    }

    /// Reads only the installed chat templates (add-agent-tools D2).
    @Test func installedTemplatesTeachTheDialectHaloReads() {
        for spec in ModelRegistry.languageModels where Self.isInstalled(spec) {
            let folder = ModelStoreLocation.installDirectory(for: spec, root: Self.root)
            #expect(ToolCallFormat.prompted(in: folder) == .xmlFunction, "\(spec.id)")
        }
    }

    /// Loads only the tokenizer. An earlier call goes back through the model's own template and reads as it was.
    @Test func installedTemplatesWriteAnEarlierCall() async throws {
        let calls = [LLMToolCall(name: "create_note", arguments: #"{"text":"Call Jon","title":"Pier"}"#)]
        for spec in ModelRegistry.languageModels where Self.isInstalled(spec) {
            let folder = ModelStoreLocation.installDirectory(for: spec, root: Self.root)
            let tokenizer = try await TokenizerBridge.load(from: folder)
            let messages: [[String: any Sendable]] = [
                ["role": "user", "content": "Save it"],
                ["role": "assistant", "content": "", "tool_calls": try calls.templateValue()],
                ["role": "tool", "content": "Done"],
            ]
            let text = tokenizer.decode(tokenIds: try tokenizer.render(messages, tools: nil), skipSpecialTokens: false)
            let written = ToolCallTests.call("create_note", [("text", "Call Jon"), ("title", "Pier")])
            #expect(text.contains(written), "\(spec.id)")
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
        for spec in Self.installed where Self.admitsNow(spec, context: 0, test: "quickCheck") {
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

    /// One `fitRefit` measurement (task 9.4).
    struct FitRow: Codable {
        var model: String
        var promptTokens: Int
        var peakBytes: Int64
        var weightBytes: Int64
        var kvBytesPerToken: Int64
        /// The formula without its prefill transient: weights + runtime + KV.
        var baseBytes: Int64
        /// What the transient had to be: the peak less the base.
        var residualBytes: Int64
        var predictedBytes: Int64
    }

    struct FitReport: Codable {
        var stepTokens: Int
        var bytesPerStepToken: Int64
        var kvTransientPercent: Int64
        var rows: [FitRow]
    }

    /// Measured peak bytes at 2k, 16k and 40k tokens, prefilled in 512-token steps (interactive), against
    /// `FitEstimator` with the resident text weights and the KV geometry from `config.json` (D5, K7). Writes
    /// `/private/tmp/halo-fit.json`; every prediction is within 0.3 GB of its measurement.
    @Test func fitRefit() async throws {
        var rows: [FitRow] = []
        for spec in Self.installed where Self.admitsNow(spec, context: 40_012, test: "fitRefit") {
            _ = await manager.activate(ActivateRequest(spec: spec, loadNow: true))
            let status = await manager.status()
            let weights = try #require(
                status.residency.compactMap { residency -> Int64? in
                    guard residency.modelID == spec.id, case .resident(let bytes) = residency.state else { return nil }
                    return bytes
                }.first, "\(spec.id) resident")
            let config = try Data(
                contentsOf: ModelStoreLocation.installDirectory(for: spec, root: Self.root).appending(
                    path: "config.json"))
            let kv = KVGeometry.bytesPerToken(config)
            for context in [2_000, 16_000, 40_000] {
                let text = String(
                    repeating: "The quarterly review covered hiring, budget and travel. ", count: context / 10)
                let result = try await manager.generate(ask(text, role: .agent, maxTokens: 1))
                let tokens = result.stats.promptTokens
                let geometry = ModelGeometry(
                    textWeightBytes: weights, decodeBytesPerToken: weights, kvBytesPerToken: kv, fixedStateBytes: 0,
                    maxContext: tokens)
                let predicted = FitEstimator.resident(geometry: geometry, context: tokens)
                let base =
                    predicted - FitEstimator.prefillTransient(stepTokens: 512, context: tokens, kvBytesPerToken: kv)
                let row = FitRow(
                    model: spec.id, promptTokens: tokens, peakBytes: result.stats.peakBytes, weightBytes: weights,
                    kvBytesPerToken: kv, baseBytes: base, residualBytes: result.stats.peakBytes - base,
                    predictedBytes: predicted)
                print(
                    "fitRefit model=\(spec.id) promptTokens=\(tokens) peakBytes=\(row.peakBytes) predictedBytes=\(predicted)"
                )
                rows.append(row)
            }
            await manager.unload()
        }
        let report = FitReport(
            stepTokens: 512, bytesPerStepToken: FitEstimator.prefillTransientBytesPerStepToken,
            kvTransientPercent: FitEstimator.kvTransientPercent, rows: rows)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(report).write(to: URL(fileURLWithPath: "/private/tmp/halo-fit.json"), options: .atomic)
        for row in rows {
            #expect(row.peakBytes > 0)
            #expect(abs(row.predictedBytes - row.peakBytes) <= 300_000_000, "\(row.model) \(row.promptTokens)")
        }
    }
}
