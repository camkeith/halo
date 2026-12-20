import Darwin
import Foundation
import HaloCore
import MLX
import MLXLMCommon
import MLXNN
import Synchronization

/// Lookup tables that stay in the weight file (upgrade-llm-engine D3). Qwen4's n-gram tables are 11.5 GB of its
/// 31.3 GB checkpoint, and one token reads 16 rows of 72 bytes from them.
enum LookupTable {
    /// The suffixes of one quantized table's tensors.
    static let parts = ["weight", "scales", "biases"]

    /// A table with more rows than the vocabulary cannot be the token embedding or the output projection, so the
    /// model only looks rows up in it.
    static func contains(_ tensor: SafetensorsHeader.Tensor, vocabularySize: Int) -> Bool {
        tensor.shape.count == 2 && tensor.shape[0] > vocabularySize
    }

    /// `vocab_size` of `config.json`; a model without one has no lookup tables.
    static func vocabularySize(_ config: Data) -> Int {
        struct Text: Decodable {
            var vocabSize: Int?
            enum CodingKeys: String, CodingKey { case vocabSize = "vocab_size" }
        }
        struct Config: Decodable {
            var textConfig: Text?
            enum CodingKeys: String, CodingKey { case textConfig = "text_config" }
        }
        let decoder = JSONDecoder.json5()
        return (try? decoder.decode(Config.self, from: config))?.textConfig?.vocabSize
            ?? (try? decoder.decode(Text.self, from: config))?.vocabSize ?? Int.max
    }

    /// Bytes of the lookup tables in the weight files of `spec`, from their headers.
    static func bytes(spec: ModelSpec, directory: URL, config: Data) -> Int64 {
        let vocabularySize = vocabularySize(config)
        return spec.files.filter { $0.path.hasSuffix(".safetensors") }.reduce(0) { total, file in
            let header = try? SafetensorsHeader.read(directory.appending(path: file.path), label: file.path)
            let tables = header?.tensors.values.filter { contains($0, vocabularySize: vocabularySize) } ?? []
            return tables.reduce(total) { $0 + $1.byteCount }
        }
    }

    /// Whether a build with lookup tables has nothing but its text model in its files.
    static func isTextOnly(spec: ModelSpec, directory: URL) -> Bool {
        !spec.files.contains { file in
            guard file.path.hasSuffix(".safetensors") else { return false }
            let header = try? SafetensorsHeader.read(directory.appending(path: file.path), label: file.path)
            return header?.tensors.keys.contains { $0.contains("vision_tower") } ?? false
        }
    }
}

/// One tensor of a weight file, mapped instead of read. MLX sees bytes, because a safetensors offset need not be a
/// multiple of the element size; the looked-up rows are copies, so they can be viewed as the real type.
struct MappedRows {
    /// Bytes mapped now. MLX counts a mapping as active memory although the file system can drop its pages.
    static let mappedBytes = Atomic<Int>(0)

    let rows: MLXArray
    let dtype: DType
    /// The first row in the mapping, valid as long as `rows`.
    private let first: UnsafeRawPointer
    private let rowBytes: Int

    init(_ job: ReadJob) throws {
        let page = Int(getpagesize())
        let leading = Int(job.tensor.fileOffset % Int64(page))
        let count = Int(job.tensor.byteCount)
        let length = (leading + count + page - 1) / page * page
        let failure = LLMServiceError.loadFailed(job.label)
        let descriptor = open(job.url.path(percentEncoded: false), O_RDONLY | O_CLOEXEC)
        guard count > 0, descriptor >= 0 else { throw failure }
        defer { close(descriptor) }
        // Private and writable because Metal refuses a read-only mapping; nothing writes to it.
        guard
            let pointer = mmap(
                nil, length, PROT_READ | PROT_WRITE, MAP_PRIVATE, descriptor,
                off_t(job.tensor.fileOffset) - off_t(leading)),
            pointer != MAP_FAILED
        else { throw failure }
        madvise(pointer, length, MADV_RANDOM)  // no read-ahead for rows nobody asked for
        Self.mappedBytes.add(length, ordering: .relaxed)
        let released = Atomic<Bool>(false)
        let storage = MLXArray(rawPointer: pointer, [length / page, page], dtype: .uint8) {
            munmap(pointer, length)
            Self.mappedBytes.subtract(length, ordering: .relaxed)
            released.store(true, ordering: .relaxed)
        }
        // MLX copies a buffer Metal declines and finalizes it at once. That copy would be the whole table.
        guard !released.load(ordering: .relaxed) else { throw failure }
        rows = asStrided(storage, [job.tensor.shape[0], count / job.tensor.shape[0]], offset: leading, stream: .cpu)
        eval(rows)
        dtype = job.tensor.dtype.mlx
        first = UnsafeRawPointer(pointer + leading)
        rowBytes = count / job.tensor.shape[0]
    }

