import Foundation
import HaloCore
import Testing

@testable import HaloLLMEngine

/// Synthetic safetensors files in a temporary directory (add-llm-service task 5.1).
@Suite final class SafetensorsHeaderTests {
    let directory: URL

    init() throws {
        directory = FileManager.default.temporaryDirectory.appending(path: "SafetensorsHeaderTests-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: directory) }

    /// Writes the 8-byte length, the JSON header and `dataBytes` zero bytes; `declaredLength` overrides the length.
    func write(_ header: [String: Any], dataBytes: Int, declaredLength: UInt64? = nil) throws -> URL {
        let json = try JSONSerialization.data(withJSONObject: header, options: [.sortedKeys])
        var length = (declaredLength ?? UInt64(json.count)).littleEndian
        var file = Data(bytes: &length, count: 8)
        file.append(json)
        file.append(Data(count: dataBytes))
        let url = directory.appending(path: "\(UUID()).safetensors")
        try file.write(to: url)
        return url
    }

    func expectIntegrity(_ url: URL) {
        #expect(throws: LLMServiceError.integrity("model.safetensors")) {
            try SafetensorsHeader.read(url, label: "model.safetensors")
        }
    }

    @Test func parsesTensorsAndMetadata() throws {
        let header: [String: Any] = [
            "__metadata__": ["format": "mlx"],
            "a": ["dtype": "F32", "shape": [2, 3], "data_offsets": [0, 24]],
            "b": ["dtype": "BF16", "shape": [4], "data_offsets": [24, 32]],
            "empty": ["dtype": "U8", "shape": [0], "data_offsets": [32, 32]],
        ]
        let url = try write(header, dataBytes: 32)
        let parsed = try SafetensorsHeader.read(url, label: "model.safetensors")
        let jsonLength = Int64(try JSONSerialization.data(withJSONObject: header, options: [.sortedKeys]).count)
        #expect(parsed.metadata == ["format": "mlx"])
        #expect(parsed.tensors.count == 3)
        #expect(
            parsed.tensors["a"] == .init(dtype: .float32, shape: [2, 3], fileOffset: 8 + jsonLength, byteCount: 24))
        #expect(parsed.tensors["b"] == .init(dtype: .bfloat16, shape: [4], fileOffset: 32 + jsonLength, byteCount: 8))
        #expect(parsed.tensors["empty"]?.byteCount == 0)
    }

    @Test func acceptsNullMetadata() throws {
        let header: [String: Any] = [
            "__metadata__": NSNull(), "a": ["dtype": "U8", "shape": [2], "data_offsets": [0, 2]],
        ]
        let parsed = try SafetensorsHeader.read(try write(header, dataBytes: 2), label: "model.safetensors")
        #expect(parsed.metadata.isEmpty)
        #expect(parsed.tensors["a"]?.byteCount == 2)
    }

    @Test func rejectsSpanPastFileEnd() throws {
        expectIntegrity(try write(["a": ["dtype": "F32", "shape": [4], "data_offsets": [0, 16]]], dataBytes: 15))
    }

    @Test func rejectsOverlappingSpans() throws {
        let header: [String: Any] = [
            "a": ["dtype": "F32", "shape": [4], "data_offsets": [0, 16]],
            "b": ["dtype": "F32", "shape": [4], "data_offsets": [12, 28]],
        ]
        expectIntegrity(try write(header, dataBytes: 28))
    }

    @Test func rejectsHeaderOverOneHundredMegabytes() throws {
        let header: [String: Any] = ["a": ["dtype": "U8", "shape": [1], "data_offsets": [0, 1]]]
        expectIntegrity(try write(header, dataBytes: 1, declaredLength: SafetensorsHeader.maxHeaderBytes + 1))
    }

    @Test func rejectsUnknownDType() throws {
        expectIntegrity(try write(["a": ["dtype": "F8_E4M3", "shape": [4], "data_offsets": [0, 4]]], dataBytes: 4))
    }

    @Test func rejectsSpanThatDisagreesWithShape() throws {
        expectIntegrity(try write(["a": ["dtype": "F16", "shape": [4], "data_offsets": [0, 6]]], dataBytes: 8))
    }

    @Test func rejectsNegativeOrFractionalNumbers() throws {
        expectIntegrity(try write(["a": ["dtype": "U8", "shape": [-1], "data_offsets": [0, 0]]], dataBytes: 0))
        expectIntegrity(try write(["a": ["dtype": "U8", "shape": [1.5], "data_offsets": [0, 1]]], dataBytes: 2))
    }

    @Test func rejectsOffsetsAndDimensionsThatWouldOverflow() throws {
        // An end offset of Int64.max passes the shape check and once overflowed the span check.
        expectIntegrity(
            try write(["a": ["dtype": "U8", "shape": [Int64.max], "data_offsets": [0, Int64.max]]], dataBytes: 0))
        // A zero-element tensor with a dimension MLX cannot hold as an Int32.
        expectIntegrity(
            try write(["a": ["dtype": "U8", "shape": [0, 5_000_000_000], "data_offsets": [0, 0]]], dataBytes: 0))
    }

    @Test func rejectsTruncatedOrMalformedFiles() throws {
        let short = directory.appending(path: "short.safetensors")
        try Data([1, 2, 3]).write(to: short)
        expectIntegrity(short)
        expectIntegrity(try write(["a": "not a tensor"], dataBytes: 0))
        expectIntegrity(
            try write(
                ["a": ["dtype": "U8", "shape": [1], "data_offsets": [0, 1]]], dataBytes: 1, declaredLength: 4096))
    }
}
