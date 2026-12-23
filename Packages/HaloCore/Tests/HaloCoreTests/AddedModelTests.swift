import Foundation
import HaloCore
import Testing

@Suite struct AddedModelTests {
    private static let commit = String(repeating: "a", count: 40)
    private static let gibibyte = HardwareModelTiers.gibibyte

    /// A `config.json` Hugging Face served on 2026-12-21; see `Fixtures/configs/README.md`.
    static func config(_ name: String) throws -> Data {
        let url = URL(filePath: #filePath).deletingLastPathComponent()
            .appending(path: "Fixtures/configs/\(name).json")
        return try Data(contentsOf: url)
    }

    static func spec(
        repository: String = "example-labs/Example-9B-4bit", weightBytes: Int64 = 3_034_300_695,
        extraFiles: [ModelFile] = []
    ) -> ModelSpec {
        ModelSpec(
            id: HubRepository.modelID(repository: repository, revision: commit), repo: repository, revision: commit,
            files: [
                ModelFile(path: "config.json", size: 3_366, sha256: String(repeating: "1", count: 64)),
                ModelFile(path: "model.safetensors", size: weightBytes, sha256: String(repeating: "2", count: 64)),
                ModelFile(path: "tokenizer.json", size: 19_989_343, sha256: String(repeating: "3", count: 64)),
            ] + extraFiles,
            license: "Apache-2.0", attribution: "Published by example-labs on Hugging Face.")
    }

    // MARK: Geometry against the catalog

    /// `App/Resources/ModelCatalog.json` measured these three after a load. The estimate reads the same KV figure
    /// from `config.json`, so Settings can say what an added model needs before anything is downloaded.
    @Test(arguments: [
        ("qwen35-4b", Int64(32_768), Int64(3_034_300_695), Int64(2_367_118_848), Int64(51_511_296)),
        ("qwen35-9b", Int64(32_768), Int64(5_950_221_072), Int64(5_038_041_600), Int64(51_511_296)),
        ("qwen36-35b-a3b", Int64(20_480), Int64(20_402_204_271), Int64(19_508_787_456), Int64(64_389_120)),
    ])
    func kvBytesMatchTheCatalog(
        name: String, catalogKV: Int64, fileBytes: Int64, catalogWeights: Int64, catalogFixedState: Int64
    ) throws {
        let model = try AddedModel(
            spec: Self.spec(weightBytes: fileBytes), config: Self.config(name), addedAt: .now)
        #expect(model.geometry.kvBytesPerToken == catalogKV)
        #expect(model.geometry.textWeightBytes == fileBytes)
        // The estimate counts the tensors the loader skips, so it is above the catalog's figure, by under 1.1 GB.
        let catalog = ModelGeometry(
            textWeightBytes: catalogWeights, decodeBytesPerToken: fileBytes, kvBytesPerToken: catalogKV,
            fixedStateBytes: catalogFixedState, maxContext: 262_144)
        let measured = FitEstimator.resident(geometry: catalog, context: FitEstimator.notesContext)
        #expect(model.residentBytes > measured)
        #expect(model.residentBytes - measured <= 1_100_000_000)
    }

    @Test func readsADenseModel() throws {
        let model = try AddedModel(spec: Self.spec(), config: Self.config("qwen35-4b"), addedAt: .now)
        #expect(model.modelType == "qwen3_5")
        #expect(!model.isMixtureOfExperts)
        #expect(!model.memoryIsUpperBound)
        #expect(model.geometry.decodeBytesPerToken == model.geometry.textWeightBytes)
        #expect(model.geometry.maxContext == 262_144)
        #expect(model.id == "example-labs/Example-9B-4bit@\(Self.commit)")
    }

    @Test func readsAMixtureOfExperts() throws {
        let model = try AddedModel(
            spec: Self.spec(weightBytes: 20_402_204_271), config: Self.config("qwen36-35b-a3b"), addedAt: .now)
        #expect(model.isMixtureOfExperts)
        // The active share is unknown before the download, so the row shows no speed until the check has run.
        #expect(model.geometry.decodeBytesPerToken == 0)
    }

    @Test func acceptsQuantizationConfigBesideQuantization() throws {
        // Every model mlx-lm converts writes both keys. The old branch refused all of them.
        let model = try AddedModel(spec: Self.spec(), config: Self.config("qwen3-4b"), addedAt: .now)
        #expect(model.modelType == "qwen3")
        #expect(model.geometry.kvBytesPerToken == 36 * 2 * 2 * 8 * 128)
    }

    @Test func acceptsATextOnlyGemma() throws {
        let model = try AddedModel(spec: Self.spec(), config: Self.config("gemma3-text-1b"), addedAt: .now)
        #expect(model.modelType == "gemma3_text")
        #expect(model.geometry.kvBytesPerToken == 26 * 2 * 2 * 1 * 256)
    }

    /// The popular multimodal Gemma 3 build states no head counts in its `text_config`, so Halo cannot say how much
    /// memory it needs and will not download it (D4, "Layer or head counts missing").
    @Test func refusesAConfigurationWithoutHeadCounts() throws {
        #expect(throws: ModelReviewRefusal.unknownMemory) {
            try AddedModel(spec: Self.spec(), config: Self.config("gemma3-4b-multimodal"), addedAt: .now)
        }
    }

