#if DEBUG
    import Foundation
    import HaloCore
    import MLXLLM
    import MLXLMCommon

    /// The headless gate runner behind `make catalog` (add-llm-service D15), Debug only. `HaloLLM` runs it before
    /// `ServiceHost.run` when launched with `-HaloGateCatalog -HaloGateModels <store root> -HaloGateFixtures <absolute
    /// path> -HaloGateOut <file> -HaloGateBuild <build settings>` (the store root defaults to Halo's store). For every installed registry language model it
    /// computes the geometry, loads the model with the production loader, runs the quick check, the speed check (optimized builds
    /// only) and the Ask and notes probes, and writes the catalog after each model. Entries of models that are
    /// not installed are kept from the existing file. `-HaloGateSpec <file>` runs the one model whose `ModelSpec` the
    /// JSON file holds instead, to try a model before the registry pins it; never write the app's catalog that way.
    public enum GateRunner {
        struct Arguments {
            var models: URL
            var fixtures: URL
            var output: URL
            var build: String
            var specs: [ModelSpec]

            init?(_ arguments: [String]) {
                func value(_ flag: String) -> String? {
                    arguments.firstIndex(of: flag).flatMap { $0 + 1 < arguments.count ? arguments[$0 + 1] : nil }
                }
                guard let fixtures = value("-HaloGateFixtures"), let output = value("-HaloGateOut"),
                    let build = value("-HaloGateBuild"), fixtures.hasPrefix("/")
                else { return nil }
                self.models =
                    value("-HaloGateModels").map { URL(fileURLWithPath: $0, isDirectory: true) }
                    ?? ModelStoreLocation.defaultRoot()
                self.fixtures = URL(fileURLWithPath: fixtures, isDirectory: true)
                self.output = URL(fileURLWithPath: output)
                self.build = build
                guard let specs = GateRunner.specs(arguments) else { return nil }
                self.specs = specs
            }
        }

        struct Fixtures {
            var toolbox: GateToolbox
            var world: MockWorld
            var askDevice: AskTaskSet
            var askReference: AskTaskSet
            var notesDevice: NotesFixture
            var notesReference: NotesFixture

            init(directory: URL) throws {
                func data(_ name: String) throws -> Data {
                    do { return try Data(contentsOf: directory.appending(path: name)) } catch {
                        throw GateFixtureError.unreadable(name)
                    }
                }
                func decode<T: Decodable>(_ type: T.Type, _ name: String) throws -> T {
                    do { return try JSONDecoder().decode(type, from: try data(name)) } catch {
                        throw GateFixtureError.unreadable(name)
                    }
                }
                toolbox = try GateToolbox(data: try data("tools.json"))
                world = try decode(MockWorld.self, "world.json")
                askDevice = try decode(AskTaskSet.self, "ask-device.json")
                askReference = try decode(AskTaskSet.self, "ask-reference.json")
                notesDevice = try decode(NotesFixture.self, "notes-device.json")
                notesReference = try decode(NotesFixture.self, "notes-reference.json")
            }
        }

        /// The base model of each registry language model.
        static let bases = [
            ModelRegistry.qwen35_4B.id: "Qwen3.5-4B", ModelRegistry.qwen35_9B.id: "Qwen3.5-9B",
            ModelRegistry.qwen36_35BA3B.id: "Qwen3.6-35B-A3B",
            ModelRegistry.qwen4_35BA3B3bit.id: "Qwen4-35B-A3B", ModelRegistry.qwen4_35BA3B.id: "Qwen4-35B-A3B",
        ]

        /// The registry's language models, or the one model of `-HaloGateSpec`; nil when that file does not hold a `ModelSpec`.
        static func specs(_ arguments: [String]) -> [ModelSpec]? {
            guard let index = arguments.firstIndex(of: "-HaloGateSpec") else { return ModelRegistry.languageModels }
            guard index + 1 < arguments.count, let data = FileManager.default.contents(atPath: arguments[index + 1]),
                let spec = try? JSONDecoder().decode(ModelSpec.self, from: data)
            else { return nil }
            return [spec]
        }

        /// Whether this binary was built with Swift optimization; a build string claiming `-O` must match it.
        static var optimized: Bool { !_isDebugAssertConfiguration() }

        /// Starts the run on a task and parks the main thread; the task exits the process with the run's status.
        public static func start(_ arguments: [String]) -> Never {
            setvbuf(stdout, nil, _IOLBF, 0)
            Task {
                let status = await run(arguments)
                exit(status)
            }
            dispatchMain()
        }

        static func run(_ arguments: [String]) async -> Int32 {
            if arguments.contains(LatencyBench.flag) { return await LatencyBench.run(arguments) }
            guard let arguments = Arguments(arguments) else {
                print(
                    "gate usage: -HaloGateCatalog [-HaloGateModels <root>] [-HaloGateSpec <file>] -HaloGateFixtures <absolute path> "
                        + "-HaloGateOut <file> -HaloGateBuild <settings>")
                return 2
            }
            let claimsOptimized = arguments.build.contains("SWIFT_OPTIMIZATION_LEVEL=-O")
            guard claimsOptimized == optimized else {
                print("gate refused: the build string and this binary's optimization disagree")
                return 2
            }
            do {
                let fixtures = try Fixtures(directory: arguments.fixtures)
                var catalog = try existingCatalog(at: arguments.output)
                catalog.sequence += 1
                catalog.generatedAt = Date()
                catalog.engine = .current
                catalog.promptVersion = ModelCatalog.currentPromptVersion
                catalog.gateVersion = ModelCatalog.currentGateVersion
                catalog.selectionRule = ModelCatalog.selectionRuleText
                let installed = arguments.specs.filter { spec in
                    FileManager.default.fileExists(
                        atPath: ModelStoreLocation.installDirectory(for: spec, root: arguments.models)
                            .appending(path: "config.json").path(percentEncoded: false))
                }
                print("gate start models=\(installed.map(\.id)) build=\(arguments.build)")
                // The geometry pass first: every installed model's entry with its earlier results kept, so a run
                // that stops part way leaves a valid file.
                var fresh: [CatalogEntry] = []
                for spec in installed {
                    let entry = try await entry(spec, arguments: arguments)
                    let kept = catalog.entries.first { $0.spec.id == spec.id }?.results ?? []
                    upsert(entry.with(results: kept), into: &catalog)
                    fresh.append(entry)
                }
                try catalog.encoded().write(to: arguments.output, options: .atomic)
                print("gate wrote geometry")
                for entry in fresh {
                    let spec = entry.spec
                    let results = try await gate(spec, fixtures: fixtures, arguments: arguments)
                    upsert(entry.with(results: results), into: &catalog)
                    try catalog.encoded().write(to: arguments.output, options: .atomic)
                    print("gate wrote model=\(spec.id)")
                }
                print("gate done")
                return 0
            } catch {
                print("gate failed: \(error)")
                return 1
            }
        }

        static func order(_ id: String) -> Int {
            ModelRegistry.languageModels.firstIndex { $0.id == id } ?? Int.max
        }

        static func existingCatalog(at url: URL) throws -> ModelCatalog {
            guard let data = try? Data(contentsOf: url) else {
                return ModelCatalog(
                    sequence: 0, generatedAt: Date(), promptVersion: ModelCatalog.currentPromptVersion,
                    gateVersion: ModelCatalog.currentGateVersion, selectionRule: ModelCatalog.selectionRuleText,
                    entries: [])
            }
            return try ModelCatalog.decode(data)
        }

        static func upsert(_ entry: CatalogEntry, into catalog: inout ModelCatalog) {
            if let index = catalog.entries.firstIndex(where: { $0.spec.id == entry.spec.id }) {
                catalog.entries[index] = entry
            } else {
                catalog.entries.append(entry)
            }
            catalog.entries.sort { order($0.spec.id) < order($1.spec.id) }
        }

        /// The entry of an installed model without results: spec, license, model type and geometry.
        static func entry(_ spec: ModelSpec, arguments: Arguments) async throws -> CatalogEntry {
            let directory = ModelStoreLocation.installDirectory(for: spec, root: arguments.models)
            let configData = try Data(contentsOf: directory.appending(path: "config.json"))
            let modelType = try JSONDecoder.json5().decode(BaseConfiguration.self, from: configData).modelType
            let geometry = try await CatalogGeometry.compute(spec: spec, directory: directory)
            print(
                "gate geometry model=\(spec.id) textWeightBytes=\(geometry.textWeightBytes) decodeBytesPerToken=\(geometry.decodeBytesPerToken) kvBytesPerToken=\(geometry.kvBytesPerToken) fixedStateBytes=\(geometry.fixedStateBytes)"
            )
            return CatalogEntry(
                base: bases[spec.id] ?? spec.name, displayName: spec.name, spec: spec, license: spec.license,
                openSource: true, modelType: modelType, geometry: geometry, results: [])
        }

        /// Gates one model: load, quick check, speed check (optimized builds) and the probes, as its lab results.
        static func gate(
            _ spec: ModelSpec, fixtures: Fixtures, arguments: Arguments
        ) async throws -> [LabResult] {
            let directory = ModelStoreLocation.installDirectory(for: spec, root: arguments.models)
            let suite = "io.github.camkeith.halo.gate.\(UUID().uuidString)"
            defer { UserDefaults().removePersistentDomain(forName: suite) }
            let manager = ModelManager.production(
                gate: GPUGate(), defaults: UserDefaults(suiteName: suite) ?? .standard, root: arguments.models)
            let activation = await manager.activate(
                ActivateRequest(spec: spec, slot: .main, initiator: .owner, loadNow: true))
            guard case .ready(let loadMilliseconds, _) = activation else {
                throw GateRunError.notLoaded(spec.id, "\(activation)")
            }
            print("gate loaded model=\(spec.id) loadMs=\(loadMilliseconds)")

            let quick = try await manager.quickCheck(spec)
            print("gate quickCheck model=\(spec.id) passed=\(quick.passed) failure=\(quick.failure ?? "none")")
            let speed = optimized ? try await manager.speedCheck(spec) : nil
            if let speed {
                print(
                    "gate speed model=\(spec.id) prefillTokPerSec=\(speed.prefillTokPerSec) decodeTokPerSec=\(speed.decodeTokPerSec) spreadPercent=\(speed.spreadPercent)"
                )
            }

            let format = ToolCallFormat.prompted(in: directory) ?? .json
            let probe = AskProbe(toolbox: fixtures.toolbox, world: fixtures.world, format: format)
            let ask = turn(manager, role: .agent)
            let askDevice = try await probe.run(fixtures.askDevice.tasks, turn: ask)
            let askReference = try await probe.run(fixtures.askReference.tasks, turn: ask)
            for (name, score) in [("device", askDevice), ("reference", askReference)] {
                let failed = score.outcomes.filter { !$0.passed }.map(\.id)
                print(
                    "gate ask model=\(spec.id) set=\(name) passed=\(score.passed)/\(score.outcomes.count) validCalls=\(score.validCalls)/\(score.calls) \(score.unread.line) failed=\(failed)"
                )
            }
            let notes = turn(manager, role: .notes)
            let notesDevice = try await NotesProbe.run(fixtures.notesDevice, turn: notes)
            let notesReference = try await NotesProbe.run(fixtures.notesReference, turn: notes)
            for (name, score) in [("device", notesDevice), ("reference", notesReference)] {
                print(
                    "gate notes model=\(spec.id) set=\(name) validJSON=\(score.validJSON) matched=\(score.matched)/\(score.planted) predictions=\(score.predictions) decoys=\(score.decoys) facts=\(score.factsFound)"
                )
            }

            await manager.unload()

            let runDate = Date()
            let chip = MachineInfo.current().chip
            let quickLimits = quick.passed ? [] : ["Quick check: \(quick.failure ?? "failed")"]
            let askResult = LabResult(
                job: .ask, promptVersion: ModelCatalog.currentPromptVersion,
                gateVersion: ModelCatalog.currentGateVersion, chip: chip, runDate: runDate, build: arguments.build,
                passed: quick.passed && askDevice.meetsDeviceBar, limits: quickLimits,
                deviceProbe: Score(passed: askDevice.passed, total: askDevice.outcomes.count),
                referenceSet: Score(passed: askReference.passed, total: askReference.outcomes.count),
                referenceSetID: fixtures.askReference.set, speed: speed)
            let notesLimits =
                quickLimits + (notesReference.decoys.isEmpty ? [] : [NotesProbe.referenceDecoyLimit])
            let notesResult = LabResult(
                job: .notes, promptVersion: ModelCatalog.currentPromptVersion,
                gateVersion: ModelCatalog.currentGateVersion, chip: chip, runDate: runDate, build: arguments.build,
                passed: quick.passed && notesDevice.meetsBar, limits: notesLimits,
                deviceProbe: Score(passed: notesDevice.matched, total: notesDevice.planted, f1: notesDevice.f1),
                referenceSet: Score(
                    passed: notesReference.matched, total: notesReference.planted, f1: notesReference.f1),
                referenceSetID: fixtures.notesReference.set, speed: speed)
            return [askResult, notesResult]
        }

        /// One probe turn on the resident main model, through the production generator.
        static func turn(_ manager: ModelManager, role: ModelRole) -> GateTurn {
            { messages, tools, maxTokens in
                let request = LLMRequest(role: role, messages: [], maxTokens: maxTokens)
                let result = try await manager.generate(request) { try $0.render(messages, tools: tools) }
                return GateReply(text: result.text, finish: result.finish)
            }
        }
    }

    enum GateRunError: Error, CustomStringConvertible {
        case notLoaded(String, String)

        var description: String {
            switch self {
            case .notLoaded(let id, let outcome): "gate could not load \(id): \(outcome)"
            }
        }
    }

    extension CatalogEntry {
        func with(results: [LabResult]) -> CatalogEntry {
            var entry = self
            entry.results = results
            return entry
        }
    }

    extension NotesProbe {
        /// The named limit of a notes pass whose reference run listed a decoy (D15).
        static let referenceDecoyLimit = "Listed a decoy in the reference meeting"
    }

    /// A model's memory geometry for the catalog (D5, D14), computed from `config.json` and the safetensors headers
    /// without reading weights. Text weights are the tensors that survive `sanitize` (Halo's loader plan); a dense
    /// model's decode bytes per token are its checkpoint's safetensors bytes (the estimator's calibration basis), a
    /// MoE model's are its active bytes: every surviving tensor except the embedding table, with the expert stacks
    /// scaled by experts per token over experts. Fixed state is the linear-attention state of hybrid layers.
    enum CatalogGeometry {
        struct Text: Decodable {
            var numHiddenLayers: Int?
            var fullAttentionInterval: Int?
            var linearConvKernelDim: Int?
            var linearKeyHeadDim: Int?
            var linearNumKeyHeads: Int?
            var linearNumValueHeads: Int?
            var linearValueHeadDim: Int?
            var maxPositionEmbeddings: Int?
            var numExperts: Int?
            var numExpertsPerTok: Int?

            enum CodingKeys: String, CodingKey {
                case numHiddenLayers = "num_hidden_layers"
                case fullAttentionInterval = "full_attention_interval"
                case linearConvKernelDim = "linear_conv_kernel_dim"
                case linearKeyHeadDim = "linear_key_head_dim"
                case linearNumKeyHeads = "linear_num_key_heads"
                case linearNumValueHeads = "linear_num_value_heads"
                case linearValueHeadDim = "linear_value_head_dim"
                case maxPositionEmbeddings = "max_position_embeddings"
                case numExperts = "num_experts"
                case numExpertsPerTok = "num_experts_per_tok"
            }
        }

        struct Config: Decodable {
            var textConfig: Text?
            enum CodingKeys: String, CodingKey { case textConfig = "text_config" }
        }

        static func compute(spec: ModelSpec, directory: URL) async throws -> ModelGeometry {
            let configData = try Data(contentsOf: directory.appending(path: "config.json"))
            let base = try JSONDecoder.json5().decode(BaseConfiguration.self, from: configData)
            let model = try await LLMTypeRegistry.shared.createModel(
                configuration: configData, modelType: base.modelType)
            let plan = try HaloLoader(options: .background).plan(
                model: model, base: base, config: configData, spec: spec, directory: directory)
            let decoder = JSONDecoder.json5()
            let text =
                try (try? decoder.decode(Config.self, from: configData))?.textConfig
                ?? decoder.decode(Text.self, from: configData)
            return geometry(
                text: text, tensors: plan.jobs.map { ($0.key, $0.tensor.byteCount) },
                checkpointBytes: spec.files.filter { $0.path.hasSuffix(".safetensors") }.reduce(0) { $0 + $1.size },
                kvBytesPerToken: KVGeometry.bytesPerToken(configData))
        }

        static func geometry(
            text: Text, tensors: [(key: String, bytes: Int64)], checkpointBytes: Int64, kvBytesPerToken: Int64
        ) -> ModelGeometry {
            let textBytes = tensors.reduce(0) { $0 + $1.bytes }
            var decodeBytes = checkpointBytes
            if let experts = text.numExperts, let perToken = text.numExpertsPerTok, experts > 0 {
                decodeBytes = tensors.reduce(0) { total, tensor in
                    if tensor.key.contains("embed_tokens") { return total }
                    if tensor.key.contains(".switch_mlp.") || tensor.key.contains(".experts.") {
                        return total + tensor.bytes * Int64(perToken) / Int64(experts)
                    }
                    return total + tensor.bytes
                }
            }
            var fixedState: Int64 = 0
            if let layers = text.numHiddenLayers, let interval = text.fullAttentionInterval, interval > 1,
                let kernel = text.linearConvKernelDim, let keyDim = text.linearKeyHeadDim,
                let keyHeads = text.linearNumKeyHeads, let valueHeads = text.linearNumValueHeads,
                let valueDim = text.linearValueHeadDim
            {
                // Per linear-attention layer: the float32 recurrent state and the 16-bit convolution state.
                let linearLayers = layers - layers / interval
                let recurrent = valueHeads * keyDim * valueDim * 4
                let convolution = (kernel - 1) * (2 * keyHeads * keyDim + valueHeads * valueDim) * 2
                fixedState = Int64(linearLayers * (recurrent + convolution))
            }
            return ModelGeometry(
                textWeightBytes: textBytes, decodeBytesPerToken: decodeBytes, kvBytesPerToken: kvBytesPerToken,
                fixedStateBytes: fixedState, maxContext: text.maxPositionEmbeddings ?? 0)
        }
    }
#endif
