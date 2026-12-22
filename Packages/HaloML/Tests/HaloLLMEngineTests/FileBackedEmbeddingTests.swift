import Foundation
import HaloCore
import MLX
import MLXLLM
import MLXLMCommon
import MLXNN
import Synchronization
import Testing

@testable import HaloLLMEngine

/// Lookup tables that stay in the weight file (upgrade-llm-engine D3), on a synthetic model on MLX's CPU device.
@Suite(.serialized) final class FileBackedEmbeddingTests {
    static let vocabulary = 16
    static let rows = 100
    static let dimensions = 128
    static let tablePath = "layers.1.tables.0"
    static let config = """
        {"model_type": "halo_table", "vocab_size": 16, "quantization": {"group_size": 64, "bits": 4}}
        """

    let directory: URL

    init() throws {
        directory = FileManager.default.temporaryDirectory.appending(path: "FileBackedEmbeddingTests-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: directory) }

    /// Writes the tensors in order after `padding` bytes, so every offset can be odd as in a real checkpoint.
    func write(_ tensors: [(String, MLXArray)], padding: Int) throws {
        var header: [String: Any] = [:]
        var data = Data(count: padding)
        header["pad"] = ["dtype": "U8", "shape": [padding], "data_offsets": [0, padding]] as [String: Any]
        for (name, array) in tensors {
            let bytes = array.asData(access: .copy).data
            let dtype = array.dtype == .uint32 ? "U32" : "F32"
            header[name] =
                ["dtype": dtype, "shape": array.shape, "data_offsets": [data.count, data.count + bytes.count]]
                as [String: Any]
            data += bytes
        }
        let json = try JSONSerialization.data(withJSONObject: header)
        var length = UInt64(json.count).littleEndian
        try (Data(bytes: &length, count: 8) + json + data).write(to: directory.appending(path: "model.safetensors"))
        try Data(Self.config.utf8).write(to: directory.appending(path: "config.json"))
    }

    /// The quantized table and token embedding of `TableModel`, keyed as in its checkpoint.
    static func tensors(rows: Int = rows) -> (table: QuantizedEmbedding, all: [(String, MLXArray)]) {
        let table = QuantizedEmbedding(embeddingCount: rows, dimensions: dimensions, groupSize: 64, bits: 4)
        let tokens = QuantizedEmbedding(embeddingCount: vocabulary, dimensions: dimensions, groupSize: 64, bits: 4)
        let all = [(tablePath, table), ("tokens", tokens)].flatMap { name, module in
            module.parameters().flattened().sorted { $0.0 < $1.0 }.map { ("\(name).\($0.0)", $0.1) }
        }
        eval(all.map(\.1))
        return (table, all)
    }

    static func loader(
        _ reader: any WeightReader, options: LoaderOptions = .background, gate: any ChunkGate = OpenChunkGate()
    ) -> HaloLoader {
        HaloLoader(
            options: options, gate: gate, reader: reader,
            registry: ModelTypeRegistry<LanguageModel>(creators: ["halo_table": { _ in TableModel() }]))
    }

    @Test(arguments: [1, 2, 3]) func readsRowsFromTheFileOnly(padding: Int) async throws {
        try await withError {
            try await Device.withDefaultDevice(.cpu) {
                let (table, all) = Self.tensors()
                try write(all, padding: padding)
                let mapped = MappedRows.mappedBytes.load(ordering: .relaxed)
                let reader = RecordingReader()
                do {
                    let loaded = try await Self.loader(reader).load(spec: HaloLoaderTests.tinySpec, from: directory)
                    let model = try #require(loaded.model as? TableModel)
                    #expect(model.table is FileBackedEmbedding)
                    #expect(model.tokens is QuantizedEmbedding)
                    #expect(MappedRows.mappedBytes.load(ordering: .relaxed) > mapped)

                    let ids = MLXArray([0, 99, 41, 41, 7, 63] as [Int64], [2, 3])
                    let expected = table(ids)
                    let rows = model.table(ids)
                    #expect(rows.shape == [2, 3, Self.dimensions])
                    #expect(HaloLoaderTests.bytes(rows) == HaloLoaderTests.bytes(expected))
                    // An index outside the table reads its nearest row instead of faulting.
                    let outside = model.table(MLXArray([-5, 4_000_000_000] as [Int64]))
                    let edges = table(MLXArray([0, 99] as [Int64]))
                    #expect(HaloLoaderTests.bytes(outside) == HaloLoaderTests.bytes(edges))

                    // The table is neither read nor counted as memory.
                    let tableBytes = all.filter { $0.0.hasPrefix(Self.tablePath) }.reduce(0) { $0 + $1.1.nbytes }
                    let others = all.filter { !$0.0.hasPrefix(Self.tablePath) }.reduce(0) { $0 + $1.1.nbytes }
                    #expect(reader.reads.reduce(0) { $0 + $1.count } == others)
                    #expect(model.parameters().flattened().reduce(0) { $0 + $1.1.nbytes } < others + 16)
                    #expect(
                        LookupTable.bytes(
                            spec: HaloLoaderTests.tinySpec, directory: directory, config: Data(Self.config.utf8))
                            == Int64(tableBytes))
                }
                #expect(MappedRows.mappedBytes.load(ordering: .relaxed) == mapped)
            }
        }
    }

    /// A use of the mapping on the GPU would page the whole table in, so the loader uses only the tensors it read.
    @Test func neverMapsATableForTheGPU() async throws {
        let reader = RecordingReader()
        let gate = CountingGate()
        let maps = CountingGate()
        var options = LoaderOptions.background
        options.mapDevice = .cpu
        options.onMap = { _ in maps.waitWhileHeld() }
        try await withError {
            try await Device.withDefaultDevice(.cpu) {
                let (_, all) = Self.tensors()
                try write(all, padding: 1)
                let loaded = try await Self.loader(reader, options: options, gate: gate)
                    .load(spec: HaloLoaderTests.tinySpec, from: directory)
                #expect((loaded.model as? TableModel)?.table is FileBackedEmbedding)
                // One read and one use of the token embedding's weight, scales and biases; none of the table's.
                let read = all.filter { !$0.0.hasPrefix(Self.tablePath) }.count
                #expect(read == 3)
                #expect(reader.reads.count == read)
                #expect(maps.count.load(ordering: .relaxed) == read)
                #expect(gate.count.load(ordering: .relaxed) == 2 * read)
            }
        }
    }

    /// A model that looks rows up in its file decodes one step at a time (speed-up-answers D8).
    @Test func aModelThatReadsTablesBuildsNoStepAhead() async throws {
        try await withError {
            try await Device.withDefaultDevice(.cpu) {
                let (_, all) = Self.tensors()
                try write(all, padding: 1)
                let loaded = try await Self.loader(RecordingReader())
                    .load(spec: HaloLoaderTests.tinySpec, from: directory)
                let reading = try MLXStepRunner(model: loaded.model, temperature: 0)
                #expect(reading.readsTables)
                for token in [3, 7, 0] {
                    _ = try reading.decode(after: token)
                    #expect(reading.nextStep == nil)
                }
                // The same model with its table in memory does build one.
                let resident = try MLXStepRunner(model: TableModel(), temperature: 0)
                #expect(!resident.readsTables)
                _ = try resident.decode(after: 3)
                #expect(resident.nextStep != nil)
            }
        }
    }

    @Test func refusesATableOfAnotherShape() async throws {
        await #expect(throws: LLMServiceError.loadFailed("model.safetensors")) {
            try await withError {
                try await Device.withDefaultDevice(.cpu) {
                    try write(Self.tensors(rows: Self.rows + 1).all, padding: 1)
                    _ = try await Self.loader(RecordingReader()).load(spec: HaloLoaderTests.tinySpec, from: directory)
                }
            }
        }
    }