    /// Pages the row in. Returns its outer bytes only so that the reads are not optimized away.
    func touch(_ row: Int) -> UInt8 {
        let start = first + row * rowBytes
        return start.load(as: UInt8.self) ^ (start + rowBytes - 1).load(as: UInt8.self)
    }

    func take(_ indices: MLXArray, stream: MLX.Stream) -> MLXArray {
        rows.take(indices, axis: 0, stream: .stream(stream)).view(dtype: dtype, stream: .stream(stream))
    }
}

/// A quantized embedding whose rows come from the weight file. Only the CPU touches the mapping: one GPU read would
/// page the whole table in. Each table has its own stream, so the page faults of different tables overlap. It is not
/// a `QuantizedEmbedding`, which keeps mlx-swift-lm's GPU kernel for these tables off.
final class FileBackedEmbedding: Embedding {
    private let _weight: MappedRows
    private let _scales: MappedRows
    private let _biases: MappedRows
    private let _count: Int
    private let _stream = MLX.Stream(.cpu)
    private let _quantization: BaseConfiguration.Quantization

    /// `tensors` holds the table's weight, scales and biases, in the order of `LookupTable.parts`.
    init(
        replacing module: Embedding, tensors: [ReadJob], quantization: BaseConfiguration.Quantization
    ) throws {
        let (count, dimensions) = module.shape
        let shapes = tensors.map(\.tensor.shape)
        guard quantization.mode == .affine, tensors[0].tensor.dtype == .uint32,
            shapes[0] == [count, dimensions * quantization.bits / 32],
            shapes[1] == [count, dimensions / quantization.groupSize], shapes[2] == shapes[1]
        else { throw LLMServiceError.loadFailed(tensors[0].label) }
        _weight = try MappedRows(tensors[0])
        _scales = try MappedRows(tensors[1])
        _biases = try MappedRows(tensors[2])
        _count = count
        _quantization = quantization
        super.init(weight: MLXArray(0))
    }

    override func callAsFunction(_ x: MLXArray) -> MLXArray {
        // A CPU read outside the mapping faults, so an index never leaves the table.
        let indices = clip(x.flattened(), min: 0, max: _count - 1, stream: .stream(_stream))
        if indices.size > 1 { pageIn(indices) }
        return dequantized(
            _weight.take(indices, stream: _stream), scales: _scales.take(indices, stream: _stream),
            biases: _biases.take(indices, stream: _stream), groupSize: _quantization.groupSize,
            bits: _quantization.bits, mode: _quantization.mode
        ).reshaped(x.shape + [-1])
    }

    /// Reads a prefill step's rows from disk now, many at once, so that the step's GPU work never waits for them.
    private func pageIn(_ indices: MLXArray) {
        let ids = indices.asArray(Int.self)
        let (weight, scales, biases) = (_weight, _scales, _biases)
        let sink = Atomic<UInt8>(0)
        DispatchQueue.concurrentPerform(iterations: ids.count) { index in
            let row = ids[index]
            sink.bitwiseXor(weight.touch(row) ^ scales.touch(row) ^ biases.touch(row), ordering: .relaxed)
        }
    }
}
