import Foundation
import HaloCore

/// A validated safetensors header (add-llm-service D7 step 2): an 8-byte little-endian length, then that many
/// bytes of JSON naming each tensor's dtype, shape and byte span relative to the end of the header. Halo's loader
/// reads only spans this type has checked, so MLX never sees a malformed file. Every failure is
/// `LLMServiceError.integrity(label)`, where `label` is the file's manifest path.
public struct SafetensorsHeader: Sendable, Equatable {
    /// The dtypes MLX can hold; any other dtype string fails the header.
    public enum DType: String, Sendable, CaseIterable {
        case bool = "BOOL"
        case uint8 = "U8"
        case int8 = "I8"
        case uint16 = "U16"
        case int16 = "I16"
        case uint32 = "U32"
        case int32 = "I32"
        case uint64 = "U64"
        case int64 = "I64"
        case float16 = "F16"
        case bfloat16 = "BF16"
        case float32 = "F32"
        case float64 = "F64"

        public var byteWidth: Int {
            switch self {
            case .bool, .uint8, .int8: 1
            case .uint16, .int16, .float16, .bfloat16: 2
            case .uint32, .int32, .float32: 4
            case .uint64, .int64, .float64: 8
            }
        }
    }

    public struct Tensor: Sendable, Equatable {
        public var dtype: DType
        public var shape: [Int]
        /// Absolute byte offset of the tensor's data in the file.
        public var fileOffset: Int64
        public var byteCount: Int64
    }

    /// The largest header Halo reads, as in the reference implementation (`MAX_HEADER_SIZE`).
    public static let maxHeaderBytes: UInt64 = 100_000_000

    public var tensors: [String: Tensor]
    /// The optional `__metadata__` string map.
    public var metadata: [String: String]

    /// Reads and validates the header of `url`.
    public static func read(_ url: URL, label: String) throws -> SafetensorsHeader {
        let failure = LLMServiceError.integrity(label)
        guard let handle = try? FileHandle(forReadingFrom: url) else { throw failure }
        defer { try? handle.close() }
        guard let fileSize = try? handle.seekToEnd(), (try? handle.seek(toOffset: 0)) != nil,
            let prefix = try? handle.read(upToCount: 8), prefix.count == 8
        else { throw failure }
        let length = prefix.withUnsafeBytes { UInt64(littleEndian: $0.loadUnaligned(as: UInt64.self)) }
        guard length <= maxHeaderBytes, 8 + length <= fileSize,
            let json = try? handle.read(upToCount: Int(length)), json.count == Int(length)
        else { throw failure }
        return try parse(json: json, dataStart: Int64(8 + length), fileSize: Int64(fileSize), label: label)
    }

    static func parse(json: Data, dataStart: Int64, fileSize: Int64, label: String) throws -> SafetensorsHeader {
        let failure = LLMServiceError.integrity(label)
        guard let object = try? JSONSerialization.jsonObject(with: json) as? [String: Any] else { throw failure }
        var tensors: [String: Tensor] = [:]
        var metadata: [String: String] = [:]
        for (name, value) in object {
            if name == "__metadata__" {
                // MLX's writer stores an empty map as `null`.
                if value is NSNull { continue }
                guard let map = value as? [String: String] else { throw failure }
                metadata = map
                continue
            }
            // MLX holds each dimension as an Int32, so a larger one fails here rather than trapping in MLX.
            guard let entry = value as? [String: Any],
                let dtype = (entry["dtype"] as? String).flatMap(DType.init(rawValue:)),
                let shape = integers(entry["shape"]), shape.allSatisfy({ $0 >= 0 && $0 <= Int(Int32.max) }),
                let offsets = integers(entry["data_offsets"]), offsets.count == 2,
                offsets[0] >= 0, offsets[0] <= offsets[1]
            else { throw failure }
            var expected = Int64(dtype.byteWidth)
            for dimension in shape {
                let (product, overflow) = expected.multipliedReportingOverflow(by: Int64(dimension))
                guard !overflow else { throw failure }
                expected = product
            }
            let begin = Int64(offsets[0])
            let count = Int64(offsets[1]) - begin
            guard count == expected, dataStart <= fileSize, Int64(offsets[1]) <= fileSize - dataStart else {
                throw failure
            }
            tensors[name] = Tensor(dtype: dtype, shape: shape, fileOffset: dataStart + begin, byteCount: count)
        }
        let spans = tensors.values.filter { $0.byteCount > 0 }.sorted { $0.fileOffset < $1.fileOffset }
        for (previous, next) in zip(spans, spans.dropFirst())
        where previous.fileOffset + previous.byteCount > next.fileOffset {
            throw failure
        }
        return SafetensorsHeader(tensors: tensors, metadata: metadata)
    }

    /// A JSON array of integers; booleans, fractions and other values return nil.
    private static func integers(_ value: Any?) -> [Int]? {
        guard let numbers = value as? [NSNumber] else { return nil }
        var result: [Int] = []
        for number in numbers {
            guard CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
            let exact = CFNumberIsFloatType(number) ? Int(exactly: number.doubleValue) : Int(exactly: number.int64Value)
            guard let exact else { return nil }
            result.append(exact)
        }
        return result
    }
}