    /// Only a build with lookup tables and no vision tower plans for the tower's bytes.
    @Test func aTextOnlyBuildPlansForTheServicesOwnMemory() throws {
        try Device.withDefaultDevice(.cpu) {
            let loader = MLXModelLoader(gate: OpenChunkGate())
            func predicted(_ tensors: [(String, MLXArray)]) throws -> Int64 {
                try write(tensors, padding: 1)
                return loader.predictedBytes(spec: HaloLoaderTests.tinySpec, directory: directory, context: 0)
            }
            let all = Self.tensors().all
            let tower = ("model.vision_tower.weight", MLXArray.zeros([4, 4]))
            let textOnly = try predicted(all)
            let withTower = try predicted(all + [tower])
            #expect(textOnly - withTower == MLXModelLoader.visionTowerBytes)
            // Today's other models have no lookup tables, and their prediction stays as it was.
            let plain = all.filter { !$0.0.hasPrefix(Self.tablePath) }
            let plainTextOnly = try predicted(plain)
            let plainWithTower = try predicted(plain + [tower])
            #expect(plainTextOnly == plainWithTower)
        }
    }

    /// A token embedding has as many rows as the vocabulary, so today's models keep theirs in memory.
    @Test func vocabularyTablesStayResident() {
        func tensor(_ shape: [Int]) -> SafetensorsHeader.Tensor {
            .init(dtype: .uint32, shape: shape, fileOffset: 0, byteCount: 0)
        }
        #expect(!LookupTable.contains(tensor([248_320, 256]), vocabularySize: 248_320))
        #expect(LookupTable.contains(tensor([10_000_019, 16]), vocabularySize: 248_320))
        #expect(LookupTable.vocabularySize(Data(#"{"text_config": {"vocab_size": 248320}}"#.utf8)) == 248_320)
        #expect(LookupTable.vocabularySize(Data(#"{"vocab_size": 256}"#.utf8)) == 256)
        #expect(LookupTable.vocabularySize(Data("{}".utf8)) == Int.max)
    }

    /// Qwen4-35B-A3B: ten attention layers of 2 x 2 x 256 keys and values, and a 128-wide indexer key pooled by 4.
    @Test func countsIndexerKeysPerToken() {
        let config = """
            {"text_config": {"num_hidden_layers": 40, "full_attention_interval": 4, "num_attention_heads": 16,
             "num_key_value_heads": 2, "head_dim": 256, "indexer_head_dim": 128, "indexer_compress_ratio": 4}}
            """
        #expect(KVGeometry.bytesPerToken(Data(config.utf8)) == 23_680)
    }
}

private final class TableModel: Module, LLMModel {
    /// Like Qwen4: an array of tables in the second layer only.
    final class Layer: Module {
        @ModuleInfo var tables: [Embedding]

        init(tables: [Embedding]) {
            super.init()
            self.tables = tables
        }
    }

    let layers = [
        Layer(tables: []),
        Layer(tables: [
            Embedding(embeddingCount: FileBackedEmbeddingTests.rows, dimensions: FileBackedEmbeddingTests.dimensions)
        ]),
    ]
    var table: Embedding { layers[1].tables[0] }
    @ModuleInfo var tokens = Embedding(
        embeddingCount: FileBackedEmbeddingTests.vocabulary, dimensions: FileBackedEmbeddingTests.dimensions)

    var loraLayers: [Module] { [] }

    func callAsFunction(_ inputs: MLXArray, cache: [KVCache]?) -> MLXArray { tokens(inputs) }

    func newCache(parameters: GenerateParameters?) -> [KVCache] { [] }

    func sanitize(weights: [String: MLXArray]) -> [String: MLXArray] { weights.filter { $0.key != "pad" } }
}