    // MARK: Refusals a configuration alone decides

    @Test func refusesAnUnsupportedType() throws {
        let config = Data(#"{"model_type":"zebra","num_hidden_layers":4,"num_attention_heads":4,"head_dim":8}"#.utf8)
        #expect(throws: ModelReviewRefusal.unsupportedType("zebra")) {
            try AddedModel(spec: Self.spec(), config: config, addedAt: .now)
        }
    }

    @Test func refusesItsOwnCode() throws {
        let json =
            #"{"model_type":"qwen3","auto_map":{"AutoModel":"x--y"},"num_hidden_layers":4,"num_attention_heads":4}"#
        let config = Data(json.utf8)
        #expect(throws: ModelReviewRefusal.ownCode) {
            try AddedModel(spec: Self.spec(), config: config, addedAt: .now)
        }
    }

    @Test func refusesOwnCodeInsideTextConfig() throws {
        let json =
            #"{"model_type":"qwen3","text_config":{"auto_map":{},"num_hidden_layers":4,"num_attention_heads":4,"#
            + #""head_dim":8}}"#
        let config = Data(json.utf8)
        #expect(throws: ModelReviewRefusal.ownCode) {
            try AddedModel(spec: Self.spec(), config: config, addedAt: .now)
        }
    }

    @Test func refusesQuantizationConfigAlone() throws {
        let json =
            #"{"model_type":"qwen3","quantization_config":{"bits":4},"num_hidden_layers":4,"num_attention_heads":4,"#
            + #""head_dim":8}"#
        let config = Data(json.utf8)
        #expect(throws: ModelReviewRefusal.notAnMLXModel) {
            try AddedModel(spec: Self.spec(), config: config, addedAt: .now)
        }
    }

    @Test func refusesAContextTooSmallForAsk() throws {
        let json =
            #"{"model_type":"qwen3","max_position_embeddings":8192,"num_hidden_layers":4,"num_attention_heads":4,"#
            + #""head_dim":8}"#
        let config = Data(json.utf8)
        #expect(throws: ModelReviewRefusal.contextTooSmall) {
            try AddedModel(spec: Self.spec(), config: config, addedAt: .now)
        }
    }

    /// Gemma 3's published configurations may leave the context out; the engine has a default for it (D4).
    @Test func acceptsAMissingContext() throws {
        let config = Data(
            #"{"model_type":"qwen3","num_hidden_layers":4,"num_attention_heads":4,"head_dim":8}"#.utf8)
        let model = try AddedModel(spec: Self.spec(), config: config, addedAt: .now)
        #expect(model.geometry.maxContext == 0)
    }

    @Test func refusesAConfigurationItCannotRead() throws {
        #expect(throws: ModelReviewRefusal.unreadable) {
            try AddedModel(spec: Self.spec(), config: Data("not json".utf8), addedAt: .now)
        }
        #expect(throws: ModelReviewRefusal.unreadable) {
            try AddedModel(spec: Self.spec(), config: Data(#"{"num_hidden_layers":4}"#.utf8), addedAt: .now)
        }
    }

    @Test func refusesASpecWithoutWeights() throws {
        let spec = ModelSpec(
            id: "example-labs/Example-9B-4bit@\(Self.commit)", repo: "example-labs/Example-9B-4bit",
            revision: Self.commit,
            files: [ModelFile(path: "config.json", size: 937, sha256: String(repeating: "1", count: 64))],
            license: "Apache-2.0", attribution: "Published by example-labs on Hugging Face.")
        #expect(throws: ModelReviewRefusal.notAnMLXModel) {
            try AddedModel(spec: spec, config: Self.config("qwen3-4b"), addedAt: .now)
        }
    }

    @Test func weightBytesCountEverySafetensorsFile() throws {
        let second = ModelFile(path: "model-00002.safetensors", size: 50, sha256: String(repeating: "4", count: 64))
        let spec = Self.spec(weightBytes: 100, extraFiles: [second])
        let model = try AddedModel(spec: spec, config: Self.config("qwen3-4b"), addedAt: .now)
        #expect(model.geometry.textWeightBytes == 150)
    }

    // MARK: Fit (D5)

    private static func model(weightBytes: Int64, type: String = "qwen3_5") throws -> AddedModel {
        let name = type == "qwen3_5" ? "qwen35-4b" : type
        return try AddedModel(spec: spec(weightBytes: weightBytes), config: config(name), addedAt: .now)
    }

    @Test func fitsWithinTheBudget() throws {
        let model = try Self.model(weightBytes: 3_034_300_695)
        let budget = LLMBudget.bytes(memoryBytes: 48 * Self.gibibyte, workingSetBytes: 40_201_000_000)
        #expect(model.review(memoryBytes: 48 * Self.gibibyte, budgetBytes: budget) == .fits)
        #expect(model.review(memoryBytes: 48 * Self.gibibyte, budgetBytes: budget).allowsDownload)
    }

    @Test func tooLargeStatesBothFigures() throws {
        let model = try Self.model(weightBytes: 24_000_000_000)
        let budget = LLMBudget.bytes(memoryBytes: 32 * Self.gibibyte, workingSetBytes: 24 * Self.gibibyte)
        let fit = model.review(memoryBytes: 32 * Self.gibibyte, budgetBytes: budget)
        #expect(fit == .tooLarge(needed: model.residentBytes, budget: budget ?? 0))
        #expect(!fit.allowsDownload)
    }

    @Test func aModelWithLookupTablesOnDiskStaysAnUpperBound() throws {
        // Halo's own Qwen4 builds keep about 11.5 GB of tables on disk, which the estimate counts as memory.
        let json =
            #"{"model_type":"qwen4_moe","num_hidden_layers":48,"num_attention_heads":32,"num_key_value_heads":4,"#
            + #""head_dim":128,"indexer_head_dim":128,"indexer_compress_ratio":4,"num_experts":256,"#
            + #""max_position_embeddings":1048576}"#
        let config = Data(json.utf8)
        let model = try AddedModel(
            spec: Self.spec(weightBytes: 33_000_000_000), config: config, addedAt: .now)
        #expect(model.memoryIsUpperBound)
        #expect(model.isMixtureOfExperts)
        let budget = LLMBudget.bytes(memoryBytes: 48 * Self.gibibyte, workingSetBytes: 40_201_000_000)
        let fit = model.review(memoryBytes: 48 * Self.gibibyte, budgetBytes: budget)
        #expect(fit == .upperBound)
        #expect(fit.allowsDownload)
    }

    @Test(arguments: [8, 16, 24, 32, 48])
    func fitByMemorySize(gigabytes: Int) throws {
        let memory = UInt64(gigabytes) * Self.gibibyte
        let budget = LLMBudget.bytes(memoryBytes: memory, workingSetBytes: memory * 3 / 4)
        let small = try Self.model(weightBytes: Self.weightsForTotal(ModelRegistry.qwen35_4B.totalBytes))
        let large = try Self.model(weightBytes: 40_000_000_000)
        if gigabytes < 16 {
            #expect(budget == nil)
            #expect(small.review(memoryBytes: memory, budgetBytes: budget) == .fits)
            #expect(large.review(memoryBytes: memory, budgetBytes: budget) == .tooLargeForSmallMac)
        } else {
            #expect(small.review(memoryBytes: memory, budgetBytes: budget) == .fits)
            #expect(!large.review(memoryBytes: memory, budgetBytes: budget).allowsDownload)
        }
    }

    /// Below 16 GiB the rule is the files, not the formula: no model larger than Qwen3.5-4B's download.
    @Test func belowSixteenGibibytesTheSmallestModelIsTheLimit() throws {
        let memory = 8 * Self.gibibyte
        let limit = ModelRegistry.qwen35_4B.totalBytes
        let atTheLimit = try Self.model(weightBytes: Self.weightsForTotal(limit))
        #expect(atTheLimit.spec.totalBytes == limit)
        #expect(atTheLimit.review(memoryBytes: memory, budgetBytes: nil) == .fits)
        let overIt = try Self.model(weightBytes: Self.weightsForTotal(limit) + 1)
        #expect(overIt.spec.totalBytes == limit + 1)
        #expect(overIt.review(memoryBytes: memory, budgetBytes: nil) == .tooLargeForSmallMac)
    }

    /// The weight bytes that make `spec(weightBytes:)` total exactly `total`.
    private static func weightsForTotal(_ total: Int64) -> Int64 {
        total - (spec(weightBytes: 0).totalBytes)
    }

    // MARK: A stranger's numbers and names

    /// A configuration is read before anything is trusted: a count no model has must not overflow, and must not read
    /// as a small model either.
    @Test(arguments: [
        #""num_hidden_layers":9223372036854775807,"num_attention_heads":4,"head_dim":8"#,
        #""num_hidden_layers":1000000,"num_attention_heads":1000000,"head_dim":1000000"#,
        #""num_hidden_layers":-4,"num_attention_heads":4,"head_dim":8"#,
        #""num_hidden_layers":4,"num_attention_heads":-4,"num_key_value_heads":-4,"head_dim":8"#,
        #""num_hidden_layers":4,"num_attention_heads":4,"head_dim":8,"indexer_head_dim":-1"#,
        #""num_hidden_layers":0,"num_attention_heads":4,"head_dim":8"#,
    ])
    func refusesCountsNoModelHas(counts: String) {
        let config = Data(#"{"model_type":"qwen3",\#(counts)}"#.utf8)
        #expect(throws: ModelReviewRefusal.unknownMemory) {
            try AddedModel(spec: Self.spec(), config: config, addedAt: .now)
        }
    }

    @Test(arguments: [
        "../model.safetensors", "/model.safetensors", "a//model.safetensors", "./model.safetensors", "a/..",
        "a\\model.safetensors", "a:model.safetensors", "a%2Fmodel.safetensors", "a?b", "a#b", "a b", "a\u{0}b", "",
        "MODEL.safetensors", "mod\u{e9}l.safetensors", String(repeating: "a", count: 256),
    ])
    func refusesAPathThatIsNotOneFileInTheInstall(path: String) throws {
        let spec = Self.spec(
            extraFiles: [ModelFile(path: path, size: 1, sha256: String(repeating: "4", count: 64))])
        #expect(!AddedModel.isWellFormed(spec))
        #expect(throws: ModelReviewRefusal.unverifiableFiles) {
            try AddedModel(spec: spec, config: Self.config("qwen3-4b"), addedAt: .now)
        }
    }

    @Test(arguments: [
        ("weights/model-00002.safetensors", Int64(1), String(repeating: "4", count: 64), true),
        ("b.safetensors", -1, String(repeating: "4", count: 64), false),
        ("b.safetensors", .max, String(repeating: "4", count: 64), false),
        ("b.safetensors", 1, String(repeating: "4", count: 63), false),
        ("b.safetensors", 1, String(repeating: "G", count: 64), false),
    ])
    func checksEveryFile(path: String, size: Int64, sha256: String, wellFormed: Bool) {
        let spec = Self.spec(extraFiles: [ModelFile(path: path, size: size, sha256: sha256)])
        #expect(AddedModel.isWellFormed(spec) == wellFormed)
    }

    @Test(arguments: [1_024, 1_025]) func boundsTheFileList(count: Int) {
        let digest = String(repeating: "4", count: 64)
        let extra = (Self.spec().files.count..<count).map { ModelFile(path: "extra/\($0)", size: 1, sha256: digest) }
        #expect(AddedModel.isWellFormed(Self.spec(extraFiles: extra)) == (count == 1_024))
    }

    @Test func checksTheRepositoryTheRevisionAndTheID() {
        func spec(id: String? = nil, repo: String = "example-labs/Example", revision: String? = nil) -> ModelSpec {
            let revision = revision ?? Self.commit
            return ModelSpec(
                id: id ?? "\(repo)@\(revision)", repo: repo, revision: revision, files: Self.spec().files, license: "",
                attribution: "")
        }
        #expect(AddedModel.isWellFormed(spec()))
        #expect(!AddedModel.isWellFormed(spec(id: "example-labs/Example")))
        #expect(!AddedModel.isWellFormed(spec(repo: "../Example")))
        #expect(!AddedModel.isWellFormed(spec(revision: "main")))
        #expect(!AddedModel.isWellFormed(spec(revision: String(repeating: "A", count: 40))))
    }

    /// The service counts the files on disk; a model that needs more than the graphics processor can hold never loads.
    @Test func aModelThatCanNeverLoad() {
        let memory = 16 * Self.gibibyte
        let workingSet: UInt64 = 12_884_901_888
        let most = Int64(workingSet) - Int64(Self.gibibyte)
        #expect(!AddedModel.neverFits(neededBytes: most, memoryBytes: memory, workingSetBytes: workingSet))
        #expect(AddedModel.neverFits(neededBytes: most + 1, memoryBytes: memory, workingSetBytes: workingSet))
        #expect(AddedModel.neverFits(neededBytes: .max, memoryBytes: memory, workingSetBytes: workingSet))
    }

    // MARK: Records

    @Test func recordRoundTrips() throws {
        let model = try Self.model(weightBytes: 3_034_300_695)
        let data = try JSONEncoder().encode(model)
        #expect(try JSONDecoder().decode(AddedModel.self, from: data) == model)
        #expect(AddedModel.records(from: try JSONEncoder().encode([model])) == [model])
    }

    /// One damaged record must not take the list, and with it the way to remove the others, away.
    @Test func aBadRecordIsSkippedAndTheRestLoad() throws {
        let good = try Self.model(weightBytes: 3_034_300_695)
        let other = try AddedModel(
            spec: Self.spec(repository: "example-labs/Other-4bit"), config: Self.config("qwen3-4b"), addedAt: .now)
        let good1 = String(decoding: try JSONEncoder().encode(good), as: UTF8.self)
        let good2 = String(decoding: try JSONEncoder().encode(other), as: UTF8.self)
        let escaping = good1.replacingOccurrences(of: "tokenizer.json", with: "../tokenizer.json")
        #expect(escaping != good1)
        let huge = good1.replacingOccurrences(
            of: #""kvBytesPerToken":32768"#, with: #""kvBytesPerToken":9223372036854775807"#)
        #expect(huge != good1)
        // A record whose weights are not its files' would be sized as another model.
        let small = good1.replacingOccurrences(
            of: #""textWeightBytes":3034300695"#, with: #""textWeightBytes":1"#
        ).replacingOccurrences(of: #""decodeBytesPerToken":3034300695"#, with: #""decodeBytesPerToken":1"#)
        #expect(small != good1)
        let twice = good1.replacingOccurrences(of: "Example-9B", with: "example-9b")
        let saved = "[{\"spec\":7},\(escaping),\(huge),\(small),\(good1),null,\(twice),\(good2)]"
        #expect(AddedModel.records(from: Data(saved.utf8)) == [good, other])
        #expect(AddedModel.records(from: Data("not json".utf8)).isEmpty)
    }

    /// A log line says why, never which: the type is a word the publisher chose.
    @Test func aRefusalsCodeCarriesNoName() {
        #expect(ModelReviewRefusal.unsupportedType("secret-name").code == "unsupportedType")
        #expect(ModelReviewRefusal.alreadyListed("example-labs/Example").code == "alreadyListed")
        #expect(ModelReviewRefusal.tooLarge(needed: 1, budget: 2).code == "tooLarge")
    }
}
