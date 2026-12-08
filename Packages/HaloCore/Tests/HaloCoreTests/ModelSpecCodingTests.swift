import Foundation
import HaloCore
import Testing

@Suite struct ModelSpecCodingTests {
    @Test(arguments: ModelRegistry.all + ModelRegistry.meetings + ModelRegistry.languageModels)
    func specRoundTripsThroughJSON(_ spec: ModelSpec) throws {
        let data = try JSONEncoder().encode(spec)
        let decoded = try JSONDecoder().decode(ModelSpec.self, from: data)
        #expect(decoded == spec)
        #expect(decoded.totalBytes == spec.totalBytes)
    }

    @Test func fileRoundTripsThroughJSON() throws {
        let file = ModelFile(path: "a/b.bin", size: 12, sha256: String(repeating: "a", count: 64))
        let decoded = try JSONDecoder().decode(ModelFile.self, from: JSONEncoder().encode(file))
        #expect(decoded == file)
        #expect(Set([file, decoded]).count == 1)
    }
}
